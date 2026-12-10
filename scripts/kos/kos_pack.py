#!/usr/bin/env python3
"""kos_pack.py -- one-shot KOS task packaging CLI (KOS-PACK-CLI-001).

Computes frozen SHA-256 digests straight from disk bytes (no hand copying),
writes an executor task package (and optional preflight package), re-verifies
both with kos-verify-inputs.py and kos-pkg-lint.py (fail closed), asks the
board tool for a candidate, and prints a ready-to-paste dispatch block.

KOS-PACKET-AUTOGEN-001: the package body is assembled, not copied. The role /
tier / lane boundary clauses a PM used to paste by hand are injected here from
one source — the three-line final message, `Git 元数据写入`, `模拟器与 App Group`
(only when the packet uses a simulator), the round-isolated
`-resultBundlePath .../run-r<N>.xcresult`, and the system-default temp dir rule
for `python3 -m unittest`. Every value they carry (main checkout, worktree
HEAD/tree, baseline, frozen-input digests) is read from disk or git at build
time, so nothing is transcribed and nothing can drift from the repository.

Stdlib only; Python 3.9+.
"""
from __future__ import annotations

import argparse
import hashlib
import os
import re
import shlex
import subprocess
import sys
from pathlib import Path

KOS_DIR = Path(__file__).resolve().parent
REPO_ROOT = KOS_DIR.parent.parent
sys.path.insert(0, str(KOS_DIR))

from kos_render import dispatch_block as render_dispatch_block  # noqa: E402
KOS_TASK_ROOT = os.path.expanduser("~/.kos-work/Universe-Keyboard")
DEFAULT_BOARD_TOOL = os.path.join(KOS_TASK_ROOT, "tools", "kos-board.py")
GRADES = ("code-fix", "doc-rule", "doc-light", "feature")
PICK_RE = re.compile(r"PICK[^:：]*[:：]\s*(\S+?)（")

# KOS-PACK-CLI-002 (O81): one-shot presets for the four standard packet kinds.
# Each preset fixes the grade and the standard closing clauses so the PM only
# writes goals and acceptance bounds.
QUICK_KINDS = {
    "diag": {"grade": "code-fix", "role": "Executor（代码·只读诊断）", "board": "code", "handoff": "final"},
    "code-fix": {"grade": "code-fix", "role": "Executor（代码）", "board": "code", "handoff": "relay-quality"},
    "doc-light": {"grade": "doc-light", "role": "Executor（记录/文档）", "board": "doc", "handoff": "final"},
    "publish": {"grade": "doc-rule", "role": "Executor（发布）", "board": "release", "handoff": "final"},
}

QUICK_STANDARD_STEPS = (
    "过程静默：工具调用间隙保持静默，不输出过程播报。",
    "只改任务包允许写入路径内的文件；禁止合并。",
    "报告如实注明是否使用开发子代理；不得虚构哈希、计数或测试结果。",
    "报告写入包内指定的 reports/ 路径，首行 DONE/PARTIAL/BLOCKED/STOPPED（预检包首行 PASS/FAIL）。",
)


# Kind-specific opening step and the role the executor takes over to at close.
QUICK_KIND_STEPS = {
    "diag": "只做诊断与证据收集，不实现修复、不提交。",
    "code-fix": "在隔离 worktree 红绿测试（先红后绿）、实现修复，恰 1 个干净提交。",
    "doc-light": "只改文档：按目标逐条落稿，不改动任何代码文件。",
    "publish": "核对待发布提交、测试与发布授权；仅执行目标中明确授权的发布动作，禁止合并。",
}


def build_quick_steps(goals: "list[str]", kind: str) -> "list[str]":
    """Kind lead step, then PM-supplied goals, then standard closing clauses."""
    return [QUICK_KIND_STEPS[kind]] + list(goals) + list(QUICK_STANDARD_STEPS)


# The simulator the CI workflow and AGENTS.md local gate both use. The *name*
# is stable; the UDID is not, so it is never written into a packet (pkg-lint E9
# rejects a hardcoded UDID anyway) — the clause tells the executor to resolve it
# at run time.
SIMULATOR_DEVICE_NAME = "iPhone 17 Pro"


