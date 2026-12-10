"""KOS-CLEANUP-REAPER-TOOLIZE-001 —— kos-reaper.py 的红测。

契约：
- 枚举 worktree 与本地分支，各自分类 REMOVE / KEEP / UNKNOWN；
- REMOVE 必须有证据：分支包含在 origin/main，或 PR 已 squash 合并并关闭；
- 默认 dry-run，--apply 才动手；worktree 不用 --force，分支不用 -D，
  -d 拒绝就报 UNKNOWN；
- 硬排除：_archive/ 永不匹配；带 reports/ 的任务目录不删；主 checkout 永不修改。

全部用例在 /tmp fixture 的临时 git 仓库里跑，绝不触碰真实仓库的 worktree/分支。
"""
from __future__ import annotations

import json
import importlib.util
import os
import re
import subprocess
import sys
import tempfile
import textwrap
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[3]
TOOL = Path(os.environ.get("KOS_TEST_REAPER_TOOL",
                           str(REPO / "scripts" / "kos" / "kos-reaper.py")))
PY = sys.executable


def run_git(path, *args, check=True):
    """在 fixture 仓库里跑 git，禁用签名，避免受全局配置干扰。"""
    cmd = [
        "git", "-C", str(path),
        "-c", "user.name=Fixture",
        "-c", "user.email=fixture@example.invalid",
        "-c", "commit.gpgsign=false",
        *args,
    ]
    r = subprocess.run(cmd, capture_output=True, text=True)
    if check and r.returncode != 0:
        raise AssertionError("git %s failed: %s" % (" ".join(args), r.stderr))
    return r


class Fixture:
    """一个自带 origin/main、若干分支和 worktree 的临时仓库。"""

    def __init__(self, root: Path):
        self.root = root
        self.repo = root / "repo"
        self.repo.mkdir(parents=True)
        run_git(self.repo, "init", "-b", "main")
        (self.repo / "seed.txt").write_text("seed\n", encoding="utf-8")
        run_git(self.repo, "add", "seed.txt")
        run_git(self.repo, "commit", "-m", "seed")
        self.main_sha = run_git(self.repo, "rev-parse", "HEAD").stdout.strip()
        # 伪造 origin/main：直接把远端跟踪引用指到 main 的提交，无需网络。
        run_git(self.repo, "update-ref", "refs/remotes/origin/main", self.main_sha)

        # 已合并分支：就停在 origin/main 上。
        run_git(self.repo, "branch", "merged-ok", self.main_sha)

        # 未合并分支：多一个提交，不在 origin/main 里。
        run_git(self.repo, "checkout", "-b", "unmerged", self.main_sha)
        (self.repo / "extra.txt").write_text("extra\n", encoding="utf-8")
        run_git(self.repo, "add", "extra.txt")
        run_git(self.repo, "commit", "-m", "unmerged work")
        self.unmerged_sha = run_git(self.repo, "rev-parse", "HEAD").stdout.strip()
        run_git(self.repo, "checkout", "main")

        # worktree：已合并、干净 → 应 REMOVE。
        self.wt_merged = root / "wt-merged"
        run_git(self.repo, "worktree", "add", str(self.wt_merged), "merged-ok")

        # worktree：未合并且有改动 → 应 KEEP。
        self.wt_dirty = root / "wt-dirty"
        run_git(self.repo, "worktree", "add", str(self.wt_dirty), "unmerged")
        (self.wt_dirty / "dirty.txt").write_text("dirty\n", encoding="utf-8")

        # worktree：放在 _archive/ 下 → 硬排除 KEEP。
        run_git(self.repo, "branch", "arch-br", self.main_sha)
        self.wt_archive = root / "_archive" / "wt-arch"
        self.wt_archive.parent.mkdir(parents=True, exist_ok=True)
        run_git(self.repo, "worktree", "add", str(self.wt_archive), "arch-br")

        # worktree：标准位置是「任务目录/worktree」。父目录的 reports/ 只保护任务目录本身，
        # 不保护名为 worktree 的检出；已合并且干净时应 REMOVE。
        run_git(self.repo, "branch", "rep-br", self.main_sha)
        self.task_dir = root / "task"
        (self.task_dir / "reports").mkdir(parents=True)
        self.wt_task = self.task_dir / "worktree"
        run_git(self.repo, "worktree", "add", str(self.wt_task), "rep-br")

        # worktree：放在 evidence-*/ 下 → 与 kos-disk-clean.py 同样的保护（KEEP）。
        run_git(self.repo, "branch", "ev-br", self.main_sha)
        self.ev_dir = root / "evidence-run"
        self.ev_dir.mkdir(parents=True, exist_ok=True)
        self.wt_evidence = self.ev_dir / "worktree"
        run_git(self.repo, "worktree", "add", str(self.wt_evidence), "ev-br")

    def reaper(self, *extra, env_extra=None):
        env = dict(os.environ)
        if env_extra:
            env.update(env_extra)
        cmd = [PY, "-B", str(TOOL), "--repo", str(self.repo), *extra]
        return subprocess.run(cmd, capture_output=True, text=True, env=env)


