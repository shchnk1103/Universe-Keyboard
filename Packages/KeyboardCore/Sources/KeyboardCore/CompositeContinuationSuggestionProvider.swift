import Foundation

/// PREDICT-PHASE2-001: merges several continuation providers in priority order.
///
/// Pure Swift by design: this type must never touch the file system, Rime, or
/// any storage. The database-backed provider lives in RimeBridge; the bundled
/// JSON provider lives here. Concatenation, stable dedup (first occurrence
/// wins), and truncation are the whole contract.
public struct CompositeContinuationSuggestionProvider: ContinuationSuggestionProviding,
    Sendable
{
    private let providers: [any ContinuationSuggestionProviding]

    public init(_ providers: [any ContinuationSuggestionProviding]) {
        self.providers = providers
    }

    public func suggestions(for context: String, limit: Int = 8) -> [String] {
        guard limit > 0 else { return [] }
        var seen = Set<String>()
        var merged: [String] = []
        merged.reserveCapacity(limit)
        for provider in providers {
            for suggestion in provider.suggestions(for: context, limit: limit) {
                guard !suggestion.isEmpty, seen.insert(suggestion).inserted else { continue }
                merged.append(suggestion)
                if merged.count == limit {
                    return merged
                }
            }
        }
        return merged
    }
}
