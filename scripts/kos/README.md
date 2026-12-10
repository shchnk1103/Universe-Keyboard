# KOS 包生成与报告核对工具

这里的脚本给 KOS 的 PM 用：生成和冻结任务包，核对执行者交回的报告。任何 AI 接手 PM 角色时都可以直接使用。

## KOS 家目录约定

- 任务目录默认在 `~/.kos-work/<项目名>/<TASK-ID>/`，例如 `~/.kos-work/Universe-Keyboard/KOS-TOOLS-REPO-001/`。
- 每个任务目录有四个子目录：`instructions/`（包草稿与冻结包）、`reports/`（报告与授权回执）、`scratch/`（临时文件）、`packets/`（审阅包）。
- 环境变量 `KOS_HOME`（默认 `$HOME/.kos-work`）和 `KOS_PROJECT`（默认 `Universe-Keyboard`）对 `new_task_dir.sh`、`kos-cleanup.sh`、`kos-signals.py`、`kos-q.py`、`kos-lock.py` 生效；`kos-pkg-lint.py` 里保留同名派生但未使用。其它脚本不读这两个变量：
  - `freeze.py`：路径都来自命令行和草稿里的绝对路径。`HOME` 只用于在派发块里把家目录显示成 `~`。
  - `check_report.py`：任务目录由报告路径推出（报告所在目录的上一级）。
- 依赖：Python 3（只用标准库）、Git（`freeze.py` 的 `git-*` 占位符，以及 `check_report.py`、`claim-check.py` 需要）、Bash（`new_task_dir.sh` 需要）。
- Python 脚本用 `python3 -B` 调用，不直接执行，只有 `new_task_dir.sh`、`kos-block.sh`、`kos-cleanup.sh`、`ci_watch.sh` 有可执行位。
- 相对路径的解析规则：
  - `freeze.py` 在自己所在目录查找 `verify-tree.py`，和 cwd 无关。
  - `check_report.py` 把报告里的相对路径依次相对任务目录、`reports/` 和 `--worktree` 解析。
  - `claim-check.py` 和 `verify-tree.py` 按 cwd 解析，所以建议一律传绝对路径。

下面的示例假设仓库在 `/Users/me/Dev/Universe Keyboard`，cwd 固定为该目录。

## new_task_dir.sh：新建任务目录

```bash
cd "/Users/me/Dev/Universe Keyboard"
bash scripts/kos/new_task_dir.sh KOS-EXAMPLE-001
KOS_HOME=/Users/me/kos KOS_PROJECT=Other bash scripts/kos/new_task_dir.sh KOS-EXAMPLE-001
```

- **何时用：** 开新任务时，在写包之前。
- **行为：** 在 `${KOS_HOME:-$HOME/.kos-work}/${KOS_PROJECT:-Universe-Keyboard}/<TASK-ID>/` 下建立四个子目录，并输出该目录的路径。
- **退出码：**
  - 目录已存在：退出 1，不覆盖。请换编号，或改写修订包（R1、R2…）。
  - TASK-ID 不是大写字母、数字和 `-`：退出 2。


## check_identity.py：核对提交身份

```bash
cd "/Users/me/Dev/Universe Keyboard"
python3 -B scripts/kos/check_identity.py --repo <worktree> --expect 'Cowork 3P <cowork-3p@localhost>' [--rev HEAD]
```

- **何时用：** 本地提交后、推送前，按任务包身份逐字核验作者与提交者。
- **行为：** 先打印 `git log -1 --format=%an <%ae>|%cn <%ce>` 的一行，再打印 `IDENTITY_MATCH` / `IDENTITY_MISMATCH` / `IDENTITY_ERROR`。
- **退出码：** MATCH 为 0，MISMATCH 为 1，git 出错为 2。

## freeze.py：冻结任务包

```bash
cd "/Users/me/Dev/Universe Keyboard"
python3 -B scripts/kos/freeze.py /Users/me/.kos-work/Universe-Keyboard/T-001/instructions/x.draft.md /Users/me/.kos-work/Universe-Keyboard/T-001/instructions/task-package-x.md --title "T-001 实现" --role "Executor" [--forbid 旧名字 ...] [--requires-commit] [--readonly] [--identity 'Cowork 3P <cowork-3p@localhost>']
```

- **何时用：** 草稿写完，要交给 Human 派发之前。
- **输入：** 草稿里的哈希和资源身份都用占位符，不要手写。
  - `{{sha:/绝对路径}}`：替换为该文件的 SHA-256。
  - `{{verify-zip:/目录|/归档.zip}}`、`{{verify-inv:/目录|/清单.txt}}`：先用同目录的 `verify-tree.py` 核对，一致后替换为归档或清单的 SHA-256，不一致则失败。
  - `{{git-head:/worktree}}`、`{{git-tree:/worktree}}`：替换为该 worktree 的 HEAD 或 tree。
- **检查：** 固定条款是否齐全（角色行、“你不是 PM”、“最终消息只写一句话”、“写入被拒”、`/tmp`、授权回执另存、报告路径）。`--forbid` 列出的旧字符串不得残留。另有条款间一致性检查，报错以 `CONSISTENCY:` 开头：
  - 冻结输入只有文件名，没有绝对路径（写了“均位于 `/绝对目录/`”时不报）；
  - 禁止测试或构建，却要求 `run_lightweight_checks`，又没说明允许；
  - “停止”和 PARTIAL 出现在同一句；
  - “恰为 N 个文件”又允许 PARTIAL，却没有子集规则；
  - “不联网”与联网预批准并存（“联网只限……只读 `gh`”这种限定句不算冲突），或 HEAD 与 GET 混用；
  - 提到构建并在写入范围句限定“只写”（去掉行首空白后以“只写”开头，因此包含“只写 scratch”和“只写：scratch”；行首星号或列表符开头的“只写下面这些”不算；或句中同时含“写入”与“只写”；含“最终消息只写”的句子除外。`pgrep -x xcodebuild` 句不计为构建），却没给构建输出位置（`--readonly` 整包不报；某一句同时写了构建工具和“不运行”或“不启动”时，这一句不计入）；
  - 引用或采纳的报告（任意以 `/` 开头的绝对路径）没有哈希。
