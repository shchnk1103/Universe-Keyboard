#!/usr/bin/env python3
"""岗位牌子：KOS-ROLES-001/BOARD.md。用法：
  kos-board.py set <ROLES目录> <名字> busy|idle <TASK-ID> [状态]
      （busy = PM 登记派发：牌子置「待转达」；仅 worker 会话实际 claim 才翻「工作中」）
  kos-board.py show   （PM 派发前看；标出疑似忘记交卸的牌子；无 claim 时间戳的席位显示「待转达」）
  kos-board.py lines [--target N]   （PM 回复前出「当前 N 线并行状态」看板块，默认 N 取
      PARALLEL_LIMIT.json 的 limit（缺失时为 4），--target 显式覆盖；
      并行线只计真正 claim 工作中的席位，待转达席位占槽但不计入线数）
  kos-board.py pick --role <定位> [--exclude <a,b>] [--all]
      按职责定位（ROSTER.md）+ 空闲 + 最久未工作自动推荐人选（默认排除 PM Jack）。
      常用定位别名：
        code / impl   -> Executor（代码）
        doc / merge   -> Executor（记录/文档）
        preflight     -> Preflight
        quality       -> Quality
        arch / architect / arch-review / 设计 -> 架构 / 设计 部门（Nick、Alex 同质池，O125）

KOS-BOARD-PENDING-TOOLIZE-001（意见账 board-shows-working-before-human-paste）：
PM 登记派发的瞬间工人尚未开工，看板不得把「已登记待转达」虚报为「在岗」。
状态机：PM 登记（set busy）→「待转达」；worker 会话 claim →「工作中」（备注列
写入 claim= 时间戳，作为唯一「真正开工」凭证）；收尾 set idle →「空闲」。
向后兼容（KOS-BOARD-COMPAT-FIX-001 修订优先级）：牌子字面值「工作中」一律
优先于待转达启发式——无论备注列有无 claim= 时间戳（含旧版登记/旧版 claim
所写、带陈旧 done= 备注的行），都按「工作中」渲染并计入并行线；「待转达」
只来自牌子字面值（新版 PM 登记所写）。旧「宁可少报」口径曾在 live 看板把
真正开工的旧版行误显示为待转达，故废除（与 kos-seat-preflight.py 的
FREE=牌已释放 且 无在途任务口径一致：待转达席位不算 free）。

State home (KOS-STATE-HOME-BOARD-001): the board/state root is resolved through
the shared ``kos_state_home`` resolver, in the kit's order —
explicit argument > ``KOS_STATE_HOME`` > ``KOS_WORK_DIR`` > legacy default.
Env branches are normalized to the *board root* (a state home that holds
``kanban/KOS-ROLES-001/BOARD.md`` resolves to its ``kanban`` subdirectory) and
fail closed when ``KOS_STATE_HOME`` points at a missing directory (explicit
error, nothing created, no silent fallback). With no env var set the behaviour
is byte-identical to today: ``KOS_HOME`` (or the legacy default) is used
verbatim, without normalization. ``KOS_HOME`` keeps its old meaning here — the
task workspace root — and never substitutes for ``KOS_STATE_HOME``.
"""
import sys, os, re, time, argparse, json, fcntl, glob, shutil
import importlib.util
from contextlib import contextmanager

# KOS-RECORDS-001: cached loader state for the board-tail records segment;
# None = not loaded yet, False = load failed (omit segment, never retry per
# run), otherwise the loaded kos-records module.
_RECORDS_MODULE = None

# KOS-TERMINAL-STATUS-VOCAB-UNIFY-001：终态词汇表改为从唯一权威源导入，
# 本文件不再内联硬编码一份（此前 _task_has_terminal_report 只认 DONE/PASS，
# cmd_show 又认 7 个，两者彼此 drift）。
#
# 本工具可能被单文件部署（沙箱测试只复制 kos-board.py；live tools/ 目录是
# scripts/kos/ 的整体镜像）。同级模块缺失时回退到与权威源同值的内嵌副本，
# 并向 stderr 告警——绝不静默收窄或放宽终态集合（那正是本包要消灭的 drift）。
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
try:
    from kos_terminal_status import TERMINAL_STATUSES
except ImportError:  # pragma: no cover - single-file deployment fallback
    import warnings
    warnings.warn(
        "kos_terminal_status.py not found next to kos-board.py — using the "
        "embedded fallback vocabulary (same values). Deploy the sibling "
        "module to avoid this warning.",
        RuntimeWarning, stacklevel=2)
    TERMINAL_STATUSES = (
        "CHANGES_REQUESTED", "WAITING_CI", "DONE", "PASS",
        "FAIL", "STOPPED", "BLOCKED", "PARTIAL",
    )

# KOS-BOARD-PENDING-TOOLIZE-001：待转达（已登记、派发块尚待 Human 转达/工人未 claim）。
PENDING_BADGE = "待转达"
# claim= 片段（备注列）：仅 cmd_claim 写入，是「真正开工」的唯一凭证。
CLAIM_RE = re.compile(r"claim=(\d{4}-\d{2}-\d{2} \d{2}:\d{2})")

@contextmanager
def board_lock(r, exclusive=False, timeout=None):
    # Lock the board inode for the entire read/modify/write transaction.
    # 读命令不得创建缺失的 BOARD.md（Quality r1 缺陷④）：共享锁仅对已存在的看板生效。
    p = board_path(r)
    if not exclusive and not os.path.exists(p):
        yield
        return
    with open(p, 'a+' if exclusive else 'r', encoding='utf-8') as board:
        mode = fcntl.LOCK_EX if exclusive else fcntl.LOCK_SH
        if timeout is None:
            fcntl.flock(board, mode)
        else:
            deadline = time.monotonic() + timeout
            while True:
                try:
                    fcntl.flock(board, mode | fcntl.LOCK_NB)
                    break
                except BlockingIOError:
                    remaining = deadline - time.monotonic()
                    if remaining <= 0:
                        raise TimeoutError('BOARD.md 锁未释放')
                    time.sleep(min(0.05, remaining))
        try:
            yield
        finally:
            fcntl.flock(board, fcntl.LOCK_UN)

