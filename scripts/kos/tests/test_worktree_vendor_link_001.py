"""KOS-WORKTREE-VENDOR-LINK-001 -- the RimeBridge Vendor symlink as toolchain.

A fresh KOS task worktree has no `Packages/RimeBridge/Vendor`, so Xcode fails
with `Missing package product` and every UI/device task used to start with the
same manual, unrecorded `ln -s`. These cases pin the replacement:

  1-5  `kos-vendor-link.py link`: create, idempotent, real dir untouched,
       wrong link refused, missing source refused (never fabricate an empty one)
  6-8  `kos-vendor-link.py unlink`: only a symlink is removed; the main Vendor
       and its files survive; a real directory is refused; absent is not an error
  9    `kos-reaper.py` unlinks the link before both removal paths and records it
  10   `.gitignore` ignores the symlink *and* a real directory at the same path

Every fixture lives in its own tempdir: no worktree is created under the KOS
home directory, and no real product task worktree or branch is touched.
"""
from __future__ import annotations

import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[3]
TOOL = REPO / "scripts" / "kos" / "kos-vendor-link.py"
REAPER = REPO / "scripts" / "kos" / "kos-reaper.py"
GITIGNORE = REPO / ".gitignore"
VENDOR_REL = Path("Packages") / "RimeBridge" / "Vendor"
PY = sys.executable


def run_git(path, *args):
    cmd = [
        "git", "-C", str(path),
        "-c", "user.name=Fixture",
        "-c", "user.email=fixture@example.invalid",
        "-c", "commit.gpgsign=false",
        *args,
    ]
    r = subprocess.run(cmd, capture_output=True, text=True)
    if r.returncode != 0:
        raise AssertionError("git %s failed: %s" % (" ".join(args), r.stderr))
    return r


def run_tool(*args):
    return subprocess.run([PY, "-I", "-B", str(TOOL), *args],
                          capture_output=True, text=True)


def run_reaper(repo, *args):
    return subprocess.run([PY, "-I", "-B", str(REAPER), "--repo", str(repo), *args],
                          capture_output=True, text=True)


class Fixture:
    """A throwaway "main checkout" plus one linked worktree.

    The main checkout holds the real `Packages/RimeBridge/Vendor` (ignored, the
    way the real repo keeps the xcframework binaries out of git) and the
    worktree starts without it -- exactly the state that used to need the
    manual fix. The fixture copies the repository's own `.gitignore`, so case 10
    fails if that pattern ever goes back to directory-only.
    """

    def __init__(self, root):
        self.root = Path(root)
        self.main = self.root / "main"
        self.main.mkdir()
        run_git(self.main, "init", "-b", "main")
        shutil.copyfile(GITIGNORE, self.main / ".gitignore")
        (self.main / "seed.txt").write_text("seed\n", encoding="utf-8")
        run_git(self.main, "add", ".gitignore", "seed.txt")
        run_git(self.main, "commit", "-m", "seed")
        self.sha = run_git(self.main, "rev-parse", "HEAD").stdout.strip()
        run_git(self.main, "update-ref", "refs/remotes/origin/main", self.sha)

        # The shared content every worktree link must point at.
        self.vendor = self.main / VENDOR_REL
        self.vendor.mkdir(parents=True)
        (self.vendor / "rime.xcframework").write_text("binaries\n", encoding="utf-8")
        (self.vendor / "librime.a").write_text("archive\n", encoding="utf-8")

        self.worktree = self.root / "wt"
        run_git(self.main, "worktree", "add", str(self.worktree), "-b", "task")
        self.target = self.worktree / VENDOR_REL

    def link(self, *args):
        return run_tool("link", "--worktree", str(self.worktree), *args)

    def unlink(self, *args):
        return run_tool("unlink", "--worktree", str(self.worktree), *args)

    def make_real_vendor(self):
        self.target.mkdir(parents=True)
        (self.target / "local-build.txt").write_text("mine\n", encoding="utf-8")

    def status_porcelain(self):
        return run_git(self.worktree, "status", "--porcelain").stdout