- **`--requires-commit`：** 还要有 `Cowork 3P <cowork-3p@localhost>`。包里有 `.swift` 路径时才要求 `lint --strict`（只有 `.swift-format` 或单独的 `.swift` 字样不算路径）。还要有 `docs/assignments/<名>.md`，或同一句在“无 Assignment”四字之后写了非空理由；只写 `docs/ASSIGNMENT_POLICY.md` 不算。还要有“滚动交接报告”条款字样。
- **构建输出与“自行跳过”：** 非只读、且出现 `xcodebuild` / `swift test` / `模拟器`、又没有“不运行……构建与测试”或“不启动……设备”时，要求 `derivedDataPath`（或 `scratch-path` / `DerivedData`）和“自行跳过”。`--readonly` 不要求这两项。
- **输出：** 输出文件已存在就拒绝覆盖。成功时写出冻结包，打印其 SHA-256 和可直接粘贴的派发块。
- 固定条款库见 [`docs/kos/pm-packet-clauses.md`](../../docs/kos/pm-packet-clauses.md)，PM 工作规则见 [`docs/kos/pm-playbook.md`](../../docs/kos/pm-playbook.md)。

## kos-freeze-dispatch.py：冻结、检查、出块一条命令

```bash
cd "/Users/me/Dev/Universe Keyboard"
python3 -B scripts/kos/kos-freeze-dispatch.py \
  --draft /Users/me/.kos-work/Universe-Keyboard/T-001/instructions/x.draft.md \
  --out /Users/me/.kos-work/Universe-Keyboard/T-001/instructions/task-package-x.md \
  --title "T-001 实现" --role "Executor（代码）" --task T-001 \
  --task-dir /Users/me/.kos-work/Universe-Keyboard/T-001 \
  --start <本阶段起点提交SHA> [--step code-r1] [--no-git-check]
```

- **何时用：** 派发前，用一条命令代替「freeze → kos-pkg-lint → 手抄 SHA → kos_handoff.py dispatch」。
- **行为：** 依次调用 `freeze.py`（冻结草稿）、`kos-pkg-lint.py`（检查冻结包）、`kos_handoff.py dispatch`（出块，含领岗/交牌页脚与席位守卫）。SHA-256 在冻结后由本工具实测，没有 `--sha256` 参数；出块后再核对一次，渲染出的 SHA 与实测不符即失败。
- **落盘：** `<task-dir>/packets/<step>.block.txt`（5 行派发块 + 页脚）与 `<task-dir>/packets/<step>.params.txt`（包路径与实测 SHA）；`--step` 缺省取 `--out` 的文件名主干。已存在时拒绝覆盖，`--overwrite` 才替换。
- **失败：** 任一步失败打印 `STOPPED: step=<名称>: 原因` 并以非零退出，不写 `packets/`；本次新建的冻结包会回滚删除，可直接重跑。lint 在出块之前，lint 失败不会生成派发块。
- **透传：** lint 用 `--start/--prev/--charter/--repo-root/--no-git-check`；freeze 用 `--forbid/--requires-commit/--readonly/--identity`；dispatch 用 `--department/--members/--requested/--force-seats`。


## check_report.py：核对返回的报告

```bash
cd "/Users/me/Dev/Universe Keyboard"
python3 -B scripts/kos/check_report.py /Users/me/.kos-work/Universe-Keyboard/T-001/reports/report.md [--worktree /Users/me/.kos-work/Universe-Keyboard/T-001/worktree] [--base <基线提交>]
```

- **何时用：** 报告交回后、向 Human 总结之前。
- **输出：**
  - 报告的状态行、身份行和 SHA-256；
  - 报告中成对出现的“路径 + SHA-256”逐项复算的结果（OK / MISMATCH / MISSING）；
  - 所引用 `.log` 的头部和 `EXIT:`、`HEAD:`；
  - 给了 `--worktree` 时：HEAD、tree、status，以及自 `--base` 起每个提交的身份；
  - skip 行；
  - “观察与改进意见”原文。
  - 报告第一行以 `IN-PROGRESS` 开头时，`STATUS:` 后多一行 `INTERRUPTED-OR-RUNNING`；给了 `--worktree` 时再列出报告修改时间之后的提交与 `scratch/` 下更新的 `.log`。
- **找不到报告时：** 列出 `reports/` 最近修改的文件。
- 结果“全部一致”只说明引用的文件对得上，不说明报告内容正确。

## claim-check.py：文档事实来源检查

```bash
cd "/Users/me/Dev/Universe Keyboard"
python3 -B scripts/kos/claim-check.py [--recomputed-hashes /绝对路径/已复算哈希.txt] "/Users/me/Dev/Universe Keyboard" <BASE> <HEAD> /绝对路径/来源1.md [/绝对路径/来源2 ...]
```

- **何时用：** 涉及事实的文档改动送审之前。
- **输出：**
  - 新增行里的 SHA、PR 号、编号、日期、数字加单位，在来源和基线文件里都找不到的项；
  - 含因果或定性词的新增行，需要人工确认证据等级；
  - Markdown 表格列数与表头不符的行。
- 这个检查不证明结论为真。
- `--recomputed-hashes` 默认关闭，不改变 `REPO BASE HEAD SOURCE` 的位置。文件每行一枚 64 位十六进制；这些哈希不再报“缺来源”（文件自身的 SHA 常如此）。

## verify-tree.py：目录与清单或归档对照

```bash
cd "/Users/me/Dev/Universe Keyboard"
python3 -B scripts/kos/verify-tree.py /绝对路径/目录 --inventory /绝对路径/清单.txt
python3 -B scripts/kos/verify-tree.py /绝对路径/目录 --zip /绝对路径/归档.zip
```

- **何时用：** 核对资源身份时。`freeze.py` 的 `verify-*` 占位符也会调用它。
- **输入：** 清单每行格式为 `<sha256>  <相对路径>`。
- **退出码：** 文件集合与每个哈希都一致，并且没有符号链接时退出 0，否则退出 1，并打印缺失、多余和不一致的文件。

## pr_flow.py：推送开 PR，以及等待 CI（可选合并）

```bash
cd "/Users/me/Dev/Universe Keyboard"
python3 -B scripts/kos/pr_flow.py open --worktree <dir> --branch <name> --base-sha <sha> --expect-head <sha> --files <清单> --title <标题> --body-file <正文> [--dry-run]
python3 -B scripts/kos/pr_flow.py land <PR号> --expect-head <sha> --main-checkout <主检出> --pm-log <PM-LOG> --log-dir <目录> [--merge] [--dry-run]
```

