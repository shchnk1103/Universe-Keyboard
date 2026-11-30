#!/usr/bin/env python3
"""KOS-DISPATCH-GUARD-TOOLIZE-001: dispatch entry-point seat guard.

问题账 pm-block-issued-on-full-department-recurrence：PM 生成 5 行派发块时
不检查目标部门空席数，部门满时 Human 无法粘贴块。守卫加在两个派发入口：

- ``kos_handoff.py dispatch``（授权生成）；
- ``kos_current.py dispatch``（登记）。

分支覆盖（红测先行）：
  1. 部门满 → 无 --force 拒绝（exit 2，报出部门名与占用明细）；
  2. 部门满 + --force → 放行并标记 forced=true；
  3. 部分可用 → 警告放行，警告写明 free=N requested=M；
  4. 待转达（pending）席位算 OCCUPIED（与 kos-seat-preflight 同侧）；
  5. FREE 部门 → 静默通过。

FREE 判定复用 scripts/kos/kos-seat-preflight.py（importlib 装载，不复制
FREE 定义）。测试夹具全部注入 /tmp（KOS_HOME 指向临时家、kos-board.py 取
仓库副本、ROSTER.md 部门池表经 _kos_pm_next_fixture 注入），不读写真实
外部台账。
"""
from __future__ import annotations

import hashlib
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

KOS_DIR = Path(__file__).resolve().parent.parent
ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(KOS_DIR))
sys.path.insert(0, str(Path(__file__).resolve().parent))

import _kos_pm_next_fixture  # noqa: E402

# 仓库内 kos-board.py 是状态源副本来源（含 _is_pending/待转达口径，
# PR #483）；不依赖机器上的 live 工具，CI 与隔离 HOME 亦可跑。
REPO_BOARD_TOOL = ROOT / "scripts" / "kos" / "kos-board.py"

# 与部门池表对应的车间花名册（kos-board.py roster() 读取的 KOS-ROLES-001
# 角色），Quinn/Maya=Quality，Ivy/Cole=Executor（代码）。
BOARD_ROSTER = """# 名册（守卫测试夹具）
| 名字 | 角色 | 当前担任者 | 角色卡 |
|---|---|---|---|
| Quinn | Quality | Fixture | Quinn.md |
| Maya | Quality | Fixture | Maya.md |
| Ivy | Executor（代码） | Fixture | Ivy.md |
| Cole | Executor（代码） | Fixture | Cole.md |
| Jack | PM | Fixture | Jack.md |
"""

BOARD_HEADER = """# 岗位牌子（PM 登记挂「待转达」，worker claim 后翻「工作中」，收尾运行 kos-role-release.sh 改回「空闲」）
| 名字 | 牌子 | 任务 | 更新时间 | 备注 |
|---|---|---|---|---|
"""


def _write(path: Path, text: str) -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding="utf-8")
    return path


class _GuardFixtureMixin(unittest.TestCase):
    """临时 KOS_HOME：内含仓库版 kos-board.py、车间花名册与 BOARD.md。

    部门池花名册（kos_handoff 角色归一用）经 _kos_pm_next_fixture 注入。
    KOS_HOME 显式指向夹具家 → 守卫处于激活状态；BOARD.md 缺行按空闲。
    """

    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.home = Path(self.tmp.name) / "home"
        _write(self.home / "KOS-ROLES-001" / "roles" / "ROSTER.md", BOARD_ROSTER)
        _write(self.home / "tools" / "kos-board.py", REPO_BOARD_TOOL.read_text(encoding="utf-8"))
        self._pm_next_saved = _kos_pm_next_fixture.install(set_roster=True)
        self._old_home = os.environ.get("KOS_HOME")
        os.environ["KOS_HOME"] = str(self.home)

    def tearDown(self) -> None:
        if self._old_home is None:
            os.environ.pop("KOS_HOME", None)
        else:
            os.environ["KOS_HOME"] = self._old_home
        _kos_pm_next_fixture.uninstall(self._pm_next_saved)
        self.tmp.cleanup()

    # --- fixture helpers ---------------------------------------------------

    def write_board(self, rows: list[str]) -> None:
        _write(self.home / "KOS-ROLES-001" / "BOARD.md",
               BOARD_HEADER + "".join(row + "\n" for row in rows))

    def write_queue(self, items: list[dict]) -> None:
        _write(self.home / "QUEUE.json", json.dumps({"items": items}, ensure_ascii=False))

    def write_packet(self) -> tuple[Path, str]:
        packet = _write(Path(self.tmp.name) / "pkg.md", "# 任务包：守卫\n内容\n")
        return packet, hashlib.sha256(packet.read_bytes()).hexdigest()


