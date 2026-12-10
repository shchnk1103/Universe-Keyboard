# 4 档路由、部门池与直通（O129）

本文件是 4 档站点表、选人路由与直通条件的操作全文。绑定红线在 `AGENTS.md`：4 档不改变本地 CI、CI 分级与 Swift 格式硬门槛；只有 `feature` 必走设计 + 架构审查；`doc-light` 免预检、免独立复核；升降级只升不降；部门池实名领牌、禁止代领、子代理不占第二张牌。PM 操作摘要见 [pm-playbook.md](pm-playbook.md)。

## 部门池派发细节（O113 / O118 / O110）

- **部门池派发与实名领岗（O113）**：按部门池派发时，派发块只写部门名（如 `Executor（代码）部门`、`Quality 部门`、`Publish 部门`），不点名具体员工。部门全员名单与流转规则见外置 KOS 家目录 `KOS-ROLES-001/roles/ROSTER.md`（`KOS_HOME`，默认 `~/.kos-work/Universe-Keyboard`）。接单者开工前运行 `python3 scripts/kos/kos-board.py claim --role <部门> --task <TASK-ID>`（`~/.kos-work/Universe-Keyboard/tools/` 下的 Phase 1b 转发器对 `kos-board.py`、`kos-pm-poll.py`、`kos-seat-preflight.py` 三个入口仍可选且有效），在排他锁下原子领取一个空闲牌；报告以领到的真实姓名署名，收尾以同一实名运行 `python3 scripts/kos/kos-board.py set <名字> idle <TASK-ID>`。严禁代领或冒用同部门同事名字。
- **子代理沿用父会话身份（O118）**：`claim` 与 `set ... idle` 仅由顶层主会话各执行一次；主会话派生的 `subagent` 沿用父会话已领取的员工身份开展工作，严禁重复运行 `claim` 或 `set ... idle` 占用第二张牌。
- **PM 状态表与轮询入口（O113）**：PM 回复中的并行状态表包含 `部门` 列；查返报统一通过 `python3 scripts/kos/kos-pm-poll.py`（`tools/` 转发器仍可选且有效；及 `kos-report-lint` / 技能入口）完成，不逐会话私查。
- **Publish 排队兜底（O110）**：Publish 支持交回 `WAITING_CI`——托管 CI 连续 `queued` 超过 10 分钟时，Publish 可交回报告并释放看板；CI 恢复运行后重新领牌继续，不长期占牌等待。落实本条时可用仓库脚本 `scripts/kos/ci_watch.sh`（`--queued-limit-min` 默认 10 分钟，退出码 3 表示 `WAITING_CI`）。

## 直通接力开工领牌（O129）

`scripts/kos/kos_handoff.py` 的 `relay-exec` / `relay-quality` 两处直通已按部门池出块，只写部门名（Executor（代码）部门 / Executor（文档）部门 / Quality 部门），并附 `kos-board.py claim --role <code|doc|quality> --task <TASK-ID>`；前序参与者只出现在 `--exclude` 提示里，不再指定接班人。这两处直通不再调用 `kos-board.py pick`，也不以 `PICK [` 为出块门禁。

交付另有路径闸，与本表的站点顺序正交：产品路径和诊断交付须先本地构建、安装并取得 Human 真机批文，才能 push 跑 CI，CI 全绿后合并；纯工具文档可正常 push 跑 CI。详见 [merge-gate.md](merge-gate.md)。`ui-tweak` 若改到产品路径，同样先真机再 push。

**Lane A 的直通门（Human 2026-12-03）**：Lane A 任务在 `reports/human-verify.md` 达到
`VERDICT: APPROVED` 之前，不得出 `relay-quality` 直通块；执行者拿到 `DONE` 就直通 Quality
属于越过人测站。这是 **PM 在出块前检查的内容前置条件**，不是 `TIER_PROFILES` 变更——
`kos_handoff.py` 的代码未改动，也不声称脚本会强制它。通道判定见上一节的「验收通道与 4 档
正交」。

## 会话复用边界与强制领牌收尾（Human 2026-11-28 批准）