- **何时用：** Executor 或 Human 做发布收尾。PM 会话不运行 `open`，也不运行带 `--merge` 的 `land`。合并只在 Human 下令或亲自运行时加 `--merge`。
- **`open`：** 核对 HEAD、工作区、提交身份、改动文件集合、正文署名、**本地分支引用等于 `--expect-head`**，以及远端分支不存在。随后做同模块基线漂移检查：`origin/main` 超前于 `--base-sha`（`origin/main` 是 `--base-sha` 的后代）且 `--base-sha..origin/main` 与本分支改动命中同一模块/包域（`Packages/<包>`、`Keyboard`、`Universe Keyboard`、`scripts/kos` 等，其余路径按首段归组）时，拒绝推送并退出 1，提示先变基到最新 `origin/main` 并重跑测试；`origin/main == --base-sha`、模块域无交集、或 `origin/main` 引用不存在/不可达（离线）时放行。全部通过才推送（不 force、不 `-u`），然后 `gh pr create`。给出 `--log-dir` 时，不论成败都写入 `open-<分支>.json`。`--dry-run` 只核对（含同模块漂移检查）。推送返回 5xx 或 `remote rejected` 时，确认远端分支仍不存在再原样重试一次。
- **`land`：** 确认 PR 为 OPEN 且 head 不变。可选同时给出 `--cleanup-worktree` 与 `--cleanup-branch`（可重复 `--cleanup-allow-untracked`，默认 `Packages/RimeBridge/Vendor`）：仅在本次已 `merged` 且合并提交可达后清理：先按 tip/祖先/worktree/status 规则处理符号链接（`cleanup_worktree` 解析后与主检出相同则拒绝，不碰主检出 `Vendor`；只对 `is_symlink()` 的 `Packages/RimeBridge/Vendor` 做 `unlink`，普通目录返回 `skipped:allowed-path-not-symlink`），再 `git worktree remove`（不加 `--force`），然后主检出 `git merge --ff-only origin/main`，只有快进成功才 `git branch -d`（不用 `-D`）。主检出不在 `main` 或工作区非空而跳过快进时，不删本地分支。结果写入 JSON 的 `cleanup` 字段；失败或跳过不改变 `merged` 与退出码。`pr_flow.py open` 负责开 PR，`pr_flow.py land --merge` 负责这套条件合并收口。`gh pr checks --watch` 只用来等待结束，不拿它的打印表做判定。结束后（不论退出码）再跑一次非 watch 的 `gh pr checks <N> --repo <repo> --json name,state,bucket,link`，只按这一份最终快照判定。快照必须是非空 list，且每项 `bucket` 只能是 `pass`、`fail`、`pending`、`skipping`、`cancel`（与 `pr_flow.py` 的 `SNAPSHOT_BUCKETS` 同一组）。否则不重跑、不合并，汇总写 `checks-snapshot-invalid` 并退出 1。`bucket` 用原始字符串原样比对，不改大小写、不去空白。PR 若一个检查都没有，最终快照为空，`land --merge` 不会合并（失败关闭）。`bucket` 为 `fail` 或 `cancel` 算失败；为 `pending` 算未完成，不重跑、不合并，汇总写 `checks-pending` 并退出 1；`pass` 与 `skipping` 算通过。run 与 job ID 从 `link` 解析。CI 记录的 jobs 段只写这一份最终快照。失败日志里的用例若都在 `known-flaky.txt`，且已重跑次数小于 `--max-reruns`（默认 1），才 `gh run rerun --failed` 一次；回到等待后同样再取一份新的最终快照。全绿且给了 `--merge` 之后，还要过 `kos-merge-gate.py`（见 `docs/kos/merge-gate.md`）：产品路径或声明为诊断交付时，没有对得上 head 的 Human 真机批文就不合并。纯工具、纯文档才是 CI 绿即可合并。条件不满足（主检出不在 main、工作区有已跟踪或未跟踪改动、或 HEAD 不是 origin/main 的祖先）时，不执行 merge，记录 `ff=skipped:<原因>`，汇总写明需告诉 Human，退出 0。`git fetch` 或 `git merge --ff-only` 命令失败时，记录 `ff=failed:<原因>`，汇总写明需告诉 Human，退出 1。`--dry-run` 只做只读的 `gh pr view`。
- **退出码：** 0 表示核对通过、或按策略完成等待 / 合并；1 表示某项核对或策略要求停止；2 表示参数错误。
- 已知偶发清单是同目录的 [`known-flaky.txt`](known-flaky.txt)。

## ci_watch.sh：参数化 CI 监督（O110）

```bash
bash scripts/kos/ci_watch.sh --repo <owner/name> --run <run_id> [--pr <pr_number>] \
                 [--interval <sec>] [--timeout <sec>] [--queued-limit-min <min>]
```

- **何时用：** Publish 或需要等待托管 CI 的执行者，落实 `AGENTS.md` O110 的排队兜底：连续 `queued` 超过阈值（默认 10 分钟）即退出，不长期占牌等待。不写死仓库名、PR 号或 run ID；目标全部经命令行传入。只依赖 `gh` 与 bash，只做查询。
- **作用：** 轮询 `gh run view` 直到终态；给定 `--pr` 时一并观察 `gh pr view`。
- **默认：** `--interval` 30 秒，`--timeout` 1200 秒，`--queued-limit-min` 10 分钟。
- **退出码：** 0 表示 run / PR 到终态（`RUN_TERMINAL` / `PR_TERMINAL`）；2 表示总超时（`BUDGET_EXHAUSTED`）；3 表示连续 queued 超过阈值（`WAITING_CI`）；4 表示参数或环境错误。
- 有可执行位。

## tests：脚本行为测试

`scripts/kos/tests/` 用 Python 标准库 `unittest` 覆盖 `freeze.py` 与 `pr_flow.py`。`pr_flow` 的测试注入命令执行器，不访问网络。夹具在 `scripts/kos/tests/fixtures/`。

```bash
cd "/Users/me/Dev/Universe Keyboard"
PYTHONDONTWRITEBYTECODE=1 python3 -I -B -m unittest discover -s scripts/kos/tests -v
```

## 来源与同步