class HandoffDispatchGuardTests(_GuardFixtureMixin):
    """kos_handoff.py dispatch 授权生成入口的席位守卫。"""

    def _dispatch(self, *extra: str, role: str = "Quality 部门") -> subprocess.CompletedProcess:
        packet, _ = self.write_packet()
        merged = dict(os.environ)
        merged["PYTHONDONTWRITEBYTECODE"] = "1"
        return subprocess.run(
            [sys.executable, "-I", "-B", str(KOS_DIR / "kos_handoff.py"),
             "dispatch", "--packet", str(packet), "--role", role, *extra],
            capture_output=True, text=True, env=merged, timeout=120)

    def test_full_department_refuses_without_force(self) -> None:
        self.write_board([
            "| Quinn | 工作中 | KOS-DEMO-001 | 2026-11-30 08:00 | claim=2026-11-30 08:05 |",
            "| Maya | 工作中 | KOS-DEMO-002 | 2026-11-30 08:00 | claim=2026-11-30 08:05 |",
        ])
        r = self._dispatch()
        self.assertEqual(r.returncode, 2, r.stdout + r.stderr)
        self.assertEqual(r.stdout, "")
        self.assertIn("STOPPED", r.stderr)
        self.assertIn("Quality", r.stderr)          # 部门名
        self.assertIn("FREE=0/2", r.stderr)
        self.assertIn("KOS-DEMO-001", r.stderr)     # 占用明细逐席位
        self.assertIn("OCCUPIED", r.stderr)

    def test_full_department_force_overrides_and_marks_forced(self) -> None:
        self.write_board([
            "| Quinn | 工作中 | KOS-DEMO-001 | 2026-11-30 08:00 | claim=2026-11-30 08:05 |",
            "| Maya | 工作中 | KOS-DEMO-002 | 2026-11-30 08:00 | claim=2026-11-30 08:05 |",
        ])
        packet, sha = self.write_packet()
        r = self._dispatch("--force")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("forced=true", r.stderr)
        self.assertIn(f"SHA-256：{sha}", r.stdout)
        self.assertEqual(len(r.stdout.strip().splitlines()), 5)

    def test_partial_availability_warns_and_allows_with_counts(self) -> None:
        self.write_board([
            "| Quinn | 工作中 | KOS-DEMO-001 | 2026-11-30 08:00 | claim=2026-11-30 08:05 |",
            "| Maya | 空闲 | KOS-OLD-001 | 2026-11-30 08:00 | done=2026-11-30 07:00 |",
        ])
        r = self._dispatch("--requested", "2")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("free=1", r.stderr)
        self.assertIn("requested=2", r.stderr)
        self.assertIn("警告", r.stderr)
        # 放行：块照常生成
        self.assertEqual(len(r.stdout.strip().splitlines()), 5)
        self.assertNotIn("forced=true", r.stderr)

    def test_free_department_passes_silently(self) -> None:
        self.write_board([
            "| Quinn | 空闲 | KOS-OLD-001 | 2026-11-30 08:00 | done=2026-11-30 07:00 |",
            "| Maya | 空闲 | | | |",
        ])
        r = self._dispatch()
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual(r.stderr, "")
        self.assertEqual(len(r.stdout.strip().splitlines()), 5)

    def test_pending_seat_counts_as_occupied(self) -> None:
        # PR #483 口径：待转达（已登记、工人未 claim）席位归 OCCUPIED。
        self.write_board([
            "| Quinn | 待转达 | KOS-NEW-001 | 2026-11-30 08:00 | |",
            "| Maya | 空闲 | | | |",
        ])
        r = self._dispatch("--requested", "2")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("free=1", r.stderr)
        self.assertIn("requested=2", r.stderr)
        # 待转达席位不算 free：单席位部门满 → 拒绝
        self.write_board([
            "| Quinn | 待转达 | KOS-NEW-001 | 2026-11-30 08:00 | |",
            "| Maya | 工作中 | KOS-DEMO-003 | 2026-11-30 08:00 | claim=2026-11-30 08:05 |",
        ])
        r2 = self._dispatch()
        self.assertEqual(r2.returncode, 2, r2.stdout + r2.stderr)
        self.assertIn("FREE=0/2", r2.stderr)
        self.assertIn("待转达", r2.stderr)

    def test_queue_inflight_counts_as_occupied(self) -> None:
        # 与 preflight 同侧：QUEUE 在途（无终态报告）占用，即使牌子空闲。
        self.write_board([
            "| Quinn | 空闲 | KOS-OLD-001 | 2026-11-30 08:00 | |",
            "| Maya | 工作中 | KOS-DEMO-004 | 2026-11-30 08:00 | claim=2026-11-30 08:05 |",
        ])
        self.write_queue([{"zone": "queue", "owner": "Quinn", "id": "KOS-INFLIGHT-001"}])
        r = self._dispatch()
        self.assertEqual(r.returncode, 2, r.stdout + r.stderr)
        self.assertIn("FREE=0/2", r.stderr)
        self.assertIn("KOS-INFLIGHT-001", r.stderr)

    def test_non_department_role_skips_guard(self) -> None:
        # 个人名（O207 会在生成入口拒绝）之外的无法归一文本：守卫不拦
        # 归一失败（那由 O207 角色归一负责），这里验证守卫本身不误伤。
        # 用 --role 无法归一的文本时 O207 先拒绝；守卫只对能归一到部门池
        # 的角色生效，因此直接验证 PERSONAL 角色在 O207 拒绝路径不受守卫影响。
        r = self._dispatch(role="NoSuchPerson")
        self.assertEqual(r.returncode, 2)
        self.assertEqual(r.stdout, "")


