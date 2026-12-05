#!/usr/bin/env python3
"""kos-q: the unfinished-work register (KOS O54). Plain Python, any AI/PM can run it.

Data   QUEUE.json      one short record per work line (state only, no history)
Log    QUEUE-LOG.md    append-only history; not read by default
View   PRIORITY.md     generated, do not hand-edit

  digest                          ~10 lines: read at the start of a PM turn
  init                            create QUEUE.json here (the only way a missing queue is created)
  add ID --title T [--zone Z] [--rank N] [--next X] [--owner O] [--hold H]
  set ID [--state S] [--next X] [--owner O] [--hold H] [--zone Z] [--title T] [-m NOTE]
  rank ID N                       move ID to position N in the queue
  inbox "TEXT"                    capture now, sort later
  done ID [-m NOTE]
  gate ID_OR_DIR [--why REASON]   exit 0 = may dispatch; 2 = not registered; 3 = jumps the queue
  show ID | list [ZONE] | render
  audit [--json] [--main-checkout REPO]   read-only completion audit with evidence
  retire ID --reason TEXT [--evidence TEXT] [--apply] [--force --why TEXT]
                                  move one record to done, append a tombstone
Zones: queue (can move now) / human (waiting on Human or outside) / parked / inbox / done
ID is also a task-directory prefix: record T9-PINYIN-CYCLE covers T9-PINYIN-CYCLE-009.
"""
import argparse, hashlib, json, os, re, subprocess, sys, time

def queue_root():
    explicit = os.environ.get('KOS_QUEUE_ROOT')
    if explicit:
        return explicit
    home = os.environ.get('KOS_HOME', os.path.expanduser('~/.kos-work'))
    return os.path.join(home, os.environ.get('KOS_PROJECT', 'Universe-Keyboard'))

ROOT = queue_root()
DATA, LOG, VIEW = (os.path.join(ROOT, n) for n in ('QUEUE.json', 'QUEUE-LOG.md', 'PRIORITY.md'))

# 第二份副本（~/.kos-work/Universe-Keyboard/tools/kos-q.py）解析根目录的规则不同，
# 旧行为会在错误目录静默建出空表、从此两份历史分家。失败时点名，让人立刻发现。
LEGACY_HINT = '此脚本必须从仓库内 scripts/kos/kos-q.py 运行；tools/ 下的旧副本已退役。'


def require_queue(cmd):
    """fail-closed：QUEUE.json 不存在时（init 除外）拒绝运行，绝不落一份空表。

    KOS-QUEUE-ROOT-FAILCLOSED-001：以前 save() 会 makedirs 出解析到的根目录，
    于是 KOS_HOME 一错就悄悄分叉。现在缺文件一律退出 2，并打印完整诊断。
    """
    if cmd == 'init' or os.path.exists(DATA):
        return
    env = os.environ
    die('\n'.join([
        f'找不到队列文件：{os.path.abspath(DATA)}',
        f'  KOS_QUEUE_ROOT={env.get("KOS_QUEUE_ROOT", "(未设)")}',
        f'  KOS_HOME={env.get("KOS_HOME", "(未设，默认 ~/.kos-work)")}',
        f'  KOS_PROJECT={env.get("KOS_PROJECT", "(未设，默认 Universe-Keyboard)")}',
        '修法：export KOS_QUEUE_ROOT=<正确的数据目录>，'
        '或显式初始化 python3 -I -B scripts/kos/kos-q.py init',
        LEGACY_HINT,
    ]), 2)
ZONES = ['queue', 'human', 'parked', 'inbox', 'done']
LIMITS = {'title': 60, 'state': 60, 'next': 80, 'owner': 20, 'hold': 60}
IDLE_DAYS = 2
TODAY = time.strftime('%Y-%m-%d')


def load():
    if not os.path.exists(DATA):
        return {'focus': '', 'items': []}
    with open(DATA, encoding='utf-8') as f:
        return json.load(f)


def save(db, note):
    os.makedirs(os.path.dirname(DATA), exist_ok=True)
    tmp = DATA + '.tmp'
    with open(tmp, 'w', encoding='utf-8') as f:
        json.dump(db, f, ensure_ascii=False, indent=1)
    os.replace(tmp, DATA)
    with open(LOG, 'a', encoding='utf-8') as f:
        f.write(f'- {time.strftime("%Y-%m-%d %H:%M")} {note}\n')
    render(db)


