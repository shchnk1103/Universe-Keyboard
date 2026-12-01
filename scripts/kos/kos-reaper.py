#!/usr/bin/env python3
"""kos-reaper.py —— 合并后分支 / worktree 的安全回收工具（默认只读，--apply 才动手）。

背景：KOS-CLEANUP-REAPER-TOOLIZE-001。合并后的 worktree 和分支只会越堆越多，
直到磁盘写满。以前靠人读 git 输出逐条判断，现在把它做成「构造上就安全」的工具。

分类规则（每个 worktree / 每个本地分支各给一个结论）：
  REMOVE  —— 可证明已合并：分支包含在 origin/main 里，或它的 PR 已 squash 合并并关闭；
             且对应 worktree 干净。证据写进输出。
  KEEP    —— 未合并 / worktree 有改动 / 被未关闭 PR 引用 / 命中硬排除。
  UNKNOWN —— 无法判断（例如 gh 不可用、git 查询出错、-d 拒绝删除）。

安全约束（写死在代码里，不靠文档提醒）：
  * 默认 dry-run；--dry-run / --apply 二选一，删除必须显式 --apply。
  * worktree 只用 `git worktree remove`，绝不加 --force。
  * 分支只用 `git branch -d`，绝不用 -D；-d 拒绝就报 UNKNOWN。
  * protected 段名与 kos-disk-clean.py（O137）同一份：路径里出现
    _archive / .rime-vendor-cache / instructions / reports / evidence-*
    的一律不碰；任务目录（带 reports/）不删；主 checkout 永不修改。
    "worktree" 段是唯一例外——那是本工具要回收的目标本身，不是要绕开的盾。

与既有清理脚本的分工（KOS-CLEANUP-REAPER-TOOLIZE-001 addendum）：
  * scripts/kos/kos-cleanup.sh 清任务目录里的可重建产物，从不删 worktree/分支；
  * tools/kos-disk-clean.py 回收 build 垃圾，同样显式保护 worktree；
  * 本工具补的正是「80 个 worktree 从没被回收」这个缺口，复用二者的
    protected 名单、fail-closed 风格、--apply 语义和报告格式（PLAN / DELETED /
    KEEP / ERROR）。不改动它们现有的默认行为。

输出不假设任何特定机器的路径：所有路径都来自 git 自身。
"""
from __future__ import annotations

import argparse
import json
import os
import subprocess
import sys
from pathlib import Path

# ---- 分类常量（机器可读，测试直接断言） -------------------------------------
REMOVE = "REMOVE"
KEEP = "KEEP"
UNKNOWN = "UNKNOWN"

DEFAULT_MAIN_REF = "origin/main"

# ---- 与 kos-disk-clean.py 共用的 protected 名单 -------------------------------
# 这组名字来自 tools/kos-disk-clean.py（O137）里 protected_candidate() 和
# clean_kos_work() 反复内联的同一组 protected 段名，以及 kos-cleanup.sh 里
# `-not -path '*/worktree*'` 的意图。本工具不复制判定逻辑，只复用这份名单。
# 那份脚本是 live 工具（不在本仓库），所以这里保留一份镜像；tests 里有一条
# parity 测试会直接读 live 脚本，断言两边的名字完全一致，防止悄悄漂移。
PROTECTED_SEGMENTS = frozenset({
    "_archive",
    ".rime-vendor-cache",
    "instructions",
    "reports",
    "worktree",
    ".git",
})
EVIDENCE_PREFIX = "evidence-"
# "worktree" 是回收目标本身，不是要绕开的盾；其余名字原样继承。
SHIELD_SEGMENTS = PROTECTED_SEGMENTS - {"worktree"}


# ---- git 调用 ----------------------------------------------------------------
def _run(cmd, cwd=None, env=None):
    """跑一条命令，返回 CompletedProcess；不抛异常，交给调用方看 returncode。"""
    return subprocess.run(
        cmd, cwd=cwd, env=env, capture_output=True, text=True,
    )


def git(repo, *args):
    return _run(["git", "-C", str(repo), *args])


