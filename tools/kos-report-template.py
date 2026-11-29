#!/usr/bin/env python3
"""Generate KOS report skeletons without overwriting reports by default."""
import argparse
import sys

ROLES = {
    'exec': ('Executor（代码）', False),
    'quality': ('Quality Reviewer', True),
    'preflight': ('Preflight Reviewer', True),
    'publish': ('Publish', False),
    'arch': ('Architecture Reviewer', True),
    'diag': ('诊断', False),
}

EN_ROLES = {
    'exec': 'Executor (Code)',
    'quality': 'Quality Reviewer',
    'preflight': 'Preflight Reviewer',
    'publish': 'Publish',
    'arch': 'Architecture Reviewer',
    'diag': 'Diagnostics',
}

# KOS-PM-OFFLOAD-P1-001 (design-kos-pm-offload-r1.md §2 & §5 P1): Quality reports
# carry a machine-readable Publish relay footer so relay-publish never parses prose.
PUBLISH_PARAMS_HEADING = '## Publish 接力参数（机器可读）'
PUBLISH_PARAM_KEYS = ('branch', 'commit', 'pr', 'worktree', 'forbidden', 'report_path')


def publish_params_footer(lang='zh'):
    values = {
        'branch': '填写接力分支名' if lang == 'zh' else 'branch to relay',
        'commit': '填写接力提交完整 SHA' if lang == 'zh' else 'full commit SHA to relay',
        'pr': '填写 PR 编号或 new' if lang == 'zh' else 'PR number or new',
        'worktree': '填写工作树路径' if lang == 'zh' else 'worktree path',
        'forbidden': '填写禁止项，逗号分隔；无则写 none' if lang == 'zh'
                     else 'forbidden items, comma-separated; write none if empty',
        'report_path': '填写本报告绝对路径' if lang == 'zh' else 'absolute path of this report',
    }
    lines = [PUBLISH_PARAMS_HEADING, '', '```text']
    lines += ['{}: {}'.format(key, values[key]) for key in PUBLISH_PARAM_KEYS]
    lines += ['```', '']
    return '\n' + '\n'.join(lines)


def template(role, task=None):
    department, review = ROLES[role]
    status = 'PASS / FAIL / STOPPED / BLOCKED' if review else 'DONE / STOPPED / BLOCKED'
    independence = '；跨会话独立性：填写与待审产出的关系' if review else ''
    execution = ('填写审查复测范围、命令、实测结果及阻断项。' if review else
                 '填写红测、实现、绿测的命令及实测结果。')
    task_line = '\n任务：{}\n'.format(task) if task is not None else ''
    body = ('STOPPED\n'
            f'实名：填写；部门：{department}；运行时身份：填写；是否使用子代理：填写{independence}。\n'
            f'{task_line}\n'
            f'填写报告后将首行改为实际终态（{status}）——只写裸状态词，'
            '不加任务号、破折号或其他后缀。\n\n'
            '## 冻结输入核验\n\n'
            '逐项填写任务包及冻结输入路径、SHA-256 和核对结论；无输入时说明。\n\n'
            '## 执行与验证\n\n'
            f'{execution}\n\n'
            '## 边界与未完成项\n\n'
            '填写未触碰项、未执行项及原因。\n\n'
            '## 本轮遇到的问题\n\n'
            '填写本轮踩坑、工具或流程阻塞；没有则写“无。”。\n\n'
            '## 观察与改进意见\n\n'
            '逐条填写建议；没有则写“无。”。\n')
    # KOS-REPORT-DISCIPLINE-LINT-001: handoff format note + badge-release
    # closing-line placeholder. The note is an HTML comment so it never counts
    # as report content; the closing line is the R3 badge-release record.
    body += ('\n<!-- 交接只允许 next_role:/next_step:（或「交回」自由文本）；'
             '派发块（任务：/角色：/包路径：/SHA-256：/授权，直接执行）'
             '仅由 PM 经 kos_handoff.py dispatch 产生，禁止手写进报告。 -->\n'
             '看板角色：填写实名 已交卸\n')
    if role == 'quality':
        body += publish_params_footer('zh')
    return body


def template_en(role, task=None):
    department = EN_ROLES[role]
    review = ROLES[role][1]
    status = 'PASS / FAIL / STOPPED / BLOCKED' if review else 'DONE / STOPPED / BLOCKED'
    independence = ('; Cross-session independence: fill in your relationship '
                    'to the output under review') if review else ''
    execution = ('Fill in the review re-verification scope, commands, measured '
                 'results, and blocking issues.' if review else
                 'Fill in the red-test, implementation, and green-test commands '
                 'with measured results.')
    task_line = '\nTask: {}\n'.format(task) if task is not None else ''
    body = ('STOPPED\n'
            f'Name: fill in; Department: {department}; Runtime identity: fill in; '
            f'Subagents used: fill in{independence}.\n'
            f'{task_line}\n'
            f'After completing the report, change the first line to the actual '
            f'final status ({status}) — write the bare status word only: no '
            'task id, dash, or suffix.\n\n'
            '## Frozen Inputs\n\n'
            'Fill in each task package and frozen input path, SHA-256, and '
            'verification result; state explicitly if there is none.\n\n'
            '## Execution & Verification\n\n'
            f'{execution}\n\n'
            '## Boundaries & Residual\n\n'
            'Fill in untouched items, unexecuted items, and the reasons.\n\n'
            '## Problems Encountered\n\n'
            'Fill in pitfalls, tooling or process blockers from this round; '
            'write "None." if there are none.\n\n'
            '## Observations & Suggestions\n\n'
            'Fill in suggestions one by one; write "None." if there are none.\n\n'
            '## Next Handoff\n\n'
            'Fill in the next role, item, report path and SHA-256; write '
            '"None." if not applicable.\n')
    # KOS-REPORT-DISCIPLINE-LINT-001: handoff format note + badge-release
    # closing-line placeholder (see the zh template for the same contract).
    body += ('\n<!-- Handoff format is next_role:/next_step: (or the 交回 '
             'free-text form) only; dispatch blocks (任务：/角色：/包路径：/'
             'SHA-256：/授权，直接执行) are produced ONLY by the PM via '
             'kos_handoff.py dispatch — never hand-write one into a report. -->\n'
             '看板角色：填写实名 已交卸\n')
    if role == 'quality':
        body += publish_params_footer('en')
    return body


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest='command', required=True)
    for name in ('show', 'init'):
        command = commands.add_parser(name)
        command.add_argument('--role', required=True, choices=ROLES)
        command.add_argument('--lang', choices=('zh', 'en'), default='zh')
        if name == 'init':
            command.add_argument('--task', required=True)
            command.add_argument('--out', required=True)
            command.add_argument('--force', action='store_true')
    args = parser.parse_args()
    content = (template_en(args.role, getattr(args, 'task', None))
               if args.lang == 'en' else
               template(args.role, getattr(args, 'task', None)))
    if args.command == 'show':
        sys.stdout.write(content)
        return 0
    try:
        with open(args.out, 'w' if args.force else 'x', encoding='utf-8') as output:
            output.write(content)
    except OSError as error:
        message = (f'Cannot write report: {error}' if args.lang == 'en'
                   else f'无法写入报告：{error}')
        print(message, file=sys.stderr)
        return 1
    return 0


if __name__ == '__main__':
    sys.exit(main())
