#!/usr/bin/env python3
"""KOS-HYGIENE-POLISH-001: one packet_type vocabulary across every KOS surface.

Incident (2026-12-03): a design review handed off to an Executor（代码） and was
told to write ``packet_type=code``, but clauses_spec accepted only
``quality-review|publish|fix|none``. The reviewer wrote ``fix`` while naming a
code-executor next station: the report said one thing and meant another, and no
test noticed because the accepted set was copied out by hand in more than one
place.

This module is the drift gate. It fails when any surface that consumes
packet_type grows or loses a value on its own.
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

KOS_DIR = Path(__file__).resolve().parent.parent
REPO_ROOT = KOS_DIR.parent.parent
sys.path.insert(0, str(KOS_DIR))

import clauses_spec  # noqa: E402

LINT = KOS_DIR / "kos-report-lint.py"


def load_module(name: str, path: Path):
    """Load a KOS script by path without relying on it being importable."""
    spec = importlib.util.spec_from_file_location(name, str(path))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)  # type: ignore[union-attr]
    return module


# Only "chain continues" surfaces drop `none`, so compare against this set.
CONTINUING_TYPES = set(clauses_spec.NEXT_HANDOFF_PACKET_TYPES) - {"none"}


def tail(packet_type: str) -> str:
    return (
        "NEXT-HANDOFF: next_role=Quality ; packet_type=%s ; "
        "input=/tmp/report.md+%s" % (packet_type, "0" * 64)
    )


class PacketTypeVocabularyTests(unittest.TestCase):
    def test_code_is_in_the_shared_vocabulary(self):
        self.assertIn("code", clauses_spec.NEXT_HANDOFF_PACKET_TYPES)

    def test_grammar_accepts_every_listed_type(self):
        for packet_type in clauses_spec.NEXT_HANDOFF_PACKET_TYPES:
            with self.subTest(packet_type=packet_type):
                self.assertIsNotNone(
                    clauses_spec.NEXT_HANDOFF_RE.match(tail(packet_type)),
                    "grammar rejects a value the vocabulary lists: %s" % packet_type,
                )

    def test_grammar_rejects_values_outside_the_vocabulary(self):
        for bad in ("bogus", "codex", "quality-reviewx", "CODE"):
            with self.subTest(packet_type=bad):
                self.assertIsNone(
                    clauses_spec.NEXT_HANDOFF_RE.match(tail(bad)),
                    "grammar accepted a value outside the vocabulary: %s" % bad,
                )

    def test_historical_fix_value_still_lints(self):
        # Older reports predate `code`; they must keep parsing.
        self.assertIn("fix", clauses_spec.NEXT_HANDOFF_PACKET_TYPES)
        self.assertIsNotNone(clauses_spec.NEXT_HANDOFF_RE.match(tail("fix")))

    def test_state_continues_the_chain_for_every_type(self):
        state = load_module("kos_state_for_packet_types", KOS_DIR / "kos-state.py")
        self.assertEqual(set(state.NEXT_STAGE_PACKET_TYPES), CONTINUING_TYPES,
                         "kos-state NEXT_STAGE_PACKET_TYPES drifted from clauses_spec")

    def test_relay_has_a_suffix_for_every_type(self):
        relay = load_module("kos_relay_for_packet_types", KOS_DIR / "kos-relay.py")
        self.assertEqual(set(relay.PTYPE_SUFFIX), CONTINUING_TYPES,
                         "kos-relay PTYPE_SUFFIX drifted from clauses_spec")
        # A missing entry is a KeyError at draft time, so every value needs one.
        for packet_type in CONTINUING_TYPES:
            self.assertTrue(relay.PTYPE_SUFFIX[packet_type].strip())

    def test_lint_message_renders_the_shared_vocabulary(self):
        """The help text must list exactly what the grammar accepts.

        R5 only fires for non-grandfathered reports, so the fixture carries a
        REPORT_ACK.json entry dated after the R5 cutover. That is the real
        path a worker sees when they forget the tail note.
        """
        # R4 only needs the "<tool> set <name> idle <task>" shape, so the
        # fixture stays free of machine-specific absolute paths.
        body = "DONE\nkos-board.py set Cole idle KOS-FIXTURE-001\n"
        with tempfile.TemporaryDirectory() as tmp:
            report = Path(tmp) / "report.md"
            report.write_bytes(body.encode("utf-8"))
            ack = {
                "acked": {
                    "report.md": {
                        "sha256": hashlib.sha256(report.read_bytes()).hexdigest(),
                        "acked_at": "2027-01-01T00:00:00+0800",
                    }
                }
            }
            (Path(tmp) / "REPORT_ACK.json").write_text(
                json.dumps(ack), encoding="utf-8")
            out = subprocess.run(
                [sys.executable, "-I", "-B", str(LINT), str(report)],
                capture_output=True, text=True, env=os.environ.copy(),
            )
        combined = out.stdout + out.stderr
        expected = "packet_type=<%s>" % "|".join(clauses_spec.NEXT_HANDOFF_PACKET_TYPES)
        self.assertIn(expected, combined,
                      "lint help text does not render the shared vocabulary; got: %s"
                      % combined.strip())


if __name__ == "__main__":
    unittest.main()
