# Legion 机制借鉴设计（KOS-LEGION-LEARN-001）

2026-12-10 · 状态：**设计稿，未批准，未实现** · 只读盘点 + 设计提案，不含实现代码。

本文盘点 Alma legion（军团）机制中值得 KOS 借鉴的三点——战绩与军衔、lesson 随人走、objectives 全绿才判胜——并给出 KOS 侧的落地设计。每项含：现状、改动点、数据格式、迁移影响、验收测试思路、风险。

参考对象：
- legion 侧：Alma skill `alma-legion`（`~/.claude/skills/alma-legion/SKILL.md`）与其实际数据文件 `~/.config/alma/legion/legion.json`。
- KOS 侧：`scripts/kos/kos-board.py`、`scripts/kos/kos-pm-poll.py`、`scripts/kos/kos_roles.py`、`scripts/kos/kos_suggest.py`、`scripts/kos/kos_terminal_status.py`、`KOS-ROLES-001/roles/ROSTER.md`、`KOS-ROLES-001/BOARD.md`、任务目录 `CURRENT.json`、`SUGGESTIONS.json`、`REPORT_ACK.json`、`QUEUE.json`。

---

## 〇、legion 是怎么做的（事实层）

对 legion.json 的实测（2026-12-10）与其 skill 文档：

| 机制 | legion 做法 |
|---|---|
| 战绩 | 每个 unit 的 `stats` 记四项：`ops`（参战次数）、`wins`（胜场）、`reworks`（被返工次数）、`minutes`（耗时）。数据与名册同文件（`legion.json` 的 `units[].stats`）。 |
| 军衔 | 由 stats 派生（Recruit 起步，胜场累积晋升）；`alma legion roster` 展示「军衔 + 战绩」，`deploy` 时老兵优先被选。 |
| lesson | `alma legion lesson <callsign> "<text>"` 在返工时把教训写进该 unit 的 `notes[]`（实测字段存在，当前为空数组）——**教训跟着人走，不跟任务走**；`debrief --rework CALLSIGN --why` 一条命令同时记返工与教训。 |
| objectives | squad 的 `orders.objectives` 是**可机械执行的测试命令列表**；`alma legion debrief` 逐条实跑，**全绿才判 won**，否则把失败项退回责任人（`lead send` + 记 lesson），改完再 debrief。判胜不看任何人的口头结论。 |

与 KOS 的根本差异：legion 的「胜/负」由**机器实跑命令**判定；KOS 的「DONE」由**人写的报告首行**判定。KOS 已有人岗名册（ROSTER.md）、座位牌（BOARD.md）、终态词表（kos_terminal_status.py）、报告销账（REPORT_ACK.json）、意见台账（SUGGESTIONS.json）——三点的嫁接都要落在这些既有结构上，不另起平行系统。

---

## 一、战绩与军衔

### 1.1 现状

- KOS 对「人」只有静态名册（ROSTER.md：名字、角色、担任者、角色卡）与瞬时座位牌（BOARD.md：牌子、在途任务、`done=`/`claim=` 时间戳）。**没有任何跨任务的个人累计数据**：做过几单、一次通过率、被返修几次，全靠 PM 翻历史报告目录回忆。
- legion 对应物：`units[].stats = {ops, wins, reworks, minutes}`，随名册同库存放，debrief 时更新，roster 展示。

### 1.2 改动点