def find_row(rows, key, value):
    for row in rows:
        if row.get(key) == value:
            return row
    return None


class ReaperClassificationTests(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory(prefix="kos-reaper-001-")
        self.root = Path(self._tmp.name).resolve()
        self.fx = Fixture(self.root)

    def tearDown(self):
        self._tmp.cleanup()

    def classify(self, *extra, env_extra=None):
        r = self.fx.reaper("--json", "--pr-mode", "off", *extra, env_extra=env_extra)
        self.assertEqual(r.returncode, 0, r.stderr)
        return json.loads(r.stdout)

    def test_merged_branch_is_remove_with_ancestor_evidence(self):
        data = self.classify()
        row = find_row(data["branches"], "name", "merged-ok")
        self.assertIsNotNone(row)
        self.assertEqual(row["state"], "REMOVE")
        self.assertIn("ancestor", row["evidence"])

    def test_unmerged_branch_kept_when_pr_check_off(self):
        data = self.classify()
        row = find_row(data["branches"], "name", "unmerged")
        self.assertEqual(row["state"], "KEEP")

    def test_clean_merged_worktree_is_remove(self):
        data = self.classify()
        row = find_row(data["worktrees"], "path", str(self.fx.wt_merged))
        self.assertEqual(row["state"], "REMOVE")

    def test_dirty_worktree_is_keep(self):
        data = self.classify()
        row = find_row(data["worktrees"], "path", str(self.fx.wt_dirty))
        self.assertEqual(row["state"], "KEEP")
        self.assertIn("uncommitted", row["reason"])

    def test_archive_worktree_is_never_matched(self):
        data = self.classify()
        row = find_row(data["worktrees"], "path", str(self.fx.wt_archive))
        self.assertEqual(row["state"], "KEEP")
        self.assertIn("_archive", row["reason"])

    def test_task_worktree_is_not_shielded_by_parent_reports(self):
        # 父目录有 reports/ 不再挡住名为 worktree 的检出。分支停在 main 上且工作区干净 → REMOVE。
        data = self.classify()
        row = find_row(data["worktrees"], "path", str(self.fx.wt_task))
        self.assertEqual(row["state"], "REMOVE")
        self.assertNotIn("reports", row.get("reason") or "")

    def test_evidence_worktree_is_excluded(self):
        # 与 kos-disk-clean.py 一致：evidence-* 段及其内容永不回收。
        data = self.classify()
        row = find_row(data["worktrees"], "path", str(self.fx.wt_evidence))
        self.assertIsNotNone(row)
        self.assertEqual(row["state"], "KEEP")
        self.assertIn("evidence-", row["reason"])

    def test_protected_segment_matches_whole_segment_not_substring(self):
        # 按段匹配：名字里含 "worktree" 的普通目录不是 protected 段，
        # 所以 /tmp/.../wt-merged 这种路径不会被误判成受保护。
        data = self.classify()
        row = find_row(data["worktrees"], "path", str(self.fx.wt_merged))
        self.assertEqual(row["state"], "REMOVE")
        self.assertNotIn("protected segment", row.get("reason") or "")

    def test_main_checkout_is_never_remove(self):
        data = self.classify()
        main = [w for w in data["worktrees"] if w["path"] == str(self.fx.repo)]
        self.assertEqual(len(main), 1)
        self.assertEqual(main[0]["state"], "KEEP")
        self.assertIn("main checkout", main[0]["reason"])

    def test_summary_counts_every_row(self):
        data = self.classify()
        total = len(data["worktrees"]) + len(data["branches"])
        self.assertEqual(sum(data["summary"].values()), total)


class ReaperPrStateTests(unittest.TestCase):
    """squash merge 的分支在祖先关系上看不出来，必须靠 gh 证明。"""

    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory(prefix="kos-reaper-pr-001-")
        self.root = Path(self._tmp.name).resolve()
        self.fx = Fixture(self.root)
        self.gh = self.root / "gh-stub"
        # 一个极简 gh 桩：把 KOS_FAKE_PR 环境变量原样打印，或以指定码退出。
        self.gh.write_text(textwrap.dedent("""\
            #!%s
            import os, sys
            if os.environ.get("KOS_FAKE_PR_FAIL"):
                sys.stderr.write("boom\\n")
                sys.exit(1)
            sys.stdout.write(os.environ.get("KOS_FAKE_PR", "[]"))
        """ % PY), encoding="utf-8")
        self.gh.chmod(0o755)

    def tearDown(self):
        self._tmp.cleanup()

    def classify_auto(self, fake_pr=None, fail=False):
        env = {"KOS_FAKE_PR": json.dumps(fake_pr or [])}
        if fail:
            env["KOS_FAKE_PR_FAIL"] = "1"
        r = self.fx.reaper("--json", "--pr-mode", "auto", "--gh", str(self.gh),
                           env_extra=env)
        self.assertEqual(r.returncode, 0, r.stderr)
        return json.loads(r.stdout)

    def test_squash_merged_pr_is_remove(self):
        data = self.classify_auto(fake_pr=[
            {"number": 7, "state": "MERGED", "mergedAt": "2026-01-01T00:00:00Z"}])
        row = find_row(data["branches"], "name", "unmerged")
        self.assertEqual(row["state"], "REMOVE")
        self.assertIn("PR #7", row["evidence"])

    def test_open_pr_is_keep(self):
        data = self.classify_auto(fake_pr=[
            {"number": 8, "state": "OPEN", "mergedAt": None}])
        row = find_row(data["branches"], "name", "unmerged")
        self.assertEqual(row["state"], "KEEP")
        self.assertIn("PR #8", row["reason"])

    def test_gh_error_is_unknown(self):
        data = self.classify_auto(fail=True)
        row = find_row(data["branches"], "name", "unmerged")
        self.assertEqual(row["state"], "UNKNOWN")


class ReaperApplyTests(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory(prefix="kos-reaper-apply-001-")
        self.root = Path(self._tmp.name).resolve()
        self.fx = Fixture(self.root)

    def tearDown(self):
        self._tmp.cleanup()

    def test_dry_run_changes_nothing(self):
        before = len(run_git(self.fx.repo, "worktree", "list", "--porcelain").stdout.split())
        r = self.fx.reaper("--pr-mode", "off")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("DRY-RUN", r.stdout)
        self.assertTrue(self.fx.wt_merged.exists())
        after = len(run_git(self.fx.repo, "worktree", "list", "--porcelain").stdout.split())
        self.assertEqual(before, after)

    def test_dry_run_report_uses_disk_clean_sections(self):
        # 报告格式与 kos-disk-clean.py 对齐：PLAN / DELETED / KEEP 三段标题。
        r = self.fx.reaper("--pr-mode", "off")
        self.assertEqual(r.returncode, 0, r.stderr)
        for section in ("== kos-reaper DRY-RUN ==", "would delete:", "  PLAN ",
                        "deleted:", "protected:", "  KEEP "):
            self.assertIn(section, r.stdout)

    def test_apply_report_lists_deleted_items(self):
        r = self.fx.reaper("--apply", "--pr-mode", "off")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("== kos-reaper APPLY ==", r.stdout)
        self.assertIn("  DELETED worktree-remove", r.stdout)
        self.assertIn("  DELETED branch-delete", r.stdout)

    def test_apply_removes_merged_worktree_and_branch(self):
        r = self.fx.reaper("--apply", "--pr-mode", "off")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertFalse(self.fx.wt_merged.exists(), "merged worktree should be gone")
        branches = run_git(self.fx.repo, "for-each-ref",
                           "--format=%(refname:short)", "refs/heads").stdout.split()
        self.assertNotIn("merged-ok", branches)

    def test_apply_keeps_dirty_and_unmerged(self):
        self.fx.reaper("--apply", "--pr-mode", "off")
        self.assertTrue(self.fx.wt_dirty.exists(), "dirty worktree must survive")
        branches = run_git(self.fx.repo, "for-each-ref",
                           "--format=%(refname:short)", "refs/heads").stdout.split()
        self.assertIn("unmerged", branches)

    def test_apply_respects_hard_exclusions(self):
        self.fx.reaper("--apply", "--pr-mode", "off")
        self.assertTrue(self.fx.wt_archive.exists(), "_archive worktree must survive")
        self.assertFalse(self.fx.wt_task.exists(), "merged clean task worktree is reclaimable")
        self.assertTrue(self.fx.wt_evidence.exists(), "evidence worktree must survive")
        self.assertTrue((self.fx.repo / "seed.txt").exists(), "main checkout untouched")


class ReaperSafetySourceTests(unittest.TestCase):
    """静态守卫：把「不许 force / 不许 -D / 不写死路径」钉在源码里。"""

    def setUp(self):
        self.src = TOOL.read_text(encoding="utf-8")

    def test_never_uses_worktree_remove_force(self):
        self.assertNotIn('"--force"', self.src)

    def test_only_uses_branch_d_small(self):
        self.assertIn('"branch", "-d"', self.src)
        self.assertNotIn('"branch", "-D"', self.src)

    def test_no_hardcoded_home_paths(self):
        self.assertNotIn("$HOME", self.src)
        self.assertNotIn("~/" + ".kos" + "-work", self.src)


# live 工具（不在本仓库）：存在时做名单 parity 校验，不存在就跳过。
LIVE_DISK_CLEAN = Path(os.environ.get(
    "KOS_TEST_DISK_CLEAN_TOOL",
    str(Path.home() / (".kos" + "-work") / "Universe-Keyboard" / "tools" / "kos-disk-clean.py")))


@unittest.skipUnless(LIVE_DISK_CLEAN.exists(),
                     "live kos-disk-clean.py not present; parity guard skipped")
class ProtectedListParityTests(unittest.TestCase):
    """protected 名单只有一个真相源：kos-disk-clean.py。防止两边悄悄漂移。"""

    def load_reaper(self):
        spec = importlib.util.spec_from_file_location("kos_reaper_under_test", TOOL)
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        return mod

    def test_protected_names_match_disk_clean(self):
        src = LIVE_DISK_CLEAN.read_text(encoding="utf-8")
        declared = set()
        for line in src.splitlines():
            if "_archive" in line:
                declared.update(re.findall(r'"([A-Za-z_.-]+)"', line))
        declared.discard("evidence-")
        self.assertTrue(declared, "could not parse protected names out of kos-disk-clean.py")
        self.assertEqual(declared, set(self.load_reaper().PROTECTED_SEGMENTS))

    def test_evidence_prefix_matches_disk_clean(self):
        src = LIVE_DISK_CLEAN.read_text(encoding="utf-8")
        self.assertIn("evidence-", src)
        self.assertEqual(self.load_reaper().EVIDENCE_PREFIX, "evidence-")


if __name__ == "__main__":
    unittest.main()