def resolve_repo(arg):
    """--repo 没给就用 cwd 所在仓库的顶层目录。"""
    if arg:
        return Path(arg).resolve()
    r = _run(["git", "rev-parse", "--show-toplevel"])
    if r.returncode != 0:
        sys.stderr.write("not inside a git repository; pass --repo\n")
        sys.exit(2)
    return Path(r.stdout.strip()).resolve()


# ---- 枚举 --------------------------------------------------------------------
def list_worktrees(repo):
    """解析 `git worktree list --porcelain`。第一个块是主 checkout。"""
    r = git(repo, "worktree", "list", "--porcelain")
    if r.returncode != 0:
        sys.stderr.write(r.stderr)
        sys.exit(2)

    items = []
    cur = None
    for line in r.stdout.splitlines():
        if line.startswith("worktree "):
            if cur is not None:
                items.append(cur)
            cur = {"path": line[len("worktree "):].strip(), "branch": None,
                   "head": None, "detached": False, "bare": False,
                   "locked": False, "prunable": False}
        elif cur is None:
            continue
        elif line.startswith("HEAD "):
            cur["head"] = line[len("HEAD "):].strip()
        elif line.startswith("branch refs/heads/"):
            cur["branch"] = line[len("branch refs/heads/"):].strip()
        elif line == "detached":
            cur["detached"] = True
        elif line == "bare":
            cur["bare"] = True
        elif line.startswith("locked"):
            cur["locked"] = True
        elif line.startswith("prunable"):
            cur["prunable"] = True
    if cur is not None:
        items.append(cur)

    for i, wt in enumerate(items):
        wt["is_main"] = (i == 0)
    return items


def list_branches(repo):
    """所有本地分支短名。"""
    r = git(repo, "for-each-ref", "--format=%(refname:short)", "refs/heads")
    if r.returncode != 0:
        sys.stderr.write(r.stderr)
        sys.exit(2)
    return [b for b in r.stdout.splitlines() if b.strip()]


def is_ancestor(repo, ref, of_ref):
    """ref 是否是 of_ref 的祖先。True/False；查询出错返回 None。"""
    r = git(repo, "merge-base", "--is-ancestor", ref, of_ref)
    if r.returncode == 0:
        return True
    if r.returncode == 1:
        return False
    return None


def is_clean(worktree_path):
    """worktree 是否干净（含未跟踪文件）。查询出错返回 None。"""
    r = _run(["git", "-C", worktree_path, "status", "--porcelain"])
    if r.returncode != 0:
        return None
    return r.stdout.strip() == ""


# ---- PR 状态（squash merge 的分支在祖先关系上看不出来，要问 gh） ---------------
def pr_state(repo, branch, gh_bin):
    """返回 (kind, evidence)。kind ∈ merged/open/none/unavailable。

    只要 gh 缺失、调用失败或输出无法解析，就返回 unavailable —— 让上层报
    UNKNOWN 而不是猜「未合并」。
    """
    try:
        r = _run([
            gh_bin, "pr", "list",
            "--head", branch,
            "--state", "all",
            "--json", "number,state,mergedAt",
            "--limit", "10",
        ], cwd=str(repo))
    except FileNotFoundError:
        return "unavailable", "gh not found"
    except OSError as exc:  # 其它执行错误
        return "unavailable", "gh failed: %s" % exc

    if r.returncode != 0:
        detail = (r.stderr or r.stdout or "").strip().splitlines()
        return "unavailable", "gh error: %s" % (detail[0] if detail else "exit %d" % r.returncode)

    try:
        prs = json.loads(r.stdout or "[]")
    except ValueError:
        return "unavailable", "gh output not JSON"

    if not isinstance(prs, list):
        return "unavailable", "gh output not a list"

    # 先看有没有已合并的；再看有没有仍然打开的。
    for pr in prs:
        if isinstance(pr, dict) and pr.get("state") == "MERGED" and pr.get("mergedAt"):
            return "merged", "PR #%s MERGED %s" % (pr.get("number"), pr.get("mergedAt"))
    for pr in prs:
        if isinstance(pr, dict) and pr.get("state") == "OPEN":
            return "open", "open PR #%s" % pr.get("number")
    return "none", "no merged/open PR"


