import KeyboardCore
import UIKit

// MARK: - Covered VoiceOver accessibility (shared: QuickMenu + expanded panel)

/// Records `accessibilityElementsHidden` for every arranged subview of `root`
/// except `keeping`, then hides each one (r3 §4.3). Returns the recorded
/// snapshots for `restoreCoveredAccessibility(_:)`.
func hideCoveredAccessibility(in root: UIStackView, keeping pathBar: UIView?) -> [(UIView, Bool)] {
    let covered = root.arrangedSubviews.filter { $0 !== pathBar }
    let snapshots = covered.map { ($0, $0.accessibilityElementsHidden) }
    for (view, _) in snapshots { view.accessibilityElementsHidden = true }
    return snapshots
}

/// Restores `accessibilityElementsHidden` from snapshots recorded by
/// `hideCoveredAccessibility(in:keeping:)`.
func restoreCoveredAccessibility(_ coveredAccessibilityViews: [(UIView, Bool)]) {
    for (view, previous) in coveredAccessibilityViews {
        view.accessibilityElementsHidden = previous
    }
}

extension KeyboardViewController {
    /// Adds semantic VoiceOver metadata without coupling accessibility text to visible key glyphs.
    func configureKeyAccessibility(_ button: UIButton, title: String, action: Selector) {
        // UIButton(type:) does not reliably run subclass initializers, and
        // image-only function keys can lose the default AX element flag.
        // The UI harness queries `XCUIElementTypeKey` via `.keyboardKey`.
        button.isAccessibilityElement = true
        button.accessibilityTraits = .keyboardKey
        button.accessibilityHint = nil
        button.accessibilityValue = nil

        switch action {
        case #selector(deleteKeyTouchUpInside(_:forEvent:)):
            button.accessibilityIdentifier = "delete"
            button.accessibilityLabel = NSLocalizedString("删除", comment: "Keyboard UI copy")
            button.accessibilityHint = NSLocalizedString("删除光标前的字符。轻点删除一个；按住可连续删除。", comment: "Keyboard UI copy")

        case #selector(toggleShift(_:)):
            button.accessibilityLabel = NSLocalizedString("大写", comment: "Keyboard UI copy")
            button.accessibilityHint = NSLocalizedString("切换单次大写或大写锁定。", comment: "Keyboard UI copy")
            button.accessibilityValue = shiftAccessibilityValue
            button.addTarget(
                self,
                action: #selector(refreshShiftAccessibilityValue(_:)),
                for: .touchUpInside
            )

        case #selector(handleInputModeList(from:with:)):
            button.accessibilityIdentifier = "nextKeyboard"
            button.accessibilityLabel = NSLocalizedString("切换键盘", comment: "Keyboard UI copy")
            button.accessibilityHint = NSLocalizedString("按住以选择其他键盘。", comment: "Keyboard UI copy")

        case #selector(toggleKeyboardPage(_:)):
            button.accessibilityLabel = NSLocalizedString("键盘页面", comment: "Keyboard UI copy")
            button.accessibilityValue = keyboardPageAccessibilityValue(for: title)
            button.accessibilityHint = String(localized: "切换到\(keyboardPageAccessibilityValue(for: title))。")

        case #selector(toggleInputMode(_:)):
            button.accessibilityLabel = NSLocalizedString("输入语言", comment: "Keyboard UI copy")
            button.accessibilityValue = inputModeAccessibilityValue(for: title)
            button.accessibilityHint = NSLocalizedString("切换中文与英文输入。", comment: "Keyboard UI copy")

        case #selector(insertSpace(_:)):
            button.accessibilityIdentifier = "space"
            button.accessibilityLabel = NSLocalizedString("空格", comment: "Keyboard UI copy")
            button.accessibilityValue = spaceAccessibilityValue(for: title)
            button.accessibilityHint = NSLocalizedString("插入空格。左右滑动可移动光标。", comment: "Keyboard UI copy")

        case #selector(insertReturn(_:)):
            button.accessibilityIdentifier = "return"
            button.accessibilityLabel = returnKeyAccessibilityLabel(for: title)
            button.accessibilityHint = String(localized: "执行\(returnKeyAccessibilityLabel(for: title))。")

        case #selector(insertKaomoji(_:)), #selector(showKaomojiCandidatesPlaceholder(_:)):
            button.accessibilityLabel = KaomojiChrome.accessibilityLabel
            button.accessibilityHint = KaomojiChrome.accessibilityHint

        default:
            button.accessibilityLabel = title
        }
    }

    @objc private func refreshShiftAccessibilityValue(_ sender: UIButton) {
        sender.accessibilityValue = shiftAccessibilityValue
    }

    private var shiftAccessibilityValue: String {
        switch controller.state.shiftState {
        case .off:
            return NSLocalizedString("关闭", comment: "Keyboard UI copy")
        case .singleUse:
            return NSLocalizedString("单次大写", comment: "Keyboard UI copy")
        case .capsLock:
            return NSLocalizedString("大写锁定", comment: "Keyboard UI copy")
        }
    }

    private func keyboardPageAccessibilityValue(for title: String) -> String {
        switch title {
        case "123":
            return NSLocalizedString("数字键盘", comment: "Keyboard UI copy")
        case "#+=":
            return NSLocalizedString("符号键盘", comment: "Keyboard UI copy")
        case "😊":
            return NSLocalizedString("表情键盘", comment: "Keyboard UI copy")
        case "ABC":
            return NSLocalizedString("字母键盘", comment: "Keyboard UI copy")
        default:
            return title
        }
    }

    private func inputModeAccessibilityValue(for title: String) -> String {
        switch title {
        case NSLocalizedString("中", comment: "Keyboard UI copy"):
            return NSLocalizedString("中文", comment: "Keyboard UI copy")
        case NSLocalizedString("英", comment: "Keyboard UI copy"):
            return NSLocalizedString("英文", comment: "Keyboard UI copy")
        default:
            return title
        }
    }

    private func spaceAccessibilityValue(for title: String) -> String? {
        switch title {
        case NSLocalizedString("拼音", comment: "Keyboard UI copy"):
            return NSLocalizedString("拼音输入", comment: "Keyboard UI copy")
        case "English":
            return NSLocalizedString("英文输入", comment: "Keyboard UI copy")
        case NSLocalizedString("选定", comment: "Keyboard UI copy"):
            return NSLocalizedString("选定首个候选词", comment: "Keyboard UI copy")
        default:
            return nil
        }
    }

    func returnKeyAccessibilityLabel(for title: String) -> String {
        switch title {
        case "go":
            return NSLocalizedString("前往", comment: "Keyboard UI copy")
        case "google", "search":
            return NSLocalizedString("搜索", comment: "Keyboard UI copy")
        case "join":
            return NSLocalizedString("加入", comment: "Keyboard UI copy")
        case "next":
            return NSLocalizedString("下一项", comment: "Keyboard UI copy")
        case "route":
            return NSLocalizedString("路线", comment: "Keyboard UI copy")
        case "send":
            return NSLocalizedString("发送", comment: "Keyboard UI copy")
        case "yahoo":
            return NSLocalizedString("雅虎搜索", comment: "Keyboard UI copy")
        case "done":
            return NSLocalizedString("完成", comment: "Keyboard UI copy")
        case "SOS":
            return NSLocalizedString("紧急呼叫", comment: "Keyboard UI copy")
        case "continue":
            return NSLocalizedString("继续", comment: "Keyboard UI copy")
        default:
            return NSLocalizedString("回车", comment: "Keyboard UI copy")
        }
    }
}
