import CoreGraphics
import Foundation
import KeyboardCore
import KeyboardPreviewUI

/// Live state of the keyboard-height preview.
///
/// A drag only moves the on-screen preview. Storage changes when `confirm` or `reset`
/// runs. `confirm` maps the clamped preview through the synthetic `80...160` well and
/// calls `KeyboardHeightSettings.rowHeight` with the scene height at that moment.
struct KeyboardAppearanceHeightDraft {
    static let key = "keyboard_private_row_height"
    /// Draggable well range; mirrors the `80...160` well the row-height mapping expects.
    static let minimumWellHeight: CGFloat = 80
    static let maximumWellHeight: CGFloat = 160
    /// 键盘自己上报真实高度前用的 chrome 口径（九键含 34pt 拼音路径条）。
    /// 键盘一自报真实高度就换成实测 `总高 − 4×行高`（26 键无路径条时是 74）。
    static var chromeHeight: CGFloat {
        KeyboardSurfaceBudget.chromeHeight(
            verticalSpacing: KeyboardSurfaceBudget.verticalSpacing,
            groupSpacing: KeyboardSurfaceBudget.groupSpacing,
            includesPathBar: true)
    }
    static let minimumHitStripHeight: CGFloat = 44
    static let sceneHeightCapFraction: CGFloat = 0.7
    static let minimumPreviewHeight: CGFloat =
        4 * CGFloat(KeyboardHeightSettings.minimumRowHeight) + chromeHeight

    /// 当前生效的 chrome。键盘自报后与真实键盘一致，虚线/手柄才不会系统性偏出 34pt。
    private(set) var chrome: CGFloat = Self.chromeHeight

    /// Visual keyboard height. Dragging changes only this (and the derived well).
    var previewHeight: CGFloat
    /// Screen width minus `AppSpacing.screen` on each side. Drag never writes it.
    private(set) var previewWidth: CGFloat = 0
    /// Synthetic well derived from `previewHeight`. `commit` reads this value.
    var wellHeight: CGFloat
    private(set) var committedPreviewHeight: CGFloat
    private(set) var committedWellHeight: CGFloat
    private var dragStartPreviewHeight: CGFloat?
    private var hasLoadedScene = false

    var isDragging: Bool { dragStartPreviewHeight != nil }

    init() {
        previewHeight = Self.minimumPreviewHeight
        committedPreviewHeight = Self.minimumPreviewHeight
        wellHeight = Self.minimumWellHeight
        committedWellHeight = Self.minimumWellHeight
    }

    static func previewWidth(screenWidth: CGFloat) -> CGFloat {
        max(0, screenWidth - AppSpacing.screen * 2)
    }

    static func portraitUpperBound(sceneHeight: Double, chrome: CGFloat = chromeHeight) -> Double? {
        guard sceneHeight.isFinite, sceneHeight > 0 else { return nil }
        let upper = ((sceneHeight * 0.5 - Double(chrome)) / 4).rounded(.down)
        guard upper.isFinite, upper >= Double(KeyboardHeightSettings.minimumRowHeight), upper < Double(Int.max)
        else { return nil }
        return upper
    }

    /// 预览高度的可拖区间：下界是 40pt 行高，上界是行高上限（或屏高 70%）。
    static func previewBounds(sceneHeight: Double, chrome: CGFloat = chromeHeight) -> ClosedRange<CGFloat>? {
        guard let upper = portraitUpperBound(sceneHeight: sceneHeight, chrome: chrome) else { return nil }
        let minimum = 4 * CGFloat(KeyboardHeightSettings.minimumRowHeight) + chrome
        let maximum = min(4 * CGFloat(upper) + chrome, CGFloat(sceneHeight) * sceneHeightCapFraction)
        guard maximum.isFinite, maximum >= minimum else { return nil }
        return minimum...maximum
    }

    static func clampedPreview(_ height: CGFloat, sceneHeight: Double, chrome: CGFloat = chromeHeight)
        -> CGFloat?
    {
        guard height.isFinite, let bounds = previewBounds(sceneHeight: sceneHeight, chrome: chrome) else {
            return nil
        }
        return min(max(height, bounds.lowerBound), bounds.upperBound)
    }

