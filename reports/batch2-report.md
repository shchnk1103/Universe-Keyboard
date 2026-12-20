PARTIAL

# XMAS-SKIN-HOOKS-181 批二执行报告（圣诞皮肤：补节日钩子）

- 执行者：Lucy（Executor（代码））
- 基线：origin/main @ e5ae22f5738384a50b1bffcce9abc68a3866d96d
- 工作区：独立 worktree，分支 feat/xmas-skin-hooks-181（主检出是脏树，未在其上操作）
- 交付形式：本地提交，**未开 PR、未合并**，等 PM 复核后再谈合并

## 1. 结论摘要

四个节日钩子 + 一条边界全部实现，新增批二快照测试 10 个用例全绿，
静态红线检查通过。**尚未完成的部分**：模拟器真机上屏的视觉证据
（浅/深四态截图、按压两帧 ΔE00 ≥ 3）本轮没来得及做，故状态为 PARTIAL。

## 2. 实现内容（5 文件，+155/−8）

1. `Packages/KeyboardCore/Sources/KeyboardCore/SeasonalTheme.swift`（+59）
   - 基础色常量：键帽白 #FBF7EC、深松绿 #1E4B37、松针绿 #2E6B4F、
     星芒金 #F2CE85、纸感米白 #F2EEE4；hairline 不透明度 0.25。
   - Accent 新增：letterKeyFace / letterKeyText / spaceKeyFace / spaceKeyText /
     selectedCandidateFace / selectedCandidateText / universeEntry / appBackground /
     keycapHairline，浅深映射见包内定稿表。
   - 批一常量（lightRed、pressedHighlight 等）一字未动。
2. `Packages/KeyboardPreviewUI/.../KeyboardKeyStyler.swift`（+78）
   - `.space` 从 `.character` 拆出独立 case：星芒金底 + 深松绿字，浅深同值。
   - 字母键未按压态：浅 键帽白/深松绿字；深 松针绿/米白字。
   - 浅色态 hairline：#1E4B37 @ 0.25、宽 1/scale；深色态直接返回 nil，
     保留原生 separator 描边（深色加边会糊）。
   - 新增 `seasonalSolidColor(_:traits:)` 作为节日实色唯一取色入口，沿用批一
     同一份开关缓存与两条辅助功能回退。
3. `.../CandidateCell.swift`（+13/−2）选中候选：浅 深松绿块+键帽白字；
   深 星芒金块+深松绿字。关闭主题回落原生黑/白。
4. `.../CandidateBarView.swift`（+5/−1）候选为空的 Universe 入口：
   浅 松针绿 / 深 星芒金（不用红），关闭回落原生。
5. `Universe Keyboard/Views/Home/HomeTab.swift`（+8/−1）主 App 底色：
   浅 纸感米白 / 深 #1E4B37，卡片浮其上；关闭回落 systemGroupedBackground。

## 3. 闸门与前置事实

- 闸门 1（merge-base --is-ancestor 批一提交 origin/main）**字面 FAIL**：
  批一 commit 40eb82b 是以 squash 合并的（PR #663 MERGED，mergeCommit
  70274e9，headRefOid 13856f6），40eb82b 不是 main 祖先。实质核验通过：
  `git diff --stat 40eb82b 70274e9` 对 SeasonalTheme / KeyboardKeyStyler /
  CandidateCell 为空，说明批一内容已在 main 上。
- 红色「开始输入」CTA：**未做，因入口未指定**（首页没有这个现成控件，
  按包要求等单独授权，本批不新增控件）。

## 4. 技术取舍（需 PM 知悉）

- hairline 线宽用 `traits.displayScale` 代替包原文的 `UIScreen.main.scale`：
  后者在 iOS 26 已弃用（工程开了 warnings-as-errors），两者对同一屏幕等价。
- 按压态 pressedHighlight 有意保持批一 #24573F 不变（红线硬要求），
  因此深色绿键按下瞬间会过渡到近原生深灰，属预期取舍。
