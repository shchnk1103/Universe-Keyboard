# 代码地图（CODE_MAP）

> 用途：给 PM 和新接手者粗看设计范围与代码归属（代码在哪、入口、不变量、归哪个测试），不是实现说明；实现细节以代码与测试为准。
> 维护规则：代码类任务收尾时，如改动或摸清了某个模块的结构、入口、不变量或测试归属，就在对应小节补充或修正；没有对应小节就新建一节，并在「未覆盖」里删去同名行（条款见 `docs/kos/pm-packet-clauses.md`「知识库更新（代码类任务包用）」）。
> 不放日期状态快照与任务进度（沿用 `docs/PROJECT_CONTEXT.md` 的维护规则）；不写行号，只写文件路径与函数 / 类型名（行号会过期）。出处写在行内；推断写「推断」，查不到写 UNKNOWN。

## 总览

| 模块 | 职责（一句） | 目录 | 对应测试目录 |
|---|---|---|---|
| 主 App | SwiftUI 主程序，负责键盘设置、RIME 部署与反馈配置（出处 `docs/PROJECT_CONTEXT.md`） | `Universe Keyboard/` | `UniverseKeyboardTests/`、`UniverseKeyboardUITests/` |
| 键盘扩展 | 在其它 App 中出现的键盘，UIKit（`UIInputViewController`）实现；业务逻辑交给 KeyboardCore 的 `KeyboardController`（出处 `docs/PROJECT_CONTEXT.md`） | `Keyboard/` | `KeyboardTests/`、`KeyboardExtensionTests/`、`KeyboardLayoutIntegrationTests/` |
| KeyboardCore | 纯逻辑、可测试的本地 Swift Package；`KeyboardController` 是中心状态机，`handle` 为唯一入口（出处 `docs/PROJECT_CONTEXT.md`） | `Packages/KeyboardCore/` | `Packages/KeyboardCore/Tests/KeyboardCoreTests/` |
| RimeBridge | RIME 生产桥接代码（ObjC 封装 librime C API + Swift 会话引擎与 App 侧部署 API）（出处 `docs/PROJECT_CONTEXT.md`） | `Packages/RimeBridge/` | `Packages/RimeBridge/Tests/RimeBridgeTests/`；macOS 校验工具 `Packages/RimeBridge/TestTool/` |
| EnvironmentDigestTool | 非 shipping、只读的环境摘要工程工具（出处 `Packages/EnvironmentDigestTool/README.md`） | `Packages/EnvironmentDigestTool/` | `Packages/EnvironmentDigestTool/Tests/EnvironmentDigestTests/` |

测试 target（职责出处：前四个见 `docs/PROJECT_CONTEXT.md`，后两个见所列文件的类型注释）：

| 测试目录 | 职责（一句） |
|---|---|
| `RimeBridgeTests` 即 `Packages/RimeBridge/Tests/RimeBridgeTests/` | iOS Simulator 上的 RIME 桥接包测试 |
| `UniverseKeyboardTests/` | 由主 App 承载的主 App 单元测试 |
| `KeyboardTests/` | 不启动扩展 UI 的键盘合同 / 单元测试 |
| `UniverseKeyboardUITests/` | XCUITest 可行性探针（工具用途，本身不是产品或性能证据） |
| `KeyboardLayoutIntegrationTests/` | 用真实生产 Controller 与视图、跳过 bootstrap 的无宿主集成测试（出处 `KeyboardLayoutIntegrationTests/T9AdaptiveRowTests.swift`；推广到整个 target 为推断） |
| `KeyboardExtensionTests/` | 生产适配层 + 真实 Core 状态与 UIKit 控件的测试，不是真实扩展 Controller（出处 `KeyboardExtensionTests/T9RecoveryPresentationAdapterTests.swift`；推广到整个 target 为推断） |

## T9 拼音路径（拼音栏与「选拼音」）

**职责**：九键中文输入时，在候选栏上方显示当前焦点音节的拼音选择（compact paths）；用户可直接点选某个拼音，或按「选拼音」键在当前焦点内依次切换。状态由 KeyboardCore 持有，键盘扩展只渲染与转发动作（出处 `Packages/KeyboardCore/Sources/KeyboardCore/T9PinyinPath.swift` 类型注释、`docs/KEYBOARD_LAYOUT.md`）。