- **空白会话 vs 空闲会话复用**：独立审查 / 门禁角色（架构、质量、预检）**必须**用全新空白会话，或一个未参与目标任务撰写与实现的会话；Executor（代码 / 文档）与 Publish 不要求每包新开空白会话，可在同部门内复用上下文干净的空闲会话。
- **强制领牌与必定释放（`finally: set idle`）**：每个顶层 agent 会话在读取 / 执行任务前**第一步**运行 `kos-board.py claim`；交出**任何**终态报告（`DONE`、`PASS`、`CHANGES_REQUESTED`、`STOPPED`、`BLOCKED`、`WAITING_CI`）之前，必须以 `finally` 语义运行 `kos-board.py set <名字> idle <TASK-ID>`——异常与中途退出路径同样要释放，不允许占牌结束。
- **Publish 池别名**：领牌命令为 `kos-board.py claim --role "Publish" --task <TASK-ID>`；不要传 `"Publish 部门"`，后者返回 `CLAIM: NONE`。

**代码与测试复用及渐进模块化（Human 2026-11-28 批准）**：执行者先检索并复用既有生产辅助函数与共享测试夹具，不复制样板代码；可复用的探针 / 测试应干净地提升进测试套件（不写死本地路径或 UDID，E9 口径一致）。新增或修改的源码文件保持模块化：约 300–400 行软上限，纯逻辑下沉 `Packages/KeyboardCore`，超长文件按 PF-055 渐进拆分。PM 把这些写进验收门禁（见 [pm-playbook.md](pm-playbook.md) §2.5）。

## 分级原则

- 任务按范围与风险进入 4 档流程。只有 `feature` 档必走设计 + 架构审查；`code-fix` / `doc-rule` / `doc-light` 按各自档位执行，`doc-light` 免预检、免独立复核。
- `doc-rule` / `code-fix` / `feature` 档涉及实现或要原样写入仓库文字的包，按档位经独立只读预检；`doc-light` 不进入预检站。
- 有独立复核站的档位按复核发现分级：仅文字的小问题发布前以小提交修正、只复核改动部分；代码 / 设计问题按整轮处理。
- 本节只分流协作站点，不改变 `AGENTS.md` 本地 CI 门禁、[CI 分级](../CI_CHANGE_CLASSIFICATION.md)、Swift 格式硬门槛与既有文档 / 测试 / CI 分类要求。Assignment 仍按 `docs/ASSIGNMENT_POLICY.md` 与 Human 2026-11-06 小任务口径处理，4 档不推翻该口径。

## 4 档任务流程与职责路由（Human 2026-11-14 批准）

依据 Human 2026-11-14「按你的建议定」及 `KOS-WORKFLOW-001` 设计稿 v1 / `human-decision-20261114.md`。箭头表示当前站 PASS / DONE 后进入下一站；`*` 为需要 Human 授权的站，脚本只出块，不自动越过。

| 档位 | 适用 | 站点 |
|---|---|---|
| `doc-light`（轻文档） | 仅改说明文字、台账；不碰规则、已冻结事实与对外文案 | `PM 写包 → 实现·文档 → PM 终审（链接门 / 机械核对）→ 发布* → 合并*`；免预检、免独立复核 |
| `doc-rule`（规则文档） | 改手册、`AGENTS.md`、KOS 规则、对外文案、隐私 / 官网 | `PM 写包 → 预检 → 实现·文档 → PM 终审 → 发布* → 合并*` |
| `code-fix`（小型代码修复） | 单个 PR；不碰数据格式 / 存储 / 同步 / 网络 / 权限 / 隐私承诺 / RIME 方案语义 | `PM 写包 → 预检 → 实现·代码（红测）→ 独立复核 → PM 终审 → 发布* → 真机(Human)* → 合并*` |
| `feature`（大型功能） | 多 PR、跨模块，或触及上述核心 / 语义边界 | `设计(Nick) → 架构审查(Alex) → PM 写包 → 预检 → 实现·代码 → 独立复核 → PM 终审 → 发布* → 真机(Human)* → 合并*`；架构审查 PASS 报告进入包冻结输入后，预检→实现 与 实现→独立复核 两处可 relay 直通 |
| `Lane A`（验收通道 A；跨档位，其余站点按任务所属档位） | UI / 交互 / 真机依赖：影响所见、手感或动画 / 布局；须运行 App 验证；或只能特定 OS / 设备 / 语言验证 | `PM 写包 → 预检（按本档要求） → 实现 → Human 真机/模拟器体验确认 → Quality 独立终审 → PM 终审 → Publish* → 合并*` |
| `Lane B`（验收通道 B） | 纯脚本、纯文档、`KeyboardCore` 纯逻辑 | 按本档位原站点表执行，不增不减（`doc-light` 仍免预检、免独立复核；档位要求 `真机(Human)*` 时照旧） |