1. **新增独立数据文件 `RECORDS.json`**（`<KOS_HOME>/`，与 QUEUE.json 同级）。**不塞进 BOARD.md**：看板是 PM 与工人都高频读写、且是人可手改 Markdown 的「瞬时状态」，战绩是「只应由工具累计的历史账」，混放既涨锁竞争又给人为涂改开口子。这正是任务书「建议独立 JSON」的采纳。
2. **新增工具 `scripts/kos/kos-records.py`**：唯一写入口（类比 kos_suggest 之于 SUGGESTIONS.json）。提供 `record`（登记一条已核验终态）、`show [<名字>]`、`--json` 三个子命令。
3. **累计时机 = PM `ack` 报告时**。kos-pm-poll.py 的 `ack` 已经成功走完「读报告 → 实测 SHA → 幂等销账」全链，且已有一个 ack 后自动动作的先例（KOS-SUGGEST-AUTOREG-001 自动登记意见）。战绩登记挂在同一钩子后：**只有被 ack 的报告才计入战绩**，未 ack 的报告（PM 还没看过）不算数。登记失败只打警告、绝不改变 ack 退出码（沿用 SUGGEST-AUTOREG-SKIPPED 的隔离红线）。
4. **展示接入 `kos-board.py show`**：每行席位尾部追加 `战绩=完成N/一次通过P%/返修R`，数据源 RECORDS.json；文件缺失或损坏时该行省略战绩段并打 stderr 警告——看板可读性永远优先（对齐 PARALLEL_LIMIT.json 缺失回落 4 的先例）。
5. **军衔不做等级头衔，只做排序键**。legion 的军衔最终用途是「派发时老兵优先」；KOS 的对应钩子是 `kos-board.py pick` 的排序。当前排序键是「最久未工作」（done= 时间戳升序），建议改为「最久未工作为主键、一次通过率为次键」——先保证公平轮转不被打破，同资历时战绩好的优先。**不引入军衔称号**：KOS 席位是角色代理制（Lucy/Cole 可换担任者），头衔会鼓励把席位人格化，与「任何 AI 可接任」的 KOS 目标相冲。

### 1.3 数据格式（RECORDS.json 草案）

```json
{
  "schema": 1,
  "members": {
    "Lucy": {
      "completed": 12,
      "first_pass": 9,
      "reworks": 3,
      "last_task": "BUG-106-T9-SELECT-PINYIN-FIX-001",
      "last_completed_at": "2026-12-08T21:40:00+08:00",
      "events": [
        {"task": "BUG-106-...-FIX-001", "report": "BUG-106-.../reports/xxx.md",
         "sha256": "ab12…", "status": "DONE", "at": "2026-12-08T21:40:00+08:00"}
      ]
    }
  }
}
```

口径定义（必须写死，否则跨任务不可比）：
- `completed`：ack 的终态报告中状态 ∈ {DONE, PASS} 的数量。
- `reworks`：ack 的报告中状态 ∈ {CHANGES_REQUESTED, FAIL} 的数量（STOPPED/BLOCKED/PARTIAL 不计入也不惩罚——它们多为外部原因）。
- `first_pass`：`completed` 中该任务**没有任何更早的 CHANGES_REQUESTED/FAIL 记录**的数量。一次通过率 = `first_pass / completed`。
- `events`：append-only 明细，幂等键 = `(report 路径, sha256)`——与 REPORT_ACK.json 同键，天然防重；报告 ack 后被改（SHA 漂移）不会产生第二条战绩，而是由既有的 HASH-DRIFT 守卫报警。

### 1.4 迁移影响

- 纯新增：不动 BOARD.md / ROSTER.md / CURRENT.json / QUEUE.json 的格式。kos-board.py 只加一个只读展示段；kos-pm-poll.py 只加 ack 后一个带失败隔离的调用。
- 历史回填：首版**不回填**（历史报告的 ack 基线不可重建，回填会把估算写成事实）。RECORDS.json 从启用日起从零累计，文档注明「N 来自启用日之后」。

### 1.5 验收测试思路

- 红测：同一报告 ack 两次 → `completed` 只 +1（幂等键生效）；任务先 CHANGES_REQUESTED 后 DONE → `completed=1, first_pass=0, reworks=1`。
- 单文件部署场景：RECORDS.json 缺失 → `kos-board.py show` 正常输出、无战绩段、exit 0。
- 篡改场景见下。

### 1.6 风险

| 风险 | 对策 |
|---|---|
| **人工篡改**（手改 RECORDS.json 刷战绩） | 三条防线：①唯一写入口是工具 + fcntl 锁（沿用 board_lock 模式），文档明文禁止手改（对齐「QUEUE.json 零触碰」式红线）；②每条 event 带报告路径 + SHA-256，校验子命令（`verify`）可重算哈希对账——改数字会留下对不上的账；③REPORT_ACK.json 是独立第二账本，两者交叉比对即露馅。**不追求密码学防伪**（同机同用户场景防的是误改与懒改，不是对抗攻击）。 |
| 指标博弈（为通过率挑简单任务/不敢接难活） | 军衔只做同资历 tie-break、不做淘汰依据；PM 看板同时展示返修绝对数。这是管理问题，工具只负责不把数字藏掉。 |
| 角色代理制下「人」指代漂移（Lucy 换了担任者） | events 记录的是**席位名**（Lucy），不是底层模型。文档注明：战绩属于席位；换担任者时由 Human 决定是否清零（默认不清零，与新担任者「继承席位」语义一致）。 |

