# Phase 1b frozen live state and rollout

This is the completed rollout record for Phase 1b. The rollout completed on
2026-12-02 via `KOS-MAIN-FF-AND-PHASE1B-ROLLOUT-001`. Packaging-time `main`
for this documentation alignment (`KOS-DOCS-DRIFT-AUDIT-001`) was
`c5c07ee1dcb0d680bb45db0b2f2ca6b6f9c991f5`. Canonical copies live in
`scripts/kos/`. The live files
`~/.kos-work/Universe-Keyboard/tools/{kos-board.py,kos-pm-poll.py,kos-seat-preflight.py}`
are Phase 1b forwarders. Their bytes match the “after” column in the frozen
table below and the templates under `docs/kos/phase1b-forwarders/`.

Do not conflate this completed forwarder rollout with
`scripts/kos/TOOLS.json` / `kos about`, which still report `phase: 0`. That
value is a different index / verb-wiring axis, not a claim that the Phase 1b
forwarders are unrolled.

## Frozen bytes

| Live target | Restored before SHA-256 | Proposed after SHA-256 |
| --- | --- | --- |
| `kos-board.py` | `b7b5013b435f59c0e7576bead4a70c94f560939ff69fcd5f9cdb7894c55988d2` | `475d372477079befc228948b9e9af0ad56d6433b67133d24bce70c34b94a495d` |
| `kos-pm-poll.py` | `8199d64c494af4904c3dab8245489a0f23f9f4b200a18c8f9bdafe31207536b1` | `aa14e5ec74891f0cd42366e58da5139ac9f46c9ba81317ef814879643c7c7daf` |
| `kos-seat-preflight.py` | `3bedf00576b884f7bdcd7e077bdcd1a98d584fbf103279c13083453a8f91a21f` | `1eb1716960ba8c274d887905855922a2ce9304efdbc075c4e5dac7267442a24a` |
| `clauses_spec.py` | `487985cfcaf2ae116d500b3c699832fca6dd4c2fd302979627dc1e56da50b9fd` | unchanged |
| `kos_terminal_status.py` | `b9ac11aff4b040ce39a7c33c478ab4da4a69af688fb3d54d4e1264178f0bd060` | unchanged |

The three proposed bytes are the files under `docs/kos/phase1b-forwarders/`.
Their default target is the main checkout; this is machine-specific and must
be checked before any deployment. Any hash mismatch requires a new review,
not a replacement value calculated during deployment.

## Ordered procedure

The following was the authorized rollout sequence. It is retained as the
historical record of how the live forwarders were installed. It is not a
new authorization to repeat the swap, and it must not be run again without
a fresh, separately authorized task.

1. Obtain separate rollout authorization. Stop live callers during the swap,
   and do not run this procedure concurrently with any live-tools change.
2. Confirm the approved fix commit has been merged, the default main checkout
   is clean and fast-forwarded to that merged commit, and both that commit and
   `c780210ae56c6581ade6d9146d7f31f5cfab365c` are ancestors of its HEAD.
   Verify the reviewed fix commit includes this manifest and all three template
   files. Do not use `UK_REPO` to bypass the default checkout check.
3. With `UK_REPO` unset, verify the five current live hashes against the
   before column and all three template hashes against the after column.
   Abort on any mismatch or missing file. Preserve the current files and their
   modes in a new task-owned backup; verify its hashes before proceeding.
4. Copy the three verified templates to temporary sibling files in `tools/`,
   set their executable modes, verify their hashes again, then atomically rename
   each into place. Keep callers stopped until all three are in place.
5. With `UK_REPO` unset, verify all five hashes, then run
   `python3 tools/kos-pm-poll.py --unacked --json`,
   `python3 tools/kos-board.py lines`, and `python3 tools/kos-pm-next.py queue`
   from the KOS project root. Require exit 0 and inspect output for errors.
   Also run `python3 tools/kos-seat-preflight.py --department code`; a full
   department can legitimately return 2, so verify its output is a valid seat
   result rather than an import or board usage error.
6. If any copy, hash, or smoke check fails, keep callers stopped, restore all
   five files and modes from the verified backup, verify their hashes, repeat
   the default live smoke checks, and stop for review. Resume callers only
   after either the entire rollout or the entire rollback is verified.
