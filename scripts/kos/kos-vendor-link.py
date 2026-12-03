#!/usr/bin/env python3
"""kos-vendor-link.py -- own the RimeBridge Vendor symlink inside a worktree.

A freshly created KOS task worktree has no `Packages/RimeBridge/Vendor`: that
path is git-ignored shared content (the RIME xcframework binaries live in the
main checkout only). Xcode then reports `Missing package product`, so every
UI/device task used to start with the same manual, unrecorded `ln -s`. This
script makes that step part of the toolchain:

  link    create the symlink that points at the main checkout's Vendor
  unlink  remove that symlink -- and only ever the symlink

Safety rules are written into the code, not into a checklist:

  * A real Vendor directory is never replaced and never deleted. A worktree
    with its own real Vendor may be a product task mid-build; swapping it for
    a link would silently throw that content away.
  * A symlink pointing anywhere other than the main Vendor is a human
    decision, so `link` refuses instead of rewriting it.
  * Nothing is written outside the worktree. The main checkout is only ever
    read, as the link source.
"""
from __future__ import annotations

import argparse
import json
import os
import subprocess
import sys
from pathlib import Path

# Relative to a checkout root; the same path exists in the main repo and, as a
# symlink, in every worktree that needs it.
VENDOR_REL = Path("Packages") / "RimeBridge" / "Vendor"

LINKED = "linked"
UNCHANGED = "unchanged"
PRESENT_REAL_DIR = "present-real-dir"
PRESENT_OTHER = "present-other"
ABSENT = "absent"
UNLINKED = "unlinked"
WRONG_LINK = "wrong-link"
NO_SOURCE = "no-source"
REFUSED_REAL_DIR = "refused-real-dir"
REFUSED_NOT_A_LINK = "refused-not-a-link"
ERROR = "error"


def vendor_target(worktree):
    """The Vendor path inside a worktree (never resolved: it may be a link)."""
    return Path(worktree) / VENDOR_REL


def vendor_source(main_repo):
    """The real Vendor directory that symlinks must point at."""
    return Path(main_repo) / VENDOR_REL


def common_dir_parent(worktree):
    """Return (main repo root, None) for the repo that owns `worktree`.

    `--git-common-dir` is the main checkout's `.git` even when asked from a
    linked worktree, so its parent is the main checkout -- exactly the tree
    that owns the real Vendor. Returns (None, reason) when git cannot answer.
    """
    r = subprocess.run(
        ["git", "-C", str(worktree), "rev-parse", "--path-format=absolute",
         "--git-common-dir"],
        capture_output=True, text=True,
    )
    if r.returncode != 0:
        detail = (r.stderr or r.stdout or "").strip().splitlines()
        return None, detail[0] if detail else "git rev-parse failed"
    common = Path(r.stdout.strip())
    if not common.is_absolute():
        return None, "git reported a relative common dir: %s" % common
    return common.parent, None


def same_path(a, b):
    """Compare two paths by their resolved form; symlinks are not written here."""
    return Path(os.path.realpath(a)) == Path(os.path.realpath(b))


def link_vendor(worktree, main_repo):
    """Create `<worktree>/Packages/RimeBridge/Vendor` -> `<main_repo>`'s Vendor.

    Returns (payload, exit code). Exits 0 when the desired end state holds
    (created, already correct, or a real directory left untouched) and 2 when
    the request must be refused without touching anything.
    """
    worktree = Path(worktree)
    source = vendor_source(main_repo)
    target = vendor_target(worktree)
    payload = {"worktree": str(worktree), "target": str(target),
               "source": str(source)}

    if not worktree.is_dir():
        payload.update(result=ERROR, detail="worktree is not an existing directory")
        return payload, 2
    if not source.is_dir():
        # Never fabricate an empty Vendor: an empty directory would build
        # past the missing-product error and fail somewhere much less obvious.
        payload.update(result=NO_SOURCE,
                       detail="main Vendor is not an existing directory; nothing created")
        return payload, 2

    if os.path.islink(target):
        current = os.readlink(target)
        payload["link_target"] = current
        if same_path(target, source):
            payload.update(result=UNCHANGED, detail="already links to the main Vendor")
            return payload, 0
        payload.update(result=WRONG_LINK,
                       detail="target is a symlink to %s, not to the main Vendor; "
                              "refusing to rewrite a human decision" % current)
        return payload, 2

    if os.path.lexists(target):
        if target.is_dir():
            payload.update(result=PRESENT_REAL_DIR,
                           detail="real directory in place; left untouched")
        else:
            payload.update(result=PRESENT_OTHER,
                           detail="path is occupied by a non-directory; left untouched")
        return payload, 0

    try:
        # Only inside the worktree: Packages/RimeBridge, never Packages itself
        # from some other root.
        target.parent.mkdir(parents=True, exist_ok=True)
        os.symlink(str(source), str(target))
    except OSError as exc:
        payload.update(result=ERROR, detail="cannot create symlink: %s" % exc)
        return payload, 2
    payload.update(result=LINKED, link_target=str(source),
                   detail="symlink created")
    return payload, 0


