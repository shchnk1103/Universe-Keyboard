"""KOS-SEAL-BASESHA-ASSERT-001: tests for the derived-base seal entry point.

The seal tool has one promise: it must be unable to report a green seal for a
test job that never ran. These tests stub the GitHub side entirely and build
throw-away git repositories for the base-derivation side.
"""

from __future__ import annotations

import importlib.util
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


SCRIPT = Path(__file__).parents[1] / "seal_run.py"
SPEC = importlib.util.spec_from_file_location("seal_run", SCRIPT)
assert SPEC is not None and SPEC.loader is not None
SEAL = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = SEAL
SPEC.loader.exec_module(SEAL)


GIT_ENV = {
    "GIT_AUTHOR_NAME": "seal-test",
    "GIT_AUTHOR_EMAIL": "seal-test@example.invalid",
    "GIT_COMMITTER_NAME": "seal-test",
    "GIT_COMMITTER_EMAIL": "seal-test@example.invalid",
}


def run_git(repository: Path, *args: str) -> str:
    env = dict(os.environ, **GIT_ENV)
    result = subprocess.run(
        ["git", *args],
        cwd=repository,
        check=True,
        capture_output=True,
        text=True,
        env=env,
    )
    return result.stdout.strip()


def commit_file(repository: Path, relative: str, text: str, message: str) -> str:
    target = repository / relative
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_text(text, encoding="utf-8")
    run_git(repository, "add", "-A")
    run_git(repository, "commit", "-q", "-m", message)
    return run_git(repository, "rev-parse", "HEAD")


def workflow_job(name, conclusion="success", steps=1):
    """Shape of one entry in `gh run view --json jobs`."""

    return {
        "name": name,
        "databaseId": abs(hash(name)) % 10_000_000,
        "status": "completed",
        "conclusion": conclusion,
        "steps": [{"name": f"step-{index}", "conclusion": "success"} for index in range(steps)],
    }


def run_payload(tip, jobs, conclusion="success"):
    return {
        "status": "completed",
        "conclusion": conclusion,
        "headSha": tip,
        "jobs": jobs,
    }