# --- State home / task workspace roots (KOS-STATE-HOME-BOARD-001) -------------
#
# Two distinct roots live side by side in this tool:
#   * the STATE root (HOME below): where the board, roster, QUEUE.json,
#     PARALLEL_LIMIT.json, RECORDS.json and LESSONS.json live. This is what
#     KOS_STATE_HOME / KOS_WORK_DIR select.
#   * the TASK WORKSPACE root (_task_workspace_home() below): where per-task
#     directories live (<task>/reports/..., disposable build dirs). This keeps
#     the old KOS_HOME meaning and is deliberately NOT migrated by this task.
#
# The state-root resolution is delegated to the sibling kos_state_home module
# (authoritative copy in kos-agent-kit, merged as kit PR #95 / 4f6e268) so the
# keyboard repo and the kit cannot drift apart on the rules.
try:
    import kos_state_home  # noqa: E402  (sys.path already patched above)
except ImportError:  # pragma: no cover - single-file deployment fallback
    import warnings
    warnings.warn(
        "kos_state_home.py not found next to kos-board.py — KOS_STATE_HOME / "
        "KOS_WORK_DIR are ignored and the legacy KOS_HOME chain is used. "
        "Deploy the sibling module from scripts/kos/ to enable state-home "
        "resolution.",
        RuntimeWarning, stacklevel=2)
    kos_state_home = None

# Legacy default: the pre-migration state/workspace root. Kept verbatim so
# "no env var set" behaves exactly like today.
LEGACY_STATE_HOME = "~/.kos-work/Universe-Keyboard"


def _legacy_chain_home():
    """Today's chain, verbatim: KOS_HOME or the legacy default.

    Used when neither KOS_STATE_HOME nor KOS_WORK_DIR is set, so that the
    "no env var" behaviour stays byte-identical to today.
    """
    return os.environ.get("KOS_HOME") or os.path.expanduser(LEGACY_STATE_HOME)


def _task_workspace_home():
    """Task workspace root: KOS_HOME (old meaning) or the legacy default.

    Never affected by KOS_STATE_HOME / KOS_WORK_DIR: task directories are not
    part of the state-home migration, and KOS_HOME must never be used as a
    substitute for KOS_STATE_HOME. When the migration is under way (a state
    home is selected) task workspaces stay at the legacy default; with no env
    var set the task workspace is the state root itself, exactly as today.
    """
    explicit = os.environ.get("KOS_HOME")
    if explicit:
        return explicit
    if os.environ.get("KOS_STATE_HOME") or os.environ.get("KOS_WORK_DIR"):
        return os.path.expanduser(LEGACY_STATE_HOME)
    return HOME or os.path.expanduser(LEGACY_STATE_HOME)


def _resolve_state_home():
    """Resolve the state (board) root.

    Order matches the kit: KOS_STATE_HOME > KOS_WORK_DIR > legacy default.
    Env branches go through the shared resolver, which normalizes a state
    home to its board root and fails closed on a missing KOS_STATE_HOME
    directory. When neither env var is set we keep today's chain verbatim
    (KOS_HOME or the legacy default), without normalization.
    """
    if kos_state_home is None:
        return _legacy_chain_home()
    if os.environ.get("KOS_STATE_HOME") or os.environ.get("KOS_WORK_DIR"):
        return kos_state_home.resolve(verify_env_dir=True)
    return _legacy_chain_home()


# Fail closed: an unusable KOS_STATE_HOME must surface as an explicit error
# (nothing created, no silent fallback to the legacy root).
_STATE_HOME_ERROR = None
try:
    HOME = _resolve_state_home()
except FileNotFoundError as exc:
    HOME = None
    _STATE_HOME_ERROR = str(exc)

CLEAN_TMP_ROOT = '/tmp'
_TASK_ID_RE = re.compile(r'^[A-Z0-9]+(?:-[A-Z0-9]+)+$')


def _protected_cleanup_name(name):
    return (name in ('.rime-vendor-cache', '_archive') or name.startswith('evidence-')
            or bool(_TASK_ID_RE.fullmatch(name)))


def _cleanup_idle_task(task):
    """Remove only the finished task's disposable build directories."""
    if not _TASK_ID_RE.fullmatch(task):
        return

    def remove(path):
        try:
            if os.path.islink(path) or not os.path.isdir(path):
                return
            # A whitelisted directory can itself contain protected material.
            def fail_walk(error):
                raise error
            for root, dirs, files in os.walk(path, followlinks=False, onerror=fail_walk):
                if any(_protected_cleanup_name(name) or os.path.islink(os.path.join(root, name))
                       for name in dirs + files):
                    return
                if any(os.path.splitext(name)[1].lower() in
                       ('.md', '.swift', '.py', '.c', '.h', '.m', '.mm', '.cpp', '.hpp')
                       for name in files):
                    return
            shutil.rmtree(path)
        except Exception as exc:
            print('kos-board.py: cleanup warning: %s: %s' % (path, exc), file=sys.stderr)

    remove(os.path.join(CLEAN_TMP_ROOT, 'kos-dd-' + task))
    task_root = os.path.join(_task_workspace_home(), task)
    if os.path.islink(task_root) or not os.path.isdir(task_root):
        return
    def fail_walk(error):
        raise error
    for root, dirs, files in os.walk(task_root, followlinks=False, onerror=fail_walk):
        dirs[:] = [d for d in dirs if not _protected_cleanup_name(d)
                   and not os.path.islink(os.path.join(root, d))]
        if '.build' in dirs:
            remove(os.path.join(root, '.build'))
            dirs.remove('.build')


def _task_has_terminal_report(task_id):
    if not task_id:
        return False
    for f in __import__("glob").glob(os.path.join(_task_workspace_home(), task_id, "reports", "*.md")):
        try:
            head = open(f, encoding="utf-8").readline().strip().split()[:1]
            # KOS-TERMINAL-STATUS-VOCAB-UNIFY-001：此前只认 ("DONE", "PASS")，
            # 与 cmd_show 的 7 元组 drift——WAITING_CI 等终态报告不会释放
            # 队列占用，工人被永久显示为在途。
            if head and head[0] in TERMINAL_STATUSES:
                return True
        except Exception:
            pass
    return False


