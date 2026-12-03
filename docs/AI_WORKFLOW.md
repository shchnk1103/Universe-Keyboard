# AI_WORKFLOW.md

本文件负责有界执行、协作与交接；领域权限见 [playbooks](playbooks/)，Assignment 合同见
[Policy](ASSIGNMENT_POLICY.md)，架构事实从 [Knowledge Index](KNOWLEDGE_INDEX.md) 路由。
本次澄清依据 [KOS-ASTRA-UPGRADE-001](assignments/kos-astra-upgrade-001.md)；不修改冻结内核。

## 当前指令与项目事实

项目事实、已完成 Gate 和既有合同须回到权威文件。用户在本任务中明确给出的目标、约束、
授权和纠正持续有效；不能因技能、上下文压缩或切换角色重复请求相同授权。
当前有权用户改变既有决定时，记录来源、范围及生效边界，完成适用的 Contract/Assignment
revalidation 后执行依赖动作。不能用聊天摘要替代证据，也不能用旧模板否定当前有效指令。
所有执行仍服从宿主更高优先级指令和权限。用户问进度或补充要求时保留原任务，除非明确取消。

## 阶段与停止

- 先判断请求类型。边界明确的只读问题按 Assignment Policy 例外回答。
- 正式实施先核对 Assignment 和当前阶段 Entry；必填 UNKNOWN 仍阻止 Ready/Active，Executor
  不自行选择 assignee 或改为 N/A。未来阶段依赖必须有命名 owner 与解除证据。
- 当前工作按已批准的阶段依赖进行；未来真机/Gate 未完成不自动阻止独立机器准备，但已有
  全局 Entry 仍有效，不能临时解释为未来依赖以绕开阻塞。
- 阻塞时保存检查点，完成其他独立、已授权且 Entry 满足的工作；缺少决定时给出具体待审结果、
  阻塞动作、来源文件/条款，说明哪些是明文、哪些是自己的解释。
- 请求尚未授权的独立切片前，按 KOS 2.1 ops M-06 先简要说明目标、范围与影响、不包含项和
  完成证据，再请求决定；这不重新确认已授权工作。
- 根因不清先收集证据；已确定故障边界后执行授权修复。常规可逆实现选择自主完成；产品、
  隐私、架构、独立评审和 Release 权威不由执行者推定。

## 验证与证据复用

必需检查与本地 CI 门禁以 [AGENTS](../AGENTS.md)、[CI 分级](CI_CHANGE_CLASSIFICATION.md)
和当前 Assignment 为准。测试验证行为/不变式；机械编辑不强制新增镜像测试，合法合同变化
可更新旧测试，不得弱化断言掩盖失败。改变测试必须运行实际 target。

复用先核对：精确最终内容、比较基线、依赖、命令/覆盖 target、环境、通过结果、采集时间与
重验证触发均适用；证据引用写入交付。rebase/merge 后默认重验证，除非有可审核的等价性证据
且当前门禁允许。过期、内容/环境/依赖改变、覆盖不足、失败或用户明确要求重跑时重新执行。
再次要求 merge 本身不使合格证据失效。必需检查通过后，无新变更/失败/未解疑点就推进交付。

修 CI 时继续修复已授权、本 PR 拥有的失败；范围外失败记录并交回其 owner。测试通过不授予
push、merge 或 Release 权限，草稿 PR 的验证缺口必须明确。

### 风险分级测试

在当前任务明确批准风险分级时：L1 是开发中的定向测试；L2 是交付审查前受影响模块的
回归；L3 是 PR CI、重大集成变更及发布候选的完整回归。分级不修改现有 CI 或发布门禁。
已有可信证据按上述内容、基线、环境及覆盖条件复用；Skipped 必须独立记录，不能计为通过。
单元测试或进程内 UIKit 层级测试不能替代真实设备／系统宿主的 Keyboard Extension UI 证据。

## 委派与连续性

当两个调查或评审子问题独立、有界，且并行能改善速度或覆盖时使用可用 subagent；短任务、
共享状态或依赖链顺序处理。一个责任区一个 writer；对并行写入指定不重叠的文件边界。
Coordinator 负责汇总结论与范围控制；Product/Architecture/Quality 各自保留决定权。
独立 reviewer 必须是未参与实现的 runtime；executor 自检不算独立评审。不可用时记录缺口。
保持逻辑 review lane 和开放 findings，复审绑定新基线。

