import KeyboardCore
import KeyboardPreviewUI
import UIKit

/// 样式预览的实时刷新。设置页每次改一个数值就发一次 Darwin 通知，这里必须
/// **就地**把新字号画到已有键帽上：
///
/// - 候选字号只重配候选栏的字体快照，键帽完全不动（human-verify #7）；
/// - 字符键字号 / 加粗 / 大小写直接在现有按钮上换字体与标题，不重建视图树，
///   因此不会闪（human-verify #8）；
/// - 只有预览版式（26 键 ↔ 九宫格）真的变了才重建，因为那是结构性变化。
extension KeyboardViewController {
    func refreshStylePreviewInPlace() {
        let layout = KeyboardLayoutStyle.resolve(
            sharedDefaults?.string(forKey: KeyboardPreviewNotification.layoutKey))
        let updatedStyle = CharacterKeyStyle(defaults: sharedDefaults)
        characterKeyStyleNeedsRead = false
        if layout != previewedLayoutStyle {
            if updatedStyle != characterKeyStyle { characterKeyStyle = updatedStyle }
            candidateFontNeedsRead = true
            reloadKeyboard()
            return
        }
        if updatedStyle != characterKeyStyle {
            characterKeyStyle = updatedStyle
            applyCharacterKeyStyleInPlace()
        }
        refreshPreviewCandidateFont()
    }

    /// 候选字号没变就不碰候选栏：键帽不会因为一次候选字号通知被重画。
    private func refreshPreviewCandidateFont() {
        let settings = CandidateFontSettings(
            savedValue: sharedDefaults?.object(forKey: CandidateFontSettings.storageKey))
        guard candidateFontNeedsRead || settings != candidateFontSnapshot.settings else { return }
        candidateFontNeedsRead = true
        prepareCandidateFontForAppearance()
    }

    /// 就地重排已有键帽的字号、字重与字母大小写。
    ///
    /// 标题只对“由 `CharacterKeyStyle` 推导”的字母类键面改写；`中/英`、`123/ABC`、
    /// `空格` 这类跟随运行状态的标题仍由各自的状态回调维护，不能被一次字体刷新改回旧值。
    func applyCharacterKeyStyleInPlace() {
        let metrics = keyboardKeyMetrics
        for button in keyButtonsInKeyboardHierarchy() {
            guard let style = keyStyle(for: button) else { continue }
            KeyboardKeyStyler.apply(style, to: button, metrics: metrics, traits: traitCollection)
            guard let face = button.appliedKeyFace else { continue }
            if let weight = face.fontWeight {
                let pointSize = button.titleLabel?.font.pointSize ?? metrics.functionPointSize
                button.titleLabel?.font = .systemFont(ofSize: pointSize, weight: weight)
            }
            if let layout = face.layout {
                button.setTitle(
                    characterKeyStyle.displayTitle(face.title, layout: layout, shifted: isShiftActive),
                    for: .normal)
            }
        }
    }

    /// 深度优先收集现有键帽；遍历期间只读视图树，不触发重建。
    private func keyButtonsInKeyboardHierarchy() -> [KeyboardKeyButton] {
        var found: [KeyboardKeyButton] = []
        var pending: [UIView] = [rootStack]
        while let next = pending.popLast() {
            if let key = next as? KeyboardKeyButton { found.append(key) }
            pending.append(contentsOf: next.subviews)
        }
        return found
    }
}
