# 合并后清理（PF-023）与 squash 双验删枝

绑定红线在 `AGENTS.md`：禁止 `--force`；**未通过下方三条硬条件前，全局禁止 `git branch -D`**；受保护对象不得删除；删除失败立即停批。本文是检查、命令、回执与快进的操作全文。

## 清理前检查与授权

- 时点与负责人：PR 合并、核对合并结果时，由该任务的 Executor 列出本任务创建的 worktree 与分支。
- 清理前检查：拉取最新远端后，确认已并入 `origin/main`、未提交改动为 0、不受保护。复查不满足的对象跳过，其余继续；任何删除命令失败或被拒，立即停止整批并保留检查点。
- 授权方式：Human 一条消息授权一批，点名清单与 SHA。
- 执行方式：安全删除（`worktree remove` 不加 `--force`、普通合并用 `branch -d`、squash 合并按 [O123 协议](#squash-合并后双验安全删本地分支协议o123)三验通过后直接 `branch -D`、远端分支 `push --delete`）。禁止强制删除。PR 未合并、检查失败或远端状态无法确认时，保留本地和远端分支。
- 记录：外置回执写明对象、删前 SHA、检查结果与实际结果。
- 受保护对象：B-001 工作区与分支、`preserve/`、`local/`、`backup`、有未提交改动的、进行中任务的、其它工具目录。
- 远程分支是否在合并时自动删除，取决于 GitHub 仓库设置（由 Human 决定）。

## 删除前的归档校验闸门（KOS-HYGIENE-POLISH-001）

只要删除前需要先归档（未跟踪文件、evidence、过程文档），归档校验就是**删除的前置条件**，不是可选项：

1. 归档，然后用 `tar -tzf` 列出成员；
2. 成员集合必须与待删清单**完全相等**（多一个、少一个都不行）；
3. 逐成员再比一次字节（解出 sha256 与磁盘原文件一致）。

`tar` 返回 0、包非空、归档目录里有文件，这些都**不构成校验**——它们只证明「写了点什么」。任一步不符即停止，不删任何对象。

实现见 `scripts/kos/kos-reaper.py` 的 `archive_and_remove_worktree()`；新增归档路径复用该函数，不要另写一套。

- [ ] 归档包已用 `tar -tzf` 核对成员集合与字节，且结果与待删清单完全一致。

## Task hygiene after merge

Run `python3 scripts/kos/kos-reaper.py --task TASK-ID --merged-pr PR --hygiene-report PATH` to preview; add `--apply` to act. An unavailable GitHub query requires `--merged-evidence` pointing to a terminal report in that task's `reports/` directory with its PR number and merge SHA. The merge commit must be in local `main` history. `--hygiene-sweep` examines task reports using the same proof.

The tool handles worktrees and branches first, task artifacts second, and orphaned task-owned DerivedData last. Each attempted action has a flushed and fsynced JSONL intent and outcome. Protected files and evidence remain in place; oversized evidence and results outside scratch are advisory only. Inspect the receipt and verify retained reports before closing the task.

- [ ] Review the task hygiene receipt and any advisories after merge.

### 任务目录退役（KOS-TASK-DIR-RETIRE-001）

worktree 与分支清完之后，任务目录本身是最后一步。用 `python3 scripts/kos/kos-retire-task-dirs.py --kos-root ~/.kos-work/Universe-Keyboard --repo <仓库>` 先看 dry-run 计划，确认后加 `--apply` 执行（`--json` 供机器消费）。工具默认拒绝一切不确定状态：保护/系统目录（`_cache`、`_archive`、`KOS-ROLES-001`、`tools`、`PM-LOG` 等及 `_`/`.` 前缀）、当前任务（`KOS_TASK_ID` 或 `--current-task`）、看板「工作中」claim、仍存在 `worktree/`、没有任何报告、存在非通过终态（STOPPED/BLOCKED/FAIL 等）、终态报告未 ack 或 ack 后被改过、`CURRENT.json` 记录的分支仍在本地且未并入 `origin/main` —— 以上任一命中即整目录保留并打印原因；任务目录是符号链接时直接跳过。删除只作用于 KOS 根下的真实子目录，绝不跟随链接。

- [ ] Retire the task directory only after the hygiene receipt is clean and the dry-run plan shows the task as RETIRE with no guards.
- [ ] 退役动作记录进收据/日志；被拒绝的目录原样保留，留给 PM 裁量。

### 合并后/历史目录直接退役（KOS-CLEANUP-AUTO-001）

代码已经在 `main` 上时，"code on main is the evidence"：不再要求无损归档、
不再要求 `CURRENT.json`、终态通过报告或 ack 收据。用
`python3 scripts/kos/kos-retire-safe.py purge --root ~/.kos-work/Universe-Keyboard --repo <仓库>`
先做 dry-run；确认列表后加 `--apply` 删除。

`purge` 仍然失败即保留所有硬守卫：看板非空闲 claim、仍存在 live `worktree/`、
目录含嵌套 `.git`、符号链接、大小写冲突、受保护名称（`_cache`、
`.rime-vendor-cache`、`tools`、`KOS-ROLES-001`、`KOS-CLEANUP-001` 等）与 `preserve`/`backup`/
`local`/`release` 前缀。`CURRENT.json` 存在且能读出分支时，本地分支未并入
`origin/main` 仍会阻止删除；元数据缺失或分支 ref 不存在则按历史任务放行。
`--apply` 在删除每个目录前立即重跑同一套守卫。

唯一例外（KOS-CLEANUP-SCRATCH-FIX-001）：任务自身顶层 `<task>/scratch/` 是一次性
构建/测试缓存，其中的嵌套 `.git`（如拉取的上游源码、测试夹具）和断链符号链接
不再阻止 `purge`。`scratch/` 之外（任务根、`worktree/`、`reports/`、`instructions/`
等）的嵌套 `.git` 与断链仍失败即保留；`scratch` 本身是符号链接时不豁免其下任何
条目。`plan` / `stage` / `verify` 行为不变。

PF-023 收尾顺序：worktree/分支清理 → **删除该任务 `scratch/` 下的编译缓存**
（`rm -rf <task>/scratch`，任务仍在进行时只删其中的 DD/构建产物）→ **释放并重置
该任务领取的模拟器槽位** → 合并后用 `purge --apply` 退役整个任务目录。目录退役
只允许作用于 KOS 根下的真实子目录，绝不跟随链接。

#### 模拟器槽位释放与重置（KOS-CLEANUP-SCRATCH-FIX-001）

一个任务占用一台模拟器。该任务彻底完成、PR 已合并后，由合并后自动清理（Publish
部门）释放并重置该任务领取的模拟器槽位，避免单个模拟器膨胀到 40+ GB：

1. 从看板/任务记录查出该任务领取的槽位 UDID；
2. `xcrun simctl list devices` 确认该槽位状态为 `Shutdown`，且归属该已合并任务；
   仍为 `Booted`、归属其它进行中任务或归属无法确认时，跳过并记录原因；
3. 满足条件时执行 `xcrun simctl shutdown <UDID> && xcrun simctl erase <UDID>`
   （槽位已 `Shutdown` 时 `shutdown` 为无害操作）；
4. 把槽位 UDID、执行前后状态写进清理回执，槽位回到可再领取状态。

模拟器槽位只重置、不删除；不得对其它任务的槽位执行 `erase`。

- [ ] 合并后已删除任务 `scratch/` 构建缓存，并用 `purge` 退役任务目录；被拒绝的目录保留并记录原因。
- [ ] 合并后已释放并重置该任务领取的模拟器槽位（`xcrun simctl shutdown <UDID> && xcrun simctl erase <UDID>`，仅当槽位为 `Shutdown` 且归属该已合并任务）；跳过的槽位已记录原因。

## 主检出快进

在该任务合并清理包明确授权下，由合并清理 Executor 执行。合并并 fetch 后，若主检出在 `main`、没有本地改动或未跟踪文件、且 `HEAD` 是已 fetch 的 `origin/main` 的祖先，执行 `git merge --ff-only origin/main` 并报告新旧 SHA；任一条件不满足则不动主检出，并告诉 Human。真机装机前的 HEAD 核对见 [github-publish.md](github-publish.md)（O122-D）。

## squash 合并后双验安全删本地分支协议（O123）

PR 采用 squash merge 后，本地功能分支提交不在远端主干祖先链上，`git branch -d` 必然被拒绝。因此对 squash 合并的分支**不必先跑一次注定失败的 `git branch -d`**：确认本次是 squash 合并、且**同时满足以下三条硬条件**后，直接对**该单一已合并功能分支**带证据执行一次 `git branch -D <branch>` 即可；未通过三验前，全局禁止 `git branch -D`：

1. **PR 合并可达**：`gh pr view <PR> --json state,mergeCommit` 核实状态为 `MERGED`，且拉取远端主干后确认 `mergeCommit` 可从远端主干到达；
2. **内容级零残留**：`git diff <branch> <mergeCommit> -- <本分支涉及文件清单>` 输出为空（文件清单以 PR 实际改动文件集合为界，避免合并后主干其他 PR 引入无关差异造成误判），确认无未合并增量；
3. **单支带证据删除**：受保护对象（`preserve/`、`local/`、`backup`、未提交改动、在用分支）仍严格豁免；清理回执必须记录 PR 号、`mergeCommit` SHA 及 diff 为空证据，逐支核对、逐支删除，失败立即停止整批。

操作顺序（squash 场景，三验与删除各一次）：

```bash
gh pr view <PR> --json state,mergeCommit      # 条件 1：state == MERGED，记下 mergeCommit
git fetch origin main
git merge-base --is-ancestor <mergeCommit> origin/main   # 条件 1：exit 0 才算可达
git diff <branch> <mergeCommit> -- <PR 的改动文件清单>    # 条件 2：必须无输出
git branch -D <branch>                        # 三验通过后直接删，不再先跑 -d
```

适用范围与例外：

- 本条只适用于**squash 合并**的分支；fast-forward 或普通 merge commit 合并的分支仍必须先用 `git branch -d`，`-d` 被拒即停止并交回 PM，不得改用 `-D` 绕过。
- 仍禁止批量或盲目 `-D`：一次只删一个已完成三验的分支，逐支记录证据；任何一步失败立即停止整批。
- 拿不准本次是否为 squash 合并时，按未确认处理：保留分支并交回 PM，不放宽为 `-D`。