def _queue_owners():
    """O121：仅统计 QUEUE.json 中尚无 DONE/PASS 终态报告的真实队列占用，避免历史未销账项误锁成员。"""
    qpath = os.path.join(HOME, "QUEUE.json")
    owners = {}
    if not os.path.exists(qpath):
        return owners
    try:
        data = json.load(open(qpath, encoding="utf-8"))
        for item in data.get("items", []):
            if item.get("zone") == "queue":
                owner = (item.get("owner") or "").strip()
                tid = item.get("id", "")
                if owner and owner.lower() not in ("pm", "human", "jack"):
                    if not _task_has_terminal_report(tid):
                        owners[owner.lower()] = tid
    except Exception:
        pass
    return owners

# KOS-ROLE-VOCAB-ONE-SOURCE-001（r4）：别名表只从 kos_roles 导入，本文件不再
# 内联任何一份词表（守卫测试会拦截第二种词表）。单文件部署（沙箱只复制
# kos-board.py）时同级模块缺失：fail closed——置空别名表并告警，只认正名、
# 别名一律不匹配；宁可让人改用正名，也不再长出一份会与权威源 drift 的副本。
try:
    from kos_roles import ROLE_ALIASES  # noqa: E402  (sys.path 已在上方补齐)
except ImportError:  # pragma: no cover - single-file deployment fails closed
    import warnings
    warnings.warn(
        "kos_roles.py not found next to kos-board.py — alias resolution is "
        "disabled (canonical member roles only). Deploy the sibling module "
        "from scripts/kos/ to keep vocabulary resolution single-sourced.",
        RuntimeWarning,
        stacklevel=2,
    )
    ROLE_ALIASES = {}

def board_path(r): return os.path.join(r, "BOARD.md")

def load(r):
    p = board_path(r); rows = {}
    if os.path.exists(p):
        with open(p, encoding="utf-8") as fh:
            for l in fh:
                c = [x.strip() for x in l.strip().strip("|").split("|")]
                if len(c) >= 5 and c[0] not in ("名字", "---", "") and not c[0].startswith("-"):
                    rows[c[0]] = c
    return rows

def save(r, rows):
    out = ["# 岗位牌子（PM 登记挂「待转达」，worker claim 后翻「工作中」，收尾运行 kos-role-release.sh 改回「空闲」）",
           "| 名字 | 牌子 | 任务 | 更新时间 | 备注 |", "|---|---|---|---|---|"]
    for n in sorted(rows): out.append("| " + " | ".join(rows[n][:5]) + " |")
    with open(board_path(r), "w", encoding="utf-8") as fh:
        fh.write("\n".join(out) + "\n")

def save_claim(r, row):
    """Update one existing row under the board lock, preserving other content."""
    if any('|' in value or '\n' in value or '\r' in value for value in row):
        raise ValueError('看板字段不能包含表格分隔符或换行')
    path = board_path(r)
    with open(path, 'r+', encoding='utf-8') as board:
        lines = board.readlines()
        matches = [i for i, line in enumerate(lines)
                   if line.lstrip().startswith('|') and
                   line.strip().strip('|').split('|')[0].strip() == row[0]]
        if len(matches) > 1:
            raise ValueError('看板存在重复成员行: ' + row[0])
        if matches:
            existing = [value.strip() for value in lines[matches[0]].strip().strip('|').split('|')]
            replacement = '| ' + ' | '.join(row + existing[5:]) + ' |\n'
            lines[matches[0]] = replacement
        else:
            replacement = '| ' + ' | '.join(row) + ' |\n'
            if lines and not lines[-1].endswith('\n'):
                lines[-1] += '\n'
            lines.append(replacement)
        board.seek(0)
        board.write(''.join(lines))
        board.truncate()


def roster(r, roster_path=None):
    items = []
    with open(roster_path or os.path.join(r, "roles/ROSTER.md"), encoding="utf-8") as source:
        for l in source:
            m = re.match(r"\|\s*([A-Za-z]+)\s*\|\s*([^|]+?)\s*\|", l)
            if m and m.group(1) != "名字":
                items.append((m.group(1), m.group(2).strip()))
    return items

def names(r):
    return [n for n, _ in roster(r)]

def _parse_ts(ts_str):
    ts_str = (ts_str or "").strip()
    if not ts_str:
        return 0.0
    try:
        return time.mktime(time.strptime(ts_str, "%Y-%m-%d %H:%M"))
    except ValueError:
        return 0.0

# done= 片段（KOS-RELAY-UNIFY-TOOLS-001）：备注列机器可读「上次真实完成工作时刻」，
# 与 c[3]（牌子维护时刻 board_updated_at）拆分。缺片段/坏格式时回退 c[3]。
DONE_RE = re.compile(r"done=(\d{4}-\d{2}-\d{2} \d{2}:\d{2})")

def _extract_done(note):
    """取备注列既有 done= 片段的值字符串；无则 None。"""
    m = DONE_RE.search(note or "")
    return m.group(1) if m else None

def _has_claim(c):
    """该行备注列是否带 claim= 时间戳（即真正开工的凭证）。"""
    return bool(CLAIM_RE.search((c[4] if len(c) > 4 else "") or ""))

def _is_pending(c):
    """KOS-BOARD-PENDING-TOOLIZE-001 / KOS-BOARD-COMPAT-FIX-001：席位是否
    处于待转达（已登记未开工）。
    唯一来源：牌子字面值为「待转达」（新版 PM 登记所写）。牌子字面值
    「工作中」一律优先——无论有无 claim= 时间戳（旧版登记/旧版 claim 遗留
    行按工作中渲染并计入并行线，见模块头 KOS-BOARD-COMPAT-FIX-001）。"""
    badge = c[1] if len(c) > 1 else "空闲"
    return badge == PENDING_BADGE