class RepoFixture(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.repo = self.root / "repo"
        self.repo.mkdir()
        run_git(self.repo, "init", "-q", "-b", "main")
        self.sealed = commit_file(self.repo, "docs/ledger.md", "v1\n", "seal one")
        self.tip = commit_file(self.repo, "Keyboard/Key.swift", "v2\n", "version work")
        self.ledger = self.root / "seal-ledger.json"
        self.ledger.write_text(
            json.dumps({"version": 1, "sealed_tip": self.sealed, "run_id": 100}),
            encoding="utf-8",
        )


class DeriveBaseTests(RepoFixture):
    def test_derives_recorded_seal_as_base(self):
        base = SEAL.derive_base(self.repo, self.ledger, self.tip)
        self.assertEqual(base, self.sealed)

    def test_missing_ledger_refuses(self):
        with self.assertRaises(SEAL.SealError):
            SEAL.derive_base(self.repo, self.root / "absent.json", self.tip)

    def test_recorded_seal_on_unrelated_history_refuses(self):
        # A ledger from another lineage must never be accepted as the base.
        run_git(self.repo, "checkout", "-q", "--orphan", "other")
        run_git(self.repo, "rm", "-q", "-rf", ".")
        foreign = commit_file(self.repo, "Keyboard/Other.swift", "x\n", "foreign")
        run_git(self.repo, "checkout", "-q", "main")
        self.ledger.write_text(
            json.dumps({"version": 1, "sealed_tip": foreign}), encoding="utf-8"
        )
        with self.assertRaises(SEAL.SealError):
            SEAL.derive_base(self.repo, self.ledger, self.tip)

    def test_tip_already_sealed_refuses(self):
        self.ledger.write_text(
            json.dumps({"version": 1, "sealed_tip": self.tip}), encoding="utf-8"
        )
        with self.assertRaises(SEAL.SealError):
            SEAL.derive_base(self.repo, self.ledger, self.tip)

    def test_reported_base_covers_every_commit_in_the_version(self):
        # The 2026-12-01 failure: only the last commit was compared. The derived
        # base must make the diff span the whole version (two commits here).
        second = commit_file(self.repo, "Keyboard/Extra.swift", "v3\n", "more version work")
        base = SEAL.derive_base(self.repo, self.ledger, second)
        paths = SEAL.changed_paths(self.repo, base, second)
        self.assertIn("Keyboard/Key.swift", paths)
        self.assertIn("Keyboard/Extra.swift", paths)


class PlanTests(RepoFixture):
    def test_plan_table_lists_module_job_and_will_run(self):
        plan = SEAL.build_plan(
            ["Keyboard/Key.swift"], "keyboard_ui_only"
        )
        self.assertFalse(plan.errors)
        rendered = SEAL.render_plan(plan)
        self.assertIn("keyboard-ui", rendered)
        self.assertIn("test-app-keyboard", rendered)
        self.assertIn("yes", rendered)

    def test_required_job_skipped_by_run_set_is_refused(self):
        # The run set (classifier output) says docs_only, but a source path
        # changed. The seal must refuse to dispatch, not print a green table.
        plan = SEAL.build_plan(["Universe Keyboard/App.swift"], "docs_only")
        self.assertTrue(plan.errors)
        rendered = SEAL.render_plan(plan)
        self.assertIn("test-app-keyboard", rendered)
        self.assertIn("no", rendered)

    def test_unclassified_path_requires_every_heavy_job(self):
        plan = SEAL.build_plan(["support/build-input.sh"], "full")
        self.assertFalse(plan.errors)
        required = {row.job for row in plan.rows}
        for job in SEAL.HEAVY_JOB_NAMES:
            self.assertIn(job, required)

    def test_docs_only_change_requires_no_heavy_job(self):
        plan = SEAL.build_plan(["docs/notes.md"], "docs_only")
        self.assertFalse(plan.errors)
        self.assertEqual({row.job for row in plan.rows}, set())

    def test_sync_change_requires_keychain_job(self):
        plan = SEAL.build_plan(
            ["Packages/RimeBridge/Sources/Sync/KeychainStore.swift"],
            "rimebridge_sync_only",
        )
        self.assertFalse(plan.errors)
        self.assertIn("test-rime-sync-keychain", {row.job for row in plan.rows})


class VerifyTests(unittest.TestCase):
    TIP = "a" * 40
    BASE = "b" * 40
    REQUIRED = ["test-keyboardcore", "test-app-keyboard"]

    def verify(self, payload):
        return SEAL.verify_run(payload, self.REQUIRED, self.TIP, repo="owner/repo")

    def test_all_good_path_passes(self):
        payload = run_payload(
            self.TIP,
            [
                workflow_job("classify-change"),
                workflow_job("lightweight-checks"),
                workflow_job("test-keyboardcore"),
                workflow_job("test-app-keyboard"),
                workflow_job("final-quality-gate"),
            ],
        )
        result = self.verify(payload)
        self.assertTrue(result.passed, result.failures)
        self.assertEqual(result.jobs["test-keyboardcore"].steps, 1)

    def test_job_with_zero_steps_fails_with_rerun_command(self):
        payload = run_payload(
            self.TIP,
            [
                workflow_job("classify-change"),
                workflow_job("lightweight-checks"),
                workflow_job("test-keyboardcore", conclusion="failure", steps=0),
                workflow_job("test-app-keyboard"),
                workflow_job("final-quality-gate"),
            ],
        )
        result = self.verify(payload)
        self.assertFalse(result.passed)
        text = "\n".join(result.failures)
        self.assertIn("test-keyboardcore", text)
        self.assertIn("steps=0", text)
        self.assertIn("gh run rerun", text)

    def test_missing_required_job_fails(self):
        payload = run_payload(
            self.TIP,
            [
                workflow_job("classify-change"),
                workflow_job("lightweight-checks"),
                workflow_job("final-quality-gate"),
            ],
        )
        result = self.verify(payload)
        self.assertFalse(result.passed)
        self.assertIn("test-keyboardcore", "\n".join(result.failures))

    def test_head_sha_mismatch_fails(self):
        payload = run_payload(
            "c" * 40,
            [
                workflow_job("classify-change"),
                workflow_job("lightweight-checks"),
                workflow_job("test-keyboardcore"),
                workflow_job("test-app-keyboard"),
                workflow_job("final-quality-gate"),
            ],
        )
        result = self.verify(payload)
        self.assertFalse(result.passed)
        self.assertIn("headSha", "\n".join(result.failures))


class FakeGithub:
    """Stub of the `gh` surface used by the seal tool."""

    def __init__(self, payload, run_id=4242, tip=None):
        self.payload = payload
        self.run_id = run_id
        self.tip = tip
        self.dispatched = []

    def dispatch(self, ref, base_sha):
        self.dispatched.append({"ref": ref, "base_sha": base_sha})

    def find_dispatched_run(self, tip_sha, since_epoch):
        return {"databaseId": self.run_id, "headSha": tip_sha, "createdAt": "2026-12-01T00:00:00Z"}

    def run_detail(self, run_id):
        return self.payload

    def rerun_command(self, run_id, database_id):
        return f"gh run rerun {run_id} --repo owner/repo --job {database_id}"


class FixedClassifier:
    """Stand-in for classify_paths that returns a chosen tier name."""

    def __init__(self, name):
        self.name = name

    def __call__(self, paths):
        return self


# A run whose job graph is green except for a job the changed module needs.
GOOD_JOBS = [
    workflow_job("classify-change"),
    workflow_job("lightweight-checks"),
    workflow_job("format-swift", steps=1),
    workflow_job("test-app-keyboard", steps=0, conclusion="failure"),
    workflow_job("build-release"),
    workflow_job("final-quality-gate"),
]


class ExecuteTests(RepoFixture):
    def test_bad_run_refuses_to_dispatch_at_all(self):
        plan = SEAL.build_plan(["Universe Keyboard/App.swift"], "docs_only")
        github = FakeGithub(run_payload(self.tip, GOOD_JOBS), tip=self.tip)
        record = self.root / "seal.json"
        with self.assertRaises(SEAL.PreflightError):
            SEAL.execute(
                repo_root=self.repo,
                github=github,
                ledger_path=self.ledger,
                tip=self.tip,
                ref="main",
                record_path=record,
                timeout=1,
                interval=0,
                classifier=FixedClassifier("docs_only"),
            )
        self.assertEqual(github.dispatched, [])
        self.assertFalse(record.exists())

    def test_red_run_fails_and_writes_a_failing_record(self):
        github = FakeGithub(run_payload(self.tip, GOOD_JOBS), tip=self.tip)
        record = self.root / "seal.json"
        with self.assertRaises(SEAL.VerifyFailure):
            SEAL.execute(
                repo_root=self.repo,
                github=github,
                ledger_path=self.ledger,
                tip=self.tip,
                ref="main",
                record_path=record,
                timeout=1,
                interval=0,
            )
        self.assertEqual(github.dispatched[0]["base_sha"], self.sealed)
        data = json.loads(record.read_text(encoding="utf-8"))
        self.assertEqual(data["verdict"], "fail")
        self.assertEqual(data["base_sha"], self.sealed)
        self.assertEqual(data["tip_sha"], self.tip)
        self.assertEqual(data["run_id"], github.run_id)
        # The ledger must not advance when the seal failed.
        self.assertEqual(
            json.loads(self.ledger.read_text(encoding="utf-8"))["sealed_tip"], self.sealed
        )

    def test_green_run_passes_and_advances_the_ledger(self):
        jobs = [
            workflow_job("classify-change"),
            workflow_job("lightweight-checks"),
            workflow_job("format-swift"),
            workflow_job("test-app-keyboard"),
            workflow_job("build-release"),
            workflow_job("final-quality-gate"),
        ]
        github = FakeGithub(run_payload(self.tip, jobs), tip=self.tip)
        record = self.root / "seal.json"
        result = SEAL.execute(
            repo_root=self.repo,
            github=github,
            ledger_path=self.ledger,
            tip=self.tip,
            ref="main",
            record_path=record,
            timeout=1,
            interval=0,
        )
        self.assertTrue(result.passed)
        data = json.loads(record.read_text(encoding="utf-8"))
        self.assertEqual(data["verdict"], "pass")
        self.assertEqual(data["per_job"]["test-app-keyboard"]["steps"], 1)
        ledger = json.loads(self.ledger.read_text(encoding="utf-8"))
        self.assertEqual(ledger["sealed_tip"], self.tip)
        self.assertEqual(ledger["run_id"], github.run_id)


class BootstrapTests(unittest.TestCase):
    def test_bootstrap_records_head_sha_of_a_green_run(self):
        tip = "d" * 40
        github = FakeGithub(run_payload(tip, [workflow_job("classify-change")]), tip=tip)
        with tempfile.TemporaryDirectory() as directory:
            ledger = Path(directory) / "ledger.json"
            SEAL.bootstrap(github, 99, ledger)
            data = json.loads(ledger.read_text(encoding="utf-8"))
            self.assertEqual(data["sealed_tip"], tip)
            self.assertEqual(data["run_id"], 99)

    def test_bootstrap_refuses_a_red_run(self):
        tip = "e" * 40
        github = FakeGithub(
            run_payload(tip, [workflow_job("classify-change", conclusion="failure")], "failure"),
            tip=tip,
        )
        with tempfile.TemporaryDirectory() as directory:
            with self.assertRaises(SEAL.SealError):
                SEAL.bootstrap(github, 99, Path(directory) / "ledger.json")


if __name__ == "__main__":
    unittest.main()
