#!/usr/bin/env python3
"""kos-pkg-lint.py --start <本阶段起点提交SHA> [--prev <上一阶段任务目录>] [--stage <本阶段目录>（自动选各类最高修订版与最新章程）] [--charter <章程>] [包文件...]
O1/O19：包与包之间的机械一致性检查（只读）。退出码 1=有错误，0=仅提示或无问题。
检查：
 E1 起点类 SHA：出现在“起点/父提交/HEAD/起点提交”语境里的 40 位 SHA 必须等于 --start（或同一行同时写了“取代/历史/旧”视为引用旧物）。
 E2 遗留 SHA：出现在 --prev 目录各包里、但本阶段章程（或本批包）并未自己声明的 40 位 SHA，若出现在本批包里 → 报“可能是拷贝遗留”。
 E3 参数键：包里 kos-block.sh 命令行的 key=值 的 key 必须在章程第 4 条键表里。
 E4 引用路径：包里的绝对路径（排除 reports/、scratch/、worktree、含 < > 的占位）必须存在。
 E5 worktree 路径：新建或使用的路径不得含主仓库 .worktrees/，且须在 ~/.kos-work/Universe-Keyboard/ 下；清理或历史描述豁免。`.git/` 控制目录（主检出的 objects/refs/logs、.git/worktrees/<名>/）属 git 元数据、不是检出路径，不在 E5 范围内。
 E6 交接脚本：禁止 render_handoff_v1.py；样式 B 的 kos_handoff.py 及同包 scripts/kos、tools 脚本必须存在。
 E7 本地门禁：禁止 CODE_SIGNING_IDENTITY=-；声明 full 或签名 Keychain 命令时六步必须齐全，且不得把托管重试说成本地命令。
 E8 冻结输入：要求校验或标明冻结输入时，必须有反引号路径与 64 位哈希配对。
 E9 写死 UDID：_gate_commands 解析出的 xcodebuild 命令中 -destination 含具体 UUID（36 位 8-4-4-4-12 或 40 位十六进制 UDID，id=<UUID>）→ 报错；明确放行 id=$KOS_SIM_UDID / id=${KOS_SIM_UDID} 与 name=... 形式。
 E11 基线真实性（O111）：--start 以及起点/父提交/HEAD/基线提交语境命中的 40 位 SHA，
     必须通过 git cat-file -e <sha>^{commit}（指向 --repo-root 或脚本所在仓库）真实存在；
     不存在即报错（exit 1），防止手抄错 SHA 流入执行包。--no-git-check 仅用于无 .git
     环境的纯文本测试 fixture（默认开启校验；仓库不可定位时 fail-closed）。
 W1 数字短语：同一“名词+数字”（如 7 条断言、18 项跳过）在不同包里数字不同 → 提示人工核对。
 W2 量词：同一份文本里既有“各自/分别/逐项”又有“或”描述同一类枚举时提示（启发式：同一行有“或”且另一包同关键词的行有“各自/分别”）。
 W3 编号条目：同一编号内容差异大时提示。
 W4 变量名：变量后紧跟非 ASCII 字符时提示。
 W5 哈希配对：绝对 Markdown 路径附近有 64 位哈希但缺少可解析配对时提示。
"""
E7_REQUIRED_TOKENS = (
    ("swift-format", "lint"),
    ("swift test", "KeyboardCore"),
    ("RimeBridgeTests",),
    ('scheme "Universe Keyboard"', " test"),
    ("CODE_SIGN_IDENTITY=-", "-only-testing"),
    ("-configuration Release", " build"),
)


def _load_review_focus_shared():
    """Load the shared parser by path to prevent PYTHONPATH shadowing.

    Return (module, None) on success or (None, error) on failure. Callers
    must fail closed rather than falling back to a divergent expression.
    """
    import importlib.util
    import os
    path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "kos_review_focus.py")
    try:
        spec = importlib.util.spec_from_file_location("_kos_review_focus_shared", path)
        if spec is None or spec.loader is None:
            return None, f"无法为 {path} 构造模块 spec"
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        return module, None
    except Exception as exc:  # Include import failures and module execution errors.
        return None, f"{type(exc).__name__}: {exc}"

