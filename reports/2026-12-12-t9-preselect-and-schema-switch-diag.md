# 真机只读调查：九宫格预选展示 + 切换方案慢（2026-12-12）

设备：DS0N 13 Pro（UDID `00008110-000A08440198801E`）
安装包：1.0.8 build 1（Debug，本地从 main `f4af98b` 构建）
调查约束：只读，不改代码、不合并、不动 git。

## 结论摘要

| 项 | 结论 |
|---|---|
| 设备是否跑 `f4af98b` | 是。PB6/LR2 标记与 B107 日志链只在 #650/#655 后存在，真机日志成串出现 |
| Rime 部署数据是否缺失 | 否。`rime_deployed=true`，三方案签名非空，两次部署成功 |
| 切换方案慢 | **设置页包装层强制全量部署**，`#623` 的签名跳过快路径在用户主入口上走不到 |
| 九宫格预选只剩一个字母 | `#650` 代码在跑，但其投影依赖候选注释里的第二音节；真机引擎在该边界只回单个候选，投影失效 |

排除项（均有证据）：
- 不是旧包；
- 不是干净安装后部署数据没就位；
- 不是 `#650`/`#623` 被后续提交回退：`git log 497aa7d..HEAD -- <T9 文件>` 与 `git log ae92f04..HEAD -- <部署文件>` 均为空；
- 不是方案回落：日志里 `requested=wanxiang actual=wanxiang`、`requested=rime_ice actual=rime_ice`。

## 证据一：构建来源

- 设备 App Group defaults：`rime_deployed=true`；
  `rime_deployed_signature_luna_pinyin=949c7d88…`、`rime_deployed_signature_rime_ice=ed2d8c46…`、
  `rime_deployed_signature_wanxiang=3a2ccdfd…`（均非空）。
- `rime_deploy_attempt_build="1.0.8(1)"`，`rime_deploy_attempt_count=0`，`b107_trace_armed=true`。

## 证据二：切换方案触发全量部署（/tmp/uk-diag.log）

```
[21:29:38.696] DEPLOY attempt begin build=1.0.8(1) attempt=1/3        -> 21:29:50.268 结束（约 11.6s，rime_ice）
[21:29:51.209] DEPLOY attempt begin build=1.0.8(1) attempt=1/3        -> 21:30:03.161 结束（约 11.9s，wanxiang）
Built-in RIME resources installed fileCount=27 byteCount=34542898
ensureCompatibleT9Schema invalidatedT9BuildProducts=2
部署成功 ✓ librime=1.16.1
recheckCompiled … compiledClean
```

- 两次都是 `attempt=1/3`（手动部署入口 `triggerDeployment()` 每次 `resetBudget()` 的特征）。
- 全程**没有** `SCHEMA switch_skip reason=signature-match` 这一行。

根因定位：

- `Universe Keyboard/Views/Settings/RimeSettingsStore.swift:590-593`
  ```swift
  func switchToSchema(_ schemaID: String) async {
      schemaManager.switchToSchema(schemaID)
      await triggerDeployment()          // 无条件全量部署，不检查 hasPendingDeploymentIntent
  }
  ```
- `SchemaManager.switchToSchema`（`Universe Keyboard/Services/SchemaManager.swift:116-127`）命中
  `canSkipRedeploy` 时只写标记 + 打 `SCHEMA switch_skip`，但外层包装仍然再跑一遍全量部署。
- `UniverseKeyboardTests/SchemaSwitchSkipTests.swift` 只直接测 `SchemaManager`，未覆盖该包装层，
  因此 CI 绿、真机慢。

## 证据三：九宫格预选后拼音栏只剩 `j`（/tmp/uk-diag.log，21:28:21）

```
B107 n=21 PRESELECT_BEFORE kind=letterPrefix label=j replacement=j4 beforeRaw=ji beforeBand=[及 | 即 | 既 | 计 | 急]
B107 n=22 ENGINE_ROUNDTRIP reason=PRESELECT_BOUNDARY requestedRaw=j'4 returnedRaw=j'4 recomputed=1 band=[及]
t9-display computed=j written=j skipped=false
B107 n=26 UI_PUBLISH_BAND rev=7 raw=j'4 … preedit=j band=[及]
```

根因定位：

- 计算链：`KeyboardController+TextEditing.swift:726 updateInlinePreedit` →
  `KeyboardController+PartialCommit.swift:29 t9VisiblePreedit(for:)` →
  `KeyboardController+T9PinyinPath.swift:2279 t9SharedHostDisplay` /
  `letterPrefixSyncedPreview`。
- `letterPrefixSyncedPreview` 靠候选注释逐音节投影后续字母；真机引擎在 `j'4` 只回 1 个候选「及」，
  没有第二音节可投影，于是停在 `j`。
- 单测 `Packages/KeyboardCore/Tests/KeyboardCoreTests/T9PinyinPathTests.swift:2971` 的
  `FakeRimeEngine` 对 `j'4` 返回「机构/结果/坚果」（注释 `ji gou` 等双音节），所以期望 `j'g` 成立。
- 即：测试替身与真机引擎输出不一致，不是代码回退。

## 下一步

1. 在 `j'4` 预选边界补一行候选注释诊断日志（只读打点，不改行为），装回真机取证后再定投影修法。
2. 修 `RimeSettingsStore.switchToSchema`：命中 `#623` 签名跳过快路径时不再强制 `triggerDeployment()`，
   并补一条覆盖该包装层的测试。
