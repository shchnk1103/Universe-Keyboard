# 1.0.7 Rime 与启动性能：状态与待办台账

**截至 2026-12-09。** 本文汇总 1.0.7 周期内 Rime 部署与启动性能相关的工作，把已合并项与尚未完成的
事项明确登记，防止"做了一半的目标"在会话切换后消失。状态会随 PR 变动，引用具体 PR/SHA 时以当日
远端为准。

## 1. 已合并（1.0.7 周期）

| 项 | PR | 内容 |
|---|---|---|
| 1.0.7a 部署四段计时 / 资源跳过 | #610 | 引入 prepare / maintenance / smoke / publish 四段关闭式计时；内置资源 hash 未变则跳过安装；九宫格衍生缓存按 hash 跳过清理 |
| Smoke 指纹 | #614 | 冒烟阶段指纹，减少重复重算 |
| P5 `full_check` | #616 | 部署桥暴露 `full_check` 开关与 U1 判定矩阵，便于按需选择全量校验 |
| P6a 预编译清单工具 | #618 | 方案预编译清单生成工具（`scripts/generate_scheme_prebuilt_manifest.py` 等四个脚本），为预编译产物做确定性清单与树校验 |

## 2. 在途

- **P6b 真机运行时验收：** PR #619（OPEN）。在 P6a 工具基础上做运行时验收，尚未合并。

## 3. 尚未完成（须显式跟进，勿遗忘）

### P6c 端到端提速验证

- 用真机实测**预编译产物生成**流程，确认预编译产物的确定性与可复现；
- 完成**端到端部署提速**验证（相对现状的实测对比）；
- 支撑"切换输入方案与切换键盘**百倍提速**"目标——这是目标，不是已验证结论，需真机基线数据支撑。

### DIAG-107-IOS17-SWITCH-HANG-001 识别的问题

来源：`~/.kos-work/Universe-Keyboard/DIAG-107-IOS17-SWITCH-HANG-001/reports/diag-r1.md`。iOS 17 切换卡顿
的根因定位结论：

- **P0：** `predict.db` 首次打开在主线程同步 mmap/parse，且并发查找忙等 `usleep(10_000)` 最多 100 次
  （约 1 秒主线程睡眠）。修法方向：首次打开移到已有后台词库加载器（`DeferredLexiconLoader`，QoS utility），
  并把并发等待改为一次性返回空（非阻塞 miss）+ 后台加载后刷新候选。**另加终止可见性埋点**：在
  `viewWillDisappear`/`deinit` 写有界"出现已结束"日志，下次启动 diff，用于看清"菜单亮起后回落"类反馈。
- **P1：** 九宫格就绪指纹每次出现都对 schema 文件重算全量 SHA-256（`RimeRuntimeSelectionBridge.swift:56-88`），
  应按 (path, mtime, size) 缓存，仅在部署后失效；以及 `CharacterKeyStyle`、`CandidateFontSettings`、
  高度设置的每出现三次 App Group defaults 读取，合并为单次快照读取。

## 4. 关联

- 部署四段计时与资源跳过细节见 #610 PR 与其测试（`DeployStageTimerDiagnosticsTests`、
  `DeployStageTimersAppSurfaceTests`）。
- 预编译清单工具见 `scripts/scheme_prebuilt_*.py` 与 `scripts/ci/tests/test_scheme_prebuilt_manifest.py`。
