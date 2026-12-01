# CI Change Classification

托管 CI 的三个 xcodebuild 测试任务对失败用例自动重试一次，并在任务摘要中列出重试用例。重试通过不代表用例稳定；本地门禁命令不变。

## Purpose And Authority

This document is the Source of Truth for deciding whether a GitHub change runs the
lightweight documentation path or the full Swift 6 quality path. Classification
is owned by [`TD-016-CI-TIERING-001`](assignments/td-016-ci-tiering-001.md) and
[`ADR 0031`](architecture/decisions/0031-fail-closed-ci-change-classification.md).
The `full` heavy job graph is owned by
[`CI-HEAVY-JOB-SPLIT-001`](assignments/ci-heavy-job-split-001.md).

Classification selects validation work; it never grants merge, Product, Quality,
TestFlight or Release authority.

## Frozen Classification Table

| Changed path | Tier | Reason |
|---|---|---|
| Root-level `*.md` | `docs_only` | Repository navigation/governance text only |
| `docs/**` | `docs_only` | Documentation, governance and evidence artifacts |
| `.kos/**` | `docs_only` | KOS Profile and machine-readable governance records |
| `scripts/kos/**` | `kos_tools_only` | PM tooling scripts. Workflows do not call them; lightweight checks run their unit tests. This tier applies only when every changed path is on the light allowlist and at least one path is under `scripts/kos/`. Decision: Human 2026-11-05「按推荐改」 |
| Keyboard and corresponding UI test paths only | `keyboard_ui_only` | Controlled keyboard tier |
| `Packages/RimeBridge/**` only | `rimebridge_only` / `rimebridge_sync_only` | Sync paths require Keychain |
| `Universe Keyboard/**` and `UniverseKeyboardTests/**` only | `app_only` / `app_sync_only` | Sync paths require Keychain |
| Every other or mixed path | `full` | Shared/build/tooling input or unknown path; fail closed |
| Empty diff or invalid base/head | classification failure/full | Never infer a safe skip without an exact comparison |
| `workflow_dispatch` with `force_full=true` | `full` | Explicit seal intent: every job is selected and no diff is read; `base_sha` cannot narrow the job set |

Rename detection is disabled for classification. A rename is therefore evaluated as
an old-path deletion plus a new-path addition, preventing a source-to-docs rename from
hiding the original sensitive path.

`kos_tools_only` fails closed to `full` when the diff is empty, the base or head is
invalid, any path contains `..`, or any path is outside the light allowlist. That
includes `scripts/ci/**`, `.github/**`, other `scripts/` directories, source,
project files, and prefix lookalikes such as `scripts/kosx/**`. The bare path
`scripts/kos` is not `scripts/kos/**`. Decision source: Human 2026-11-05「按推荐改」
(CI-LIGHT-KOS-001 R1).

## Job Contract

```text
classify-change
       |
       v
lightweight-checks -------------------+
       |                               |
       +--> format-swift               |
       +--> test-keyboardcore          |
       +--> test-rimebridge            |  (selected per controlled tier; parallel)
       +--> test-app-keyboard          |
       +--> test-rime-sync-keychain    |
       +--> build-release              |
                                       v
                            final-quality-gate
```

- `classify-change` always runs and emits the exact base/head and tier.
- Manual `workflow_dispatch` requires an explicit `base_sha`; it never infers a
  branch-wide decision from only `HEAD^`.
- `lightweight-checks` always runs: diff whitespace, changed Markdown local links,
  `.kos/project.json` JSON syntax and classifier/link-checker unit tests.
- The six named heavy jobs run according to the controlled tier matrix below. Debug `test` covers Debug compilation; there
  is no extra Debug `build`. `test-app-keyboard`, `test-rime-sync-keychain`, and `build-release` fetch
  pinned RIME artifacts. `format-swift` and `test-keyboardcore` do not.
- The broad app/keyboard test job remains unsigned; Keychain integration is
  exercised separately by `test-rime-sync-keychain` using an ad-hoc signed
  Simulator host, so CI needs no developer-team signing secret. The unsigned
  suite skips only when the OS reports the expected missing Keychain entitlement.
- `final-quality-gate` always runs. Selected heavy jobs must be `success` and unselected jobs must be `skipped`. Missing or contradictory outputs fail closed.
- One concurrency group per PR/ref cancels older in-progress runs after a new commit.

