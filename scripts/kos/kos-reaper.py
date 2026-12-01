#!/usr/bin/env python3
"""kos-reaper.py —— 合并后分支 / worktree 的安全回收工具（默认只读，--apply 才动手）。

背景：KOS-CLEANUP-REAPER-TOOLIZE-001。合并后的 worktree 和分支只会越堆越多，
直到磁盘写满。以前靠人读 git 输出逐条判断，现在把它做成「构造上就安全」的工具。

分类规则（每个 worktree / 每个本地分支各给一个结论）：
  REMOVE  —— 可证明已合并：分支包含在 origin/main 里，或它的 PR 已 squash 合并并关闭；
             且对应 worktree 干净。证据写进输出。
  KEEP    —— 未合并 / worktree 有改动 / 被未关闭 PR 引用 / 命中硬排除 /
             结构性分支（main、release/* 等骨架分支永不回收，见 STRUCTURAL_BRANCH_PATTERNS）。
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
import datetime
import fnmatch
import hashlib
import json
import os
import re
import subprocess
import sys
from pathlib import Path

# ---- 分类常量（机器可读，测试直接断言） -------------------------------------
REMOVE = "REMOVE"
KEEP = "KEEP"
UNKNOWN = "UNKNOWN"
# ARCHIVE 只在 --archive-untracked 下出现：worktree 只剩未跟踪文件，且分支可证明
# 已合并。这类 worktree 先「建档 → 校验 → 删文件 → 删 worktree」，见
# archive_and_remove_worktree()。不带该开关时永远不会出现这个状态。
ARCHIVE = "ARCHIVE"

DEFAULT_MAIN_REF = "origin/main"

# ---- 结构性分支白名单 ---------------------------------------------------------
# 这些分支是仓库骨架（默认线 / 开发线 / 发布线 / 热修线 / 商店线），永远不回收。
# 判据不看「是否已并入 origin/main」——主线指针和发布线指针本来就该是祖先，
# 用祖先判据会把它们判成 REMOVE（KOS-REAPER-STRUCTURAL-BRANCH-001 的病灶）。
# 名字用 fnmatch 通配；origin/HEAD 指向的默认分支另由 resolve_default_branch()
# 按仓库事实补齐（覆盖默认分支不叫 main 的仓库）。测试直接引用本常量。
STRUCTURAL_BRANCH_PATTERNS = (
    "main",
    "master",
    "develop",
    "release/*",
    "hotfix/*",
    "appstore/*",
)
STRUCTURAL_REASON = "structural branch (never reclaimed)"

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


def resolve_default_branch(repo):
    """用仓库事实找出默认分支短名；拿不到返回 None。

    `git symbolic-ref refs/remotes/origin/HEAD` 形如
    `refs/remotes/origin/main`。没有 origin/HEAD（很多本地克隆不设）时返回
    None，由 STRUCTURAL_BRANCH_PATTERNS 兜底。
    """
    r = git(repo, "symbolic-ref", "--quiet", "refs/remotes/origin/HEAD")
    if r.returncode != 0:
        return None
    ref = r.stdout.strip()
    prefix = "refs/remotes/origin/"
    if not ref.startswith(prefix):
        return None
    name = ref[len(prefix):]
    return name or None


def is_structural_branch(name, default_branch=None):
    """该分支是否结构性分支（永不回收）。

    命中条件：名字匹配 STRUCTURAL_BRANCH_PATTERNS，或等于 origin/HEAD 指出的
    默认分支。后者让「默认分支不叫 main」的仓库同样受保护。
    """
    if default_branch and name == default_branch:
        return True
    return any(fnmatch.fnmatchcase(name, pat) for pat in STRUCTURAL_BRANCH_PATTERNS)


def is_clean(worktree_path):
    """worktree 是否干净（含未跟踪文件）。查询出错返回 None。"""
    r = _run(["git", "-C", worktree_path, "status", "--porcelain"])
    if r.returncode != 0:
        return None
    return r.stdout.strip() == ""


# ---- 未跟踪文件清单（归档路径的唯一来源） ------------------------------------
def untracked_only(worktree_path):
    """返回 (files, problem)。

    files 是 worktree 里**全部**未跟踪文件（`??`）的相对路径，problem 为 None；
    只要出现任何被跟踪文件的改动、路径无法安全表达、或 git 查询失败，就返回
    (None, 原因)：归档只覆盖未跟踪文件，别的改动一律不碰，也就不能回收。
    用 -uall 展开未跟踪目录，避免 `?? dir/` 这种折叠条目让「文件数」失真。
    """
    r = _run(["git", "-C", str(worktree_path), "status", "--porcelain", "-uall"])
    if r.returncode != 0:
        return None, "git status failed in worktree"

    files = []
    for line in r.stdout.splitlines():
        if len(line) < 4:
            return None, "unparsable status line: %r" % line
        code, name = line[:2], line[3:]
        if code != "??":
            return None, "tracked change present (%s): %s" % (code, name)
        if name.endswith("/"):
            return None, "untracked directory not expanded: %s" % name
        if name.startswith('"'):
            # git 对含特殊字符的路径会加引号转义；为免路径语义出错，直接拒绝。
            return None, "quoted path unsupported: %s" % name
        full = Path(worktree_path) / name
        if full.is_symlink() or not full.is_file():
            return None, "not a regular file: %s" % name
        files.append(name)
    return files, None


# ---- 归档-校验-删除：原子六步 ------------------------------------------------
def _run_bytes(cmd, cwd=None):
    """需要原始字节（sha256 比对）时用这个；不解码、不抛异常。"""
    return subprocess.run(cmd, cwd=cwd, capture_output=True)


def sha256_bytes(data):
    return hashlib.sha256(data).hexdigest()


def sha256_file(path):
    h = hashlib.sha256()
    with open(path, "rb") as fh:
        for chunk in iter(lambda: fh.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def archive_path_for(archive_root, worktree_path, head):
    """<archive-root>/<YYYYMMDD>/<worktree-slug>-<head12>.tgz。

    位点由内容决定（日期 + 目录名 + HEAD），同一 worktree 同一天同一 HEAD
    必然算出同一个包路径——第二次归档只能因「路径已存在」被拒绝，绝不覆盖。
    """
    slug = re.sub(r"[^A-Za-z0-9._-]+", "-", Path(worktree_path).name).strip("-.")
    slug = slug or "worktree"
    day = datetime.date.today().strftime("%Y%m%d")
    return Path(archive_root) / day / ("%s-%s.tgz" % (slug, (head or "nohead")[:12]))


def _refused(step, detail, **extra):
    out = {"result": "refused", "step": step, "detail": detail}
    out.update(extra)
    return out


def archive_and_remove_worktree(repo, row, archive_root):
    """对一个 ARCHIVE 分类的 worktree 执行六步；任一步不符立即中止、不删东西。

    顺序写死（KOS-REAPER-ARCHIVE-VERIFY-001，对应 2026-12-01 21:45 清理事故）：
      1) 独立包路径；已存在就拒绝
      2) tar -czf <包> -C <worktree> -- <未跟踪文件清单>
      3) tar -tzf 列清单，成员集合必须与第 2 步清单**完全相等**
      4) 每个成员解出字节算 sha256，与磁盘原文件逐一比对
      5) 再确认未跟踪清单没变，rm 只删第 4 步校验过的文件，然后 worktree remove
      6) 删完再 tar -xO 解一次，确认包仍可解压且字节未变

    返回 {"result": "removed" | "refused" | "error", ...}；只有 removed 才删过东西，
    refused 表示一步都没删。
    """
    wt = Path(row["path"])
    files = list(row.get("untracked") or [])
    if not files:
        return _refused(1, "no untracked files to archive")

    # ---- 第 1 步：一个 worktree 一个包，路径已存在就拒绝 ----------------
    pkg = archive_path_for(archive_root, wt, row.get("head"))
    try:
        pkg.resolve().relative_to(wt.resolve())
    except ValueError:
        pass
    else:
        return _refused(1, "archive path %s is inside the worktree being removed" % pkg)
    if pkg.exists():
        return _refused(1, "archive path already exists (refusing to overwrite): %s" % pkg)
    try:
        pkg.parent.mkdir(parents=True, exist_ok=True)
    except OSError as exc:
        return _refused(1, "cannot create archive dir %s: %s" % (pkg.parent, exc))

    # ---- 第 2 步：显式路径打包（不用 tar -c .） -------------------------
    r = _run(["tar", "-czf", str(pkg), "-C", str(wt), "--", *files])
    if r.returncode != 0:
        return _refused(2, "tar create failed: %s"
                        % (r.stderr or r.stdout or "exit %d" % r.returncode).strip())
    if not pkg.exists() or pkg.stat().st_size == 0:
        return _refused(2, "tar produced no package bytes")

    # ---- 第 3 步：清单比对（数量 + 集合） -------------------------------
    r = _run(["tar", "-tzf", str(pkg)])
    if r.returncode != 0:
        return _refused(3, "tar list failed: %s" % (r.stderr or "").strip())
    members = [m for m in r.stdout.splitlines() if m.strip()]
    wanted = set(files)
    got = set(members)
    if len(members) != len(files) or got != wanted:
        missing = sorted(wanted - got)
        extra = sorted(got - wanted)
        return _refused(
            3, "member set mismatch: expected %d, got %d (missing=%r extra=%r)"
               % (len(files), len(members), missing[:3], extra[:3]),
            package=str(pkg))

    # ---- 第 4 步：逐成员 sha256 vs 磁盘原文件 ---------------------------
    disk_sha = {}
    for name in files:
        try:
            disk_sha[name] = sha256_file(wt / name)
        except OSError as exc:
            return _refused(4, "cannot hash %s: %s" % (name, exc), package=str(pkg))
    for name in files:
        # `--` 之后的才是成员名：文件名以 - 开头时不会被当成选项。
        r = _run_bytes(["tar", "-xOzf", str(pkg), "--", name])
        if r.returncode != 0:
            return _refused(4, "cannot extract member %s: %s"
                            % (name, r.stderr.decode("utf-8", "replace").strip()),
                            package=str(pkg))
        if sha256_bytes(r.stdout) != disk_sha[name]:
            return _refused(4, "member %s bytes differ from disk (archive sha256=%s disk sha256=%s)"
                            % (name, sha256_bytes(r.stdout), disk_sha[name]),
                            package=str(pkg))

    # ---- 第 5 步：清单未变 → 只删已校验文件 → worktree remove ----------
    # 删之前再确认一次：此刻 worktree 的未跟踪清单仍与校验过的完全一致，
    # 且没有任何被跟踪文件的改动（否则 rm 之外还有东西会丢）。
    now, problem = untracked_only(wt)
    if problem is not None or now is None or set(now) != wanted:
        return _refused(5, "working tree changed since archive verification (%s)"
                        % (problem or "untracked set differs"), package=str(pkg))

    deleted = []
    for name in files:
        try:
            os.unlink(wt / name)
        except OSError as exc:
            return {"result": "error", "step": 5, "package": str(pkg),
                    "deleted": deleted,
                    "detail": "failed to delete %s after verified archive: %s" % (name, exc)}
        deleted.append(name)

    # 删完后 worktree 必须完全干净，`git worktree remove`（不带 --force）才肯删。
    check = _run(["git", "-C", str(wt), "status", "--porcelain"])
    if check.returncode != 0 or check.stdout.strip():
        return {"result": "error", "step": 5, "package": str(pkg), "deleted": deleted,
                "detail": "worktree not clean after deleting verified files; "
                          "worktree remove skipped (archive kept): %s"
                          % (check.stdout.strip() or check.stderr.strip())}

    r = git(repo, "worktree", "remove", str(wt))
    if r.returncode != 0:
        return {"result": "error", "step": 5, "package": str(pkg), "deleted": deleted,
                "detail": "worktree remove refused after archive verification: %s"
                          % (r.stderr or r.stdout or "").strip()}

    # ---- 第 6 步：删完再解一次包，确认仍可解压且字节未变 ---------------
    for name in files:
        r = _run_bytes(["tar", "-xOzf", str(pkg), "--", name])
        if r.returncode != 0 or sha256_bytes(r.stdout) != disk_sha[name]:
            return {"result": "error", "step": 6, "package": str(pkg), "deleted": deleted,
                    "detail": "post-delete verification failed for %s "
                              "(package may be corrupt)" % name}

    return {"result": "removed", "step": 6, "package": str(pkg),
            "deleted": deleted, "files": len(files)}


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
def classify(repo, main_ref, pr_mode, gh_bin, archive_untracked=False,
             default_branch=None):
    """返回结果字典（worktrees / branches / summary）。只读，不动任何东西。

    archive_untracked 为 False（默认）时行为与以前完全一致：脏 worktree 一律 KEEP。
    为 True 时，只有「脏的来源恰好全是未跟踪文件」且分支可证明已合并的 worktree
    才升级为 ARCHIVE（先归档校验、再删除）；其余脏 worktree 仍是 KEEP。
    """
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

        # 结构性分支（含 origin/HEAD 指出的默认分支）：无论是否已并入 main 都
        # 永不回收。必须放在祖先判据之前——否则 main / release/* 会被判 REMOVE。
        if is_structural_branch(name, default_branch):
            row.update(state=KEEP, reason=STRUCTURAL_REASON)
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
        row = {"kind": "worktree", "path": wt["path"], "branch": wt["branch"],
               "head": wt["head"]}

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
            # 只有 --archive-untracked 打开时，才考虑「归档后删除」这条路。
            # 前提：脏的全部是未跟踪文件，且所在分支本身已被判 REMOVE。
            if archive_untracked and wt["branch"]:
                br = branch_state.get(wt["branch"])
                files, problem = untracked_only(wt["path"])
                if br is not None and br["state"] == REMOVE and problem is None:
                    row.update(state=ARCHIVE,
                               reason="untracked files (%d) will be archived, verified, "
                                      "then removed" % len(files),
                               untracked=files)
                    wt_rows.append(row)
                    continue
                if problem is not None:
                    row.update(state=KEEP,
                               reason="worktree has changes that cannot be archived: %s"
                                      % problem)
                    wt_rows.append(row)
                    continue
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

    summary = recount({"worktrees": wt_rows, "branches": branch_rows})
    if not summary[ARCHIVE]:
        # 默认行为保持原样：没有 ARCHIVE 时 JSON 不多出一个全 0 的键。
        summary.pop(ARCHIVE)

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
    # 归档步骤可能已经先跑过，往同一份 applied / errors 里追加，不能覆盖。
    applied = result.setdefault("applied", [])
    errors = result.setdefault("errors", [])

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
    result["summary_after_apply"] = recount(result)
    return result


def recount(result):
    summary = {REMOVE: 0, KEEP: 0, UNKNOWN: 0, ARCHIVE: 0}
    for r in result["worktrees"] + result["branches"]:
        summary[r["state"]] += 1
    return summary


def apply_archives(repo, result, archive_root):
    """对 ARCHIVE 行逐个执行 archive_and_remove_worktree()。

    每个 worktree 各自原子：某个失败只影响它自己，其余照常；但一旦失败就记进
    errors，整次运行的退出码为 1，提醒人去看报告。
    """
    if archive_root is None:
        return result
    result.setdefault("applied", [])
    result.setdefault("errors", [])
    for wt in result["worktrees"]:
        if wt["state"] != ARCHIVE:
            continue
        outcome = archive_and_remove_worktree(repo, wt, archive_root)
        entry = {"target": wt["path"], "action": "archive+worktree-remove",
                 "package": outcome.get("package"), "detail": outcome.get("detail")}
        if outcome["result"] == "removed":
            entry["result"] = "removed"
            # 状态保持 ARCHIVE：worktree 已经走完归档-删除，apply_removals 不能再
            # 对它执行一次 `git worktree remove`；但它占用的分支此刻已经释放，
            # 后面的分支回收会正常 -d 掉。
            wt["evidence"] = "archived %d file(s) to %s" % (
                outcome.get("files", 0), outcome["package"])
            # 归档里的文件已删除、worktree 已移除，相关分支随之可 -d。
            result["applied"].append(entry)
        else:
            # refused：一步都没删；error：可能删了已校验文件。两者都不能谎报成功。
            entry["result"] = outcome["result"]
            entry["step"] = outcome.get("step")
            wt["state"] = KEEP if outcome["result"] == "refused" else UNKNOWN
            wt["reason"] = "%s at step %s: %s" % (
                "archive refused" if outcome["result"] == "refused" else "archive error",
                outcome.get("step"), outcome.get("detail"))
            result["applied"].append(entry)
            result["errors"].append({"target": wt["path"], "detail": wt["reason"]})
    result["summary_after_apply"] = recount(result)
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
        # 归档类动作把包路径一起印出来，事后要能凭这一行找回文件。
        extra = "  (%s)" % a["package"] if a.get("package") else ""
        print("  DELETED %s %s%s" % (a["action"], a["target"], extra))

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
    ap.add_argument("--archive-untracked", action="store_true",
                    help="for dirty worktrees whose only changes are untracked files "
                         "and whose branch is merged: archive -> verify -> delete "
                         "(needs --archive-root; deletes only with --apply)")
    ap.add_argument("--archive-root",
                    help="directory under which <YYYYMMDD>/<slug>-<head12>.tgz is "
                         "created; required with --archive-untracked")
    args = ap.parse_args(argv)

    # --archive-untracked 必须有明确的归档根目录：没有默认值，避免把包悄悄写进
    # 某个「恰好存在」的目录。删除仍然遵守既有规则——只有 --apply 才动手；
    # 不带 --apply 时它只是把 ARCHIVE 行放进 PLAN，供人先看一眼。
    if args.archive_untracked and not args.archive_root:
        sys.stderr.write("--archive-untracked requires --archive-root\n")
        return 2
    if args.archive_root and not args.archive_untracked:
        sys.stderr.write("--archive-root only applies with --archive-untracked\n")
        return 2

    repo = resolve_repo(args.repo)

    if git(repo, "rev-parse", "--verify", args.main_ref + "^{commit}").returncode != 0:
        sys.stderr.write("main ref not found: %s\n" % args.main_ref)
        return 2

    result = classify(repo, args.main_ref, args.pr_mode, args.gh,
                      archive_untracked=args.archive_untracked,
                      default_branch=resolve_default_branch(repo))
    # 先按只读分类结果记下「计划删什么」。这里存的是**快照拷贝**：apply 阶段会把
    # 行的 state / reason 改写成执行结果（比如归档被拒绝），PLAN 段必须仍然显示
    # 当初的计划，不能跟着变成事后结论。
    planned = [dict(r) for r in result["worktrees"] + result["branches"]
               if r["state"] in (REMOVE, ARCHIVE)]
    if args.apply:
        # 归档先做：它的原子步骤会自己删掉 worktree 和已校验文件；做完之后
        # 该 worktree 占用的分支就释放了，apply_removals 才能正常 -d。
        if args.archive_untracked:
            result = apply_archives(repo, result, Path(args.archive_root))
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
