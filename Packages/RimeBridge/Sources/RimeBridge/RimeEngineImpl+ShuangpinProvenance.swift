import Foundation
import KeyboardCore

extension RimeEngineImpl {
    /// Resolve durable provenance only when the effective route is Shuangpin.
    /// Other layouts keep their existing fallback semantics untouched.
    func resolvedShuangpinHostProvenance(
        for selection: RimeRuntimeSelection
    ) -> RimeShuangpinHostProvenance? {
        guard
            let variant = RimeShuangpinVariant.allCases.first(where: {
                $0.schemaID == selection.effectiveSchemaID
            })
        else { return nil }
        guard let defaults = UserDefaults(suiteName: RimeRuntimeSelectionBridge.appGroupID)
        else { return nil }
        let values =
            defaults.dictionaryWithValues(forKeys: [
                RimeShuangpinHostProvenance.key(for: variant)
            ]) as? [String: String]
        return RimeShuangpinHostProvenance.resolvedHost(for: variant, defaults: values ?? [:])
    }
}
