"""Tests for the force_full seal entry point (KOS-SEAL-BASESHA-ASSERT-001).

Every GitHub call is stubbed; git fixtures are throw-away repositories so the
dispatch decision, the step accounting and the tag creation are exercised for
real. The red cases are the ones that cost a release its coverage: a job that
never ran, a missing job, a run for the wrong commit, and an existing tag.
"""

from __future__ import annotations

import copy
import importlib.util
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).parents[1] / "seal_run.py"
SPEC = importlib.util.spec_from_file_location("seal_run", SCRIPT)
assert SPEC is not None and SPEC.loader is not None
MODULE = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = MODULE
SPEC.loader.exec_module(MODULE)

TIP_FALLBACK = "a" * 40


def commit_file(repo: Path, relative: str, content: str, message: str) -> str:
    path = repo / relative
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(content, encoding="utf-8")
    subprocess.run(["git", "add", relative], cwd=repo, check=True)
    subprocess.run(["git", "commit", "-q", "-m", message], cwd=repo, check=True)
    return subprocess.run(
        ["git", "rev-parse", "HEAD"], cwd=repo, check=True, capture_output=True, text=True
    ).stdout.strip()


def init_repo(repo: Path) -> None:
    subprocess.run(["git", "init", "-q"], cwd=repo, check=True)
    subprocess.run(["git", "config", "user.email", "ci-test@example.invalid"], cwd=repo, check=True)
    subprocess.run(["git", "config", "user.name", "CI Test"], cwd=repo, check=True)


def good_jobs() -> list[dict]:
    """Every required job, each with three steps and a green conclusion."""

    return [
        {
            "name": name,
            "status": "completed",
            "conclusion": "success",
            "databaseId": 100 + index,
            "steps": [{"name": f"step-{step}"} for step in range(3)],
        }
        for index, name in enumerate(MODULE.REQUIRED_JOB_NAMES)
    ]


class FakeGithub:
    """Stands in for the three `gh` calls; records what the seal asked for."""

    repo = "example/repo"

    def __init__(self, payload: dict, remote_tag: bool | None = False) -> None:
        self.payload = payload
        self.remote_tag = remote_tag
        self.dispatch_calls: list[tuple[str, bool, str | None]] = []

    def dispatch(self, ref: str, force_full: bool = True, base_sha: str | None = None) -> None:
        self.dispatch_calls.append((ref, force_full, base_sha))

    def find_dispatched_run(self, tip_sha: str, since_epoch: float) -> str:
        return "4242"

    def run_detail(self, run_id: str) -> dict:
        return copy.deepcopy(self.payload)

    def remote_tag_exists(self, tag: str) -> bool | None:
        return self.remote_tag


class SealFixture(unittest.TestCase):
    def setUp(self) -> None:
        self._directory = tempfile.TemporaryDirectory()
        self.repo = Path(self._directory.name)
        init_repo(self.repo)
        self.root = commit_file(self.repo, "docs/ledger.md", "v1\n", "first")
        self.tip = commit_file(self.repo, "Keyboard/Key.swift", "v2\n", "key work")
        self.record = self.repo / "record.json"

    def tearDown(self) -> None:
        self._directory.cleanup()

    def payload(self, jobs: list[dict] | None = None, **overrides) -> dict:
        payload = {
            "status": "completed",
            "conclusion": "success",
            "headSha": self.tip,
            "jobs": good_jobs() if jobs is None else jobs,
        }
        payload.update(overrides)
        return payload

    def execute(self, github: FakeGithub, **kwargs) -> dict:
        return MODULE.execute(
            repo_root=self.repo,
            github=github,
            tip=self.tip,
            ref="main",
            tag=kwargs.pop("tag", "seal-test"),
            base=kwargs.pop("base", None),
            record_path=self.record,
            timeout=kwargs.pop("timeout", 5.0),
            interval=kwargs.pop("interval", 0.01),
        )

    def tag_names(self) -> set[str]:
        return set(
            subprocess.run(
                ["git", "tag", "--list"], cwd=self.repo, check=True, capture_output=True, text=True
            ).stdout.split()
        )


class DispatchTests(SealFixture):
    def test_dispatch_asks_for_force_full_and_never_needs_a_typed_base(self) -> None:
        github = FakeGithub(self.payload())
        self.execute(github)
        self.assertEqual(github.dispatch_calls, [("main", True, None)])

    def test_explicit_base_is_forwarded_only_as_a_downstream_scope(self) -> None:
        github = FakeGithub(self.payload())
        self.execute(github, base=self.root)
        self.assertEqual(github.dispatch_calls, [("main", True, self.root)])

    def test_existing_local_tag_refuses_before_any_dispatch(self) -> None:
        subprocess.run(["git", "tag", "-a", "seal-test", "-m", "old"], cwd=self.repo, check=True)
        github = FakeGithub(self.payload())
        with self.assertRaises(MODULE.PreflightError):
            self.execute(github)
        self.assertEqual(github.dispatch_calls, [])

    def test_existing_remote_tag_refuses_before_any_dispatch(self) -> None:
        github = FakeGithub(self.payload(), remote_tag=True)
        with self.assertRaises(MODULE.PreflightError):
            self.execute(github)
        self.assertEqual(github.dispatch_calls, [])

    def test_unknown_remote_tag_state_does_not_block(self) -> None:
        github = FakeGithub(self.payload(), remote_tag=None)
        self.execute(github)
        self.assertEqual(github.dispatch_calls, [("main", True, None)])