# ---- 硬排除（与 protected 名单同源） -----------------------------------------
def excluded_reason(path):
    """返回硬排除原因；不在排除范围则返回 None。

    与 kos-disk-clean.py 一样按「路径段」判断，而不是按子串匹配：
    /x/task-notes 不会被误判成 worktree。
    """
    p = Path(path)
    parts = p.parts
    for seg in parts:
        if seg in SHIELD_SEGMENTS:
            return "protected segment %r (reuses kos-disk-clean.py list)" % seg
        if seg.startswith(EVIDENCE_PREFIX):
            return "protected segment %r (evidence is never reclaimed)" % seg
    # 任务目录带 reports/：worktree 本身或其父目录有 reports/，视为任务目录，不删。
    try:
        if (p / "reports").exists() or (p.parent / "reports").exists():
            return "task dir with reports/ (protection list)"
    except OSError:
        pass
    return None


# ---- 分类 --------------------------------------------------------------------
def classify(repo, main_ref, pr_mode, gh_bin):
    """返回结果字典（worktrees / branches / summary）。只读，不动任何东西。"""
    worktrees = list_worktrees(repo)
    branches = list_branches(repo)

    # 先找出「被保留的 worktree」里正在使用的分支名 —— 这些分支绝不能删。
    kept_branch_names = set()
    for wt in worktrees:
        if wt["branch"] and (wt["is_main"] or wt["locked"] or wt["prunable"]
                             or excluded_reason(wt["path"])):
            kept_branch_names.add(wt["branch"])

    pr_cache = {}

    def pr_for(branch):
        if pr_mode == "off":
            return "unavailable", "PR check disabled (--pr-mode off)"
        if branch not in pr_cache:
            pr_cache[branch] = pr_state(repo, branch, gh_bin)
        return pr_cache[branch]

    # ---- 分类每个本地分支 ----
    branch_rows = []
    for name in branches:
        row = {"kind": "branch", "name": name}
        if name in kept_branch_names:
            row.update(state=KEEP,
                       reason="checked out in a kept worktree (main / locked / excluded)")
            branch_rows.append(row)
            continue

        anc = is_ancestor(repo, name, main_ref)
        if anc is None:
            row.update(state=UNKNOWN,
                       reason="git merge-base failed for %s vs %s" % (name, main_ref))
        elif anc:
            row.update(state=REMOVE,
                       evidence="%s is an ancestor of %s" % (name, main_ref))
        elif pr_mode == "off":
            # 明确不查 PR 时，「不在 main 里」就按未合并处理（KEEP）。
            row.update(state=KEEP,
                       reason="not contained in %s (PR check disabled)" % main_ref)
        else:
            kind, ev = pr_for(name)
            if kind == "merged":
                row.update(state=REMOVE, evidence=ev)
            elif kind == "open":
                row.update(state=KEEP, reason=ev)
            elif kind == "none":
                row.update(state=KEEP,
                           reason="not contained in %s; no merged PR" % main_ref)
            else:
                row.update(state=UNKNOWN, reason=ev)
        branch_rows.append(row)

    branch_state = {r["name"]: r for r in branch_rows}

    # ---- 分类每个 worktree ----
    wt_rows = []
    for wt in worktrees:
        row = {"kind": "worktree", "path": wt["path"], "branch": wt["branch"]}

        # 主 checkout 永远是 KEEP，任何情况下都不动。
        if wt["is_main"]:
            row.update(state=KEEP, reason="main checkout (never modified)")
            wt_rows.append(row)
            continue
        if wt["bare"]:
            row.update(state=KEEP, reason="bare worktree")
            wt_rows.append(row)
            continue
        if wt["locked"]:
            row.update(state=KEEP, reason="worktree is locked")
            wt_rows.append(row)
            continue
        if wt["prunable"]:
            row.update(state=KEEP, reason="worktree is prunable (needs manual prune)")
            wt_rows.append(row)
            continue

        exc = excluded_reason(wt["path"])
        if exc:
            row.update(state=KEEP, reason=exc)
            wt_rows.append(row)
            continue

        clean = is_clean(wt["path"])
        if clean is None:
            row.update(state=UNKNOWN, reason="git status failed in worktree")
            wt_rows.append(row)
            continue
        if not clean:
            row.update(state=KEEP, reason="worktree has uncommitted changes")
            wt_rows.append(row)
            continue

        if wt["branch"]:
            br = branch_state.get(wt["branch"])
            if br is None:
                row.update(state=UNKNOWN, reason="branch not enumerated")
            elif br["state"] == REMOVE:
                row.update(state=REMOVE,
                           evidence=br.get("evidence", "branch classified REMOVE"))
            else:
                row.update(state=KEEP,
                           reason="branch %s is %s" % (wt["branch"], br["state"]))
        else:
            # detached HEAD：只有当 HEAD 可证明是 main 的祖先且干净时才安全回收。
            if not wt["head"]:
                row.update(state=UNKNOWN, reason="detached HEAD without SHA")
            elif is_ancestor(repo, wt["head"], main_ref):
                row.update(state=REMOVE,
                           evidence="detached HEAD %s is an ancestor of %s"
                                    % (wt["head"][:12], main_ref))
            else:
                row.update(state=KEEP, reason="detached HEAD not provably merged")
        wt_rows.append(row)

    summary = {REMOVE: 0, KEEP: 0, UNKNOWN: 0}
    for r in wt_rows + branch_rows:
        summary[r["state"]] += 1

    return {
        "repo": str(repo),
        "main_ref": main_ref,
        "worktrees": wt_rows,
        "branches": branch_rows,
        "summary": summary,
    }