def main():
    import sys, re, os, collections
    args = sys.argv[1:]
    def opt(n):
        if n in args:
            i = args.index(n); v = args[i+1]; del args[i:i+2]; return v
    start = opt('--start'); prev = opt('--prev'); charter = opt('--charter'); stage = opt('--stage')
    frozen_base = opt('--base')
    repo_root = opt('--repo-root')
    research_mode = opt('--research-first') or 'warn'
    if research_mode not in ('warn', 'error', 'off'):
        print('ERROR --research-first must be warn, error, or off', file=sys.stderr)
        sys.exit(2)
    no_git_check = '--no-git-check' in args
    args = [a for a in args if a != '--no-git-check']
    files = args
    if stage:  # 自动选各类包的最高修订版与最新章程
        import glob, re as _re
        def rev(fn):
            m = _re.search(r'-r(\d+)\.md$', fn); return int(m.group(1)) if m else 0
        files = []
        for kind in ['pre', 'impl', 'quality', 'fix']:
            c = sorted(glob.glob(f'{stage}/instructions/task-package-{kind}*.md'), key=rev)
            if c: files.append(c[-1])
        cs = sorted(glob.glob(f'{stage}/STAGE-CHARTER*.md'), key=rev)
        if cs and not charter: charter = cs[-1]
    assert start and files, __doc__
    H = os.path.join(os.environ.get('KOS_HOME', os.path.expanduser('~/.kos-work')), os.environ.get('KOS_PROJECT', 'Universe-Keyboard'))
    err, warn = [], []
    txt = {f: open(f, encoding='utf-8').read() for f in files}
    if charter: txt[charter] = open(charter, encoding='utf-8').read()
    SHA = re.compile(r'(?<![0-9a-f])[0-9a-f]{40}(?![0-9a-f])')
    CTX = re.compile(r'起点|父提交|HEAD|基线提交')
    OLD = re.compile(r'取代|历史|旧|未下发|原包|上一')
    # O111 (KOS-LINT-BASELINE-GUARD-001): baseline SHAs must reference real
    # commits in the local object database. Fail closed: default on, and an
    # undiscoverable .git is itself an error unless --no-git-check is given.
    if not no_git_check:
        git_root = repo_root or os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '..'))
        import subprocess as _sp

        def _commit_exists(sha):
            proc = _sp.run(['git', '-C', git_root, 'cat-file', '-e', sha + '^{commit}'],
                           stdout=_sp.DEVNULL, stderr=_sp.DEVNULL)
            return proc.returncode == 0

        if not os.path.exists(os.path.join(git_root, '.git')):
            err.append(f"E11 无法定位 git 仓库（--repo-root={git_root} 下无 .git）：基线 SHA 存在性校验被拒（fail-closed）；纯文本 fixture 请加 --no-git-check")
        else:
            baseline_shas = [start] + ([frozen_base] if frozen_base else [])
            for f, t in txt.items():
                for line in t.split('\n'):
                    for m in SHA.finditer(line):
                        win = line[max(0, m.start()-40):m.end()+10]
                        if CTX.search(win):
                            baseline_shas.append(m.group(0))
            seen_sha = set()
            for s in baseline_shas:
                if s in seen_sha:
                    continue
                seen_sha.add(s)
                if not _commit_exists(s):
                    err.append(f"E11 基线 SHA 不在本地 git 对象库中（git cat-file -e {s[:8]}^{{commit}} 失败，repo={git_root}）：{s} — 疑似手抄错误 SHA，禁止流入执行包")
    for f, t in txt.items():
        for n, line in enumerate(t.split('\n'), 1):
            base_match = re.search(r'主检出基线 BASE\s*=\s*([^\s`（(，,；;]*)', line)
            if base_match:
                declared_base = base_match.group(1)
                if not re.fullmatch(r'[0-9a-f]{40}', declared_base) or declared_base == '0' * 40:
                    err.append(f"E1 {os.path.basename(f)}:{n} BASE 必须为非零的完整 40 位小写十六进制 SHA")
                elif frozen_base and declared_base != frozen_base:
                    err.append(f"E1 {os.path.basename(f)}:{n} BASE ≠ 冻结基线 {frozen_base[:8]}")
            for m in SHA.finditer(line):
                s = m.group(0)
                win = line[max(0, m.start()-40):m.end()+10]
                if CTX.search(win) and s != start and not OLD.search(line) and not (
                    '只读' in line and ('main HEAD' in line or '主检出' in line)
                ):
                    err.append(f"E1 {os.path.basename(f)}:{n} 起点类语境里的 SHA {s[:8]} ≠ 本阶段起点 {start[:8]}")
    if prev:
        prevsha = set()
        for pf in os.popen(f"ls {prev}/instructions/task-package-*.md {prev}/STAGE-CHARTER*.md 2>/dev/null").read().split():
            prevsha |= set(SHA.findall(open(pf, encoding='utf-8').read()))
        own = set()
        if charter: own = set(SHA.findall(txt[charter]))
        for f in files:
            for s in set(SHA.findall(txt[f])) & prevsha:
                if s != start and s not in own:
                    err.append(f"E2 {os.path.basename(f)} 含上一阶段包里的 SHA {s[:8]}，本阶段章程未声明：可能是拷贝遗留")
    keytab = set()
    if charter:
        for m in re.finditer(r'^\| ([a-zA-Z_]+) \|', txt[charter], re.M): keytab.add(m.group(1))
    if keytab:
        for f in files:
            for m in re.finditer(r'kos-block\.sh[^`\n]*', txt[f]):
                for k in re.findall(r'\s([a-zA-Z_]+)=', m.group(0)):
                    if k not in keytab: err.append(f"E3 {os.path.basename(f)} 的 kos-block 命令用了章程键表外的键 {k}")
    seen = set()
    def _quoted_users_paths(line):
        # KOS-PATH-SPACE-LINT-FIX-001: kos_pack renders absolute tool paths
        # via shlex.quote, so a checkout path containing a space yields
        # tokens like '/Users/<u>/My Repo/scripts/kos/x.py'. Split with
        # shlex so the quoted path survives as one real token (the regex
        # scan below cuts it at the first space and keeps the closing
        # quote). Engaged only on quote-bearing lines so quote-free
        # packets tokenize exactly as before.
        if "'" not in line and '"' not in line:
            return []
        try:
            import shlex
            raw = shlex.split(line)
        except ValueError:
            return []
        out = []
        for t in raw:
            # Markdown/CJK decorations can abut a closing quote; shlex folds
            # them into the same word (…/repo'`，将) — cut at the markdown
            # backtick and CJK/fullwidth decorations, matching the boundary
            # semantics of the regex branch below.
            t = re.split(r"[`\u3000-\u303f\uff00-\uffef]", t, maxsplit=1)[0]
            if t.startswith('/Users/'):
                out.append(t)
        return out
    for f in files:
        for line in txt[f].replace('/Users/doubleshy0n/Dev/Universe Keyboard','/Users/doubleshy0n/Dev/UniverseKeyboard').split('\n'):
            quoted = _quoted_users_paths(line)
            cands = []
            for m in re.finditer(r'(/Users/[^\s`\'\"（）()，。;；]+)', line):
                p = m.group(1).rstrip('.,:')
                # a candidate that stops at a space inside a shlex-extracted
                # quoted path is a truncated fragment; the full token is
                # checked instead
                if any(t.startswith(p) and t[len(p):len(p)+1] in (' ', '\t') for t in quoted):
                    continue
                cands.append(p)
            cands.extend(quoted)
            for p in cands:
                if p in seen or '/Dev/UniverseKeyboard' in p or '/reports/' in p or '/scratch' in p or '/worktree' in p or '<' in p or p.endswith('/') or 'STAGE-LEDGER' in p: continue
                seen.add(p)
                if '/PM-LOG/open-' in p and p.endswith('.json'):
                    continue
                if not os.path.exists(p): err.append(f"E4 {os.path.basename(f)} 引用的路径不存在：{p}")
    nums = collections.defaultdict(lambda: collections.defaultdict(set))
    for f in files:
        for m in re.finditer(r'(\d+) ?(条|项|个|次|轮|种|处)([一-鿿A-Za-z]{0,6})', txt[f]):
            noun = m.group(2) + m.group(3)[:4]
            nums[noun][m.group(1)].add(os.path.basename(f))
    for noun, d in nums.items():
        if len(d) > 1 and noun.strip():
            warn.append("W1 “数字+" + noun + "” 在不同位置数字不同：" + "; ".join(f"{k}→{sorted(v)}" for k, v in sorted(d.items())))
    kw = ['反例', '断言', '清单', '快照', '情形']
    for k in kw:
        each = [(os.path.basename(f), n) for f in files for n, l in enumerate(txt[f].split('\n'), 1) if k in l and re.search('各自|分别|逐项', l)]
        orr = [(os.path.basename(f), n) for f in files for n, l in enumerate(txt[f].split('\n'), 1) if k in l and re.search(r'[，、（(]或|或者|或 ', l)]
        if each and orr:
            warn.append(f"W2 关键词“{k}”既有“各自/分别/逐项”（{each[:2]}）又有“或”（{orr[:2]}）：确认量词对齐")

    # W3 同一编号条目（U1/U2…、(1)(2)…）在不同文件里的文字相似度过低 → 提示可能互相矛盾
    def items(txt):
        d = {}
        for l in txt.split('\n'):
            m = re.match(r'^\(?([A-Z]\d+)[\).]\s*(.*)$', l)
            if m: d[m.group(1)] = m.group(2)
        return d
    def grams(s):
        s = re.sub(r'\s+', '', s); return {s[i:i+3] for i in range(len(s)-2)}
    its = {f: items(t) for f, t in txt.items()}
    names = list(its)
    for i in range(len(names)):
        for j in range(i+1, len(names)):
            for k in set(its[names[i]]) & set(its[names[j]]):
                a, b = grams(its[names[i]][k]), grams(its[names[j]][k])
                if a and b and len(a & b) / len(a | b) < 0.30:
                    warn.append(f"W3 条目 {k} 在 {os.path.basename(names[i])} 与 {os.path.basename(names[j])} 里文字差异很大，请人工核对是否矛盾")

    # W4 $var 后紧跟非 ASCII：LC_ALL=C + set -u 会当成不同变量名
    W4 = re.compile(r'\$([A-Za-z_][A-Za-z0-9_]*)[^\x00-\x7F]')
    for f, content in txt.items():
        for n, line in enumerate(content.split('\n'), 1):
            for m in W4.finditer(line):
                warn.append(
                    f"W4 {os.path.basename(f)}:{n} 变量 ${m.group(1)} 后紧跟非 ASCII 字符：LC_ALL=C 下 set -u 会报 unbound variable，请写成 ${{{m.group(1)}}}"
                )
    ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
    # KOS-PKG-LINT-E5-FIX-001: /tmp is a macOS symlink to /private/tmp, so a
    # /tmp-rooted clone may be spelled either way (os.path.normpath never
    # resolves the link). Accept both spellings plus their realpaths; the
    # fail-closed properties are untouched: trees outside this list and
    # '..' escape attempts stay red.
    KOS_ROOTS = tuple(dict.fromkeys((
        os.path.expanduser("~/.kos-work/Universe-Keyboard"),
        "/Users/doubleshy0n/.kos-work/Universe-Keyboard",
        "/tmp",
        "/private/tmp",
        os.path.realpath("/tmp"),
        os.path.realpath("/private/tmp"),
    )))

    def _check_e5(files, txt, err):
        # KOS-PKG-LINT-E5-FIX-001: mirror the E6 fix — kos_pack renders
        # absolute paths via shlex.quote, so a space-bearing checkout yields
        # tokens like '/tmp/q-e6/main check/worktree'. shlex.split recovers
        # the full token; the bare regex scan truncates at the first space,
        # which both false-reds legal quoted paths and truncates the path
        # quoted in the E5 error text. Engaged only on quote-bearing lines
        # so quote-free packets tokenize exactly as before.
        def _quoted_abs_paths(line):
            if "'" not in line and '"' not in line:
                return []
            try:
                import shlex
                raw = shlex.split(line)
            except ValueError:
                return []
            out = []
            for t in raw:
                # Markdown/CJK decorations can abut a closing quote; shlex
                # folds them into the same word, both as trailing debris
                # (…/repo'`，将) and as leading prose glued to the opening
                # quote (新建 worktree：'/srv/some place/worktree' → one
                # token). Anchor at the slash that begins the absolute path,
                # then cut trailing decorations, matching the boundary
                # semantics of the regex branch below.
                m = re.search(r"(?:^|(?<=[`\u3000-\u303f\uff00-\uffef]))(/|~/)", t)
                if not m:
                    continue
                t = re.split(r"[`\u3000-\u303f\uff00-\uffef]", t[m.start():], maxsplit=1)[0]
                if t.startswith(("/", "~/")):
                    out.append(t)
            return out

        def _escape_attempt(line, start, token):
            # Fail closed on '..' traversal: a full quoted token containing
            # '..' is an escape attempt by itself. An unquoted fragment can't
            # be recovered past a space, so '..' anywhere in the path-shaped
            # region ahead of the fragment counts as escaping too (cannot
            # prove containment → reject).
            if ".." in token:
                return True
            region = line[start:]
            cut = re.search(r"[`'\"，。；;）)]", region)
            if cut:
                region = region[:cut.start()]
            return ".." in region

        def _git_metadata_path(token, line):
            # Only exempt metadata paths in an explicit metadata description,
            # never a checkout destination in an actionable worktree command.
            if re.search(r'git\s+worktree\s+add', line, re.I):
                return False
            if not re.search(r'Git 元数据写入|git 控制目录|仅允许.*\.git/', line, re.I):
                return False
            parts = os.path.normpath(os.path.expanduser(token)).split(os.sep)
            if '.git' not in parts:
                return False
            suffix = parts[parts.index('.git') + 1:]
            return not suffix or suffix[0] in ('objects', 'refs', 'logs', 'worktrees')

        for f in txt:
            for n, line in enumerate(txt[f].split("\n"), 1):
                if re.search(r"拆除|迁出|历史|清理|删除|旧|已拆除|不建|不得建|不创建|只读", line) and not re.search(r"(?:新建|创建|使用)(?:本包|新的|新|\s*(?:git\s+)?worktree)", line, re.I):
                    continue
                # KOS-PATH-SPACE-LINT-FIX-001: exclude ' from the /Users/
                # branch so a shlex.quote-wrapped tool path ends at its
                # closing quote — the real .py/.sh token is recovered (the
                # exemption applies to the dequoted path) and quoted
                # report/worktree paths are judged on their real spelling.
                quoted = _quoted_abs_paths(line)
                # Markdown code spans can contain spaces on any platform.
                # Only treat spans beginning with an absolute path as paths;
                # command spans remain subject to the normal command scanner.
                quoted.extend(re.findall(r'`((?:/|~/)[^`\n]+)`', line))
                cands = []
                for m in re.finditer(r"(?<![A-Za-z0-9_.-])(/Users/[^`'\n，。；;）)]*|/[^\s`'\"，。；;）)]+|~/.kos-work/[^\s`'\"，。；;）)]+)", line):
                    p = m.group(1).strip().rstrip(".,:")
                    # a candidate that stops at a space inside a shlex-recovered
                    # quoted path is a truncated fragment; the full token is
                    # checked instead
                    if any(t.startswith(p) and t[len(p):len(p)+1] in (' ', '\t') for t in quoted):
                        continue
                    cands.append((p, line[max(0, m.start() - 40):m.start()], m.start()))
                for t in quoted:
                    i = line.find("'" + t + "'")
                    if i < 0:
                        i = line.find('"' + t + '"')
                    before = line[max(0, i - 40):i] if i >= 0 else ""
                    cands.append((t, before, i if i >= 0 else 0))
                for p, before, start in cands:
                    triggered = bool(re.search(r"worktree", line, re.I) and not re.search(r"(?:不建|不得建|不创建)\s*worktree", line, re.I) and p.startswith(("/", "~/")))
                    triggered = triggered or bool(re.search(r"(?:新建|创建|使用|建在|worktree 路径)[：:\s`]*$", before))
                    if not triggered or re.search(r"\.(?:py|sh)(?:\s|$)", p):
                        continue
                    if _escape_attempt(line, start, p):
                        err.append(f"E5 {os.path.basename(f)}:{n} worktree 路径不在规范目录：{p}")
                        continue
                    if _git_metadata_path(p, line):
                        continue  # git control dir, not a worktree checkout
                    normalized = os.path.normpath(os.path.expanduser(p))
                    legal = any(normalized == root or normalized.startswith(root + "/") for root in KOS_ROOTS)
                    if ".worktrees/" in p or not legal:
                        err.append(f"E5 {os.path.basename(f)}:{n} worktree 路径不在规范目录：{p}")

    def _existing(token):
        if "<" in token or ">" in token:
            return True
        path = token if os.path.isabs(token) else os.path.join(ROOT, token)
        return os.path.isfile(path)

    def _rule_explanation(line, token):
        # Commands remain actionable even when surrounded by prose about rules.
        stripped = re.sub(r"^\s*(?:(?:[-*+]\s+)|(?:\d+[.)]\s+))?", "", line).replace("`", "").strip()
        if re.match(r"(?:python\d*|xcodebuild|xcrun|swift|bash|sh|\./|/)", stripped):
            return False
        before, _, after = line.partition(token)
        rule = re.search(r"出现|禁止|禁用|不得|不应|旧值|修正|修订|误判|报错|错误|提示", before)
        consequence = re.search(r"报\s*E[67]|禁止|应为|不应|不得|误判|->|→", after)
        return bool(rule and consequence or re.search(r"禁止|禁用|不得|不应|旧值", before))

    def _script_rel(token):
        # normalize script refs to their scripts/kos/... or tools/... suffix so
        # absolute and relative spellings of the same file match each other
        for marker in ("scripts/kos/", "tools/"):
            i = token.find(marker)
            if i >= 0:
                return token[i:]
        return token

    def _allowed_new_files(content):
        # KOS-LINT-NEWFILE-001: script paths declared as （新增） inside the
        # allowed-write section are files the task will create; E6 must not
        # fire on them (the declaration makes them intentional, not typos).
        new_files = set()
        in_allow = False
        for line in content.splitlines():
            s = line.strip()
            if re.match(r"^#{1,6}\s*allow\b", s, re.I):
                in_allow = True
                continue
            if "允许写入路径" in line and (s.startswith("#") or s.startswith("- **") or s.startswith("**")):
                in_allow = True
                continue
            if s.startswith("#"):
                in_allow = False
                continue
            if in_allow and ("（新增）" in line or "(新增)" in line):
                for tok in re.findall(r"(?:/[^`'\"\n]*?/)?(?:scripts/kos|tools)/[^\s`'\"，。；;）)]+\.(?:py|sh)", line):
                    new_files.add(_script_rel(tok))
        return new_files

    def _check_e6(files, txt, err):
        flag_table = None
        flag_table_failed = False
        for f in txt:
            content = txt[f]
            if any("render_handoff_v1.py" in line and not _rule_explanation(line, "render_handoff_v1.py") for line in content.splitlines()):
                err.append(f"E6 {os.path.basename(f)} 引用了已废弃的 render_handoff_v1.py")
            handoff_lines = [line for line in content.splitlines() if re.search(r"(?:kos_handoff\.py\s+render|python3[^\n]*kos_handoff\.py)", line) and not re.search(r"出现|规则|解析到|规范目标", line)]
            if handoff_lines:
                handoff_content = "\n".join(handoff_lines)
                # KOS-PKG-LINT-E6-FIX-001: the absolute-path branch used to
                # hardcode /Users/, so a space-bearing checkout elsewhere
                # (e.g. /tmp/…/Universe Keyboard) fell through to the
                # space-free branch, which truncated at the checkout-path
                # space and produced ~13 deterministic false E6 reds.
                # Generalize to any absolute prefix: tolerate spaces (real
                # repo roots may contain them) but never cross backticks,
                # quotes, newlines, CJK or CJK punctuation — that keeps the
                # branch from swallowing unrelated prose between two paths.
                refs = re.findall(
                    r"(?:/[^\n`'\"，。；;：（）()一-鿿\u3000-\u303f\uff00-\uffef]*?/)?scripts/kos/kos_handoff\.py"
                    r"|[^\s`'\"，。；;）)]*kos_handoff\.py",
                    handoff_content)
                def _ref_ok(ref):
                    return ref.endswith("scripts/kos/kos_handoff.py") and _existing(ref)
                for ref in refs or ["kos_handoff.py"]:
                    if _ref_ok(ref):
                        continue
                    if " " in ref and any(
                        _ref_ok(tok) for tok in re.findall(r"[^\s`'\"]*kos_handoff\.py", ref)
                    ):
                        # Over-capture guard: a space-tolerant prefix may have
                        # swallowed an unrelated earlier token on the same
                        # line; the line is fine if the plain space-free
                        # kos_handoff.py token it contains resolves.
                        continue
                    err.append(f"E6 {os.path.basename(f)} 交接脚本不存在或不是 scripts/kos/kos_handoff.py：{ref}")
                # Keep the whole reference, including placeholders and absolute prefixes.
                # Same space/CJK rules as the handoff branch above: a prefix
                # may span a spaced repo root but never CJK prose between two
                # unrelated paths (KOS-PKG-LINT-E6-FIX-001).
                pattern = r"(?:/[^`'\"\n，。；;：（）()一-鿿\u3000-\u303f\uff00-\uffef]*?/)?(?:scripts/kos|tools)/[^\s`'\"，。；;）)]+\.(?:py|sh)"
                new_files = _allowed_new_files(content)
                for ref in re.findall(pattern, content):
                    if not _existing(ref):
                        if _script_rel(ref) in new_files:
                            continue  # declared （新增） in the allowed-write section
                        m = re.match(r"^tools/(.+)$", ref)
                        if m and os.path.isfile(os.path.join(H, "tools", m.group(1))):
                            continue  # short-form tools/ path that exists under $KOS_HOME/tools
                        err.append(f"E6 {os.path.basename(f)} 引用的脚本不存在：{ref}")
                if flag_table is None and not flag_table_failed:
                    flag_table = _handoff_flag_table()
                    if flag_table is None:
                        flag_table_failed = True
                if flag_table_failed:
                    err.append(f"E6 {os.path.basename(f)} 无法反射 scripts/kos/kos_handoff.py 的 argparse 子命令表（fail-closed，不静默跳过）")
                else:
                    _check_e6_handoff_invocations(f, content, flag_table, err)

    def _check_e6_handoff_invocations(f, content, table, err):
        # KOS-LINT-HANDOFF-FLAGS + O109: merge backslash continuations BEFORE
        # parsing so multi-line kos_handoff.py calls get the same hard check
        # as single-line ones — illegal flags AND missing required flags.
        import shlex
        if not table:
            return
        base = os.path.basename(f)
        relay_subs = {"final", "relay-exec", "relay-quality"}
        required = {
            "final": {"--report"},
            "relay-exec": {"--packet", "--report", "--base", "--repo"},
            "relay-quality": {"--packet", "--report", "--base", "--repo"},
        }
        needs_notice = set()
        merged = re.sub(r"\\\s*\n", " ", content)
        handoff_lines = [
            line for line in merged.splitlines()
            if re.search(r"(?:kos_handoff\.py\s+render|python3[^\n]*kos_handoff\.py)", line)
            and not re.search(r"出现|规则|解析到|规范目标", line)
        ]
        for line in handoff_lines:
            clean = re.sub(r"^\s*(?:(?:[-*+]\s+)|(?:\d+[.)]\s+))?", "", line).strip().replace("`", "")
            try:
                tokens = shlex.split(clean, comments=True)
            except ValueError:
                continue
            idx = next((i for i, t in enumerate(tokens) if t.endswith("kos_handoff.py")), None)
            if idx is None:
                continue
            rest = tokens[idx + 1:]
            sub = next((t for t in rest if not t.startswith("-")), None)
            # A prose remainder (Chinese, paths, values) is not a subcommand claim.
            if sub is None or not re.fullmatch(r"[a-z][a-z0-9-]*", sub):
                continue
            if sub not in table:
                err.append(f"E6 {base} kos_handoff 未知子命令：{sub}")
                continue
            flags = {t.split("=", 1)[0] for t in rest if t.startswith("--")}
            for t in rest:
                if t.startswith("--"):
                    flag = t.split("=", 1)[0]
                    if flag not in table[sub]:
                        err.append(f"E6 {base} kos_handoff {sub} 非法选项：{flag}")
            if sub in relay_subs:
                missing = required[sub] - flags
                if missing:
                    err.append(f"E6 {base} kos_handoff {sub} 缺少必填选项：{', '.join(sorted(missing))}")
                needs_notice.add(sub)
        if needs_notice and not re.search(r"直接作为 Markdown 原样回复|严禁外层再套代码块", content):
            err.append(
                f"E6 {base} 调用 {'/'.join(sorted(needs_notice))} 但未写明防套壳要求（直接作为 Markdown 原样回复 / 严禁外层再套代码块）"
            )

    def _handoff_flag_table():
        # KOS-TOOLS-CLEANUP-002: reflect the real argparse subparsers of the
        # adjacent scripts/kos/kos_handoff.py instead of parsing its source
        # text (which silently returned an empty table on naming drift — a
        # fail-open hole). Any import/reflection failure returns None and the
        # caller reports an explicit E6 error (fail-closed).
        import argparse as _argparse
        import importlib.util
        handoff_path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "kos_handoff.py")
        try:
            spec = importlib.util.spec_from_file_location("_kos_handoff_reflect", handoff_path)
            module = importlib.util.module_from_spec(spec)
            assert spec.loader is not None
            spec.loader.exec_module(module)
        except Exception:
            return None
        captured = {}
        orig_add_parser = _argparse._SubParsersAction.add_parser
        def _spy(self, name, *args, **kwargs):
            parser = orig_add_parser(self, name, *args, **kwargs)
            captured[name] = parser
            return parser
        _argparse._SubParsersAction.add_parser = _spy
        # KOS-REPORT-AUDIT-001 (O70): redirect stdout/stderr while calling
        # profile so argparse's usage/error noise never reaches the user's
        # terminal (reflection output is captured via the spy, not printed).
        import contextlib as _contextlib
        import io as _io
        try:
            with _contextlib.redirect_stdout(_io.StringIO()), _contextlib.redirect_stderr(_io.StringIO()):
                module.main(["profile"])
        except SystemExit:
            pass
        except Exception:
            return None
        finally:
            _argparse._SubParsersAction.add_parser = orig_add_parser
        table = {}
        for name, parser in captured.items():
            table[name] = {flag for flag in parser._option_string_actions if flag.startswith("--")}
        return table or None

    def _gate_commands(content):
        import shlex
        commands = []
        for line in re.sub(r"\\\s*\n", " ", content).splitlines():
            line = re.sub(r"^\s*(?:(?:[-*+]\s+)|(?:\d+[.)]\s+))", "", line).strip().replace("`", "")
            if line.startswith(('#', '>')):
                continue
            try:
                tokens = shlex.split(line, comments=True)
            except ValueError:
                continue
            if tokens:
                commands.append(tokens)
        return commands

    def _gate_steps(content):
        commands = _gate_commands(content)
        def executable(cmd, name):
            return any(os.path.basename(token) == name for token in cmd[:2])
        def scheme(cmd, name):
            return any(cmd[i:i+2] == ['-scheme', name] for i in range(len(cmd)-1))
        def action(cmd, name):
            return name in cmd
        return (
            any((executable(c, 'swift-format') or c[:2] == ['xcrun', 'swift-format']) and action(c, 'lint') for c in commands),
            any(executable(c, 'swift') and action(c, 'test') and any('KeyboardCore' in t for t in c) for c in commands),
            any(executable(c, 'xcodebuild') and scheme(c, 'RimeBridgeTests') and action(c, 'test') for c in commands),
            any(executable(c, 'xcodebuild') and scheme(c, 'Universe Keyboard') and action(c, 'test') and not any(t.startswith('-only-testing') for t in c) for c in commands),
            any(executable(c, 'xcodebuild') and scheme(c, 'Universe Keyboard') and action(c, 'test') and 'CODE_SIGN_IDENTITY=-' in c and any(t.startswith('-only-testing:UniverseKeyboardTests/RimeSyncModelTests/testRimeSyncSecretStorePersistsUpdatesAndDeletesAUniqueKeychainItem') for t in c) for c in commands),
            any(executable(c, 'xcodebuild') and ['-configuration', 'Release'] in [c[i:i+2] for i in range(len(c)-1)] and action(c, 'build') for c in commands),
        )

    def _check_e7(files, txt, err):
        for f in txt:
            content = txt[f]
            base = os.path.basename(f)
            if any("CODE_SIGNING_IDENTITY=-" in line and not _rule_explanation(line, "CODE_SIGNING_IDENTITY=-") for line in content.splitlines()):
                err.append(f"E7 {base} 使用了 CODE_SIGNING_IDENTITY=-，应为 CODE_SIGN_IDENTITY=-")
            # O134 r2: 「全量…门禁」带修饰词（全量 CI 质量门禁 / 全量质量门禁）
            # 与连续「全量门禁」同视为 full 声明，即使同包出现 local-fast 也
            # 不得跳过六步校验。
            full = any(re.search(r"本地[^。\n]{0,20}\bfull\b|\bfull\b[^。\n]{0,12}门禁|全量[^。\n]{0,20}门禁", line) and not re.search(r"对声明|若.*声明|出现|规则|检查.*是否齐全", line) for line in content.splitlines())
            # A mode must be declared on its own line (optionally as a heading
            # or a labelled value); merely mentioning it in prose is not a waiver.
            # O134 r2: 允许声明后跟括号 / 中文说明后缀（如
            # 「门禁：local-fast（本机定向快验）」），说明性后缀不改变声明的
            # 强制力——缺失 swift-format 或定向测试命令仍必须报错。
            local_fast = any(re.fullmatch(
                r"\s*(?:#{1,6}\s*|[-*+]\s*)?(?:(?:门禁|模式|本地门禁)\s*[:：]\s*)?"
                r"[`*]*(?:local-fast|本机定向快验)[`*]*(?:\s+[`*]*(?:local-fast|本机定向快验)[`*]*)?"
                r"(?:\s*[（(][^（）()]{0,40}[）)])*\s*",
                line, re.IGNORECASE) for line in content.splitlines())
            commands = _gate_commands(content)
            keychain = any(any(os.path.basename(t) == 'xcodebuild' for t in c[:2]) and ('CODE_SIGN_IDENTITY=-' in c or any('RimeSyncSecretStore' in t for t in c)) for c in commands)
            if local_fast and not full:
                def invokes(c, name):
                    return bool(c) and (os.path.basename(c[0]) == name or
                                        len(c) > 1 and c[0] == 'xcrun' and os.path.basename(c[1]) == name)
                format_ok = any(invokes(c, 'swift-format') and 'lint' in c and '--strict' in c for c in commands)
                core_ok = any(invokes(c, 'swift') and 'test' in c and
                              (['--package-path', 'Packages/KeyboardCore'] in [c[i:i+2] for i in range(len(c)-1)] or
                               '--package-path=Packages/KeyboardCore' in c) for c in commands)
                target_ok = any(invokes(c, 'xcodebuild') and 'test' in c and
                                any(c[i:i+2] in (['-scheme', 'Universe Keyboard'], ['-scheme', 'RimeBridgeTests']) for i in range(len(c)-1)) and
                                any(re.fullmatch(r'-only-testing:[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+(?:/[A-Za-z0-9_.-]+)?', t) for t in c)
                                for c in commands)
                missing = ([] if format_ok else ['swift-format lint --strict']) + ([] if core_ok or target_ok else ['swift test KeyboardCore 或定向 -only-testing'])
                if missing:
                    err.append(f"E7 {base} local-fast 门禁缺少步骤：{', '.join(missing)}")
            if full or (keychain and not local_fast):
                missing = [tokens[0] for tokens, present in zip(E7_REQUIRED_TOKENS, _gate_steps(content)) if not present]
                if missing:
                    err.append(f"E7 {base} 本地 full 门禁缺少步骤：{', '.join(missing)}")
            if re.search(r"与\s*CI\s*参数完整一致", content) and not re.search(r"-retry-tests-on-failure[^。\n]{0,24}(?:不属于|不含)|不含[^。\n]{0,16}(?:托管重试|-retry-tests-on-failure)", content):
                err.append(f"E7 {base} 声称与 CI 参数完整一致，但未说明 -retry-tests-on-failure 不属于本地门禁")

    def _pairs(content):
        return [(m.start(), m.end()) for m in re.finditer(r"`(/[^`]+)`(.{0,80}?)`([0-9a-f]{64})`", content)
                if not any(mark in m.group(1) for mark in ('<', '>', '*', '$', '{{'))]

    def _check_hash_pairs(files, txt, err, warn):
        for f in txt:
            content = txt[f]
            base = os.path.basename(f)
            spans = _pairs(content)
            for m in re.finditer(r"(/[^\s`]+\.md)", content):
                window = content[max(0, m.start() - 80):m.end() + 80]
                if not re.search(r"(?<![0-9a-f])[0-9a-f]{64}(?![0-9a-f])", window):
                    continue
                if any(start <= m.start() and m.end() <= end for start, end in spans):
                    continue
                warn.append(f"W5 {base} 绝对 Markdown 路径与 64 位哈希缺少反引号配对，可能无法被 kos-verify-inputs 解析：{m.group(1)}")
            declared = "kos-verify-inputs.py" in content or "冻结输入" in content
            if declared and not spans:
                err.append(f"E8 {base} 声明了冻结输入或输入校验，但没有可解析的路径与哈希配对")
            # O92 RS-2/m2: feature-grade packets must freeze an arch-* report
            # as a same-line backtick path+SHA pair (the relay arch gate reads it).
            if re.search(r"包头档位[^\n]*`feature`", content) and not re.search(
                    r"`[^`\n]+/arch-[^`\n]*\.md`[^`\n]{0,80}?`[0-9a-f]{64}`", content):
                err.append(f"E8 {base} feature 档冻结输入缺少 arch-* 报告的路径+SHA-256 同行反引号对（relay 门禁必需）")

    def _check_e9(files, txt, err):
        # E9: forbid hardcoded simulator UDID in xcodebuild -destination.
        # Accepts: id=$KOS_SIM_UDID, id=${KOS_SIM_UDID}, name=...
        # Rejects: id=<36-char UUID 8-4-4-4-12>, id=<40-char hex UDID>
        UUID_36 = re.compile(
            r'\bid=([0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12})\b'
        )
        UDID_40 = re.compile(r'\bid=([0-9A-Fa-f]{40})\b')
        for f in files:
            content = txt[f]
            base = os.path.basename(f)
            for cmd in _gate_commands(content):
                if not any(os.path.basename(t) == 'xcodebuild' for t in cmd[:2]):
                    continue
                # find -destination value(s) in this command
                dest_values = []
                for i, token in enumerate(cmd):
                    if token == '-destination' and i + 1 < len(cmd):
                        dest_values.append(cmd[i + 1])
                    elif token.startswith('-destination='):
                        dest_values.append(token[len('-destination='):])
                for dest in dest_values:
                    for pat in (UUID_36, UDID_40):
                        m = pat.search(dest)
                        if m:
                            err.append(
                                f'E9 {base} destination 写死 UDID {m.group(1)[:8]}…，'
                                f'须经 kos-sim-slot.py 动态获取'
                            )
                            break  # one error per destination token is enough

    def _check_hardcoded_next_role(files, txt, warn):
        # O85: execution / repair packets should name a duty, not a person.
        # Jack is the PM and stays explicit. Warning only — historical packets
        # must keep exiting 0.
        names = "Alex|Quinn|Nick|Lucy|Cole|Pete|Wendy|Ivy|Maya"
        name_re = re.compile(rf"(?<![A-Za-z])({names})（")
        for f in files:
            content = txt[f]
            head = "\n".join(content.splitlines()[:40])
            base = os.path.basename(f)
            is_exec = bool(re.search(
                r"角色：\s*Executor|返修|包头档位[^\n]{0,40}`(?:code-fix|feature|fix)`",
                head)) or bool(re.search(r"(?:^|-)(?:code|fix|impl)(?:-|$)", base))
            if not is_exec:
                continue
            for n, line in enumerate(content.splitlines(), 1):
                if "next_role" not in line:
                    continue
                for match in name_re.finditer(line):
                    warn.append(
                        f"W6 {base}:{n} next_role 硬编码了非 PM 人名 {match.group(1)}，"
                        "建议只写职责（如 Quality Reviewer）")

    def _check_o99_o100():
        import hashlib, shlex, subprocess
        table = _handoff_flag_table()
        required = {'relay-exec': {'--packet', '--report', '--base', '--repo'},
                    'relay-quality': {'--packet', '--report', '--base', '--repo'},
                    'final': {'--report'}}
        # Load once and fail closed if the shared parser is unavailable.
        _rf_shared, _rf_load_err = _load_review_focus_shared()
        for f, content in txt.items():
            base = os.path.basename(f)
            for n, line in enumerate(content.splitlines(), 1):
                for match in re.finditer(r'SHA-256\s*[：:=]?\s*`?([0-9A-Za-z]+)', line, re.I):
                    digest = match.group(1)
                    if len(digest) == 40 and re.fullmatch(r'[0-9a-fA-F]{40}', digest):
                        continue
                    if not re.fullmatch(r'[0-9a-fA-F]{64}', digest):
                        err.append(f'E9 {base}:{n} SHA-256 格式错误')
                        continue
                    paths = re.findall(r'`([^`]+)`', line[:match.start()])
                    paths = [p for p in paths if '/' in p and not any(x in p for x in ('<', '>', '*', '$', '{{'))]
                    if paths and not re.search(r'输出报告|未来产物|示例|占位', line):
                        path = os.path.expanduser(paths[-1])
                        path = path if os.path.isabs(path) else os.path.join(ROOT, path)
                        if os.path.isfile(path):
                            with open(path, 'rb') as source:
                                actual = hashlib.sha256(source.read()).hexdigest()
                            if actual != digest.lower():
                                err.append(f'E9 {base}:{n} SHA-256 不匹配：{paths[-1]}')
            in_allow = False
            for n, line in enumerate(content.splitlines(), 1):
                if line.startswith('#'):
                    in_allow = bool(re.search(r'允许修改|允许与禁止|允许写入|^#+\s*allow', line, re.I))
                    continue
                if not in_allow or re.search(r'新增|新建|禁止|不修改|不改', line):
                    continue
                for path in re.findall(r'`([^`\s]+/[^`\s]+)`', line):
                    if os.path.isabs(path) or any(x in path for x in ('<', '>', '*', '$', '{{')):
                        continue
                    result = subprocess.run(['git', '-C', ROOT, 'cat-file', '-e', f'{start}:{path.rstrip("/")}'], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                    if result.returncode:
                        err.append(f'E10 {base}:{n} 基线缺少允许修改路径：{path}')
            for block in re.findall(r'```(?:bash|sh|shell)?\s*\n(.*?)```', content, re.S):
                for line in re.sub(r'\\\s*\n', ' ', block).splitlines():
                    if 'kos_handoff.py' not in line:
                        continue
                    if '`' in line:
                        err.append(f'E10 {base} 交接命令含反引号')
                        continue
                    try:
                        tokens = shlex.split(line, comments=True)
                    except ValueError:
                        err.append(f'E10 {base} 交接命令无法解析')
                        continue
                    idx = next((i for i, token in enumerate(tokens) if token.endswith('kos_handoff.py')), None)
                    if idx is None:
                        continue
                    rest = tokens[idx + 1:]
                    sub = rest[0] if rest else ''
                    if not table or sub not in table:
                        err.append(f'E10 {base} 交接子命令无效：{sub}')
                        continue
                    flags = {token.split('=', 1)[0] for token in rest[1:] if token.startswith('--')}
                    unknown = flags - table[sub]
                    missing = required.get(sub, set()) - flags
                    if unknown or missing:
                        err.append(f'E10 {base} {sub} 参数错误：未知 {sorted(unknown)}，缺少 {sorted(missing)}')
            # Use the same parser as handoff; never silently fall back.
            if _rf_shared is None:
                err.append(f'E10 {base} 无法加载共享复核重点解析器（fail-closed）：{_rf_load_err}')
            elif _rf_shared._contains_review_focus_keyword(content) and not _rf_shared.parse_review_focus(content):
                err.append(f'E10 {base} 复核重点格式不符合交接脚本要求')

    # Explicit classification avoids guessing intent from incidental keywords.
    if research_mode != 'off':
        for f in files:
            content = txt[f]
            if not re.search(r'^\s*(?:任务类别|Task category)\s*[:：]\s*(?:行为对齐|behavior-alignment)\s*$', content, re.I | re.M):
                continue
            section = re.search(r'^#{1,6}\s*(?:事前调研|Research[- ]first)[^\n]*\n(.*?)(?=^#{1,6}\s|\Z)', content, re.I | re.M | re.S)
            issue = None
            if not section:
                issue = '缺少事前调研节'
            elif not re.search(r'https?://[^\s)<>]+|(?:来源|出处|Source)\s*[:：]\s*`?[^\s`<>]+/[^\s`<>]+', section.group(1), re.I):
                issue = '事前调研节缺少出处链接或仓库路径'
            if issue:
                (err if research_mode == 'error' else warn).append(
                    f'RESEARCH-FIRST {os.path.basename(f)} {issue}')

    _check_o99_o100()
    _check_e5(files, txt, err)
    _check_e6(files, txt, err)
    _check_e7(files, txt, err)
    _check_e9(files, txt, err)
    _check_hash_pairs(files, txt, err, warn)
    _check_hardcoded_next_role(files, txt, warn)
    for e in err: print(e)
    for w in warn: print(w)
    print(f"== 错误 {len(err)}，提示 {len(warn)}")
    sys.exit(1 if err else 0)

if __name__ == "__main__":
    main()
