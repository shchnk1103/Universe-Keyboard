# Seal Run — derived base and executed-job verification

`scripts/ci/seal_run.py` is the release seal entry point for the hosted
`swift6-quality.yml` workflow. It exists because a hand-typed `base_sha` can
silently shrink the compared version: on 2026-12-01 a seal was dispatched with
`base_sha=c69c346` for a version that started at `91ec0d7`. `classify-change`
saw two files, typed the run `rimebridge_only`, skipped `test-keyboardcore`
with `steps=0`, and the green check looked complete.

## What the tool enforces

1. **The base is derived, never typed.** The only base input is the previous
   sealed commit recorded in `.kos/seal-ledger.json` (override with `--ledger`).
   A missing ledger, a ledger from a foreign/rewritten history, or a tip that is
   already sealed all refuse.
2. **Preflight table before dispatch.** For every changed path the tool maps the
   module to the heavy jobs its tier requires and prints
   `module -> required job -> will run`. If a required job is not in the run set
   that `classify_changes.py` will select, it exits `2` and does not dispatch.
3. **Executed-job verification after the run.** Every required job and every
   always-on job (`classify-change`, `lightweight-checks`,
   `final-quality-gate`) must be present, have `steps > 0` and conclude
   `success`. `steps=0` (job never acquired by a Runner) fails the seal and
   prints a `gh run rerun` command. The run's `headSha` must equal the seal tip.
4. **Machine-readable verdict.** `docs/releases/seals/<tip12>-<run>.json`
   records run id, tip, base, per-job step counts and the pass/fail reason. The
   ledger only advances after a passing seal.

## Commands

```bash
# One-time: seed the ledger from an already passing workflow_dispatch run.
python3 scripts/ci/seal_run.py bootstrap --from-run <run-id>

# Print the preflight table without dispatching.
python3 scripts/ci/seal_run.py plan --tip <sha-or-ref>

# Full seal: derive base, preflight, dispatch, wait, verify, record, advance ledger.
python3 scripts/ci/seal_run.py run --tip <sha-or-ref> --ref main
```

## What is still manual

- `gh` must be authenticated and the repository must be resolvable; pass
  `--repo owner/name` when detection fails.
- `--ref` (default `main`) must be a branch that contains the seal tip; GitHub
  rejects a raw SHA as a `workflow_dispatch` ref.
- The updated `.kos/seal-ledger.json` and the JSON record must be committed by
  the seal operator; the tool writes files, it does not commit.
- The first seal in a fresh clone needs `bootstrap` from a run whose
  `headSha`/`conclusion` are already known to be good.
