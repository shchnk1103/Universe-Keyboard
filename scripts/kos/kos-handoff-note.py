#!/usr/bin/env python3
"""Generate a reproducible worker handoff from a frozen report snapshot."""
import argparse
import hashlib
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
from kos_render import final_block
from clauses_spec import NEXT_HANDOFF_PACKET_TYPES, NEXT_HANDOFF_RE, REPORT_IDENTITY_RE
from kos_roles import resolve, load_roster, RoleError

BADGE = re.compile(r'已交卸|已交牌|本人交牌|立即交牌|先交牌|set\s+\S+\s+idle')
TAIL = NEXT_HANDOFF_RE
IDENTITY = REPORT_IDENTITY_RE


def command(task, report):
    return shlex.join([sys.executable, str(HERE / 'kos-handoff-note.py'), '--task', task, '--report', str(report)])


def main():
    p = argparse.ArgumentParser()
    p.add_argument('--task', required=True)
    p.add_argument('--next-role')
    p.add_argument('--packet')
    p.add_argument('--packet-type', choices=NEXT_HANDOFF_PACKET_TYPES)
    p.add_argument('--report')
    p.add_argument('--check', action='store_true')
    args = p.parse_args()
    if not args.report:
        if not sys.stdin.isatty():
            p.error('--report is required in non-interactive mode')
        args.report = input('Report path: ').strip()
    report = Path(args.report)
    if not report.is_file():
        p.error('report must exist before generating or checking a handoff')
    text = report.read_text(encoding='utf-8')
    lines = text.splitlines()
    if args.check:
        missing = []
        if not any(BADGE.search(line) for line in lines):
            missing.append('missing badge release line: 本人交牌: python3 ... kos-board.py set <member> idle <task>')
        tail = TAIL.fullmatch(next((line.strip() for line in reversed(lines) if line.strip()), ''))
        if not tail:
            missing.append('missing or malformed final NEXT-HANDOFF line')
        else:
            input_path = Path(tail.group(3))
            if not input_path.is_file():
                missing.append('NEXT-HANDOFF input file does not exist')
            elif hashlib.sha256(input_path.read_bytes()).hexdigest() != tail.group(4):
                missing.append('NEXT-HANDOFF input SHA-256 does not match')
            elif not report.read_bytes().startswith(input_path.read_bytes()):
                missing.append('snapshot does not match the beginning of this report')
        if not re.search(r'```text\n交回：[^\n]+\n事项：[^\n]+\n报告：[^\n]+\nSHA-256：[0-9a-f]{64}\n```', text):
            missing.append('missing fenced hand-back block: ```text / 交回： / 事项： / 报告： / SHA-256： / ```')
        if missing:
            print('\n'.join(missing))
            print('Generate: ' + command(args.task, report))
            return 1
        print('OK')
        return 0
    if len(lines) < 2 or not IDENTITY.fullmatch(lines[1].strip()):
        p.error('line 2 must be: Lucy (Executor); runtime identity: Codex')
    if not lines or not lines[0].strip():
        p.error('report must begin with a status')
    if not args.next_role and not sys.stdin.isatty():
        p.error('--next-role is required in non-interactive mode')
    role = args.next_role or input('Next role (e.g. Quality or PM): ').strip()
    try:
        canonical = resolve(role, load_roster()).canonical
    except RoleError as exc:
        p.error(str(exc))
    is_pm = canonical == 'PM'
    packet = args.packet
    if not is_pm and not packet:
        if not sys.stdin.isatty():
            p.error('--packet is required for a non-PM handoff in non-interactive mode')
        packet = input('Next packet path: ').strip()
    if not is_pm and not Path(packet).is_file():
        p.error('next packet does not exist')
    if any(ch.isspace() for ch in str(report)):
        p.error('report path must not contain whitespace (NEXT-HANDOFF grammar)')
    if lines[0].strip().split()[0] in ('FAIL', 'BLOCKED', 'STOPPED', 'PARTIAL') and not is_pm:
        p.error('non-success reports must hand back to PM')
    # A role does not always imply a packet type: publish is an alias of the
    # records executor, and fix is historical. Defaults cover only the
    # unambiguous roster roles; every other role needs --packet-type.
    default_types = {
        'Quality': 'quality-review',
        'Executor（代码）': 'code',
        'Executor（记录/文档）': 'publish',
        'PM': 'none',
    }
    if args.packet_type:
        packet_type = args.packet_type
    elif canonical in default_types:
        packet_type = default_types[canonical]
    else:
        p.error('pass --packet-type; this role does not imply one: ' + canonical)
    if is_pm and packet_type != 'none':
        p.error('a PM handoff must use packet_type=none')
    if not is_pm and packet_type == 'none':
        p.error('packet_type=none is only for a handoff back to PM')
    dispatch = ''
    if not is_pm:
        # Pure block render: no --task-id / --task-dir, so kos-block.sh does not
        # touch the queue, resource locks, or CURRENT.json. The task id is the
        # one derived from .../Universe-Keyboard/<TASK-ID>/ in the packet path.
        import tempfile
        scratch = tempfile.mkdtemp(prefix='handoff-block-')
        result = subprocess.run(
            ['bash', str(HERE / 'kos-block.sh'), f'handoff（{role}）', 'next handoff',
             str(Path(packet).resolve()), os.path.join(scratch, 'params.txt'),
             os.path.join(scratch, 'block.txt'), '--print'],
            capture_output=True, text=True)
        if result.returncode:
            print(result.stderr, file=sys.stderr, end='')
            return result.returncode
        dispatch = result.stdout
    raw = report.read_bytes()
    digest = hashlib.sha256(raw).hexdigest()
    snapshot = report.with_name(report.name + '.snapshot-' + digest)
    try:
        with snapshot.open('xb') as out:
            out.write(raw)
    except FileExistsError:
        p.error('snapshot already exists; refusing to overwrite: ' + str(snapshot))
    member = IDENTITY.fullmatch(lines[1].strip()).group(1)
    print(f'本人交牌: python3 ~/.kos-work/Universe-Keyboard/tools/kos-board.py set {member} idle {args.task}')
    print(final_block(role, args.task, snapshot, digest))
    print(f'NEXT-HANDOFF: next_role={role} ; packet_type={packet_type} ; input={snapshot}+{digest}')
    if dispatch:
        print('\n```text\n' + dispatch.rstrip() + '\n```')
    return 0


if __name__ == '__main__':
    sys.exit(main())