**关键文件**
- `Packages/KeyboardCore/Sources/KeyboardCore/T9PinyinPath.swift` — 拼音栏状态、可用性与窗口类型，以及从 RIME 注释提取 / 校验路径的工具。
- `Packages/KeyboardCore/Sources/KeyboardCore/T9PathViewport.swift` — 拼音栏视口偏移的纯函数 `T9PathViewport`（不依赖 UIKit；由 `Keyboard/Views/T9PinyinPathBarView.swift` 调用；测试 `Packages/KeyboardCore/Tests/KeyboardCoreTests/T9PathViewportTests.swift`）。
- `Packages/KeyboardCore/Sources/KeyboardCore/T9PinyinLocalPathCatalog.swift` — 路径值类型、展示快照类型与本地音节目录查询。
- `Packages/KeyboardCore/Sources/KeyboardCore/T9PinyinSyllableCatalog.generated.swift` — 生成的音节目录数据（生成脚本 `scripts/generate_t9_pinyin_syllable_catalog.py`）。
- `Packages/KeyboardCore/Sources/KeyboardCore/KeyboardController+T9PinyinPath.swift` — 选拼音循环、直接点选、状态重建、快照恢复与回滚的控制器逻辑。
- `Packages/KeyboardCore/Sources/KeyboardCore/KeyboardAction.swift` — 拼音栏相关动作枚举。
- `Packages/KeyboardCore/Sources/KeyboardCore/KeyboardState.swift` — 在键盘状态里挂载拼音栏状态。

**入口函数与状态**
- 动作：`selectT9PinyinPath`、`cycleT9PinyinPath` — `Packages/KeyboardCore/Sources/KeyboardCore/KeyboardAction.swift`；由 `handle` 分派 — `Packages/KeyboardCore/Sources/KeyboardCore/KeyboardController.swift`。
- 状态类型：`T9PinyinPathState`（字段如 `compactPaths`、`selectedPath`、`focusedSegmentIndex`、`confirmedSegmentValues`、`lockedLetterPrefix`、`retainedChoiceSourceRawInput`）、`T9PinyinPathAvailability`、`T9PinyinPathWindow`、`T9PinyinPathExtractor` — `Packages/KeyboardCore/Sources/KeyboardCore/T9PinyinPath.swift`。
- 路径与快照类型：`T9PinyinPath`、`T9PinyinPathKind`、`T9CompositionPresentationSnapshot`、`T9PinyinLocalPathCatalog` — `Packages/KeyboardCore/Sources/KeyboardCore/T9PinyinLocalPathCatalog.swift`。
- 状态挂载：`t9PinyinPathState` — `Packages/KeyboardCore/Sources/KeyboardCore/KeyboardState.swift`。
- 选拼音循环：`handleCycleT9PinyinPath` — `Packages/KeyboardCore/Sources/KeyboardCore/KeyboardController+T9PinyinPath.swift`。
- 直接点选：`handleSelectT9PinyinPath`（内部带 `autoAdvance` 参数；点选为 true，循环为 false）、`confirmFocusedT9SegmentAndAdvance` — `Packages/KeyboardCore/Sources/KeyboardCore/KeyboardController+T9PinyinPath.swift`。
- 状态重建：`refreshT9PinyinPathState`、`applyT9PinyinPathStateFromNewRimeOutput`、`rebuildT9PinyinPathStateIfComposing`、`clearT9PinyinPathState` — `Packages/KeyboardCore/Sources/KeyboardCore/KeyboardController+T9PinyinPath.swift`。
- 快照恢复与回滚：`restoreRetainedChoiceSnapshot`、`restoreSegmentFocusSnapshot`、`rollbackT9PinyinRefinement` — `Packages/KeyboardCore/Sources/KeyboardCore/KeyboardController+T9PinyinPath.swift`。
- 删除恢复预选快照：在已选中的拼音后追加一个数字时，`T9PinyinPathState` 的 `selectedDigitUndo`（类型 `T9SelectedDigitUndo`）记下追加前的输入、拼音栏与选中项；随后的删除由 `handleT9CompositionIdentityDeleteIfNeeded` 恢复到追加前的输入与预选 — `Packages/KeyboardCore/Sources/KeyboardCore/T9PinyinPath.swift`、`Packages/KeyboardCore/Sources/KeyboardCore/KeyboardController+T9PinyinPath.swift`（测试 `testCycleSelectionAppendDigitDeleteRestoresPreview` — `Packages/KeyboardCore/Tests/KeyboardCoreTests/T9PinyinPathTests.swift`）。
- 对外查询：`t9PinyinPathAvailability`、`hasSelectableT9PinyinPaths`、`t9CompositionPresentationSnapshot`、`t9PinyinPathWindow` — `Packages/KeyboardCore/Sources/KeyboardCore/KeyboardController+T9PinyinPath.swift`。

