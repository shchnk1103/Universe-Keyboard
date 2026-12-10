"""Tests for the expanded controlled CI tiers (CI-TIERING-002).

The new tiers exist to stop common, real combinations from falling into the
full six-job gate when the affected areas can be tested more narrowly:

* ``Keyboard/`` plus ``Packages/KeyboardCore`` — the keyboard UI adopts a new
  Core API;
* ``Universe Keyboard/`` plus ``Packages/KeyboardCore`` — the app adopts a
  new Core API;
* ``Keyboard/`` plus ``Packages/RimeBridge`` — the keyboard UI adopts a new
  RimeBridge API;
* localization catalogs only — string resources, no code.

Every new tier is still fail-closed: an unknown path, a ``.pbxproj`` or a
sync/keychain path inside a new combination falls back to ``full``. The seal
path is untouched: it always requires every heavy job.
"""

from __future__ import annotations

import importlib.util
import sys
import unittest
from pathlib import Path

CLASSIFIER_SCRIPT = Path(__file__).parents[1] / "classify_changes.py"
SPEC = importlib.util.spec_from_file_location(
    "classify_changes_tiers_002", CLASSIFIER_SCRIPT
)
assert SPEC is not None and SPEC.loader is not None
MODULE = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = MODULE
SPEC.loader.exec_module(MODULE)

SEAL_SCRIPT = Path(__file__).parents[1] / "seal_run.py"
SEAL_SPEC = importlib.util.spec_from_file_location("seal_run_tiers_002", SEAL_SCRIPT)
assert SEAL_SPEC is not None and SEAL_SPEC.loader is not None
SEAL = importlib.util.module_from_spec(SEAL_SPEC)
sys.modules[SEAL_SPEC.name] = SEAL
SEAL_SPEC.loader.exec_module(SEAL)


def jobs_for(name: str) -> dict[str, bool]:
    return MODULE.selected_jobs(name)


class NewCombinationTierTests(unittest.TestCase):
    def test_keyboard_ui_with_keyboardcore(self) -> None:
        result = MODULE.classify_paths(
            [
                "Keyboard/Controllers/KeyboardViewController.swift",
                "Packages/KeyboardCore/Sources/KeyboardCore/Typing/Composer.swift",
            ]
        )
        self.assertEqual(result.name, "keyboard_ui_keyboardcore")
        self.assertFalse(result.requires_full)
        self.assertEqual(
            jobs_for(result.name),
            {
                "format": True,
                "keyboardcore": True,
                "rimebridge": False,
                "app_keyboard": True,
                "keychain": False,
                "build_release": True,
            },
        )

    def test_app_with_keyboardcore(self) -> None:
        result = MODULE.classify_paths(
            [
                "Universe Keyboard/App/KeyboardSettings.swift",
                "Packages/KeyboardCore/Tests/KeyboardCoreTests/ComposerTests.swift",
            ]
        )
        self.assertEqual(result.name, "app_keyboardcore")
        self.assertFalse(result.requires_full)
        # The app tests must compile Core through the app target; Core's own
        # tests still run for the package change.
        self.assertEqual(
            jobs_for(result.name),
            {
                "format": True,
                "keyboardcore": True,
                "rimebridge": False,
                "app_keyboard": True,
                "keychain": False,
                "build_release": True,
            },
        )

    def test_keyboard_ui_with_rimebridge(self) -> None:
        result = MODULE.classify_paths(
            [
                "Keyboard/Controllers/KeyboardViewController.swift",
                "Packages/RimeBridge/Sources/RimeBridge/RimeEngine.swift",
            ]
        )
        self.assertEqual(result.name, "keyboard_ui_rimebridge")
        self.assertFalse(result.requires_full)
        # The keyboard extension links RimeBridge, so the app/keyboard contract
        # tests and the release build must cover the packaged engine.
        self.assertEqual(
            jobs_for(result.name),
            {
                "format": True,
                "keyboardcore": False,
                "rimebridge": True,
                "app_keyboard": True,
                "keychain": False,
                "build_release": True,
            },
        )


