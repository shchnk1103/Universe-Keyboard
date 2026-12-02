#!/usr/bin/env python3
"""KOS-SINGLE-ENTRY-PHASE1B-001: seat preflight must import forwarder targets."""
from __future__ import annotations

import importlib.util
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[3]
TOOL = REPO / "scripts" / "kos" / "kos-seat-preflight.py"


class SeatPreflightForwarderTests(unittest.TestCase):
    def test_load_kos_board_imports_repository_target(self) -> None:
        with tempfile.TemporaryDirectory(prefix="kos-seat-forwarder-") as tmp:
            tools = Path(tmp) / "tools"
            tools.mkdir()
            (tools / "kos-board.py").write_text(
                "#!/usr/bin/env python3\n"
                "import os, sys\n"
                'TARGET = os.path.join(os.environ.get("UK_REPO", "missing"), '
                '"scripts", "kos", "kos-board.py")\n'
                "os.execv(sys.executable, [sys.executable, '-I', '-B', TARGET, "
                "*sys.argv[1:]])\n",
                encoding="utf-8",
            )
            env = {**os.environ, "KOS_HOME": tmp, "UK_REPO": str(REPO)}
            code = (
                "import importlib.util; "
                f"spec=importlib.util.spec_from_file_location('sp', {str(TOOL)!r}); "
                "module=importlib.util.module_from_spec(spec); spec.loader.exec_module(module); "
                "module.load_kos_board()"
            )
            result = subprocess.run(
                [sys.executable, "-I", "-B", "-c", code],
                env=env,
                capture_output=True,
                text=True,
                timeout=30,
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertNotIn("usage: kos-board.py", result.stdout)


if __name__ == "__main__":
    unittest.main()