    /// Linear map of the clamped preview onto the synthetic well `80...160`.
    static func wellHeight(forPreview preview: CGFloat, sceneHeight: Double, chrome: CGFloat = chromeHeight)
        -> CGFloat?
    {
        guard let bounds = previewBounds(sceneHeight: sceneHeight, chrome: chrome),
            let clamped = clampedPreview(preview, sceneHeight: sceneHeight, chrome: chrome)
        else { return nil }
        let span = bounds.upperBound - bounds.lowerBound
        let fraction = span > 0 ? (clamped - bounds.lowerBound) / span : 0
        return minimumWellHeight + fraction * (maximumWellHeight - minimumWellHeight)
    }

    /// 合成井 → 行高：与 `KeyboardHeightSettings.rowHeight(wellHeight:)` 同一映射，
    /// 只是行高上界按实测 chrome 算。井与预览在 `confirm` 里已经对齐，两条路径给出同一个行高。
    static func rowHeight(forWell well: CGFloat, sceneHeight: Double, chrome: CGFloat) -> Int? {
        guard well.isFinite,
            let upper = portraitUpperBound(sceneHeight: sceneHeight, chrome: chrome)
        else { return nil }
        let span = maximumWellHeight - minimumWellHeight
        let fraction = min(max((well - minimumWellHeight) / span, 0), 1)
        let floorRow = CGFloat(KeyboardHeightSettings.minimumRowHeight)
        let raw = floorRow + fraction * (CGFloat(upper) - floorRow)
        return Int(raw.rounded())
    }

    /// 预览高度 → 行高：`(preview − chrome) / 4`，夹到 `[40, upper]`。
    ///
    /// 与 `KeyboardHeightSettings.rowHeight(wellHeight:)` 同一口径（该函数的井下限 80、
    /// 上界 160 与本处 `80...160` 井一致），但用的是实测 chrome：键盘自报后两者算出的
    /// 行高相同，不再有「页面按 108、键盘按 74」的系统性 34pt 偏差。
    static func rowHeight(forPreview preview: CGFloat, chrome: CGFloat, sceneHeight: Double) -> Int? {
        guard preview.isFinite,
            let upper = portraitUpperBound(sceneHeight: sceneHeight, chrome: chrome)
        else { return nil }
        let floorRow = CGFloat(KeyboardHeightSettings.minimumRowHeight)
        let raw = (preview - chrome) / 4
        let clamped = min(max(raw, floorRow), CGFloat(upper))
        return Int(clamped.rounded())
    }

    mutating func lockWidth(screenWidth: CGFloat) {
        previewWidth = Self.previewWidth(screenWidth: screenWidth)
    }

    /// Test and legacy helper: remember a synthetic well without touching storage.
    mutating func restore(_ height: CGFloat) {
        wellHeight = height
        committedWellHeight = height
    }

    /// First usable scene, and any later scene while the preview is committed, loads the
    /// saved row. An uncommitted drag is only reclamped.
    mutating func adoptScene(sceneHeight: Double, defaults: UserDefaults?) {
        guard Self.previewBounds(sceneHeight: sceneHeight, chrome: chrome) != nil else { return }
        if !hasLoadedScene || !hasUncommittedPreview {
            restoreSaved(sceneHeight: sceneHeight, defaults: defaults)
            hasLoadedScene = true
            return
        }
        reclamp(sceneHeight: sceneHeight)
    }

    private var hasUncommittedPreview: Bool {
        abs(previewHeight - committedPreviewHeight) > 0.5
    }

    mutating func beginDrag() {
        if dragStartPreviewHeight == nil { dragStartPreviewHeight = previewHeight }
    }

    /// Vertical component only. Horizontal translation is ignored. Never writes storage.
    mutating func updateDrag(translation: CGSize, sceneHeight: Double) {
        guard let start = dragStartPreviewHeight else { return }
        let proposed = start - translation.height
        applyPreview(proposed, sceneHeight: sceneHeight)
    }

    /// Finger-up ends the gesture and reclamps. It does not write.
    mutating func endDrag(sceneHeight: Double) {
        dragStartPreviewHeight = nil
        reclamp(sceneHeight: sceneHeight)
    }