def git_value(repo: str, *args: str) -> "str | None":
    """Read one git value from a checkout; None when that is not a git repo."""
    try:
        proc = subprocess.run(["git", "-C", repo, *args], capture_output=True, text=True)
    except OSError:
        return None
    value = proc.stdout.strip()
    return value if proc.returncode == 0 and value else None


def git_common_dir(repo: str) -> "Path | None":
    """Absolute path of the repository's shared .git directory.

    `--git-common-dir` answers with the MAIN checkout's .git even when `repo`
    is a linked worktree, which is exactly what the metadata clause has to name.
    """
    value = git_value(repo, "rev-parse", "--path-format=absolute", "--git-common-dir")
    if value is None:
        value = git_value(repo, "rev-parse", "--git-common-dir")
        if value is None:
            return None
        candidate = Path(value)
        if not candidate.is_absolute():
            candidate = Path(repo) / candidate
        return Path(os.path.normpath(str(candidate)))
    return Path(value)


def main_checkout_root(repo: str) -> "Path | None":
    """The main checkout that owns `repo`'s git metadata, or None."""
    common = git_common_dir(repo)
    return common.parent if common is not None else None


def worktree_head_tree(wt: str) -> "tuple[str, str] | None":
    """(HEAD, HEAD^{tree}) of an existing checkout; None when it does not exist."""
    if not Path(wt).is_dir():
        return None
    head = git_value(wt, "rev-parse", "HEAD")
    tree = git_value(wt, "rev-parse", "HEAD^{tree}") if head else None
    if not head or not tree:
        return None
    return head, tree


def uses_simulator(a) -> bool:
    """Does this packet start a simulator? Explicit flags win over auto-detection."""
    if getattr(a, "no_simulator", False):
        return False
    if getattr(a, "simulator", False):
        return True
    text = " ".join(list(getattr(a, "goal", None) or []) + list(getattr(a, "step", None) or []))
    return bool(re.search(r"xcodebuild|模拟器|simulator|iOS 设备", text, re.I))


def task_scratch(a) -> Path:
    """The package's own scratch directory (build/test output location)."""
    return Path(KOS_TASK_ROOT) / a.task / "scratch" / a.task.lower()


def report_path(a) -> Path:
    return Path(KOS_TASK_ROOT) / a.task / "reports" / ("code-%s-r%d.md" % (a.task.lower(), a.rev))


def build_role_line(a) -> "list[str]":
    """The standard role line, including the machine-readable three-line finish."""
    return [
        "**你的角色：%s（%s）。你不是 PM：只做本包；不派发任务、不讨论本包以外的事。"
        "所有结果写进报告；最终消息严格三行：**" % (a.role, a.title),
        "```text",
        "结论：<状态> + <一句实际结果>",
        "下一位交付：<角色（阶段）> + <动作与入口路径 / CURRENT.json 指向>",
        "报告：<报告绝对路径> + <实测 SHA-256>",
        "```",
        "**报告开头写明实际运行时身份。**",
    ]


def build_start_clause(a, head_tree: "tuple[str, str] | None") -> "list[str]":
    """Starting point: live HEAD/tree for an existing checkout, BASE for a new one."""
    lines = ["## 起点（改代码时）", ""]
    if head_tree is not None:
        head, tree = head_tree
        lines.append(
            "worktree `%s`，分支 `%s`，HEAD `%s`，树 `%s`；工作区除未跟踪的 "
            "`Packages/RimeBridge/Vendor` 链接外应为空。不 fetch。" % (a.wt, a.branch, head, tree)
        )
    else:
        lines.append(
            "worktree `%s`（尚不存在），分支 `%s`，从 BASE `%s` 新建（--no-track）；不 fetch。"
            % (a.wt, a.branch, a.base)
        )
    return lines


