# Universe Keyboard Knowledge Index

2026-10-11 当前：父 **TYPO-CORRECTION-002 Closed**；独立最终复核C1–C7完整Pass with conditions，无必需blocker；Human条件授权执行有界Gate/Close。保留性能未知、QA证据边界及P1技术债。[Close回执](evidence/typo-correction-002-parent-close-2026-10-11.md)。本地Close已生效；本次docs-only发布已授权，main同步待PR合并；下方Active等阶段快照为历史。

2026-10-11 当前：[PR139 合并回执](evidence/typo-correction-002-f01-pr139-merge-001.md)：PR207与F01 PR139均已合并；139 squash `9355200`，精确head完整本地/hosted CI通过，merge tree与已验证候选一致；本次仅一次M-02状态同步，父Active。 下一步核对父任务收尾条件；Gate/Close须另授权。

> 以下已有2026-10-11阶段快照仅为历史；其中draft/未合并/待发布描述已由本次回执取代。
2026-10-11：[F01整合复核与发布准备](evidence/typo-correction-002-f01-fixed-integration-review-001.md)：F01 PR139固定a44五源完整本地CI通过，独立增量复核Scoped Pass with conditions；Human已接受行政残项并授权本轮正常commit/push/更新139。发布候选保持draft，merge及父Gate/Close另授；父Active。

2026-10-11：[PR207 单次合并状态同步](evidence/typo-correction-002-final-delivery-merge-001.md)：PR207 已合并 `8f306c6`，local/hosted CI 全绿，merge tree 与已验证候选一致。父 Active；本轮仅发布一次 M-02 docs-only 同步，无 Gate/Close。F-01 PR139 仍为 draft、有冲突，核心修复未进入 main，整合及验证须另授权。

2026-10-11：P1/P2证据已收敛，固定main5927233完整CI＋DEBUG52通过；有限性能范围已获Human批准。精确交付待发布授权；父Active，无Gate/Close/Release；见[最终CI](evidence/typo-correction-002-fixed-main-validation-001.md)及[交付包](evidence/typo-correction-002-delivery-packaging-001.md)。


本页只路由。未完成项与优先级见 [任务组合](PORTFOLIO.md)（[Active Work](ACTIVE_WORK.md) 已冻结为历史快照），按 [Reading Maps](READING_MAPS.md)
选择一个任务路径；足以回答或行动后停止扩读。历史从 Assignment/ADR 目录按 ID 查找。

## 工作入口

- [任务路径](READING_MAPS.md) · [历史快照](ACTIVE_WORK.md) · [Assignment 目录](assignments/) · [任务组合](PORTFOLIO.md)
- [架构概览](PROJECT_CONTEXT.md)（代码/架构任务）· [UI 规则](UI_STYLE_GUIDE.md) · [键盘数值](KEYBOARD_VALUES.md)
- [代码地图](CODE_MAP.md) — 粗看设计范围与代码归属（模块 / 文件级：代码在哪、入口、不变量、测试归属）
- [文档治理](DOCUMENTATION_GOVERNANCE.md) · [依赖影响](KNOWLEDGE_DEPENDENCIES.md) · [决策树](DECISION_TREES.md)
- [AI 协作](AI_WORKFLOW.md) · [领域 playbooks](playbooks/) · [长期所有权](VIRTUAL_ENGINEERING_TEAM.md)
- [新开发者](ONBOARDING.md) · [术语](GLOSSARY.md) · [详细文档图](DOCUMENTATION_GRAPH.md)

## 架构与决策

