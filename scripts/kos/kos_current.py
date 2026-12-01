#!/usr/bin/env python3
"""Atomic CURRENT.json (schema 2) state machine for KOS O41 minimal relay loop."""
import argparse
import datetime
import fcntl
import hashlib
import json
import os
import sys
import uuid


def _now_iso():
    return datetime.datetime.now().astimezone().isoformat(timespec="seconds")


def _sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def _atomic_write_json(target_path, data):
    directory = os.path.dirname(os.path.abspath(target_path))
    tmp_path = os.path.join(directory, f"CURRENT.json.tmp.{os.getpid()}")
    payload = json.dumps(data, ensure_ascii=False, indent=2) + "\n"
    with open(tmp_path, "w", encoding="utf-8") as f:
        f.write(payload)
        f.flush()
        os.fsync(f.fileno())
    os.replace(tmp_path, target_path)


def _verify_input_hashes(current):
    for path_key, sha_key in (
        ("package_path", "package_sha256"),
        ("params_path", "params_sha256"),
        ("authorization_path", "authorization_sha256"),
    ):
        p = current.get(path_key, "")
        if not os.path.isfile(p):
            return 8, f"STOPPED: missing {path_key}: {p}"
        actual = _sha256(p)
        if actual != current.get(sha_key):
            return 8, f"STOPPED: {sha_key} mismatch for {p}"
    return 0, ""


def _resolve_report_hash(report_path, expected_hash):
    if not os.path.isfile(report_path):
        return 2, f"STOPPED: missing report_path: {report_path}", None
    actual_hash = _sha256(report_path)
    if actual_hash != expected_hash:
        return 8, f"STOPPED: report_sha256 mismatch for {report_path}", None
    return 0, "", actual_hash


def _ensure_writable_task_dir(task_dir):
    if os.environ.get("KOS_ALLOW_LIVE_WRITE") == "1":
        return 0
    real_dir = os.path.realpath(task_dir)
    live_root = os.path.realpath(
        os.environ.get("KOS_WORK_ROOT", os.path.expanduser("~/.kos-work/Universe-Keyboard"))
    )
    if real_dir == live_root or real_dir.startswith(live_root + os.sep):
        rel = os.path.relpath(real_dir, live_root)
        parts = rel.split(os.sep)
        # Allow only explicit scratch/ or fixtures/ subdirectories under a task dir unless authorized
        if "scratch" not in parts:
            print(
                f"DENIED: refusing write to live/shared task dir {real_dir} without KOS_ALLOW_LIVE_WRITE=1",
                file=sys.stderr,
            )
            return 9
    return 0


def _with_lock(task_dir, fn):
    rc = _ensure_writable_task_dir(task_dir)
    if rc != 0:
        return rc
    os.makedirs(task_dir, exist_ok=True)
    lock_path = os.path.join(task_dir, ".CURRENT.lock")
    current_path = os.path.join(task_dir, "CURRENT.json")
    lock_fd = os.open(lock_path, os.O_CREAT | os.O_RDWR, 0o644)
    try:
        fcntl.flock(lock_fd, fcntl.LOCK_EX)
        current = None
        if os.path.isfile(current_path):
            with open(current_path, "r", encoding="utf-8") as f:
                current = json.load(f)
        return fn(current_path, current)
    finally:
        fcntl.flock(lock_fd, fcntl.LOCK_UN)
        os.close(lock_fd)


def _load_seat_guard():
    """KOS-DISPATCH-GUARD-TOOLIZE-001: load the shared dispatch seat guard.

    kos_current.py runs under `python -I` (script dir off sys.path), so the
    sibling kos_seat_guard module is imported via an explicit sys.path
    insert. The guard reuses kos-seat-preflight's FREE logic; role text that
    does not normalize to a department pool skips the check.
    """
    script_dir = os.path.dirname(os.path.abspath(__file__))
    if script_dir not in sys.path:
        sys.path.insert(0, script_dir)
    import kos_seat_guard
    return kos_seat_guard