**已有断言守住的不变量**（测试文件 `Packages/KeyboardCore/Tests/KeyboardCoreTests/T9PinyinPathTests.swift`，除非另注）
- 选拼音按 first / next / wrap 依次选中，且不产生上屏文本：`testCycleSelectsMThenNThenOAndWrapsWhileRetainingChoices` — `Packages/KeyboardCore/Tests/KeyboardCoreTests/T9PinyinPathTests.swift`。
- 选拼音只改临时选中，不确认音节、不推进焦点：`testSelectPinyinCyclesWithoutConfirmingSegment`、`testSelectPinyinSwitchesTentativeValueWithoutAdvancingSegment` — `Packages/KeyboardCore/Tests/KeyboardCoreTests/T9PinyinPathTests.swift`。
- 连续按选拼音两轮，compact 顺序不变、选中与候选跟随：`testConsecutiveSelectPinyinKeepsCompactOrderAcrossTwoLoops` — `Packages/KeyboardCore/Tests/KeyboardCoreTests/T9PinyinPathTests.swift`。
- 直接点选完整音节且后面还有数字时，确认并推进到下一音节：`testDirectCompleteSyllableTapAdvancesWhenRemainingSlotsExist` — `Packages/KeyboardCore/Tests/KeyboardCoreTests/T9PinyinPathTests.swift`。
- 点选字母前缀只锁定、不推进：`testSelectedLetterPrefixOnMultiDigitFocusLocksWithoutAdvancing` — `Packages/KeyboardCore/Tests/KeyboardCoreTests/T9PinyinPathTests.swift`；`testPrefixBLocksWithoutAdvancingFocus` — `Packages/KeyboardCore/Tests/KeyboardCoreTests/T9PinyinCatalogTests.swift`。
- 重复点选已覆盖全部数字的路径不推进、不上屏：`testRepeatedWholePathTapDoesNotAdvanceSegmentOrCommit` — `Packages/KeyboardCore/Tests/KeyboardCoreTests/T9PinyinPathTests.swift`。
- 循环中细化失败时回滚到原选中与保留选项：`testCycleFailureRollsBackRetainedChoicesAndSelection` — `Packages/KeyboardCore/Tests/KeyboardCoreTests/T9PinyinPathTests.swift`。
- 未发出（未展示过）的路径即使兼容也被拒绝：`testCompatibleButUnissuedPathRejected` — `Packages/KeyboardCore/Tests/KeyboardCoreTests/T9PinyinPathTests.swift`；旧 revision 的点选被拒绝：`testStaleCompositionRevisionPathSelectionIsRejected` — `Packages/KeyboardCore/Tests/KeyboardCoreTests/T9PresentationSnapshotContractTests.swift`。
- 上屏、切换输入模式等生命周期事件清空拼音栏状态：`testLifecycleClearsPathState`、`testCandidateCommitClearsPathState` — `Packages/KeyboardCore/Tests/KeyboardCoreTests/T9PinyinPathTests.swift`。
- 过期窗口的扩展请求被丢弃：`testPathWindowGenerationGuardDropsStaleExtend` — `Packages/KeyboardCore/Tests/KeyboardCoreTests/T9PinyinPathTests.swift`。
- 展示快照把路径、候选、preedit 与分页绑定到同一 revision：`testSnapshotBindsPathsCandidatesPreeditAndPagingToOneRevision` — `Packages/KeyboardCore/Tests/KeyboardCoreTests/T9PresentationSnapshotContractTests.swift`。

**键盘扩展里的渲染与转发**
- `Keyboard/Views/T9PinyinPathBarView.swift` — 拼音栏视图 `T9PinyinPathBarView`（含 `T9PinyinPathBarCell`、`setPaths`）。
- `Keyboard/Controllers/KeyboardViewController+T9PinyinPath.swift` — 选拼音按键处理 `t9SelectPinyin`（发 `cycleT9PinyinPath`）、拼音栏点选 `handleT9PinyinPathButton`（发 `selectT9PinyinPath`）、`applyT9PresentationSnapshot`、`updateSelectPinyinButtonAvailability`、展开面板 `presentPinyinPathExpandedPanel`。
- `Keyboard/Controllers/KeyboardViewController+Rows.swift` — 创建「选拼音」按键并绑定 `t9SelectPinyin`。