这些脚本原先位于 PM 本机的技能目录（`~/.claude/skills/kos-packet-author/`、`~/.claude/skills/kos-report-check/`）和 `~/.kos-work/Universe-Keyboard/tools/`。仓库内的这一份是权威来源，本机技能目录只应转调这里。测试见 [`../ci/tests/test_kos_tools.py`](../ci/tests/test_kos_tools.py)。

### kos-board.py：岗位牌子（登记→待转达，claim→工作中）

KOS-BOARD-PENDING-TOOLIZE-001（意见账 `board-shows-working-before-human-paste`）：PM 登记派发（`set … busy`）只把牌子置「待转达」，不计入 `lines` 并行线；仅 worker 会话实际执行 `kos-board.py claim` 才翻「工作中」，并在备注列写入机器可读 `claim=` 时间戳作为唯一开工凭证。向后兼容：既有 BOARD.md 条目继续渲染，牌子为「工作中」但无 `claim=` 时间戳的席位一律按「待转达」显示、不计线——宁可少报在岗，不可虚报。`lines --target N` 的空槽与并行线同一占用口径：待转达席位占槽，既不是线也不是空闲槽。`kos-seat-preflight.py` 的 FREE 判定同口径：待转达席位归 OCCUPIED（FREE = 牌已释放 且 无在途任务）。行为测试见 [`tests/test_board_pending_001.py`](tests/test_board_pending_001.py)。

## 角色词表（KOS-ROLE-VOCAB-ONE-SOURCE-001）

### kos_roles.py：角色词表唯一源

```bash
python3 -B scripts/kos/kos_roles.py validate "Quality 部门"   # 非正名即拒绝
python3 -B scripts/kos/kos_roles.py resolve "Executor（代码）" # 给正名与命中途径
python3 -B scripts/kos/kos_roles.py list                      # 名册正名
python3 -B scripts/kos/kos_roles.py pattern                   # 部门名匹配正则
```

- **唯一源：** 正名取 `KOS-ROLES-001/roles/ROSTER.md` 成员表「角色」列（`PM`、`架构 / 设计`、`Executor（代码）`、`Executor（记录/文档）`、`Preflight`、`Quality`）；部门池名与历史职务名（`publish`、`executor（文档）` 等）由本模块显式列为别名并给出映射。**成员本名（`Lucy`、`Cole`、`Quinn`、`Jack` 等）也是合法取值**，一律从 ROSTER.md 实测解析，不硬编码。名册缺失（如 CI）时退回模块内同值正名表：此时无法核验的串放行（不误杀本名），别名仍拒绝。
- **消费方：** `kos-block.sh`（出块即校验，正名与本名放行、别名拒绝写入块；`KOS_ROLE_VOCAB_WARN=1` 降级为告警）、`kos-report-lint.py`（`R7_ROLE_VOCAB` 只拒绝词表不认识的串；别名串放行，因为交接工具印出的派发块本身就是部门池名；无名册时不判定）、`kos_handoff.py` / `kos-board.py` / `kos_seat_guard.py`（别名表与部门池键口径改为导入本模块，输出仍是部门池名）。
- **错误即改法：** 拒绝文案给出正名原话并附名册行；未知串则列出合法角色。**从不静默改写**调用方给出的字符串。
- **退出码：** 0 通过；1 不是正名 / 未知角色（`KOS_ROLE_VOCAB_WARN=1` 时打印 `WARN:` 并退出 0）。
- **环境变量：** `KOS_ROSTER`（显式名册路径）、`KOS_HOME`（缺省名册 `<KOS_HOME>/KOS-ROLES-001/roles/ROSTER.md`）、`KOS_ROLE_VOCAB_WARN`。

## PM 侧工具（O13–O20）

六个工具从 PM 外置目录收入本目录。行为不变；仅把写死的 PM 家目录改为遵循 `KOS_HOME` / `KOS_PROJECT`（与上文家目录约定一致）。

### kos-report-lint.py：摘要报告机械检查

```bash
python3 -B scripts/kos/kos-report-lint.py /path/to/reports/executor-report-impl.md
```

- **作用：** 检查报告大小、首行状态词、疑似整段内嵌的机器输出前缀、引用日志的 SHA-256 是否与文件实测一致。接受的状态词含 `DONE`/`PARTIAL`/`BLOCKED`/`STOPPED`/`PASS`/`CHANGES_REQUESTED`/`FAIL`/`APPROVE`/`CONDITIONAL`。默认上限按文件名分层：`design-*.md` 与 `arch-review-*.md` 为 24 KB（16 KB 提醒），其余报告为 12 KB（8 KB 提醒）；显式 `--max-bytes` / `--warn-bytes` 始终优先。R6（英文正文）对角色词表覆盖的写法整体豁免（`next_role=Quality 部门`、`交回：Executor（代码）部门（…）`），R7（`R7_ROLE_VOCAB`）只拒绝角色词表（上文 `kos_roles.py`）不认识的 `next_role`；两处都用 `REPORT_ACK.json` 的 `acked_at` 做切割日豁免。
- **退出码：** 0 合规并打印 `OK`；1 有问题（逐条打印）。
- **环境变量：** 不读 `KOS_HOME` / `KOS_PROJECT`。

### kos-contains.py：日志行是否都在对照文件里

```bash
python3 -B scripts/kos/kos-contains.py '<正则>' /path/to/log.txt /path/to/reference.txt
```

- **作用：** 日志里匹配正则的每一行都必须在对照文件中逐字出现；替代人通读核对。
- **退出码：** 0 全在；1 有缺失（打印匹配数、缺失数与前几条）。
- **环境变量：** 不读 `KOS_HOME` / `KOS_PROJECT`。

### kos-pkg-lint.py：包与章程的机械一致性

```bash
python3 -B scripts/kos/kos-pkg-lint.py --start <40位起点SHA> --prev /path/to/prev-task --charter /path/to/STAGE-CHARTER.md /path/to/task-package-*.md
```

