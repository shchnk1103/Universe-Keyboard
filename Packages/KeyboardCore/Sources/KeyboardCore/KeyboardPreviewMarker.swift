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

/// Reads the shared signal on the main actor. The App and the extension both need it:
/// the extension refreshes its live preview, the App leaves the page after a terminal
/// in-keyboard action. `CFNotificationCenter` only delivers names, never payloads.
public final class KeyboardPreviewSignalObserver: @unchecked Sendable {
    public let onChange: @MainActor @Sendable () -> Void

    public init(onChange: @escaping @MainActor @Sendable () -> Void) {
        self.onChange = onChange
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(), Unmanaged.passUnretained(self).toOpaque(),
            { _, observer, _, _, _ in
                guard let observer else { return }
                let target = Unmanaged<KeyboardPreviewSignalObserver>.fromOpaque(observer).takeUnretainedValue()
                Task { @MainActor [weak target] in target?.onChange() }
            },
            KeyboardPreviewNotification.name as CFString, nil, .deliverImmediately)
    }

    deinit {
        CFNotificationCenterRemoveObserver(
            CFNotificationCenterGetDarwinNotifyCenter(), Unmanaged.passUnretained(self).toOpaque(),
            CFNotificationName(KeyboardPreviewNotification.name as CFString), nil)
    }
}

/// Terminal record of one in-keyboard height session. The extension publishes it right
/// before it dismisses the keyboard; the App compares the token with the record it read
/// when the page appeared, so a stale (already handled) exit never pops a fresh page.
public struct KeyboardPreviewHeightExit: Equatable, Sendable {
    public static let storageKey = "keyboard_settings_preview_height_exit"
    /// Exits that answer the user (取消 / 确认) and must return to the previous page.
    /// Teardown reasons (`pageLeft`, `disappeared`, …) are not requests from the user.
    public static let pageDismissingReasons: Set<String> = ["confirmed", "cancelled"]

    public let reason: String
    public let token: UUID

    public init(reason: String, token: UUID = UUID()) {
        self.reason = reason
        self.token = token
    }

    public init?(encoded: String?) {
        guard let encoded else { return nil }
        let parts = encoded.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, let token = UUID(uuidString: String(parts[1])) else {
            return nil
        }
        self.init(reason: String(parts[0]), token: token)
    }

    public var encoded: String { "\(reason)#\(token.uuidString)" }

    /// True only for the reasons that ask the App to leave the page.
    public var dismissesPage: Bool { Self.pageDismissingReasons.contains(reason) }

    /// Writes the record (when a suite exists) and posts the Darwin signal once.
    public func publish(defaults: UserDefaults?) {
        defaults?.set(encoded, forKey: Self.storageKey)
        KeyboardPreviewNotification.post()
    }

    public static func read(defaults: UserDefaults?) -> Self? {
        Self(encoded: defaults?.string(forKey: storageKey))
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