    /// Accessibility step. Returns the only phrases the hit strip is allowed to speak.
    mutating func adjust(increased: Bool, sceneHeight: Double) -> String {
        let before = previewHeight
        let proposed = before + (increased ? 8 : -8)
        applyPreview(proposed, sceneHeight: sceneHeight)
        return KeyboardHeightAdjustmentAnnouncement.message(before: before, after: previewHeight, increased: increased)
    }

    /// Writes the resolved row height, or restores the last committed preview.
    @discardableResult
    mutating func confirm(sceneHeight: Double, defaults: UserDefaults?) -> Bool {
        dragStartPreviewHeight = nil
        guard let well = Self.wellHeight(forPreview: previewHeight, sceneHeight: sceneHeight, chrome: chrome),
            let clamped = Self.clampedPreview(previewHeight, sceneHeight: sceneHeight, chrome: chrome)
        else {
            restoreCommitted()
            return false
        }
        previewHeight = clamped
        wellHeight = well
        return commit(sceneHeight: sceneHeight, defaults: defaults)
    }

    /// Restores the last committed preview. Caller pops. No write.
    mutating func cancel() {
        dragStartPreviewHeight = nil
        restoreCommitted()
    }

    /// Removes the App Group key. Does not write `45` or any other row height.
    mutating func reset(defaults: UserDefaults?) {
        defaults?.removeObject(forKey: Self.key)
    }

    /// Confirms the height-reset sheet. Writes only by removing the existing key once.
    /// A nil suite or geometry that cannot form a preview leaves storage and the committed preview untouched.
    @discardableResult
    mutating func confirmReset(sceneHeight: Double, sceneWidth: CGFloat, defaults: UserDefaults?) -> Bool {
        guard let defaults, sceneWidth > 0, Self.previewBounds(sceneHeight: sceneHeight, chrome: chrome) != nil
        else { return false }
        if defaults.object(forKey: Self.key) != nil {
            reset(defaults: defaults)
        }
        var reloaded = KeyboardAppearanceHeightDraft()
        reloaded.chrome = chrome  // 重置只改行高，不把已经实测过的 chrome 打回默认口径
        reloaded.lockWidth(screenWidth: sceneWidth)
        reloaded.adoptScene(sceneHeight: sceneHeight, defaults: defaults)
        self = reloaded
        return true
    }

    /// Commits the current preview height as a row height. Returns false when geometry or the
    /// suite is rejected. 用实测 chrome 直接由预览高度推行高，键盘拿到的总高与虚线位置一致。
    @discardableResult
    mutating func commit(sceneHeight: Double, defaults: UserDefaults?) -> Bool {
        guard let defaults,
            let value = Self.rowHeight(forWell: wellHeight, sceneHeight: sceneHeight, chrome: chrome)
        else {
            restoreCommitted()
            return false
        }
        defaults.set(value, forKey: Self.key)
        committedWellHeight = wellHeight
        committedPreviewHeight = previewHeight
        hasLoadedScene = true
        return true
    }

    /// 采纳键盘自报的真实高度（键盘里的重置、无障碍调节等），把草稿拉回真实键盘高度。
    ///
    /// 先用 `总高 − 4×行高` 校正 chrome（26 键 74 / 九键含路径条 108），再按行高重算预览。
    /// chrome 校正很关键：只按行高重算而沿用旧 chrome 时，虚线会系统性差出一条路径条的高度。
    ///
    /// 只在不是拖动时采纳：拖动中草稿归手指所有，外部报告只会在抬手后的下一次布局到达。
    /// 采纳同时刷新 committed 值，避免下一次 `adoptScene` 把这看成「未提交的改动」。
    mutating func adoptReportedHeight(rowHeight: Int, totalHeight: CGFloat, sceneHeight: Double) {
        guard dragStartPreviewHeight == nil, rowHeight > 0,
            totalHeight.isFinite, totalHeight > 0
        else { return }
        let measured = totalHeight - 4 * CGFloat(rowHeight)
        guard measured.isFinite, measured >= 0, abs(measured - chrome) > 0.5 else {
            adoptSavedRow(rowHeight, sceneHeight: sceneHeight)
            return
        }
        chrome = measured
        adoptSavedRow(rowHeight, sceneHeight: sceneHeight)
    }

