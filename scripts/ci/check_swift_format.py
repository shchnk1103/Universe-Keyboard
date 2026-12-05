#!/usr/bin/env python3
"""KOS-SWIFTFORMAT-LINT-LOG-001: per-file swift-format lint with evidence.

A single `swift-format lint` over a file list prints nothing when it passes,
so a green gate and a gate that never ran look identical in the logs.  This
checker resolves the toolchain binary explicitly, lints every changed Swift
file one at a time, and always prints a non-empty `PASS:`/`FAIL:` line per
file plus a total.

Resolution order (first existing path wins):
  1. `--swift-format PATH`
  2. `SWIFT_FORMAT` environment variable
  3. `shutil.which("swift-format")`
  4. `xcrun --find swift-format`
  5. the Xcode.app toolchain default location

Exit codes: 0 all files formatted; 1 at least one file failed; 2 the tool or
the changed-file list could not be resolved.
"""
from __future__ import annotations

import argparse
import os
import shutil
import subprocess
import sys
from pathlib import Path

DEFAULT_CONFIGURATION = ".swift-format"
XCODE_FALLBACK = (
    "/Applications/Xcode.app/Contents/Developer/Toolchains/"
    "XcodeDefault.xctoolchain/usr/bin/swift-format"
)


def resolve_swift_format(explicit: str | None = None) -> str | None:
    """Return the first usable swift-format path, or None when unavailable."""
    # An explicitly requested binary that does not exist fails closed instead
    # of silently falling back to a different toolchain.
    if explicit:
        return explicit if Path(explicit).is_file() else None
    env_tool = os.environ.get("SWIFT_FORMAT")
    if env_tool:
        return env_tool if Path(env_tool).is_file() else None
    found = shutil.which("swift-format")
    if found:
        return found
    try:
        located = subprocess.run(
            ["xcrun", "--find", "swift-format"],
            capture_output=True, text=True, check=False,
        )
    except OSError:
        located = None
    if located is not None and located.returncode == 0 and located.stdout.strip():
        return located.stdout.strip()
    if Path(XCODE_FALLBACK).is_file():
        return XCODE_FALLBACK
    return None


def changed_swift_files(base: str, head: str, repo: Path) -> list[str]:
    """Names of added/modified Swift files between two revisions, sorted."""
    proc = subprocess.run(
        ["git", "diff", "--name-only", "--diff-filter=ACMRT", base, head, "--", "*.swift"],
        cwd=repo, capture_output=True, text=True, check=False,
    )
    if proc.returncode != 0:
        raise RuntimeError(proc.stderr.strip() or "git diff failed")
    return sorted({line.strip() for line in proc.stdout.splitlines() if line.strip()})


def _run_tool(tool: str, verb: str, configuration: str, path: str) -> subprocess.CompletedProcess:
    """Run one file through `format --in-place` or `lint --strict`."""
    if verb == "format":
        # `swift-format format` has no --strict flag.
        command = [tool, "format", "--in-place", "--configuration", configuration, path]
    else:
        command = [tool, "lint", "--strict", "--configuration", configuration, path]
    return subprocess.run(command, capture_output=True, text=True, check=False)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base", default="origin/main")
    parser.add_argument("--head", default="HEAD")
    parser.add_argument("--fix", action="store_true",
                        help="run `format --in-place` before linting")
    parser.add_argument("--configuration", default=DEFAULT_CONFIGURATION)
    parser.add_argument("--swift-format", dest="tool", default=None,
                        help="explicit swift-format binary")
    parser.add_argument("--repo", default=".", help="repository root")
    args = parser.parse_args(argv)

    repo = Path(args.repo).resolve()
    tool = resolve_swift_format(args.tool)
    if tool is None:
        print("FAIL: swift-format not found (PATH, xcrun, Xcode toolchain)",
              file=sys.stderr)
        return 2
    try:
        files = changed_swift_files(args.base, args.head, repo)
    except RuntimeError as exc:
        print(f"FAIL: could not list changed Swift files: {exc}", file=sys.stderr)
        return 2

    if not files:
        print("PASS: 0 changed Swift files")
        return 0

    failures = 0
    for name in files:
        if args.fix:
            formatted = _run_tool(tool, "format", args.configuration, name)
            if formatted.returncode != 0:
                failures += 1
                print(f"FAIL: {name}")
                print(_indent(formatted.stdout + formatted.stderr))
                continue
        linted = _run_tool(tool, "lint", args.configuration, name)
        if linted.returncode == 0:
            print(f"PASS: {name}")
        else:
            failures += 1
            print(f"FAIL: {name}")
            print(_indent(linted.stdout + linted.stderr))

    if failures:
        print(f"FAIL: {failures} of {len(files)} changed Swift files failed lint")
        return 1
    print(f"PASS: {len(files)} changed Swift files")
    return 0


def _indent(text: str) -> str:
    body = text.rstrip()
    return "\n".join("    " + line for line in body.splitlines()) if body else "    (no output)"


if __name__ == "__main__":
    raise SystemExit(main())
