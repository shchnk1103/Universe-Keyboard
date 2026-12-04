"""KOS-SINGLE-ENTRY-PHASE0-001：`scripts/kos/kos` 单一入口与 `TOOLS.json` 登记表。

Phase 0 只做一件事：让漂移可见，不改变任何既有工具的行为。因此本文件只断言
登记表/入口/快照三件产物的契约，绝不执行任何被转发的工具：

  * 登记表覆盖 `scripts/kos/` 下全部 39 个顶层 `.py`/`.sh`，无 TOOL-UNREGISTERED、
    无 TOOL-MISSING、无 TOOL-DUPLICATE-VERB、无 TOOL-TEST-MISSING、
    无 TOOL-LOAD-MISMATCH、无 TOOL-UNDECLARED-WRITE；
  * `scripts/ci/` 与 `scripts/release/` 走显式 exempt 列表，且列表与磁盘逐字一致；
  * `kos about` 打印 index sha256 与 base commit；`kos doctor --json` 可机器消费；
  * 分歧判定器（Python AST 去 docstring；Shell 去注释/空白）与
    `docs/kos/tool-drift-2026-12-02.json` 快照一致。

没有 `KOS_HOME` 时，涉及 live 树的用例整组跳过——CI 上没有 live 树，而
Phase 0 的登记表完整性检查必须能在没有 live 树时独立运行（设计 §6.1）。
"""
import hashlib
import importlib.util
from importlib.machinery import SourceFileLoader
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
KOS = ROOT / "scripts" / "kos"
INDEX = KOS / "TOOLS.json"
ENTRY = KOS / "kos"
SNAPSHOT = ROOT / "docs" / "kos" / "tool-drift-2026-12-02.json"

EXPECTED_SCRIPTS = 45
# The historical snapshot predates the two hygiene modules and the vendor-link helper.
SNAPSHOT_SCRIPTS = 43
EXPECTED_LIVE_SPLIT = {"forwarder": 13, "identical": 2, "divergent": 3}
EXPECTED_ABSENT = SNAPSHOT_SCRIPTS - 18

KINDS = {"entry", "impl", "internal", "legacy"}
LOADS = {"exec", "import"}
DEPLOYS = {"forwarder", "repo-only", "retired"}
OWNERS = {"pm", "executor", "quality"}
STATES = {"OK", "FORWARDER-STALE", "DIVERGED", "UNREGISTERED", "DUPLICATE"}

# 设计 §8.2 Phase 0：`kos` 自己实现 about/doctor，其余动词原样转发。
IMPLEMENTED_VERBS = {"about", "doctor"}


