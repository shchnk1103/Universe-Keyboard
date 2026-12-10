#!/usr/bin/env python3
"""Check that .xcstrings files match Xcode's canonical JSON layout.

Xcode 27.2 writes string catalogs in one exact layout: 2-space indent,
``"key" : value`` separators, empty containers rendered as ``{`` newline
newline ``}``, no trailing newline. This checker re-serializes the parsed
JSON in that exact layout (key order preserved from the file) and fails on
any byte difference, so hand-edited files fail closed.

Key ORDER (ICU collation) is deliberately NOT verified here — pure Python
cannot reproduce it. The Swift checker scripts/ci/check_xcstrings_canonical.swift
covers the full byte-level contract incl. key order on macOS (wired into the
format-swift CI job).

Usage: check_xcstrings_json.py <file.xcstrings> [...]

REL-108-B1-BUMP-001. Rule: .xcstrings files are only ever rewritten by Xcode
or export commands (docs/kos/xcstrings-format.md); hand edits must go
through Xcode so the layout stays canonical.
"""

from __future__ import annotations

import json
import sys
from pathlib import Path

REQUIRED_TOP_KEYS = ("sourceLanguage", "strings", "version")
ALLOWED_ENTRY_KEYS = frozenset(
    {"localizations", "comment", "extractionState", "shouldTranslate"}
)


def _canon(obj: object, indent: int) -> str:
    """Render JSON exactly like Foundation prettyPrinted (key order as given).

    Foundation renders empty containers as ``{\n\n<indent>}`` and never adds
    a trailing newline; separators are ``"key" : value`` with 2-space steps.
    """
    pad = "  " * indent
    if isinstance(obj, dict):
        if not obj:
            return "{\n\n" + pad + "}"
        lines = [
            pad + "  " + json.dumps(k, ensure_ascii=False) + " : " + _canon(v, indent + 1)
            for k, v in obj.items()
        ]
        return "{\n" + ",\n".join(lines) + "\n" + pad + "}"
    if isinstance(obj, list):
        if not obj:
            return "[\n\n" + pad + "]"
        lines = [pad + "  " + _canon(v, indent + 1) for v in obj]
        return "[\n" + ",\n".join(lines) + "\n" + pad + "]"
    return json.dumps(obj, ensure_ascii=False)


def _check_entry(key: str, entry: object, problems: list[str]) -> None:
    if not isinstance(key, str) or key == "":
        problems.append(f"empty or non-string catalog key: {key!r}")
        return
    if not isinstance(entry, dict):
        problems.append(f"{key!r}: entry is not an object")
        return
    unknown = set(entry) - ALLOWED_ENTRY_KEYS
    if unknown:
        problems.append(f"{key!r}: unknown entry fields {sorted(unknown)}")
    locs = entry.get("localizations", {})
    if not isinstance(locs, dict):
        problems.append(f"{key!r}: localizations is not an object")
        return
    for lang, loc in locs.items():
        if not isinstance(loc, dict):
            problems.append(f"{key!r}/{lang}: localization is not an object")
            continue
        if "stringUnit" in loc:
            unit = loc["stringUnit"]
            if not isinstance(unit, dict) or not isinstance(unit.get("value"), str):
                problems.append(f"{key!r}/{lang}: stringUnit needs a string value")


def check_file(path: Path) -> list[str]:
    problems: list[str] = []
    try:
        raw = path.read_bytes()
    except OSError as error:
        return [f"{path}: unreadable ({error})"]
    try:
        obj = json.loads(raw.decode("utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError) as error:
        return [f"{path}: invalid JSON ({error})"]

    if not isinstance(obj, dict):
        return [f"{path}: top level is not an object"]
    missing = [k for k in REQUIRED_TOP_KEYS if k not in obj]
    if missing:
        problems.append(f"{path}: missing top-level keys {missing}")
    if not isinstance(obj.get("strings"), dict):
        problems.append(f"{path}: 'strings' is not an object")
    for key, entry in obj.get("strings", {}).items() if isinstance(obj.get("strings"), dict) else []:
        _check_entry(key, entry, problems)

    # Byte-level format check: canonical rendering with the file's own key
    # order must reproduce the file exactly. Any hand-formatting difference
    # (``"key": value``, trailing newline, different indent, ...) fails here.
    if not problems:
        canonical = _canon(obj, 0)
        if canonical.encode("utf-8") != raw:
            problems.append(f"{path}: not in Xcode canonical JSON layout")

    return problems


def main() -> None:
    if len(sys.argv) < 2:
        print("usage: check_xcstrings_json.py <file.xcstrings> [...]", file=sys.stderr)
        raise SystemExit(2)
    if len(sys.argv) == 2 and sys.argv[1].rstrip("/").endswith(".xcstrings") is False:
        # A directory means "every tracked catalog under it".
        root = Path(sys.argv[1])
        if root.is_dir():
            targets = sorted(root.glob("**/*.xcstrings"))
        else:
            print(f"not an .xcstrings file: {sys.argv[1]}", file=sys.stderr)
            raise SystemExit(2)
    else:
        targets = [Path(a) for a in sys.argv[1:]]

    failures: list[str] = []
    for target in targets:
        failures.extend(check_file(target))
    if failures:
        print("\n".join(failures), file=sys.stderr)
        print(f"FAIL xcstrings-json files={len(targets)} problems={len(failures)}", file=sys.stderr)
        raise SystemExit(1)
    print(f"PASS xcstrings-json files={len(targets)}")


if __name__ == "__main__":
    main()