- **作用：** 检查起点类 SHA（E1）、上一阶段遗留 SHA（E2）、kos-block 键是否在章程键表（E3）、绝对路径是否存在（E4）、worktree 路径不得含主仓库 `.worktrees/` 且须在 `~/.kos-work/Universe-Keyboard/` 下（E5；清理或历史描述豁免）、禁止 `render_handoff_v1.py` 且样式 B 的 `kos_handoff.py` 及同包 `scripts/kos`、`tools` 脚本必须存在（E6）、禁止 `CODE_SIGNING_IDENTITY=-`，声明 full 或签名 Keychain 命令时六步必须齐全，且不得把托管重试说成本地命令（E7）、要求校验或标明冻结输入时必须有反引号路径与 64 位哈希配对（E8）、从 `_gate_commands` 解析出的 `xcodebuild` 命令中 `-destination` 不得写死模拟器标识（E9）、以及 `--start` 和起点/父提交/HEAD/基线提交语境中的 40 位 SHA 必须在本地 git 对象库真实存在（E11 / O111）。另有提示（W1–W5）。E1 对同时含「只读」与「main HEAD/主检出」的行豁免；E4 对路径含 `/PM-LOG/open-` 且以 `.json` 结尾的输出文件豁免；W4 提示 `$变量名` 后紧跟非 ASCII 字符的写法；W5 提示绝对 Markdown 路径附近有 64 位哈希但缺少可解析配对。E9：若 `-destination` 含写死的 36 位 UUID（8-4-4-4-12）或 40 位十六进制 UDID（形式 `id=<该值>`），报错并退出 1；放行 `id=$KOS_SIM_UDID`、`id=${KOS_SIM_UDID}`，以及 `name=...` 或不含 `id=` 的 destination。纠错文案要求「须经 kos-sim-slot.py 动态获取」，但本仓库不含 `kos-sim-slot.py`；合规写法仍是上述变量或 `name=`，不要手写 UDID。E11 默认开启，通过 `git cat-file -e <sha>^{commit}` 校验（指向 `--repo-root` 或脚本所在仓库）；不存在即报错退出 1。`--no-git-check` 仅用于无 `.git` 的纯文本测试 fixture；仓库不可定位时 fail-closed。脚本头部列出的错误码是 E1–E9、E11；此外 O99/O100 检查仍会打印标注为 E9 的 SHA-256 格式错误或不匹配，以及 E10（基线缺少允许修改路径、交接命令/子命令/参数、复核重点格式）。
- **退出码：** 0 无错误（可有提示）；1 有错误。
- **环境变量：** 派生了 `KOS_HOME` / `KOS_PROJECT` 根目录变量，但当前实现未使用。

### kos-block.sh：生成参数文件与七行派发块

```bash
bash scripts/kos/kos-block.sh "角色名" "步骤说明" /path/to/task-package.md /path/to/params.txt /path/to/next-block.txt --print --next "下一步：…" key=value
```

- **作用：** 实测 SHA-256，写出参数文件与七行派发块（五行正文 + 两行领牌/交牌尾注，尾注由 `kos_handoff.format_dispatch_block` 自动追加，不可手删）；`--print` 把块文件全文原样打到 stdout（写文件提示改走 stderr），供直接粘贴，禁止手抄；`*_path` 键自动带哈希。**角色先过词表**（`kos_roles.py validate --allow-member`）：正名（`Quality`、`Executor（代码）`）与执行人本名放行，部门池名、职务别名、`Quality 部门` 这类串在写任何文件之前就退出 2，文案给出正名与名册行；`KOS_ROLE_VOCAB_WARN=1` 时降级为告警继续。默认拒绝覆盖已存在输出；`KOS_BLOCK_FORCE=1` 才允许。可选 `--queue-id <ID>` 与 `--queue-why <REASON>` 在写出文件前调用 `kos-q.py gate`；`KOS_Q_GATE=1` 且传了 `--task-id`、未显式传 `--queue-id` 时，用任务 ID 做同一校验。校验失败按 gate 的原退出码退出，不写输出文件。可重复 `--resource sim|main`，可选 `--session <会话>`。未传 `--resource` 时不访问锁目录，行为与原来一致。传入任一 `--resource` 时，queue 门禁通过后、调用 `acquire` 之前，先确认包文件和所有非空 `*_path` 都存在；任一缺失则退出 2，不调用 `acquire`，也不写派发文件。然后 `--task-id` 为空则退出 2；否则调用 `kos-lock.py acquire --task "$task_id" --session "$session_val"`，资源名跟在后面。`$session_val` 优先用 `--session`，否则 `--role`，再否则 `block`。`acquire` 非零（非法资源退出 2，冲突退出 4）时原样退出，不写派发文件。多资源在同一次 acquire 里处理，任一冲突不留半把锁。
- **退出码：** 0 成功；2 角色不是名册正名、包/路径不存在、队列未登记、资源非法，或启用 `--resource` 但缺 `--task-id`；3 输出已存在且未设 force，或队列越序且未给理由；4 资源被其他任务占用。
- **环境变量：** 读 `KOS_BLOCK_FORCE`、`KOS_Q_GATE` 与 `KOS_ROLE_VOCAB_WARN`；队列与锁目录由 `kos-q.py` / `kos-lock.py` 按 `KOS_QUEUE_ROOT` / `KOS_HOME` / `KOS_PROJECT` 解析，名册由 `KOS_ROSTER` / `KOS_HOME` 解析。有可执行位。
- **KOS-TASK-STATE-VIEW-001 起 fail-closed：** 出现任一派发参数（`--task-id` / `--active-step` / `--auth-path`）却没给 `--task-dir` 时，直接退出 2 并打印 `STOPPED: dispatch requires --task-dir (<任务目录>)；否则 CURRENT 不会被写`——宁可不出块，也不出一个不写 CURRENT 的派发块（那种块之后会被 `kos-state.py` 判成 `STALE no-current`）。不带任何派发参数的老用法照旧工作。

### kos-state.py：三处状态对照（只读，KOS-TASK-STATE-VIEW-001）

```bash
python3 -I -B scripts/kos/kos-state.py TASK-ID            # 单任务：四节对照 + 末行 DERIVED
python3 -I -B scripts/kos/kos-state.py TASK-ID --json     # 同一份数据给机器读
python3 -I -B scripts/kos/kos-state.py --all              # 全量表格（每个任务一行）
python3 -I -B scripts/kos/kos-state.py --stale            # 只列 STALE
```

