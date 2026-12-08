import Foundation

/// PERF-106-PHASE2-001 (item 3): one immutable snapshot of the App Group
/// defaults per keyboard appearance.
///
/// `refreshCachedSettings` used to read the shared `UserDefaults` key by key,
/// and several helpers (`NineKeyReadiness.load`, the installed-family probes)
/// added more keyed reads per scheme. Every one of those reads is a cross-
/// process `cfprefsd` round trip. The snapshot takes the whole dictionary once
/// (`dictionaryRepresentation()`), after which every consumer in the same
/// appearance reads this in-memory copy — no keyed read, no file I/O on the
/// key path (ADR-0007).
///
/// Conforms to `NineKeySettingsStore` so the readiness probes can consume it
/// without changing their signatures. Writes are rejected: a snapshot is
/// read-only by contract. The stored values are restricted to `Sendable`
/// payloads (`UserDefaults`/plist types), so the struct is safely `Sendable`
/// without an `@unchecked` escape hatch (the lightweight checks ratchet that
/// annotation to zero).
public struct SettingsSnapshot: NineKeySettingsStore, Sendable {
    private let values: [String: any Sendable]

    /// Captures the current contents of `defaults`. `nil` yields an empty
    /// snapshot, which makes every lookup fall back to its default value.
    public init(defaults: UserDefaults?) {
        values = (defaults?.dictionaryRepresentation() ?? [:]).compactMapValues { $0 as? any Sendable }
    }

    public var isEmpty: Bool { values.isEmpty }
    public var count: Int { values.count }

    public func object(forKey key: String) -> Any? {
        values[key]
    }

    public func bool(forKey key: String) -> Bool {
        (values[key] as? NSNumber)?.boolValue ?? false
    }

    public func string(forKey key: String) -> String? {
        values[key] as? String
    }

    public func integer(forKey key: String) -> Int {
        (values[key] as? NSNumber)?.intValue ?? 0
    }

    public func double(forKey key: String) -> Double {
        (values[key] as? NSNumber)?.doubleValue ?? 0
    }

    public func data(forKey key: String) -> Data? {
        values[key] as? Data
    }

    /// A snapshot is immutable; a write is a programmer error and is ignored.
    public func set(_ value: Any?, forKey key: String) {
        assertionFailure("SettingsSnapshot is read-only; write through UserDefaults instead")
    }
}
