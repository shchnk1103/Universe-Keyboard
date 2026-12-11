import Foundation
import os

/// Lightweight diagnostic facade for keyboard and deployment event logging.
///
/// Callers only enqueue immutable events. Filtering, buffering and persistence
/// are owned by one ordered background writer so the input path never reads
/// shared preferences or waits for disk-backed defaults.
public final class Logger: Sendable {

    // MARK: - Nested types

    public enum Level: String, Codable, Comparable, CaseIterable, Sendable {
        case debug = "DEBUG"
        case info = "INFO"
        case warning = "WARN"
        case error = "ERROR"

        public static func < (lhs: Level, rhs: Level) -> Bool { lhs.order < rhs.order }

        private var order: Int {
            switch self {
            case .debug: return 0
            case .info: return 1
            case .warning: return 2
            case .error: return 3
            }
        }
    }

    public enum Category: String, Codable, CaseIterable, Sendable {
        case general = "GEN"
        case engine = "ENGINE"
        case config = "CONFIG"
        case deployment = "DEPLOY"
        case performance = "PERF"
        case display = "DISP"
    }

    public struct Entry: CustomStringConvertible, Sendable {
        public let timestamp: String
        public let level: Level
        public let category: Category
        public let message: String

        public var description: String {
            "[\(timestamp)] [\(level.rawValue)] [\(category.rawValue)] \(message)"
        }
    }

    // MARK: - Constants

    static let appGroupID = "group.com.DoubleShy0N.Universe-Keyboard"
    public static let logKey = "rime_diag_log"
    public static let toggleKey = "logging_enabled"

    /// Category key stored in the App Group preferences. It is read only by the writer.
    public static func categoryToggleKey(for category: Category) -> String {
        "log_category_\(category.rawValue.lowercased())"
    }

    /// Returns the live App Group logging state for a category.
    ///
    /// This is intentionally separate from `Logger.shared.record`: hot UI probes can
    /// skip building diagnostic strings when the diagnostics app has logging disabled.
    public static func isLiveCategoryEnabled(_ category: Category) -> Bool {
        let defaults = UserDefaults(suiteName: appGroupID)
        guard defaults?.bool(forKey: toggleKey) ?? false else { return false }
        let key = categoryToggleKey(for: category)
        guard defaults?.object(forKey: key) != nil else { return true }
        return defaults?.bool(forKey: key) ?? true
    }

    // MARK: - Lifetime

    /// Live production logger, created on first access (same laziness as the
    /// former `static let shared`).
    private static let liveShared = Logger()

    /// Frozen test seam storage (PB-LOG-D3-BLINDSPOT-IMPL-001). Non-nil only while
    /// a test has installed a replacement; production never writes here.
    private static let replacementShared = OSAllocatedUnfairLock<Logger?>(initialState: nil)

    /// Process-wide diagnostic logger.
    ///
    /// Call sites keep routing here with `.live` semantics. Tests may swap the
    /// stored instance via `replaceSharedForTesting(_:)` (internal, reachable only
    /// through `@testable import KeyboardCore`).
    public static var shared: Logger {
        replacementShared.withLock { $0 } ?? liveShared
    }

    /// Swaps the stored shared instance for the duration of a test.
    ///
    /// Internal on purpose: only `@testable` test targets can call it, so release
    /// builds keep the singleton untouched. Suites using this hook run serialized
    /// against the shared instance and must restore the previous logger afterwards
    /// (one mutable shared per process).
    static func replaceSharedForTesting(_ replacement: Logger) {
        replacementShared.withLock { $0 = replacement }
    }

    private let writer: LoggerWriterHandle

    private init() {
        writer = LoggerWriterHandle(configuration: .live)
    }

    init(configuration: LoggerWriterConfiguration) {
        writer = LoggerWriterHandle(configuration: configuration)
    }

    // MARK: - Public API

    public func debug(_ message: String, category: Category = .general) {
        record(level: .debug, message: message, category: category)
    }

    public func info(
        _ message: String,
        category: Category = .general,
        bypassCategoryFilter: Bool = false
    ) {
        record(
            level: .info,
            message: message,
            category: category,
            bypassCategoryFilter: bypassCategoryFilter
        )
    }

    public func warning(_ message: String, category: Category = .general) {
        record(level: .warning, message: message, category: category)
    }

    public func error(_ message: String, category: Category = .general) {
        record(level: .error, message: message, category: category)
    }

    public func performance(_ message: String, durationMs: Double? = nil) {
        let message =
            if let durationMs {
                "\(message) (\(String(format: "%.1f", durationMs))ms)"
            } else {
                message
            }
        record(level: .info, message: message, category: .performance)
    }

    #if DEBUG || T9_AUTO_ANCHOR_DEVICE_PREFLIGHT
        /// Writes mandatory, content-free evidence for an explicitly compiled
        /// diagnostic run even when the user-facing diagnostics preference is off.
        ///
        /// The API is absent from ordinary Release builds. It must never carry
        /// composition, candidate, host-text, or user-dictionary content.
        public func devicePreflightPerformance(
            _ message: String,
            level: Level = .info
        ) {
            record(
                level: level,
                message: message,
                category: .performance,
                bypassCategoryFilter: true
            )
        }
    #endif

    /// Requests background persistence after all events already submitted to the writer.
    ///
    /// The method intentionally does not promise synchronous durability: keyboard UI
    /// callbacks must not wait for App Group persistence.
    public func requestFlush() {
        writer.submit(.requestFlush)
    }

    /// 键盘扩展即将挂起时停止并清空延迟诊断写入。
    /// 这是生命周期屏障，不得从按键热路径调用。
    public func suspendPersistenceForExtensionLifecycle() {
        writer.suspendPersistence()
    }

    /// 键盘重新可见后允许新的诊断事件进入后台 writer。
    public func resumePersistenceForExtensionLifecycle() {
        writer.resumePersistence()
    }

    /// Submits a non-blocking clear request. The diagnostics app reads the persisted store.
    public func clearAll() {
        writer.submit(.clear)
    }

    // MARK: - Test support

    func snapshotForTesting() async -> LoggerWriterSnapshot {
        await writer.snapshot()
    }

    // MARK: - Private

    private func record(
        level: Level,
        message: String,
        category: Category,
        bypassCategoryFilter: Bool = false
    ) {
        writer.submit(
            .record(
                timestamp: Date(),
                level: level,
                category: category,
                message: message,
                bypassCategoryFilter: bypassCategoryFilter
            )
        )
    }
}