def die(msg, code=1):
    print(msg, file=sys.stderr)
    sys.exit(code)


def find(db, key, required=True):
    key = os.path.basename(key.rstrip('/'))
    hits = [r for r in db['items'] if key == r['id'] or key.startswith(r['id'] + '-')]
    if hits:
        return max(hits, key=lambda r: len(r['id']))
    if required:
        die(f'未登记：{key}。先运行 kos-q.py add {key} --title "…"', 2)
    return None


def queue(db):
    return sorted((r for r in db['items'] if r['zone'] == 'queue'), key=lambda r: r['rank'])


def renumber(db):
    for i, r in enumerate(queue(db), 1):
        r['rank'] = i


def apply(r, a):
    for k in ('title', 'state', 'next', 'owner', 'hold'):
        v = getattr(a, k, None)
        if v is None:
            continue
        if len(v) > LIMITS[k]:
            die(f'{k} 超过 {LIMITS[k]} 字（现 {len(v)}）。只写当前状态；过程用 -m 记进日志。')
        r[k] = v
    r['touched'] = TODAY


def line(r):
    hold = f'｜挡:{r["hold"]}' if r.get('hold') else ''
    return f'{r["id"]}｜{r.get("state", "")}｜下一步:{r.get("next", "")}｜{r.get("owner", "")}{hold}｜{r["touched"][5:]}'


def days(d):
    return int((time.mktime(time.strptime(TODAY, '%Y-%m-%d')) - time.mktime(time.strptime(d, '%Y-%m-%d'))) / 86400)


def active_dirs(since_days=3):
    out, now = [], time.time()
    for d in sorted(os.listdir(ROOT)):
        p = os.path.join(ROOT, d, 'reports')
        if not re.match(r'^[A-Z0-9][A-Z0-9-]+$', d) or not os.path.isdir(p):
            continue
        ms = [os.path.getmtime(os.path.join(p, f)) for f in os.listdir(p)
              if not f.startswith(('.', 'next-block', 'block-', 'params-', 'human-authorization'))]
        if ms and now - max(ms) < since_days * 86400:
            out.append((d, max(ms)))
    return out


def alerts(db):
    out, q = [], queue(db)
    free = [r for r in q if not r.get('hold')]
    if free:
        top = free[0]
        later = [r for r in free[1:] if r['touched'] > top['touched']]
        if days(top['touched']) >= IDLE_DAYS and later:
            out.append(f'队首 {top["id"]} 已 {days(top["touched"])} 天没动，而 {later[0]["id"]} 在推进')
    unreg = []
    for d, m in active_dirs():
        r = find(db, d, required=False)
        if not r:
            unreg.append(d)
        elif time.strftime('%Y-%m-%d', time.localtime(m)) > r['touched']:
            out.append(f'{d} 有新报告，{r["id"]} 的状态没更新')
    if unreg:
        out.append(f'未登记的活动目录 {len(unreg)} 个：' + '、'.join(unreg[:4]) + ('…' if len(unreg) > 4 else ''))
    n = [r for r in db['items'] if r['zone'] == 'inbox']
    if n:
        old = max(days(r['touched']) for r in n)
        out.append(f'收件箱 {len(n)} 条未排（最久 {old} 天）：kos-q.py list inbox')
    return out


TERMINAL_SUCCESS = ('DONE', 'PASS')
# A closure station is what turns "this station finished" into "the whole task
# finished". Only these report-name prefixes count (case-insensitive).
CLOSURE_PREFIXES = ('publish', 'merge', 'land', 'release', 'close', 'closure', 'final')
AUDIT_ZONES = ('queue', 'human', 'parked')


def _terminal_status_module():
    """Load the sibling terminal-status parser without import side effects."""
    import importlib.util
    path = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'kos_terminal_status.py')
    try:
        spec = importlib.util.spec_from_file_location('_kos_terminal_status', path)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        return module
    except Exception:
        return None


