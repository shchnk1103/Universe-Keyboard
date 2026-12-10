#!/usr/bin/env python3
"""Read-only reconciliation of KOS task state, badges and deployed tools."""
import argparse
import hashlib
import importlib.util
import json
import os
import re
from pathlib import Path
from types import SimpleNamespace

HERE = Path(__file__).resolve().parent
DEFAULT_HOME = Path.home() / '.kos-work' / 'Universe-Keyboard'


def _roles():
    spec = importlib.util.spec_from_file_location('kos_roles_reconcile', HERE / 'kos_roles.py')
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def collect_drifts(home):
    home = Path(home)
    drifts = []
    rows = []
    board = home / 'KOS-ROLES-001' / 'BOARD.md'
    try:
        for line in board.read_text(encoding='utf-8').splitlines():
            if not line.lstrip().startswith('|'):
                continue
            cells = [c.strip() for c in line.strip().strip('|').split('|')]
            if len(cells) >= 5 and cells[0] != '名字' and not cells[0].startswith('-'):
                rows.append(cells[:5])
    except OSError as exc:
        drifts.append(dict(kind='board-unreadable', task='-', detail=str(exc)))
    roles = _roles()
    roster = roles.load_roster(home / 'KOS-ROLES-001' / 'roles' / 'ROSTER.md')

    def canonical(value):
        if not value:
            return None
        try:
            return roles.resolve(value, roster).canonical
        except roles.RoleError:
            return value.strip()

    tasks = {}
    if home.is_dir():
        for directory in sorted(home.iterdir()):
            if not directory.is_dir() or directory.name.startswith('.'):
                continue
            current = directory / 'CURRENT.json'
            if not current.is_file() and not (directory / 'reports').is_dir():
                continue
            if not current.is_file():
                tasks[directory.name] = None
                continue
            try:
                data = json.loads(current.read_text(encoding='utf-8'))
                if not isinstance(data, dict):
                    raise ValueError('expected JSON object')
                tasks[directory.name] = data
            except (OSError, ValueError) as exc:
                tasks[directory.name] = None
                drifts.append(dict(kind='current-unreadable', task=directory.name, detail=str(exc)))

    def add(kind, task, detail):
        drifts.append(dict(kind=kind, task=task, detail=detail))

    for name, badge, task, updated, note in rows:
        if badge != '工作中':
            continue
        data = tasks.get(task)
        if data is None:
            add('board-working-current-missing', task, f'{name} 看板={updated} CURRENT=缺失或不可读')
            continue
        state = data.get('state', '')
        detail = f'{name} 看板={updated} CURRENT={state} 时间={data.get("updated_at") or data.get("claimed_at") or "-"}'
        if state in ('COMPLETED', 'UPGRADED_TO_PM'):
            add('board-working-current-terminal', task, detail)
        elif state != 'CLAIMED' or not data.get('claimed_by'):
            add('board-working-current-unclaimed', task, detail)
        elif data.get('claimed_by') != name:
            add('claim-owner-mismatch', task, detail + f' claimed_by={data.get("claimed_by")}')
        expected = roster.member_role(name) if roster else None
        if data.get('role') and expected and canonical(data['role']) != canonical(expected):
            add('role-mismatch-roster', task, f'{name} CURRENT={data["role"]} 名册={expected}')

    for task, data in tasks.items():
        if not data:
            continue
        if data.get('state') == 'CLAIMED':
            owner = data.get('claimed_by') or data.get('badge_claimed_by')
            matching = [r for r in rows if r[0] == owner]
            if not matching:
                add('current-claimed-board-missing', task, f'{owner or "-"} CURRENT={data.get("claimed_at") or data.get("updated_at") or "-"} 看板=缺失')
            elif not any(r[1] == '工作中' and r[2] == task for r in matching):
                row = matching[0]
                add('current-claimed-board-idle', task, f'{owner} CURRENT={data.get("claimed_at") or data.get("updated_at") or "-"} 看板={row[1]} 任务={row[2]} 时间={row[3]}')
        package = data.get('package_path')
        if package and data.get('role'):
            path = Path(package).expanduser()
            if not path.is_absolute():
                path = home / path
            try:
                text = path.read_text(encoding='utf-8')
            except (OSError, UnicodeError):
                continue
            match = re.search(r'^\s*[-*]\s*角色\s*[：:]\s*([^\n]+)', text, re.M)
            if not match:
                match = re.search(r'你的角色\s*[：:]\s*([^。\n*]+)', text)
            if match:
                packet_role = match.group(1).strip().strip('*` ')
                # Some packet headings append task details after the role.
                for end in range(len(packet_role), 0, -1):
                    candidate = packet_role[:end].strip()
                    try:
                        roles.resolve(candidate, roster)
                    except roles.RoleError:
                        continue
                    if end == len(packet_role) or packet_role[end] in '（( 。':
                        packet_role = candidate
                        break
                if canonical(data['role']) != canonical(packet_role):
                    add('role-mismatch-packet', task, f'CURRENT={data["role"]} packet={packet_role}')
    return SimpleNamespace(drifts=drifts, tasks=len(tasks), board_rows=len(rows))