def _is_running(c):
    """真正开工（KOS-BOARD-COMPAT-FIX-001）：牌子「工作中」即算，无论备注列
    有无 claim= 时间戳——优先级高于待转达启发式。"""
    return (c[1] if len(c) > 1 else "") == "工作中"

def _badge_display(c):
    """渲染用牌子：待转达席位统一显示「待转达」，其余原样。"""
    return PENDING_BADGE if _is_pending(c) else (c[1] if len(c) > 1 else "空闲")

def _parse_done(c):
    """解析一行的权威 last_done_at，返回 (ts, 显示值)。
    备注列 done= 片段存在且可解析 → 权威；缺失或坏格式 → 回退 c[3]（旧格式兼容）。"""
    raw = _extract_done(c[4] if len(c) > 4 else "")
    if raw:
        ts = _parse_ts(raw)
        if ts > 0.0:
            return ts, raw
    raw = (c[3] if len(c) > 3 else "") or ""
    return _parse_ts(raw), (raw if _parse_ts(raw) > 0.0 else "")

def _compose_note(text, done_raw, claim_raw=None):
    """组装备注列：正文（剥离既有 done=/claim= 片段）+ 重写片段。
    done_raw 为 None 时不携带 done=；claim_raw 仅 cmd_claim 写入（真正开工凭证），
    其余写路径（登记/预占/释放）一律剥离既有 claim= 片段——释放后的席位不再
    携带活动 claim，待转达登记也不算开工。"""
    body = CLAIM_RE.sub("", DONE_RE.sub("", text or "")).strip()
    out = body
    if done_raw:
        out = f"{out} done={done_raw}".strip()
    if claim_raw:
        out = f"{out} claim={claim_raw}".strip()
    return out

def _records_segment(name: str):
    """KOS-RECORDS-001: the tail segment ``战绩=完成N/一次通过P%/返修R``.

    None when there is nothing to show: no RECORDS.json, corrupt data, or
    no record for this member — the board line then simply omits the
    segment (same degrade-quietly precedent as _parallel_limit). A loaded
    kos-records module is cached so `show` reads the file only once.
    """
    global _RECORDS_MODULE
    if _RECORDS_MODULE is None:
        path = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                            "kos-records.py")
        try:
            spec = importlib.util.spec_from_file_location("_kos_records_board",
                                                          path)
            module = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(module)
            module.KOS_HOME = HOME
            module.DATA = os.path.join(HOME, "RECORDS.json")
            module.LOCK = os.path.join(HOME, "RECORDS.lock")
            _RECORDS_MODULE = module
        except Exception:  # noqa: BLE001 - display must never break the board
            _RECORDS_MODULE = False
    module = _RECORDS_MODULE
    if module is None or module is False:
        return None
    try:
        return module.segment(name)
    except Exception:  # noqa: BLE001 - corrupt/missing data omits the segment
        return None


_LESSONS_MODULE = None


def _lessons_segment(name):
    """Load kos-lessons.py sibling and return the lesson segment for *name*."""
    global _LESSONS_MODULE
    if _LESSONS_MODULE is None:
        path = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                            "kos-lessons.py")
        try:
            spec = importlib.util.spec_from_file_location("_kos_lessons_board",
                                                          path)
            module = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(module)
            module.KOS_HOME = HOME
            module.DATA = os.path.join(HOME, "LESSONS.json")
            module.LOCK = os.path.join(HOME, "LESSONS.lock")
            _LESSONS_MODULE = module
        except Exception:  # noqa: BLE001 - display must never break the board
            _LESSONS_MODULE = False
    module = _LESSONS_MODULE
    if module is None or module is False:
        return None
    try:
        return module.segment(name)
    except Exception:  # noqa: BLE001 - corrupt/missing data omits the segment
        return None


def cmd_lessons(r, seat=None):
    """kos-board.py lessons [--seat N]：列出席位教训。"""
    path = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                        "kos-lessons.py")
    try:
        spec = importlib.util.spec_from_file_location("_kos_lessons_cli", path)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        module.KOS_HOME = HOME
        module.DATA = os.path.join(HOME, "LESSONS.json")
        module.LOCK = os.path.join(HOME, "LESSONS.lock")
    except Exception as exc:  # noqa: BLE001
        print(f"ERROR: cannot load kos-lessons.py: {exc}", file=sys.stderr)
        return 1
    try:
        items = module.list_lessons(seat or "")
    except module.LessonsCorrupt as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1
    if not items:
        print("（无教训记录）")
        return 0
    for e in items:
        member = e.get("member", seat or "?")
        rec = e.get("recurrences", 0)
        suffix = f" ×{rec + 1}" if rec > 0 else ""
        print(f"{member}: {e.get('text', '')}{suffix}")
    return 0


def cmd_show(r):
    rows = load(r)
    for n in names(r):
        c = rows.get(n, [n, "空闲", "", "", ""])
        flag = ""
        if _is_running(c):
            rep = [f for f in __import__("glob").glob(os.path.join(_task_workspace_home(), c[2], "reports", "*.md"))
                   if os.path.getmtime(f) > _parse_ts(c[3])]
            cutoff = time.time() - 10
            done = []
            for f in rep:
                with open(f, encoding="utf-8") as report:
                    head = report.readline().strip().split()[:1]
                # KOS-TERMINAL-STATUS-VOCAB-UNIFY-001：改用权威词表
                # （此前此处内联 7 元组，缺 WAITING_CI）。
                if head and head[0] in TERMINAL_STATUSES:
                    if head[0] == "STOPPED" or os.path.getmtime(f) <= cutoff:
                        done.append((head[0] == "STOPPED", os.path.getmtime(f), f))
            if done:
                stopped, _, selected = max(done)
                if stopped:
                    flag = "  ⚠ 已暂停 STOPPED，确认旧会话已停再释：" + os.path.basename(selected)
                else:
                    flag = "  ⚠ 该任务已有终态报告，可能忘了交卸：" + os.path.basename(selected)
        seg = _records_segment(n) or ""
        seg += _lessons_segment(n) or ""
        print(f"{n:6} {_badge_display(c):4} {c[2]} {c[3]}{flag}{seg}")