- **作用：** 把「三处状态真相」摆在一起再给结论：`CURRENT`（任务目录里的 CURRENT，权威）、`BOARD`（岗位牌子，派生视图）、`herdr`（pane 是否还活着）、`artifacts`（报告尾、分支、PR 门禁）。末行固定 `DERIVED: <DONE|RUNNING|WAITING|STALE> reason=<…> confidence=<high|low>`。
- **裁决表（优先级即顺序，全表与理由见设计报告 `~/.kos-work/Universe-Keyboard/KOS-TASK-STATE-TRUTH-001/reports/design-r1.md`）：**
  1. `DONE`：CURRENT=COMPLETED 且报告哈希对得上；或 PR=MERGED；或报告终态成功且 `packet_type=none` 且无待合并门禁。
  2. `RUNNING`：非 DONE，且有认领（CURRENT 或 BOARD），且 pane 在 working/busy 或最近 30 分钟有写入，且未合并。
  3. `WAITING`：`ci`（PR 红或仍在跑）、`merge`（PR 绿待合）、`human`（CURRENT=UPGRADED_TO_PM，或报告首行 BLOCKED/STOPPED 且交接 PM）、`next-stage`（报告成功但 `packet_type` 是 quality-review/publish/fix）、`dispatch`（24 小时内登记未认领）。
  4. `STALE`：其余；没有 CURRENT 一律 `STALE reason=no-current`，**不渲染成安静的「空闲」**。
  设计第 4/6 节的教训写进了实现：pane 还亮着但报告已终态、且卡在 PR 门禁时，判 `WAITING` 而不是假 `RUNNING`。矛盾输入（如 BOARD 说工作中、报告已 DONE）仍按表输出，但 `confidence=low` 并把矛盾写进 `evidence`。
- **只读契约：** 不写 CURRENT、不写 BOARD、不碰 `_archive/`、不建缓存；跑一遍前后任务目录内容与 mtime 不变。有矛盾也只降置信度，不报错——退出码恒为 0（参数错误除外）。
- **退出码：** 0 正常；2 参数错误（既没给 TASK-ID 也没给 `--all` / `--stale`）。
- **环境变量：** `--home` 默认取 `$KOS_HOME`（再退回 `~/.kos-work/Universe-Keyboard`）；`--repo` 默认是脚本所在仓库；外部命令 `gh pr list`（一次拿全量）与 `alma herdr chats`（只读）失败时降级为「无门禁 / 无 pane」，不退出。

### kos-lock.py：物理资源锁

```bash
python3 -I -B scripts/kos/kos-lock.py acquire sim --task TASK-ID --session NAME [--note TEXT]
python3 -I -B scripts/kos/kos-lock.py acquire sim main --task TASK-ID --session NAME
python3 -I -B scripts/kos/kos-lock.py release sim --task TASK-ID
python3 -I -B scripts/kos/kos-lock.py status
python3 -I -B scripts/kos/kos-lock.py force-release sim --why "理由"
```

- **作用：** 独占维护 `RESOURCES.json` 中的 `sim` 与 `main`。同一任务重复申请不刷新 `since`；同批多资源在一次 `flock` 事务内处理，任一资源被其他任务占用则整批退出且不留前序资源。`status` 对失效 pid 或超过 6 小时的持有追加 `SUSPECT`，但不自动清锁。
- **退出码：** 0 成功；1 参数错、缺 `--why` 或 JSON 损坏；2 资源名非法；4 被其他任务占用；5 非持有者释放。
- **环境变量：** 数据目录与 `kos-q.py` 相同，`KOS_QUEUE_ROOT` 优先，否则 `${KOS_HOME:-~/.kos-work}/${KOS_PROJECT:-Universe-Keyboard}`。无执行位，用 `python3 -I -B` 调用。

### kos-q.py：未完成工作登记

```bash
python3 -I -B scripts/kos/kos-q.py init
python3 -I -B scripts/kos/kos-q.py digest
python3 -I -B scripts/kos/kos-q.py add TASK-ID --title "标题" --rank 1
python3 -I -B scripts/kos/kos-q.py gate TASK-ID [--why "理由"]
```

- **作用：** 维护 `QUEUE.json`、追加 `QUEUE-LOG.md` 并生成 `PRIORITY.md`。子命令为 `digest`、`render`、`init`、`add`、`set`、`rank`、`inbox`、`done`、`gate`、`show`、`list`、`focus`。`inbox` 同秒多次写入会追加 `-2`、`-3` 后缀，避免 ID 重号。
- **单一入口：** 只从仓库内 `scripts/kos/kos-q.py` 运行。`~/.kos-work/Universe-Keyboard/tools/kos-q.py` 是旧副本，2026-12-01 已退役并归入同目录 `_archive/legacy-tools-20261201/`；它的根目录解析规则不同，曾把 `KOS_HOME` 解析到错误目录、静默建出空表（KOS-QUEUE-ROOT-FAILCLOSED-001）。
- **fail-closed：** 解析出的 `QUEUE.json` 不存在时，除 `init` 外一律退出 2，绝不自动建空表；报错打印解析出的绝对路径、`KOS_QUEUE_ROOT` / `KOS_HOME` / `KOS_PROJECT` 的当前取值和修法。首次建表只能显式执行 `init`（已有 `QUEUE.json` 时拒绝覆盖）。
- **退出码：** `gate` 未登记为 2，越序且未给 `--why` 为 3；队列文件缺失（fail-closed）为 2；`init` 覆盖已有队列为 1；其余成功为 0，参数错误为 1。
- **环境变量：** `KOS_QUEUE_ROOT` 非空时直接作为数据目录；否则使用 `${KOS_HOME:-~/.kos-work}/${KOS_PROJECT:-Universe-Keyboard}`。无执行位，用 `python3 -I -B` 调用。

### kos-signals.py：失败原因与收件箱

```bash
KOS_HOME=/path/to/home KOS_PROJECT=Proj python3 -B scripts/kos/kos-signals.py
KOS_HOME=/path/to/home KOS_PROJECT=Proj python3 -B scripts/kos/kos-signals.py --inbox "Human 原话"
```

- **作用：** 按 `CAUSE-TAGS.tsv` 统计升级/失败原因、列出未标原因事件、超大报告与改进清单待办；`--inbox` 追加待转条目。
- **退出码：** 0。
- **环境变量：** 读 `KOS_HOME` / `KOS_PROJECT`（账本与标签所在根）。

### kos-cleanup.sh：任务收尾释放空间

```bash
KOS_HOME=/path/to/home KOS_PROJECT=Proj bash scripts/kos/kos-cleanup.sh report
KOS_HOME=/path/to/home KOS_PROJECT=Proj bash scripts/kos/kos-cleanup.sh r TASK-ID
KOS_HOME=/path/to/home KOS_PROJECT=Proj bash scripts/kos/kos-cleanup.sh --apply r TASK-ID
```