表内「设计(Nick)」「架构审查(Alex)」保留 Human 2026-11-14 批准原文。自 O125 起两人同属「架构 / 设计」部门池：两站仍都必须有人做且不自审，派发不预绑个人，按空闲与 `--exclude` 分配。本表不改批准原文。`Lane A` 行即 2026-12-03 批准的人测闸门：Lane A 的任务，`真机(Human)*` 站不出现，改由复核前的人测确认承担；`code-fix` / `feature` 行里的 `真机(Human)*` 只对 Lane B 任务生效。

另保留两类单站任务：**只读诊断**（只读 → PM）与**纯 Human 事务**（不过流程）。表末“`code-fix` 档按 Human 决定在下一个新的代码缺陷任务试行，一个任务跑完前不转正”的措辞已过时：该档位已在仓库内被广泛使用。此处不编造新的 Human 转正日期或政策变更，只标明该试行表述相对现行用法已经陈旧；也不推翻 2026-11-06 小任务口径。

### 验收通道与 4 档正交（Human 2026-12-03）

验收通道由**改动类型**决定，与 4 档**正交**：档位不变、只决定 Human 体验站放在哪一段。
`code-fix` 改键盘布局是 Lane A，而 `feature` 只动 `scripts/kos/` 是 Lane B。两行已并入上方
站点表；本节只写判定口径与产物。

任一条件成立即 Lane A：

- 改动影响用户所见、按键 / 手势手感，或任何动画 / 布局；
- 验收必须运行 App（模拟器或真机）：键盘扩展、输入法行为、TextInput 集成、触感、
  设置 UI、引导页；
- 只能用特定 OS 版本、设备类别或语言环境验证。

Lane A 的路线里没有发布后的 `真机(Human)*` 站：人测确认在独立复核之前做一次，`BUILD` 从产物
读出、Quality 在受审产物上重读核对（规则见 [pm-packet-clauses.md](pm-packet-clauses.md)「人测闸门
（Lane A：UI / 交互 / 真机依赖类包）」）；Publish 在发货产物上再读一次，读不到或对不上返回
`BLOCKED`，由 PM 重跑人测闸门。Lane B 不改动任何站点，按档位原表执行。拿不准选 A。

若任务按 `doc-light` 立项、实际却是 UI / 真机改动，那是分档错误：重新定档，不能「升到
Lane A 却保留 `doc-light`」。

PM 在任务包头部紧跟 `包头档位` 行之后写 `验收通道：A（人测闸门）` 或 `验收通道：B（按档位）`；
行格式与必填规则以 [pm-packet-clauses.md](pm-packet-clauses.md)「包头档位与复核重点」为唯一定义。
人测产物为 `<KOS 任务目录>/reports/human-verify.md`（`VERDICT` / `APPROVER` / `VERIFIED_AT` /
`BUILD` / `ENVIRONMENT` / `NOTES` 六行），由 PM 转述 Human 结论；没有 `VERDICT: APPROVED`，
PM 不冻结 Quality 包。字段全文与派生规则见 [AI_WORKFLOW.md](../AI_WORKFLOW.md)「验收通道与
Human 真机闸门」。

## 两个已实操的子型（外置工具 code-fix 与 ops-approved 单站维护）

以下是近期实操中已跑通、随 O210 明确成文的两个子型。它们是 4 档主干上的特例，不推翻上表；红线全部不变：禁止未授权强删或 `--force`，写入被拒即停，冻结冲突即停。