def _registration_scan_root(task_dir):
    """Return the KOS work root whose immediate children are task dirs.

    Prefer an environment root that actually contains this task dir
    (KOS_WORK_ROOT, then KOS_HOME, both used elsewhere in KOS); otherwise fall
    back to the task dir's parent. The containment test keeps isolated /tmp
    fixtures from scanning the live ledger, and live task dirs from scanning
    an unrelated root.
    """
    real_task = os.path.realpath(task_dir)
    for env_name in ("KOS_WORK_ROOT", "KOS_HOME"):
        root = os.environ.get(env_name)
        if not root:
            continue
        real_root = os.path.realpath(root)
        if real_task == real_root or real_task.startswith(real_root + os.sep):
            return real_root
    return os.path.dirname(real_task)


def _find_duplicate_registration(task_id, task_dir):
    """KOS-DISPATCH-DEDUP-001: find another task dir already holding task_id.

    Duplicate = the same task id registered in a *different* task dir while
    that entry is live: READY_TO_DISPATCH (waiting for a worker), or any entry
    carrying claimed_by (actively claimed, or terminal states that keep the
    claimant recorded — either way the task was already handed out).

    Re-registering inside the same task dir is the deliberate supersede /
    recovery path and stays a state-machine decision guarded by --expect-rev,
    so that dir is skipped here.

    Returns (current_path, entry) for the first duplicate, or None. The scan
    is not atomic with the write across directories (each task dir keeps its
    own lock); it is a PM-facing guard against repeated manual dispatch, not
    a distributed transaction.
    """
    scan_root = _registration_scan_root(task_dir)
    own_dir = os.path.realpath(task_dir)
    try:
        names = sorted(os.listdir(scan_root))
    except OSError:
        return None
    for name in names:
        entry_dir = os.path.join(scan_root, name)
        if not os.path.isdir(entry_dir) or os.path.realpath(entry_dir) == own_dir:
            continue
        current_path = os.path.join(entry_dir, "CURRENT.json")
        if not os.path.isfile(current_path):
            continue
        try:
            with open(current_path, "r", encoding="utf-8") as f:
                entry = json.load(f)
        except (OSError, ValueError) as exc:
            # An unreadable sibling cannot be matched by task id. Warn rather
            # than block every dispatch in the work root, and keep scanning.
            print(
                f"WARNING: unreadable sibling entry {current_path}: {exc}",
                file=sys.stderr,
            )
            continue
        if not isinstance(entry, dict) or entry.get("task_id") != task_id:
            continue
        if entry.get("state") == "READY_TO_DISPATCH" or entry.get("claimed_by"):
            return current_path, entry
    return None