class VendorLinkCliTests(unittest.TestCase):
    """`link`: create the link, and refuse whenever creating it could lose work."""

    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory(prefix="kos-vendor-link-001-")
        self.root = Path(self._tmp.name).resolve()
        self.fx = Fixture(self.root)

    def tearDown(self):
        self._tmp.cleanup()

    def test_link_creates_a_symlink_to_the_main_vendor(self):
        """Case 1: the created link's readlink is the main Vendor path."""
        r = self.fx.link("--json")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        payload = json.loads(r.stdout)
        self.assertEqual(payload["result"], "linked")
        self.assertTrue(os.path.islink(self.fx.target), "target must be a symlink")
        self.assertEqual(os.readlink(self.fx.target), str(self.fx.vendor))
        self.assertTrue((self.fx.target / "rime.xcframework").is_file())

    def test_link_twice_is_idempotent(self):
        """Case 2: a second link is a no-op that reports `unchanged`."""
        first = self.fx.link("--json")
        self.assertEqual(first.returncode, 0, first.stdout + first.stderr)
        before = os.readlink(self.fx.target)
        second = self.fx.link("--json")
        self.assertEqual(second.returncode, 0, second.stdout + second.stderr)
        self.assertEqual(json.loads(second.stdout)["result"], "unchanged")
        self.assertEqual(os.readlink(self.fx.target), before)

    def test_link_leaves_a_real_directory_untouched(self):
        """Case 3: a real Vendor may be a task mid-build, so nothing changes."""
        self.fx.make_real_vendor()
        before = sorted(p.name for p in self.fx.target.iterdir())
        r = self.fx.link("--json")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual(json.loads(r.stdout)["result"], "present-real-dir")
        self.assertFalse(os.path.islink(self.fx.target))
        self.assertTrue(self.fx.target.is_dir())
        self.assertEqual(sorted(p.name for p in self.fx.target.iterdir()), before)
        self.assertEqual((self.fx.target / "local-build.txt").read_text(encoding="utf-8"),
                         "mine\n")

    def test_link_refuses_a_symlink_pointing_elsewhere(self):
        """Case 4: a wrong link is a human decision; exit 2 and leave it."""
        other = self.root / "other-vendor"
        other.mkdir()
        self.fx.target.parent.mkdir(parents=True)
        os.symlink(str(other), str(self.fx.target))
        r = self.fx.link("--json")
        self.assertEqual(r.returncode, 2, r.stdout + r.stderr)
        payload = json.loads(r.stdout)
        self.assertEqual(payload["result"], "wrong-link")
        self.assertEqual(os.readlink(self.fx.target), str(other))

    def test_link_refuses_when_the_main_vendor_is_missing(self):
        """Case 5: never fabricate an empty Vendor; create nothing at all."""
        shutil.move(str(self.fx.vendor), str(self.root / "vendor-away"))
        r = self.fx.link("--json", "--main-repo", str(self.fx.main))
        self.assertEqual(r.returncode, 2, r.stdout + r.stderr)
        payload = json.loads(r.stdout)
        self.assertEqual(payload["result"], "no-source")
        self.assertFalse(os.path.lexists(self.fx.target), "target must not exist")
        self.assertFalse((self.fx.worktree / "Packages").exists(),
                         "parent directories must not be created either")


class VendorUnlinkCliTests(unittest.TestCase):
    """`unlink`: remove the link and nothing else."""

    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory(prefix="kos-vendor-unlink-001-")
        self.root = Path(self._tmp.name).resolve()
        self.fx = Fixture(self.root)

    def tearDown(self):
        self._tmp.cleanup()

    def test_unlink_removes_the_link_and_keeps_the_main_vendor(self):
        """Case 6: the link goes, the shared content it pointed at stays."""
        self.assertEqual(self.fx.link().returncode, 0)
        r = self.fx.unlink("--json")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        payload = json.loads(r.stdout)
        self.assertEqual(payload["result"], "unlinked")
        self.assertEqual(payload["link_target"], str(self.fx.vendor))
        self.assertFalse(os.path.lexists(self.fx.target), "link must be gone")
        self.assertTrue(self.fx.vendor.is_dir(), "main Vendor must survive")
        self.assertTrue((self.fx.vendor / "rime.xcframework").is_file())
        self.assertTrue((self.fx.vendor / "librime.a").is_file())

    def test_unlink_refuses_a_real_directory(self):
        """Case 7: a real directory is never removed -- exit 3, intact."""
        self.fx.make_real_vendor()
        r = self.fx.unlink("--json")
        self.assertEqual(r.returncode, 3, r.stdout + r.stderr)
        self.assertEqual(json.loads(r.stdout)["result"], "refused-real-dir")
        self.assertTrue(self.fx.target.is_dir())
        self.assertEqual((self.fx.target / "local-build.txt").read_text(encoding="utf-8"),
                         "mine\n")

    def test_unlink_absent_is_not_an_error(self):
        """Case 8: nothing to remove is success, not a failure."""
        r = self.fx.unlink("--json")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual(json.loads(r.stdout)["result"], "absent")