class LocalizationTierTests(unittest.TestCase):
    def test_localization_catalogs_only(self) -> None:
        result = MODULE.classify_paths(
            [
                "Universe Keyboard/Localizable.xcstrings",
                "Keyboard/Localizable.xcstrings",
            ]
        )
        self.assertEqual(result.name, "localization_only")
        self.assertFalse(result.requires_full)
        # format-swift carries the macOS canonical/ICU-order xcstrings check;
        # build-release compiles the catalog the way Xcode does. No app logic
        # changed, so the ~14 minute app test suite is not selected.
        self.assertEqual(
            jobs_for(result.name),
            {
                "format": True,
                "keyboardcore": False,
                "rimebridge": False,
                "app_keyboard": False,
                "keychain": False,
                "build_release": True,
            },
        )

    def test_localization_with_app_code_keeps_app_tests(self) -> None:
        result = MODULE.classify_paths(
            [
                "Universe Keyboard/Localizable.xcstrings",
                "Universe Keyboard/App/SettingsView.swift",
            ]
        )
        self.assertEqual(result.name, "app_only")
        self.assertFalse(result.requires_full)
        self.assertTrue(jobs_for(result.name)["app_keyboard"])

    def test_localization_with_keyboard_code_keeps_keyboard_tests(self) -> None:
        result = MODULE.classify_paths(
            [
                "Keyboard/Localizable.xcstrings",
                "Keyboard/Controllers/KeyboardViewController.swift",
            ]
        )
        self.assertEqual(result.name, "keyboard_ui_only")
        self.assertTrue(jobs_for(result.name)["app_keyboard"])

    def test_localization_with_other_app_resources_keeps_app_tests(self) -> None:
        # Only the two checked-in catalogs get the string-only tier. Any other
        # resource path keeps its owning module's family, so the app tests run.
        result = MODULE.classify_paths(
            [
                "Universe Keyboard/Localizable.xcstrings",
                "Universe Keyboard/Resources/Extra.strings",
            ]
        )
        self.assertEqual(result.name, "app_only")
        self.assertFalse(result.requires_full)
        self.assertTrue(jobs_for(result.name)["app_keyboard"])


class NewTierFailClosedTests(unittest.TestCase):
    def test_unknown_path_in_each_new_combination_is_full(self) -> None:
        combinations = [
            ["Keyboard/A.swift", "Packages/KeyboardCore/Sources/X/A.swift"],
            ["Universe Keyboard/A.swift", "Packages/KeyboardCore/Sources/X/A.swift"],
            ["Keyboard/A.swift", "Packages/RimeBridge/Sources/X/A.swift"],
            ["Universe Keyboard/Localizable.xcstrings"],
        ]
        for paths in combinations:
            with self.subTest(paths=paths):
                result = MODULE.classify_paths(paths + ["new-build-input.dat"])
                self.assertEqual(result.name, "full")
                self.assertTrue(result.requires_full)

    def test_pbxproj_in_each_new_combination_is_full(self) -> None:
        combinations = [
            ["Keyboard/A.swift", "Packages/KeyboardCore/Sources/X/A.swift"],
            ["Universe Keyboard/A.swift", "Packages/KeyboardCore/Sources/X/A.swift"],
            ["Keyboard/A.swift", "Packages/RimeBridge/Sources/X/A.swift"],
            ["Universe Keyboard/Localizable.xcstrings"],
        ]
        for paths in combinations:
            with self.subTest(paths=paths):
                result = MODULE.classify_paths(
                    paths + ["Universe Keyboard.xcodeproj/project.pbxproj"]
                )
                self.assertEqual(result.name, "full")
                self.assertTrue(result.requires_full)

    def test_sync_path_in_ui_and_core_combinations_is_full(self) -> None:
        # No new combination gets a lighter sync tier. A sync/keychain path
        # must keep the signed Keychain integration job, so it fails closed.
        cases = [
            [
                "Keyboard/Controllers/SyncBridge.swift",
                "Packages/KeyboardCore/Sources/X/A.swift",
            ],
            [
                "Universe Keyboard/App/SyncStore.swift",
                "Packages/KeyboardCore/Sources/X/A.swift",
            ],
            [
                "Keyboard/Controllers/SyncBridge.swift",
                "Packages/RimeBridge/Sources/X/A.swift",
            ],
        ]
        for paths in cases:
            with self.subTest(paths=paths):
                result = MODULE.classify_paths(paths)
                self.assertEqual(result.name, "full")
                self.assertTrue(result.requires_full)

    def test_ci_tooling_alone_still_fails_closed(self) -> None:
        result = MODULE.classify_paths(["scripts/ci/classify_changes.py"])
        self.assertEqual(result.name, "full")
        self.assertTrue(result.requires_full)

    def test_localization_family_only_matches_exact_catalogs(self) -> None:
        self.assertEqual(
            MODULE._family("Universe Keyboard/Localizable.xcstrings"), "localization"
        )
        self.assertEqual(
            MODULE._family("Keyboard/Localizable.xcstrings"), "localization"
        )
        self.assertEqual(MODULE._family("Keyboard/Localizable.OLD.xcstrings"), "keyboard_ui")
        self.assertEqual(
            MODULE._family("Universe Keyboard/Nested/Localizable.xcstrings"), "app"
        )