**对应测试文件**
- `Packages/KeyboardCore/Tests/KeyboardCoreTests/T9PinyinPathTests.swift`
- `Packages/KeyboardCore/Tests/KeyboardCoreTests/T9PinyinCatalogTests.swift`
- `Packages/KeyboardCore/Tests/KeyboardCoreTests/T9PresentationSnapshotContractTests.swift`
- `KeyboardLayoutIntegrationTests/T9AdaptiveRowTests.swift`（拼音栏行的显示与收起，使用 `T9PinyinPathBarView`）
- `KeyboardExtensionTests/T9RecoveryPresentationAdapterTests.swift`（恢复期间对选拼音等控件的阻断）

**未覆盖 / UNKNOWN**
- 键盘扩展侧「选拼音」按键处理 `t9SelectPinyin` 与 `handleT9PinyinPathButton`（`Keyboard/Controllers/KeyboardViewController+T9PinyinPath.swift`）是否有直接单元测试：UNKNOWN（本次未找到直接调用它们的测试）。
- 展开面板（`presentPinyinPathExpandedPanel` — `Keyboard/Controllers/KeyboardViewController+T9PinyinPath.swift`，及加载更多）的断言归属：UNKNOWN。
- 与 Partial Commit、删除恢复、T9 身份（`T9CompositionIdentity` — `Packages/KeyboardCore/Sources/KeyboardCore/T9CompositionIdentity.swift`）的交互只在测试名层面可见，本节未展开：UNKNOWN。

## 设置页真实键盘预览（高度与样式）

**职责**：设置页不再画 App 内的假键盘，而是用隐藏输入宿主唤出真实键盘扩展，按共享设置渲染高度预览或样式预览；App 只写 App Group 值并发 Darwin 通知，键盘侧据此实时刷新。出处：`Universe Keyboard/Views/Components/KeyboardHeightInputHost.swift`、`Keyboard/Controllers/KeyboardViewController+HeightAdjustment.swift` 类型注释。

**预览协议与通知**
- `Packages/KeyboardCore/Sources/KeyboardCore/KeyboardPreviewMarker.swift` — 文档标记协议 `KeyboardPreviewMarker`（形如 `universe-keyboard:<mode>:v1:<uuid>`，模式含 `heightAdjustment` / `stylePreview`），由键盘扩展在 `textDidChange` 中解析以进入 / 退出预览；`KeyboardPreviewNotification` 提供 Darwin 通知名 `com.universe-keyboard.settings-preview.changed` 与两个 App Group 键 `keyboard_settings_preview_layout`、`keyboard_settings_preview_row_height`，以及发送函数 `post()`。同文件的 `KeyboardPreviewSignalObserver` 是 App 与扩展共用的 Darwin 观察者（回调固定回主线程）；`KeyboardPreviewHeightExit` 记录一次高度会话的终态（`reason` + 一次性 `token`，App Group 键 `keyboard_settings_preview_height_exit`，`publish(defaults:)` 写值并通知），`dismissesPage` 只对 `confirmed` / `cancelled` 为真。
- `Keyboard/Controllers/KeyboardViewController+DocumentChanges.swift` — 解析标记并切换 `isStylePreview` / 高度调整会话。
- `Keyboard/Controllers/KeyboardViewController+HeightAdjustment.swift` — 监听 Darwin 通知并调用 `refreshSettingsPreview`；`finishKeyboardHeightAdjustment` 退出时发布 `KeyboardPreviewHeightExit`。

**召唤与 fallback（App 侧）**
- `Universe Keyboard/Views/Components/KeyboardHeightInputHost.swift` — `KeyboardHeightInputHost`（SwiftUI 包装）、`KeyboardHeightInputHostView`（1×1 隐藏宿主管焦点与标记）、`KeyboardHeightInvisibleTextField`（覆写 `textInputMode` / `textInputContextIdentifier`，阻止字符输入）；`KeyboardInputModePreference` 是“按语言尽量选中文键盘”的纯逻辑。公开 API `UITextInputMode` 只暴露 `primaryLanguage`，无法证明选中的是本扩展，因此设置页始终保留手动切换提示与“重新打开预览键盘”按钮。
- `Universe Keyboard/Models/KeyboardHeightAdjustmentPageSession.swift` — `KeyboardHeightAdjustmentPageSession` 管理页面出现 / 离开时的标记与焦点（`beginIfNeeded`、`reopen`、`end`）。
- `Universe Keyboard/Services/SystemKeyboardFrameObserver.swift` — `SystemKeyboardFrameObserver` 观察 `keyboardWillShow` / `WillChangeFrame` / `WillHide`，保留键盘的屏幕坐标 frame（收起时为 `nil`），是指示器“是否显示”和“停靠上界”的唯一判据；`KeyboardHeightPageExitMonitor` 读 `KeyboardPreviewHeightExit` 并按 token 去重，进入页面时把已有记录当历史，只在出现新的 `confirmed` / `cancelled` 时调用一次 `onDismiss`（页面收起键盘并返回上一页）。
- `Universe Keyboard/Views/Settings/KeyboardHeightSettingsView.swift`、`Universe Keyboard/Views/Settings/CandidateAndKeyStyleSettingsView.swift` — 两个设置子页的宿主与通知写入；样式页写入布局键并在离开时清除。