class ReaperVendorLinkTests(unittest.TestCase):
    """Case 9: both reaper removal paths unlink the link first and record it."""

    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory(prefix="kos-reaper-vendor-001-")
        self.root = Path(self._tmp.name).resolve()

    def tearDown(self):
        self._tmp.cleanup()

    def fixture(self, name):
        base = self.root / name
        base.mkdir()
        return Fixture(base)

    def assert_vendor_intact(self, fx):
        self.assertTrue(fx.vendor.is_dir(), "main Vendor must survive")
        self.assertTrue((fx.vendor / "rime.xcframework").is_file())
        self.assertTrue((fx.vendor / "librime.a").is_file())

    def applied_row(self, payload, fx):
        rows = [a for a in payload.get("applied", []) if a.get("target") == str(fx.worktree)]
        self.assertEqual(len(rows), 1, rows)
        return rows[0]

    def test_reaper_unlinks_the_vendor_link_before_removal(self):
        """Case 9: apply_removals (9a) and archive-untracked (9b) both record it."""
        with self.subTest(path="apply_removals"):
            self.check_direct_removal(self.fixture("direct"))
        with self.subTest(path="archive-untracked"):
            self.check_archive_removal(self.fixture("archive"))

    def check_direct_removal(self, fx):
        """9a: the direct removal path (apply_removals)."""
        self.assertEqual(fx.link().returncode, 0)
        self.assertTrue(os.path.islink(fx.target))
        r = run_reaper(fx.main, "--apply", "--pr-mode", "off", "--json")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        payload = json.loads(r.stdout)
        rows = [row for row in payload["worktrees"] if row["path"] == str(fx.worktree)]
        self.assertEqual(len(rows), 1)
        self.assertEqual(rows[0]["state"], "REMOVE", rows[0])
        self.assertEqual(rows[0].get("vendor_link_unlinked"), str(fx.vendor))
        applied = self.applied_row(payload, fx)
        self.assertEqual(applied["result"], "removed")
        self.assertEqual(applied["vendor_link_unlinked"], str(fx.vendor))
        self.assertIn("main checkout", applied["vendor_link_note"])
        self.assertFalse(fx.worktree.exists(), "worktree must be removed")
        self.assertFalse(os.path.lexists(fx.target), "link must be gone")
        self.assert_vendor_intact(fx)

    def check_archive_removal(self, fx):
        """9b: the archive path records the unlink and packs only real files."""
        self.assertEqual(fx.link().returncode, 0)
        (fx.worktree / "spike.txt").write_text("spike\n", encoding="utf-8")
        archive_root = fx.root / "archives"
        r = run_reaper(fx.main, "--apply", "--archive-untracked",
                       "--archive-root", str(archive_root), "--pr-mode", "off", "--json")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        payload = json.loads(r.stdout)
        applied = self.applied_row(payload, fx)
        self.assertEqual(applied["result"], "removed")
        self.assertEqual(applied["vendor_link_unlinked"], str(fx.vendor))
        self.assertIn("main checkout", applied["vendor_link_note"])

        packages = sorted(archive_root.rglob("*.tgz"))
        self.assertEqual(len(packages), 1, "exactly one archive must be created")
        listing = subprocess.run(["tar", "-tzf", str(packages[0])],
                                 capture_output=True, text=True, check=True).stdout
        members = sorted(m for m in listing.splitlines() if m.strip())
        self.assertEqual(members, ["spike.txt"],
                         "the link is not worktree content and must not be archived")
        self.assertFalse(fx.worktree.exists(), "worktree must be removed")
        self.assert_vendor_intact(fx)


class GitignoreVendorLinkTests(unittest.TestCase):
    """Case 10: the committed pattern covers a symlink, not just a directory."""

    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory(prefix="kos-vendor-ignore-001-")
        self.root = Path(self._tmp.name).resolve()
        self.fx = Fixture(self.root)

    def tearDown(self):
        self._tmp.cleanup()

    def test_vendor_symlink_and_real_directory_are_both_ignored(self):
        self.fx.target.parent.mkdir(parents=True)
        os.symlink(str(self.fx.vendor), str(self.fx.target))
        self.assertTrue(os.path.islink(self.fx.target))
        self.assertEqual(self.fx.status_porcelain(), "",
                         "a Vendor symlink must not show up as untracked")

        os.unlink(self.fx.target)
        self.fx.target.mkdir()
        (self.fx.target / "librime.a").write_text("binary\n", encoding="utf-8")
        self.assertEqual(self.fx.status_porcelain(), "",
                         "a real Vendor directory must stay ignored")


if __name__ == "__main__":
    unittest.main()