def cmd_dispatch(args):
    for label, p in (
        ("authorization_path", args.authorization_path),
        ("package_path", args.package_path),
        ("params_path", args.params_path),
    ):
        if not os.path.isfile(p):
            print(f"STOPPED: missing {label}: {p}", file=sys.stderr)
            return 2

    # KOS-DISPATCH-DEDUP-001: refuse a second registration of a task id that
    # is already live in another task dir. The message names the existing
    # entry and its state so the caller can reuse that dir or pick a new id.
    duplicate = _find_duplicate_registration(args.task_id, args.task_dir)
    if duplicate is not None:
        dup_path, dup_entry = duplicate
        print(
            f"DENIED: duplicate dispatch for {args.task_id}: already registered at "
            f"{dup_path} (state={dup_entry.get('state')}, "
            f"revision={dup_entry.get('revision')}, "
            f"claimed_by={dup_entry.get('claimed_by')}). "
            "Refusing to register it again; dispatch into that task dir or use a new task id.",
            file=sys.stderr,
        )
        return 10

    # KOS-DISPATCH-GUARD-TOOLIZE-001: seat guard before registration
    # (问题账 pm-block-issued-on-full-department-recurrence). Zero free seats
    # in the block role's department refuses unless --force; forced=true is
    # recorded in the ledger entry and on stderr.
    guard = _load_seat_guard()
    proceed, code, forced = guard.check_dispatch_seats(
        args.role, requested=1, force=bool(getattr(args, "force", False)))
    if not proceed:
        return code

    pkg_sha = _sha256(args.package_path)
    params_sha = _sha256(args.params_path)
    auth_sha = _sha256(args.authorization_path)
    badge_name = args.badge_name
    badge_token = args.badge_token
    badge_task_id = args.task_id if badge_token else None
    schema = 3 if badge_token else 2

    def _op(current_path, current):
        if current is None:
            if args.expect_rev != 0:
                print(
                    f"CONFLICT: CURRENT.json absent, expect_rev={args.expect_rev} != 0",
                    file=sys.stderr,
                )
                return 3
            prev_entry = None
            prev_claim = None
        else:
            if current.get("revision") != args.expect_rev:
                print(
                    f"CONFLICT: revision={current.get('revision')} != expect_rev={args.expect_rev}",
                    file=sys.stderr,
                )
                return 3
            state = current.get("state")
            if state == "CLAIMED":
                if not args.claim_id or args.claim_id != current.get("claim_id"):
                    print(
                        "DENIED: state is CLAIMED and claim_id missing or mismatched",
                        file=sys.stderr,
                    )
                    return 4
            elif state not in ("COMPLETED", "UPGRADED_TO_PM", "READY_TO_DISPATCH"):
                print(f"DENIED: invalid source state {state}", file=sys.stderr)
                return 5
            prev_entry = {
                "package_path": current.get("package_path"),
                "package_sha256": current.get("package_sha256"),
                "superseded_at": _now_iso(),
            }
            prev_claim = current.get("prev_claim")

        new_data = {
            "schema": schema,
            "task_id": args.task_id,
            "revision": args.expect_rev + 1,
            "active_step": args.active_step,
            "role": args.role,
            "state": "READY_TO_DISPATCH",
            "claimed_by": None,
            "claim_id": None,
            "claimed_at": None,
            "badge_claimed_by": badge_name,
            "badge_token": badge_token,
            "badge_task_id": badge_task_id,
            "resume_from_report": None,
            "package_path": os.path.realpath(args.package_path),
            "package_sha256": pkg_sha,
            "params_path": os.path.realpath(args.params_path),
            "params_sha256": params_sha,
            "authorization_path": os.path.realpath(args.authorization_path),
            "authorization_sha256": auth_sha,
            "prev_entry": prev_entry,
            "prev_claim": prev_claim,
            "forced": bool(forced),
            "updated_by": args.updated_by,
            "updated_at": _now_iso(),
        }
        _atomic_write_json(current_path, new_data)
        print(json.dumps(new_data, ensure_ascii=False))
        return 0

    return _with_lock(args.task_dir, _op)