    /// 按行高重算预览（不校正 chrome）；`adoptReportedHeight` 与测试共用。
    mutating func adoptSavedRow(_ row: Int, sceneHeight: Double) {
        guard dragStartPreviewHeight == nil,
            let mapped = Self.mapping(forSavedRow: row, sceneHeight: sceneHeight, chrome: chrome)
        else { return }
        guard abs(mapped.preview - previewHeight) > 0.5 else { return }
        previewHeight = mapped.preview
        committedPreviewHeight = mapped.preview
        wellHeight = mapped.well
        committedWellHeight = mapped.well
        hasLoadedScene = true
    }

    /// 行高 → 预览高度/合成井的唯一映射：`restoreSaved` 与 `adoptSavedRow` 共用，
    /// 两条路径必须给出同一个预览高度，否则指示器会离键盘顶差出几点。
    static func mapping(forSavedRow row: Int, sceneHeight: Double, chrome: CGFloat = chromeHeight)
        -> (preview: CGFloat, well: CGFloat)?
    {
        guard let bounds = previewBounds(sceneHeight: sceneHeight, chrome: chrome),
            let upper = portraitUpperBound(sceneHeight: sceneHeight, chrome: chrome)
        else { return nil }
        let floorRow = Double(KeyboardHeightSettings.minimumRowHeight)
        let fraction =
            upper <= floorRow
            ? 0
            : min(max((Double(row) - floorRow) / (upper - floorRow), 0), 1)
        let well = minimumWellHeight + CGFloat(fraction) * (maximumWellHeight - minimumWellHeight)
        let span = bounds.upperBound - bounds.lowerBound
        let preview =
            bounds.lowerBound + ((well - minimumWellHeight) / (maximumWellHeight - minimumWellHeight)) * span
        return (preview, well)
    }

    private mutating func restoreSaved(sceneHeight: Double, defaults: UserDefaults?) {
        let saved = (defaults?.object(forKey: Self.key) as? Int) ?? KeyboardHeightSettings.defaultRowHeight
        guard let mapped = Self.mapping(forSavedRow: saved, sceneHeight: sceneHeight, chrome: chrome)
        else { return }
        previewHeight = mapped.preview
        committedPreviewHeight = mapped.preview
        wellHeight = mapped.well
        committedWellHeight = mapped.well
    }

    private mutating func reclamp(sceneHeight: Double) {
        applyPreview(previewHeight, sceneHeight: sceneHeight)
    }

    private mutating func applyPreview(_ proposed: CGFloat, sceneHeight: Double) {
        guard let clamped = Self.clampedPreview(proposed, sceneHeight: sceneHeight, chrome: chrome),
            let well = Self.wellHeight(forPreview: clamped, sceneHeight: sceneHeight, chrome: chrome)
        else { return }
        previewHeight = clamped
        wellHeight = well
    }

    private mutating func restoreCommitted() {
        previewHeight = committedPreviewHeight
        wellHeight = committedWellHeight
    }
}

enum KeyboardHeightAdjustmentAnnouncement {
    static let raised = "已调高"
    static let lowered = "已调低"
    static let boundary = "已到边界"

    static func message(before: CGFloat, after: CGFloat, increased: Bool) -> String {
        if before == after { return boundary }
        return increased ? raised : lowered
    }
}

enum KeyboardStyleSettingsSegment: Int, Equatable {
    case candidateSize = 0
    case keyStyle = 1
}

enum KeyboardAppearanceRouting {
    /// A missing anchor on the font destination preselects candidate size.
    /// Key-style anchors preselect that segment.
    static func segment(for anchor: String?) -> KeyboardStyleSettingsSegment {
        switch anchor {
        case "style.keys", "style.size", "style.bold", "style.case":
            return .keyStyle
        default:
            return .candidateSize
        }
    }

    static func scrollTarget(for anchor: String?) -> String? {
        switch anchor {
        case "style.keys", "style.size", "style.bold", "style.case", "appearance.height":
            return anchor
        default:
            return nil
        }
    }
}