对决定后新分配的独立 review lane，派发前必须按
[Assignment Policy 的 reviewer packet 合同](ASSIGNMENT_POLICY.md#independent-reviewer-lane-packet-kos-kit-v090-selective-adoption)
冻结目标、排除项、权限/工具/数据边界、正向与完整覆盖条件、预算检查点和停止授权。
Reviewer 越界时先报一个定位、标记未覆盖并停止依赖部分；只能由 Assignment 中指定的权威
批准精确扩围。不得等审查启动后反复发送范围收窄指令。未完整覆盖时结论为 Partial / incomplete。

项目仅选择采用了 KOS Kit v0.9.0 的 reviewer 范围、预算和停止条款，适用于新分配的独立审查
lane；既有 Assignment 和已经分配的 lane 不自动迁移。完整的可选 agent-orchestration 包、
provider/model 路由规则及全局 ORCHESTRATION_PLAN 均未采用。细节与生效边界见
[升级状态](kos/UPGRADE_STATUS.md)；执行时不从线程状态推断权威。
## 验收通道与 Human 真机闸门

任务按「能否只靠机器判对」分两条验收通道，由 PM 写包时判定，并写进任务包头部紧跟
`包头档位` 行之后的 `验收通道` 行：`验收通道：A（人测闸门）` 或 `验收通道：B（按档位）`。
行格式以 [pm-packet-clauses.md](kos/pm-packet-clauses.md)「包头档位与复核重点」为唯一定义。

- **Lane A — UI / 交互 / 真机依赖类**，站点链
  `预检（按本档要求） → 实现 → Human 真机/模拟器体验确认 → Quality 独立终审 → PM 终审 → Publish* → 合并*`。
  `预检` 与 `PM 终审` 来自任务所属档位，Lane A 不跳过它们；`发布*` 与 `合并*` 是 Human
  授权决定，仍在人测确认之后。
- **Lane B — 其余**（纯脚本、纯文档、`KeyboardCore` 纯逻辑）：不改动任何站点，任务按其档位
  走既有站点表。`doc-light` 仍免预检、免独立复核；本闸门只对 Lane A 增加人测确认，
  对 Lane B 不增加任何站点。

任一条件成立即走 Lane A：

- 改动影响用户所见、按键 / 手势手感，或任何动画 / 布局；
- 验收必须运行 App（模拟器或真机）：键盘扩展、输入法行为、TextInput 集成、触感、
  设置 UI、引导页；
- 只能用特定 OS 版本、设备类别或语言环境验证。

拿不准时选 A：多摸一次只多花几分钟，漏掉一次就把缺陷发出去。

验收通道只与改动类型有关，与档位大小无关。唯一会反过来影响档位判断的情形：任务按 `doc-light`
立项、实际却是 UI / 真机改动——那是**分档错误**，应重新定档，不能「升到 Lane A 却保留
`doc-light`」。

Human 结论是**证据，不是站点报告**，落在 `<KOS 任务目录>/reports/human-verify.md`，
由 PM 转述 Human 原话，执行者不写。必填六行：

```
VERDICT: APPROVED | REJECTED
APPROVER: <Human 姓名>
VERIFIED_AT: <YYYY-MM-DD HH:MM Asia/Shanghai>
BUILD: <git sha> @ <configuration> <build number>
ENVIRONMENT: <设备型号 + iOS 版本，或模拟器名称 + 版本>
NOTES: <一到两行，尽量用 Human 自己的话>
```

`BUILD` 由 PM 从 Human 实际运行的那份产物的 `Info.plist` 抄录（`CFBundleVersion` 等字段、Quality 的产物身份核对与 Publish 的重读规则，见
[pm-packet-clauses.md](kos/pm-packet-clauses.md)「人测闸门（Lane A：UI / 交互 / 真机依赖类包）」）。

由此产生六条规则：

1. 没有 `VERDICT: APPROVED` 的 `human-verify.md`，PM 不得为 Lane A 任务冻结 Quality 包。
2. `VERDICT: REJECTED` 以批文原文为冻结输入，回执行者出新的 `-rN` 包。
3. Quality 复读该文件，并在受审 head 的构建产物上重读 `BUILD` 字段，核对**产物身份**（配置 +
   构建号，不只 sha）；缺文件、缺行、产物不可得或 `BUILD` 不符一律 `STOPPED` 回 PM——旧批文
   不算批文。
4. 执行者报告不得声称人测通过；自己在模拟器上的冒烟属于工程证据，不是这道闸门。
5. Human 无法及时给结论时，Lane A 任务停在闸门（park）：不降级成 Lane B、不用
   「Quality PASS」替代、不派发 Publish；停等不是错误状态，超时不自动变成批准。
6. Publish 包冻结批文的 `BUILD`，在发货产物上重读同一字段并记录读到的值，与冻结值**逐字
   一致**才可发布；读不到或对不上返回 `BLOCKED`、不发布，由 PM 在新产物上重跑人测闸门。
   失败模式是**被挡住**，绝不是「没跑过就发出去」。

人测确认在 Lane A 上只做一次，发生在独立复核之前；发布后的 `真机(Human)*` 站不属于 Lane A
路线（档位表 Lane A 行已写明）。squash 合并保留的是被审**内容**，不是被审**产物**——这正是规则
绑在 `BUILD` 上而不是只绑在 sha 上的原因。

之所以要这道闸：自动检查只能证明「编得过、逻辑对」，证明不了「在它上面打字感觉对」。

## 推荐角色

| 角色 | 执行手册 |
|---|---|
| Coordinator | `docs/playbooks/coordinator.md` |
| Context Scout | `docs/playbooks/context-scout.md` |
| Bug Investigator | `docs/playbooks/debug-investigator.md` |
| KeyboardCore Agent | `docs/playbooks/keyboard-core.md` |
| RimeBridge Agent | `docs/playbooks/rime-bridge.md` |
| Keyboard UI Agent | `docs/playbooks/keyboard-ui.md` |
| Main App UI Agent | `docs/playbooks/main-app-ui.md` |
| Test / Release Agent | `docs/playbooks/test-release.md` |
| Documentation Maintainer | `docs/playbooks/documentation-maintainer.md` |

## Stacked PR 约定（KOS 2.1 ops · S-02）

当多个 PR 形成提交栈（前缀 PR 的 commits 是 tip 的子集）时：

1. PR 正文声明：`Stack: base=<branch-or-main> tip=<tip-branch>`，并列出前缀 PR 编号。
2. **优先合并 tip**（含全部 commits）；前缀 PR 在 tip 合入后标记 superseded 或由 GitHub 识别为已合并。
3. tip 合并后执行 State sync 清单（Dashboard / Index / Assignment Current Status）。
4. 不要对同一栈做互相冲突的 squash 重写，除非 Product 明确授权并重开 PR。

## 交接与输出

交接包含目标/范围、精确基线、完成输出、证据、开放 findings、环境、副作用、授权边界与下一
合法动作。跨任务/新会话将这些放进仓库记录；不能只靠聊天重建。Lane A 任务在 `Quality` 之前
还必须有 `reports/human-verify.md`（`VERDICT: APPROVED`，`BUILD` 的 git sha 与被审 head
一致），站点与必填字段见上文「验收通道与 Human 真机闸门」。
当新 Assignment 显式选择 P-01 时，交接必须包含
[`ASSIGNMENT_POLICY`](ASSIGNMENT_POLICY.md) 的发布事实表，且不得把不同 SHA 上的
hosted 绿灯写成 `same-head`。当显式选择 D-01 时，必须在最后一次文档改动之后重跑
指定检查并留下 receipt；更早的测试通过不能覆盖后来写入的 Markdown。
用户回复默认简洁中文，先结果再证据和限制；playbook 格式是交接字段，不要求每次回复复制长表。

KOS validator 是结构证据，不能替代独立 review、Product Gate 或真机证据。
GitHub 认证失败按 [诊断手册](kos/codex-github-cli-auth-troubleshooting.md) 做有界环境对照。
Gate/合并后的状态同步按 [2.1 ops](kos/kos-2.1-operational-maturity.md)，只同步有关镜像。
