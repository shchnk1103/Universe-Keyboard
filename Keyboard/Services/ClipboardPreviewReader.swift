import Foundation
import UIKit

/// Values returned from the worker never retain an oversized clipboard payload.
nonisolated enum ClipboardPreviewResult: Sendable, Equatable {
    case unavailable
    case denied
    case text(full: String, summary: String, isLink: Bool)
    case oversized(summary: String, utf16Length: Int, isLink: Bool)
}

nonisolated protocol ClipboardPreviewReading: Sendable {
    func read() -> ClipboardPreviewResult
    func changeCount() -> Int?
}

extension ClipboardPreviewReading {
    nonisolated func changeCount() -> Int? { nil }
}

/// The only keyboard source allowed to access the system pasteboard.
nonisolated struct ClipboardPreviewReader: ClipboardPreviewReading {
    func read() -> ClipboardPreviewResult {
        #if DEBUG
            guard !PasteSixProbeAccessGate.shared.isActive else { return .unavailable }
        #endif
        guard let text = UIPasteboard.general.string else { return .denied }
        return ClipboardPreviewFormatter.makeResult(text)
    }

    func changeCount() -> Int? {
        #if DEBUG
            guard !PasteSixProbeAccessGate.shared.isActive else { return nil }
        #endif
        return UIPasteboard.general.changeCount
    }
}

#if DEBUG
    /// All DEBUG-only probe access shares the production reader's source boundary for auditability.
    @MainActor
    protocol PasteSixProbeReading {
        var hasStrings: Bool { get }
        var changeCount: Int { get }
        func hasStringAfterSingleRead() -> Bool
        func detectProbableWebURLPatterns() async throws -> Int
        func observeChanged(_ handler: @escaping @MainActor @Sendable () -> Void) -> NSObjectProtocol
    }

    @MainActor
    struct SystemPasteSixProbePasteboard: PasteSixProbeReading {
        var hasStrings: Bool { UIPasteboard.general.hasStrings }
        var changeCount: Int { UIPasteboard.general.changeCount }
        func hasStringAfterSingleRead() -> Bool { UIPasteboard.general.string != nil }

        private static func detectPatterns() async throws -> Int {
            let patterns = try await UIPasteboard.general.detectedPatterns(for: [\.probableWebURL])
            return patterns.count
        }

        func detectProbableWebURLPatterns() async throws -> Int {
            try await Self.detectPatterns()
        }

        func observeChanged(
            _ handler: @escaping @MainActor @Sendable () -> Void
        ) -> NSObjectProtocol {
            NotificationCenter.default.addObserver(
                forName: UIPasteboard.changedNotification,
                object: nil,
                queue: .main
            ) { _ in Task { @MainActor in handler() } }
        }
    }
#endif

@MainActor
protocol PasteboardChangeObserving: AnyObject {
    func startObserving(_ handler: @escaping @MainActor () -> Void)
    func stopObserving()
}

@MainActor
final class PasteboardChangeObserver: NSObject, PasteboardChangeObserving {
    private let notificationCenter: NotificationCenter
    private var handler: (@MainActor () -> Void)?

    init(notificationCenter: NotificationCenter = .default) {
        self.notificationCenter = notificationCenter
        super.init()
    }

    func startObserving(_ handler: @escaping @MainActor () -> Void) {
        let wasObserving = self.handler != nil
        self.handler = handler
        guard !wasObserving else { return }
        notificationCenter.addObserver(
            self,
            selector: #selector(handlePasteboardChangedNotification(_:)),
            name: UIPasteboard.changedNotification,
            object: nil
        )
    }

    func stopObserving() {
        guard handler != nil else { return }
        handler = nil
        notificationCenter.removeObserver(
            self,
            name: UIPasteboard.changedNotification,
            object: nil
        )
    }

    deinit {
        notificationCenter.removeObserver(self)
    }

    @objc private func handlePasteboardChangedNotification(_ notification: Notification) {
        handler?()
    }
}

nonisolated enum ClipboardPreviewFormatter {
    static func makeResult(_ text: String) -> ClipboardPreviewResult {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .unavailable }
        let summary = String(mask(trimmed, characterCount: text.count).prefix(64))
        let length = text.utf16.count
        let url = URLComponents(string: trimmed)
        let isLink = ["http", "https"].contains(url?.scheme?.lowercased() ?? "") && url?.host != nil
        if length > 8_000 { return .oversized(summary: summary, utf16Length: length, isLink: isLink) }
        return .text(full: text, summary: summary, isLink: isLink)
    }

    private static func mask(_ text: String, characterCount: Int) -> String {
        let masked = String(localized: "••••••（\(characterCount) 字）")
        if text.contains("-----BEGIN ") || isCard(text) { return masked }
        var words: [String] = []
        for word in text.split(whereSeparator: { $0.isWhitespace }).map(String.init) {
            if let components = URLComponents(string: word),
                let scheme = components.scheme?.lowercased(),
                (scheme == "http" || scheme == "https"), let host = components.host
            {
                let displayHost = host.lowercased().hasPrefix("www.") ? String(host.dropFirst(4)) : host
                let path = components.percentEncodedPath.split(
                    separator: "/", omittingEmptySubsequences: false
                ).map { part in
                    let segment = String(part).removingPercentEncoding ?? String(part)
                    return isSensitive(segment) ? "…" : segment
                }.joined(separator: "/")
                words.append(displayHost + path)
            } else {
                if isSensitive(word) { return masked }
                words.append(word)
            }
        }
        return words.joined(separator: " ")
    }

    private static func isCard(_ value: String) -> Bool {
        let digits = value.filter { $0 != " " && $0 != "-" && $0 != "." }
        return (13...19).contains(digits.count) && digits.allSatisfy(\.isNumber)
    }

    private static func isSensitive(_ word: String) -> Bool {
        if isCard(word) { return true }
        if word.range(of: #"^[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}$"#, options: .regularExpression)
            != nil
        {
            return true
        }
        if word.range(of: #"^(?:AKIA|ASIA)[0-9A-Z]{16}$"#, options: .regularExpression) != nil {
            return true
        }
        let chars = Array(word)
        let hasLetter = chars.contains(where: \.isLetter)
        let hasDigit = chars.contains(where: \.isNumber)
        if chars.count >= 32 && hasLetter && hasDigit { return true }
        if chars.count >= 20 && hasLetter && hasDigit {
            let kinds = chars.compactMap { character -> Int? in
                if character.isLetter { return 1 }
                if character.isNumber { return 2 }
                return nil
            }
            let transitions = zip(kinds, kinds.dropFirst()).filter { $0 != $1 }.count
            if transitions >= 3 { return true }
        }
        if (8...19).contains(chars.count), hasDigit,
            chars.contains(where: \.isLowercase),
            chars.contains(where: \.isUppercase),
            chars.contains(where: { !$0.isLetter && !$0.isNumber && !"-_.".contains($0) })
        {
            return true
        }
        return false
    }
}

