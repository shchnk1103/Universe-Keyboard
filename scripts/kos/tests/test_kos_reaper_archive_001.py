"""KOS-REAPER-ARCHIVE-VERIFY-001 —— 「归档-校验-删除」原子动作的红测。

事故背景：2026-12-01 21:45 的清理里，5 个未跟踪文件在归档校验之前就被删了，
全盘无副本、不可恢复。本组用例把包住这件事的六个步骤逐条钉死：

  1) 一个 worktree 一个包，路径已存在就拒绝（绝不覆盖）
  2) 显式路径清单打包
  3) 包内成员集合必须与要删清单完全相等
  4) 逐成员 sha256 必须与磁盘原文件一致
  5) 一致才删已校验的文件，然后 worktree remove
  6) 删完包仍可解压且字节未变

并且锁住默认行为：不加 --archive-untracked 时，脏 worktree 一如既往是 KEEP。
所有用例都在 tempdir 的临时 git 仓库里跑，绝不触碰真实仓库。
"""
from __future__ import annotations

import hashlib
import importlib.util
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[3]
TOOL = Path(os.environ.get("KOS_TEST_REAPER_TOOL",
                           str(REPO / "scripts" / "kos" / "kos-reaper.py")))
PY = sys.executable


def run_git(path, *args, check=True):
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