- 测试设施注记：快照测试里视图先 apply 再挂 window 时，traitCollection
  在脱离层级时是默认浅色，第一次建键会拿错明暗；测试挂好 window 后
  再 apply 一次对齐（真机键盘扩展 apply 时视图已在层级里，无此问题）。
- 另注：CALayer.borderColor 赋动态色时按当前 trait 环境解析，可能与键
  实际明暗脱钩（批一既有行为）；深色态 hairline 测试因此只断言「不是
  节日 hairline」而不比精确 RGB。

## 5. 测试证据

新增 `UniverseKeyboardTests/XmasSkinBatch2HookTests.swift`，在
iPhone 18 Pro - KOS-1（iOS 27.0，UDID 84359FBD-62FE-4D4E-A543-275946E7FA70）上：

`-only-testing:UniverseKeyboardTests/XmasSkinBatch2HookTests` → **TEST SUCCEEDED**，10/10：
- 浅/深节日态字母键、空格键底色与字色（逐通道容差 1/255）
- 主题关闭时字母/空格完全回原生白/label/同值
- 辅助功能（降低透明度/增强对比开关）下实色回退
- 浅色态 hairline 宽度与颜色；深色态确认没有节日 hairline
- 选中候选：浅 深松绿块+键帽白字；关闭时原生黑
- 选中候选深态映射（经 SeasonalTheme 直读）
- Universe 入口浅/深映射与关闭回退
- 按压态 pressedHighlight 手算混色公式对照（与批一一致）

全量 `-only-testing:UniverseKeyboardTests`：714 用例，3 个失败全部来自
`UniverseKeyboardSettingsRouteTests.testAppAndContentViewWireTheStrictRoute...</`
——它按源码路径读取 `Universe Keyboard/App/Universe_KeyboardApp.swift`，
在 KOS 构建环境里路径带 `/^src/` 前缀导致文件不存在（环境产物，与皮肤
改动无关；该测试完全不涉及颜色代码）。

`KeyboardLayoutIntegrationTests` 全量跑过一次：`T9AdaptiveRowTests.
testQA001FirstPathIsVisibleAfterPendingPanelBeforeSecondKey` 失败
（"["6"]" ≠ "["6","6"]"），已在干净基线 e5ae22f 上单独复现，属预存失败，
与本批无关。

## 6. 静态红线检查（全部通过）

- 新增十六进制只出现在 SeasonalTheme.swift 常量段（其余文件零新增）。
- `git diff | grep -c pressedHighlight` = 0（一字未动）。
- diff 中无 #C8463C / 纯红新增，无纯白正文色。
- `.space` 独立 case 存在于 background(for:) 与 apply 两处。
- 未改布局、键盘高度、候选栏取值、keyboardSurfaceMaterialTintColor、雪景。
- 主题关闭路径：所有节日色取色函数返回 nil → 调用方落回批一原生值。

## 7. 尚未完成 / 下一步

1. **模拟器视觉证据（本批唯一缺口）**：浅/深 × 主题开/关四态截图、
   窗口外/降低透明度/增强对比各一帧、同键按下/松开两帧键帽中心 ΔE00 ≥ 3
   浅深各一例。本轮在快照测试（真实 UIKit 层级逐视图取色）上拿到了同口径
   颜色证据，但截图类证据还没采。
2. PM 复核后谈合并；合并前建议再跑一次 KeyboardLayoutIntegrationTests
   确认无新失败（除已知 T9 预存项）。

## 8. 附：过程中的环境事实

- 主检出是脏树，已按要求从干净 origin/main 开独立 worktree。
- worktree 缺 Packages/RimeBridge/Vendor（gitignore 掉的大二进制），
  用 KOS 官方脚本 `kos-xcodebuild.sh --ensure-vendor` 从全局缓存 APFS
  克隆补齐（未改仓库内容）。
- scheme 名是带空格的 "Universe Keyboard"，不是 "UniverseKeyboard"。