- [共享容器/RIME 生命周期](architecture/shared-container-and-rime-lifecycle.md)
- [诊断协议 v7 附录](architecture/decisions/0036-t9-cycle-wire-v7-addendum.md) — T9 循环/删除事件、后台 pump 与关闭代数（S1c）；隐私分类未定，不得进 TestFlight
- [输入管线/marked text](architecture/input-pipeline-and-marked-text.md) · [Partial Commit](architecture/partial-commit.md)
- [Swift 6](architecture/swift6-migration.md) · [RIME artifacts](architecture/rime-artifacts.md) · [OpenCC](architecture/opencc-integration.md)
- [朙月九宫格（luna_pinyin_t9）知识卡](architecture/luna-nine-key-scheme.md) — 补丁链、planner 放行条件、真引擎事实、已定与待定决定；PR1（#304 / `2277d0d3`）已并入 `main`，PR2 前置门待立项取证
- [T9 路径对齐计划（BUG-107）](plans/t9-path-alignment.md) — 诊断：选拼音后宿主显示 `j'q` 的根因（字母+数字混合 raw `j4` 被 Rime 切割成两段音节，preedit 泄漏给用户）；`.letterPrefix` 语义正确，问题在显示层；推荐方案 B（修复 markedText 写入，不改 Rime raw）；**待 Human 授权实施**
- [普通键按下序重叠与完整触区知识卡](architecture/ordinary-key-rollover.md) — 按下序消费、键帽与扩展触区同源统一、长按变体与中断复位、一次性大写与同键多指互斥
- [ADR](architecture/decisions/) · [架构时间线](ARCHITECTURE_TIMELINE.md)
- [Build 55 公开外部测试例外提案](product-decisions/RELEASE-2026-09-13-build55-limited-external-trial-exception-proposal.md) — **已接受公开测试例外；不等于 Release Gate Pass**
- [Build 94 公开外部 TestFlight 决定](product-decisions/RELEASE-2026-09-25-BUILD94-public-beta-decision.md) — 已在既有测试组开放；**不等于 Quality/Release Pass 或正式 App Store 发布**

## 领域权威

- UI-3 候选字大小：[产品决定](product-decisions/UI3-CANDIDATE-FONT-SIZE-001-product-contract.md)（Accepted）· [实现 Assignment](assignments/ui3-font-001.md)（PR #236 已合并；Closed，Human 2026-10-25 决定，在承载本记录的 PR 合并时生效；未发布）

- UI-4 自定义键盘高度：[产品决定](product-decisions/UI4-KEYBOARD-HEIGHT-001-product-contract.md)（Accepted）· [实现 Assignment](assignments/ui4-height-001.md)（PR #234 已合并；Closed，Human 2026-10-25 决定，在承载本记录的 PR 合并时生效；未发布）