### `code-fix`（外置 KOS 工具子型）

适用面已收窄。凡是权威副本已在 `scripts/kos/` 的脚本（包括 Phase 1b 的 `kos-board.py`、`kos-pm-poll.py`、`kos-seat-preflight.py`，以及其他已入库的 KOS 工具），对其修改属于仓库内改动，要走标准的 in-repo `code-fix` / `doc-rule` / `feature` 档，不再适用「外置文件不入主仓库」、免预检 / 免发布的本子型。

本子型仅适用于仍只存在于仓库之外、且权威副本不在 `scripts/kos/` 的外置产物的小修，并且不涉及主仓库 Swift / CI / 规则文本。站点序列：

`PM 写包 → 实现·代码（仓库外隔离红测）→ 独立复核（Quality）→ PM 闭环`

- **免 `预检` 站、免 `发布/真机/合并` 站**：仅当改动确实不入主仓库、无 push / PR 动作时成立；包经 `kos-pm-next.py freeze-and-dispatch` 校验（含冻结 SHA 与互斥检查）后即可派发。
- 红测在仓库外隔离目录进行，不写主检出。
- 一旦改动触及主仓库文件（Swift、`scripts/kos/`、`AGENTS.md`、`docs/**`），本子型不再适用，回到标准 `code-fix` / `doc-rule` / `feature` 档。

### 单站授权维护（`ops-approved`）

适用：清理 / 对齐 / 脱水等一次性维护动作。规则：

1. **不借用 `doc-light` 帽子**：维护动作与「仅改说明文字」是两类事，走本子型而非降档。
2. 任务包必须带 **`Human 预批准项`**（随 SHA 冻结），并优先附**只读盘点前置依据**（先盘点出对象清单与证据，再授权执行）。
3. 经 **1 站安全执行并回执**即闭环：执行者按包内对象清单操作，产出回执报告（对象、删前 SHA、检查结果、实际结果），交回 PM 终审。
4. 硬禁令不变：禁止未授权强删 / `--force`；任何删除命令失败或被拒立即停止整批并保留检查点；受保护对象豁免。

### `ui-tweak`（UI 轻量微调子型，Human 2026-12-08 批准）

适用：只改纯视觉常量或文案（字号、间距、颜色、字符串等），不碰逻辑、状态机、持久化、布局框架或交互语义。站点序列：

`PM 写包 → 实现·代码 → 独立复核（Quality）→ PM 终审 → 发布* → 合并*`；**免 `预检` 站**。

- 验收通道仍按改动类型判定（Lane A / Lane B，见上节「验收通道与 4 档正交」）：改到所见手感或必须运行 App 看效果时按 Lane A 走人测闸门；拿不准选 A。
- 可与同批其它互不冲突、均已过 Quality 的任务**打包合并**（规则见 [github-publish.md](github-publish.md)「多任务合批 Publish」），也可直通验收，不单开一轮发布。
- 范围一旦扩到逻辑 / 状态 / 存储 / 布局框架，就回到 `code-fix` 或 `feature` 档，不能留在本子型。

### 接力派发出块（O207 对齐方向）

接力 / 直通派发块统一由**顶层主会话**输出；派发块角色**固定写部门名**（如 `Executor（代码）部门`、`Quality 部门`），不点名具体员工，也不写中间人名字。子会话只按块内指引领牌开工，不自行出块、不重复领牌。

**通用站点转移**：PASS / DONE 进下一站；FAIL（预检 / 复核）回到写包者 PM 出 `-rN` 修订包，并原样交回同一位审查者复检；PARTIAL 交 PM 判断是否可继续；STOPPED / BLOCKED 升级 PM；同一站连续 FAIL 达 3 轮升级 Human。每站的 PASS 是该角色独立结论，不由流程脚本替代。

**升降级只升不降**：任一站发现范围超出当前档位时，在报告写「请求升档：<目标档>，理由…」，PM 按更重一档的剩余站点继续；拿不准时选更重一档。降档仅限 PM 或 Human 决定。

