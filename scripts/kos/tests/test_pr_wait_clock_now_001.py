#!/usr/bin/env python3
"""KOS-PR-WAIT-CLOCK-NOW-FIX-001: default wait clock must expose `now`.

`cmd_wait` computes its timeout deadline as `clock.now + wait_timeout`, but
`_DefaultClock` only defined `sleep` and `print`. Any `pr_flow.py wait`
run against the default clock raised

    AttributeError: '_DefaultClock' object has no attribute 'now'

as soon as the checks snapshot contained pending rows. The defect stayed
hidden because every prior run injected an external clock through the
`_WAIT_CLOCK` seam.

`now` must be a monotonic reading (time.monotonic), never wall-clock
(time.time): the deadline is a duration comparison, so an NTP correction or
a manual clock change would either trigger a false timeout (forward jump) or
never time out at all (backward jump).
"""
from __future__ import annotations

import json
import sys
import tempfile
import unittest
from pathlib import Path

KOS_DIR = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(KOS_DIR))

import pr_flow as FLOW  # noqa: E402


def _ok(text: str):
    return FLOW.Result(0, text, "")


def _has(*parts):
    return lambda argv: all(part in argv for part in parts)


def _view(head="a" * 40, state="OPEN"):
    return _ok(json.dumps({"state": state, "headRefOid": head}))


def _job(name, bucket):
    return {"name": name, "state": bucket, "bucket": bucket, "link": ""}


def _json_step(items):
    return (lambda argv: "checks" in argv and "--json" in argv, _ok(json.dumps(items)))


class _Queue:
    """Minimal scripted runner: each step is (predicate, result)."""

    def __init__(self, steps):
        self.steps = list(steps)
        self.calls = []

    def run(self, argv, cwd=None, env=None):
        self.calls.append(argv)
        if not self.steps:
            raise AssertionError(f"unexpected extra runner call: {argv}")
        pred, result = self.steps.pop(0)
        if not pred(argv):
            raise AssertionError(f"predicate did not match: {argv}")
        return result


class DefaultClockNowTests(unittest.TestCase):
    """The default clock must expose a monotonic `now` property."""

    def test_default_clock_has_now_attribute(self) -> None:
        clock = FLOW._DefaultClock()
        self.assertTrue(hasattr(clock, "now"))
        self.assertIsInstance(clock.now, float)

    def test_now_is_monotonic_non_decreasing(self) -> None:
        clock = FLOW._DefaultClock()
        first = clock.now
        second = clock.now
        self.assertGreaterEqual(second, first)

    def test_now_does_not_read_wall_clock(self) -> None:
        """`now` must come from time.monotonic, not time.time.

        Replace time.time with a stub returning a huge fixed offset; a
        wall-clock implementation would jump to that value, a monotonic one
        stays put.
        """
        import time as _time

        original_time = _time.time
        huge_offset = 1_000_000_000.0

        def _fake_time():
            return huge_offset

        _time.time = _fake_time
        try:
            before = FLOW._DefaultClock().now
            after = FLOW._DefaultClock().now
        finally:
            _time.time = original_time

        # A wall-clock implementation would return ~1e9 here.
        self.assertLess(before, huge_offset)
        self.assertLess(after, huge_offset)
        self.assertGreaterEqual(after, before)


class CmdWaitWithDefaultClockTests(unittest.TestCase):
    """`cmd_wait` on the default clock must not raise AttributeError."""

    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.pm = self.root / "pm-log"
        self.logs = self.root / "land"
        self.flaky = self.root / "known-flaky.txt"
        self.flaky.write_text("", encoding="utf-8")
        # make sure no injected clock leaks in from another test module
        self._saved = FLOW._WAIT_CLOCK
        FLOW._WAIT_CLOCK = None

    def tearDown(self) -> None:
        FLOW._WAIT_CLOCK = self._saved
        self.tmp.cleanup()

    def _argv(self, extra=None):
        return [
            "wait", "266",
            "--expect-head", "a" * 40,
            "--repo", "shchnk1103/Universe-Keyboard",
            "--known-flaky", str(self.flaky),
            "--pm-log", str(self.pm),
            "--log-dir", str(self.logs),
        ] + (extra or [])

    def test_pending_with_default_clock_times_out_instead_of_crashing(self) -> None:
        """wait_timeout=0 makes the deadline already expired, so the very
        first pending snapshot must take the timeout branch."""
        runner = _Queue([
            (_has("pr", "view"), _view()),
            _json_step([_job("build", "pending")]),
        ])
        code = FLOW.main(self._argv(["--wait-timeout", "0", "--poll-interval", "1"]), runner=runner)
        self.assertNotEqual(code, 0, "timeout must fail closed with a non-zero code")
        payload = json.loads((self.logs / "land-266.json").read_text(encoding="utf-8"))
        self.assertEqual(payload["status"], "wait-timeout")


class InjectedClockStillWorksTests(unittest.TestCase):
    """The `_WAIT_CLOCK` injection seam must keep working (no regression)."""

    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.pm = self.root / "pm-log"
        self.logs = self.root / "land"
        self.flaky = self.root / "known-flaky.txt"
        self.flaky.write_text("", encoding="utf-8")
        self._saved = FLOW._WAIT_CLOCK

    def tearDown(self) -> None:
        FLOW._WAIT_CLOCK = self._saved
        self.tmp.cleanup()

    def test_injected_clock_now_sleep_print_still_drives_wait(self) -> None:
        class _Clock:
            def __init__(self):
                self.now = 0.0
                self.sleeps = []
                self.prints = []

            def sleep(self, seconds):
                self.sleeps.append(seconds)
                self.now += seconds

            def print(self, line):
                self.prints.append(line)

        clock = _Clock()
        FLOW._WAIT_CLOCK = clock
        runner = _Queue([
            (_has("pr", "view"), _view()),
            _json_step([_job("build", "pending")]),
            _json_step([_job("build", "pass")]),
        ])
        code = FLOW.main([
            "wait", "266",
            "--expect-head", "a" * 40,
            "--repo", "shchnk1103/Universe-Keyboard",
            "--known-flaky", str(self.flaky),
            "--pm-log", str(self.pm),
            "--log-dir", str(self.logs),
            "--wait-timeout", "60",
            "--poll-interval", "1",
        ], runner=runner)
        self.assertEqual(code, 0, code)
        self.assertTrue(clock.sleeps, "injected clock must still drive the sleep")
        payload = json.loads((self.logs / "land-266.json").read_text(encoding="utf-8"))
        self.assertEqual(payload["status"], "green")


if __name__ == "__main__":
    unittest.main()