- [键盘布局与九键](KEYBOARD_LAYOUT.md) · [方案管理](RIME_SCHEME_MANAGEMENT.md)
- 剪贴板弹窗与防打扰调研（**Active**，调研结论沉淀；实现走独立 UI 包，剪贴板历史 PF-011 仍 Backlog）：[调研沉淀](product-decisions/PASTE_BANNER_AND_CLIPBOARD_RESEARCH.md) — 记录 `probeEnabled=false` 原因（iOS 27.2.1 连 `changeCount` 也弹横幅）、跨进程整段读取路径、S1-A/S1-B 路线与否决项、以及"允许但重开仍弹横幅"的待排查项
- 删除键滑动擦除 / 回放 / 删除全部气泡（**Closed**；产品树 `cee4f91`；Close 与 Gate 在 PR [#204](https://github.com/shchnk1103/Universe-Keyboard/pull/204) squash `4c2760d`）：[`DELETE-KEY-SCRUB-001`](assignments/delete-key-scrub-001.md) · [`Gate`](product-decisions/DELETE-KEY-SCRUB-001-product-gate.md) · [`Close`](evidence/delete-key-scrub-001-close-2026-10-07.md)
- 删除键设置页（**Closed**；PR [#206](https://github.com/shchnk1103/Universe-Keyboard/pull/206)；第 6 行已空出；不等于 TestFlight 或 Release）：[`DELETE-KEY-SETTINGS-001`](assignments/delete-key-settings-001.md) · [`PD`](product-decisions/DELETE-KEY-SETTINGS-001-product-contract.md) · [`Architecture`](reviews/delete-key-settings-001-architecture-review.md) · [`Quality`](reviews/delete-key-settings-001-quality-review.md) · [`Product Gate 002`](reviews/delete-key-settings-001-product-gate-002.md) · [`Close`](evidence/delete-key-settings-001-close-2026-10-07.md)
- 键盘唤醒有界完成（三件 Assignment **Closed**；PR [#198](https://github.com/shchnk1103/Universe-Keyboard/pull/198) squash `4b102a9`）：[`LIFECYCLE-DIAGNOSTICS-001`](assignments/keyboard-wake-lifecycle-diagnostics-001.md) · [`HOST-ACTIVATION-FIX-001`](assignments/keyboard-wake-host-activation-fix-001.md) · [`PAIRED-ROLLOUT-001`](assignments/keyboard-wake-diagnostic-extension-paired-rollout-001.md) · [`Close`](product-decisions/KEYBOARD-WAKE-BOUNDED-CLOSE-001-product-decision-2026-10-06.md) · [Close 记录](evidence/keyboard-wake-bounded-close-001-2026-10-06.md) — 不等于 Gate、TestFlight 或 Release；隔离 worktree KEEP
- 方案下载来源状态 / 多方案资源归属（工程 Assignment **Closed**；ADR 0034 **Accepted (Conditional)**；Product/Release 仍分离）：[`SCHEME-DELIVERY-SOURCE-STATE-001`](assignments/scheme-delivery-source-state-001.md) · [`Close receipt`](evidence/scheme-delivery-source-state-001-close-2026-09-16.md) · [`plan`](plans/scheme-resource-ownership-and-coexistence-plan.md) · [`P0`](evidence/scheme-delivery-source-state-001-p0-2026-09-07.md) · [`P1`](evidence/scheme-delivery-source-state-001-p1-2026-09-07.md) · [`device`](evidence/scheme-delivery-source-state-001-p3-device-2026-09-07.md) · [`ADR 0034`](architecture/decisions/0034-multi-scheme-resource-ownership.md) · [`Accept`](evidence/adr-0034-accept-2026-09-12.md)
- [模糊音](RIME_FUZZY_PINYIN.md) · [用户词典](RIME_USER_DICTIONARY.md) · [同步](RIME_SYNC.md)
- [RIME-SYNC-001 bounded iOS V1 Assignment（Closed；残余债务仍开放）](assignments/rime-sync-001.md) · [生命周期决定](product-decisions/RIME-SYNC-001-ASSIGNMENT-CLOSE-2026-09-25.md)
- [输入智能](TYPING_INTELLIGENCE.md) · [纠错](TYPO_CORRECTION.md)
- [纠错 Benchmark](TYPO_BENCHMARK.md) · [Registry](TYPO_BENCHMARK_REGISTRY.md) · [V2 Registry](TYPO_BENCHMARK_REGISTRY_V2.md)
- [TYPO-CORRECTION-002 recall remediation](assignments/typo-correction-002-recall-remediation-001.md) · [quality Run 002](evidence/typo-correction-002-recall-remediation-quality-run-2026-09-20-002.md) · [Architecture review](reviews/typo-correction-002-recall-remediation-final-architecture-review-2026-09-20.md) · [Quality review](reviews/typo-correction-002-recall-remediation-final-quality-review-2026-09-20.md) · [Product decision](product-decisions/TYPO-CORRECTION-002-RECALL-REMEDIATION-FINAL-BOUNDED-PUBLICATION-PREPARATION-DECISION-2026-09-20.md) · [post-merge state sync](evidence/typo-correction-002-recall-remediation-post-merge-state-sync-2026-09-20.md) — PR #141 已 squash merge `7e151598`；final manifest `e2b4373c…` 的工程 review 与 Product Accept 仍是 bounded 证据，parent 继续 Active
- [TYPO-CORRECTION-002 INT-003 query-density diagnosis](assignments/typo-correction-002-int003-query-density-remediation-001.md) · [operation-level run](evidence/typo-correction-002-sim-run-2026-09-25-int003-query-density-diagnostic-001.md) · [query-cost assessment](evidence/typo-correction-002-int003-query-cost-assessment-2026-09-26.md) · [criterion decision](product-decisions/TYPO-CORRECTION-002-INT003-QUERY-DENSITY-DIAGNOSTIC-CRITERION-001.md) · [PR #177 merged](https://github.com/shchnk1103/Universe-Keyboard/pull/177) · [query-cost M-02 receipt](evidence/typo-correction-002-int003-query-cost-post-merge-state-sync-2026-09-26.md) — 359 real query pairs across 12 operations; Debug timing is not Product cost acceptance; original rapid-window attribution and wider Product residual remain open; parent stays Active
- [TYPO-CORRECTION-002 INT-003 query-cost measurement](assignments/typo-correction-002-int003-query-cost-measurement-001.md) · [P0 measurement plan](plans/typo-correction-002-int003-query-cost-measurement-001.md) · [PR #184 merged](https://github.com/shchnk1103/Universe-Keyboard/pull/184) as `03f4d0cc` · [PR #179](https://github.com/shchnk1103/Universe-Keyboard/pull/179) · [PR #184 M-02 receipt](evidence/typo-correction-002-int003-query-cost-p1-implementation-post-merge-state-sync-2026-09-27.md) — P1 is on main with open coordinator/RimeBridge evidence conditions; P2 AUTH remains Active/unconsumed pending exact source/review and payload/Run freeze; parent Active, no Gate or Product cost acceptance；**2026-10-22 取代说明：** 上述“P2 AUTH remains Active/unconsumed pending exact source/review and payload/Run freeze”是 2026-09-27 的历史快照；当前状态见 [Assignment 顶部 2026-10-11 current convergence](assignments/typo-correction-002-int003-query-cost-measurement-001.md#2026-10-11-current-convergence)和 [ACTIVE_WORK 第 10 行](ACTIVE_WORK.md)：P1 bounded convergence 与 Human-accepted P2 已作为证据阶段完成；该 child 仍 Active，lifecycle 处置待另行授权；无 Gate / Close；**2026-10-22 补充：** 该 Work Item 已在 [`LIFECYCLE-CLOSEOUT-BATCH-1B-001`](assignments/lifecycle-closeout-batch-1b-001.md) 下关闭（见其 [Closeout](assignments/typo-correction-002-int003-query-cost-measurement-001.md#closeout-2026-10-22)；Lifecycle 在进入 `main` 时生效），上文 “child 仍 Active / 处置待另行授权” 为历史；不是性能 Pass，无 Gate
- [上屏续写](POST_COMMIT_CONTINUATION.md) · [续写内容质量](POST_COMMIT_CONTINUATION_QUALITY.md)
- [App 通知](APP_NOTIFICATIONS.md) · [隐私](PRIVACY_POLICY.md)
- [首次启用 / 完全访问旅程](ONBOARDING_ACTIVATION.md) — 语义 `PD-RELEASE-2026-0801-03`；展示 `PD-HELP-TIPKIT-001` / [`HELP-GUIDE-SHEET-001`](assignments/help-guide-sheet-001.md)（Closed；Product Gate [`记录`](product-decisions/HELP-GUIDE-SHEET-001-product-gate.md)）

## 验证与运维

- [调试](DEBUGGING.md) · [性能](PERFORMANCE_BASELINE.md) · [发布](RELEASE_CHECKLIST.md)
- 版本记录：[`v1.0.7`](releases/v1.0.7.md)（基线，构建终点 `e400901`，含 7 条提交，不含 `#617` 及之后）· [`v1.0.8`](releases/v1.0.8.md)（实验性台账，每条带「目标版本 + 来源 PR/SHA」；含在途任务与 backlog）。此前版本见 [`v1.0.6`](releases/v1.0.6.md)
- 1.0.7 Rime 与启动性能状态与待办（**在途**，截至 2026-12-09）：[台账](plans/RIME_PERF_107_STATUS_AND_BACKLOG.md) — 已合并 #610/#614/#616/#618，在途 P6b #619；未完成 P6c 端到端提速验证、百倍提速目标、DIAG-107 iOS17 P0（predict.db 首开移出主线程 + 终止可见性埋点）与 P1（九宫格指纹 mtime 缓存、appearance defaults 合并）
- [发布证据增量与候选晋级](assignments/release-evidence-promotion-001.md) · [ADR 0035](architecture/decisions/0035-release-evidence-accumulation-and-promotion.md) · [正式采纳 Product Decision](product-decisions/ADR-0035-ACCEPT-authorization.md) · [REP-Q-01 receipt](evidence/release-evidence-promotion-001-rep-q-01-provenance-2026-09-15.md) · [P1-A / ADR 0035 状态对账](evidence/release-evidence-promotion-001-p1-a-adr-0035-status-reconciliation-2026-09-15.md) · [PR #128](https://github.com/shchnk1103/Universe-Keyboard/pull/128) merged `1a405143`
- [CI 分级](CI_CHANGE_CLASSIFICATION.md) · [拆分 full 路径 heavy job（Closed；#130 merged）](assignments/ci-heavy-job-split-001.md) · [Architecture](reviews/ci-heavy-job-split-001-architecture-review.md) · [Quality](reviews/ci-heavy-job-split-001-quality-review.md) · [GitHub 环境诊断](kos/codex-github-cli-auth-troubleshooting.md)
- [Crash/Jetsam](CRASH_JETSAM_SYMBOLICATION.md) · [环境采集](ENVIRONMENT_CAPTURE_PROCEDURE.md) · [环境摘要](ENVIRONMENT_DIGEST_TOOLING.md)
- [设备发现诊断流程](assignments/kos-device-discovery-diagnostics-001.md) — 环境采集流程 v1.1 的诊断分层；PR [#171](https://github.com/shchnk1103/Universe-Keyboard/pull/171) 已合并（`2c3b0e2`），见 [post-merge M-02 receipt](evidence/kos-device-discovery-diagnostics-001-post-merge-state-sync-2026-09-25.md)
- [技术债](TECH_DEBT.md) · [文档健康](DOCUMENTATION_HEALTH.md) · [协调状态镜像](ENGINEERING_DASHBOARD.md)

## KOS

- [运行入口](KNOWLEDGE_OS.md) · [冻结规范](kos/knowledge-os-2.0-specification.md) · [零上下文启动](kos/zero-context-startup.md)
- [Assignment Policy](ASSIGNMENT_POLICY.md) · [2.1 ops](kos/kos-2.1-operational-maturity.md) · [调研沉淀规则](kos/research-distillation.md)（行为对齐任务事前调研；Research/Design/Diag 结论沉淀到 docs/product-decisions 或 docs/plans 并在本索引登记）
- [实际采用版本](kos/UPGRADE_STATUS.md) · [Profile](../.kos/project.json) · [人工证据](kos/universe-keyboard-human-operated-evidence-profile.md)
- [KOS Kit v0.9.0 prospective adoption — UK-006](product-decisions/KOS-UPGRADE-UK-006-v0.9.0-adoption.md) · [review record](kos/upgrade-records/KOS-UPGRADE-UK-006-v0.9.0-round-2.md) · [adoption Assignment](assignments/kos-upgrade-uk-006-v0.9.0-adoption.md) · [post-merge M-02 receipt](evidence/kos-upgrade-uk-006-v0.9.0-post-merge-state-sync-2026-09-25.md) — PR #170 merged 1c14ab6
- [UK-005 release-evidence（parent/P1 engineering scope Closed；Product/Release 分离）](assignments/kos-release-evidence-implementation-001.md) · [P1-A](assignments/kos-release-evidence-implementation-001-p1.md) · [Close receipt](evidence/kos-release-evidence-implementation-001-close-2026-09-16.md) · [F-001 remediation](assignments/kos-release-evidence-implementation-001-p1-f001.md) · [P-01/D-01 fact-only handoff](assignments/kos-release-evidence-implementation-001-p01-d01.md) · [P1-A provenance closure](evidence/kos-release-evidence-implementation-001-p1-rep-q-01-hosted-provenance-2026-09-15.md) · [P1-B Option A](product-decisions/KOS-UPGRADE-UK-005-P1-B-scope.md) · [Upgrade Record](kos/upgrade-records/KOS-UPGRADE-UK-005-release-evidence-v1.md)
- [外部公测发布复盘建议稿](kos/kos-improvement-suggestions-public-beta-release-2026-09-13.md) — **建议稿；未采纳**
- PM 职责与工作规则见 [PM 手册](kos/pm-playbook.md)，写包条款见 [固定条款库](kos/pm-packet-clauses.md)，O41 接力候选见 [O41 接力手册](kos/o41-relay-playbook.md) · [`KOS-O41-IMPL-001`](assignments/kos-o41-impl-001.md)。
- [Legion 机制借鉴设计](kos/legion-lessons.md)（KOS-LEGION-LEARN-001，2026-12-10；**设计稿，未批准未实施**）— 战绩/军衔、lesson 随人走、objectives 全绿判胜三项提案与数据格式草案
