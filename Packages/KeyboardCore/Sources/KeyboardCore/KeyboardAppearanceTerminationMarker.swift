import Foundation
import os

/// PERF-107-IOS17-P0-FIX-001 (P0-b): extension termination visibility.
///
/// The keyboard extension can be killed by the watchdog or by JetSam without
/// ever running `viewWillDisappear` or `deinit`. A log that only records the
/// graceful path therefore cannot answer the question "did the extension exit
/// normally, or did the system terminate it?".
///
/// This marker keeps one bounded, content-free record per appearance boundary
/// in a durable store (the App Group `UserDefaults` by default), so the *next*
/// cold start can pair the previous session's "appearance began" with its
/// "appearance ended" and classify the exit:
///
/// * the previous *process* is gone and it ended its last appearance
///   gracefully → normal exit;
/// * the previous *process* is gone and it began an appearance it never ended
///   → suspected abnormal termination (watchdog / JetSam);
/// * the previous process is still alive (the system merely reused the
///   extension) → not an abnormal termination.
///
/// The record carries no user text, no candidate text and no host content:
/// only a phase, a bounded reason, the process identity and a timestamp. The
/// store is a protocol so the pairing logic is unit-testable without an App
/// Group.
public enum KeyboardAppearanceTerminationPhase: String, Codable, CaseIterable, Sendable {
    /// The extension became visible.
    case appeared = "appeared"
    /// The extension's appearance ended (graceful path).
    case ended = "ended"
}

/// PERF-107-IOS17-P0-FIX-001 (P0-b): the bounded set of reasons an appearance
/// can end. The values are a closed vocabulary: the marker never records a
/// free-form reason.
public enum KeyboardAppearanceTerminationReason: String, Codable, CaseIterable, Sendable {
    /// `viewWillDisappear` ran: the keyboard was hidden by the host.
    case viewWillDisappear = "view_will_disappear"
    /// The controller was destroyed without a preceding `viewWillDisappear`.
    /// (`deinit` is a keyword, so the case carries a different name while the
    /// wire value stays the obvious one.)
    case controllerDeinit = "deinit"
}

/// PERF-107-IOS17-P0-FIX-001 (P0-b): how the *previous* session ended.
public enum KeyboardAppearanceTerminationOutcome: String, Codable, CaseIterable, Sendable {
    /// The previous process is gone and it recorded a matching "appearance ended".
    case normalExit = "normal_exit"
    /// The previous process is gone and never recorded an "appearance ended".
    case suspectedAbnormalTermination = "suspected_abnormal_termination"
    /// The previous process is still alive, or nothing was recorded yet.
    case unknown = "unknown"
}

/// PERF-107-IOS17-P0-FIX-001 (P0-b): one durable, content-free record.
public struct KeyboardAppearanceTerminationRecord: Codable, Sendable, Equatable {
    public let phase: KeyboardAppearanceTerminationPhase
    public let reason: KeyboardAppearanceTerminationReason?
    /// Identifies the extension process instance, so a "began"/"ended" pair
    /// from two different processes is never mistaken for one session.
    public let processInstanceID: String
    /// The system uptime captured once per process. Two different processes
    /// never share this value, so it is the cross-launch discriminator: a
    /// record whose uptime differs from the current one belongs to a process
    /// that is gone.
    public let processStartUptime: Double
    /// Wall-clock seconds since the epoch. Used only for the human-readable
    /// log line; the pairing itself never depends on it.
    public let timestamp: Double

    public init(
        phase: KeyboardAppearanceTerminationPhase,
        reason: KeyboardAppearanceTerminationReason?,
        processInstanceID: String,
        processStartUptime: Double,
        timestamp: Double
    ) {
        self.phase = phase
        self.reason = reason
        self.processInstanceID = processInstanceID
        self.processStartUptime = processStartUptime
        self.timestamp = timestamp
    }
}

/// PERF-107-IOS17-P0-FIX-001 (P0-b): the durable store the marker writes to.
/// `UserDefaults` (the App Group suite) satisfies it; tests use an in-memory
/// double.
public protocol KeyboardAppearanceTerminationStore: AnyObject, Sendable {
    func string(forKey key: String) -> String?
    func set(_ value: String?, forKey key: String)
}

/// PERF-107-IOS17-P0-FIX-001 (P0-b): in-memory store, used by tests and as
/// the fallback when the App Group suite is unavailable.
public final class InMemoryKeyboardAppearanceTerminationStore: KeyboardAppearanceTerminationStore {
    private let lock = OSAllocatedUnfairLock<[String: String]>(initialState: [:])

    public init() {}

    public func string(forKey key: String) -> String? {
        lock.withLock { $0[key] }
    }

    public func set(_ value: String?, forKey key: String) {
        lock.withLock { $0[key] = value }
    }
}

/// PERF-107-IOS17-P0-FIX-001 (P0-b): the process-wide uptime captured once per
/// process. A module-level `let` is initialized exactly once per process, so
/// every record written by this process carries the same value, and no two
/// processes can carry the same one.
public let keyboardAppearanceProcessStartUptime = ProcessInfo.processInfo.systemUptime

/// PERF-107-IOS17-P0-FIX-001 (P0-b): writes and pairs the extension's
/// appearance-boundary records.
///
/// Thread safety: the marker may be touched from the main actor (appearance
/// callbacks) and from `deinit` (which Swift 6 does not guarantee to run on
/// the main actor). All state is confined to one lock, and the store writes
/// are individually atomic, so a concurrent `deinit` and `viewWillDisappear`
/// cannot interleave into a torn record.
public final class KeyboardAppearanceTerminationMarker: Sendable {
    /// The App Group key that holds the last record.
    public static let storageKey = "keyboard_appearance_termination_record"