## KOS Validation Boundary

The adopted `kos-agent-kit@v0.8.0` repository is private. This project does not add a
PAT or assume sibling-private-repository access for `GITHUB_TOKEN`. Therefore:

- CI always validates changed Markdown links and Profile JSON syntax;
- when KOS governance records change, the lightweight job prints an explicit note;
- before merge, the Executor runs the pinned full validator locally with
  `KOS_AGENT_KIT_ROOT=/path/to/kos-agent-kit`;
- remote full KOS validation requires a separate reviewed distribution decision.

This is an explicit residual, not a claim that JSON syntax equals KOS validation.

## Local Commands

```bash
python3 -m unittest discover -s scripts/ci/tests -p 'test_*.py'
python3 scripts/ci/classify_changes.py --base <base-sha> --head <head-sha>
python3 scripts/ci/classify_changes.py --force-full --head <head-sha>   # seal intent
KOS_AGENT_KIT_ROOT=/path/to/kos-agent-kit \
  bash scripts/ci/run_lightweight_checks.sh <base-sha> <head-sha>
python3 scripts/ci/seal_run.py plan --tip <sha-or-ref>   # module → job table
```

A seal run states its intent instead of relying on a wide enough base:
`workflow_dispatch` takes `force_full=true`, and `classify-change` then selects
every job without reading a diff. `base_sha` stays available for ordinary
manual runs and can only narrow the range the downstream diff jobs look at.
Release seals must go through [`scripts/ci/seal_run.py`](kos/seal-run.md), which
dispatches `force_full=true`, verifies every required job actually executed
(`steps > 0`, success), and creates the annotated seal tag only when it did.

Workflow changes, classifier/checker scripts and unknown paths classify as `full`, so
this implementation must pass the full local/hosted suite before it is merge-ready.

## Branch Protection And Rollback

`main` had no branch protection when TD-016 entered Active. Enabling protection or
making `final-quality-gate` required is a separate Human-authorized operation. Observe
both a docs-only PR and a full PR before changing required checks.

Rollback restores the TD-016 single conditional `build-and-test` job, including
its extra Debug `build` step. The revert set is both
[`.github/workflows/swift6-quality.yml`](../.github/workflows/swift6-quality.yml)
and [`scripts/ci/verify_final_gate.sh`](../scripts/ci/verify_final_gate.sh) with
[`scripts/ci/tests/test_verify_final_gate.sh`](../scripts/ci/tests/test_verify_final_gate.sh).
The Gate script now takes nine arguments (`requires_full` third); restoring
only the YAML or only the script leaves a calling-convention mismatch. That
mismatch fail-closes the Gate (safe) but is not a working rollback. Do not use
workflow-level `paths-ignore` as a shortcut. During rollback use only the explicitly controlled tier matrix; KeyboardCore remains full.

## Revalidation Triggers

Revalidate this table when a new executable/build-input directory is added, files under
`docs/**` become executable inputs, job names or branch protection change, KOS Kit
distribution changes, or the release/local CI contract changes.

The classifier and final script are checked out from the proposed change itself. This is
acceptable while the workflow is advisory and unprotected, but it is not an independent
trust root. Before any required-check migration, TD-016 must add protected review or an
equivalent baseline-owned/external guard.

## Controlled code tiers

| Classification | Required heavy jobs |
|---|---|
| keyboard_ui_only | format-swift, test-app-keyboard, build-release |
| rimebridge_only | format-swift, test-rimebridge, test-app-keyboard, build-release |
| rimebridge_sync_only | rimebridge_only jobs and test-rime-sync-keychain |
| app_only | format-swift, test-app-keyboard, build-release |
| app_sync_only | app_only jobs and test-rime-sync-keychain |
| full | all six heavy jobs |

KeyboardCore, project files, CI scripts, workflows, empty, unknown and mixed classifications fail closed to full. Classification and lightweight checks precede the selected jobs; final-quality-gate always runs and requires success for selected jobs and skipped for unselected jobs. L1/L2 are development checks; L3 is the single pre-merge gate, reused by Quality and Publish only under the byte, base, dependency, environment and coverage conditions in [AI workflow](AI_WORKFLOW.md).
