# Seal Run

A release seal must prove that the jobs the release *needs* actually executed.
The 2026-12-01 v1.0.5 seal typed the version's first commit (`91ec0d7`) into
`base_sha` while the run used `c69c346`, the classification was narrow, and the
job summary looked green without the tests that version required.

Typing a wider base to make a classifier look like a full change is guessing at
an intent. `force_full` states the intent directly:

- `classify-change` selects every job and never reads a diff;
- `base_sha` stays optional and can only narrow the range the downstream diff
  jobs (`lightweight-checks`, `format-swift`) look at — never the job set.

## Usage

```bash
# Preview the module → required job table (no dispatch)
python3 scripts/ci/seal_run.py plan --tip <sha-or-ref>

# Dispatch force_full=true, wait, verify, tag only on green
python3 scripts/ci/seal_run.py run --tip <sha> --tag seal-v1.0.6
```

`run` refuses to start when the tag already exists locally or on `origin`, and
prints the plan table before anything leaves the machine.

## What It Guarantees

| Guarantee | How |
|---|---|
| The job set cannot shrink | `force_full=true`; the classifier never touches the diff |
| A job that never ran is a failure | every required job must have `steps > 0`; `steps=0` means no Runner acquired it |
| A red job is a failure | conclusion must be `success`, run must be `completed` |
| The run is for the sealed commit | `headSha` must equal the tip |
| A red seal tags nothing | the annotated tag is created only after the verdict passes |
| The verdict is auditable | JSON record with run id, tip, base, per-job steps and conclusion |

Required jobs: `format-swift`, `test-keyboardcore`, `test-rimebridge`,
`test-app-keyboard`, `test-rime-sync-keychain`, `build-release`, plus the
always-on `classify-change`, `lightweight-checks`, `final-quality-gate`.

## The Table

Before the run the plan lists, per changed module, which jobs that module needs
— under `force_full` all of them will run, so the column is a reminder of what
the module demands. After the run the same rows carry the real step count and
verdict, and any job that never executed shows `STEPS=0` or `MISSING`.

## The Tag

The seal creates an **annotated** tag locally (it is not pushed — publishing the
tag stays a release-operator step). Its message records the run id, run URL,
tip sha, `force_full: true`, the downstream diff base, and every required job's
step count and conclusion.

## The Record

`docs/releases/seals/<tip12>-<run-id>.json` is written on every seal attempt,
pass or fail: run id, tip, base, classification, per-job `required/present/steps/
conclusion/status`, `verdict` (`pass`/`fail`) and the failure reason.

## What Is Still Manual

- `gh` authentication and a checkout containing the tip.
- Running `seal_run.py` from the release workstation; nothing dispatches it.
- Pushing the seal tag and publishing release notes.
- `base_sha` for ordinary (non-seal) manual runs still has to be supplied.