# ---- 执行删除（只在 --apply 且分类为 REMOVE 时） -------------------------------
def apply_removals(repo, result):
    """先删 worktree（不带 --force），再 -d 分支（不用 -D）。返回动过的清单。

    errors 只收集「执行时真的失败」的条目；被 -d / remove 拒绝的已经降级为
    UNKNOWN，会如实出现在 unknown 段，不会伪装成成功。
    """
    applied = []
    errors = []

    # 1) worktree：只用 worktree remove，绝不 --force。
    for wt in result["worktrees"]:
        if wt["state"] != REMOVE:
            continue
        r = git(repo, "worktree", "remove", wt["path"])
        if r.returncode == 0:
            applied.append({"target": wt["path"], "action": "worktree-remove",
                            "result": "removed"})
        else:
            detail = (r.stderr or r.stdout or "").strip().splitlines()
            first = detail[0] if detail else "exit %d" % r.returncode
            applied.append({"target": wt["path"], "action": "worktree-remove",
                            "result": UNKNOWN, "detail": first})
            errors.append({"target": wt["path"], "detail": first})
            wt["state"] = UNKNOWN
            wt["reason"] = "worktree remove refused: %s" % first

    # 2) 分支：只用 branch -d；如果它还被任何 worktree 占用就先跳过（避免误判）。
    in_use = {w["branch"] for w in list_worktrees(repo) if w["branch"]}
    for br in result["branches"]:
        if br["state"] != REMOVE:
            continue
        if br["name"] in in_use:
            br["state"] = UNKNOWN
            br["reason"] = "still checked out in a worktree"
            applied.append({"target": br["name"], "action": "branch-delete",
                            "result": UNKNOWN,
                            "detail": "still checked out in a worktree"})
            errors.append({"target": br["name"],
                           "detail": "still checked out in a worktree"})
            continue
        r = git(repo, "branch", "-d", br["name"])
        if r.returncode == 0:
            applied.append({"target": br["name"], "action": "branch-delete",
                            "result": "deleted"})
        else:
            # -d 拒绝：绝不升级为 -D，如实报 UNKNOWN。
            detail = (r.stderr or r.stdout or "").strip().splitlines()
            first = detail[0] if detail else "exit %d" % r.returncode
            applied.append({"target": br["name"], "action": "branch-delete",
                            "result": UNKNOWN, "detail": first})
            errors.append({"target": br["name"], "detail": first})
            br["state"] = UNKNOWN
            br["reason"] = "branch -d refused (never -D): %s" % first

    result["applied"] = applied
    result["errors"] = errors
    # 汇总在 apply 后可能变化，重算一次。
    summary = {REMOVE: 0, KEEP: 0, UNKNOWN: 0}
    for r in result["worktrees"] + result["branches"]:
        summary[r["state"]] += 1
    result["summary_after_apply"] = summary
    return result


