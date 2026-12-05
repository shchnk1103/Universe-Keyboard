import UIKit
import os

/// Counts service entry points the preview must never touch.
/// Creating or updating a preview leaves every counter at zero.
///
/// The preview surface records from whatever thread UIKit paints on while tests
/// read the totals from their own context, so the counters live behind a lock
/// instead of `@unchecked Sendable` mutable state.
public final class PreviewServiceSpy: Sendable {
    private struct Counters: Sendable {
        var rime = 0
        var network = 0
        var proxy = 0
        var pasteboard = 0
        var lifecycleObserver = 0
        var sound = 0
        var haptic = 0
        var defaults = 0
        var keyActions = 0
        var candidateActions = 0
    }

    private let counters = OSAllocatedUnfairLock(initialState: Counters())

    public init() {}

    public var rimeCalls: Int { counters.withLock { $0.rime } }
    public var networkCalls: Int { counters.withLock { $0.network } }
    public var proxyCalls: Int { counters.withLock { $0.proxy } }
    public var pasteboardCalls: Int { counters.withLock { $0.pasteboard } }
    public var lifecycleObserverCalls: Int { counters.withLock { $0.lifecycleObserver } }
    public var soundCalls: Int { counters.withLock { $0.sound } }
    public var hapticCalls: Int { counters.withLock { $0.haptic } }
    public var defaultsCalls: Int { counters.withLock { $0.defaults } }
    public var keyActions: Int { counters.withLock { $0.keyActions } }
    public var candidateActions: Int { counters.withLock { $0.candidateActions } }

    public func recordRime() { counters.withLock { $0.rime += 1 } }
    public func recordNetwork() { counters.withLock { $0.network += 1 } }
    public func recordProxy() { counters.withLock { $0.proxy += 1 } }
    public func recordPasteboard() { counters.withLock { $0.pasteboard += 1 } }
    public func recordLifecycleObserver() { counters.withLock { $0.lifecycleObserver += 1 } }
    public func recordSound() { counters.withLock { $0.sound += 1 } }
    public func recordHaptic() { counters.withLock { $0.haptic += 1 } }
    public func recordDefaults() { counters.withLock { $0.defaults += 1 } }
    public func recordKeyAction() { counters.withLock { $0.keyActions += 1 } }
    public func recordCandidateAction() { counters.withLock { $0.candidateActions += 1 } }

    public var serviceCalls: Int {
        counters.withLock {
            $0.rime + $0.network + $0.proxy + $0.pasteboard + $0.lifecycleObserver + $0.sound + $0.haptic
                + $0.defaults
        }
    }
}

/// Inert preview context. Construction does not allocate an engine, proxy, pasteboard,
/// notification observer, or defaults suite. Action closures exist only so tests can
/// prove the surface never invokes them.
public struct PreviewEnvironment: Equatable {
    public var snapshot: KeyboardPreviewSnapshot
    public var spy: PreviewServiceSpy
    public var onKey: (String) -> Void
    public var onCandidate: (String) -> Void

    public static func == (lhs: PreviewEnvironment, rhs: PreviewEnvironment) -> Bool {
        lhs.snapshot == rhs.snapshot && lhs.spy === rhs.spy
    }

    public init(snapshot: KeyboardPreviewSnapshot, spy: PreviewServiceSpy = PreviewServiceSpy()) {
        self.snapshot = snapshot
        self.spy = spy
        let recorded = spy
        onKey = { _ in recorded.recordKeyAction() }
        onCandidate = { _ in recorded.recordCandidateAction() }
    }
}