def first_line_status(path):
    """Terminal status word of a report's first line, or None when non-terminal."""
    try:
        with open(path, encoding='utf-8') as f:
            first = f.readline().strip()
    except OSError:
        return None
    module = _terminal_status_module()
    if module is not None:
        # The second value is the legacy-suffix flag, not an acceptance flag:
        # a bare `DONE` returns (DONE, False). A non-None status is terminal.
        status, _legacy = module.is_terminal_first_line(first)
        return status
    token = first.split()[0] if first else ''
    return token if token in TERMINAL_SUCCESS + (
        'FAIL', 'STOPPED', 'BLOCKED', 'PARTIAL', 'CHANGES_REQUESTED', 'WAITING_CI') else None


def task_dirs(item_id):
    """Directory names under the KOS root covered by an item id prefix."""
    out = []
    try:
        names = sorted(os.listdir(ROOT))
    except OSError:
        return out
    for name in names:
        if not os.path.isdir(os.path.join(ROOT, name)):
            continue
        if name == item_id or name.startswith(item_id + '-'):
            out.append(name)
    return out


def live_worktree_paths(main_checkout):
    """Paths reported by `git worktree list` in the main checkout (read-only)."""
    if not main_checkout:
        return set()
    try:
        proc = subprocess.run(['git', '-C', main_checkout, 'worktree', 'list', '--porcelain'],
                              capture_output=True, text=True, timeout=15)
    except (OSError, subprocess.SubprocessError):
        return set()
    if proc.returncode != 0:
        return set()
    return {os.path.realpath(line.split(' ', 1)[1])
            for line in proc.stdout.splitlines() if line.startswith('worktree ')}


def is_closure_report(filename):
    """True when a report belongs to a closing station (publish/merge/...)."""
    stem = os.path.splitext(filename)[0].lower()
    return stem.startswith(CLOSURE_PREFIXES)


def board_busy_lines():
    path = os.path.join(ROOT, 'KOS-ROLES-001', 'BOARD.md')
    try:
        with open(path, encoding='utf-8') as f:
            return [line for line in f if '工作中' in line]
    except OSError:
        return []


def audit_item(record, worktrees, busy_lines):
    """Classify one queue record and collect per-item evidence (read-only)."""
    item_id = record['id']
    dirs = task_dirs(item_id)
    reports, statuses, unreadable, non_terminal = [], [], False, False
    for name in dirs:
        reports_dir = os.path.join(ROOT, name, 'reports')
        if not os.path.isdir(reports_dir):
            continue
        for filename in sorted(os.listdir(reports_dir)):
            if not filename.endswith('.md') or filename.startswith('.'):
                continue
            # Authorization receipts and dispatch artifacts are not work
            # reports; their first line is prose and would force every task
            # to in-progress. Same exclusion as active_dirs().
            if filename.startswith(('authorization-', 'human-authorization',
                                    'next-block', 'block-', 'params-')):
                continue
            path = os.path.join(reports_dir, filename)
            status = first_line_status(path)
            if status is None:
                # An unreadable file and a readable non-terminal line are both
                # "not proof of completion", but only the former is uncertain.
                try:
                    with open(path, 'rb') as f:
                        f.read(1)
                except OSError:
                    unreadable = True
                else:
                    non_terminal = True
            else:
                statuses.append(status)
            try:
                with open(path, 'rb') as f:
                    digest = hashlib.sha256(f.read()).hexdigest()[:12]
            except OSError:
                digest = '?'
            reports.append({'task': name, 'file': filename, 'status': status or 'NON-TERMINAL',
                            'sha256_12': digest})

    worktree_dirs = [name for name in dirs
                     if os.path.isdir(os.path.join(ROOT, name, 'worktree'))
                     or os.path.realpath(os.path.join(ROOT, name, 'worktree')) in worktrees]
    busy = any(any(name in line for name in dirs) or item_id in line for line in busy_lines)

    all_success = bool(statuses) and all(s in TERMINAL_SUCCESS for s in statuses)
    closure = any(is_closure_report(x['file']) for x in reports)
    if worktree_dirs or busy or non_terminal or (statuses and not all_success):
        # Any non-success terminal (FAIL/STOPPED/BLOCKED/...) keeps the task
        # in progress; a single station saying DONE is not the whole task.
        classification = 'in-progress'
    elif not dirs or unreadable or not reports:
        classification = 'uncertain'
    elif all_success and closure:
        classification = 'complete'
    elif all_success:
        classification = 'single-station'
    else:
        classification = 'uncertain'
    return {
        'id': item_id, 'zone': record['zone'], 'classification': classification,
        'evidence': {'task_dirs': dirs, 'reports': reports,
                     'live_worktree': worktree_dirs, 'board_busy': busy,
                     'closure_station': closure},
    }


