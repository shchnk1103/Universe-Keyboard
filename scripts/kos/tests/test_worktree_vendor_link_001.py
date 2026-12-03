"""KOS-WORKTREE-VENDOR-LINK-001 -- the RimeBridge Vendor symlink as toolchain.

A fresh KOS task worktree has no `Packages/RimeBridge/Vendor`, so Xcode fails
with `Missing package product` and every UI/device task used to start with the
same manual, unrecorded `ln -s`. These cases pin the replacement:

  1-5  `kos-vendor-link.py link`: create, idempotent, real dir untouched,
       wrong link refused, missing source refused (never fabricate an empty one)
  6-8  `kos-vendor-link.py unlink`: only a symlink is removed; the main Vendor
       and its files survive; a real directory is refused; absent is not an error
  9    the reaper has NO Vendor hook: both measured .gitignore realities are
       pinned (ignored link -> removal just works; untracked link -> KEEP),
       and no vendor_link_* key ever appears in a reaper row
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
# The pre-PR pattern: a trailing slash matches a directory only, so a Vendor
# *symlink* shows up as an untracked file (the old-`.gitignore` reality the
# reaper still meets in every existing worktree).
OLD_GITIGNORE = "Packages/RimeBridge/Vendor/\n"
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

    def __init__(self, root, gitignore_text=None):
        self.root = Path(root)
        self.main = self.root / "main"
        self.main.mkdir()
        run_git(self.main, "init", "-b", "main")
        if gitignore_text is None:
            shutil.copyfile(GITIGNORE, self.main / ".gitignore")
        else:
            self.main.joinpath(".gitignore").write_text(gitignore_text, encoding="utf-8")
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
    """Case 9 (code-r2): the reaper has NO Vendor hook, by measurement.

    Both .gitignore realities are pinned so a future hook cannot sneak back in:

    - new pattern (link ignored): removal succeeds with the link still present;
    - old pattern (link untracked): the worktree is classified KEEP with
      `not a regular file` naming the Vendor path before any hook could run.

    In neither case may any `vendor_link_*` key appear in a reaper row: an
    unlink before a refused removal can strand a live worktree without its
    Vendor link (the exact `Missing package product` symptom this task removes).
    """

    VENDOR_KEYS = ("vendor_link_unlinked", "vendor_link_note", "vendor_link_error")

    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory(prefix="kos-reaper-vendor-001-")
        self.root = Path(self._tmp.name).resolve()

    def tearDown(self):
        self._tmp.cleanup()

    def fixture(self, name, gitignore_text=None):
        base = self.root / name
        base.mkdir()
        return Fixture(base, gitignore_text=gitignore_text)

    def assert_vendor_intact(self, fx):
        self.assertTrue(fx.vendor.is_dir(), "main Vendor must survive")
        self.assertTrue((fx.vendor / "rime.xcframework").is_file())
        self.assertTrue((fx.vendor / "librime.a").is_file())

    def row_for(self, payload, fx):
        rows = [row for row in payload["worktrees"] if row["path"] == str(fx.worktree)]
        self.assertEqual(len(rows), 1, rows)
        return rows[0]

    def assert_no_vendor_keys(self, payload):
        """The absence must be asserted, not merely not crashed into."""
        for key in self.VENDOR_KEYS:
            self.assertNotIn(key, json.dumps(payload),
                             "reaper rows must not mention Vendor links")
            for row in payload.get("worktrees", []):
                self.assertNotIn(key, row)
            for row in payload.get("applied", []):
                self.assertNotIn(key, row)

    def test_removed_worktree_keeps_its_ignored_link_and_no_vendor_key(self):
        """New .gitignore: the link is ignored, removal succeeds, hookless."""
        fx = self.fixture("ignored")
        self.assertEqual(fx.link().returncode, 0)
        self.assertTrue(os.path.islink(fx.target))

        r = run_reaper(fx.main, "--apply", "--pr-mode", "off", "--json")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        payload = json.loads(r.stdout)
        row = self.row_for(payload, fx)
        self.assertEqual(row["state"], "REMOVE", row)
        applied = [a for a in payload.get("applied", [])
                   if a.get("target") == str(fx.worktree)]
        self.assertEqual(len(applied), 1, applied)
        self.assertEqual(applied[0]["result"], "removed")
        self.assertFalse(fx.worktree.exists(), "worktree must be removed")
        self.assert_vendor_intact(fx)
        self.assert_no_vendor_keys(payload)

    def test_untracked_link_classifies_keep_and_no_vendor_key(self):
        """Old .gitignore: the link is untracked, KEEP names it, hook never ran."""
        fx = self.fixture("untracked", gitignore_text=OLD_GITIGNORE)
        self.assertEqual(fx.link().returncode, 0)
        self.assertTrue(os.path.islink(fx.target))

        # Dry run with the archive path enabled: this is the only configuration
        # in which untracked_only is even consulted, and it is where Vera
        # measured `not a regular file`. --archive-root is required by the
        # switch, but a dry run never writes anything.
        archive_root = fx.root / "archives"
        r = run_reaper(fx.main, "--archive-untracked",
                       "--archive-root", str(archive_root),
                       "--pr-mode", "off", "--json")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        payload = json.loads(r.stdout)
        row = self.row_for(payload, fx)
        self.assertEqual(row["state"], "KEEP", row)
        self.assertIn("worktree has changes that cannot be archived", row["reason"])
        self.assertIn("not a regular file", row["reason"])
        self.assertIn("Packages/RimeBridge/Vendor", row["reason"])
        self.assertTrue(fx.worktree.exists(),
                        "a KEEP worktree must survive untouched")
        self.assertTrue(os.path.islink(fx.target), "the link must be untouched")
        self.assert_vendor_intact(fx)
        self.assert_no_vendor_keys(payload)


class ReaperArchivePathVendorLinkTests(unittest.TestCase):
    """Case 11 (code-r3): the ARCHIVE path must not take the Vendor link.

    The two pins in `ReaperVendorLinkTests` both miss the archive route:

    - the new-pattern case drives `--apply` WITHOUT `--archive-untracked`, so the
      worktree is classified REMOVE and goes through `apply_removals`;
    - the old-pattern case drives a dry run, where the worktree is classified
      KEEP before any hook could run.

    A hook placed only in `archive_and_remove_worktree()` is invisible to both.
    With the new `.gitignore` the link is *ignored* (so it is not an untracked
    file at all), and a worktree holding the link plus one ordinary untracked
    file classifies ARCHIVE -- that route is normal, not an edge case. The
    reviewer reproduced the harm there by re-inserting the round-1 archive
    hook verbatim: every test in the repository passed, yet the Vendor link
    disappeared while the worktree survived.

    This case drives the archive route for real (a real `git worktree`
    fixture, so the classification is what makes the difference) and pins:
      (a) the archive path actually ran -- the row says ARCHIVE and a package
          exists under the archive root;
      (b) the shared Vendor content in the main checkout survives intact, and
          the archived package holds the worktree's own untracked file;
      (c) no vendor_link_* key appears in the row or in the `applied` section.

    On (b): the link lives *inside* the worktree, and a successful archive
    removes that worktree, so the link necessarily goes with the directory --
    that is `git worktree remove` removing a directory, not the reaper
    touching Vendor. What must never happen is the main checkout's Vendor
    (whose bytes the link pointed at) being harmed, and that is asserted
    directly. The harm the round-1 hook caused was different in kind: it
    unlinked the link *as a separate action* before the removal was known to
    succeed, so a removal that then refused left a live worktree without its
    Vendor link. (c) is the observable signature of that hook, and it is what
    this case pins alongside the source-level pin below.
    """

    VENDOR_KEYS = ("vendor_link_unlinked", "vendor_link_note", "vendor_link_error")

    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory(prefix="kos-reaper-archive-001-")
        self.root = Path(self._tmp.name).resolve()
        base = self.root / "archived"
        base.mkdir()
        self.fx = Fixture(base)
        self.archive_root = self.root / "archives"

    def tearDown(self):
        self._tmp.cleanup()

    def row_for(self, payload):
        rows = [row for row in payload["worktrees"]
                if row["path"] == str(self.fx.worktree)]
        self.assertEqual(len(rows), 1, rows)
        return rows[0]

    def test_archive_route_keeps_the_main_vendor_and_records_no_vendor_key(self):
        # The new .gitignore ignores the link, so it is not an untracked file.
        self.assertEqual(self.fx.link().returncode, 0)
        self.assertTrue(os.path.islink(self.fx.target))
        # One ordinary untracked file makes the dirty source exactly
        # "untracked files only", which is what upgrades the row to ARCHIVE.
        stray = self.fx.worktree / "notes.txt"
        stray.write_text("scratch\n", encoding="utf-8")
        self.assertEqual(self.fx.status_porcelain(), "?? notes.txt\n")

        r = run_reaper(self.fx.main, "--apply", "--archive-untracked",
                       "--archive-root", str(self.archive_root),
                       "--pr-mode", "off", "--json")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        payload = json.loads(r.stdout)
        row = self.row_for(payload)

        # (a) the archive path really ran: ARCHIVE classified, package written.
        self.assertEqual(row["state"], "ARCHIVE", row)
        applied = [a for a in payload.get("applied", [])
                   if a.get("target") == str(self.fx.worktree)]
        self.assertEqual(len(applied), 1, applied)
        self.assertEqual(applied[0]["result"], "removed", applied[0])
        package = applied[0].get("package")
        self.assertTrue(package, "the archive path must report its package")
        self.assertTrue(Path(package).is_file(),
                        "an archive package must exist on disk: %s" % package)
        self.assertTrue(str(package).startswith(str(self.archive_root)),
                        "the package must live under the archive root")
        self.assertGreater(Path(package).stat().st_size, 0)
        listing = subprocess.run(["tar", "-tzf", str(package)],
                                 capture_output=True, text=True)
        self.assertEqual(listing.returncode, 0, listing.stderr)
        self.assertIn("notes.txt", listing.stdout)

        # (b) the shared Vendor content in the main checkout is untouched.
        self.assertTrue(self.fx.vendor.is_dir(), "main Vendor must survive")
        self.assertTrue((self.fx.vendor / "rime.xcframework").is_file())
        self.assertTrue((self.fx.vendor / "librime.a").is_file())

        # (c) no Vendor key may appear anywhere in the reaper output.
        for key in self.VENDOR_KEYS:
            self.assertNotIn(key, json.dumps(payload),
                             "reaper rows must not mention Vendor links")
            self.assertNotIn(key, row)
            for entry in payload.get("applied", []):
                self.assertNotIn(key, entry)


class ReaperSourceHasNoVendorHookTests(unittest.TestCase):
    """Case 12 (code-r3): a second, source-level pin on the same invariant.

    A source-text assertion is acceptable here on purpose. The invariant is
    not "the reaper handles Vendor in some particular way" -- it is "the
    reaper must not know about Vendor at all". Any hook, any recording key and
    any vendor path constant inside `kos-reaper.py` is a violation, whether or
    not a behavioural test happens to trip over it. The reviewer's third
    mutant confirmed the gap: a hook that records nothing still passes every
    behavioural case in the suite.

    The path is resolved relative to this test file, so it stays a sibling
    script reference rather than an absolute local path and
    `check_no_local_paths.py` remains green.
    """

    FORBIDDEN = (
        "vendor_link_unlinked",
        "vendor_link_note",
        "vendor_link_error",
        "unlink_vendor_link_before_removal",
        "VENDOR_REL",
        "VENDOR_LINK_NOTE",
    )

    def test_reaper_source_mentions_no_vendor_hook(self):
        source = REAPER.read_text(encoding="utf-8")
        for token in self.FORBIDDEN:
            self.assertNotIn(
                token, source,
                "kos-reaper.py must not know about Vendor (found %r); the "
                "reaper neither unlinks nor records Vendor links" % token)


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