---

## 二、lesson 随人走

### 2.1 现状

- KOS 的教训目前有三个去向，**都不随人**：①报告末尾「观察与改进意见」→ kos_suggest 登记进 SUGGESTIONS.json（面向流程/工具，按 topic 聚合）；②PM-LOG/problems-ledger.md（事故台账）；③角色卡（Lucy.md 等，人工沉淀，无写入纪律）。
- 结果：某个席位在 CHANGES_REQUESTED 里暴露的具体毛病（例：「改 BOARD.md 前忘了先开锁」「报告首行没写裸终态」），下次**同一个席位**领**同类任务**时没有任何自动提醒，全靠 PM 记性。CHANGES_REQUESTED 报告本身只在 kos_handoff.py 的复跑白名单里被机器读取，教训文本从不被工具消费。
- legion 对应物：`lesson <callsign>` 写入 `units[].notes[]`，下次 spawn 该 unit 时其 brief 可携带。

### 2.2 改动点

1. **新增 `LESSONS.json`**（`<KOS_HOME>/`），按席位名存教训条目；**不放 ROSTER.md 附档**：名册是人人可读的角色卡索引，教训流水账混进去会稀释名册，且 ROSTER.md 无锁、手改频繁。ROSTER.md 的角色卡（Lucy.md）仍是「人工沉淀的长效规则」归宿——LESSONS.json 是它的**机器可读前置层**。
2. **写入者：复核者（Quality/Preflight）写初稿，PM 在 ack 时确认落账**。理由：教训产生在复核现场，PM 二手转写会失真（「PM 不追因」规则的精神是减少 PM 转述，不是让 PM 当誊写员）；但直接由复核者工具落账会绕过 PM 的 ack 闸门。折衷：复核报告的「观察与改进意见」段里，**针对执行席位的教训用标记小节写出**（格式见下），PM `ack` 该报告时由 kos-pm-poll.py 自动提取落账——复用 SUGGEST-AUTOREG 的既有钩子与幂等机制，零新增人工步骤。
3. **读取时机：`kos-board.py claim` 成功时自动打印**该席位未关闭且与任务类别匹配的教训（领牌即提醒，不需要任何人记得去查）；PM 用 `kos-block.sh` 生成派发块时附带同一清单（可选开关）。
4. **任务类别匹配**：教训条目带 `tags`（自由词，如 `board-lock`、`report-format`、`rime-lua`）。首版匹配规则刻意简单：任务 ID 前缀（BUG/UI/KOS/…）+ 派发角色的交集判断；宁漏勿错配，错配提醒会教会人无视提醒。

### 2.3 数据格式

报告内标记小节（复核者写，人读也通顺）：

```markdown
### 教训（@Lucy）
- [board-lock] 改 BOARD.md 前必须先走 kos-board.py，不得手编；本次手编导致锁外写。
```

LESSONS.json：

```json
{
  "schema": 1,
  "lessons": [
    {
      "id": "L-20261210-001",
      "member": "Lucy",
      "tags": ["board-lock"],
      "text": "改 BOARD.md 前必须先走 kos-board.py，不得手编。",
      "source": {"task": "KOS-XXX-001", "report": "…/reports/quality-r1.md", "sha8": "ab12cd34"},
      "status": "open",
      "created_at": "2026-12-10T11:00:00+08:00",
      "recurrences": 0
    }
  ]
}
```

- **去重**：幂等键沿用 `[task, 报告 sha8, 原文]`（与 kos_suggest 完全一致，复用 `register_report` 的幂等语义）；**跨任务语义去重**靠 `member + tags + 文本归一化` 命中既有 open 条目时 `recurrences + 1` 而非新增——「同一毛病再犯」正是最该浮出的信号，recurrences ≥ 2 时 claim 提醒升级为醒目行。
- **关闭**：教训不写死。席位在后续任务报告中可引用 `L-xxxxxxxx-001 已遵守`；PM ack 时计数，连续 3 次任务未再犯 → 自动转 `status: learned`（不再提醒，档案保留）。也可由 PM 手动 `kos-records.py lesson close <id>`。

### 2.4 迁移影响