def audit(db, main_checkout=None):
    worktrees = live_worktree_paths(main_checkout)
    busy_lines = board_busy_lines()
    rows = [audit_item(r, worktrees, busy_lines) for r in db['items']
            if r['zone'] in AUDIT_ZONES]
    return rows


def print_audit(rows, as_json):
    classes = ('complete', 'single-station', 'in-progress', 'uncertain')
    if as_json:
        print(json.dumps({'items': rows,
                          'summary': {c: sum(1 for r in rows if r['classification'] == c)
                                      for c in classes}},
                         ensure_ascii=False, indent=1))
        return
    for row in rows:
        ev = row['evidence']
        reports = ','.join(f'{r["file"]}:{r["status"]}:{r["sha256_12"]}' for r in ev['reports']) or '-'
        print(f'{row["id"]} [{row["zone"]}] {row["classification"]} '
              f'dirs={",".join(ev["task_dirs"]) or "-"} reports={reports} '
              f'worktree={"yes" if ev["live_worktree"] else "no"} '
              f'board={"busy" if ev["board_busy"] else "idle"}')
    counts = {c: sum(1 for r in rows if r['classification'] == c) for c in classes}
    print('summary: ' + ' '.join(f'{c}={counts[c]}' for c in classes))


def digest(db):
    print(f'聚焦规则：{db.get("focus") or "未设"}')
    for r in queue(db)[:3]:
        print(f'{r["rank"]}. {line(r)}')
    rest = len(queue(db)) - 3
    if rest > 0:
        print(f'   …队列还有 {rest} 项（kos-q.py list queue）')
    h = [r for r in db['items'] if r['zone'] == 'human']
    if h:
        print('等 Human：' + '；'.join(f'{r["id"]}({r.get("next", "")})' for r in h[:4]) + (f' 等 {len(h)} 项' if len(h) > 4 else ''))
    board = os.path.join(ROOT, 'tools', 'kos-board.sh')
    if os.path.exists(board):
        try:
            b = subprocess.run(['bash', board], capture_output=True, text=True, timeout=10).stdout
            busy = [' '.join(x.split()[:3]) for x in b.splitlines() if '工作中' in x]
            print('在工作的角色：' + ('；'.join(busy) if busy else '无'))
        except Exception:
            pass
    for a in alerts(db):
        print('! ' + a)
    sug = os.path.join(ROOT, 'tools', 'kos-suggest.py')
    if os.path.exists(sug):
        try:
            print(subprocess.run([sys.executable, sug, 'digest'], capture_output=True, text=True, timeout=10).stdout, end='')
        except Exception:
            pass


def render(db):
    L = ['# PRIORITY（由 scripts/kos/kos-q.py 生成，不要手改；历史在 QUEUE-LOG.md，旧表在 PRIORITY-legacy-20261114.md）',
         f'生成：{time.strftime("%Y-%m-%d %H:%M")}　聚焦规则：{db.get("focus") or "未设"}', '',
         '排序键：Human 明令 ＞ 上线关键路径 ＞ 阻塞别的任务 ＞ 上线前必修 ＞ KOS 工具流程 ＞ 上线后。',
         '用法：`python3 -I -B scripts/kos/kos-q.py digest`（回合开头）；改动只经 add/set/rank/inbox/done。', '']
    names = {'queue': '可动队列（按序）', 'human': '等 Human / 等外部', 'parked': '搁置 / 上线后', 'inbox': '收件箱（未排）'}
    for z in ZONES[:4]:
        rows = queue(db) if z == 'queue' else [r for r in db['items'] if r['zone'] == z]
        L.append(f'## {names[z]}')
        for r in rows:
            L.append(f'- {str(r["rank"]) + ". " if z == "queue" else ""}**{r["id"]}** {r.get("title", "")}｜{line(r).split("｜", 1)[1]}')
        L.append('')
    # KOS-TODO-MAINT-001: the current view never repeats done-zone items.
    # Their history lives in QUEUE-LOG.md, which is append-only.
    with open(VIEW, 'w', encoding='utf-8') as f:
        f.write('\n'.join(L) + '\n')


