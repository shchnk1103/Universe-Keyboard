# xcstrings 格式规矩 / String Catalog Format Rule

- 编号：REL-108-B1-BUMP-001（2026-12-10 采纳）
- 适用范围：仓库内全部 `.xcstrings` 文件（当前为 `Universe Keyboard/Localizable.xcstrings` 与 `Keyboard/Localizable.xcstrings`）

## 规矩 / The Rule

**`.xcstrings` 文件只能由 Xcode 或导出命令重写，禁止手改。**

`.xcstrings` is only ever rewritten by Xcode or export commands. Hand edits
are forbidden.

- 新增/修改用户可见字符串：在 Swift 源码里写 `String(localized:)` / `Text(...)`，
  由 Xcode 构建/导出流程自动抽取进 catalog；或在 Xcode 的 String Catalog
  编辑器里操作，然后让 Xcode 自己落盘。
- 翻译批量导入导出：走 Xcode 的 export/import 本地化流程（xcstringstool /
  Xcode 菜单），不要用脚本直接重排或重写 catalog 文件。
- 任何 PR 里 `.xcstrings` 的 diff 必须是 Xcode 产出的格式；CI 会逐字节校验。

## 为什么 / Why

Xcode 对 `.xcstrings` 用固定的规范化 JSON 布局（2 空格缩进、`"key" : value`
分隔、空容器渲染为 `{\n\n}`、无末尾换行、键按 ICU collation 排序）。手改或
用普通 JSON 序列化器重写会破坏这个布局，下一次有人在 Xcode 里碰到该文件时
Xcode 会整体重排，产生上万行的 diff（真实案例：1.0.7→1.0.8 期间主检出的
`Localizable.xcstrings` 被重排出 ~20k 行格式 diff）。2026-12-10 在分支
`rel-108-b1-bump-001` 上做了一次「格式定标」，把两份 catalog 统一重写为
Xcode 27.2 规范格式，此后该格式由 CI 守护。

## CI 守护 / Enforcement（两层）

| 层 | 脚本 | 平台 | 校验内容 |
| --- | --- | --- | --- |
| 结构 + 布局 | `scripts/ci/check_xcstrings_json.py` | 任意（ubuntu CI 的 lightweight-checks 可跑） | 合法 JSON、顶层键齐全、条目结构、禁空键；按 Foundation prettyPrinted 布局逐字节比对（键序除外） |
| 权威字节级 | `scripts/ci/check_xcstrings_canonical.swift` | macOS（与 Xcode 同 Foundation） | `JSONSerialization(.prettyPrinted+.sortedKeys+.withoutEscapingSlashes)` 重序列化逐字节比对，含 ICU 键序 |

接入点：

- `scripts/ci/run_lightweight_checks.sh`：Python 层校验两份 catalog（每次轻量门禁都跑）。
- `.github/workflows/swift6-quality.yml` 的 `format-swift` job：对 PR 中变更的
  `.xcstrings` 跑 Swift 权威校验。
- 契约测试：`scripts/ci/tests/test_xcstrings_json.py`（红测先行编写；Swift
  部分在无 Swift 工具链的环境自动 skip）。

## 键序说明 / Key Order Note

键序是 ICU collation（依赖 Foundation 内部实现），纯 Python 无法复现，因此
Python 层只校验「除键序外的全部格式特征」，键序由 Swift 层在与 Xcode 相同的
Foundation 上权威校验。手工构造的 catalog 即使布局正确，键序错了也会被
Swift 层拦下。

## 一次性定标记录 / One-time Canonicalization

2026-12-10：`rel-108-b1-bump-001` 分支将两份 catalog 用
`JSONSerialization(.prettyPrinted, .sortedKeys, .withoutEscapingSlashes)`
（已验证与 Xcode 27.2 输出逐字节一致）重写各一次。内容语义零变化（JSON
对象相等）。此提交之后，任何非规范格式 diff 都会被 CI 拒绝。