**高度预览**
- `Universe Keyboard/Models/KeyboardAppearanceHeightDraft.swift` — `KeyboardAppearanceHeightDraft` 负责拖动坐标、`previewBounds(sceneHeight:)` 夹紧、预览行高映射与确认 / 重置写入；拖动阶段只改内存草稿。
- `Universe Keyboard/Views/Components/KeyboardTargetHeightGuide.swift` — 目标高度指示器：虚线目标线与拖动把手是同一条指示器（`KeyboardHeightDragIndicatorView` 里的 `guide` + `handle`，把手中心落在虚线的同一个 Y 上）。`KeyboardHeightGuideGeometry.lineY(viewHeight:previewHeight:)` 以窗口（屏幕）底边为基准，`indicatorY(windowHeight:targetHeight:keyboardTop:)` 在目标高度低于键盘当前高度时把整条指示器停靠在键盘顶边之上（留半个把手加 2 pt），因此不会被键盘体盖住；`KeyboardTargetHeightGuideView` 由 `CADisplayLink` 以 120 Hz 首选帧率逐帧重绘，`KeyboardHeightDragIndicatorAttachmentView` 把指示器挂到窗口层，键盘不可见时虚线与把手一起隐藏。窗口层触摸只在把手周围 44 pt 带状区域内命中（`point(inside:with:)`），其余位置透传给页面。
- `Keyboard/Views/KeyboardHeightAdjustmentOverlay.swift` — 键盘内玻璃面板 `KeyboardHeightAdjustmentOverlay`，直接渲染“重置 / 取消 / 确认”三个按钮（不再显示行高数值行与切换键盘的地球键）。重置在面板内二段确认（`showResetConfirmation` / `hideResetConfirmation`，`确认重置` 与 `取消`），不 present 任何控制器，因此不会让系统输入会话失活、掉回系统键盘。材质为 iOS 26+ `UIGlassEffect(style: .regular)`，更早系统 `UIBlurEffect(style: .systemMaterial)`。
- `Keyboard/Controllers/KeyboardViewController+HeightAdjustment.swift` — 会话入口 `synchronizeKeyboardHeightAdjustment`、`previewKeyboardRowHeight`、`endKeyboardHeightDrag`、`refreshSettingsPreview`、`resetKeyboardHeightPreview`、`confirmKeyboardHeightReset`、`applyKeyboardHeightReset`；拖动中只改 `pendingRowHeight` 与遮罩朗读值，`endKeyboardHeightDrag` 才推进行高并重排键盘，App 侧也只在抬手时写 App Group 并发一次 Darwin 通知，因此真实键盘一次到位、无抖动。重置立即把键盘改到默认行高但仍留在同一次会话，保存与否由 `确认` 决定。`Keyboard/Services/KeyboardHeightAdjustmentSession.swift` 持有 `pendingRowHeight`、`savedValue` 与 `reset()`；同一文件的 `KeyboardHeightAdjustmentExit` 只保留含 `confirmed` / `cancelled` 的用户请求终态。

**样式预览（扩展侧）**
- `Keyboard/Controllers/KeyboardViewController+Presentation.swift` — `isStylePreview` 为真时禁用 `rootStack` 交互，并按 `KeyboardLayoutStyle.resolve` 读取布局键：九键走 `makeT9NineKeyChrome`，二十六键走 `KeyboardSurfaceComposer` 组装的页面。
- `Keyboard/Controllers/KeyboardViewController+CandidateDataSource.swift` — 样式预览固定给出样例候选 `ni hao` + `你`、`好`、`你好`，证明候选栏按真实数据源渲染。
- `Keyboard/Controllers/KeyboardViewController+StylePreview.swift` — `refreshStylePreviewInPlace` 是样式预览的实时刷新入口：候选字号变化只重配候选栏字体快照（键帽不动），字符键字号 / 加粗 / 大小写通过 `applyCharacterKeyStyleInPlace` 在**现有按钮实例**上就地换字体与字母标题（`KeyboardKeyButton.appliedKeyFace` 记住上次键面），只有预览版式（26 键 ↔ 九宫格）真的变了才 `reloadKeyboard()`，因此调字号不会重建视图树、不闪。