- **作用：** 默认只演示；`--apply` 才删除。`r` 清空甲类可再生目录（保留 Logs/，不碰 reports/、worktree）；受保护任务写在 `KOS-CLEANUP-001/protected.txt`。
- **退出码：** 干跑（不加 `--apply`）与成功演示均为 0；2 用法错误。
- **环境变量：** 读 `KOS_HOME` / `KOS_PROJECT`。有可执行位。

### kos-reaper.py：合并后分支 / worktree 的安全回收

```bash
python3 -B scripts/kos/kos-reaper.py --repo <仓库> [--main-ref origin/main] [--pr-mode auto|off] [--json] [--dry-run]
python3 -B scripts/kos/kos-reaper.py --repo <仓库> --apply
python3 -B scripts/kos/kos-reaper.py --repo <仓库> --apply --archive-untracked --archive-root <归档根>
```

- **作用：** 枚举 worktree 与本地分支，各分 REMOVE / KEEP / UNKNOWN 三类。REMOVE 必须有证据：分支包含在 `--main-ref`（默认 `origin/main`）里，或它的 PR 已 squash 合并并关闭（`--pr-mode auto` 会调 `gh`，`off` 则不查 PR、未合并一律 KEEP）。
- **结构性分支永不被回收（KOS-REAPER-STRUCTURAL-BRANCH-001）：** `main`、`master`、`develop`、`release/*`、`hotfix/*`、`appstore/*` 无论是否已并入 `origin/main` 一律 KEEP（理由 `structural branch (never reclaimed)`）；这套白名单集中在 `scripts/kos/kos-reaper.py` 的 `STRUCTURAL_BRANCH_PATTERNS` 常量里。另外，`origin/HEAD` 能解析出默认分支时，该分支名也受保护（覆盖默认分支不叫 `main` 的仓库）；解析不到才退回白名单。
- **Vendor 软链接（KOS-WORKTREE-VENDOR-LINK-001）：** reaper 本身**永不**解链。若 worktree 因 `not a regular file: Packages/RimeBridge/Vendor` 被 KEEP（老 `.gitignore` 把软链当未跟踪文件），先 `python3 scripts/kos/kos-vendor-link.py unlink --worktree <路径>` 再重跑 reaper；或把该 worktree 的 `.gitignore` 换成无尾斜杠的忽略行（新 checkout 已默认如此）。
- **`--archive-untracked`（KOS-REAPER-ARCHIVE-VERIFY-001）：** 处理「脏，但脏的恰好全是未跟踪文件」且分支可证明已合并的 worktree——这类 worktree 以前永远回收不掉，只能等人手动打包，而 2026-12-01 21:45 的事故正是手动打包：包被循环覆盖、5 个未跟踪文件在归档校验之前就被删掉，不可恢复。该开关把「归档-校验-删除」做成一个原子动作，顺序写死，任一步不符立即中止且**不删任何东西**：
  1. 每个 worktree 一个独立包 `<归档根>/<YYYYMMDD>/<worktree-slug>-<head12>.tgz`；路径已存在就拒绝（绝不覆盖、不追加）
  2. 打包内容 = `git status --porcelain -uall` 里的未跟踪文件，显式路径清单传给 `tar -C <worktree> -- <文件...>`，不用 `tar -c .`
  3. `tar -tzf` 列成员，数量与集合必须与第 2 步清单**完全相等**
  4. 每个成员解出字节算 sha256，与磁盘原文件逐一比对（「包里真的是那些字节」的唯一证据）
  5. 再确认未跟踪清单没变，只删第 4 步校验过的文件（逐文件 unlink，不做整目录删除），worktree 变干净后才 `git worktree remove`
  6. 删完再 `tar -xOzf` 解一次，确认包仍可解压且字节未变
  被跟踪文件的改动不在归档范围，这类 worktree 保持 KEEP。不加该开关时行为与以前完全一致（脏 worktree 一律 KEEP）。`--archive-root` 随该开关必填，没有默认值；不带 `--apply` 时只预览（ARCHIVE 行出现在 PLAN，不写包、不删东西）。
- **归档校验是硬规则，不是可选步骤（KOS-HYGIENE-POLISH-001）：** 任何「先归档、再删除」的路径都必须先打包，再用 `tar -tzf` 列出成员，并要求成员集合与待删清单**完全相等**；逐成员字节还要再比一次。`tar` 退出 0、包非空、目录里多了个 `.tgz` 都**不算验证**——它们是「写了文件」，不是「写全了」。这条规则在 `archive_and_remove_worktree()` 里已经实现（见上面的 3/4 步），写在这里是因为它此前只存在于代码里，读文档的人并不知道自己必须做。新增归档路径请复用该函数，不要另写一套。
- **补的是既有脚本的缺口：** `kos-cleanup.sh` 与 `kos-disk-clean.py` 都显式保护 worktree、从不删 worktree 和分支，它们清的是任务目录里的可重建产物。本工具只做 worktree / 分支回收，复用它们的 protected 段名（`_archive` / `.rime-vendor-cache` / `instructions` / `reports` / `evidence-*`，`worktree` 段是回收目标本身而非盾）、fail-closed 风格、`--apply` 语义与 `PLAN / DELETED / KEEP / ERROR` 报告格式，不改动它们的默认行为。
- **安全约束（写死在代码里）：** 默认 dry-run，`--apply` 才删除；worktree 只用 `git worktree remove`，绝不 `--force`；分支只用 `git branch -d`，绝不用 `-D`，`-d` 拒绝就报 UNKNOWN；受保护段永不匹配，带 `reports/` 的任务目录不删，主 checkout 永不修改。
- **退出码：** 0 正常（含 dry-run）；1 执行阶段有失败条目（见 `ERROR` 段）；2 仓库或 `--main-ref` 无效。
- **环境变量：** 不读 `KOS_HOME` / `KOS_PROJECT`；`KOS_REAPER_GH` 可指定 `gh` 路径（默认 `gh`）。

## PM 侧提速工具（O24/O25/O29）

三个只读或只写指定日志的工具。不读 `KOS_HOME` / `KOS_PROJECT`。

### kos-impact.py：改动面检索与分类

```bash
python3 -B scripts/kos/kos-impact.py --repo <仓库> [--ref <提交>] --term <词> [--allowed <路径>] [--later <路径>] [--ignore <前缀>]
```

