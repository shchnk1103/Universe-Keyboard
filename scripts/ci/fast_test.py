#!/usr/bin/env python3
"""Run scoped local tests with two isolated, locked Xcode cache slots."""

import argparse
import json
import os
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
# A locker exits with this status when the slot is already taken. It is not a
# command failure: the caller tries the other slot.
LOCK_BUSY = 75


def shared_cache_root():
    """The one cache tree hygiene already refuses to prune."""
    home = Path.home().resolve() / ".kos-work"
    configured = Path(os.environ.get("KOS_HOME", str(home))).expanduser().resolve()
    if configured != home:
        raise RuntimeError("KOS_HOME must resolve to the standard .kos-work directory")
    shared = home / "Universe-Keyboard" / "_cache"
    # Neither a symlinked cache nor a symlinked parent may move the protected
    # tree into a task directory that artifact hygiene can remove.
    if shared.resolve() != shared:
        raise RuntimeError("shared _cache path must not contain symlinks")
    return shared


def resolve_fast_cache():
    """Return the fast-test cache, refusing anywhere hygiene might delete it.

    ``KOS_FAST_CACHE`` used to accept any path. Pointing it at a task scratch
    directory put the live slot locks and DerivedData where
    ``kos_hygiene_artifacts`` prunes scratch files, so a sweep could delete a
    cache a build was still writing. The cache therefore has to be the shared
    ``_cache`` directory (or a directory inside it).
    """
    shared = shared_cache_root()
    raw = os.environ.get("KOS_FAST_CACHE")
    cache = Path(raw).expanduser() if raw else shared
    cache = cache.resolve()
    shared = shared.resolve()
    if cache != shared and shared not in cache.parents:
        raise RuntimeError(
            "KOS_FAST_CACHE must stay inside the shared _cache directory; "
            "a task scratch path can be deleted while a build still holds it")
    return cache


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
            # Keep the full signature. testFoo(bar:) and testFoo(baz:) are
            # different tests; cutting at the first parenthesis made the guard
            # accept a method that never ran.
            found.add((bundle, suite, name))
        for child in node.get("children", []):
            visit(child, bundle, suite)

    for node in result.get("testNodes", []):
        visit(node)
    for selector in selectors:
        parts = selector.split("/")
        if len(parts) not in (2, 3) or not all(parts):
            return False
        if not any(bundle == parts[0] and suite == parts[1] and
                   (len(parts) == 2 or method_matches(method, parts[2]))
                   for bundle, suite, method in found):
            return False
    return True


def method_matches(recorded, selector):
    """Exact-signature match with one tolerance: a bare no-argument selector.

    `xcresulttool` records a no-argument method as `testFoo()` while the
    `-only-testing:` selector is written without parentheses, so the bare
    selector matches both `testFoo()` and `testFoo`. Anything with an argument
    label keeps the exact distinction: `testFoo(bar:)` never satisfies
    `testFoo(baz:)` or a bare `testFoo`.
    """
    if recorded == selector:
        return True
    if selector.endswith(")"):
        return False
    return recorded == selector + "()"


# Holds the flock, then runs every command as its own child. The wrapper only
# waits on this process. Killing the wrapper does not release the lock: this
# process keeps the descriptor until the commands finish.
_LOCKER = r"""
import fcntl, json, os, subprocess, sys
lock_path, mode, cwd, encoded = sys.argv[1:5]
commands = json.loads(encoded)
handle = open(lock_path, "a+")
flags = fcntl.LOCK_EX | (fcntl.LOCK_NB if mode == "nb" else 0)
try:
    fcntl.flock(handle, flags)
except BlockingIOError:
    sys.exit(75)
fd = handle.fileno()
os.set_inheritable(fd, True)
for command in commands:
    result = subprocess.run(command, cwd=cwd, pass_fds=(fd,))
    if result.returncode != 0:
        sys.exit(result.returncode)
sys.exit(0)
"""


def run(command, lock=None, nonblocking=False):
    """Run one command, or several while a child process owns ``lock``.

    Passing a lock starts a separate locker process. The lock lives there, not
    in this interpreter, so the slot stays taken if this process is killed
    before the command exits.
    """
    commands = command if command and isinstance(command[0], (list, tuple)) else [command]
    for item in commands:
        print("+", " ".join(item), flush=True)
    if lock is None:
        for item in commands:
            subprocess.run(item, cwd=ROOT, check=True)
        return
    completed = subprocess.run(
        [sys.executable, "-c", _LOCKER, str(lock), "nb" if nonblocking else "block",
         str(ROOT), json.dumps(commands)])
    if completed.returncode == LOCK_BUSY:
        raise BlockingIOError(lock)
    if completed.returncode != 0:
        raise subprocess.CalledProcessError(completed.returncode, commands[0])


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
    cache = resolve_fast_cache()
    cache.mkdir(parents=True, exist_ok=True)
    if (args.core or core_only(changed_paths(args.base))) and not args.only_testing:
        run(["swift", "test", "--package-path", "Packages/KeyboardCore",
             "--scratch-path", str(cache / "KeyboardCore"),
             "-Xswiftc", "-strict-concurrency=complete",
             "-Xswiftc", "-warnings-as-errors"],
            lock=cache / "core.lock")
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
        lock_path = locks / ("xcode-%d.lock" % index)
        try:
            check_xcode_capacity()
            slot = cache / ("slot-%d" % index)
            command = ["xcodebuild", "-project", "Universe Keyboard.xcodeproj", "-scheme", args.scheme,
                       "-configuration", "Debug", "-destination", args.destination,
                       "-clonedSourcePackagesDirPath", str(slot / "SourcePackages"),
                       "-derivedDataPath", str(slot / "DerivedData"), "SWIFT_VERSION=6.0",
                       "SWIFT_STRICT_CONCURRENCY=complete", "SWIFT_SUPPRESS_WARNINGS=NO",
                       "SWIFT_TREAT_WARNINGS_AS_ERRORS=YES", "CODE_SIGNING_ALLOWED=NO"]
            selectors = ["-only-testing:" + item for item in args.only_testing]
            # One locker owns the slot across both builds. Releasing the lock
            # between them would let a second runner share the slot.
            run([command + selectors + ["build-for-testing"],
                 command + selectors + ["-resultBundlePath", str(args.result_bundle.resolve()),
                                        "test-without-building"]],
                lock=lock_path, nonblocking=True)
        except BlockingIOError:
            continue
        result = subprocess.check_output(
            ["xcrun", "xcresulttool", "get", "test-results", "tests",
             "--path", str(args.result_bundle.resolve()), "--format", "json"], cwd=ROOT)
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