**共享键盘组装**
- `Packages/KeyboardPreviewUI/Sources/KeyboardPreviewUI/KeyboardSurfaceComposer.swift` — `KeyboardSurfaceComposer` 生产与预览共用：`assembleT9NineKeyChrome` 组装九键，`assembleEdgeWrappedRow` / 二十六键页面组装其余布局。
- 九键不调用 `KeyboardRowGeometry.equalizeRowHeights`：宿主给的额外高度落到底行，高度不足时字母行保持 `keyHeight`、由底行吸收压缩（由 `testT9GeometryAtLargeBoldSize` 守护）；二十六键页面保留四行等高均摊。`KeyboardRowGeometry` 与 `KeyboardSurfaceBudget` 同目录。

**对应测试文件**
- `UniverseKeyboardTests/KeyboardTargetHeightGuideTests.swift` — `lineY` / `indicatorY` 几何（含停靠）、窗口挂载、把手与虚线共用一个 Y、键盘收起时两者一起隐藏、拖动只在抬手提交、虚线像素位置与间隙、`CADisplayLink` 只在激活时运行且首选 / 最大帧率为 120、输入模式偏好纯逻辑。
- `UniverseKeyboardTests/KeyboardHeightSettingsTests.swift` — `KeyboardAppearanceHeightDraft` 拖动坐标映射与夹紧、宿主焦点与重开、`SystemKeyboardFrameObserver` 对 show / change / hide 的响应、`KeyboardHeightPageExitMonitor` 只对新用户终态弹回一次、`KeyboardPreviewHeightExit` 编解码与坏数据拒绝。
- `KeyboardLayoutIntegrationTests/KeyboardHeightAdjustmentTests.swift` — App Group 高度键 + Darwin 通知驱动真实键盘会话、遮罩确认 / 取消、面板内二段确认且不 present / 不切输入模式、`confirmed` / `cancelled` 发布终态记录、样式预览候选与非交互、布局键切换与键帽字号就地刷新（候选字号不动键帽）、九键几何。
- `UniverseKeyboardTests/KeyboardSurfaceComposerTests.swift`、`UniverseKeyboardTests/KeyboardPreviewLayoutParityTests.swift` — 组装器与生产键位几何的对比。
- `UniverseKeyboardTests/KeyboardAppearanceSubpageTests.swift` — 外观子页路由与文案。
- `KeyboardTests/ControllerLayout/CompactHeaderControllerLayoutTests.swift` — `testT9GeometryAtLargeBoldSize`（同一文件也编入 `KeyboardLayoutIntegrationTests` target 运行）。

## 未覆盖

- 主 App（`Universe Keyboard/`）各子系统 — TODO-after-launch
- 键盘扩展其它部分（候选栏、删除、粘贴、布局与按键） — TODO-after-launch
- KeyboardCore 其它部分（输入管线、Partial Commit、纠错、输入智能） — TODO-after-launch
- RimeBridge — TODO-after-launch
- EnvironmentDigestTool — TODO-after-launch

## T9 诊断日志后台桥（T9-PINYIN-CYCLE-009 S1c）

**职责**：按键路径只经 `T9DiagnosticAdmission` 的 trylock 入队；`T9DiagnosticsJournalPump`（串行 utility 队列）取批、按准入序合并，经 `DiagnosticsJournalRuntime.recordAdmittedT9` 写入 v7 事件。出处：`Packages/KeyboardCore/Sources/KeyboardCore/T9DiagnosticsJournalPump.swift`、`T9DiagnosticAdmission.swift`。
**关闭代数**：`DiagnosticsCloseGeneration`（App Group `logging_close_generation`，只增）；设置页关闭开关时推进，pump 取批前读取，`DiagnosticsJournal` 首次写盘前再核对。
**测试归属**：`Packages/KeyboardCore/Tests/KeyboardCoreTests/T9DiagnosticJournalS1cTests.swift`（J1–J8、J10）、`UniverseKeyboardTests/T9DiagnosticCopyIsolationTests.swift`（J9）。
