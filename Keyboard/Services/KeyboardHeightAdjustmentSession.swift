import Foundation
import KeyboardCore

/// A present App Group value wins. When the suite exists and the key is absent, that
/// absence is an explicit reset: the private copy is deleted instead of revived.
/// A nil suite keeps the private full-access-free path.
@MainActor
struct KeyboardHeightPreferenceStore {
    static let rowHeightKey = "keyboard_private_row_height"
    let defaults: UserDefaults
    var sharedDefaults: UserDefaults? = UserDefaults(suiteName: KeyboardViewController.appGroupID)

    func read() -> Int? {
        guard let sharedDefaults else {
            return defaults.object(forKey: Self.rowHeightKey) as? Int
        }
        if let shared = sharedDefaults.object(forKey: Self.rowHeightKey) as? Int {
            return shared
        }
        defaults.removeObject(forKey: Self.rowHeightKey)
        return nil
    }

    /// PERF-107-IOS17-P1-CACHE-001: read the App Group copy from an existing
    /// appearance snapshot instead of touching `sharedDefaults` again. Falls
    /// back to the private copy when the snapshot has no value.
    func read(sharedSnapshot: SettingsSnapshot) -> Int? {
        if let shared = sharedSnapshot.object(forKey: Self.rowHeightKey) as? Int {
            return shared
        }
        return defaults.object(forKey: Self.rowHeightKey) as? Int
    }

    func write(_ value: Int?) {
        if let value {
            defaults.set(value, forKey: Self.rowHeightKey)
            sharedDefaults?.set(value, forKey: Self.rowHeightKey)
        } else {
            defaults.removeObject(forKey: Self.rowHeightKey)
            sharedDefaults?.removeObject(forKey: Self.rowHeightKey)
        }
    }
}

/// 只接受整个文档恰好等于版本化标记；普通文字中的子串不会触发调节。
/// P4 的不可见输入承载器将使用此协议，本阶段只通过测试注入。
enum KeyboardHeightAdjustmentMarker {
    static let prefix = "universe-keyboard:height-adjustment:v1:"

    static func token(before: String?, after: String?) -> UUID? {
        guard let marker = KeyboardPreviewMarker.parse(before: before, after: after),
            marker.mode == .heightAdjustment
        else { return nil }
        return marker.token
    }
}

/// 只持久化协议 UUID 的消费记录，不保存活动会话、宿主标识或上下文文字。
/// 必须跨控制器/进程存活，否则确定后切换回来可能重放同一个页面标记。
@MainActor
struct KeyboardHeightAdjustmentTokenStore {
    static let consumedTokensKey = "keyboard_private_consumed_height_adjustment_tokens"
    let defaults: UserDefaults

    func consume(_ token: UUID) -> Bool {
        let identifier = token.uuidString
        var consumed = defaults.stringArray(forKey: Self.consumedTokensKey) ?? []
        guard !consumed.contains(identifier) else { return false }
        consumed.append(identifier)
        // 只承诺最近64个页面标记不重入，避免每次新会话无限读写历史。
        if consumed.count > 64 { consumed.removeFirst(consumed.count - 64) }
        defaults.set(consumed, forKey: Self.consumedTokensKey)
        return true
    }
}

/// 控件中立的事务：拖动只改 pending，结束才推进已应用预览；确定才产生保存意图。
struct KeyboardHeightAdjustmentSession {
    static let accessibilityStep = 5
    let token: UUID
    let documentIdentifier: UUID
    let originalSettings: KeyboardHeightSettings
    private(set) var previewSettings: KeyboardHeightSettings
    private(set) var pendingRowHeight: Int
    private(set) var resetsSavedValue = false
    private var appliedResetsSavedValue = false
    private(set) var dragMaximum: Int?

    init(
        token: UUID, documentIdentifier: UUID, originalSettings: KeyboardHeightSettings,
        previewSettings: KeyboardHeightSettings
    ) {
        self.token = token
        self.documentIdentifier = documentIdentifier
        self.originalSettings = originalSettings
        self.previewSettings = previewSettings
        pendingRowHeight = previewSettings.savedRowHeight ?? KeyboardHeightSettings.defaultRowHeight
    }

    mutating func stage(_ value: Double, maximum: Int) {
        guard value.isFinite else { return }
        if dragMaximum == nil { dragMaximum = maximum }
        pendingRowHeight = bounded(value, maximum: dragMaximum ?? maximum)
        resetsSavedValue = false
    }

    mutating func reset() {
        pendingRowHeight = KeyboardHeightSettings.defaultRowHeight
        resetsSavedValue = true
        dragMaximum = nil
    }

    /// 两种 touchUp 共用同一事务；消费后再次结束不会重排。
    mutating func endDrag(maximum: Int) -> Bool {
        guard dragMaximum != nil else { return false }
        applyPending(maximum: maximum)
        return true
    }

    mutating func cancelDrag() {
        pendingRowHeight = previewSettings.savedRowHeight ?? KeyboardHeightSettings.defaultRowHeight
        resetsSavedValue = appliedResetsSavedValue
        dragMaximum = nil
    }

    mutating func adjustAccessibility(increment: Bool, maximum: Int) {
        pendingRowHeight = bounded(
            Double(pendingRowHeight + (increment ? Self.accessibilityStep : -Self.accessibilityStep)),
            maximum: maximum)
        resetsSavedValue = false
        applyPending(maximum: maximum)
    }

    mutating func applyPending(maximum: Int) {
        pendingRowHeight = bounded(Double(pendingRowHeight), maximum: maximum)
        previewSettings.save(rowHeight: pendingRowHeight)
        appliedResetsSavedValue = resetsSavedValue
        dragMaximum = nil
    }

    func savedValue() -> Int? {
        resetsSavedValue ? nil : pendingRowHeight
    }

    private func bounded(_ value: Double, maximum: Int) -> Int {
        Int(min(Double(maximum), max(Double(KeyboardHeightSettings.minimumRowHeight), value.rounded())))
    }
}

/// 会话终态。只有 `confirmed` / `cancelled` 是用户请求，主 App 据此返回上一页；
/// 其余是页面离开、宿主换文档或键盘销毁等被动收尾。
enum KeyboardHeightAdjustmentExit: String {
    case confirmed, cancelled, pageLeft, hostChanged, windowRemoved, disappeared
}