class VerificationTests(SealFixture):
    def test_green_run_creates_annotated_tag_with_run_id_tip_and_steps(self) -> None:
        jobs = good_jobs()
        for job in jobs:
            if job["name"] == "test-app-keyboard":
                job["steps"] = [{"name": f"step-{step}"} for step in range(8)]
        record = self.execute(FakeGithub(self.payload(jobs)))

        self.assertEqual(record["verdict"], "pass")
        self.assertEqual(record["tag"], "seal-test")
        self.assertIn("seal-test", self.tag_names())

        object_type = subprocess.run(
            ["git", "cat-file", "-t", "refs/tags/seal-test"],
            cwd=self.repo, check=True, capture_output=True, text=True,
        ).stdout.strip()
        self.assertEqual(object_type, "tag", "the seal tag must be annotated")

        message = subprocess.run(
            ["git", "cat-file", "-p", "refs/tags/seal-test"],
            cwd=self.repo, check=True, capture_output=True, text=True,
        ).stdout
        self.assertIn("run: 4242", message)
        self.assertIn(f"tip: {self.tip}", message)
        self.assertIn("force_full: true", message)
        self.assertIn("test-app-keyboard: 8 steps, success", message)

    def test_steps_zero_is_a_failure_and_tags_nothing(self) -> None:
        jobs = good_jobs()
        for job in jobs:
            if job["name"] == "test-keyboardcore":
                job["steps"] = []
        with self.assertRaises(MODULE.VerifyFailure) as raised:
            self.execute(FakeGithub(self.payload(jobs)))
        self.assertIn("steps=0", str(raised.exception))
        self.assertEqual(self.tag_names(), set())
        self.assertEqual(MODULE.json.loads(self.record.read_text())["verdict"], "fail")

    def test_missing_required_job_is_a_failure_and_tags_nothing(self) -> None:
        jobs = [job for job in good_jobs() if job["name"] != "build-release"]
        with self.assertRaises(MODULE.VerifyFailure):
            self.execute(FakeGithub(self.payload(jobs)))
        self.assertEqual(self.tag_names(), set())

    def test_red_conclusion_is_a_failure_and_tags_nothing(self) -> None:
        jobs = good_jobs()
        jobs[0]["conclusion"] = "failure"
        with self.assertRaises(MODULE.VerifyFailure):
            self.execute(FakeGithub(self.payload(jobs)))
        self.assertEqual(self.tag_names(), set())

    def test_head_sha_mismatch_is_a_failure_and_tags_nothing(self) -> None:
        with self.assertRaises(MODULE.VerifyFailure):
            self.execute(FakeGithub(self.payload(headSha="b" * 40)))
        self.assertEqual(self.tag_names(), set())

    def test_timeout_is_a_failure_and_tags_nothing(self) -> None:
        payload = self.payload(status="in_progress")
        with self.assertRaises(MODULE.VerifyFailure):
            self.execute(FakeGithub(payload), timeout=0.05, interval=0.01)
        self.assertEqual(self.tag_names(), set())


class TableTests(unittest.TestCase):
    def test_plan_table_lists_every_required_job_under_force_full(self) -> None:
        grouped = {"keyboard-ui": ["format-swift", "test-app-keyboard"]}
        text = MODULE.render_rows(MODULE.plan_rows(grouped))
        self.assertIn("keyboard-ui", text)
        self.assertIn("test-keyboardcore", text)  # attributed to force_full
        self.assertNotIn("no", text.replace("module", ""))

    def test_run_table_shows_real_steps_and_flags_a_job_that_never_ran(self) -> None:
        grouped = {"keyboard-ui": ["test-app-keyboard"]}
        jobs = {
            "test-app-keyboard": {"steps": [{"name": "s"}] * 8, "conclusion": "success"},
            "format-swift": {"steps": [], "conclusion": "skipped"},
        }
        text = MODULE.render_rows(MODULE.run_rows(grouped, MODULE.REQUIRED_JOB_NAMES, jobs))
        self.assertIn("test-app-keyboard", text)
        self.assertIn("8", text)
        self.assertIn("STEPS=0", text)
        self.assertIn("MISSING", text)


if __name__ == "__main__":
    unittest.main()