- 纯新增文件 + 两处读取钩子（claim 提醒、派块附件）。报告的「观察与改进意见」段格式**向后兼容地扩展**：新增 `### 教训（@名字）` 小节为可选；kos_suggest 的既有解析不受影响（它认的 section 名列表不变，教训小节不进 SUGGESTIONS.json——一个进「流程意见账」，一个进「个人教训账」，两账分离）。
- 历史 CHANGES_REQUESTED 报告不回填（同 1.4 的理由）。

### 2.5 验收测试思路

- 复核报告含两条 `@Lucy` 教训 → ack 后 LESSONS.json 恰增两条；重复 ack 字节不变。
- Lucy claim 新任务（同前缀）→ 输出含教训提醒与 recurrences；换 Ivy claim 同任务 → 不显示 Lucy 的教训。
- 连续 3 次 ack 含「已遵守」引用 → 条目转 learned，claim 不再提醒。

### 2.6 风险

| 风险 | 对策 |
|---|---|
| 教训写成人身攻击/泛泛而谈（「下次认真点」） | 写入格式要求「标签 + 可执行的一句话」，PM ack 时有权拒收（不 ack 该小节）；recurrences 只由机器计数，不评价人。 |
| 提醒噪音疲劳 | 每次 claim 最多显示 3 条（按 recurrences 降序）；learned 即静默。 |
| 谁写的争议（复核者记错人） | source 字段留报告 SHA 溯源；`@名字` 写错时 PM 在 ack 前可要求复核者更正——ack 闸门天然是纠错点。 |

---

## 三、objectives 全绿才判胜

### 3.1 现状（已落地：KOS-OBJECTIVES-001）

- 已实现 `scripts/kos/kos-objectives.py`（`check` / `run` 子命令，支持 `test_passes`/`cmd`、`file_exists`/`file_contains`、`sha256` 三类断言），并接入 `scripts/kos/kos-pm-poll.py`（`ack` 与 `ack --all` 在 lint 闸门与冻结哈希之前执行，任一条失败即 fail-closed 拒绝写入 `REPORT_ACK.json`；未声明的旧任务放行并打印提示）与 `scripts/kos/check_report.py`（首行为 `DONE`/`PASS` 且存在 `objectives.json` 时输出 `== objectives` 核验结果）。
- 任务包可通过在 `<task-dir>/instructions/objectives.json` 声明机器可判定的验收条件，最小示例：

```json
{
  "schema": 1,
  "objectives": [
    {"id": "o1", "type": "test_passes", "cmd": "python3 -m unittest scripts/kos/tests/test_kos_objectives_001.py"},
    {"id": "o2", "type": "file_exists", "path": "reports/code-r2.md", "file_contains": "DONE"}
  ]
}
```

### 3.2 改动点

1. **任务包增加 `objectives.json`**（任务目录 `instructions/` 下，与 params.txt 同级；其 SHA-256 记入 CURRENT.json 新字段 `objectives_sha256`，享受与包体同等的冻结哈希守卫）。
2. **每条 objective 是可机械判定的断言**，三类起步（覆盖任务书例子，均为「跑一条命令看退出码」）：
   - `{"type": "test_passes", "cmd": "…"}`：指定测试命令退出码为 0；
   - `{"type": "file_exists", "path": "…"}` / `file_contains`：指定文件存在/含指定文本；
   - `{"type": "sha256", "path": "…", "expect": "…"}`：指定文件哈希一致（防「报告说改了其实没改」）。
3. **新增 `scripts/kos/kos-objectives.py <TASK-ID>`**：读 CURRENT.json 定位包，逐条执行判定，输出逐条 PASS/FAIL 与总判；**worker 交报告前必须自跑并把输出贴进报告**（写入派发块固定条款），PM ack 前抽查重跑。
4. **终态语义收紧**：objectives 存在且未全绿时，报告首行**只允许 PARTIAL 或 FAIL**；写 DONE 会被 `check_report.py` 的扩展规则拦下（lint 调用 kos-objectives 重算——只读校验，不执行写操作类 objective；首版三类全是只读的，天然满足）。

### 3.3 判定脚本接口草案

```
kos-objectives.py run <TASK-ID> [--json]
  exit 0：全部 PASS        输出：OBJECTIVES: ALL GREEN (3/3)
  exit 1：存在 FAIL        输出：逐条 FAIL 详情（见下）
  exit 2：无 objectives（该任务未声明，按旧流程人工判断——不向旧包追溯）

失败输出格式（每条一段，方便 PM 直接转贴退回）：
  FAIL [2/3] type=test_passes
    cmd: xcodebuild test -scheme KeyboardCore -only-testing:KeyboardCoreTests/T9Tests
    exit: 65  (ran 2026-12-10 12:01, 耗时 43s)
    tail: <该命令 stderr/stdout 末 20 行>
  总判：OBJECTIVES: 2/3 GREEN → 报告首态只允许 PARTIAL
```