def cmd_claim(args):
    def _op(current_path, current):
        if current is None:
            print("STOPPED: CURRENT.json does not exist", file=sys.stderr)
            return 2
        state = current.get("state")
        if state == "CLAIMED":
            print(
                f"STOPPED: already CLAIMED by {current.get('claimed_by')} at {current.get('claimed_at')}; "
                "direct takeover forbidden without PM --recover",
                file=sys.stderr,
            )
            return 5
        if state != "READY_TO_DISPATCH":
            print(f"STOPPED: cannot claim from state {state}", file=sys.stderr)
            return 5
        if current.get("role") != args.role:
            print(
                f"STOPPED: role mismatch (expected {current.get('role')}, got {args.role})",
                file=sys.stderr,
            )
            return 6
        if args.expect_rev is not None and current.get("revision") != args.expect_rev:
            print(
                f"CONFLICT: revision={current.get('revision')} != expect_rev={args.expect_rev}",
                file=sys.stderr,
            )
            return 3
        bound_name = current.get("badge_claimed_by")
        bound_token = current.get("badge_token")
        bound_task = current.get("badge_task_id")
        # Schema guard: legacy schema-2 claims (no --board-token) never validated the
        # badge binding, and schema-2 recovery deliberately preserves that binding,
        # so the next session must stay claimable. Binding is enforced for schema-3
        # entries and for every token-bearing claim.
        if current.get("schema", 0) >= 3 or args.board_token:
            if bound_name or bound_token or bound_task:
                if (bound_name, bound_token, bound_task) != (
                    args.claimed_by,
                    args.board_token,
                    current.get("task_id"),
                ):
                    print(
                        "DENIED: board binding mismatch; badge claim must match task, name and token",
                        file=sys.stderr,
                    )
                    return 4
            elif args.board_token:
                print(
                    "DENIED: stale board binding; this CURRENT entry predates the supplied badge claim",
                    file=sys.stderr,
                )
                return 4
        rc_hash, err_hash = _verify_input_hashes(current)
        if rc_hash != 0:
            print(err_hash, file=sys.stderr)
            return rc_hash

        now = _now_iso()
        invalidate_badge = getattr(args, "clear_board_binding", False)
        if invalidate_badge:
            badge_claimed_by = None
            badge_token = None
            badge_task_id = None
        else:
            badge_claimed_by = current.get("badge_claimed_by")
            badge_token = current.get("badge_token")
            badge_task_id = current.get("badge_task_id")
        new_claim_id = uuid.uuid4().hex
        updated = dict(current)
        updated["revision"] = current["revision"] + 1
        updated["state"] = "CLAIMED"
        updated["claimed_by"] = args.claimed_by
        updated["badge_claimed_by"] = args.claimed_by
        updated["badge_token"] = args.board_token
        updated["badge_task_id"] = current["task_id"]
        if args.board_token:
            updated["schema"] = 3
        updated["claim_id"] = new_claim_id
        updated["claimed_at"] = now
        updated["updated_by"] = args.claimed_by
        updated["updated_at"] = now
        _atomic_write_json(current_path, updated)
        print(json.dumps(updated, ensure_ascii=False))
        return 0

    return _with_lock(args.task_dir, _op)


def _finish_claimed(args, target_state):
    def _op(current_path, current):
        if current is None:
            print("STOPPED: CURRENT.json does not exist", file=sys.stderr)
            return 2
        if current.get("state") != "CLAIMED":
            print(f"STOPPED: state is {current.get('state')}, not CLAIMED", file=sys.stderr)
            return 5
        if current.get("revision") != args.expect_rev:
            print(
                f"CONFLICT: revision={current.get('revision')} != expect_rev={args.expect_rev}",
                file=sys.stderr,
            )
            return 3
        if not args.claim_id or current.get("claim_id") != args.claim_id:
            print("DENIED: claim_id mismatch or revoked", file=sys.stderr)
            return 4

        report_path = None
        report_sha256 = None
        if target_state == "COMPLETED":
            if getattr(args, "report_path", None):
                report_path = os.path.realpath(args.report_path)
                rc_report, err_report, actual_hash = _resolve_report_hash(
                    report_path, args.report_sha256
                )
                if rc_report != 0:
                    print(err_report, file=sys.stderr)
                    return rc_report
                report_sha256 = actual_hash
            elif current.get("schema", 0) >= 3:
                print(
                    "DENIED: terminal completion requires --report-path and --report-sha256",
                    file=sys.stderr,
                )
                return 6

        if current.get("schema", 0) >= 3:
            if args.updated_by != current.get("claimed_by"):
                print(
                    "DENIED: terminal updated_by does not match CURRENT claim owner",
                    file=sys.stderr,
                )
                return 4
            expected_badge = (
                current.get("badge_claimed_by"),
                current.get("badge_task_id"),
                current.get("badge_token"),
            )
            if expected_badge != (
                args.badge_name,
                current.get("task_id"),
                args.badge_token,
            ):
                print(
                    "DENIED: board binding mismatch; release requires the same task, name and token",
                    file=sys.stderr,
                )
                return 4

        updated = dict(current)
        updated["revision"] = current["revision"] + 1
        updated["state"] = target_state
        updated["claim_id"] = None
        if target_state == "COMPLETED":
            updated["report_path"] = report_path
            updated["report_sha256"] = report_sha256
        updated["updated_by"] = args.updated_by
        updated["updated_at"] = _now_iso()
        if getattr(args, "reason", None):
            updated["upgrade_reason"] = args.reason
        _atomic_write_json(current_path, updated)
        print(json.dumps(updated, ensure_ascii=False))
        return 0

    return _with_lock(args.task_dir, _op)