AUDIT_RULES = """Classification rules (read-only):
  in-progress    : live worktree, busy badge, or any report line not DONE/PASS
  single-station : every report is DONE/PASS but none is a closing station
                   (report name starts with publish/merge/land/release/close/
                   closure/final) — a station finishing is not the task finishing
  complete       : every report DONE/PASS and at least one closing-station report
  uncertain      : no task directory, no readable report, or unclassifiable evidence
Evidence lists task directory, report file/status/sha256 prefix, worktree and badge.

retire only accepts `complete`. in-progress, single-station and uncertain all
exit 3 and write nothing. There is no --force/--why override: an exceptional
retirement is a Human decision and needs a separately authorized packet."""


def retire(db, a):
    """Move one record to `done` and append an immutable tombstone (dry-run default)."""
    r = find(db, a.id)
    row = audit_item(r, live_worktree_paths(getattr(a, 'main_checkout', None)),
                     board_busy_lines())
    classification = row['classification']
    evidence = a.evidence or ''
    if classification != 'complete':
        print(f'拒绝退役 {r["id"]}：分类 {classification}；仅 complete 可退役。'
              ' 例外退役属 Human 决策，需另开授权包。', file=sys.stderr)
        print(json.dumps(row, ensure_ascii=False, indent=1), file=sys.stderr)
        return 3
    tombstone = (
        f'retire {r["id"]}: reason={a.reason}; '
        f'evidence={evidence or "(none provided)"}; '
        f'from zone={r["zone"]} rank={r["rank"]} owner={r.get("owner", "") or "-"} '
        f'title={r.get("title", "")} next={r.get("next", "") or "-"}'
    )
    if not a.apply:
        print(f'dry-run: would move {r["id"]} from {r["zone"]} to done '
              f'(classification={classification})')
        print(f'dry-run tombstone: {tombstone}')
        return 0
    r['zone'] = 'done'
    r['touched'] = TODAY
    renumber(db)
    save(db, tombstone)  # one append-only QUEUE-LOG line, then PRIORITY.md is regenerated
    print(f'retired {r["id"]}: zone=done (record preserved; tombstone in QUEUE-LOG.md)')
    return 0


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    s = p.add_subparsers(dest='cmd', required=True)
    s.add_parser('digest'); s.add_parser('render'); s.add_parser('init')
    for name in ('add', 'set'):
        a = s.add_parser(name); a.add_argument('id')
        for k in ('title', 'state', 'next', 'owner', 'hold'):
            a.add_argument('--' + k)
        a.add_argument('--zone', choices=ZONES); a.add_argument('--rank', type=int); a.add_argument('-m', default='')
    a = s.add_parser('rank'); a.add_argument('id'); a.add_argument('n', type=int)
    a = s.add_parser('inbox'); a.add_argument('text')
    a = s.add_parser('done'); a.add_argument('id'); a.add_argument('-m', default='')
    a = s.add_parser('gate'); a.add_argument('id'); a.add_argument('--why', default=os.environ.get('KOS_Q_WHY', ''))
    a = s.add_parser('show'); a.add_argument('id')
    a = s.add_parser('list'); a.add_argument('zone', nargs='?', choices=ZONES)
    a = s.add_parser('focus'); a.add_argument('text')
    a = s.add_parser('audit', description=AUDIT_RULES,
                     formatter_class=argparse.RawDescriptionHelpFormatter)
    a.add_argument('--json', action='store_true')
    a.add_argument('--main-checkout', default=os.environ.get('KOS_MAIN_CHECKOUT', ''),
                   help='repository used for `git worktree list` (read-only)')
    a = s.add_parser('retire', description=AUDIT_RULES,
                     formatter_class=argparse.RawDescriptionHelpFormatter)
    a.add_argument('id')
    a.add_argument('--reason', required=True)
    a.add_argument('--evidence', default='')
    a.add_argument('--apply', action='store_true')
    a.add_argument('--main-checkout', default=os.environ.get('KOS_MAIN_CHECKOUT', ''))
    a = p.parse_args()
    require_queue(a.cmd)
    db = load()

    if a.cmd == 'init':
        if os.path.exists(DATA):
            die(f'已存在：{os.path.abspath(DATA)}，init 不覆盖已有的队列。', 1)
        os.makedirs(ROOT, exist_ok=True)
        save({'focus': '', 'items': []}, 'init')
        print(f'initialized: {os.path.abspath(DATA)}')
    elif a.cmd == 'audit':
        print_audit(audit(db, a.main_checkout), a.json)
    elif a.cmd == 'retire':
        sys.exit(retire(db, a))
    elif a.cmd == 'digest':
        digest(db)
    elif a.cmd == 'render':
        render(db)
    elif a.cmd == 'focus':
        db['focus'] = f'{a.text}（{TODAY} 设）'; save(db, f'focus: {a.text}')
    elif a.cmd == 'add':
        if any(r['id'] == a.id for r in db['items']):
            die(f'已存在：{a.id}，用 set')
        if not a.title:
            die('add 需要 --title')
        r = {'id': a.id, 'zone': a.zone or 'queue', 'rank': 999, 'state': '', 'next': '', 'owner': '', 'hold': ''}
        apply(r, a); db['items'].append(r)
        if r['zone'] == 'queue':
            renumber(db)
            if a.rank:
                move(db, r, a.rank)
        save(db, f'add {a.id} [{r["zone"]}] {a.title} {a.m}')
    elif a.cmd == 'set':
        r = find(db, a.id); apply(r, a)
        if a.zone:
            r['zone'] = a.zone
            if a.zone == 'queue' and not r.get('rank'):
                r['rank'] = 999
        renumber(db)
        if a.rank:
            move(db, r, a.rank)
        save(db, f'set {r["id"]}: {r.get("state", "")} / next {r.get("next", "")} {a.m}')
    elif a.cmd == 'rank':
        r = find(db, a.id); move(db, r, a.n); r['touched'] = TODAY; save(db, f'rank {r["id"]} -> {a.n}')
    elif a.cmd == 'inbox':
        base = 'INBOX-' + time.strftime('%m%d%H%M%S')
        used = {r['id'] for r in db['items']}
        i = base
        n = 2
        while i in used:
            i = f'{base}-{n}'
            n += 1
        db['items'].append({'id': i, 'zone': 'inbox', 'rank': 0, 'title': a.text[:120], 'state': '', 'next': '', 'owner': '', 'hold': '', 'touched': TODAY})
        save(db, f'inbox {i}: {a.text}'); print(i)
    elif a.cmd == 'done':
        r = find(db, a.id); r['zone'] = 'done'; r['touched'] = TODAY; renumber(db); save(db, f'done {r["id"]} {a.m}')
    elif a.cmd == 'show':
        print(json.dumps(find(db, a.id), ensure_ascii=False, indent=1))
    elif a.cmd == 'list':
        for z in ([a.zone] if a.zone else ZONES[:4]):
            rows = queue(db) if z == 'queue' else [r for r in db['items'] if r['zone'] == z]
            for r in rows:
                print(f'[{z}] ' + (f'{r["rank"]}. ' if z == 'queue' else '') + (r.get('title', '') + '｜' if z == 'inbox' else '') + line(r))
    elif a.cmd == 'gate':
        r = find(db, a.id)
        free = [x for x in queue(db) if not x.get('hold')]
        top = free[0] if free else None
        jumps = (top and top is not r
                 and (r['zone'] != 'queue' or r['rank'] > top['rank']))
        if jumps and not a.why:
            die(f'越序：队首 {top["id"]}（下一步:{top.get("next", "")}，{top.get("owner", "")}）今天还没动。\n'
                f'先推进它，或加 --why "<理由>"（或环境变量 KOS_Q_WHY）再派 {r["id"]}。', 3)
        r['touched'] = TODAY
        save(db, f'gate {r["id"]} ok' + (f' 越序理由: {a.why}' if jumps else ''))
        print(f'gate ok: {r["id"]}')


def move(db, r, n):
    q = [x for x in queue(db) if x is not r]
    q.insert(max(0, min(n - 1, len(q))), r)
    r['zone'] = 'queue'
    for i, x in enumerate(q, 1):
        x['rank'] = i


if __name__ == '__main__':
    main()
