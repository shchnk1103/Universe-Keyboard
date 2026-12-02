# 角色名册

> **Live roster (authoritative):** The current department pools and roster
> seats live outside the repository at
> `/Users/doubleshy0n/.kos-work/Universe-Keyboard/KOS-ROLES-001/roles/ROSTER.md`.
> This in-repo file does not copy runtime “当前担任者” notes, which rot; that
> live roster is the source of truth for holders.

As of the 2026-12-02 alignment with that live roster, KOS has six department
pools and 13 roster seats. PM is Jack and is not a dispatch pool.

| 部门池 | 全员名单 |
|---|---|
| Preflight 部门 | Pete、Reed |
| Executor（代码）部门 | Cole、Lucy、Ivy |
| Executor（文档）部门 | Sam、Wendy |
| Quality 部门 | Quinn、Maya、Vera |
| Publish 部门 | Wendy、Sam |
| 架构 / 设计 部门 | Nick、Alex |

Publish is a real dispatch pool (Wendy, Sam). The 2026-11-07 wording below
that “发布不另设角色，由 Wendy 或 Lucy …” is a historical snapshot and must
not be read as the current rule.

> **Portable kernel cross-link (O116 / KOS-O116-DOCS-CROSSLINK-001):** A trimmed portable kernel for this document lives in the external `kos-agent-kit` repo at `kos-agent-kit/core/permanent-roles.md`. The general-purpose kernel belongs to `kos-agent-kit`; this repo keeps the full authoritative English version and the project-specific instance. This note is a cross-link only — no rule text is changed here.

## 2026-11-07 七席快照（历史）

下表前六行与冻结名册一致；第七行 Alex 于 2026-11-09 补登（Human 2026-11-07 原话：‘我觉得叫 Alex 很好，可以按照你的建议继续’，见定案⑤）。名册已转为正式；担任者按任务指定，不绑定某个 AI 品牌（见下方定案④）。

| 名字 | 角色 | 当前担任者 | 角色卡 |
|---|---|---|---|
| Jack | PM | Claude | Jack.md |
| Nick | Architect | 待定 | Nick.md |
| Lucy | Executor（代码） | 待定 | Lucy.md |
| Wendy | Executor（记录/文档） | 待定 | Wendy.md |
| Pete | Preflight | 待定 | Pete.md |
| Quinn | Quality | 待定 | Quinn.md |
| Alex | 名册新增角色；Human 2026-11-07 原话确认名字 Alex，并说可以按照建议继续。职责原文不在本包冻结记录里 | 待定 | Alex.md |

职责与禁止项各取角色卡原句，不改含义。

| 名字 | 职责 | 禁止 |
|---|---|---|
| Jack | 定方向、写并冻结包、核对报告、对 Human 说人话 | 写 push/PR/merge/删除/下载；扩大范围；改接力表；处理自己产出的交付物的验证。 |
| Nick | 设计与 Architecture 审查 | 写 push/PR/merge/删除/下载；扩大范围；改接力表；处理自己产出的交付物的验证。 |
| Lucy | 按包在 worktree 写代码测试并本地提交 | 写 push/PR/merge/删除/下载；扩大范围；改接力表；处理自己产出的交付物的验证。 |
| Wendy | 只改文档/台账/PM 记录类文件 | 写 push/PR/merge/删除/下载；扩大范围；改接力表；处理自己产出的交付物的验证。 |
| Pete | 只读核对包能否执行 | 写 push/PR/merge/删除/下载；扩大范围；改接力表；处理自己产出的交付物的验证。 |
| Quinn | 独立复核提交与测试证据 | 写 push/PR/merge/删除/下载；扩大范围；改接力表；处理自己产出的交付物的验证。 |
| Alex | 名册新增角色；Human 2026-11-07 原话确认名字 Alex，并说可以按照建议继续。职责原文不在本包冻结记录里 | 写 push/PR/merge/删除/下载；扩大范围；改接力表；处理自己产出的交付物的验证。 |

## 定案（Human 2026-11-07）

1. （历史快照，非现行规则。）发布（merge/清理）不另设角色，由 Wendy 或 Lucy 按包内逐项列出的 Human 预批准项执行；合并包必须带 Human 原话、固定 head SHA、先 dry-run、不加 --force；合并不是验证，不受“产出者≠验证者”限制。
2. 角色卡里“禁止 push/PR/merge/删除”的含义是“默认不做，仅当包内 Human 预批准项逐项列出才做”。
3. Wendy 兼做诊断角色（由包授权）。
4. 名册转为正式（Human 2026-11-07 确认）；担任者按任务指定，不绑定某个 AI 品牌。
5. Human 2026-11-07 原话：‘我觉得叫 Alex 很好，可以按照你的建议继续。’同日另一份记录里，Human 原话是‘批准这一次临时职责’，批准对象是该记录中的提案‘Quinn 临时承担本份 Nick 设计补充的独立 Architecture 审查’；记录者另写‘仅此轮临时职责’，这不是 Human 原话。Nick 一行本次未改。

补充规则见 [PM 手册第 6 节](pm-playbook.md)。