_QUEUE_TOKEN_BOUNDARY = r'(?<![A-Za-z0-9._/\-]){}(?![A-Za-z0-9._/\-])'

def _queue_registered(token, queue_text):
    # 精确边界匹配（Quality r1 缺陷②）：token 必须作为独立片段出现在 QUEUE.json 文本中，
    # 避免 unrelated-foo.md-other 这类无关子串误命中真实报告文件名。
    if not token or not queue_text:
        return False
    return re.search(_QUEUE_TOKEN_BOUNDARY.format(re.escape(token)), queue_text) is not None

# KOS-BOARD-PARALLEL-LIMIT-SYNC-001：并行上限的唯一来源是 PARALLEL_LIMIT.json
# （PM 调的），不是代码里的常量。文件缺失或写坏时回落到 4——既不报错（看板
# 必须随时可读），也绝不把线数缩到 0/负数（那会让 PM 以为无位可派）。
DEFAULT_PARALLEL_LIMIT = 4
PARALLEL_LIMIT_FILE = 'PARALLEL_LIMIT.json'


def _parallel_limit():
    """读 <KOS_HOME>/PARALLEL_LIMIT.json 的 `limit`；任何异常一律回落默认值。"""
    try:
        with open(os.path.join(HOME, PARALLEL_LIMIT_FILE), encoding='utf-8') as fh:
            data = json.load(fh)
    except (OSError, ValueError):
        return DEFAULT_PARALLEL_LIMIT
    limit = data.get('limit') if isinstance(data, dict) else None
    # bool 是 int 的子类，先排除掉，免得 True 被当成 1 线
    if isinstance(limit, bool) or not isinstance(limit, int) or limit <= 0:
        return DEFAULT_PARALLEL_LIMIT
    return limit


def cmd_lines(r, argv):
    """O86：按 BOARD.md 实测出「当前 N 线并行状态」Markdown 块，供 PM 回复直接粘贴。"""
    parser = argparse.ArgumentParser(prog="kos-board.py lines")
    parser.add_argument("--target", type=int, default=None,
                        help="期望线位总数，覆盖 PARALLEL_LIMIT.json（默认读该文件的 limit，缺省 4）")
    parser.add_argument('--no-reports', action='store_true', help='不显示近期待核验报告')
    args = parser.parse_args(argv)
    target = args.target if args.target is not None else _parallel_limit()

    rows = load(r)
    busy = []  # 保持 BOARD.md 行序，即挂牌时间顺序；只计真正 claim 工作中的席位
    pending = []
    for n in names(r):
        c = rows.get(n, [n, "空闲", "", "", ""])
        if _is_running(c):
            busy.append((n, c[2], c[3], c[4]))
        elif _is_pending(c):
            pending.append((n, c[2]))

    if not busy:
        print("### 当前 0 线并行状态")
        print()
        print("当前无在跑线位。")
    else:
        print(f"### 当前 {len(busy)} 线并行状态")
        print()
        print("| 线 | 成员 | 任务 | 挂牌时间 |")
        print("|---|---|---|---|")
        for i, (n, task, ts, note) in enumerate(busy, 1):
            # 线表只显示业务备注；claim= 是机器可读开工凭证，不上屏。
            note_disp = CLAIM_RE.sub("", note or "").strip()
            task_cell = f"{task}（{note_disp}）" if note_disp else task
            print(f"| 线 {i} | {n} | {task_cell} | {ts} |")
    # 空槽与并行线同一占用口径：待转达席位已占用槽位（保留给其登记任务），
    # 但既不是并行线也不是空闲槽（KOS-BOARD-PENDING-TOOLIZE-001）。
    free = [n for n in names(r) if rows.get(n, [n, "空闲", "", "", ""])[1] == "空闲"]
    slots = max(0, target - len(busy) - len(pending))
    if len(busy) < target:
        print()
        print(f"空闲槽位 {slots} 个（目标 {target} 线）：{ '、'.join(free) if free else '无空闲成员' }。")
    if pending:
        pend_names = "、".join(n for n, _ in pending)
        print(f"另有 {len(pending)} 席待转达（已登记未开工，不计入并行线）：{pend_names}。")

    if not args.no_reports:
        # Queue references provide positive evidence of registration, not proof of review.
        try:
            with open(os.path.join(HOME, 'QUEUE.json'), encoding='utf-8') as queue:
                registered = queue.read()
        except FileNotFoundError:
            registered = ''
        recent = []
        for path in glob.glob(os.path.join(_task_workspace_home(), '*', 'reports', '*.md')):
            try:
                modified = os.path.getmtime(path)
                age = time.time() - modified
                # 0 <= age 排除未来时间（Quality r1 缺陷③）
                rel = os.path.relpath(path, _task_workspace_home())
                base = os.path.basename(path)
                if 0 <= age <= 86400 and not (_queue_registered(rel, registered) or _queue_registered(base, registered)):
                    recent.append((modified, path))
            except FileNotFoundError:
                continue
        if recent:
            print('\n近期未登记报告（待核验，最多显示 5 条）：')
            for _, path in sorted(recent, reverse=True)[:5]:
                print(f'- {os.path.relpath(path, _task_workspace_home())}')

def role_matches(raw_role, role):
    raw_role = raw_role.strip()
    target_kw = ROLE_ALIASES.get(raw_role.lower(), raw_role).lower()
    return target_kw == role.lower() or (raw_role.lower() not in ROLE_ALIASES and target_kw in role.lower())


