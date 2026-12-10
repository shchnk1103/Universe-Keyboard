#!/usr/bin/env python3
"""Classify a Git diff into the documentation-only or full CI tier."""

from __future__ import annotations

import argparse
import json
import subprocess
import sys
from dataclasses import dataclass
from pathlib import PurePosixPath


@dataclass(frozen=True)
class Classification:
    name: str
    requires_full: bool
    changed_paths: tuple[str, ...]
    full_required_paths: tuple[str, ...]
    reason: str


def is_lightweight_path(raw_path: str) -> bool:
    """Return true only for the intentionally small documentation allowlist."""

    path = PurePosixPath(raw_path)
    if path.is_absolute() or ".." in path.parts or not path.parts:
        return False

    if path.parts[0] in {"docs", ".kos"}:
        return True

    # scripts/kos/<file> only. The directory entry itself and lookalikes
    # such as scripts/kosx stay on the full path.
    if len(path.parts) >= 3 and path.parts[0] == "scripts" and path.parts[1] == "kos":
        return True

    # Root-level Markdown is documentation. Markdown nested under source or
    # tooling directories stays full-path so new locations fail closed.
    return len(path.parts) == 1 and path.suffix.lower() == ".md"


def is_kos_tools_path(raw_path: str) -> bool:
    path = PurePosixPath(raw_path)
    return len(path.parts) >= 3 and path.parts[0] == "scripts" and path.parts[1] == "kos"


# Localization catalogs are pure string resources. Only the two checked-in
# catalogs are covered; any other resource path keeps its owning module's
# family, so unknown resource locations still require the full gate.
_LOCALIZATION_PATHS = frozenset(
    {
        "Universe Keyboard/Localizable.xcstrings",
        "Keyboard/Localizable.xcstrings",
    }
)

# Family tokens identify the single code area a path belongs to. A diff whose
# paths all fall inside one known combination of families can skip the
# heavyweight jobs and run only the package-level checks it actually touches.
_CONTROLLED_TIERS = {
    frozenset({"keyboard_ui"}): "keyboard_ui_only",
    frozenset({"rimebridge"}): "rimebridge_only",
    frozenset({"app"}): "app_only",
    frozenset({"keyboardcore"}): "keyboardcore_only",
    frozenset({"keyboardcore", "rimebridge"}): "keyboardcore_rimebridge",
    # The keyboard UI and the app both link KeyboardCore. A combined change
    # must keep Core's own tests plus the app/keyboard contract tests and the
    # release build that packages Core into both targets.
    frozenset({"keyboard_ui", "keyboardcore"}): "keyboard_ui_keyboardcore",
    frozenset({"app", "keyboardcore"}): "app_keyboardcore",
    # The keyboard extension links RimeBridge; keep RimeBridge's tests and the
    # app/keyboard contract tests.
    frozenset({"keyboard_ui", "rimebridge"}): "keyboard_ui_rimebridge",
    # String catalogs only: canonical-layout check plus a release compile.
    frozenset({"localization"}): "localization_only",
    # A catalog next to code of its owning target keeps that target's tests.
    frozenset({"localization", "app"}): "app_only",
    frozenset({"localization", "keyboard_ui"}): "keyboard_ui_only",
    # scripts/ci tooling may ride along with a package-only change without
    # forcing the full gate; on its own it still falls through to fail closed.
    frozenset({"keyboardcore", "ci_tooling"}): "keyboardcore_only",
    frozenset({"rimebridge", "ci_tooling"}): "rimebridge_only",
    frozenset({"keyboardcore", "rimebridge", "ci_tooling"}): "keyboardcore_rimebridge",
}

# Sync/Keychain changes need the signed integration job. Only the areas that
# have a lighter sync tier may stay off the full gate; everything else fails
# closed when a sync/keychain path shows up.
_SYNC_TIERS = {
    "rimebridge_only": "rimebridge_sync_only",
    "app_only": "app_sync_only",
}

# The tier matrix is shared with scripts/ci/seal_run.py, which refuses a seal
# when a changed module's job would not run. Keep this as the single source of
# truth for what each tier selects.
JOB_KEYS = (
    "format",
    "keyboardcore",
    "rimebridge",
    "app_keyboard",
    "keychain",
    "build_release",
)

JOB_NAMES = {
    "format": "format-swift",
    "keyboardcore": "test-keyboardcore",
    "rimebridge": "test-rimebridge",
    "app_keyboard": "test-app-keyboard",
    "keychain": "test-rime-sync-keychain",
    "build_release": "build-release",
}

