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

/// 键盘报告“自己当前真实高度”的独立信号。
///
/// 不能复用 `KeyboardPreviewNotification`：扩展自己也订阅那条通知，若用它回写真实高度，
/// 会形成「刷新预览 → 报告高度 → 再刷新」的自我循环。键盘自己改高度（例如键盘里的
/// 重置）时系统不会发 `keyboardWillChangeFrame`，页面只能靠这条通道拿到新的键盘顶。
public enum KeyboardHeightReport {
    public static let name = "com.universe-keyboard.settings-preview.keyboard-height"
    /// 真实生效行高（整数点），与 `KeyboardPreviewNotification.heightKey` 的预览值分开存。
    public static let rowHeightKey = "keyboard_settings_preview_actual_row_height"
    /// 真实键盘总高（点）。26 键与九键的 chrome 差一条 34pt 拼音路径条，
    /// 只报行高不足以让页面算出键盘顶，所以总高一起报。
    public static let totalHeightKey = "keyboard_settings_preview_actual_total_height"

    /// 写入并发出信号；两个值都没有变化时不发，避免拖动中的空转信号。
    public static func publish(rowHeight: CGFloat, totalHeight: CGFloat, defaults: UserDefaults?) {
        guard let defaults, rowHeight.isFinite, rowHeight > 0,
            totalHeight.isFinite, totalHeight > 0
        else { return }
        let rows = Int(rowHeight.rounded())
        let total = (totalHeight * 2).rounded() / 2  // 半点位精度足够，且避免浮点抖动反复发信号
        let rowsUnchanged = defaults.object(forKey: rowHeightKey) as? Int == rows
        let totalUnchanged =
            (defaults.object(forKey: totalHeightKey) as? Double).map { abs($0 - total) < 0.25 } ?? false
        if rowsUnchanged && totalUnchanged { return }
        defaults.set(rows, forKey: rowHeightKey)
        defaults.set(total, forKey: totalHeightKey)
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(name as CFString), nil, nil, true)
    }

    public static func read(defaults: UserDefaults?) -> Int? {
        defaults?.object(forKey: rowHeightKey) as? Int
    }

    public static func readTotalHeight(defaults: UserDefaults?) -> CGFloat? {
        (defaults?.object(forKey: totalHeightKey) as? Double).map { CGFloat($0) }
    }
}

/// Reads the shared signal on the main actor. The App and the extension both need it:
/// the extension refreshes its live preview, the App leaves the page after a terminal
/// in-keyboard action. `CFNotificationCenter` only delivers names, never payloads.
public final class KeyboardPreviewSignalObserver: Sendable {
    public let onChange: @MainActor @Sendable () -> Void
    /// 真正的订阅句柄。`CFNotificationCenter` 只收裸指针，所以可变生命周期
    /// 全部收在这条只读隧道里，外层只持有一个不允许改写的引用。
    private let registration: Registration

    /// 默认订阅预览信号；传入 `KeyboardHeightReport.name` 可单独订阅真实高度通道。
    public init(name: String = KeyboardPreviewNotification.name, onChange: @escaping @MainActor @Sendable () -> Void) {
        self.onChange = onChange
        self.registration = Registration(name: name, onChange: onChange)
    }

    /// 注册令牌：只持有不可变、可发送的存储属性，因此由编译器检查 `Sendable`，
    /// 不需要 `@unchecked` 的逃生口。
    private final class Registration: Sendable {
        let name: String
        let onChange: @MainActor @Sendable () -> Void

        init(name: String, onChange: @escaping @MainActor @Sendable () -> Void) {
            self.name = name
            self.onChange = onChange
            CFNotificationCenterAddObserver(
                CFNotificationCenterGetDarwinNotifyCenter(), Unmanaged.passUnretained(self).toOpaque(),
                { _, observer, _, _, _ in
                    guard let observer else { return }
                    let target = Unmanaged<Registration>.fromOpaque(observer).takeUnretainedValue()
                    Task { @MainActor [weak target] in target?.onChange() }
                },
                name as CFString, nil, .deliverImmediately)
        }

        deinit {
            CFNotificationCenterRemoveObserver(
                CFNotificationCenterGetDarwinNotifyCenter(), Unmanaged.passUnretained(self).toOpaque(),
                CFNotificationName(name as CFString), nil)
        }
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