def unlink_vendor(worktree, log=None):
    """Remove `<worktree>/Packages/RimeBridge/Vendor` only when it is a symlink.

    Returns (payload, exit code). The link text is handed to `log` *before*
    the removal so a report can quote it. A real directory is refused with
    exit 3: `shutil.rmtree` and `os.remove`-on-a-directory are never used, and
    the link itself is never followed.
    """
    worktree = Path(worktree)
    target = vendor_target(worktree)
    payload = {"worktree": str(worktree), "target": str(target)}

    if os.path.islink(target):
        current = os.readlink(target)
        payload["link_target"] = current
        if log:
            log("removing vendor link: %s -> %s" % (target, current))
        try:
            os.unlink(target)
        except OSError as exc:
            payload.update(result=ERROR, detail="cannot remove symlink: %s" % exc)
            return payload, 2
        payload.update(result=UNLINKED, detail="symlink removed (%s)" % current)
        return payload, 0

    if os.path.lexists(target):
        if target.is_dir():
            payload.update(result=REFUSED_REAL_DIR,
                           detail="target is a real directory; refusing to remove it")
        else:
            payload.update(result=REFUSED_NOT_A_LINK,
                           detail="target is not a symlink; refusing to remove it")
        return payload, 3

    payload.update(result=ABSENT, detail="nothing to remove")
    return payload, 0


def build_parser():
    ap = argparse.ArgumentParser(
        description="Create or remove the RimeBridge Vendor symlink in a worktree.")
    verbs = ap.add_subparsers(dest="verb", required=True)

    link = verbs.add_parser("link", help="create the Vendor symlink in a worktree")
    link.add_argument("--worktree", required=True, help="task worktree to link")
    link.add_argument("--main-repo", default=None,
                      help="checkout that owns the real Vendor "
                           "(default: the repo that owns --worktree)")
    link.add_argument("--json", action="store_true", help="machine-readable output")

    unlink = verbs.add_parser("unlink", help="remove the Vendor symlink from a worktree")
    unlink.add_argument("--worktree", required=True, help="task worktree to unlink")
    unlink.add_argument("--json", action="store_true", help="machine-readable output")
    return ap


def emit(payload, code, as_json):
    """One payload, two renderings; the exit code is the verdict."""
    if as_json:
        print(json.dumps(payload, ensure_ascii=False, indent=2, sort_keys=True))
        return code
    print("%s: %s" % (payload.get("verb", "vendor-link"), payload.get("result")))
    for key in ("worktree", "target", "source", "link_target", "detail"):
        if payload.get(key):
            print("%s: %s" % (key, payload[key]))
    return code


def main(argv=None):
    args = build_parser().parse_args(argv)
    worktree = Path(args.worktree).expanduser()
    if args.verb == "link":
        main_repo = Path(args.main_repo).expanduser() if args.main_repo else None
        if main_repo is None:
            main_repo, problem = common_dir_parent(worktree)
            if problem:
                return emit({"verb": "link", "worktree": str(worktree),
                             "result": ERROR, "detail": problem}, 2, args.json)
        payload, code = link_vendor(worktree, main_repo)
    else:
        def log(message, _stream=sys.stderr):
            _stream.write(message + "\n")
        payload, code = unlink_vendor(worktree, log=log)
    payload["verb"] = args.verb
    return emit(payload, code, args.json)


if __name__ == "__main__":
    sys.exit(main())
