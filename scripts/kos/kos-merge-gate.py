#!/usr/bin/env python3
"""Fail-closed merge gate: device proof before product or diagnostic merges.

Tool-only and docs-only diffs may merge once CI is green. Anything else,
including a path this script cannot classify, is a product change and stays
blocked until a Human device verdict names this exact head. A declared
diagnostic deliverable stays blocked even when every path is tool or docs.

The canonical wording is docs/kos/merge-gate.md. This script only enforces it.
Stdlib only. Python 3.9+.
"""
from __future__ import annotations

import argparse
import json
import subprocess
import sys
from pathlib import Path

# Defaults stay narrow on purpose. A new top-level tree is product until a
# Human adds it to the config. See docs/kos/merge-gate.md.
DEFAULT_TOOL_PREFIXES = ("scripts/kos/", ".kos/")
DEFAULT_DOC_PREFIXES = ("docs/",)


def die(code: int, message: str, payload: dict | None = None) -> int:
    body = payload or {"tier": "unknown", "merge_allowed": False, "error": message}
    if payload is None:
        print(message, file=sys.stderr)
    print(json.dumps(body, ensure_ascii=False, sort_keys=True))
    return code


def git_names(worktree: str, base: str, head: str) -> tuple[int, list[str], str]:
    """Names changed between the two commits. Renames count as both paths."""
    proc = subprocess.run(
        [
            "git",
            "-C",
            worktree,
            "diff",
            "--name-only",
            "--no-renames",
            "--diff-filter=ACDMRTUXB",
            base,
            head,
        ],
        check=False,
        capture_output=True,
        text=True,
    )
    if proc.returncode != 0:
        return 2, [], (proc.stderr or proc.stdout or "git diff failed").strip()
    names = [line.strip() for line in proc.stdout.splitlines() if line.strip()]
    return 0, names, ""


def _unsafe(path: str) -> bool:
    if not path or path.startswith("/") or "\\" in path:
        return True
    parts = path.split("/")
    return any(part in ("", ".", "..") for part in parts)


def _under(path: str, prefix: str) -> bool:
    return path == prefix.rstrip("/") or path.startswith(prefix)


def classify_path(path: str, tool_prefixes: tuple[str, ...], doc_prefixes: tuple[str, ...]) -> str:
    if _unsafe(path):
        return "uncertain"
    if any(_under(path, prefix) for prefix in tool_prefixes):
        return "tool"
    if any(_under(path, prefix) for prefix in doc_prefixes):
        return "doc"
    # Root markdown only. docs/ is already covered by the doc prefix.
    if "/" not in path and path.endswith(".md"):
        return "doc"
    return "product"


def load_prefixes(config_path: str | None) -> tuple[tuple[str, ...], tuple[str, ...]]:
    if not config_path:
        return DEFAULT_TOOL_PREFIXES, DEFAULT_DOC_PREFIXES
    raw = json.loads(Path(config_path).read_text(encoding="utf-8"))
    tool = tuple(raw.get("tool_prefixes", DEFAULT_TOOL_PREFIXES))
    doc = tuple(raw.get("doc_prefixes", DEFAULT_DOC_PREFIXES))
    if not tool or not doc:
        raise ValueError("config prefixes must be non-empty")
    return tool, doc


def verdict_matches(path: str, head: str) -> tuple[bool, str]:
    text = Path(path).read_text(encoding="utf-8")
    approved = False
    build_sha = ""
    for line in text.splitlines():
        if line.strip() == "VERDICT: APPROVED":
            approved = True
        if line.startswith("BUILD:"):
            rest = line.split(":", 1)[1].strip()
            build_sha = rest.split()[0] if rest else ""
    if not approved:
        return False, "human verdict is not VERDICT: APPROVED"
    if build_sha.lower() != head.lower():
        return False, "BUILD sha does not match head"
    return True, "human device verdict matches head"


def judge(names: list[str], deliverable: str, human_verify: str | None, head: str,
          tool_prefixes: tuple[str, ...], doc_prefixes: tuple[str, ...]) -> tuple[int, dict]:
    if not names:
        payload = {
            "tier": "unknown",
            "merge_allowed": False,
            "paths": [],
            "product_paths": [],
            "reason": "empty diff; cannot tell the tier",
        }
        return 2, payload
    classes = {name: classify_path(name, tool_prefixes, doc_prefixes) for name in names}
    if any(kind == "uncertain" for kind in classes.values()):
        payload = {
            "tier": "unknown",
            "merge_allowed": False,
            "paths": names,
            "product_paths": [name for name, kind in classes.items() if kind != "tool" and kind != "doc"],
            "reason": "a path could not be classified",
        }
        return 2, payload
    product_paths = [name for name, kind in classes.items() if kind == "product"]
    kinds = set(classes.values())
    if deliverable == "diagnostic":
        tier = "diagnostic"
    elif product_paths:
        tier = "product"
    elif kinds == {"tool"}:
        tier = "tool"
    elif kinds == {"doc"}:
        tier = "doc"
    else:
        # Tool files and doc files together are still the CI-green tier.
        tier = "tool"
    needs_human = tier in ("product", "diagnostic")
    reason = "outside the tool and doc whitelists" if product_paths else "whitelist"
    if tier == "diagnostic":
        reason = "deliverable declared diagnostic; device verdict required"
    allowed = not needs_human
    if needs_human and human_verify:
        ok, reason = verdict_matches(human_verify, head)
        allowed = ok
    elif needs_human:
        reason = "awaiting Human device verification"
    payload = {
        "tier": tier,
        "merge_allowed": allowed,
        "paths": names,
        "product_paths": product_paths,
        "reason": reason,
    }
    if allowed:
        return 0, payload
    return 1, payload


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="kos-merge-gate.py")
    parser.add_argument("--worktree", default=".")
    parser.add_argument("--base")
    parser.add_argument("--head")
    parser.add_argument("--pr", type=int)
    parser.add_argument("--repo", default="")
    parser.add_argument("--deliverable", choices=("auto", "diagnostic"), default="auto")
    parser.add_argument("--human-verify")
    parser.add_argument("--config")
    parser.add_argument("--json", action="store_true")
    args = parser.parse_args(argv)
    try:
        tool_prefixes, doc_prefixes = load_prefixes(args.config)
    except (OSError, ValueError, json.JSONDecodeError) as exc:
        return die(2, "config unreadable: %s" % exc)

    base, head = args.base, args.head
    if args.pr is not None:
        gh = ["gh", "pr", "view", str(args.pr), "--json", "baseRefOid,headRefOid"]
        if args.repo:
            gh += ["--repo", args.repo]
        proc = subprocess.run(gh, check=False, capture_output=True, text=True)
        if proc.returncode != 0:
            return die(2, (proc.stderr or "gh pr view failed").strip())
        try:
            info = json.loads(proc.stdout)
        except json.JSONDecodeError:
            return die(2, "gh pr view did not return JSON")
        base = base or info.get("baseRefOid")
        head = head or info.get("headRefOid")
    if not base or not head:
        return die(2, "need --base and --head, or --pr")

    code, names, err = git_names(args.worktree, base, head)
    if code != 0:
        return die(2, err)
    status, payload = judge(names, args.deliverable, args.human_verify, head, tool_prefixes, doc_prefixes)
    print(json.dumps(payload, ensure_ascii=False, sort_keys=True))
    if not args.json:
        print("tier=%s merge_allowed=%s" % (payload["tier"], payload["merge_allowed"]), file=sys.stderr)
    return status


if __name__ == "__main__":
    sys.exit(main())
