import UIKit

/// Counts service entry points the preview must never touch.
/// Creating or updating a preview leaves every counter at zero.
public final class PreviewServiceSpy: @unchecked Sendable {
    public private(set) var rimeCalls = 0
    public private(set) var networkCalls = 0
    public private(set) var proxyCalls = 0
    public private(set) var pasteboardCalls = 0
    public private(set) var lifecycleObserverCalls = 0
    public private(set) var soundCalls = 0
    public private(set) var hapticCalls = 0
    public private(set) var defaultsCalls = 0
    public private(set) var keyActions = 0
    public private(set) var candidateActions = 0

    public init() {}

    public func recordRime() { rimeCalls += 1 }
    public func recordNetwork() { networkCalls += 1 }
    public func recordProxy() { proxyCalls += 1 }
    public func recordPasteboard() { pasteboardCalls += 1 }
    public func recordLifecycleObserver() { lifecycleObserverCalls += 1 }
    public func recordSound() { soundCalls += 1 }
    public func recordHaptic() { hapticCalls += 1 }
    public func recordDefaults() { defaultsCalls += 1 }
    public func recordKeyAction() { keyActions += 1 }
    public func recordCandidateAction() { candidateActions += 1 }

    public var serviceCalls: Int {
        rimeCalls + networkCalls + proxyCalls + pasteboardCalls + lifecycleObserverCalls + soundCalls + hapticCalls
            + defaultsCalls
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