JOB_MATRIX = {
    "full": (1, 1, 1, 1, 1, 1),
    "docs_only": (0, 0, 0, 0, 0, 0),
    "kos_tools_only": (0, 0, 0, 0, 0, 0),
    "keyboard_ui_only": (1, 0, 0, 1, 0, 1),
    "rimebridge_only": (1, 0, 1, 1, 0, 1),
    "rimebridge_sync_only": (1, 0, 1, 1, 1, 1),
    "app_only": (1, 0, 0, 1, 0, 1),
    "app_sync_only": (1, 0, 0, 1, 1, 1),
    # Package-only tiers that skip the heavy app/keychain/release jobs.
    "keyboardcore_only": (1, 1, 0, 0, 0, 0),
    "keyboardcore_rimebridge": (1, 1, 1, 0, 0, 0),
    # Mixed UI/Core and UI/RimeBridge changes: Core or RimeBridge tests, the
    # app/keyboard contract tests and the release build, but no Keychain job.
    "keyboard_ui_keyboardcore": (1, 1, 0, 1, 0, 1),
    "app_keyboardcore": (1, 1, 0, 1, 0, 1),
    "keyboard_ui_rimebridge": (1, 0, 1, 1, 0, 1),
    # String-only changes: canonical .xcstrings check lives in format-swift;
    # build-release compiles the catalog. No app logic changed.
    "localization_only": (1, 0, 0, 0, 0, 1),
}


def selected_jobs(classification_name: str) -> dict[str, bool]:
    """Map a classification tier to whether each heavy job is selected."""

    try:
        row = JOB_MATRIX[classification_name]
    except KeyError as error:
        raise ValueError(f"unknown classification: {classification_name}") from error
    return {key: bool(value) for key, value in zip(JOB_KEYS, row)}


def _family(raw_path: str) -> str:
    """Return the code family a single path belongs to, or a fail-closed token."""

    path = PurePosixPath(raw_path)
    if (
        path.is_absolute()
        or ".." in path.parts
        or path.suffix.lower() == ".pbxproj"
        or not path.parts
    ):
        return "full"
    # Exact catalog paths only; validate before normalizing so lookalikes such
    # as "Localizable.OLD.xcstrings" stay with their owning module.
    if path.as_posix() in _LOCALIZATION_PATHS:
        return "localization"
    if path.parts[0] in {
        "Keyboard",
        "KeyboardTests",
        "KeyboardExtensionTests",
        "KeyboardLayoutIntegrationTests",
    } and len(path.parts) > 1:
        return "keyboard_ui"
    if len(path.parts) > 2 and path.parts[:2] == ("Packages", "RimeBridge"):
        return "rimebridge"
    # Only KeyboardCore sources and tests are package-local. Its manifest and
    # loose files stay on the unknown path so they still require the full gate.
    if (
        len(path.parts) > 3
        and path.parts[:2] == ("Packages", "KeyboardCore")
        and path.parts[2] in {"Sources", "Tests"}
    ):
        return "keyboardcore"
    if path.parts[0] in {"Universe Keyboard", "UniverseKeyboardTests"} and len(path.parts) > 1:
        return "app"
    if len(path.parts) >= 2 and path.parts[:2] == ("scripts", "ci"):
        return "ci_tooling"
    return "other"


def classify_paths(paths: list[str]) -> Classification:
    normalized = tuple(sorted(set(paths)))
    if not normalized:
        return Classification(
            name="full",
            requires_full=True,
            changed_paths=(),
            full_required_paths=(),
            reason="empty_diff_fails_closed",
        )

    # A controlled tier applies only when every path stays inside one known
    # combination of families and none of them is fail-closed ("full").
    family_set = frozenset(_family(raw) for raw in normalized)
    if "full" not in family_set:
        tier = _CONTROLLED_TIERS.get(family_set)
        if tier is not None:
            if any(
                "sync" in path.lower() or "keychain" in path.lower()
                for path in normalized
            ):
                tier = _SYNC_TIERS.get(tier)
            if tier is not None:
                return Classification(
                    tier, False, normalized, (), "controlled_code_tier"
                )

    full_required = tuple(path for path in normalized if not is_lightweight_path(path))
    if full_required:
        return Classification(
            name="full",
            requires_full=True,
            changed_paths=normalized,
            full_required_paths=full_required,
            reason="sensitive_or_unknown_path",
        )

    if any(is_kos_tools_path(path) for path in normalized):
        return Classification(
            name="kos_tools_only",
            requires_full=False,
            changed_paths=normalized,
            full_required_paths=(),
            reason="all_paths_in_lightweight_allowlist",
        )

    return Classification(
        name="docs_only",
        requires_full=False,
        changed_paths=normalized,
        full_required_paths=(),
        reason="all_paths_in_lightweight_allowlist",
    )


# Tags created by a passing seal. A forced-full run reads no diff, so the
# downstream jobs that still need a range (format-swift, lightweight checks)
# compare against the previous seal tag; before the first seal, the root commit.
SEAL_TAG_GLOB = "seal-*"