class CurrentDispatchGuardTests(_GuardFixtureMixin):
    """kos_current.py dispatch 登记入口的席位守卫。"""

    def _stage(self) -> tuple[Path, Path, Path, Path]:
        task_dir = Path(self.tmp.name) / "TASK-GUARD"
        pkg = _write(task_dir / "pkg.md", "# pkg\n")
        params = _write(task_dir / "params.txt", "params\n")
        auth = _write(task_dir / "auth.md", "Human auth\n")
        return task_dir, pkg, params, auth

    def _dispatch(self, *extra: str, role: str = "Executor（代码）部门") -> subprocess.CompletedProcess:
        task_dir, pkg, params, auth = self._stage()
        merged = dict(os.environ)
        merged["PYTHONDONTWRITEBYTECODE"] = "1"
        return subprocess.run(
            [sys.executable, "-I", "-B", str(KOS_DIR / "kos_current.py"),
             "dispatch", "--task-dir", str(task_dir), "--task-id", "TASK-GUARD",
             "--active-step", "code-r1", "--role", role,
             "--package-path", str(pkg), "--params-path", str(params),
             "--authorization-path", str(auth), "--updated-by", "Jack",
             "--expect-rev", "0", *extra],
            capture_output=True, text=True, env=merged, timeout=120)

    def test_full_department_refuses_registration(self) -> None:
        self.write_board([
            "| Ivy | 工作中 | KOS-DEMO-101 | 2026-11-30 08:00 | claim=2026-11-30 08:05 |",
            "| Cole | 工作中 | KOS-DEMO-102 | 2026-11-30 08:00 | claim=2026-11-30 08:05 |",
        ])
        r = self._dispatch()
        self.assertEqual(r.returncode, 2, r.stdout + r.stderr)
        self.assertIn("STOPPED", r.stderr)
        self.assertIn("Executor（代码）", r.stderr)
        self.assertIn("FREE=0/2", r.stderr)
        self.assertFalse((Path(self.tmp.name) / "TASK-GUARD" / "CURRENT.json").exists())

    def test_full_department_force_registers_and_records_forced(self) -> None:
        self.write_board([
            "| Ivy | 工作中 | KOS-DEMO-101 | 2026-11-30 08:00 | claim=2026-11-30 08:05 |",
            "| Cole | 工作中 | KOS-DEMO-102 | 2026-11-30 08:00 | claim=2026-11-30 08:05 |",
        ])
        r = self._dispatch("--force")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("forced=true", r.stderr)
        current = json.loads((Path(self.tmp.name) / "TASK-GUARD" / "CURRENT.json").read_text(encoding="utf-8"))
        self.assertTrue(current.get("forced"))

    def test_free_department_registers_without_warning(self) -> None:
        r = self._dispatch()
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual(r.stderr, "")
        current = json.loads((Path(self.tmp.name) / "TASK-GUARD" / "CURRENT.json").read_text(encoding="utf-8"))
        self.assertFalse(current.get("forced"))
        self.assertEqual(current["role"], "Executor（代码）部门")

    def test_pending_seat_blocks_registration(self) -> None:
        # 代码部门两席：一席待转达（PM 已登记未开工），一席工作中 → 满。
        self.write_board([
            "| Ivy | 待转达 | KOS-NEW-101 | 2026-11-30 08:00 | |",
            "| Cole | 工作中 | KOS-DEMO-102 | 2026-11-30 08:00 | claim=2026-11-30 08:05 |",
        ])
        r = self._dispatch()
        self.assertEqual(r.returncode, 2, r.stdout + r.stderr)
        self.assertIn("待转达", r.stderr)
        self.assertFalse((Path(self.tmp.name) / "TASK-GUARD" / "CURRENT.json").exists())

    def test_personal_role_skips_guard(self) -> None:
        # 登记入口既有调用方传个人名/组合角色：无法归一到部门池 → 守卫跳过，
        # 保持既有行为（即使夹具看板部门满也不拦）。
        self.write_board([
            "| Ivy | 工作中 | KOS-DEMO-101 | 2026-11-30 08:00 | claim=2026-11-30 08:05 |",
            "| Cole | 工作中 | KOS-DEMO-102 | 2026-11-30 08:00 | claim=2026-11-30 08:05 |",
        ])
        r = self._dispatch(role="Wendy")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        current = json.loads((Path(self.tmp.name) / "TASK-GUARD" / "CURRENT.json").read_text(encoding="utf-8"))
        self.assertEqual(current["role"], "Wendy")


if __name__ == "__main__":
    unittest.main()