def cmd_pick(r, argv):
    parser = argparse.ArgumentParser(prog="kos-board.py pick")
    parser.add_argument("--role", required=True, help="职责定位或别名（如 code/doc/preflight/quality/arch 或 architect/arch-review 旧别名）")
    parser.add_argument("--exclude", default="", help="逗号分隔排除名单，如 Nick,Alex")
    parser.add_argument("--all", action="store_true", help="同时显示其他职责定位的空闲成员供参考")
    parser.add_argument("--reserve", default="", help="选中后置为已预占并记录该任务号（KOS-BOARD-RESERVE-001）")
    parser.add_argument("--read-only", action="store_true",
                        help="严格只读推荐；不清理过期预占、不创建锁文件、不写看板")
    parser.add_argument("--ttl", type=float, default=600.0, help="已预占超时秒数，超时自动释放（默认 600）")
    args = parser.parse_args(argv)
    # Refuse before the "nobody free" exit. A full board used to return 1 and
    # never reach this check, so read-only + reserve looked like a normal miss.
    if args.read_only and args.reserve:
        print("pick --read-only 拒绝 --reserve：只读推荐不能预占或改写看板", file=sys.stderr)
        sys.exit(2)

    excludes = {x.strip().lower() for x in args.exclude.split(",") if x.strip()}
    excludes.add("jack")  # PM 不参与普通执行/预检派发
    raw_role = args.role.strip()
    target_role = ROLE_ALIASES.get(raw_role.lower(), raw_role)
    target_kw = target_role.lower()

    rows = load(r)
    # Read-only callers treat every reservation, including expired ones, as
    # occupied. They neither rewrite the board nor flip rows in memory.
    if not args.read_only:
        now = time.time()
        released = []
        for n, c in rows.items():
            if c[1] != "已预占":
                continue
            m_ttl = re.search(r"TTL ([0-9.]+)s", c[4] or "")
            ttl = float(m_ttl.group(1)) if m_ttl else args.ttl
            if now - _parse_ts(c[3]) > ttl:
                c[1] = "空闲"
                c[3] = time.strftime("%Y-%m-%d %H:%M")
                # TTL 自动释放不属于完成工作：保留既有 done= 片段，不刷新为 now
                c[4] = _compose_note("（预占超时自动释放）", _extract_done(c[4]))
                released.append(n)
        if released:
            save(r, rows)
    q_owners = _queue_owners()
    matched = []
    fallback = []
    excluded = []
    for n, role in roster(r):
        same_role = role_matches(raw_role, role)
        c = rows.get(n, [n, "空闲", "", "", ""])
        state, task = c[1], c[2]
        reasons = []
        if n.lower() in excludes:
            reasons.append('指定排除' if n.lower() != 'jack' else 'PM')
        if _is_running(c):
            reasons.append('在跑')
        elif _is_pending(c):
            reasons.append('待转达（已登记未开工，不计空闲）')
        if state == '已预占':
            reasons.append('已预占')
        if n.lower() in q_owners:
            reasons.append('QUEUE占用')
        if reasons:
            if same_role:
                excluded.append((n, reasons))
            continue
        # 排序键：权威 last_done_at（done= 片段，缺失回退 c[3]，缺失按 epoch）
        done_ts, done_raw = _parse_done(c)
        entry = (done_ts, n, role, task or "-", done_raw or "从未记录")
        if role_matches(raw_role, role):
            matched.append(entry)
        else:
            fallback.append(entry)

    matched.sort(key=lambda x: (x[0], x[1]))
    fallback.sort(key=lambda x: (x[0], x[1]))

    if matched:
        top = matched[0]
        print(f"PICK [{target_role}]: {top[1]}（{top[2]} | 上次：{top[4]} {top[3]}）")
        for idx, (_, n, role, task, ts) in enumerate(matched, 1):
            print(f"  {idx}. {n:6} [{role}]  上次={ts}  任务={task}")
    elif fallback:
        top = fallback[0]
        print(f"PICK(兜底，无空闲专职 '{target_role}'): {top[1]}（{top[2]} | 上次：{top[4]} {top[3]}）")
        for idx, (_, n, role, task, ts) in enumerate(fallback, 1):
            print(f"  {idx}. {n:6} [{role}]  上次={ts}  任务={task}")
    else:
        print("PICK: NONE（当前无可用空闲成员）")
        for n, reasons in excluded:
            print(f"排除 {n}: {'、'.join(reasons)}")
        sys.exit(1)

    for n, reasons in excluded:
        print(f"排除 {n}: {'、'.join(reasons)}")

    if args.reserve and top:
        reserve_name = top[1]
        prev_done = _extract_done(rows.get(reserve_name, ["", "", "", "", ""])[4])
        rows[reserve_name] = [reserve_name, "已预占", args.reserve,
                              time.strftime("%Y-%m-%d %H:%M"),
                              _compose_note(f"预占（TTL {args.ttl:g}s）", prev_done)]
        save(r, rows)
        print(f"RESERVE: {reserve_name} -> 已预占（任务 {args.reserve}，TTL {int(args.ttl)}s）")

    if args.all and matched and fallback:
        print("其他空闲成员（非该职责定位）：")
        for _, n, role, task, ts in fallback:
            print(f"  - {n:6} [{role}]  上次={ts}  任务={task}")