objectives.json 草案：

```json
{
  "schema": 1,
  "objectives": [
    {"id": "o1", "type": "test_passes",
     "cmd": "xcodebuild test -scheme KeyboardCore -only-testing:KeyboardCoreTests/T9Tests",
     "why": "T9 选字回归"},
    {"id": "o2", "type": "file_exists", "path": "docs/kos/legion-lessons.md", "why": "交付文档"},
    {"id": "o3", "type": "sha256", "path": "scripts/kos/kos-board.py",
     "expect": "ab12…", "why": "冻结文件未被顺手改"}
  ]
}
```

每条带人读 `why`（legion 的 objectives 是纯命令；KOS 的报告文化要求每条判定能说出理由，退回时工人知道为什么算没过）。`id` 供报告引用（「o2 PASS」）。

### 3.4 迁移影响

- **不追溯旧包**：objectives.json 缺失 = 旧流程（exit 2）。新包由 PM 在写包时（kos-draft.py 模板）选择是否声明——小任务（task-size-tiers 的 small tier）默认不声明，避免给文档微调类任务加机器枷锁。
- check_report.py 的扩展是**新增一条可选规则**：仅当 CURRENT.json 含 objectives_sha256 时触发。 lint 失败信息列出 FAIL 的 objective id。
- 命令执行安全：objectives 由 PM 写包时定义、随包冻结哈希；worker 与 lint 只是执行者。首版白名单三类全只读；`test_passes` 的 cmd 在派发块里原样可见，Human 粘贴派发前即可审查——这与「包内容 Human 可见可审」的既有信任模型一致。

### 3.5 验收测试思路

- 构造三 objective 任务：先让一条失败 → `run` exit 1，报告写 DONE 被 lint 拦，改 PARTIAL 放行。
- objectives_sha256 与磁盘文件漂移 → 冻结哈希守卫报警（复用 kos-pm-poll 既有机制）。
- 无 objectives 的旧任务目录 → exit 2，check_report 行为与现状逐字节一致（回归保护）。

### 3.6 风险

| 风险 | 对策 |
|---|---|
| objective 本身写错（测试命令在本机跑不了）→ 工人永远 PARTIAL | objectives 随包预检：kos-pkg-lint 增加「干跑 objectives」可选检查；写错的责任在 PM 不在工人，退回时注明。 |
| 「全绿」替代人的判断，质量底线下降 | objectives 是**地板不是天花板**：全绿只是 DONE 的必要条件，Quality 复核照旧。文档写明「全绿≠质量好，只≠没做」。 |
| 命令执行面扩大（ lint 跑任意命令） | 首版三类全只读；test_passes 只允许白名单 runner 前缀（xcodebuild test / swift test / python3 -m pytest），在 kos-objectives.py 内硬编码，不接受包内自定义解释器。 |

---

## 四、实施顺序建议（若批准）

1. **三（objectives）先行**：价值密度最高（直接堵住「自报 DONE 无人核」的洞），且不依赖一、二。
2. **一（战绩）随后**：其数据源（ack 钩子 + events）与三的落地共享 kos-pm-poll 改动，一起改 ack 链路最省。
3. **二（lesson）最后**：依赖一的席位账已存在，且「教训随人走」的提醒价值需要时间积累才显现，急不得。

三项均为纯新增文件 + 既有工具的隔离钩子，任何一项单独可回滚（删文件 + 摘钩子），不触碰在途任务。

---

## 附：本设计的自检清单（对齐任务书验收）

- [x] 三项均含：现状、改动点、数据格式、迁移影响、验收测试思路、风险
- [x] 战绩数据落独立 JSON（RECORDS.json），不进 BOARD.md；防篡改以 ack 报告为依据自动累计
- [x] lesson 写入格式、去重、写入者（复核者写、PM ack 落账）均已定义
- [x] objectives 判定脚本接口草案与失败输出格式已给出；全绿才 DONE、否则 PARTIAL
- [x] 未写实现代码；未改动 repo 既有文件（仅新增本文档并登记 KNOWLEDGE_INDEX.md）