def build_git_metadata_clause(a, main_root: "Path | None", head_tree) -> "list[str]":
    """The standard `Git 元数据写入` boundary clause (pkg-lint E5 scope)."""
    lines = ["## Git 元数据写入（改代码或建 worktree 时）", ""]
    if main_root is None:
        lines.append("主检出无法解析（fail-closed）：本包不得写入任何 git 元数据。")
        return lines
    lines.append(
        "仅允许主检出 `%s/.git/` 下：`objects/`（提交新增）、`refs/heads/%s` 及其 reflog"
        "（含 `.git/logs/refs/heads/%s`）、该分支检出对应的 git 控制目录"
        "（覆盖其 `index`、`COMMIT_EDITMSG`、`logs/HEAD`），以及 git 为这些写入在同目录"
        "创建的锁文件。不含：fetch、远端引用、主检出工作区与其 index/HEAD/config、"
        "其它分支或标签、`packed-refs` 重写、gc/prune/maintenance、其它检出目录。"
        % (main_root, a.branch, a.branch)
    )
    if head_tree is None:
        lines += [
            "",
            "新建 worktree 时：`git worktree add --no-track -b %s \"%s\" %s`"
            "（不 fetch，以固定提交建分支）。" % (a.branch, a.wt, a.base),
        ]
    return lines


def build_simulator_clause() -> "list[str]":
    """The standard `模拟器与 App Group` boundary clause."""
    return [
        "## 模拟器与 App Group（用模拟器时）",
        "",
        "只用 `%s`（与 CI `.github/workflows/swift6-quality.yml`、"
        "`scripts/ci/ensure_iphone_17_pro_simulator.sh` 同机型），允许启动和关闭。"
        % SIMULATOR_DEVICE_NAME,
        "模拟器身份不抄进包：xcodebuild 用 `-destination 'platform=iOS Simulator,"
        "name=%s'`；需要 UDID 时用 `xcrun simctl list devices available -j` 现场解析并"
        "置入 `$KOS_SIM_UDID`，再写 `id=$KOS_SIM_UDID`。" % SIMULATOR_DEVICE_NAME,
        "允许读写该模拟器自己的设备目录及其 App Group；不碰其它模拟器、真机或主机上的"
        "任何 App Group。",
    ]


def build_test_build_clause(a) -> "list[str]":
    """Build/test output locations, round-isolated result bundle, temp dir rule."""
    scratch = task_scratch(a)
    derived = scratch / "DerivedData"
    xcresult = scratch / ("run-r%d.xcresult" % a.rev)
    core_build = scratch / "keyboardcore-build"
    rounds = "首轮，无更早的 run-r 结果" if a.rev <= 1 else "r1…r%d" % (a.rev - 1)
    return [
        "## 测试与构建写入位置（本包）",
        "",
        "- 构建与测试产物只写本包 scratch：`%s`" % scratch,
        "- KeyboardCore：`swift test --package-path Packages/KeyboardCore --scratch-path %s`"
        % core_build,
        "- App：`xcodebuild` 加 `-derivedDataPath %s -resultBundlePath %s`；result bundle 按"
        "修订隔离（本包 r%d，%s），不覆盖既有结果。" % (derived, xcresult, a.rev, rounds),
        "- 两者都设置 `CLANG_MODULE_CACHE_PATH=%s` 与 `TMPDIR=%s`"
        % (core_build / "clang-module-cache", scratch / "tmp"),
        "- `python3 -m unittest` 使用系统默认临时目录（`tempfile` 的默认位置），不主动创建"
        "自定义 `/tmp` 文件。",
    ]


def die(code: int, message: str) -> "int":
    print(message, file=sys.stderr)
    return code