class MatrixInvariantTests(unittest.TestCase):
    def test_every_matrix_row_matches_the_job_key_count(self) -> None:
        for name, row in MODULE.JOB_MATRIX.items():
            with self.subTest(tier=name):
                self.assertEqual(len(row), len(MODULE.JOB_KEYS))

    def test_new_tiers_select_no_fewer_jobs_than_their_areas_need(self) -> None:
        expected = {
            "keyboard_ui_keyboardcore": {"format", "keyboardcore", "app_keyboard", "build_release"},
            "app_keyboardcore": {"format", "keyboardcore", "app_keyboard", "build_release"},
            "keyboard_ui_rimebridge": {"format", "rimebridge", "app_keyboard", "build_release"},
            "localization_only": {"format", "build_release"},
        }
        for tier, required in expected.items():
            with self.subTest(tier=tier):
                selected = {key for key, value in jobs_for(tier).items() if value}
                self.assertEqual(selected, required)


class SealNotWeakenedTests(unittest.TestCase):
    def test_seal_requires_every_heavy_job_for_every_tier(self) -> None:
        # The matrix may narrow an ordinary run, but a seal must keep the full
        # job set: all heavy jobs plus the always-run jobs.
        everything = set(SEAL.REQUIRED_JOB_NAMES)
        self.assertTrue(set(SEAL.HEAVY_JOB_NAMES).issubset(everything))
        self.assertEqual(
            set(SEAL.HEAVY_JOB_NAMES), set(MODULE.JOB_NAMES[key] for key in MODULE.JOB_KEYS)
        )
        for tier in MODULE.JOB_MATRIX:
            with self.subTest(tier=tier):
                selected = {name for name, run in jobs_for(tier).items() if run}
                self.assertLessEqual(
                    selected, set(MODULE.JOB_KEYS),
                    "a tier may only choose among known heavy jobs",
                )

    def test_seal_plan_rows_always_run(self) -> None:
        rows = SEAL.plan_rows({"localization": ["format-swift", "build-release"]})
        self.assertTrue(rows)
        self.assertTrue(all(row.will_run for row in rows))
        covered = {row.job for row in rows}
        self.assertEqual(covered, set(SEAL.REQUIRED_JOB_NAMES))

    def test_unknown_classification_raises(self) -> None:
        with self.assertRaises(ValueError):
            MODULE.selected_jobs("not_a_tier")


if __name__ == "__main__":
    unittest.main()