def cmd_complete(args):
    return _finish_claimed(args, "COMPLETED")


def cmd_upgrade(args):
    return _finish_claimed(args, "UPGRADED_TO_PM")


def cmd_recover(args):
    if not args.recover:
        print("DENIED: --recover flag is required", file=sys.stderr)
        return 6
    if "Jack" not in args.updated_by:
        print("DENIED: only PM (Jack) may recover a CLAIMED entry", file=sys.stderr)
        return 6

    def _op(current_path, current):
        if current is None:
            print("STOPPED: CURRENT.json does not exist", file=sys.stderr)
            return 2
        if current.get("state") != "CLAIMED":
            print(f"STOPPED: recover requires state CLAIMED, got {current.get('state')}", file=sys.stderr)
            return 5
        if current.get("revision") != args.expect_rev:
            print(
                f"CONFLICT: revision={current.get('revision')} != expect_rev={args.expect_rev}",
                file=sys.stderr,
            )
            return 3

        schema = current.get("schema", 0)
        bound_badge_claimed_by = current.get("badge_claimed_by")
        bound_badge_token = current.get("badge_token")
        bound_badge_task_id = current.get("badge_task_id")

        # Schema guard: only an explicit --clear-board-binding may null the binding.
        # Schema-2 (legacy) recovery is unchanged: it always preserves the existing
        # badge_claimed_by/badge_token/badge_task_id triple. Schema-3 clearing keeps
        # requiring the currently bound token; a mismatch never mutates the entry.
        if args.clear_board_binding:
            if schema >= 3:
                supplied_token = args.badge_token
                if (
                    not supplied_token
                    or not bound_badge_token
                    or supplied_token != bound_badge_token
                ):
                    print(
                        "DENIED: clearing board binding requires the current badge token",
                        file=sys.stderr,
                    )
                    return 4
            badge_claimed_by = None
            badge_token = None
            badge_task_id = None
        else:
            badge_claimed_by = bound_badge_claimed_by
            badge_token = bound_badge_token
            badge_task_id = bound_badge_task_id

        now = _now_iso()
        updated = dict(current)
        updated["prev_claim"] = {
            "claimed_by": current.get("claimed_by"),
            "claim_id": current.get("claim_id"),
            "claimed_at": current.get("claimed_at"),
            "recovered_at": now,
            "recovered_by": args.updated_by,
            "reason": args.reason,
        }
        updated["revision"] = current["revision"] + 1
        updated["state"] = "READY_TO_DISPATCH"
        updated["claimed_by"] = None
        updated["claim_id"] = None
        updated["claimed_at"] = None
        updated["resume_from_report"] = args.resume_from_report
        updated["badge_claimed_by"] = badge_claimed_by
        updated["badge_token"] = badge_token
        updated["badge_task_id"] = badge_task_id
        updated["updated_by"] = args.updated_by
        updated["updated_at"] = now
        _atomic_write_json(current_path, updated)
        print(json.dumps(updated, ensure_ascii=False))
        return 0

    return _with_lock(args.task_dir, _op)


def cmd_verify(args):
    current_path = os.path.join(args.task_dir, "CURRENT.json")
    if not os.path.isfile(current_path):
        print(f"STOPPED: CURRENT.json not found in {args.task_dir}", file=sys.stderr)
        return 2
    with open(current_path, "r", encoding="utf-8") as f:
        current = json.load(f)

    if args.package_path:
        given = os.path.realpath(args.package_path)
        expected = os.path.realpath(current.get("package_path", ""))
        if given != expected:
            print(
                f"STOPPED: stale or mismatched entry {given}; current valid entry is {expected}",
                file=sys.stderr,
            )
            return 7

    state = current.get("state")
    if state != "READY_TO_DISPATCH":
        print(
            f"STOPPED: state is {state} (claimed_by={current.get('claimed_by')}), not READY_TO_DISPATCH",
            file=sys.stderr,
        )
        return 5

    if current.get("role") != args.role:
        print(
            f"STOPPED: role mismatch (expected {current.get('role')}, got {args.role})",
            file=sys.stderr,
        )
        return 6

    rc_hash, err_hash = _verify_input_hashes(current)
    if rc_hash != 0:
        print(err_hash, file=sys.stderr)
        return rc_hash

    print(json.dumps({"status": "OK", "task_id": current.get("task_id"), "revision": current.get("revision")}, ensure_ascii=False))
    return 0