- **作用：** 对每个词做 `git grep -c -F`。`--ref` 查该提交，否则查工作区已跟踪内容。命中按 ALLOWED、LATER、IGNORED、UNCLASSIFIED 分类；优先级是 ALLOWED 高于 LATER 高于 IGNORED。
- **退出码：** 0 无 UNCLASSIFIED；1 有 UNCLASSIFIED；2 参数或仓库错误。无命中不是错误。
- **不写文件。**

### kos-run.sh：带证据头尾的命令日志

```bash
bash scripts/kos/kos-run.sh --log <日志> [--cwd <目录>] [--env KEY=VALUE]... -- <命令> [参数...]
```

- **作用：** 日志已存在则拒绝。第一行是全部环境项与命令参数的 shell 引用，随后写运行前 HEAD 与 `git status --porcelain`，再合并命令的标准输出和标准错误，最后写 `EXIT:` 与结束时 HEAD。
- **退出码：** 等于命令退出码；2 用法错误；3 日志已存在。
- **有可执行位。** 只创建并写指定日志。

### kos-verify-inputs.py：包内冻结哈希复核

```bash
python3 -B scripts/kos/kos-verify-inputs.py [--quiet] /path/to/task-package.md
```

- **作用：** 找出反引号中的绝对路径，并在其后 80 个字符内取 64 位小写 SHA-256 复核。含 `<>*$` 或 `{{` 的路径跳过；目录记 SKIP；相同路径与哈希只计一次。
- **退出码：** 0 无 MISMATCH/MISSING；1 有；2 包文件不存在。
- **不写文件。** `--quiet` 只打印非 OK 行与 SUMMARY。


### kos_handoff.py relay-quality：直通质检

```bash
python3 scripts/kos/kos_handoff.py relay-quality --report <执行报告> --packet <冻结包> --base <基线 SHA> --repo <worktree> [--expect-identity 'Cowork 3P <cowork-3p@localhost>']
```

六项门禁全部通过才写出质检块：包头档位是 `code-fix`；报告状态是 `DONE`；`kos-report-lint.py` 通过；相对 `--base` 恰好一个提交，且 `check_identity.py --expect`（默认 `Cowork 3P <cowork-3p@localhost>`）对 HEAD 通过；报告里点名的改动文件 SHA-256 与工作区实测一致；正文不含 `git push`、`pr_flow.py`、`--merge`。

通过上述门禁后按 O129 部门池派发，不点名接班人，也不再调用 `kos-board.py pick`，不以 `PICK [` 为出块门禁。派发块只写部门名「Quality 部门」，并附开工领牌（O129）命令 `kos-board.py claim --role quality --task <任务ID>`；前序参与者只写入排除名单与 claim 的 `--exclude` 提示，不是指定接班人。模板是 `quality_relay_template.md`（现含 `TASK` / `DEPT` / `CLAIM` 等 15 个占位符，已无「指派执行者：{PICK}」），`REVIEW_FOCUS` 逐字来自冻结包。其它门禁失败仍 fail-closed 交回 `Jack（PM）`，不写质检块。


### kos_handoff.py relay-exec：预检直通实现

```bash
python3 scripts/kos/kos_handoff.py relay-exec --report <预检报告> --packet <实现包> --base <基线 SHA> --repo <worktree>
```

前三项内容门禁全部通过才输出实现派发块：预检报告首行精确为 `PASS`；实现包 `包头档位` 是 `code-fix` 或 `doc-rule`；实现包通过 `kos-verify-inputs.py` 与 `kos-pkg-lint.py --start <基线>`。第四项选人门禁已取消：不再要求 `kos-board.py pick --role <code|doc>` 返回 `PICK [`，也不再因选人失败而拒绝出块。通过后按 O129 部门池派发，块内只写部门名（`code-fix` → Executor（代码）部门，`doc-rule` → Executor（文档）部门），并附开工领牌（O129）命令 `kos-board.py claim --role <code|doc> --task <任务ID>`。排除名单（预检报告第 2 行身份加包作者：包内有显式「包作者」字段就一并排除，没写就按 PM `Jack` 处理）只写入 claim 的 `--exclude` 提示，不是指定接班人。内容门禁失败仍 fail-closed 交回 `Jack（PM）`。直通只覆盖「预检 `PASS` → 实现」与「实现 `DONE` → 质检」（`relay-quality`）内环，不涉及 `push`、PR 或合并。

### kos_handoff.py profile：4 档流程查询与直通校验

```bash
python3 scripts/kos/kos_handoff.py profile --grade <doc-light|doc-rule|code-fix|feature> [--action <relay-exec|relay-quality>]
```

只读列出该档位站点、预检 / 红测 / 独立复核是否必经、允许的直通子命令。带 `--action` 时校验该档位是否允许此直通：允许退出 0，不允许 fail-closed 退出 1 并提示回退 `Jack（PM）`；未知档位或未知 action 退出 2。`relay-exec` 与 `relay-quality` 内部与这张 `TIER_PROFILES` 表同源校验：`relay-exec` 仅 `doc-rule` / `code-fix`，`relay-quality` 仅 `code-fix`，`doc-light` 与 `feature` 严禁越级直通。


## kos-objectives.py：objectives 全绿门禁

```bash
python3 -B scripts/kos/kos-objectives.py check --task <TASK-ID> [--task-dir <dir>] [--json] [--missing-ok]
python3 -B scripts/kos/kos-objectives.py run <TASK-ID> [--task-dir <dir>] [--json] [--missing-ok]
```

- **何时用：** 执行者交报告前自验，以及 `kos-pm-poll.py ack`（单份与 `--all`）与 `check_report.py` 核对 `DONE`/`PASS` 报告时自动调用。
- **输入：** `<task-dir>/instructions/objectives.json`，支持三类断言：`test_passes`（含 `cmd` 别名，受命令白名单限制）、`file_exists`（可选 `file_contains`）、`sha256`。
- **退出码：** 0 全绿（或传了 `--missing-ok` 且未声明）；1 存在失败或坏声明（fail-closed）；2 未声明 `objectives.json`。
- **脱敏与闸门：** 输出绝对路径脱敏为 `<path>`；`kos-pm-poll.py ack` 与 `--all` 在 lint 闸门与哈希冻结前执行，任一条失败拒绝写入 `REPORT_ACK.json`，未声明的旧任务放行并提示。