# ---- 输出（与 kos-disk-clean.py 同一套报告格式） -------------------------------
def _target(row):
    return row["path"] if row["kind"] == "worktree" else row["name"]


def _detail(row):
    return row.get("evidence") or row.get("reason") or ""


def print_text(result, planned, dry_run):
    """PLAN / DELETED / KEEP / UNKNOWN / ERROR 五段，与 kos-disk-clean.py 对齐。"""
    print("== kos-reaper %s ==" % ("DRY-RUN" if dry_run else "APPLY"))
    print("repo: %s" % result["repo"])
    print("main-ref: %s" % result["main_ref"])

    print("would delete: %d item(s)" % len(planned))
    for row in planned:
        print("  PLAN %s %s  (%s)" % (row["kind"], _target(row), _detail(row)))

    deleted = [a for a in result.get("applied", [])
               if a["result"] in ("removed", "deleted")]
    print("deleted: %d item(s)" % len(deleted))
    for a in deleted:
        print("  DELETED %s %s" % (a["action"], a["target"]))

    rows = result["worktrees"] + result["branches"]
    kept = [r for r in rows if r["state"] == KEEP]
    print("protected: %d item(s)" % len(kept))
    for row in kept:
        print("  KEEP %s %s  (%s)" % (row["kind"], _target(row), _detail(row)))

    unknown = [r for r in rows if r["state"] == UNKNOWN]
    print("unknown: %d item(s)" % len(unknown))
    for row in unknown:
        print("  UNKNOWN %s %s  (%s)" % (row["kind"], _target(row), _detail(row)))

    errors = result.get("errors", [])
    if errors:
        print("errors: %d" % len(errors))
        for e in errors:
            print("  ERROR %s  (%s)" % (e["target"], e["detail"]))


def main(argv=None):
    ap = argparse.ArgumentParser(
        description="Safely reap merged worktrees/branches. Dry run by default.")
    ap.add_argument("--repo", help="repository to inspect (default: cwd's repo)")
    mode = ap.add_mutually_exclusive_group()
    mode.add_argument("--apply", action="store_true",
                      help="actually remove REMOVE-classified worktrees and branches")
    mode.add_argument("--dry-run", action="store_true",
                      help="preview only (default; explicit flag is a no-op)")
    ap.add_argument("--json", action="store_true", help="machine-readable output")
    ap.add_argument("--main-ref", default=DEFAULT_MAIN_REF,
                    help="ref that proves merge (default: origin/main)")
    ap.add_argument("--pr-mode", choices=("auto", "off"), default="auto",
                    help="auto: ask gh for PR state; off: never call gh")
    ap.add_argument("--gh", default=os.environ.get("KOS_REAPER_GH", "gh"),
                    help="path to the gh binary (default: gh on PATH)")
    args = ap.parse_args(argv)

    repo = resolve_repo(args.repo)

    if git(repo, "rev-parse", "--verify", args.main_ref + "^{commit}").returncode != 0:
        sys.stderr.write("main ref not found: %s\n" % args.main_ref)
        return 2

    result = classify(repo, args.main_ref, args.pr_mode, args.gh)
    # 先按只读分类结果记下「计划删什么」，apply 之后行状态会被改写。
    planned = [r for r in result["worktrees"] + result["branches"]
               if r["state"] == REMOVE]
    if args.apply:
        result = apply_removals(repo, result)
    result["dry_run"] = not args.apply
    result["planned"] = planned

    if args.json:
        print(json.dumps(result, ensure_ascii=False, indent=2, sort_keys=True))
    else:
        print_text(result, planned, dry_run=not args.apply)
    return 1 if result.get("errors") else 0


if __name__ == "__main__":
    sys.exit(main())
