import KeyboardCore
import os

/// Process-local, lock-protected sink for content-free schema-switch anchor
/// payloads (REL-105-D3A). RimeBridge emits anchors at the three D3 observation
/// points (schema_list_append decision, deployment trigger, startup selection);
/// the embedding target (main App / keyboard extension) installs a closure that
/// bridges the payload into its own v1 journal runtime. RimeBridge itself never
/// touches persistence, and a missing handler drops the event silently —
/// diagnostics availability never participates in schema switching.
public final class RimeSchemaSwitchAnchorSink: @unchecked Sendable {
    public typealias Handler =
        @Sendable (DiagnosticEvent.SchemaSwitchPayload, KeyboardCore.Logger.Level) -> Void

    private let lock = OSAllocatedUnfairLock<Handler?>(initialState: nil)

    public static let shared = RimeSchemaSwitchAnchorSink()

    private init() {}

    /// Installs (or replaces) the journal bridge. Returns the previously
    /// installed handler so tests and bootstrap code can restore it.
    @discardableResult
    public func install(_ handler: Handler?) -> Handler? {
        lock.withLock {
            let previous = $0
            $0 = handler
            return previous
        }
    }

    public func emit(_ payload: DiagnosticEvent.SchemaSwitchPayload, level: KeyboardCore.Logger.Level) {
        guard let handler = lock.withLock({ $0 }) else { return }
        handler(payload, level)
    }
}