LABELS = {
    'board-working-current-unclaimed': '看板工作中→CURRENT未claim',
    'board-working-current-missing': '看板工作中→CURRENT缺失',
    'board-working-current-terminal': 'CURRENT已终态→看板仍工作中',
    'current-claimed-board-idle': 'CURRENT已claim→看板空闲',
    'current-claimed-board-missing': 'CURRENT已claim→看板缺失',
    'claim-owner-mismatch': '领取人员不一致',
    'role-mismatch-roster': '角色不一致·名册',
    'role-mismatch-packet': '角色不一致·packet',
    'current-unreadable': 'CURRENT无法读取',
    'board-unreadable': '看板无法读取',
}


def format_report(home, result):
    if not result.drifts:
        return f'RECONCILE: OK tasks={result.tasks} board_rows={result.board_rows}'
    lines = [f'RECONCILE: DRIFT {len(result.drifts)} tasks={result.tasks} board_rows={result.board_rows}']
    lines.extend(f'- {LABELS.get(d["kind"], d["kind"])} | {d["task"]} | {d["detail"]}' for d in result.drifts)
    return '\n'.join(lines)


def collect_live_drift(home, repo):
    live = Path(home) / 'tools'
    source = Path(repo) / 'scripts' / 'kos'
    live_files = {p.name: p for p in live.glob('*.py') if p.is_file()}
    repo_files = {p.name: p for p in source.glob('*.py') if p.is_file()}
    diffs = []
    for name in sorted(set(live_files) | set(repo_files)):
        def digest(path):
            return hashlib.sha256(path.read_bytes()).hexdigest() if path else None
        a, b = digest(live_files.get(name)), digest(repo_files.get(name))
        if a != b:
            diffs.append(dict(file=name, live=a, repo=b))
    return SimpleNamespace(diffs=diffs)


def format_live_report(home, repo, result):
    lines = [f'RECONCILE-LIVE: {"DRIFT " + str(len(result.diffs)) if result.diffs else "OK"}']
    for d in result.diffs:
        a = '#' + d['live'][:12] if d['live'] else '缺失'
        b = '#' + d['repo'][:12] if d['repo'] else '缺失'
        lines.append(f'- {d["file"]} | live={a} | repo={b}')
    return '\n'.join(lines)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--home', default=os.environ.get('KOS_HOME', str(DEFAULT_HOME)))
    parser.add_argument('--repo', default=str(HERE.parents[1]))
    parser.add_argument('--fail-on-drift', action='store_true')
    parser.add_argument('--live-drift', action='store_true')
    args = parser.parse_args()
    if args.live_drift:
        result = collect_live_drift(args.home, args.repo)
        print(format_live_report(args.home, args.repo, result))
        drift = result.diffs
    else:
        result = collect_drifts(args.home)
        print(format_report(args.home, result))
        drift = result.drifts
    return int(bool(args.fail_on_drift and drift))


if __name__ == '__main__':
    raise SystemExit(main())