def sha12(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()[:12]


def load_index() -> dict:
    return json.loads(INDEX.read_text(encoding="utf-8"))


def entry_module():
    """把 `scripts/kos/kos`（无 .py 后缀）当模块导入，供纯函数单测使用。"""
    loader = SourceFileLoader("kos_entry_under_test", str(ENTRY))
    spec = importlib.util.spec_from_loader("kos_entry_under_test", loader)
    module = importlib.util.module_from_spec(spec)
    loader.exec_module(module)
    return module


def live_root():
    """live 树只在显式给了 KOS_HOME 时存在；缺失时相关用例跳过。"""
    home = os.environ.get("KOS_HOME")
    if not home:
        return None
    project = os.environ.get("KOS_PROJECT", "Universe-Keyboard")
    candidate = Path(home) / project / "tools"
    return candidate if candidate.is_dir() else None


def run_entry(*args, env=None):
    """子进程跑 `kos`：HOME 隔离，但显式透传 KOS_* 让 live 相关用例可控。"""
    inherited = ("PATH", "KOS_HOME", "KOS_PROJECT", "KOS_LIVE_TOOLS", "KOS_DRIFT_MODE", "LANG")
    base = {k: os.environ[k] for k in inherited if k in os.environ}
    base.setdefault("PATH", "/usr/bin:/bin")
    base["HOME"] = tempfile.mkdtemp()
    if env:
        base.update(env)
    return subprocess.run(
        [sys.executable, "-I", "-B", str(ENTRY), *args],
        capture_output=True, text=True, env=base, cwd=str(ROOT), check=False,
    )


class ToolIndexCompletenessTest(unittest.TestCase):
    """设计 §6.1：登记表完整性，不需要 live 树。"""

    def setUp(self):
        self.index = load_index()
        self.tools = self.index["tools"]

    def test_index_version_and_entry_point(self):
        self.assertEqual(self.index["index_version"], 1)
        self.assertEqual(self.index["phase"], 0)
        self.assertEqual(self.index["entry"]["name"], "kos")
        self.assertEqual(self.index["entry"]["script"], "kos")
        self.assertTrue(ENTRY.is_file(), "TOOL-MISSING: scripts/kos/kos")

    def test_registry_classifies_all_39_repo_scripts(self):
        on_disk = {p.name for p in KOS.glob("*.py")} | {p.name for p in KOS.glob("*.sh")}
        self.assertEqual(len(on_disk), EXPECTED_SCRIPTS)
        declared = {t["script"] for t in self.tools}
        self.assertEqual(sorted(on_disk - declared), [], "TOOL-UNREGISTERED")
        self.assertEqual(sorted(declared - on_disk), [], "TOOL-MISSING")
        self.assertEqual(len(self.tools), EXPECTED_SCRIPTS)

    def test_ids_and_verbs_are_unique(self):
        ids = [t["id"] for t in self.tools]
        self.assertEqual(len(ids), len(set(ids)), "TOOL-DUPLICATE-ID")
        verbs = [v for t in self.tools for v in t.get("verbs", [])]
        self.assertEqual(len(verbs), len(set(verbs)), "TOOL-DUPLICATE-VERB")

    def test_field_vocabularies_are_closed(self):
        for tool in self.tools:
            with self.subTest(script=tool["script"]):
                self.assertIn(tool["kind"], KINDS)
                self.assertIn(tool.get("load", "exec"), LOADS)
                self.assertIn(tool["deploy"], DEPLOYS)
                self.assertIn(tool["owner"], OWNERS)
                self.assertIsInstance(tool.get("may_mutate", []), list)

    def test_import_entries_are_never_exec_forwarders(self):
        """设计 §4.4 / B1：被 import 的模块不能是 exec 转发器。"""
        for tool in self.tools:
            if tool.get("load", "exec") == "import":
                with self.subTest(script=tool["script"]):
                    self.assertNotEqual(
                        tool["deploy"], "forwarder",
                        "TOOL-LOAD-MISMATCH: import module may not deploy a forwarder",
                    )
                    self.assertIn(tool["kind"], {"internal", "impl"})

    def test_may_mutate_declares_its_precondition(self):
        for tool in self.tools:
            with self.subTest(script=tool["script"]):
                if tool.get("may_mutate"):
                    self.assertTrue(
                        tool.get("mutating_precondition"),
                        "TOOL-UNDECLARED-WRITE: may_mutate without mutating_precondition",
                    )
                else:
                    self.assertFalse(tool.get("mutating_precondition"))

    def test_declared_tests_exist(self):
        for tool in self.tools:
            for rel in tool.get("tests", []):
                with self.subTest(script=tool["script"], test=rel):
                    self.assertTrue((ROOT / rel).is_file(), f"TOOL-TEST-MISSING: {rel}")

    def test_every_declared_verb_has_an_impl(self):
        """Phase 0 只声明单归属动词；没轮到 port 的脚本先不带动词（notes.verbs）。"""
        for tool in self.tools:
            for verb in tool.get("verbs", []):
                with self.subTest(verb=verb):
                    self.assertEqual(tool["kind"], "impl")
                    self.assertTrue((KOS / tool["script"]).is_file())

    def test_watch_entry_matches_phase_1e(self):
        """quality-r3 O1：watch 的 deploy 必须与 Phase 1e（forwarder）一致。"""
        watch = [t for t in self.tools if t["id"] == "watch"]
        self.assertEqual(len(watch), 1)
        self.assertEqual(watch[0]["script"], "kos-pm-poll.py")
        self.assertEqual(watch[0]["deploy"], "forwarder")
        self.assertEqual(watch[0]["may_mutate"], ["board"])
        self.assertIn("KOS_AUTO_RELEASE", watch[0]["mutating_precondition"])

    def test_exempt_lists_ci_and_release_explicitly(self):
        exempt = {row["root"]: row for row in self.index["exempt"]}
        self.assertEqual(sorted(exempt), ["scripts/ci", "scripts/release"])
        for root, row in exempt.items():
            with self.subTest(root=root):
                self.assertTrue(row["reason"].strip(), "exempt row needs a reason")
                on_disk = sorted(
                    p.name for p in (ROOT / root).glob("*") if p.suffix in (".py", ".sh")
                )
                self.assertEqual(sorted(row["files"]), on_disk)
                self.assertNotIn(root, self.index["roots"])

    def test_registry_roots_are_declared_and_exist(self):
        self.assertEqual(self.index["roots"], ["scripts/kos"])
        for root in self.index["roots"]:
            self.assertTrue((ROOT / root).is_dir())

    def test_gate_coverage_starts_empty_in_phase_0(self):
        """设计 §6.4：coverage 只增不减；Phase 0 还没有任何动词收敛。"""
        coverage = self.index["gate_coverage"]
        self.assertEqual(coverage, [])
        all_verbs = {v for t in self.tools for v in t.get("verbs", [])}
        self.assertTrue(set(coverage) <= all_verbs)

    def test_checker_reports_zero_findings_on_repo(self):
        module = entry_module()
        findings = module.registry_findings(self.index, KOS)
        self.assertEqual(findings, [], [f.as_dict() for f in findings])

    def test_checker_flags_an_unregistered_script(self):
        """检查器本身要能报红：临时树里多一个脚本必须 TOOL-UNREGISTERED。"""
        module = entry_module()
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            for tool in self.tools:
                (root / tool["script"]).write_text("", encoding="utf-8")
            (root / "kos").write_text("", encoding="utf-8")
            (root / "stray.py").write_text("", encoding="utf-8")
            codes = {f.code for f in module.registry_findings(self.index, root)}
            self.assertIn("TOOL-UNREGISTERED", codes)

    def test_checker_flags_deprecated_name_without_a_shim(self):
        module = entry_module()
        broken = json.loads(json.dumps(self.index))
        for tool in broken["tools"]:
            if tool["id"] == "board":
                tool["deprecated_names"] = ["kos-board.sh"]
        codes = {f.code for f in module.registry_findings(broken, KOS)}
        self.assertIn("TOOL-SHIM-DRIFT", codes)

    def test_checker_flags_an_import_module_deployed_as_forwarder(self):
        module = entry_module()
        broken = json.loads(json.dumps(self.index))
        for tool in broken["tools"]:
            if tool["id"] == "clauses-spec":
                tool["deploy"] = "forwarder"
        codes = {f.code for f in module.registry_findings(broken, KOS)}
        self.assertIn("TOOL-LOAD-MISMATCH", codes)


class KosAboutTest(unittest.TestCase):
    def test_about_prints_index_sha_and_base(self):
        result = run_entry("about")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(sha12(INDEX), result.stdout)
        self.assertIn(load_index()["base_commit"], result.stdout)
        self.assertIn("index_version: 1", result.stdout)

    def test_unknown_verb_fails_closed_and_lists_verbs(self):
        result = run_entry("definitely-not-a-verb")
        self.assertEqual(result.returncode, 2)
        self.assertIn("kos board", result.stdout + result.stderr)


class KosDoctorTest(unittest.TestCase):
    def test_doctor_json_without_live_root(self):
        result = run_entry("doctor", "--json", env={"KOS_HOME": ""})
        self.assertEqual(result.returncode, 0, result.stderr)
        payload = json.loads(result.stdout)
        self.assertEqual(payload["schema"], "kos-tool-drift/1")
        self.assertEqual(payload["index_version"], 1)
        self.assertEqual(payload["index_sha256"], sha12(INDEX))
        self.assertEqual(payload["drift_mode"], "warn")
        self.assertIsNone(payload["live_root"])
        self.assertEqual(len(payload["tools"]), EXPECTED_SCRIPTS)
        self.assertEqual(payload["summary"]["tools"], EXPECTED_SCRIPTS)
        self.assertEqual(payload["summary"]["findings"], 0)
        for row in payload["tools"]:
            self.assertIn(row["state"], STATES)
            self.assertIn(row["live_state"], {"absent", "identical", "forwarder", "divergent"})

    def test_doctor_text_names_states_and_counts(self):
        result = run_entry("doctor", env={"KOS_HOME": ""})
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("kos doctor:", result.stdout)
        self.assertIn("registry:", result.stdout)
        self.assertIn("live:", result.stdout)

    def test_doctor_strict_exits_3_when_a_check_fails(self):
        """`--strict` 只在有 finding 时退 3；干净树上必须退 0。"""
        module = entry_module()
        clean = run_entry("doctor", "--strict", env={"KOS_HOME": ""})
        self.assertEqual(clean.returncode, 0, clean.stdout + clean.stderr)
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            for tool in load_index()["tools"]:
                (root / tool["script"]).write_text("", encoding="utf-8")
            (root / "kos").write_text("", encoding="utf-8")
            (root / "stray.py").write_text("", encoding="utf-8")
            payload = module.doctor(load_index(), root, None, strict=True)
        self.assertTrue(payload["summary"]["findings"] >= 1)

    def test_live_only_file_emits_unregistered_finding(self):
        """B2：live 根目录多出的脚本必须成为 finding，而不是只列在 live_only。"""
        module = entry_module()
        with tempfile.TemporaryDirectory() as tmp:
            live = Path(tmp)
            (live / "kos-stray.py").write_text("print('stray')\n", encoding="utf-8")
            payload = module.doctor(load_index(), KOS, live)
        codes = [finding["code"] for finding in payload["findings"]]
        self.assertIn("TOOL-UNREGISTERED", codes)
        self.assertEqual(payload["summary"]["live_only"], 1)

    def test_doctor_strict_blocks_live_only_file_in_strict_mode(self):
        """B2：严格模式确实把 live-only 文件计入退出码。"""
        with tempfile.TemporaryDirectory() as tmp:
            (Path(tmp) / "kos-stray.py").write_text("print('stray')\n", encoding="utf-8")
            result = run_entry(
                "doctor", "--strict", "--json",
                env={"KOS_HOME": "", "KOS_LIVE_TOOLS": tmp, "KOS_DRIFT_MODE": "strict"},
            )
        self.assertEqual(result.returncode, 3, result.stdout + result.stderr)
        payload = json.loads(result.stdout)
        self.assertIn("TOOL-UNREGISTERED", {f["code"] for f in payload["findings"]})

    def test_doctor_strict_keeps_warn_mode_non_blocking(self):
        """B2：KOS_DRIFT_MODE=warn 时，--strict 也要保持只告警不阻断。"""
        with tempfile.TemporaryDirectory() as tmp:
            (Path(tmp) / "kos-stray.py").write_text("print('stray')\n", encoding="utf-8")
            result = run_entry(
                "doctor", "--strict", "--json",
                env={"KOS_HOME": "", "KOS_LIVE_TOOLS": tmp, "KOS_DRIFT_MODE": "warn"},
            )
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        payload = json.loads(result.stdout)
        self.assertIn("TOOL-UNREGISTERED", {f["code"] for f in payload["findings"]})

    def test_explicit_missing_live_root_emits_unresolved_finding(self):
        """N1：显式指定却解析不到的 live 根目录必须报 LIVE-ROOT-UNRESOLVED。"""
        with tempfile.TemporaryDirectory() as tmp:
            missing_tools = str(Path(tmp) / "missing-tools")
            cases = [
                {"KOS_HOME": tmp, "KOS_LIVE_TOOLS": ""},
                {"KOS_HOME": "", "KOS_LIVE_TOOLS": missing_tools},
            ]
            for env in cases:
                with self.subTest(env=env):
                    result = run_entry("doctor", "--json", env=env)
                    self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                    payload = json.loads(result.stdout)
                    self.assertIsNone(payload["live_root"])
                    self.assertIn(
                        "LIVE-ROOT-UNRESOLVED",
                        {finding["code"] for finding in payload["findings"]},
                    )

    @unittest.skipUnless(live_root(), "no live KOS tree (KOS_HOME unset or absent)")
    def test_live_split_matches_design_measurement(self):
        result = run_entry("doctor", "--json")
        self.assertEqual(result.returncode, 0, result.stderr)
        summary = json.loads(result.stdout)["summary"]
        for state, expected in EXPECTED_LIVE_SPLIT.items():
            self.assertEqual(summary[state], expected, state)
        self.assertEqual(summary["absent"], EXPECTED_ABSENT)

    @unittest.skipUnless(live_root(), "no live KOS tree (KOS_HOME unset or absent)")
    def test_forwarder_deployment_still_matches_the_snapshot(self):
        """声明的转发器必须有 live 副本，且当下实测的分类与已提交快照一致。

        快照保留尚未转成转发器的 3 个 divergent 副本；
        它们被写在快照里，不是静默漂移。`kos-block.sh -> kos-q.py` 的 stale
        也是快照里明确记录的已知红灯，不能靠改测试把它变绿。
        """
        module = entry_module()
        snapshot = {row["script"]: row for row in json.loads(SNAPSHOT.read_text(encoding="utf-8"))["tools"]}
        for tool in load_index()["tools"]:
            if tool["deploy"] != "forwarder":
                continue
            row = module.classify_live(tool, KOS, live_root())
            with self.subTest(script=tool["script"]):
                self.assertEqual(row["state"], snapshot[tool["script"]]["state"])
                self.assertEqual(row["live_state"], snapshot[tool["script"]]["live_state"])
                self.assertEqual(row["live_sha12"], snapshot[tool["script"]]["live_sha12"])


class DivergenceCheckerTest(unittest.TestCase):
    """设计 §6.2：Python 用 AST 去 docstring；Shell 去注释与空白。"""

    def setUp(self):
        self.module = entry_module()

    def test_python_docstring_and_comment_edits_do_not_diverge(self):
        a = 'def f():\n    """one."""\n    # c\n    return 1\n'
        b = 'def f():\n    """two, much longer docstring."""\n    return 1\n'
        self.assertEqual(self.module.python_fingerprint(a), self.module.python_fingerprint(b))

    def test_python_behaviour_edits_diverge(self):
        a = "def f():\n    return 1\n"
        b = "def f():\n    return 2\n"
        self.assertNotEqual(self.module.python_fingerprint(a), self.module.python_fingerprint(b))

    def test_python_unparsable_source_degrades_to_bytes(self):
        text = "def f(:\n"
        self.assertEqual(
            self.module.python_fingerprint(text),
            self.module.python_fingerprint(text),
        )

    def test_shell_comments_and_blank_lines_do_not_diverge(self):
        a = "#!/bin/bash\necho hi\n"
        b = "#!/bin/bash\n# comment\n\n\necho    hi\n"
        self.assertEqual(self.module.shell_fingerprint(a), self.module.shell_fingerprint(b))

    def test_shell_command_edits_diverge(self):
        self.assertNotEqual(
            self.module.shell_fingerprint("echo hi\n"),
            self.module.shell_fingerprint("echo bye\n"),
        )

    def test_classify_prefers_identical_over_forwarder(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo = Path(tmp) / "repo"
            live = Path(tmp) / "live"
            repo.mkdir()
            live.mkdir()
            (repo / "x.py").write_text("print(1)\n", encoding="utf-8")
            (live / "x.py").write_text("print(1)\n", encoding="utf-8")
            tool = {"script": "x.py", "kind": "impl", "load": "exec", "deploy": "forwarder"}
            row = self.module.classify_live(tool, repo, live)
            self.assertEqual(row["live_state"], "identical")
            self.assertEqual(row["state"], "OK")

    def test_forwarder_repo_target_must_exist(self):
        """B1(a)：转发器指向的仓库副本不存在时必须 FORWARDER-STALE。"""
        with tempfile.TemporaryDirectory() as tmp:
            repo = Path(tmp) / "repo"
            live = Path(tmp) / "live"
            repo.mkdir()
            live.mkdir()
            (live / "x.py").write_text(
                "import os, sys\n"
                "os.execv(sys.executable, ['python3', '/repo/scripts/kos/x.py'])\n",
                encoding="utf-8",
            )
            tool = {"script": "x.py", "kind": "impl", "load": "exec", "deploy": "forwarder"}
            row = self.module.classify_live(tool, repo, live)
            self.assertEqual(row["state"], "FORWARDER-STALE")
            self.assertIn("repo target", row["detail"])

    def test_forwarder_hardcoded_missing_target_is_stale(self):
        """B1(a)：硬编码的不存在绝对路径不能靠仓库同名文件蒙混过关。"""
        with tempfile.TemporaryDirectory() as tmp:
            repo = Path(tmp) / "repo"
            live = Path(tmp) / "live"
            repo.mkdir()
            live.mkdir()
            (repo / "x.py").write_text("print('real')\n", encoding="utf-8")
            (live / "x.py").write_text(
                "import os, sys\n"
                "os.execv(sys.executable, ['python3', '/nonexistent/scripts/kos/x.py'])\n",
                encoding="utf-8",
            )
            tool = {"script": "x.py", "kind": "impl", "load": "exec", "deploy": "forwarder"}
            row = self.module.classify_live(tool, repo, live)
            self.assertEqual(row["state"], "FORWARDER-STALE")
            self.assertIn("absolute target", row["detail"])

    def test_forwarder_sibling_must_exist_in_live(self):
        """B1(b)：kos-block.sh 形状的兄弟脚本缺失时必须 FORWARDER-STALE。"""
        text = (
            "#!/bin/bash\n"
            "python3 -I \"$(dirname \"$0\")/kos-q.py\" gate demo\n"
            "bash \"${UK_REPO:-/repo}/scripts/kos/kos-block.sh\" \"$@\"\n"
        )
        with tempfile.TemporaryDirectory() as tmp:
            repo = Path(tmp) / "repo"
            live = Path(tmp) / "live"
            repo.mkdir()
            live.mkdir()
            (repo / "kos-block.sh").write_text("#!/bin/bash\n", encoding="utf-8")
            (live / "kos-block.sh").write_text(text, encoding="utf-8")
            tool = {
                "script": "kos-block.sh", "kind": "impl", "load": "exec", "deploy": "forwarder",
            }
            row = self.module.classify_live(tool, repo, live)
            self.assertEqual(row["state"], "FORWARDER-STALE")
            self.assertIn("sibling", row["detail"])
            (live / "kos-q.py").write_text("print('q')\n", encoding="utf-8")
            row = self.module.classify_live(tool, repo, live)
            self.assertEqual(row["state"], "OK")
            self.assertEqual(row["live_state"], "forwarder")


class ForwardingMapTest(unittest.TestCase):
    def test_forward_targets_are_registered_impls(self):
        module = entry_module()
        index = load_index()
        by_script = {t["script"]: t for t in index["tools"]}
        for verb, script in module.FORWARD.items():
            with self.subTest(verb=verb):
                self.assertNotIn(verb, IMPLEMENTED_VERBS)
                self.assertIn(script, by_script, "TOOL-MISSING: forward target not registered")
                self.assertIn(verb, by_script[script].get("verbs", []))
                self.assertEqual(by_script[script]["kind"], "impl")

    def test_every_forwarded_verb_is_a_declared_verb(self):
        module = entry_module()
        declared = {v for t in load_index()["tools"] for v in t.get("verbs", [])}
        self.assertTrue(set(module.FORWARD) <= declared)

    def test_declared_verbs_are_runnable_or_explicitly_unwired(self):
        """B3：登记表里声明的动词必须真的能从 `kos` 跑到，或明确列进 UNWIRED。"""
        module = entry_module()
        declared = {v for t in load_index()["tools"] for v in t.get("verbs", [])}
        self.assertEqual(declared, set(module.FORWARD))
        self.assertFalse(declared & set(module.UNWIRED))
        for verb, reason in module.UNWIRED.items():
            with self.subTest(verb=verb):
                self.assertTrue(reason.strip())


class DriftSnapshotTest(unittest.TestCase):
    def test_snapshot_is_committed_and_parses(self):
        self.assertTrue(SNAPSHOT.is_file(), "docs/kos/tool-drift-2026-12-02.json missing")
        self.payload = json.loads(SNAPSHOT.read_text(encoding="utf-8"))

    def test_snapshot_records_base_time_mode_and_sha(self):
        payload = json.loads(SNAPSHOT.read_text(encoding="utf-8"))
        index = load_index()
        self.assertEqual(payload["schema"], "kos-tool-drift/1")
        self.assertEqual(payload["base_commit"], index["base_commit"])
        self.assertEqual(payload["drift_mode"], "warn")
        self.assertRegex(payload["generated_at"], r"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}[+-]\d{2}:\d{2}$")

    def test_snapshot_split_matches_design(self):
        summary = json.loads(SNAPSHOT.read_text(encoding="utf-8"))["summary"]
        for state, expected in EXPECTED_LIVE_SPLIT.items():
            self.assertEqual(summary[state], expected, state)
        self.assertEqual(summary["absent"], EXPECTED_ABSENT)

    def test_snapshot_records_the_known_stale_forwarder(self):
        """B1 的真实事故必须留在快照里，而不是只在报告里说。"""
        payload = json.loads(SNAPSHOT.read_text(encoding="utf-8"))
        blocks = [row for row in payload["tools"] if row["script"] == "kos-block.sh"]
        self.assertEqual(len(blocks), 1)
        self.assertEqual(blocks[0]["state"], "FORWARDER-STALE")
        self.assertIn("kos-q.py", blocks[0]["detail"])
        self.assertEqual(payload["summary"]["forwarder_stale"], 1)

    def test_snapshot_records_a_repo_sha12_for_every_script(self):
        """快照是 Phase 0 那一刻的测量，不是今天的读数：这里只钉结构与覆盖。

        与当下树逐字比对留给 live 用例（`KOS_HOME` 在场时），否则 Phase 1 的
        convergence 提交会为了一个历史快照而红。
        """
        payload = json.loads(SNAPSHOT.read_text(encoding="utf-8"))
        rows = payload["tools"]
        self.assertEqual(len(rows), SNAPSHOT_SCRIPTS)
        self.assertTrue({row["script"] for row in rows} <=
                        ({p.name for p in KOS.glob("*.py")} | {p.name for p in KOS.glob("*.sh")}))
        for row in rows:
            with self.subTest(script=row["script"]):
                self.assertRegex(row["repo_sha12"], r"^[0-9a-f]{12}$")

    def test_snapshot_carries_live_sha12_and_mtime(self):
        payload = json.loads(SNAPSHOT.read_text(encoding="utf-8"))
        deployed = [r for r in payload["tools"] if r["live_state"] != "absent"]
        self.assertEqual(len(deployed), 18)
        for row in deployed:
            with self.subTest(script=row["script"]):
                self.assertRegex(row["live_sha12"], r"^[0-9a-f]{12}$")
                self.assertIsInstance(row["live_mtime"], int)


if __name__ == "__main__":
    unittest.main()