**选人路由与必填字段**：派发按职责而非固定 AI 品牌；同职责内优先选「空闲 + 最久未工作」（配合 `python3 scripts/kos/kos-board.py pick --role ...`，`tools/` 转发器仍兼容），排除忙碌人员和存在独立性冲突的人员；无人空闲则写「无人空闲」并升级 PM，Human 可改派。执行包首部必须写明**包头档位**与**复核重点**（PM 最关心的 1–3 点）。其中 `scripts/kos/kos_handoff.py` 的 `relay-exec` / `relay-quality` 两处直通已改为 O129 部门池 + 开工领牌，不适用本段的 pick 选人，也不把人名写入派发块；`kos-board.py pick` 仅适用于仍走 pick 的路径（例如 `kos_handoff.py final` 的自动选下一站）。

**本轮未含范围**：设计稿第 6 节外部新工具 `kos-handoff.sh`、第 10 节的 `docs/kos/workflow-profiles.md` 与 KOS 家目录名册职责列不在本轮写入仓库，也不新增仓库脚本依赖。继续使用现行 `scripts/kos/kos_handoff.py`：`relay-exec` / `relay-quality` 按 O129 部门池 + `kos-board.py claim` 出块；`kos-board.py pick` 仍用于上述仍走 pick 的路径（例如 `final` 自动选下一站），并非已废弃。后续工具 / 名册改造须另包授权并经同样预检。

**执行者自主权（Human 2026-11-20 批准）**：执行者可自主使用 `subagent`、`herdr` 等工具完成任务，在报告如实写明是否使用；独立审查（预检 / 架构 / 质检）保持跨会话独立性声明不变。

**PM 职责边界与台账同步（Human 2026-11-20 批准）**：PM 只定目标、边界、不变量与验收门禁，具体技术实现交由架构 / 设计部门与代码执行者决定；合并后的 `PORTFOLIO.md` 与 `docs/releases/vX.Y.Z.md` 台账同步交由文档执行者处理。

### 执行者直通冻结下一站（`prepare-next`）

执行者在本站报告达到 `DONE` / `PASS`、且本人已交牌之后，运行 `python3 scripts/kos/kos_handoff.py prepare-next` 冻结下一站指令包并打印正式派发块。不得手写下一站包。Quality 是通过态报告之后的默认下一站；转向 Publish 必须有 Quality `PASS` 报告，并带显式 Human `--authorized-publish`。任务上仍有「工作中」牌子时该命令拒绝执行。本命令不授予派发权，也不替代 Publish 所需的 Human 授权。

4 档流程已同步固化为 `scripts/kos/kos_handoff.py` 的 `TIER_PROFILES`（`kos_handoff.py profile --grade <档位> [--action <relay-exec|relay-quality>]`）：`relay-exec` 允许 `doc-rule` / `code-fix`，`relay-quality` 允许 `code-fix`；`feature` 档架构审查 PASS 后放开两处 relay 直通（`relay-exec` 与 `relay-quality` 均强制复算冻结输入中 `arch-*` 报告的 SHA-256 与首行 PASS，缺项/篡改/非 PASS 一律 STOPPED 回 PM）；`doc-light` 严禁越级直通。工具子命令与该表同源校验。

## 协作约定中的低频条目

- 每日复盘（Human 2026-10-27）：当天确实做了工作时，总结当天遇到的问题和能纳入经验的举措；PM 用大白话说明当天做了什么。
- 会话归档（Human 2026-10-28）：会话被归档会断开 Remote Control，取消归档后不会自动恢复。
- 在链接 worktree 中提交、fetch 或 push 时，任务包点名允许写入的主检出 `.git` 路径（`worktrees/<名>/`、`objects/`、相关 refs 与 reflog）并列出排除项。
- 授权与派发消息保持简短，固定为：任务名、角色、包路径、SHA-256 与“授权，直接执行”；`kos-block.sh` 生成的完整派发块还会自动追加两行领牌/交牌尾注（「领取：」与「交牌」），不可手删；发送时用 `--print` 打印块全文，不要手抄。批准项写进任务包的“Human 预批准项”，随 SHA 冻结。
