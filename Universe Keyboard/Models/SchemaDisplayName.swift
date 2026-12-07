import Foundation

/// KOS-LOCALIZE-CATALOG-001 r3: localized display names for schemas whose
/// Chinese name is owned by KeyboardCore templates. KeyboardCore is untouched;
/// the app resolves a localized display name by schema ID and falls back to the
/// original Chinese name when there is no mapping.
nonisolated func schemaDisplayName(schemaID: String, fallback: String) -> String {
    switch schemaID {
    case "double_pinyin_flypy":
        String(localized: "小鹤双拼")
    case "double_pinyin_ziranma":
        String(localized: "自然码双拼")
    default:
        fallback
    }
}
