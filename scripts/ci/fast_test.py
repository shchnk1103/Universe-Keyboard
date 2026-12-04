#!/usr/bin/env python3
"""Run scoped local tests with two isolated, locked Xcode cache slots."""

import argparse
import fcntl
import json
import os
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]


def core_only(paths):
    return bool(paths) and all(p.startswith("Packages/KeyboardCore/") for p in paths)


def suites_executed(result, selectors):
    found = set()

    def visit(node, bundle=None, suite=None):
        kind, name = node.get("nodeType"), node.get("name", "")
        if kind in ("Unit test bundle", "UI test bundle"):
            bundle = name
        elif kind == "Test Suite" and bundle:
            suite = name
        elif kind == "Test Case" and bundle and suite and node.get("result") not in (None, "Skipped"):
            found.add((bundle, suite, name.split("(")[0]))
        for child in node.get("children", []):
            visit(child, bundle, suite)

    for node in result.get("testNodes", []):
        visit(node)
    for selector in selectors:
        parts = selector.split("/")
        if len(parts) not in (2, 3) or not all(parts):
            return False
        if not any(bundle == parts[0] and suite == parts[1] and
                   (len(parts) == 2 or method == parts[2].split("(")[0])
                   for bundle, suite, method in found):
            return False
    return True


def run(command):
    print("+", " ".join(command), flush=True)
    subprocess.run(command, cwd=ROOT, check=True)


def check_xcode_capacity():
    processes = subprocess.run(["pgrep", "-x", "xcodebuild"], capture_output=True, text=True)
    if processes.returncode not in (0, 1):
        raise RuntimeError("pgrep failed")
    if len(processes.stdout.splitlines()) >= 2:
        raise RuntimeError("two xcodebuild processes already running")


def changed_paths(base):
    tracked = subprocess.check_output(
        ["git", "diff", "--no-renames", "--name-only", "-z", base, "--"], cwd=ROOT)
    untracked = subprocess.check_output(
        ["git", "ls-files", "--others", "--exclude-standard", "-z"], cwd=ROOT)
    return [os.fsdecode(p) for p in (tracked + untracked).split(b"\0") if p]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base", required=True, help="base commit for change routing")
    parser.add_argument("--core", action="store_true", help="explicitly run KeyboardCore tests")
    parser.add_argument("--scheme", default="Universe Keyboard")
    parser.add_argument("--destination", default="platform=iOS Simulator,name=iPhone 17 Pro")
    parser.add_argument("--only-testing", action="append", default=[], metavar="TARGET/CLASS[/METHOD]")
    parser.add_argument("--result-bundle", type=Path, help="new xcresult path, required for Xcode tests")
    args = parser.parse_args()
    cache = Path(os.environ.get("KOS_FAST_CACHE", str(Path(os.environ.get("KOS_HOME", Path.home() / ".kos-work")) / "Universe-Keyboard" / "_cache")))
    cache.mkdir(parents=True, exist_ok=True)
    if (args.core or core_only(changed_paths(args.base))) and not args.only_testing:
        with (cache / "core.lock").open("a+") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            run(["swift", "test", "--package-path", "Packages/KeyboardCore", "--scratch-path", str(cache / "KeyboardCore"), "-Xswiftc", "-strict-concurrency=complete", "-Xswiftc", "-warnings-as-errors"])
        return
    if args.core:
        parser.error("--core cannot be combined with --only-testing")
    if not args.only_testing or args.result_bundle is None:
        parser.error("Xcode tests require --only-testing and --result-bundle")
    for selector in args.only_testing:
        if len(selector.split("/")) not in (2, 3) or not all(selector.split("/")):
            parser.error("selectors must be TARGET/CLASS[/METHOD]")
    if args.result_bundle.exists():
        parser.error("result bundle already exists")
    locks = cache / "locks"
    locks.mkdir(exist_ok=True)
    for index in range(2):
        with (locks / ("xcode-%d.lock" % index)).open("a+") as lock:
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                continue
            check_xcode_capacity()
            slot = cache / ("slot-%d" % index)
            command = ["xcodebuild", "-project", "Universe Keyboard.xcodeproj", "-scheme", args.scheme,
                       "-configuration", "Debug", "-destination", args.destination,
                       "-clonedSourcePackagesDirPath", str(slot / "SourcePackages"),
                       "-derivedDataPath", str(slot / "DerivedData"), "SWIFT_VERSION=6.0",
                       "SWIFT_STRICT_CONCURRENCY=complete", "SWIFT_SUPPRESS_WARNINGS=NO",
                       "SWIFT_TREAT_WARNINGS_AS_ERRORS=YES", "CODE_SIGNING_ALLOWED=NO"]
            selectors = ["-only-testing:" + item for item in args.only_testing]
            run(command + selectors + ["build-for-testing"])
            check_xcode_capacity()
            run(command + selectors + ["-resultBundlePath", str(args.result_bundle.resolve()), "test-without-building"])
            result = subprocess.check_output(["xcrun", "xcresulttool", "get", "test-results", "tests", "--path", str(args.result_bundle.resolve()), "--format", "json"], cwd=ROOT)
            if not suites_executed(json.loads(result), args.only_testing):
                raise RuntimeError("a requested suite executed zero tests or result data was incomplete")
            return
    raise RuntimeError("both Xcode cache slots are occupied")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, RuntimeError, subprocess.CalledProcessError) as exc:
        print("fast test failed:", exc, file=sys.stderr)
        sys.exit(1)