def cmd_claim(r, argv):
    """O117/O118：在排他锁下按职责原子领取一个空闲成员牌并标为工作中（默认防同任务重复领牌）。
    KOS-BOARD-PENDING-TOOLIZE-001：claim 是唯一把「待转达」翻成「工作中」的入口，
    成功时在备注列写入 claim= 时间戳（真正开工凭证）；对本任务已登记待转达的成员，
    其本人 claim（--name/--resume）即翻牌，其他成员不得顶领。
    O120：--wait <秒> 全忙时轮询等待，每 --interval 秒重新加排他锁尝试（等待期间释放锁，
    防抢牌与同任务防重语义不变）；--wait 0（默认）保持立即失败行为。
    成功输出 CLAIMED: <名字>（exit 0）；超时输出到 stderr 并 exit 1。
    注意：claim 自持锁，入口不得再用外层排他锁包住整个进程（否则 --wait 期间死锁）。"""
    parser = argparse.ArgumentParser(prog="kos-board.py claim")
    parser.add_argument("--role", required=True, help="职责定位或别名")
    parser.add_argument("--task", required=True, help="任务 ID")
    parser.add_argument("--exclude", default="", help="逗号分隔排除名单")
    selected = parser.add_mutually_exclusive_group()
    selected.add_argument("--name", help="定向领取指定成员")
    selected.add_argument("--resume", help="恢复指定成员对此任务的挂牌")
    parser.add_argument("--allow-multi", action="store_true", help="允许同一任务由多名成员同时领牌")
    parser.add_argument("--wait", type=float, default=0.0,
                        help="部门全忙时最长等待秒数（0=不等待，立即失败；O120）")
    parser.add_argument("--interval", type=float, default=5.0,
                        help="--wait 轮询间隔秒数（默认 5）")
    args = parser.parse_args(argv)
    if not args.task or args.task != args.task.strip() or any(ch in args.task for ch in '|\r\n'):
        parser.error('任务 ID 不能为空，且不能包含首尾空白、表格分隔符或换行')

    raw_role = args.role.strip()
    target_role = ROLE_ALIASES.get(raw_role.lower(), raw_role)
    target_kw = target_role.lower()
    exclude_set = {x.strip().lower() for x in args.exclude.split(",") if x.strip()}
    exclude_set.add("jack")

    def _attempt():
        rows = load(r)
        requested = args.name or args.resume
        if requested:
            roles = dict(roster(r))
            if requested not in roles or requested.lower() in exclude_set:
                sys.exit(f"UNKNOWN_OR_EXCLUDED:{requested}")
            c = rows.get(requested, [requested, "空闲", "", "", ""])
            # KOS-BOARD-PENDING-TOOLIZE-001：待转达席位保留给其登记任务——
            # 该成员对同一任务 claim（--name/--resume）即翻牌开工；别的任务不得抢领。
            same = _is_running(c) and c[2] == args.task
            pending_same = _is_pending(c) and c[2] == args.task
            if (c[1] in ("工作中", "已预占", PENDING_BADGE) or requested.lower() in _queue_owners()) \
                    and not ((args.resume and same) or pending_same):
                queue_task = _queue_owners().get(requested.lower())
                sys.exit(f"BUSY:{requested}（当前状态 {_badge_display(c)}，占用任务 {c[2] or '无'}"
                         + (f"；QUEUE 占用任务 {queue_task}" if queue_task else "") + "）")
        if not args.allow_multi:
            pend_assigned = [n for n, c in rows.items()
                             if len(c) > 2 and _is_pending(c) and c[2] == args.task and n != requested]
            if pend_assigned:
                print(
                    f"CLAIM: PENDING（任务 {args.task} 已登记待转达给 {', '.join(pend_assigned)}；"
                    "应由该成员对任务 claim 开工，或加 --allow-multi）",
                    file=sys.stderr,
                )
                sys.exit(1)
            already = [n for n, c in rows.items() if len(c) > 2 and _is_running(c) and c[2] == args.task and not (args.resume and n == args.resume)]
            if already:
                print(
                    f"CLAIM: ALREADY_ACTIVE（任务 {args.task} 已由 {', '.join(already)} 领牌工作中；"
                    "若为子代理请沿用父会话员工身份，勿重复领牌；确需多人并行请加 --allow-multi）",
                    file=sys.stderr,
                )
                sys.exit(1)
        if requested:
            prev_done = _extract_done(c[4] if len(c) > 4 else "")
            ts = time.strftime("%Y-%m-%d %H:%M")
            rows[requested] = [requested, "工作中", args.task, ts, _compose_note("", prev_done, claim_raw=ts)]
            save_claim(r, rows[requested])
            return requested, roles[requested]
        q_owners = _queue_owners()
        matched = []
        unavailable = []
        for n, role in roster(r):
            if n.lower() in exclude_set:
                continue
            c = rows.get(n, [n, "空闲", "", "", ""])
            state = c[1] if len(c) > 1 else "空闲"
            if state in ("工作中", "已预占", PENDING_BADGE) or n.lower() in q_owners:
                if role_matches(raw_role, role):
                    detail = f"{n}（{_badge_display(c)}，任务 {c[2] or '无'}"
                    if n.lower() in q_owners:
                        detail += f"；QUEUE 任务 {q_owners[n.lower()]}"
                    unavailable.append(detail + '）')
                continue
            done_ts, _ = _parse_done(c)
            if role_matches(raw_role, role):
                matched.append((done_ts, n, role, c))
        matched.sort(key=lambda x: (x[0], x[1]))
        if not matched:
            return None, unavailable
        _, chosen, chosen_role, prev_row = matched[0]
        ts = time.strftime("%Y-%m-%d %H:%M")
        prev_done = _extract_done(prev_row[4] if len(prev_row) > 4 else "")
        rows[chosen] = [chosen, "工作中", args.task, ts, _compose_note("", prev_done, claim_raw=ts)]
        save_claim(r, rows[chosen])
        return chosen, chosen_role

    deadline = time.time() + max(0.0, args.wait)
    while True:
        try:
            with board_lock(r, exclusive=True, timeout=1.0):
                hit = _attempt()
        except TimeoutError:
            print('CLAIM: LOCK_TIMEOUT（BOARD.md 锁未释放，等待超时）', file=sys.stderr)
            sys.exit(3)
        except ValueError as exc:
            print(f'CLAIM: INVALID（{exc}）', file=sys.stderr)
            sys.exit(2)
        if hit[0] is not None:
            print(f"CLAIMED: {hit[0]}（{hit[1]} | 任务 {args.task}）")
            return
        details = '；'.join(hit[1]) or '无符合条件的成员'
        if args.wait <= 0 or time.time() >= deadline:
            if args.wait > 0:
                print(f"CLAIM: NONE（{target_role} 当前无可用空闲成员：{details}；--wait {args.wait:g}s 已超时）",
                      file=sys.stderr)
            else:
                print(f"CLAIM: NONE（{target_role} 当前无可用空闲成员：{details}）", file=sys.stderr)
            sys.exit(1)
        time.sleep(min(max(0.05, args.interval), max(0.05, deadline - time.time())))