def sha256_file(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def run_tool(argv: list, cwd: str) -> int:
    proc = subprocess.run(argv, cwd=cwd, capture_output=True, text=True)
    if proc.returncode != 0:
        sys.stdout.write(proc.stdout)
        sys.stderr.write(proc.stderr)
        return proc.returncode
    return 0


def verify_and_lint(package: Path, base: str, cwd: str, use_lint: bool, frozen_base: str | None = None) -> "int | None":
    rc = run_tool([sys.executable, "-I", str(KOS_DIR / "kos-verify-inputs.py"), str(package)], cwd)
    if rc != 0:
        return die(4, "kos-verify-inputs failed for %s" % package)
    if use_lint:
        rc = run_tool(
            [sys.executable, "-I", str(KOS_DIR / "kos-pkg-lint.py"), "--start", base]
            + (["--base", frozen_base] if frozen_base else []) + [str(package)],
            cwd,
        )
        if rc != 0:
            return die(5, "kos-pkg-lint failed for %s" % package)
    return None


def board_pick(board_tool: str, board_role: str) -> "tuple[str, str] | None":
    return board_pick_with_reserve(board_tool, board_role, reserve_task=None)


def board_pick_with_reserve(board_tool: str, board_role: str,
                            reserve_task: str | None = None,
                            env: dict | None = None,
                            read_only: bool = False) -> "tuple[str, str] | None":

    """Pick a candidate, optionally reserving them for a task (O77).

    Falls back to a plain pick when the board tool does not know --reserve.
    """
    argv = [board_tool, "pick", "--role", board_role]
    if read_only:
        argv.append("--read-only")
    if board_tool.endswith(".py"):
        argv = [sys.executable, "-B", board_tool, "pick", "--role", board_role]
        if read_only:
            argv.append("--read-only")
    proc = None
    if read_only:
        # A read-only pick must not fall through into --reserve, even if the
        # caller also passed a task id.
        proc = subprocess.run(argv, capture_output=True, text=True, env=env)
    elif reserve_task and re.fullmatch(r"KOS-[A-Za-z0-9-]+", reserve_task):
        proc = subprocess.run(argv + ["--reserve", reserve_task],
                              capture_output=True, text=True, env=env)
        if proc.returncode != 0 and "unrecognized" in (proc.stderr or ""):
            print("# NOTE: board tool rejected --reserve, retrying without it", file=sys.stderr)
            proc = None
    if proc is None:
        proc = subprocess.run(argv, capture_output=True, text=True, env=env)
    lines = [l.strip() for l in (proc.stdout or "").splitlines() if l.strip()]
    first = lines[0] if lines else ""
    if proc.returncode != 0 or not first.startswith("PICK"):
        return None
    m = PICK_RE.match(first)
    if not m:
        return None
    return m.group(1), first


def render_allow(item: str) -> str:
    """Repo-relative script refs that do not exist yet are new files created by
    the task; render them as placeholders so pkg-lint E6 (referenced scripts
    must exist) stays green while keeping the "to be created" meaning."""
    tok = item.strip()
    if (
        "<" not in tok
        and "/" in tok
        and tok.endswith((".py", ".sh"))
        and not tok.startswith("/")
        and not (REPO_ROOT / tok).exists()
    ):
        # The task creates this file; mark it as new so pkg-lint E6 (referenced
        # scripts must exist) does not fire on a file that cannot exist yet.
        head, _, name = tok.rpartition("/")
        return "%s/<新文件 %s>（新增）" % (head, name)
    return tok


def build_exec_package(a, input_pairs: "list[tuple[str, str]]", close_cmd: str = "final --report <报告路径>") -> str:
    head_tree = worktree_head_tree(a.wt)
    if head_tree is not None:
        branch = git_value(a.wt, "rev-parse", "--abbrev-ref", "HEAD")
        if not branch or branch == "HEAD" or branch != a.branch:
            raise ValueError("existing worktree branch conflicts with --branch: %s" % branch)
        if not a.base:
            a.base = (git_value(a.wt, "rev-parse", "--verify", "origin/main^{commit}")
                      or git_value(a.wt, "rev-parse", "--verify", "main^{commit}"))
            if not a.base:
                raise ValueError("cannot resolve origin/main or main")
    # The main checkout owns this checkout's git metadata (a linked worktree's
    # --git-common-dir still answers with it), so the clause names a computed
    # path instead of a PM-typed one.
    main_root = main_checkout_root(a.wt if head_tree is not None else str(REPO_ROOT))
    lines = []
    lines += build_role_line(a)
    lines.append("")
    lines.append("# 任务包：%s（%s）" % (a.task, a.title))
    lines.append("")
    lines.append("- **角色**：%s" % a.role)
    lines.append("- **任务**：%s" % a.task)
    lines.append("- **包头档位**：`%s`" % a.grade)
    lines.append("- **指派执行者**：%s" % a.role)
    lines.append("- **复核重点**：")
    for i, focus in enumerate(a.focus, 1):
        lines.append("  %d. %s" % (i, focus))
    lines.append("")
    lines.append("## 冻结输入（执行前必核）")
    lines.append("")
    lines.append("- 主检出基线 BASE = %s（git ls-remote --heads origin main 须等于 BASE；若 origin/main 已前移且 BASE 是其祖先且未改动本包允许文件，可顺延最新 origin/main 并在报告写明 ACTUAL_BASE）" % a.base)
    for path, digest in input_pairs:
        lines.append("- `%s` SHA-256 `%s`" % (path, digest))
    if a.grade == "feature":
        lines.append("- 冻结输入必须含架构审查报告（`arch-*.md`）且每条采用同行反引号对格式：`路径` SHA-256 `<64位摘要>`；relay 门禁将复算该 SHA 并要求报告首行 PASS（O92 RS-2/m2）。")
    if getattr(a, "kind", None) == "publish":
        lines.append("- 待发布 worktree：%s（分支 `%s`；核验实际提交与冻结输入一致，不新建）" % (a.wt, a.branch))
    lines.append("")
    lines += build_start_clause(a, head_tree)
    lines.append("")
    lines += build_git_metadata_clause(a, main_root, head_tree)
    lines.append("")
    lines.append("## 允许写入路径")
    lines.append("")
    lines.append("- worktree 内仅限：")
    for allow in a.allow:
        lines.append("  - %s" % render_allow(allow))
    lines.append("- 任务外置目录：`%s/%s/`（reports/、logs/、scratch/）" % (KOS_TASK_ROOT, a.task))
    lines.append("- 写入被拒（含沙箱）时立即停止所有后续操作并写明被拒路径与操作；不主动写 `/tmp`。")
    if getattr(a, "kind", None) == "diag":
        lines.append("- 仅读：不改主检出工作区，不提交")
    else:
        lines.append("- 禁止修改主检出工作区（git 元数据写入按 `Git 元数据写入` 一节限定的范围）")
    if getattr(a, "kind", None) == "publish":
        lines.append("- 仅按目标中明确的发布授权执行 push 或开 PR；禁止合并")
    else:
        lines.append("- 禁止 push、开 PR、合并")
    if uses_simulator(a):
        lines.append("")
        lines += build_simulator_clause()
    if a.grade in ("code-fix", "feature"):
        lines.append("")
        lines += build_test_build_clause(a)
    lines.append("")
    lines.append("## 要做什么")
    lines.append("")
    for i, step in enumerate(a.step, 1):
        lines.append("%d. %s" % (i, step))
    lines.append("")
    # O111 (KOS-LINT-BASELINE-GUARD-001): the closing order is fixed in the
    # template so "clean tree" can never be demanded before the commit step in
    # a self-contradictory way.
    lines.append("## 收尾顺序（固化，O111）")
    lines.append("")
    lines.append("提交按且仅按以下顺序执行：")
    lines.append("1. 移除临时软链（如有）。")
    lines.append("2. 核对 `git status --short` 仅剩本包允许改动。")
    lines.append("3. `git add` 与 `git commit`（恰 1 个干净提交）。")
    lines.append("4. 确认工作树干净。")
    lines.append("")
    lines.append("## 报告与交付")
    lines.append("")
    lines.append("- O91：任何 STOPPED 或 BLOCKED 均须先将状态与阻断原因写入报告，再调用 `scripts/kos/kos_handoff.py final`（status 与报告一致）交回 PM 并释放看板；严禁无报告退出。")
    if a.grade in ("code-fix", "feature"):
        lines.append("- O93：涉及 `.swift` 改动时，执行与独立质检均须逐文件执行 `swift-format lint --strict`，记录文件路径、完整命令、真实 stdout/stderr（成功且无诊断时允许为空）和每次退出码；将包含上述命令与退出码的非空日志，以及全量测试日志落盘 `logs/`，禁止引用空日志（如 SHA-256 `e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855`）或伪造工具输出；失败的 lint 须如实记录非零退出码与诊断，不得静默跳过。")
    report = str(report_path(a))
    if a.command == "quick":
        next_role = "Quality Reviewer" if a.kind == "code-fix" else "Jack（PM）"
        lines.append("- 报告写入：`%s`（首行 DONE/PARTIAL/BLOCKED/STOPPED，写 `- next_role：%s`）" % (report, next_role))
        lines.append("- 依次运行 `python3 -I %s %s`（须 OK）与 `%s`，将 stdout 直接作为 Markdown 原样回复，严禁外层再套代码块。" %
                     (shlex.quote(str(KOS_DIR / "kos-report-lint.py")), shlex.quote(report), close_cmd))
    else:
        lines.append("- 报告写入：`<%s>/reports/code-%s-r%d.md`（首行 DONE/PARTIAL/BLOCKED/STOPPED，写 `- next_role：Quality Reviewer`）" % (a.task, a.task.lower(), a.rev))
        lines.append("- 依次运行 `python3 -I scripts/kos/kos-report-lint.py <报告路径>`（须 OK）与 `python3 scripts/kos/kos_handoff.py %s`，将 stdout 直接作为 Markdown 原样回复，严禁外层再套代码块。" % close_cmd)
    return "\n".join(lines) + "\n"


def quick_close_command(a, out: Path) -> str:
    report = report_path(a)
    action = QUICK_KINDS[a.kind]["handoff"]
    args = ["python3", str(KOS_DIR / "kos_handoff.py"), action, "--report", str(report)]
    if action == "relay-quality":
        args += ["--packet", str(out), "--base", a.base, "--repo", a.wt]
    return shlex.join(args)


def build_preflight_package(a, exec_path: Path, exec_sha: str) -> str:
    lines = []
    lines.append("Preflight；你不是 PM。")
    lines.append("")
    lines.append("# 预检包：%s（%s）" % (a.task, a.title))
    lines.append("")
    lines.append("- **任务**：%s" % a.task)
    lines.append("- 待检执行包：`%s` SHA-256 `%s`" % (exec_path, exec_sha))
    head_tree = worktree_head_tree(a.wt)
    if head_tree is None:
        worktree_check = "worktree 与分支不存在"
    else:
        worktree_check = "现有 worktree `%s` 的分支为 `%s`、HEAD 为 `%s`" % (a.wt, a.branch, head_tree[0])
    lines.append("- 核对：执行包结构与参数可执行性、冻结输入可达且哈希现场复算一致、依赖工具在位、%s、与在办任务零文件交集。" % worktree_check)
    lines.append("- 严格只读：不改仓库、不建 worktree、不动 BOARD.md。")
    lines.append("- 报告写入：`<%s>/reports/preflight-%s-r%d.md`（首行 PASS/FAIL，写 `- next_role：%s`）" % (a.task, a.task.lower(), a.rev, a.role))
    if a.command == "quick":
        report = str(Path(KOS_TASK_ROOT) / a.task / "reports" / ("preflight-%s-r%d.md" % (a.task.lower(), a.rev)))
        action = "final" if a.grade == "doc-light" else "relay-exec"
        args = ["python3", str(KOS_DIR / "kos_handoff.py"), action, "--report", report]
        if action == "relay-exec":
            args += ["--packet", str(exec_path), "--base", a.base, "--repo", str(REPO_ROOT)]
        lines.append("- 过程静默；报告 lint 后运行 `%s`，将 stdout 直接作为 Markdown 原样回复，严禁外层再套代码块。" % shlex.join(args))
    return "\n".join(lines) + "\n"


def dispatch_block(task: str, name: str, role: str, package: Path, digest: str) -> str:
    """Unified via kos_render (O92): single source for block rendering."""
    return render_dispatch_block(task, name, role, str(package), digest)


def main(argv: "list[str] | None" = None) -> int:
    parser = argparse.ArgumentParser(prog="kos_pack.py", description=__doc__.splitlines()[0])
    sub = parser.add_subparsers(dest="command", required=True)
    pack = sub.add_parser("pack", help="generate a task package (and optional preflight)")
    pack.add_argument("--task", required=True)
    pack.add_argument("--role", required=True)
    pack.add_argument("--grade", required=True, choices=GRADES)
    pack.add_argument("--title", required=True)
    pack.add_argument("--branch", required=True)
    pack.add_argument("--base", default=None, help="baseline commit (default: repo HEAD)")
    pack.add_argument("--wt", required=True, help="worktree path (must live under the KOS root)")
    pack.add_argument("--out", required=True, help="executor package output path")
    pack.add_argument("--input", action="append", default=[], help="frozen input file (repeatable; hashed live)")
    pack.add_argument("--allow", action="append", default=[], help="allowed write path inside the worktree (repeatable)")
    pack.add_argument("--step", action="append", default=[], help="task step (repeatable)")
    pack.add_argument("--focus", action="append", default=[], help="review focus item (repeatable)")
    pack.add_argument("--rev", type=int, default=1,
                      help="packet revision N; drives the report name and the round-isolated "
                           "run-r<N>.xcresult (default: 1)")
    pack.add_argument("--simulator", action="store_true",
                      help="force the 模拟器与 App Group clause (default: auto-detect from steps)")
    pack.add_argument("--no-simulator", action="store_true",
                      help="suppress the 模拟器与 App Group clause even if a step mentions one")
    pack.add_argument("--preflight-out", default=None)
    pack.add_argument("--board-tool", default=DEFAULT_BOARD_TOOL)
    pack.add_argument("--board-role", default="code")
    pack.add_argument("--no-lint", action="store_true", help="skip verification tools (debug only)")

    quick = sub.add_parser(
        "quick",
        help="one-shot packaging for the four standard kinds (diag/code-fix/doc-light/publish; O81)",
    )
    quick.add_argument("--task", required=True)
    quick.add_argument("--kind", required=True, choices=sorted(QUICK_KINDS),
                       help="standard packet kind (fixes grade + standard closing clauses)")
    quick.add_argument("--title", required=True)
    quick.add_argument("--role", default=None, help="override the kind's executor role")
    quick.add_argument("--branch", required=True)
    quick.add_argument("--base", default=None, help="baseline commit (default: repo HEAD, auto-read)")
    quick.add_argument("--wt", required=True, help="worktree path (must live under the KOS root)")
    quick.add_argument("--out", required=True, help="executor package output path")
    quick.add_argument("--input", action="append", default=[], help="frozen input file (repeatable; hashed live)")
    quick.add_argument("--allow", action="append", default=[], help="allowed write path inside the worktree (repeatable)")
    quick.add_argument("--goal", action="append", default=[],
                       help="product goal / acceptance bound written by the PM (repeatable; becomes task steps)")
    quick.add_argument("--rev", type=int, default=1,
                       help="packet revision N; drives the report name and the round-isolated "
                            "run-r<N>.xcresult (default: 1)")
    quick.add_argument("--simulator", action="store_true",
                       help="force the 模拟器与 App Group clause (default: auto-detect from goals)")
    quick.add_argument("--no-simulator", action="store_true",
                       help="suppress the 模拟器与 App Group clause even if a goal mentions one")
    quick.add_argument("--preflight-out", default=None)
    quick.add_argument("--board-tool", default=DEFAULT_BOARD_TOOL)
    quick.add_argument("--board-role", default=None, help="override the kind's board role")
    quick.add_argument("--no-lint", action="store_true", help="skip verification tools (debug only)")
    quick.add_argument("--allow-unregistered-suggestions", action="store_true",
                       help="explicitly bypass the publish suggestion gate")
    quick.add_argument("--dry-run", action="store_true",
                       help="生成到 --out 并只读查询候选席位；绝不预占或改写看板")
    a = parser.parse_args(argv)

    if a.command == "quick":
        if not a.goal:
            return die(2, "quick 需要至少一个 --goal（PM 写的产品目标/验收边界）")
        a.grade = QUICK_KINDS[a.kind]["grade"]
        a.role = a.role or QUICK_KINDS[a.kind]["role"]
        a.board_role = a.board_role or QUICK_KINDS[a.kind]["board"]
        a.focus = ["按任务包复核重点逐条核验；防套壳：报告必须基于真实工具输出"]
        a.step = build_quick_steps(a.goal, a.kind)

    if not a.allow:
        return die(2, "需要至少一个 --allow（允许写入路径）")
    if not a.step:
        return die(2, "需要至少一个 --step（任务步骤）")
    if not a.input:
        return die(2, "需要至少一个 --input（冻结输入文件）")

    if a.rev < 1:
        return die(2, "--rev 必须 >= 1，收到 %s" % a.rev)
    if a.simulator and a.no_simulator:
        return die(2, "--simulator 与 --no-simulator 不能同时给出")

    head_tree = worktree_head_tree(a.wt)
    if head_tree is not None:
        branch = git_value(a.wt, "rev-parse", "--abbrev-ref", "HEAD")
        if not branch or branch == "HEAD" or branch != a.branch:
            return die(2, "existing worktree branch conflicts with --branch: %s" % branch)
    if not a.base:
        base = ((git_value(a.wt, "rev-parse", "--verify", "origin/main^{commit}")
                 or git_value(a.wt, "rev-parse", "--verify", "main^{commit}"))
                if head_tree is not None else git_value(str(REPO_ROOT), "rev-parse", "HEAD"))
        if not base:
            return die(2, "无法读取仓库 HEAD：%s" % REPO_ROOT)
    else:
        base = a.base
    a.base = base
    lint_start = head_tree[0] if head_tree is not None else base

    input_pairs = []
    for raw in a.input:
        p = Path(os.path.abspath(os.path.expanduser(raw)))
        if not p.is_file():
            return die(2, "冻结输入不存在或不是文件：%s" % p)
        input_pairs.append((str(p), sha256_file(p)))

    if a.command == "quick" and a.kind == "publish" and not a.allow_unregistered_suggestions:
        task_root = Path(os.environ.get("KOS_HOME", KOS_TASK_ROOT))
        task_dir = task_root / a.task
        check = subprocess.run([sys.executable, "-B", str(KOS_DIR / "kos_suggest.py"),
                                "check-task", str(task_dir)], capture_output=True, text=True)
        if check.returncode:
            sys.stderr.write(check.stdout + check.stderr)
            return die(1, "发布包未生成：请先用 kos_suggest.py add 登记报告意见（或显式豁免）")

    out = Path(os.path.abspath(os.path.expanduser(a.out)))
    out.parent.mkdir(parents=True, exist_ok=True)
    close_cmd = quick_close_command(a, out) if a.command == "quick" else "final --report <报告路径>"
    out.write_text(build_exec_package(a, input_pairs, close_cmd), encoding="utf-8")
    exec_sha = sha256_file(out)

    rc = verify_and_lint(out, lint_start, str(REPO_ROOT), not a.no_lint, base)
    if rc is not None:
        return rc

    preflight_path = None
    preflight_sha = None
    if a.preflight_out:
        preflight_path = Path(os.path.abspath(os.path.expanduser(a.preflight_out)))
        preflight_path.parent.mkdir(parents=True, exist_ok=True)
        preflight_path.write_text(build_preflight_package(a, out, exec_sha), encoding="utf-8")
        preflight_sha = sha256_file(preflight_path)
        rc = verify_and_lint(preflight_path, lint_start, str(REPO_ROOT), not a.no_lint)
        if rc is not None:
            return rc

    # --dry-run exists only on quick. pack must keep reserving, not crash.
    dry_run = bool(getattr(a, "dry_run", False))
    picked = board_pick_with_reserve(
        a.board_tool, a.board_role,
        reserve_task=None if dry_run else a.task,
        read_only=dry_run,
    )
    if picked is None:
        return die(3, "kos-board pick 失败（--board-tool %s --board-role %s）；不输出派发块" % (a.board_tool, a.board_role))
    name, pick_line = picked
    print("包：%s" % out)
    print("SHA-256：%s" % exec_sha)
    print("pick：%s" % pick_line)
    if preflight_path is not None:
        preflight_pick = board_pick_with_reserve(
            a.board_tool, "preflight",
            reserve_task=None if dry_run else a.task,
            read_only=dry_run,
        )
        if preflight_pick is None:
            return die(3, "preflight pick 失败；不输出 preflight 派发块")
        print("预检包：%s" % preflight_path)
        print("预检包 SHA-256：%s" % preflight_sha)
        print()
        print(dispatch_block(a.task, preflight_pick[0], "Preflight", preflight_path, preflight_sha))
        print()
    print(dispatch_block(a.task, name, a.role, out, exec_sha))
    return 0


if __name__ == "__main__":
    sys.exit(main())
