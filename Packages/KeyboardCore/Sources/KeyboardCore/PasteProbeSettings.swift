import Foundation

/// Runtime-selectable diagnostic modes for isolating which `UIPasteboard` API
/// triggers the iOS system "Pasted" pill inside the keyboard extension.
///
/// Diagnostic-only: Release builds always resolve `.off`.
public enum PasteProbeMode: String, CaseIterable, Codable, Sendable {
    case off
    case hasStrings
    case changeCount
    case detectPatterns
    case fullRead

    public var logLabel: String {
        switch self {
        case .off: return "off"
        case .hasStrings: return "A_hasStrings"
        case .changeCount: return "B_changeCount"
        case .detectPatterns: return "C_detectPatterns"
        case .fullRead: return "D_fullRead"
        }
    }

    public var displayTitle: String {
        switch self {
        case .off: return "Off"
        case .hasStrings: return "A: hasStrings"
        case .changeCount: return "B: changeCount"
        case .detectPatterns: return "C: detectPatterns"
        case .fullRead: return "D: fullRead"
        }
    }
}

public enum PasteProbeSettings {
    public static let modeKey = "debug_paste_probe_mode"

    public static func currentMode(defaults: UserDefaults?) -> PasteProbeMode {
        #if DEBUG
            guard let raw = defaults?.string(forKey: modeKey),
                let mode = PasteProbeMode(rawValue: raw)
            else {
                return .off
            }
            return mode
        #else
            return .off
        #endif
    }
}