def sha256_file(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


class Fixture:
    """一个自带 origin/main 与若干 worktree 的临时仓库。

    wt-untracked：已合并分支，两个未跟踪文件（归档-删除的主角）
    wt-dirty    ：未合并分支 + 一个被跟踪文件的改动（任何时候都不许删）
    _archive/wt-arch：位于 _archive/ 下（硬排除，永远不碰）
    """

    def __init__(self, root: Path):
        self.root = root
        self.repo = root / "repo"
        self.repo.mkdir(parents=True)
        run_git(self.repo, "init", "-b", "main")
        (self.repo / "seed.txt").write_text("seed\n", encoding="utf-8")
        run_git(self.repo, "add", "seed.txt")
        run_git(self.repo, "commit", "-m", "seed")
        self.main_sha = run_git(self.repo, "rev-parse", "HEAD").stdout.strip()
        run_git(self.repo, "update-ref", "refs/remotes/origin/main", self.main_sha)

        # 已合并分支 + 两个未跟踪文件 → 应 ARCHIVE 后删除。
        run_git(self.repo, "branch", "merged-ok", self.main_sha)
        self.wt_untracked = root / "wt-untracked"
        run_git(self.repo, "worktree", "add", str(self.wt_untracked), "merged-ok")
        (self.wt_untracked / "spike-a.txt").write_text("alpha\n", encoding="utf-8")
        (self.wt_untracked / "sub").mkdir()
        (self.wt_untracked / "sub" / "spike-b.txt").write_text("beta\n", encoding="utf-8")

        # 未合并分支 + 被跟踪文件改动 → KEEP（本次范围不碰被跟踪改动）。
        run_git(self.repo, "checkout", "-b", "unmerged", self.main_sha)
        (self.repo / "extra.txt").write_text("extra\n", encoding="utf-8")
        run_git(self.repo, "add", "extra.txt")
        run_git(self.repo, "commit", "-m", "unmerged work")
        run_git(self.repo, "checkout", "main")
        self.wt_dirty = root / "wt-dirty"
        run_git(self.repo, "worktree", "add", str(self.wt_dirty), "unmerged")
        (self.wt_dirty / "extra.txt").write_text("changed\n", encoding="utf-8")

        # _archive/ 下的 worktree：保护名单命中 → KEEP。
        run_git(self.repo, "branch", "arch-br", self.main_sha)
        self.wt_archive = root / "_archive" / "wt-arch"
        self.wt_archive.parent.mkdir(parents=True, exist_ok=True)
        run_git(self.repo, "worktree", "add", str(self.wt_archive), "arch-br")
        (self.wt_archive / "keep-me.txt").write_text("keep\n", encoding="utf-8")

        self.archive_root = root / "archives"

    def reaper(self, *extra, env_extra=None):
        env = dict(os.environ)
        if env_extra:
            env.update(env_extra)
        cmd = [PY, "-B", str(TOOL), "--repo", str(self.repo), *extra]
        return subprocess.run(cmd, capture_output=True, text=True, env=env)

    def archive_args(self):
        return ("--apply", "--archive-untracked",
                "--archive-root", str(self.archive_root), "--pr-mode", "off")


def load_module():
    spec = importlib.util.spec_from_file_location("kos_reaper_archive_under_test", TOOL)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def find_row(rows, key, value):
    for row in rows:
        if row.get(key) == value:
            return row
    return None


def find_package(fixture):
    pkgs = sorted(fixture.archive_root.rglob("*.tgz"))
    return pkgs


class ReaperArchiveHappyPathTests(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory(prefix="kos-reaper-archive-001-")
        self.root = Path(self._tmp.name).resolve()
        self.fx = Fixture(self.root)

    def tearDown(self):
        self._tmp.cleanup()

    def test_untracked_files_archived_then_worktree_removed(self):
        before = {
            "spike-a.txt": sha256_file(self.fx.wt_untracked / "spike-a.txt"),
            "sub/spike-b.txt": sha256_file(self.fx.wt_untracked / "sub" / "spike-b.txt"),
        }
        r = self.fx.reaper(*self.fx.archive_args())
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)

        pkgs = find_package(self.fx)
        self.assertEqual(len(pkgs), 1, "exactly one package must be created")
        listing = subprocess.run(["tar", "-tzf", str(pkgs[0])],
                                 capture_output=True, text=True, check=True).stdout
        members = sorted(m for m in listing.splitlines() if m.strip())
        self.assertEqual(members, sorted(before), "package must hold exactly the untracked files")
        for name, digest in before.items():
            extracted = subprocess.run(["tar", "-xOzf", str(pkgs[0]), name],
                                       capture_output=True, check=True).stdout
            self.assertEqual(hashlib.sha256(extracted).hexdigest(), digest,
                             "archived bytes must equal the originals")

        self.assertFalse(self.fx.wt_untracked.exists(), "worktree must be removed")
        advertised = subprocess.run(
            ["git", "-C", str(self.fx.repo), "worktree", "list", "--porcelain"],
            capture_output=True, text=True, check=True).stdout
        self.assertNotIn(str(self.fx.wt_untracked), advertised)

    def test_report_names_package_and_deleted_action(self):
        r = self.fx.reaper(*self.fx.archive_args())
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("  DELETED archive+worktree-remove", r.stdout)
        self.assertIn(".tgz", r.stdout)

    def test_archive_directory_is_never_deleted(self):
        r = self.fx.reaper(*self.fx.archive_args())
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertTrue(self.fx.wt_archive.exists(), "_archive worktree must survive")
        self.assertTrue((self.fx.wt_archive / "keep-me.txt").exists())

    def test_tracked_dirty_worktree_is_still_kept(self):
        r = self.fx.reaper(*self.fx.archive_args())
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertTrue(self.fx.wt_dirty.exists(), "tracked changes are out of scope")
        self.assertEqual((self.fx.wt_dirty / "extra.txt").read_text(encoding="utf-8"),
                         "changed\n")


class ReaperArchiveRefusalTests(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory(prefix="kos-reaper-archive-ref-001-")
        self.root = Path(self._tmp.name).resolve()
        self.fx = Fixture(self.root)

    def tearDown(self):
        self._tmp.cleanup()

    def test_second_archive_same_worktree_is_refused_and_first_package_unchanged(self):
        r = self.fx.reaper(*self.fx.archive_args())
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        pkg = find_package(self.fx)[0]
        digest = sha256_file(pkg)
        listing = subprocess.run(["tar", "-tzf", str(pkg)],
                                 capture_output=True, text=True, check=True).stdout

        # 还原同一个 worktree（同一分支、同一 HEAD、同样的未跟踪文件名），
        # 再跑一次：包路径必然相同 → 必须拒绝，且第一个包字节不变。
        # 第一次运行顺手把已合并分支 -d 掉了，所以先重建分支。
        run_git(self.fx.repo, "branch", "-f", "merged-ok", self.fx.main_sha)
        run_git(self.fx.repo, "worktree", "add", str(self.fx.wt_untracked), "merged-ok")
        (self.fx.wt_untracked / "spike-a.txt").write_text("alpha\n", encoding="utf-8")
        (self.fx.wt_untracked / "sub").mkdir()
        (self.fx.wt_untracked / "sub" / "spike-b.txt").write_text("beta\n", encoding="utf-8")

        r2 = self.fx.reaper(*self.fx.archive_args())
        self.assertEqual(r2.returncode, 1, r2.stdout + r2.stderr)
        self.assertIn("already exists", r2.stdout + r2.stderr)
        # PLAN 段必须是「当初的计划」快照，不能跟着被改写成事后结论。
        plan_line = [l for l in r2.stdout.splitlines() if l.startswith("  PLAN worktree")]
        self.assertEqual(len(plan_line), 1, r2.stdout)
        self.assertIn("will be archived", plan_line[0])
        self.assertNotIn("refused", plan_line[0])
        self.assertTrue(self.fx.wt_untracked.exists(), "nothing may be deleted on refusal")
        self.assertTrue((self.fx.wt_untracked / "spike-a.txt").exists())
        self.assertTrue((self.fx.wt_untracked / "sub" / "spike-b.txt").exists())

        self.assertEqual(len(find_package(self.fx)), 1, "refusal must not create a new package")
        self.assertEqual(sha256_file(pkg), digest, "first package bytes must be unchanged")
        after = subprocess.run(["tar", "-tzf", str(pkg)],
                               capture_output=True, text=True, check=True).stdout
        self.assertEqual(sorted(after.splitlines()), sorted(listing.splitlines()))

    def test_member_count_mismatch_aborts_before_deleting(self):
        # 直接测六步函数：mock 掉第 3 步的 `tar -tzf` 输出，让它比实际少一个成员。
        # 这是「清单比实际少 1」的等价场景；真跑 CLI 时无法制造这个竞态。
        mod = load_module()
        repo = self.fx.repo
        files, problem = mod.untracked_only(self.fx.wt_untracked)
        self.assertIsNone(problem)
        self.assertEqual(len(files), 2)
        row = {"path": str(self.fx.wt_untracked), "head": self.fx.main_sha,
               "untracked": files}

        real_run = mod._run

        def truncated_run(cmd, cwd=None, env=None):
            r = real_run(cmd, cwd=cwd, env=env)
            if isinstance(cmd, list) and len(cmd) > 1 and cmd[0] == "tar" and cmd[1] == "-tzf":
                lines = [m for m in r.stdout.splitlines() if m.strip()]
                r.stdout = "\n".join(lines[:-1]) + "\n"  # 故意少一个
            return r

        mod._run = truncated_run
        try:
            outcome = mod.archive_and_remove_worktree(repo, row, self.fx.archive_root)
        finally:
            mod._run = real_run

        self.assertEqual(outcome["result"], "refused")
        self.assertEqual(outcome["step"], 3)
        self.assertIn("expected 2, got 1", outcome["detail"])
        self.assertTrue(self.fx.wt_untracked.exists(), "worktree must survive a refusal")
        self.assertTrue((self.fx.wt_untracked / "spike-a.txt").exists())
        self.assertTrue((self.fx.wt_untracked / "sub" / "spike-b.txt").exists())

    def test_sha_mismatch_aborts_before_deleting(self):
        # 第 4 步守卫：包能列清单、数量也对，但字节对不上 → 一样不许删。
        # 拒绝时已经建好的包会保留（当证据），所以这里只要求没删东西。
        mod = load_module()
        files, _ = mod.untracked_only(self.fx.wt_untracked)
        row = {"path": str(self.fx.wt_untracked), "head": self.fx.main_sha,
               "untracked": files}
        real_run_bytes = mod._run_bytes

        def tampered_run_bytes(cmd, cwd=None):
            r = real_run_bytes(cmd, cwd=cwd)
            if isinstance(cmd, list) and len(cmd) > 1 and cmd[0] == "tar" \
                    and cmd[1] == "-xOzf":
                r.stdout = r.stdout + b"tampered"
            return r

        mod._run_bytes = tampered_run_bytes
        try:
            outcome = mod.archive_and_remove_worktree(self.fx.repo, row,
                                                      self.fx.archive_root)
        finally:
            mod._run_bytes = real_run_bytes

        self.assertEqual(outcome["result"], "refused")
        self.assertEqual(outcome["step"], 4)
        self.assertTrue((self.fx.wt_untracked / "spike-a.txt").exists())
        self.assertTrue(self.fx.wt_untracked.exists())

    def test_flag_requires_archive_root(self):
        r = self.fx.reaper("--apply", "--archive-untracked", "--pr-mode", "off")
        self.assertEqual(r.returncode, 2)
        self.assertIn("requires --archive-root", r.stderr)

    def test_archive_root_alone_is_rejected(self):
        r = self.fx.reaper("--apply", "--archive-root", str(self.fx.archive_root),
                           "--pr-mode", "off")
        self.assertEqual(r.returncode, 2)
        self.assertIn("only applies with --archive-untracked", r.stderr)


class ReaperArchiveDefaultBehaviorTests(unittest.TestCase):
    """回归：不打开开关时，行为与今天完全一致。"""

    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory(prefix="kos-reaper-archive-def-001-")
        self.root = Path(self._tmp.name).resolve()
        self.fx = Fixture(self.root)

    def tearDown(self):
        self._tmp.cleanup()

    def test_without_flag_untracked_worktree_is_kept(self):
        # 退出码 1 是既有行为：merged-ok 分支可回收但仍被这个脏 worktree 占用，
        # 工具如实报 ERROR（不改它）。这里要钉的是：什么都没归档、什么都没删。
        r = self.fx.reaper("--apply", "--pr-mode", "off")
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertIn("still checked out in a worktree", r.stdout)
        self.assertTrue(self.fx.wt_untracked.exists(),
                        "without --archive-untracked a dirty worktree stays KEEP")
        self.assertTrue((self.fx.wt_untracked / "spike-a.txt").exists())
        self.assertEqual(find_package(self.fx), [], "no package without the flag")
        self.assertNotIn("archive+worktree-remove", r.stdout)

    def test_classify_without_flag_has_no_archive_state_or_key(self):
        r = self.fx.reaper("--json", "--pr-mode", "off")
        self.assertEqual(r.returncode, 0, r.stderr)
        data = json.loads(r.stdout)
        self.assertNotIn("ARCHIVE", data["summary"])
        row = find_row(data["worktrees"], "path", str(self.fx.wt_untracked))
        self.assertEqual(row["state"], "KEEP")

    def test_dry_run_with_flag_plans_archive_but_deletes_nothing(self):
        r = self.fx.reaper("--json", "--dry-run", "--archive-untracked",
                           "--archive-root", str(self.fx.archive_root), "--pr-mode", "off")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        data = json.loads(r.stdout)
        row = find_row(data["worktrees"], "path", str(self.fx.wt_untracked))
        self.assertEqual(row["state"], "ARCHIVE")
        self.assertEqual(sorted(row["untracked"]), ["spike-a.txt", "sub/spike-b.txt"])
        self.assertEqual(data["summary"].get("ARCHIVE"), 1)
        self.assertTrue(self.fx.wt_untracked.exists(), "dry-run never deletes")
        self.assertEqual(find_package(self.fx), [], "dry-run never writes a package")

    def test_apply_with_flag_archives_only_the_untracked_worktree(self):
        r = self.fx.reaper("--json", "--apply", "--archive-untracked",
                           "--archive-root", str(self.fx.archive_root), "--pr-mode", "off")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertFalse(self.fx.wt_untracked.exists())
        self.assertTrue(self.fx.wt_dirty.exists())
        self.assertTrue(self.fx.wt_archive.exists())


class ReaperArchiveSinglePackageRuleTests(unittest.TestCase):
    """静态守卫：不许回到「循环里复用同一个输出路径」的事故形状。"""

    def setUp(self):
        self.src = TOOL.read_text(encoding="utf-8")

    def test_no_shell_redirection_for_tar(self):
        # 事故形状：循环里用 shell 重定向把多个包写进同一个输出文件。
        self.assertNotIn("shell=True", self.src)
        self.assertNotIn(">>", self.src)

    def test_explicit_path_list_not_tar_dot(self):
        self.assertIn('"--", *files', self.src)
        self.assertNotIn('"-c", "."', self.src)


if __name__ == "__main__":
    unittest.main()