def main(argv=None):
    parser = argparse.ArgumentParser(description="KOS O41 atomic CURRENT.json manager")
    sub = parser.add_subparsers(dest="cmd", required=True)

    p_disp = sub.add_parser("dispatch")
    p_disp.add_argument("--task-dir", required=True)
    p_disp.add_argument("--task-id", required=True)
    p_disp.add_argument("--active-step", required=True)
    p_disp.add_argument("--role", required=True)
    p_disp.add_argument("--package-path", required=True)
    p_disp.add_argument("--params-path", required=True)
    p_disp.add_argument("--authorization-path", required=True)
    p_disp.add_argument("--updated-by", required=True)
    p_disp.add_argument("--expect-rev", type=int, default=0)
    p_disp.add_argument("--claim-id", default=None)
    p_disp.add_argument("--badge-name", default=None)
    p_disp.add_argument("--badge-token", default=None)
    p_disp.add_argument("--force", action="store_true",
                        help="KOS-DISPATCH-GUARD-TOOLIZE-001: explicit override when the "
                             "department has zero free seats (recorded forced=true)")

    p_claim = sub.add_parser("claim")
    p_claim.add_argument("--task-dir", required=True)
    p_claim.add_argument("--role", required=True)
    p_claim.add_argument("--claimed-by", required=True)
    p_claim.add_argument("--board-token", default=None)
    p_claim.add_argument("--expect-rev", type=int, default=None)

    p_comp = sub.add_parser("complete")
    p_comp.add_argument("--task-dir", required=True)
    p_comp.add_argument("--expect-rev", type=int, required=True)
    p_comp.add_argument("--claim-id", required=True)
    p_comp.add_argument("--updated-by", required=True)
    p_comp.add_argument("--report-path", default=None)
    p_comp.add_argument("--report-sha256", default=None)
    p_comp.add_argument("--badge-name", default=None)
    p_comp.add_argument("--badge-token", default=None)

    p_upg = sub.add_parser("upgrade")
    p_upg.add_argument("--task-dir", required=True)
    p_upg.add_argument("--expect-rev", type=int, required=True)
    p_upg.add_argument("--claim-id", required=True)
    p_upg.add_argument("--updated-by", required=True)
    p_upg.add_argument("--reason", default="")

    p_rec = sub.add_parser("recover")
    p_rec.add_argument("--task-dir", required=True)
    p_rec.add_argument("--expect-rev", type=int, required=True)
    p_rec.add_argument("--updated-by", required=True)
    p_rec.add_argument("--resume-from-report", required=True)
    p_rec.add_argument("--reason", default="")
    p_rec.add_argument("--recover", action="store_true")
    p_rec.add_argument("--clear-board-binding", action="store_true")
    p_rec.add_argument("--badge-token", default=None)

    p_ver = sub.add_parser("verify")
    p_ver.add_argument("--task-dir", required=True)
    p_ver.add_argument("--role", required=True)
    p_ver.add_argument("--package-path", default=None)

    args = parser.parse_args(argv)
    dispatch_map = {
        "dispatch": cmd_dispatch,
        "claim": cmd_claim,
        "complete": cmd_complete,
        "upgrade": cmd_upgrade,
        "recover": cmd_recover,
        "verify": cmd_verify,
    }
    return dispatch_map[args.cmd](args)


if __name__ == "__main__":
    sys.exit(main())