/// Serial worker with a revocable gate checked immediately before the getter.
nonisolated final class ClipboardPreviewGate: @unchecked Sendable {
    private let lock = NSLock()
    private var active = true
    private var started = false
    private var completedAt: UInt64?
    private let deadline: UInt64
    private let now: @Sendable () -> UInt64
    private var checksSnapshot = false
    private var expectedToken: UInt64 = 0
    private var expectedGeneration: UInt64 = 0
    private var liveEnabled = false
    private var liveFullAccess = false
    private var liveEligible = false
    private var liveGeneration: UInt64 = 0
    private var liveToken: UInt64 = 0

    init(deadline: UInt64, now: @escaping @Sendable () -> UInt64 = { DispatchTime.now().uptimeNanoseconds }) {
        self.deadline = deadline
        self.now = now
    }

    func adopt(token: UInt64, generation: UInt64, enabled: Bool, fullAccess: Bool, eligible: Bool) {
        lock.lock()
        checksSnapshot = true
        expectedToken = token
        expectedGeneration = generation
        liveToken = token
        liveGeneration = generation
        liveEnabled = enabled
        liveFullAccess = fullAccess
        liveEligible = eligible
        lock.unlock()
    }

    func updateLive(token: UInt64, generation: UInt64, enabled: Bool, fullAccess: Bool, eligible: Bool) {
        lock.lock()
        liveToken = token
        liveGeneration = generation
        liveEnabled = enabled
        liveFullAccess = fullAccess
        liveEligible = eligible
        lock.unlock()
    }

    func begin() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard active, !started, now() < deadline else { return false }
        if checksSnapshot {
            guard snapshotMatches else { return false }
        }
        started = true
        return true
    }

    func mayContinue() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return active && now() < deadline && (!checksSnapshot || snapshotMatches)
    }

    func finish(at now: UInt64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard active, started, now < deadline else { active = false; return false }
        completedAt = now
        return true
    }

    func expireNormalIfPending(deadline: UInt64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard active else { return false }
        if let completedAt, completedAt <= deadline { return false }
        active = false
        return true
    }

    func cancel() {
        lock.lock()
        active = false
        lock.unlock()
    }

    private var snapshotMatches: Bool {
        liveEnabled && liveFullAccess && liveEligible && liveGeneration == expectedGeneration
            && liveToken == expectedToken
    }
}

nonisolated final class ClipboardPreviewWorker: Sendable {
    static let shared = ClipboardPreviewWorker()
    private let queue = DispatchQueue(label: "keyboard.clipboard.preview")

    func submitVersioned(
        reader: any ClipboardPreviewReading,
        gate: ClipboardPreviewGate,
        sampleVersions: Bool,
        now: @escaping @Sendable () -> UInt64 = { DispatchTime.now().uptimeNanoseconds },
        completion: @escaping @Sendable (ClipboardPreviewResult, Int?, Int?, UInt64) -> Void
    ) {
        queue.async {
            guard gate.begin() else { return }
            let before = sampleVersions ? reader.changeCount() : nil
            guard gate.mayContinue() else { return }
            let result = reader.read()
            guard gate.mayContinue() else { return }
            let after = sampleVersions ? reader.changeCount() : nil
            let returned = now()
            guard gate.finish(at: returned) else { return }
            completion(result, before, after, returned)
        }
    }

    /// PB-013 probe：只采样一次 changeCount，与整读共用同一串行队列，保证 probe→read 先后与 gate 语义一致。
    /// gate.begin 失败（排队过久/已取消）按 fail-open 处理，回调 count=nil 由会话降级整读；
    /// 采样后 gate 已失效则直接丢弃（不回调），由会话的超时/代际纪律兜底。
    func submitProbe(
        reader: any ClipboardPreviewReading,
        gate: ClipboardPreviewGate,
        now: @escaping @Sendable () -> UInt64 = { DispatchTime.now().uptimeNanoseconds },
        completion: @escaping @Sendable (Int?, UInt64) -> Void
    ) {
        queue.async {
            guard gate.begin() else { completion(nil, now()); return }
            let count = reader.changeCount()
            guard gate.mayContinue() else { return }
            completion(count, now())
        }
    }

    func submit(
        reader: any ClipboardPreviewReading,
        gate: ClipboardPreviewGate,
        completion: @escaping @Sendable (ClipboardPreviewResult) -> Void
    ) {
        queue.async {
            guard gate.begin() else { return }
            let result = reader.read()
            completion(result)
        }
    }
}