/// Local preview choice. Selecting a layout must not write the App Group layout keys.
struct KeyboardLayoutPreviewSelection: Equatable {
    var layout: KeyboardLayoutStyle

    static func loaded(from defaults: UserDefaults?) -> KeyboardLayoutStyle {
        KeyboardLayoutStyle.resolve(defaults?.string(forKey: KeyboardLayoutSettingsKey.layoutStyle))
    }

    mutating func selectPreview(_ layout: KeyboardLayoutStyle) {
        self.layout = layout
    }
}

enum KeyboardPreviewCopy {
    static let heightTitle = "键盘高度"
    static let styleTitle = "候选字大小与字符键样式"
    static let hubTitle = "键盘外观"
    static let reset = "重置"
    static let cancel = "取消"
    static let confirm = "确认"
    static let reopenMarker = "重新打开调节键盘"
    static let composition = "ni hao"
    static let candidates = ["你", "好", "你好"]
    static let previewLayoutTitle = "预览键盘"
    static let previewTwentySix = "26 键"
    static let previewNine = "九宫格"
    static let caseChinese26 = "中文 26 键键面显示"
    static let caseChinese9 = "中文九宫格键面显示"
    static let caseEnglish26 = "英文 26 键键面显示"
    static let candidateSegment = "候选字大小"
    static let keySegment = "字符键样式"
    static let bold = "加粗"
    static let resetSheetTitle = "重置键盘高度？"
    static let resetSheetMessage = "将键盘高度恢复为默认值。"
    static let resetSheetConfirm = "确认重置"
    static let resetSucceeded = "已重置键盘高度"
    static let resetUnavailable = "暂时无法重置键盘高度"

    static var heightPagePhrases: [String] {
        [
            reset, cancel, confirm, resetSheetTitle, resetSheetMessage, resetSheetConfirm, resetSucceeded,
            resetUnavailable, KeyboardHeightAdjustmentAnnouncement.raised, KeyboardHeightAdjustmentAnnouncement.lowered,
            KeyboardHeightAdjustmentAnnouncement.boundary, heightTitle, reopenMarker,
        ]
    }
}

enum KeyboardPreviewCatalog {
    static let heightRows: [[String]] = [
        ["q", "w", "e", "r", "t", "y", "u", "i", "o", "p"],
        ["a", "s", "d", "f", "g", "h", "j", "k", "l"],
        ["⇧", "z", "x", "c", "v", "b", "n", "m", "⌫"],
        ["中", "符", "空格", "回车"],
    ]

    static let twentySixRows: [[String]] = [
        ["q", "w", "e", "r", "t", "y", "u", "i", "o", "p"],
        ["a", "s", "d", "f", "g", "h", "j", "k", "l"],
        ["z", "x", "c", "v", "b", "n", "m"],
        ["中", "空格", "回车"],
    ]

    static let nineKeyRows: [[String]] = [
        ["符", "ABC", "DEF", "⌫"],
        ["GHI", "JKL", "MNO", "表情"],
        ["中", "PQRS", "TUV", "WXYZ"],
        ["空格", "回车"],
    ]

    static let pathSegments = ["ni", "hao"]

    static func keyfaces(layout: KeyboardLayoutStyle, style: CharacterKeyStyle) -> [[String]] {
        let rows = layout == .nineKey ? nineKeyRows : twentySixRows
        return rows.map { row in
            row.map { title in
                guard isLatin(title) else { return title }
                let kind: CharacterKeyStyle.Layout = layout == .nineKey ? .chinese9 : .chinese26
                return style.displayTitle(title, layout: kind, shifted: false)
            }
        }
    }

    /// English 26-key case, shown on the 26-key preview so that picker restyles it too.
    static func englishSample(style: CharacterKeyStyle) -> String {
        style.displayTitle("a", layout: .english26, shifted: false)
    }

    static func isLatin(_ title: String) -> Bool {
        !title.isEmpty
            && title.unicodeScalars.allSatisfy { scalar in
                (65...90).contains(scalar.value) || (97...122).contains(scalar.value)
            }
    }
}