def require_commit(reference: str, cwd: str | None = None) -> None:
    if not reference:
        raise ValueError("comparison reference is empty")
    result = subprocess.run(
        ["git", "cat-file", "-e", f"{reference}^{{commit}}"],
        cwd=cwd,
        check=False,
        capture_output=True,
        text=True,
    )
    if result.returncode != 0:
        raise ValueError(f"comparison reference is not a commit: {reference}")


def changed_paths(base: str, head: str) -> list[str]:
    require_commit(base)
    require_commit(head)
    result = subprocess.run(
        [
            "git",
            "diff",
            "--name-only",
            "--no-renames",
            "--diff-filter=ACDMRTUXB",
            "-z",
            base,
            head,
        ],
        check=True,
        capture_output=True,
    )
    return [item.decode("utf-8", errors="surrogateescape") for item in result.stdout.split(b"\0") if item]


def downstream_base(head: str, explicit: str | None, cwd: str | None = None) -> str:
    """Return the commit the downstream diff jobs should compare against.

    A forced-full run does not select jobs from a diff, but `format-swift` and
    the lightweight checks still need a range. An explicit base wins (it only
    narrows that range, never the job set); otherwise the nearest previous seal
    tag, and before the first seal the root commit.
    """

    require_commit(head, cwd)
    if explicit:
        require_commit(explicit, cwd)
        return explicit

    described = subprocess.run(
        ["git", "describe", "--tags", "--abbrev=0", "--match", SEAL_TAG_GLOB, head],
        cwd=cwd,
        check=False,
        capture_output=True,
        text=True,
    )
    candidate = described.stdout.strip()
    if described.returncode == 0 and candidate:
        # `git describe` prints the tag name; the seal record wants the commit.
        require_commit(candidate, cwd)
        return subprocess.run(
            ["git", "rev-parse", f"{candidate}^{{commit}}"],
            cwd=cwd,
            check=True,
            capture_output=True,
            text=True,
        ).stdout.strip()

    roots = subprocess.run(
        ["git", "rev-list", "--max-parents=0", head],
        cwd=cwd,
        check=True,
        capture_output=True,
        text=True,
    ).stdout.split()
    if not roots:
        raise ValueError(f"no root commit found for {head}")
    return roots[0]


def append_github_output(path: str, values: dict[str, str]) -> None:
    with open(path, "a", encoding="utf-8") as output:
        for key, value in values.items():
            output.write(f"{key}={value}\n")


def append_summary(path: str, result: Classification) -> None:
    with open(path, "a", encoding="utf-8") as summary:
        summary.write("## CI change classification\n\n")
        summary.write(f"- Classification: `{result.name}`\n")
        summary.write(f"- Requires full Swift gate: `{str(result.requires_full).lower()}`\n")
        summary.write(f"- Reason: `{result.reason}`\n")
        if result.reason == "force_full_requested":
            summary.write("- Changed paths: `not read (force_full)`\n")
        else:
            summary.write(f"- Changed paths: `{len(result.changed_paths)}`\n")
        if result.full_required_paths:
            summary.write("- Full-gate paths:\n")
            for changed_path in result.full_required_paths:
                summary.write(f"  - `{json.dumps(changed_path, ensure_ascii=True)[1:-1]}`\n")


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--base")
    parser.add_argument("--head", required=True)
    parser.add_argument("--github-output")
    parser.add_argument("--summary")
    parser.add_argument(
        "--force-full",
        action="store_true",
        help="Seal run: select every job without reading a diff; --base becomes optional",
    )
    args = parser.parse_args(argv)

    if args.force_full:
        # Explicit intent beats a hand-typed base: the job set is full by
        # construction, and the diff is never read.
        try:
            base = downstream_base(args.head, args.base)
        except (ValueError, subprocess.CalledProcessError) as error:
            print(f"FAIL closed: unable to resolve diff base: {error}", file=sys.stderr)
            return 2
        result = Classification(
            name="full",
            requires_full=True,
            changed_paths=(),
            full_required_paths=(),
            reason="force_full_requested",
        )
    else:
        if not args.base:
            print("FAIL closed: --base is required unless --force-full is set", file=sys.stderr)
            return 2
        try:
            result = classify_paths(changed_paths(args.base, args.head))
        except (ValueError, subprocess.CalledProcessError) as error:
            print(f"FAIL closed: unable to classify change: {error}", file=sys.stderr)
            return 2
        base = args.base

    payload = {
        "classification": result.name,
        "requires_full": str(result.requires_full).lower(),
        "reason": result.reason,
        "changed_count": str(len(result.changed_paths)),
        "base_sha": base,
        "head_sha": args.head,
    }
    payload.update(
        {f"run_{job}": str(value).lower() for job, value in selected_jobs(result.name).items()}
    )
    print(json.dumps({**payload, "full_required_paths": result.full_required_paths}, ensure_ascii=False))
    if args.github_output:
        append_github_output(args.github_output, payload)
    if args.summary:
        append_summary(args.summary, result)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