    private let store: any KeyboardAppearanceTerminationStore
    private let lock = OSAllocatedUnfairLock<KeyboardAppearanceTerminationRecord?>(initialState: nil)

    public init(store: any KeyboardAppearanceTerminationStore) {
        self.store = store
    }

    /// Builds the marker on top of an App Group suite. Returns `nil` when the
    /// suite is unavailable, so the caller can degrade to "no visibility"
    /// instead of failing the keyboard.
    public static func makeAppGroupMarker(suiteName: String) -> KeyboardAppearanceTerminationMarker? {
        guard UserDefaults(suiteName: suiteName) != nil else { return nil }
        return KeyboardAppearanceTerminationMarker(
            store: UserDefaultsKeyboardAppearanceTerminationStore(suiteName: suiteName))
    }

    /// Records that the extension became visible.
    public func recordAppearanceBegan(
        processInstanceID: String,
        processStartUptime: Double = keyboardAppearanceProcessStartUptime,
        timestamp: Double = Date().timeIntervalSince1970
    ) {
        write(
            KeyboardAppearanceTerminationRecord(
                phase: .appeared,
                reason: nil,
                processInstanceID: processInstanceID,
                processStartUptime: processStartUptime,
                timestamp: timestamp))
    }

    /// Records that the extension's appearance ended.
    public func recordAppearanceEnded(
        reason: KeyboardAppearanceTerminationReason,
        processInstanceID: String,
        processStartUptime: Double = keyboardAppearanceProcessStartUptime,
        timestamp: Double = Date().timeIntervalSince1970
    ) {
        write(
            KeyboardAppearanceTerminationRecord(
                phase: .ended,
                reason: reason,
                processInstanceID: processInstanceID,
                processStartUptime: processStartUptime,
                timestamp: timestamp))
    }

    /// The last record written by any process, or `nil` when nothing was
    /// recorded yet.
    public func lastRecord() -> KeyboardAppearanceTerminationRecord? {
        lock.withLock { $0 } ?? readPersistedRecord()
    }

    /// PERF-107-IOS17-P0-FIX-001 (P0-b): classifies the *previous* session by
    /// comparing the last record against the current process.
    ///
    /// The comparison is process-scoped on purpose:
    ///
    /// * no record at all → `.unknown`;
    /// * the record belongs to *this* process → the previous session is still
    ///   alive (the system merely reused the extension) → `.unknown`;
    /// * the record belongs to a *different* process and says "ended" →
    ///   `.normalExit`;
    /// * the record belongs to a *different* process and says "appeared" →
    ///   `.suspectedAbnormalTermination`.
    public func classifyPreviousSession(
        currentProcessStartUptime: Double = keyboardAppearanceProcessStartUptime
    ) -> KeyboardAppearanceTerminationOutcome {
        guard let record = lastRecord() else { return .unknown }
        guard record.processStartUptime != currentProcessStartUptime else {
            // The leftover belongs to the process that is still running.
            return .unknown
        }
        switch record.phase {
        case .ended: return .normalExit
        case .appeared: return .suspectedAbnormalTermination
        }
    }

    /// Drops the stored record. Used when the previous session's outcome was
    /// already reported, so the next cold start does not report it twice.
    public func clearLastRecord() {
        lock.withLock { $0 = nil }
        store.set(nil, forKey: Self.storageKey)
    }

    private func write(_ record: KeyboardAppearanceTerminationRecord) {
        lock.withLock { $0 = record }
        if let encoded = Self.encode(record) {
            store.set(encoded, forKey: Self.storageKey)
        }
    }

    private func readPersistedRecord() -> KeyboardAppearanceTerminationRecord? {
        guard let raw = store.string(forKey: Self.storageKey) else { return nil }
        return Self.decode(raw)
    }

    private static func encode(_ record: KeyboardAppearanceTerminationRecord) -> String? {
        // The record is a closed, tiny vocabulary. A hand-rolled encoding keeps
        // the marker independent of the journal's wire schema (the journal must
        // not learn a new field kind for this).
        guard let data = try? JSONEncoder().encode(record) else { return nil }
        return data.base64EncodedString()
    }

    private static func decode(_ raw: String) -> KeyboardAppearanceTerminationRecord? {
        guard let data = Data(base64Encoded: raw) else { return nil }
        return try? JSONDecoder().decode(KeyboardAppearanceTerminationRecord.self, from: data)
    }
}

/// `UserDefaults`-backed store for the marker.
public final class UserDefaultsKeyboardAppearanceTerminationStore:
    KeyboardAppearanceTerminationStore
{
    /// Only the suite name is stored: it is a `String` (Sendable), while the
    /// `UserDefaults` instance itself is a thread-safe but non-`Sendable`
    /// reference. The marker writes at appearance boundaries, so creating the
    /// handle per access is negligible and keeps the class genuinely `Sendable`.
    private let suiteName: String

    public init(suiteName: String) {
        self.suiteName = suiteName
    }

    private var defaults: UserDefaults? { UserDefaults(suiteName: suiteName) }

    public func string(forKey key: String) -> String? {
        defaults?.string(forKey: key)
    }

    public func set(_ value: String?, forKey key: String) {
        defaults?.set(value, forKey: key)
    }
}
