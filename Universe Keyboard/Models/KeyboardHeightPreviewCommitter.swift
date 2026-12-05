import CoreGraphics
import Foundation
import KeyboardCore

/// 高度预览的“提交闸门”：决定哪一次高度变化可以写 App Group 并发 Darwin 通知。
///
/// 契约（`code-r8` 冻结、r9 回归、r10 修复）：
/// - **拖动过程中一个字节都不写**。手指每帧都在动，取整后的行高大多不变；
///   即使变了也只在草稿里生效，虚线与把手照常跟着手指走（视觉实时）。
/// - **只有抬手那一次**才写 App Group 并发通知，真实键盘因此只跳一次，没有抖动。
/// - 无障碍调节是一次离散的“确认”动作，等价于抬手，按同一通道提交。
///
/// 页面原本把这段逻辑写在 SwiftUI 视图里，无法在不注入回调的前提下测到生产路径。
/// 这里把它收成一个可独立驱动的值类型，页面与测试共用同一份实现。
struct KeyboardHeightPreviewCommitter {
    /// App Group 写入与 Darwin 通知的依赖；测试可注入计数假实现。
    struct Sink {
        var write: (Int) -> Void
        var notify: () -> Void

        static let live = Sink(
            write: { rowHeight in
                UserDefaults(suiteName: universeAppGroupID)?
                    .set(rowHeight, forKey: KeyboardPreviewNotification.heightKey)
            },
            notify: { KeyboardPreviewNotification.post() })
    }

    /// 上一次已经发出去的行高。取整后的行高没变就不重复发信号。
    private(set) var postedRowHeight: Int?

    private var sink: Sink

    init(sink: Sink = .live) {
        self.sink = sink
    }

    /// 拖动中：只返回“视觉上应该显示的行高”，**不写也不发**。
    ///
    /// 返回值供页面更新草稿与虚线位置；行高不可解析时返回 `nil`，页面保持原状。
    func previewRowHeight(wellHeight: CGFloat, sceneHeight: Double, chrome: CGFloat) -> Int? {
        KeyboardAppearanceHeightDraft.rowHeight(forWell: wellHeight, sceneHeight: sceneHeight, chrome: chrome)
    }

    /// 抬手（或无障碍的一步）：唯一允许写 App Group 并发 Darwin 通知的时刻。
    ///
    /// 行高与上次相同则不重复写、也不重复发信号。
    @discardableResult
    mutating func commit(wellHeight: CGFloat, sceneHeight: Double, chrome: CGFloat) -> Int? {
        guard let rowHeight = previewRowHeight(wellHeight: wellHeight, sceneHeight: sceneHeight, chrome: chrome)
        else { return nil }
        guard postedRowHeight != rowHeight else { return rowHeight }
        postedRowHeight = rowHeight
        sink.write(rowHeight)
        sink.notify()
        return rowHeight
    }

    /// 键盘自报新高度后，忘记上一次发出去的值。
    ///
    /// 键盘里的「重置」把键盘改回 45，而页面还记着 46：下一次拖回 46 会被
    /// “值没变”挡住，键盘就永远停在 45。重置报告到达时必须把记忆同步成真实值。
    mutating func adoptReportedRowHeight(_ rowHeight: Int?) {
        postedRowHeight = rowHeight
    }
}

/// 高度预览页的**生产拖动管线**：草稿 + 提交闸门 + 场景高度。
///
/// 页面把拖动把手的三条回调直接接到这里，测试也驱动同一个类型：
/// - `dragChanged`：只改草稿（虚线与把手照常跟手），**不写 App Group、不发信号**。
/// - `dragEnded`：抬手，先收尾草稿，再走提交闸门写一次并发一次信号。
/// - `accessibilityAdjust`：一次离散确认，等价于抬手。
///
/// 把这段从 SwiftUI 视图里搬出来是为了让“拖动中不写、松手才写”这条契约
/// 能在单元测试里被**生产路径**覆盖，而不是只覆盖注入的回调桩。
struct KeyboardHeightPreviewPipeline {
    var draft: KeyboardAppearanceHeightDraft
    var committer: KeyboardHeightPreviewCommitter

    /// 屏幕高度（点）。场景变化时页面会重新喂给草稿。
    var sceneHeight: Double

    init(
        sceneHeight: Double = 0,
        draft: KeyboardAppearanceHeightDraft = KeyboardAppearanceHeightDraft(),
        committer: KeyboardHeightPreviewCommitter = KeyboardHeightPreviewCommitter()
    ) {
        self.sceneHeight = sceneHeight
        self.draft = draft
        self.committer = committer
    }

    /// 虚线与把手使用的预览高度（自窗口底边向上）。
    var previewHeight: CGFloat { draft.previewHeight }

    /// 拖动中：只更新草稿，返回当前预览高度供页面刷新指示器。
    ///
    /// **不写 App Group、不发 Darwin 通知**：手指每帧都在动，真实键盘不该跟着抖。
    @discardableResult
    mutating func dragChanged(translationY: CGFloat) -> CGFloat {
        draft.beginDrag()
        draft.updateDrag(translation: CGSize(width: 0, height: translationY), sceneHeight: sceneHeight)
        return draft.previewHeight
    }

    /// 抬手：唯一允许写 App Group 并发 Darwin 通知的时刻。
    ///
    /// 返回提交出去的行高；没有变化时提交闸门不会重复写、也不会重复发。
    @discardableResult
    mutating func dragEnded() -> Int? {
        draft.endDrag(sceneHeight: sceneHeight)
        return commit()
    }

    /// 无障碍的一步调节：一次离散的确认，按同一通道提交。
    @discardableResult
    mutating func accessibilityAdjust(increased: Bool) -> (message: String, rowHeight: Int?) {
        let message = draft.adjust(increased: increased, sceneHeight: sceneHeight)
        return (message, commit())
    }

    /// 键盘自报真实高度：草稿拉回真实高度，提交闸门同步“上一次发出去的行高”。
    mutating func adoptReportedHeight(rowHeight: Int, totalHeight: CGFloat) {
        committer.adoptReportedRowHeight(rowHeight)
        draft.adoptReportedHeight(rowHeight: rowHeight, totalHeight: totalHeight, sceneHeight: sceneHeight)
    }

    /// 提交闸门当前记住的行高；测试用来断言“重置后记忆被同步”。
    var postedRowHeight: Int? { committer.postedRowHeight }

    private mutating func commit() -> Int? {
        committer.commit(
            wellHeight: draft.wellHeight,
            sceneHeight: sceneHeight,
            chrome: draft.chrome)
    }
}