def main():
    a = sys.argv[1:]
    # --help 不依赖也不打开任何锁文件/看板（Quality r1 缺陷④）。
    if not a or any(x in ('-h', '--help') for x in a):
        print(__doc__)
        print("usage: kos-board.py {show|lines [--target N] [--no-reports]|pick --role <role>|claim --role <role> --task <TASK-ID>|set [ROLES_DIR] <name> busy|idle <TASK-ID> [note] [--keep-done] [--force]}")
        return
    # Fail closed: an unusable state home must not fall back to the legacy root.
    if _STATE_HOME_ERROR:
        print(f"kos-board.py: error: {_STATE_HOME_ERROR}", file=sys.stderr)
        sys.exit(2)
    r = os.path.join(HOME, "KOS-ROLES-001")
    if a and a[0] == "show":
        cmd_show(r)
        return
    if a and a[0] == "lines":
        cmd_lines(r, a[1:])
        return
    if a and a[0] == "pick":
        cmd_pick(r, a[1:])
        return
    if a and a[0] == "claim":
        cmd_claim(r, a[1:])
        return
    if a and a[0] == "lessons":
        # 可选：--seat <name> 过滤席位
        seat = None
        if "--seat" in a:
            idx = a.index("--seat")
            if idx + 1 < len(a):
                seat = a[idx + 1]
        cmd_lessons(r, seat)
        return
    # --keep-done（KOS-RELAY-UNIFY-TOOLS-001）：PM 手动释放/清理挂牌时保留既有 done= 片段不刷新
    keep_done = "--keep-done" in a
    force = "--force" in a
    a = [x for x in a if x not in ("--keep-done", "--force")]
    if len(a) >= 4 and a[0] == 'set' and a[2] in ('busy', 'idle'):
        a.insert(1, r)
    if len(a) < 5:
        print("usage: kos-board.py {show|pick --role <role>|claim --role <role> --task <TASK-ID>|set [ROLES_DIR] <name> busy|idle <TASK-ID> [note] [--keep-done] [--force]}", file=sys.stderr)
        sys.exit(2)
    _, r_arg, name, mode, task = a[:5]; status = a[5] if len(a) > 5 else ""
    if mode not in ('busy', 'idle'):
        # 非法 mode 显式报错（Quality r1 缺陷①）：不得把未知值当 idle 落盘
        print(f"kos-board.py: error: invalid mode '{mode}'（只接受 busy|idle）", file=sys.stderr)
        sys.exit(2)
    rows = load(r_arg); ts = time.strftime("%Y-%m-%d %H:%M")
    existing = rows.get(name, [name, "空闲", "", "", ""])
    # KOS-BOARD-PENDING-TOOLIZE-001：待转达席位与工作中席位一样受防抢牌守卫保护。
    if mode == "busy" and not force and len(existing) > 2 and existing[1] in ("工作中", PENDING_BADGE) and existing[2] != task:
        print(f"kos-board.py: error: {name} 当前牌子未释放（{_badge_display(existing)}，任务 {existing[2]}，更新时间 {existing[3]}），拒绝抢牌覆盖；请改用空闲成员或 `claim`，确需覆盖请加 --force。", file=sys.stderr)
        sys.exit(1)
    prev_done = _extract_done(existing[4] if len(existing) > 4 else "")
    if mode == "idle" and not keep_done:
        # 正常收尾（kos-role-release.sh / kos_handoff.py final）：此刻真实完工 → 刷新 done=now
        new_done = ts
    else:
        # busy 登记 / --keep-done 手动释放：保留既有片段（无则不携带）
        new_done = prev_done
    # KOS-BOARD-PENDING-TOOLIZE-001：busy = PM 登记派发 → 「待转达」（不计入并行线）；
    # 仅 worker 会话实际 claim 才翻「工作中」。登记剥离既有 claim= 片段（未开工）。
    badge = PENDING_BADGE if mode == "busy" else "空闲"
    rows[name] = [name, badge, task, ts, _compose_note(status, new_done)]
    save(r_arg, rows)
    if (mode == 'idle' and existing[1] == '工作中' and existing[2] == task and not any(
        n != name and len(c) > 2 and c[1] == '工作中' and c[2] == task
        for n, c in rows.items()
    )):
        try:
            _cleanup_idle_task(task)
        except Exception as exc:
            print('kos-board.py: cleanup warning: %s' % exc, file=sys.stderr)

if __name__ == '__main__':
    args = sys.argv[1:]
    # --help 必须在开锁前处理（Quality r1 缺陷④）：缺失默认目录时也能输出 usage。
    if not args or any(x in ('-h', '--help') for x in args):
        main()
        sys.exit(0)
    # Fail closed: an unusable state home must not fall back to the legacy
    # root, and must not create anything on disk.
    if _STATE_HOME_ERROR:
        print(f"kos-board.py: error: {_STATE_HOME_ERROR}", file=sys.stderr)
        sys.exit(2)
    default_roles = os.path.join(HOME, 'KOS-ROLES-001')
    a_probe = [x for x in args if x not in ('--keep-done', '--force')]
    if a_probe and a_probe[0] == 'set':
        # 与 main() 的目录解析完全一致，保证锁路径 == 写入路径（Quality r1 缺陷①）；
        # 语法/mode 非法时不开锁、不写任何文件，直接报错。
        if len(a_probe) >= 4 and a_probe[2] in ('busy', 'idle'):
            roles_dir = default_roles
        elif len(a_probe) >= 5 and a_probe[3] in ('busy', 'idle'):
            roles_dir = a_probe[1]
        else:
            print("usage: kos-board.py set [ROLES_DIR] <name> busy|idle <TASK-ID> [note] [--keep-done] [--force]", file=sys.stderr)
            print("kos-board.py: error: set 需要 busy|idle 模式", file=sys.stderr)
            sys.exit(2)
    else:
        roles_dir = default_roles
    # Strict read-only pick does not create/acquire a lock file.
    if a_probe and a_probe[0] == 'pick' and '--read-only' in a_probe:
        main()
        sys.exit(0)
    # set/pick mutate rows, so their whole transaction needs an exclusive lock.
    # O120: claim 自持锁（--wait 轮询须在重试间释放锁），入口完全不加锁
    #（外层即便共享锁也会与内部排他锁同进程自死锁）。
    if args and args[0] == 'claim':
        main()
    elif args and args[0] == 'pick' and '--read-only' in args:
        main()
    else:
        with board_lock(roles_dir, exclusive=bool(args and args[0] in ('set', 'pick'))):
            main()
