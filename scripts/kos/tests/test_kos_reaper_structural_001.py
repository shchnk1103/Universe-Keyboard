"""KOS-REAPER-STRUCTURAL-BRANCH-001 —— 结构性分支永不进 REMOVE 的红测。

病灶（2026-12-02 00:40 实测）：reaper 用「分支是 origin/main 的祖先」判定可删，
于是 `main` 和 `release/1.0.5` 被打印成 PLAN REMOVE。`-d` 可能会拒绝，但那是运气。

契约：
- `main` / `master` / `develop` / `release/*` / `hotfix/*` / `appstore/*` 永远 KEEP，
  理由为 `structural branch (never reclaimed)`；
- 白名单只有一份：脚本里的 `STRUCTURAL_BRANCH_PATTERNS` 常量，测试直接引用；
- 普通已合并特性分支仍然 REMOVE（不能为了护栏关掉回收能力）；
- 只有结构性分支的仓库上 `--apply`：`deleted: 0`。

全部用例在 tempdir 的临时 git 仓库里跑，绝不触碰真实仓库。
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

REPO = Path(__file__).resolve().parents[3]
TOOL = Path(os.environ.get("KOS_TEST_REAPER_TOOL",
                           str(REPO / "scripts" / "kos" / "kos-reaper.py")))
PY = sys.executable


def load_tool_module():
    """把 kos-reaper.py 当模块载入，直接读白名单常量（避免测试里抄第二份）。"""
    spec = importlib.util.spec_from_file_location("kos_reaper_structural_under_test", TOOL)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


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


def find_row(rows, key, value):
    for row in rows:
        if row.get(key) == value:
            return row
    return None


class StructuralFixture:
    """仓库当前分支是 `work`，`main` 是未被 check out 的本地分支。

    这样 `main` 必然走「分支分类」路径（而不是被主 checkout 占用而豁免），
    祖先判据恰好会把旧代码判成 REMOVE —— 这正是要回归的红测场景。
    """

    def __init__(self, root: Path, include_feature=True):
        self.root = root
        self.include_feature = include_feature
        self.repo = root / "repo"
        self.repo.mkdir(parents=True)
        run_git(self.repo, "init", "-b", "main")
        (self.repo / "seed.txt").write_text("seed\n", encoding="utf-8")
        run_git(self.repo, "add", "seed.txt")
        run_git(self.repo, "commit", "-m", "seed")
        self.main_sha = run_git(self.repo, "rev-parse", "HEAD").stdout.strip()
        # 伪造 origin/main：直接把远端跟踪引用指到 main 的提交，无需网络。
        run_git(self.repo, "update-ref", "refs/remotes/origin/main", self.main_sha)

        # 结构性分支：全部停在 origin/main 上（即「已合并」），旧代码会判 REMOVE。
        for name in ("release/1.0.5", "appstore/1.0.5-20261201",
                     "hotfix/1.0.5-crash", "develop", "master"):
            run_git(self.repo, "branch", name, self.main_sha)

        # 普通已合并特性分支：必须仍然 REMOVE（回收能力回归）。
        if include_feature:
            run_git(self.repo, "branch", "feat/merged-ok", self.main_sha)

        # 把当前检出切到 work，让本地分支 main 不再被主 checkout 占用。
        run_git(self.repo, "checkout", "-b", "work", self.main_sha)

    def reaper(self, *extra):
        cmd = [PY, "-B", str(TOOL), "--repo", str(self.repo), *extra]
        return subprocess.run(cmd, capture_output=True, text=True)


class StructuralBranchTests(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory(prefix="kos-reaper-structural-001-")
        self.root = Path(self._tmp.name).resolve()
        self.fx = StructuralFixture(self.root)

    def tearDown(self):
        self._tmp.cleanup()

    def classify(self, *extra):
        r = self.fx.reaper("--json", "--pr-mode", "off", *extra)
        self.assertEqual(r.returncode, 0, r.stderr)
        return json.loads(r.stdout)

    def test_structural_branches_are_kept_even_when_ancestor(self):
        """main / release / appstore / hotfix / develop / master 全部 KEEP。"""
        data = self.classify()
        for name in ("main", "release/1.0.5", "appstore/1.0.5-20261201",
                     "hotfix/1.0.5-crash", "develop", "master"):
            row = find_row(data["branches"], "name", name)
            self.assertIsNotNone(row, "branch %s not enumerated" % name)
            self.assertEqual(row["state"], "KEEP", "%s should be KEEP" % name)
            self.assertEqual(row["reason"], "structural branch (never reclaimed)")

    def test_structural_branches_never_appear_planned(self):
        data = self.classify()
        planned = [b["name"] for b in data["planned"] if b["kind"] == "branch"]
        for name in ("main", "release/1.0.5", "appstore/1.0.5-20261201"):
            self.assertNotIn(name, planned)

    def test_merged_feature_branch_still_removable(self):
        """回归：护栏不能把普通已合特性分支也保护掉。"""
        data = self.classify()
        row = find_row(data["branches"], "name", "feat/merged-ok")
        self.assertEqual(row["state"], "REMOVE")
        self.assertIn("ancestor", row["evidence"])

    def test_apply_on_structural_only_repo_deletes_nothing(self):
        """只含结构性分支的仓库上 --apply，删除数必须是 0。"""
        tmp = tempfile.TemporaryDirectory(prefix="kos-reaper-structural-apply-")
        self.addCleanup(tmp.cleanup)
        fx = StructuralFixture(Path(tmp.name).resolve(), include_feature=False)
        r = fx.reaper("--apply", "--pr-mode", "off")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("deleted: 0 item(s)", r.stdout)
        # 结构性分支仍真实存在。
        branches = run_git(fx.repo, "for-each-ref", "--format=%(refname:short)",
                           "refs/heads").stdout.splitlines()
        for name in ("main", "release/1.0.5", "appstore/1.0.5-20261201"):
            self.assertIn(name, branches)


class StructuralWhitelistTests(unittest.TestCase):
    def test_whitelist_is_a_single_constant_covering_required_names(self):
        mod = load_tool_module()
        patterns = mod.STRUCTURAL_BRANCH_PATTERNS
        for name in ("main", "release/1.0.5", "hotfix/x", "appstore/1.0.5",
                     "develop", "master"):
            self.assertTrue(mod.is_structural_branch(name),
                            "%s should be structural via %r" % (name, patterns))
        self.assertFalse(mod.is_structural_branch("feat/merged-ok"))

    def test_default_branch_from_origin_head_is_protected(self):
        """origin/HEAD 指向的分支（即使不叫 main）也受保护。"""
        mod = load_tool_module()
        self.assertTrue(mod.is_structural_branch("trunk", "trunk"))
        self.assertFalse(mod.is_structural_branch("trunk", None))


if __name__ == "__main__":
    unittest.main()
