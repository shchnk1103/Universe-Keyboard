import CoreFoundation
import Foundation

/// Cross-process signal; preview values themselves stay in the App Group.
public enum KeyboardPreviewNotification {
    public static let name = "com.universe-keyboard.settings-preview.changed"
    public static let layoutKey = "keyboard_settings_preview_layout"
    public static let heightKey = "keyboard_settings_preview_row_height"

    public static func post() {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(name as CFString), nil, nil, true)
    }
}

/// A complete, versioned document marker shared by the app and keyboard extension.
public struct KeyboardPreviewMarker: Equatable, Sendable {
    public enum Mode: String, Sendable {
        case heightAdjustment = "height-adjustment"
        case stylePreview = "style-preview"
    }

    public let mode: Mode
    public let token: UUID

    public init(mode: Mode, token: UUID) {
        self.mode = mode
        self.token = token
    }

    public var documentText: String {
        "universe-keyboard:\(mode.rawValue):v1:\(token.uuidString)"
    }

    public static func parse(before: String?, after: String?) -> Self? {
        let document = (before ?? "") + (after ?? "")
        for mode in [Mode.heightAdjustment, .stylePreview] {
            let prefix = "universe-keyboard:\(mode.rawValue):v1:"
            guard document.hasPrefix(prefix), document.count == prefix.count + 36 else { continue }
            guard let token = UUID(uuidString: String(document.dropFirst(prefix.count))) else { return nil }
            return Self(mode: mode, token: token)
        }
        return nil
    }
}
