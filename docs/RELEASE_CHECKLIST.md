# Release Checklist

> 端到端发版流程见 [RELEASE_SOP.md](RELEASE_SOP.md)；本文件是逐项验收字典，不复制流程步骤。

## Scope

This is the minimum release gate for the main App and Keyboard Extension. It does not certify App Store approval or replace release-specific risk review.

Documentation review for a release follows `docs/DOCUMENTATION_GOVERNANCE.md`; this checklist owns release evidence, not architecture rationale or historical status.

## Record Before Starting

- release commit/tag candidate;
- Xcode and Swift versions;
- iOS simulator and physical-device versions;
- pinned RIME artifact version and manifest digest;
- active schemas used for acceptance;
- known skipped checks with owner and reason.

Do not report a historical user/thread statement as current release evidence.

## Installed Version And Build Identity

The main-App About page (`PD-APP-ABOUT-001`) displays the **installed package**
`CFBundleShortVersionString` (marketing version) and `CFBundleVersion` (build).
It does not invent or increment those values.

| Field | Xcode setting | What testers see on About |
|---|---|---|
| Marketing version | `MARKETING_VERSION` | e.g. `1.0` |
| Build | `CURRENT_PROJECT_VERSION` | e.g. `1` on a Debug/Simulator install of the current project defaults |

Current repository defaults are `MARKETING_VERSION=1.0` and
`CURRENT_PROJECT_VERSION=1` for both the App and the Keyboard Extension. A
Debug or Simulator run therefore shows `1.0` and Build `1`. That is expected.

Public TestFlight and App Store identities are the values **written into that
upload package**, not the About-page code:

- App Store Connect requires `CFBundleVersion` to increase for every new
  upload of the same bundle ID. A new public-beta or production upload is a
  new candidate (56, 57, … after a prior `55`). Rebuild or build-number change
  requires new artifact mapping and release revalidation.
- App and Keyboard Extension in the same package must carry the same marketing
  version and the same build.
- Historical Build 55: git still recorded `CURRENT_PROJECT_VERSION=1`; the
  Store/Ad Hoc export carried `buildNumber=55`, so testers who installed that
  package saw `1.0 (55)` on About. The retained Archive metadata remaining
  `1.0 (1)` is a recorded provenance fact, not an About-page bug.
- A user-visible product release may raise `MARKETING_VERSION` (for example
  `1.0` → `1.1`) under a release Product Decision. Every such release still
  needs a unique increasing build.

- **Build numbering across marketing versions (Human 2026-12-08):** each new
  `MARKETING_VERSION` starts its first build at `CURRENT_PROJECT_VERSION = 1`
  (for example `1.0.6 (1)`); only a re-seal of the *same* marketing version
  increments the build (`1.0.5 (2)` … `1.0.5 (8)`). Build numbers therefore
  reset at a marketing-version boundary rather than carrying over.

Record the frozen marketing version and build of the exact upload package in
the release acceptance record. This section does not authorize TestFlight
upload, external assignment, or App Store production submission.

## Minimum Acceptance Matrix

For the current development phase, record results for:

- the current primary physical development device;
- the current development iOS version on that device;
- one available iOS Simulator used consistently for automated tests.

This is intentionally a minimum matrix, not a compatibility claim. Expand it before broader TestFlight distribution or App Store submission.

## TestFlight Debt And Risk Decision

The following unresolved contracts must be classified for the exact TestFlight scope before the release decision. “Accepted risk” is permitted only for a narrowly scoped internal TestFlight build with explicit approval from the human product/release owner; an agent, domain owner or test owner cannot accept the risk. Record the decision, owner, scope, evidence, expiry and follow-up in the release acceptance record, and link the relevant `TECH_DEBT.md` item or ADR. Release-relevant limitations must also be recorded in `CHANGELOG.md`.

| Item | Default decision before TestFlight | Allowed exception | Required record |
|---|---|---|---|
| TD-003 Extension performance baseline | **Blocker** for broader external TestFlight because regressions cannot be evaluated without comparable evidence. | **Accepted risk** only for a limited internal build after collecting current-device cold-start, representative key-path, candidate and memory evidence with no unexplained regression. It is not `not applicable` to an Extension release. | Release acceptance record + TD-003 link + human approval + evidence location/expiry. |
| TD-004 Full Access degradation matrix | **Blocker** for external testing that claims setup/degradation is self-diagnosing or includes Full Access off/on coverage. | **Scoped skip** only when the build is explicitly limited to testers instructed to enable Full Access and no claim is made about degraded behavior; otherwise a limited internal build requires explicit accepted-risk approval. | Release acceptance record + tested access scope + tester constraint + TD-004 link + human approval when risk is accepted. |
| TD-005 crash/jetsam/symbolication handbook | **Blocker** for broader external TestFlight until the exact archive/dSYM is retained **and** the current physical-device collection/classification flow has been exercised. The procedure is [`CRASH_JETSAM_SYMBOLICATION.md`](CRASH_JETSAM_SYMBOLICATION.md). | **Accepted risk** only for a limited internal build when the exact archive and dSYM are retained and a named owner can collect device/Organizer reports despite an unexercised path. It is not `not applicable` to an Extension release. | Release acceptance record + archive/dSYM location + report owner + handbook run receipt + TD-005 link + human approval/expiry when risk is accepted. |
| TD-002 active-Extension user-dictionary access | **Blocker** when external testing includes restore/reset while the Keyboard Extension may be writing, or when the release claims that concurrent operation is safe. ADR 0005's verified pre-operation recovery backup is implemented; it does not close cross-process coordination. | **Scoped operating constraint** only for manual main-App restore/reset with the keyboard closed, explicit tester instructions, and no concurrent-safety claim. Background/automatic restore or an unbounded concurrent test scope requires TD-002 closure. | Release acceptance record + ADR 0005/TD-002 links + exact UI/test scope and tester constraint + Product Gate decision; record the user-visible limitation in `CHANGELOG.md`. |

An unexplained omission is neither a scoped skip nor an accepted risk and blocks TestFlight. `Not applicable` may be used only when repository evidence proves the affected capability is absent from the release artifact; the reason and evidence must be recorded in the same acceptance record.

## TestFlight Upload And Distribution Separation

Uploading an exact, externally eligible build to App Store Connect is not the
same action as assigning it to testers or submitting it for TestFlight App
Review. A release-specific Product Decision may allow an **upload-only** action
before external-candidate gates close, provided all of the following remain
true:

- the exact commit/tag/version/build and upload package are frozen and verified;
- the package is eligible for external TestFlight and is not marked Internal
  Only;
- upload, internal preflight, external-group assignment and Beta Review are
  separately authorized and separately recorded;
- unresolved device/debt gates remain open and the uploaded build is not made
  available to testers until their owning decision permits it;
- any rebuild or build-number change creates a new candidate identity and
  requires new artifact mapping and release revalidation.

Prefer uploading the already verified App Store package when preserving the
frozen build identity. Changing a Cloud workflow and rebuilding is not an
identity-preserving substitute merely because it uses the same source commit.

## Release Tags And Xcode Cloud Workflows

- Two Xcode Cloud workflows exist (Human statement, 2026-11-14; not re-checked in Xcode Cloud): "Release → TestFlight" starts on tags named `testflight/<version>-<yyyymmdd>` and distributes as TestFlight (Internal Testing Only); "Release → App Store" starts on tags named `appstore/<version>-<yyyymmdd>`, distributes as App Store Connect and posts the build to the TestFlight internal group "Internal Smoke".
- A build to be submitted for App Review must come from the `appstore/*` workflow. A build produced by a workflow set to TestFlight (Internal Testing Only) is greyed out in the App Store Connect "Add Build" dialog (observed 2026-11-14 for builds 201 and 202; Human screenshot) and became selectable only after the distribution setting was changed to App Store Connect and the workflow rebuilt (build 203; Human statement).
- Xcode Cloud is for release builds only; real-device checks of a pull request use a local Xcode build (Human statement, 2026-11-06).
- Before pushing any release tag, record the target commit's `push` CI run on `main` and require its conclusion to be `success`. Reason: on 2026-11-14 the tag `testflight/1.0-20261114` was pushed while the `push` run 43555810166 for `fb46eee7cad507a43bb42608e4be01787c6ea052` had concluded `failure`; the pull request's own CI had been green (RELEASE-20261114 report).
- Release packages record the Human's own words authorizing the release in `PM-LOG/human-statements-<date>.md`, not only in the package text.

## Incremental Release Evidence And Candidate Promotion

每次新上传前先生成发布验证计划，而不是按 build number 机械重跑所有历史矩阵。
首次正式外部候选要在 plan 命令中显式加入 `--first-external-candidate`，并让
external receipt 使用该 verified baseline plan；后续 external receipt 必须引用上一份
已验证 receipt。两条路径都缺失时命令 fail closed。之后的候选继续按变更路径和触发器选择档位：

1. 用 scripts/release/release_evidence.py plan 计算相对基线的变更路径；
2. 普通改动使用 delta，只补直接修改路径和受影响功能；
3. 键盘、RIME、生命周期、性能/崩溃、Full Access 或 App Group 边界使用
   triggered；
4. 首次外部候选、工具链/权限/支持矩阵/产物闭包变化，或无法安全分类时使用
   baseline；
5. release profile 只决定发布证据范围，不改变现有 CI 分类。源码或工程改动仍
   必须执行 CI full 门禁。

最小命令路径如下；`<base-sha>` 应是本次候选的已核对基线，`HEAD` 可替换为
实际候选提交：

下面的 plan 命令适用于日常 Beta 和后续外部候选；首次正式外部候选请在同一命令的
`--head HEAD` 后追加 `--first-external-candidate`。首次 external receipt 不能再传
previous receipt；后续 external receipt 则必须传 `--previous-external-receipt`。

~~~bash
python3 scripts/release/release_evidence.py plan \
  --base <base-sha> --head HEAD \
  --output /tmp/release-validation-plan.json

python3 scripts/release/release_evidence.py receipt \
  --plan /tmp/release-validation-plan.json \
  --kind daily_beta --candidate-id <candidate-id> \
  --archive <archive-path> --package <upload-package-path> \
  --behavior-contract <behavior-contract> \
  --device-model <device-model> --os-version <os-version> \
  --evidence-file <main-app-export.json> \
  --output /tmp/daily-beta-receipt.json

# 首次 external：先用同一基线重新生成带 marker 的 plan
python3 scripts/release/release_evidence.py plan \
  --base <base-sha> --head HEAD --first-external-candidate \
  --output /tmp/first-external-validation-plan.json

python3 scripts/release/release_evidence.py receipt \
  --plan /tmp/first-external-validation-plan.json \
  --kind external_candidate --candidate-id <candidate-id> \
  --archive <archive-path> --package <upload-package-path> \
  --behavior-contract <behavior-contract> \
  --device-model <device-model> --os-version <os-version> \
  --output /tmp/external-candidate-target.json

# 后续 external：改用上一份已验证的 external receipt
python3 scripts/release/release_evidence.py receipt \
  --plan /tmp/release-validation-plan.json \
  --kind external_candidate --candidate-id <candidate-id> \
  --previous-external-receipt /tmp/previous-external-receipt.json \
  --archive <archive-path> --package <upload-package-path> \
  --output /tmp/external-candidate-target.json

python3 scripts/release/release_evidence.py promote \
  --source /tmp/daily-beta-receipt.json \
  --target /tmp/external-candidate-target.json \
  --output /tmp/external-candidate-promotion.json
~~~

正式外部候选必须先为该 build 生成 receipt；首次候选用带 verified baseline marker 的
plan，后续候选用 `--previous-external-receipt /tmp/previous-external-receipt.json`。
再将该 external receipt 作为 `--target` 传给 promote。省略 target 的 promotion 只
产生 `pending_artifact_match` 记录，不会形成 current-proof 或总体通过；有新 build
时，旧 Beta 证据只能标记为 comparator，并保留当前 delta、外部资格、独立 Quality
review、Product Gate 与 Release Pass 的待办。

日常 Beta 证据可以沿用到正式外部候选，但必须记录复用角色：

- 五个最小 identity 字段（source commit、version、build、archive SHA-256、package
  SHA-256）完整一致，并且行为合同、validation profile、候选/版本/构建绑定、设备/系统、
  evidence contract 和 30 天 freshness 全部一致：可标记为 current-proof；
- 新 build、身份字段未完整核对或只证明同一合同：只能标记为 comparator，并补做
  当前 delta；
- 身份不一致、未知、失败、未定或未执行的证据：不得作为当前证明。

无论复用角色如何，external candidate readiness、独立 Quality review、Product Gate
和 Release Pass 都要分别记录。Main App Diagnostics 的发布证据页面只保存内容无关的
有限结果，不代替 CI、真机、签名、App Store Connect 或人类门禁。

实现入口和字段语义见
[RELEASE-EVIDENCE-PROMOTION-001 Assignment](assignments/release-evidence-promotion-001.md)、
[ADR 0035](architecture/decisions/0035-release-evidence-accumulation-and-promotion.md)
[ADR 0035 acceptance Product Decision](product-decisions/ADR-0035-ACCEPT-authorization.md)
及 [外部公测复盘建议稿](kos/kos-improvement-suggestions-public-beta-release-2026-09-13.md)。
ADR 0035 已正式采纳为 binding architecture decision；它仍是有界发布证据合同，
不自动授予 Quality、Product、Release、设备或外部动作权限。

## Repository And Artifacts

- [ ] Working tree contains only intended release changes.
- [ ] `git diff --check` passes.
- [ ] No `.bak`, `.DS_Store`, generated archives or credentials are included.
- [ ] `bash scripts/ensure_rime_vendor.sh verify` passes.
- [ ] `config/rime-vendor-manifest.env` matches the documented pinned release.
- [ ] Licenses for project code, librime, OpenCC and downloadable schemes are present and user-facing acceptance remains correct.

## Automated Verification

**Pre-merge / ship gate:** Agent and Human release owners should run the **local CI door** in [`AGENTS.md`](../AGENTS.md) §「本地 CI 门禁」 before treating a PR as merge-ready. That suite mirrors `.github/workflows/swift6-quality.yml` (format + KeyboardCore + RimeBridgeTests + full app scheme test + Release build). Prefer destination `iPhone 17 Pro` when available.

Remote selection follows [`CI_CHANGE_CLASSIFICATION.md`](CI_CHANGE_CLASSIFICATION.md):
`classify-change`、`lightweight-checks` 与 `final-quality-gate` 始终运行；只有严格
docs/KOS allowlist 才允许全部 heavy jobs 为 `skipped`。workflow、分类脚本和未知路径
必须 full。CI 分级不替代本清单中的真机、性能、签名、TestFlight 或 Release Gate。

## KOS Release-Evidence Incremental Validation

For newly opted-in `kos.release-evidence` records, rerun the evidence that the changed
surface can affect and reuse only exact, still-fresh, candidate-bound evidence. The
project adapter and fixed matrix are documented in
[`release-evidence-profile.md`](kos/release-evidence-profile.md). The evaluator clock is
always explicit; never infer `as_of` from a local wall clock in a release receipt.

```bash
python3 scripts/release/run_kos_release_evidence_fixtures.py \
  --kos-kit-root <pinned-kos-agent-kit> \
  --work-dir <bounded-local-fixture-output> \
  --output <fixture-report.json>
```

The release-evidence delta profile and repository CI tier are independent. A small
Main-App change may rerun only its changed/affected claim fixtures, but it remains CI
`full`; a docs-only CI result does not waive release, device, performance, signing or
human gates. The release-evidence docs-only allowlist is intentionally limited to
`docs/RELEASE_CHECKLIST.md`; Profile, KOS machine-state, Assignment, Authorization,
product-decision and architecture-decision changes are release-validation dependencies
and force `full`/stop behavior even though the repository CI classifier may label their
`docs/**` or `.kos/**` path `docs_only`. Candidate/profile/source/privacy/promotion/freshness/schema/
evaluator changes empty the reuse set. The concrete
`Universe Keyboard/Services/ReleaseEvidenceStore.swift` Main-App source-owner path is
also a release dependency and forces `full`/no reuse. Every delta plan must retain its
`base_sha`/`head_sha` binding; equal heads with a non-empty surface and duplicate or
ambiguous surfaces fail closed. Delivery and final-validation changes require fresh
P-01 or D-01 owner receipts and stop before current-proof/publication claims. Daily Beta
evidence may seed the external-candidate record only after exact identity, freshness,
claim/coverage binding and promotion-history checks; a first-target baseline must be an
explicit `review-record` receipt object, never a Boolean presence flag. External
delivery, Beta Review and Product/Release authority remain separate.

The fixture runner first verifies the pinned Kit implementation/adoption commits, clean
worktree, candidate tree digest and the three semantic source digests. The fixture report
records each case ID, exact evaluator command, explicit `--as-of`, stdout/stderr, exit
code and non-claim. For the UK-005 P1-A implementation, `REP-Q-01` and
candidate-bound hosted provenance are closed by the [closure receipt](evidence/kos-release-evidence-implementation-001-p1-rep-q-01-hosted-provenance-2026-09-15.md),
which binds the exact Main-App source-owner identity and same-head hosted CI relation for
that candidate. This closes the implementation/source-owner identity boundary for that
candidate only; it does not establish P-01/D-01 facts, current external-candidate
readiness, Product Gate, Quality/Release Pass, App Store Connect, TestFlight or
publication readiness.

The earlier 2026-09-14 [`Needs work` exact-digest review](reviews/KOS-RELEASE-EVIDENCE-IMPLEMENTATION-001-p1-architecture-remediation-exact-digest-review-2026-09-14.md)
remains a historical result for its older package digest and does not supersede the later
closure receipt. For any new or changed candidate, missing, unknown, stale or unbound
source/candidate/provenance remains comparator, pending or inconclusive under the Profile;
revalidation triggers require a new exact package and applicable review. Any
`current-proof` result is a derived contract classification only; it is not an upload
authorization, Beta Review submission, Product Gate, Quality Gate, Release Pass or App
Store publication.

For clarity, this checklist update itself changes `docs/RELEASE_CHECKLIST.md`, one of the
six files in the historical UK-005 P1-A package. It therefore produces a new package
digest; neither the historical exact-digest review nor the later closure receipt
automatically covers this changed package. Keep any `current-proof` reuse pending until a
new exact-digest review binds the resulting package.

Minimal command set (same intent as CI; fill destination if the default simulator is missing):

```bash
swift test --package-path Packages/KeyboardCore

DEST='platform=iOS Simulator,name=iPhone 17 Pro'

xcodebuild -project "Universe Keyboard.xcodeproj" \
  -scheme "RimeBridgeTests" -configuration Debug \
  -destination "$DEST" \
  CODE_SIGNING_ALLOWED=NO SWIFT_VERSION=6.0 \
  SWIFT_STRICT_CONCURRENCY=complete \
  SWIFT_SUPPRESS_WARNINGS=NO SWIFT_TREAT_WARNINGS_AS_ERRORS=YES test

xcodebuild -project "Universe Keyboard.xcodeproj" \
  -scheme "Universe Keyboard" -configuration Debug \
  -destination "$DEST" \
  CODE_SIGNING_ALLOWED=NO SWIFT_VERSION=6.0 \
  SWIFT_STRICT_CONCURRENCY=complete \
  SWIFT_SUPPRESS_WARNINGS=NO SWIFT_TREAT_WARNINGS_AS_ERRORS=YES test

xcodebuild -project "Universe Keyboard.xcodeproj" \
  -scheme "Universe Keyboard" -configuration Release \
  -destination "$DEST" \
  CODE_SIGNING_ALLOWED=NO SWIFT_VERSION=6.0 \
  SWIFT_STRICT_CONCURRENCY=complete \
  SWIFT_SUPPRESS_WARNINGS=NO SWIFT_TREAT_WARNINGS_AS_ERRORS=YES build
```

Discover simulators with `xcrun simctl list devices available` if `iPhone 17 Pro` is not installed. Do not hardcode or publish test counts. Preserve the command result and failing test names as evidence.

## Main App Acceptance

- [ ] Fresh launch and keyboard-enablement guide are usable.
- [ ] Full Access explanation remains accurate.
- [ ] Built-in schema can be prepared and deployed. Deployment success also requires a usable librime identity; nil, blank, `(no api)` or `(unknown)` leaves deployment pending. (PR #139; `CHANGELOG.md:69`; `docs/assignments/typo-correction-002-f01-remediation-001.md`.)
- [ ] `rime_ice` download/install/license/deploy path succeeds when included in the release scope.
- [ ] Simulator keyboard behavior evidence records the selected device/OS/UDID, uses a normally signed runtime installation, confirms App Group availability, confirms the intended scheme is installed/healthy/current, and confirms the extension is enabled and switchable before typing.
- [ ] Scheme switch, redownload/update and uninstall states are coherent.
- [ ] Candidate count, simplification, fuzzy pinyin and advanced-input changes mark/apply deployment correctly. An unavailable librime identity leaves deployment pending rather than marking success. (PR #139; `CHANGELOG.md:69`; `docs/assignments/typo-correction-002-f01-remediation-001.md`.)
- [ ] User-dictionary learning switch, backup, restore and reset behave correctly for supported schemas.
- [ ] Diagnostics can filter, refresh, copy and clear without exposing private host text.
- [ ] Global operation toast survives navigation and duplicate actions are guarded.
- [ ] Typing Intelligence covers disabled, empty, active and safe-error states.
- [ ] Today/7-day/30-day/all-time totals, trend, composition and streak match controlled fixtures.
- [ ] Typing Intelligence enable/disable is explicit and clear permanently removes local aggregates.
- [ ] Privacy & Data copy matches current behavior, bundled manifests and App Store privacy answers.
- [ ] Post-commit continuation is default-on, can be disabled, and its privacy copy states that context is process-local and not stored.
- [ ] RIME sync covers unconfigured, configured, syncing, success, authentication failure, wrong-key, conflict and folder-access states.
- [ ] WebDAV setup rejects non-HTTPS remote servers except loopback test addresses and never exposes credentials in UI feedback or logs.
- [ ] Local-folder sync survives relaunch through a valid security-scoped bookmark, or provides actionable reselection when access is revoked.
- [ ] Recovery code export/import decrypts the same profile; a wrong key or modified ciphertext fails closed without overwriting local settings.
- [ ] Disconnect and remote-delete actions have distinct confirmation copy and verified effects.
- [ ] RIME standard-sync confirmation plainly states that user-dictionary snapshots and YAML/TXT backups are not encrypted by Universe Keyboard.
- [ ] Standard sync is unavailable for WebDAV-only configuration. The first standard sync requires explicit confirmation; later automatic maintenance is only scheduled by the containing App's permitted background task, never by launch, foregrounding or the Keyboard Extension.
- [ ] With the keyboard closed, standard sync writes a valid `installation.yaml` `sync_dir`, generates a safe device ID, and completes a librime snapshot merge without copying live `*.userdb*` files.
- [ ] A compatible desktop RIME frontend using the same folder can observe the expected per-device sync layout; an incompatible frontend is reported as unsupported rather than assumed compatible.

## Keyboard Acceptance On A Physical Device

- [ ] Enable the extension and Full Access; record device and OS.
- [ ] When physical performance evidence requires typing through the
  third-party keyboard, follow the Human-input/content-free-log procedure in
  `PERFORMANCE_BASELINE.md`; do not substitute coordinate-driven XCTest,
  Computer Use typing or guessed tap positions. Record manual cadence as a
  confound and keep deterministic automation in unit/controller/RimeBridge
  layers.
- [ ] After a fresh install or Extension process restart, select Universe Keyboard and type continuously; it must remain selected without hanging, crashing or automatically falling back to the system keyboard. （PR #213 后行为未在文档中说明，验收时需确认（UNKNOWN）；出处：PR #213；`docs/assignments/input-reliability-delivery-001.md`，不据提交标题推断新行为。）
- [ ] First presentation creates a working session without deploying.
- [ ] Chinese and English basic input, page/mode switching, Shift/Caps Lock and Return labels work.
- [ ] Inline preedit underline appears and clears after candidate, Space and Return commits.
- [ ] Return commits raw input for segmented preedit; no duplicate text remains.
- [ ] Delete edits composition first and Partial Commit restore matches its documented contract. If affine Partial Commit checkpoint restoration fails, retain the selected prefix and revoke candidate/paging authority; Delete cancels the unconfirmed remainder, and a new Chinese key permits only one fresh recovery. (PR #215; `CHANGELOG.md:59`; `docs/assignments/input-reliability-delivery-003.md`.)
- [ ] Chinese nine-key ordinary Delete follows visible pinyin characters: `tou → to → t → empty`; it must not jump through candidate completions such as `tong → ta`. Repeat separately with an explicit segmented selection to confirm its focus-restore contract is unchanged. Also confirm that short Delete preserves already presented unconfirmed pinyin history and continuous retyping keeps digit slots and Path consistent without inventing confirmation; the exact example above still needs current-candidate confirmation (UNKNOWN). (PR #215; `CHANGELOG.md:58`.)
- [ ] Candidate horizontal paging, near-edge fetch and expanded panel remain stable. The current 46 pt compact header and Continuous Candidate Surface retain partial candidates, a reading anchor and expansion from the original candidate row; real-device appearance/animation/material/VoiceOver remain acceptance work. (PR #216; `CHANGELOG.md:36-39,44,50-51`.) （PR #214 后行为未在文档中说明，验收时需确认（UNKNOWN）；出处：PR #214；`docs/assignments/input-reliability-delivery-002.md`，不据提交标题推断新行为。）
- [ ] Chinese nine-key: path row starts at 0 pt in a confirmed new idle presentation, expands to 34 pt on the first composition/Path/Partial Commit/Recovery and stays expanded after commit, delete-to-empty and refresh; reset only on the next presentation after explicit completion and window detachment (PR #217; `CHANGELOG.md:31-32`); compact paths ≤ 5 single-line labels; pressing `MNO` displays `m / n / o`, and fresh `MNO → GHI` displays `mi / ni / m / n / o` with no selected item. Long multi-syllable comments (e.g. `ni xian zai`) never appear as one compact cell.
- [ ] Chinese nine-key path direct tap: tapping a first-syllable choice (e.g. `ni`) once confirms and advances to the next syllable set when remaining digits exist; no second tap required. Host text is never path-committed.
- [ ] Chinese nine-key long segmented input: reproduce the reported `xian → zai → you` progression with a long remaining composition; the next focus searches beyond the initial ranked page and retains all bounded live-authorized branches (maximum 5). If RIME genuinely authorizes only one item, it remains unselected—no implicit selection, confirmation, or advance. Verify Delete reversibility and record key/confirm latency.
- [ ] Chinese nine-key Partial Commit remainder: after selecting a shorter candidate (e.g. `你好` from `nihaoya`), marked text shows comment-preferred remainder (`你好ya`), not raw digits (`你好92`); path bar rebuilds from remaining digits only. During checkpoint-recovery failure, the recovery notice uses the existing candidate row and blocks invalid candidate, Path, expand and submit controls. (PR #215; `CHANGELOG.md:59-60`.)
- [ ] Chinese nine-key long Partial Commit: type `toutoumaiqiule`, choose `偷偷买`, and verify marked text contains no digits (including spaced forms such as `748 53`), remaining provenance is `qiu…`, and Path Bar includes `qiu`-authorized choices rather than `t / u / v` from an earlier key group. Check the recovery notice and invalid-control blocking on this path; the changelog does not establish full live-native coverage. (PR #215; `CHANGELOG.md:59-60`; `docs/assignments/input-reliability-delivery-003.md`.)
- [ ] Across first input, candidate re-rank, Partial Commit, Delete, session fallback/recovery and page/language changes, internal T9 digits never appear in host marked text. When no comment exists, blank/retained safe spelling is acceptable; guessed letters are not. The related finalization paths prevent internal T9 digits from being committed; this documented intent is not evidence that all paths have passed. (PR #215; `CHANGELOG.md:60`.)
- [ ] Chinese nine-key **选拼音**: before first press no label is highlighted; first press selects `m`, next presses select `n`, `o`, then wrap to `m`; the selected label uses the preferred-candidate inverse-color rounded highlight and VoiceOver reports the selected state/current value. The control never opens the predecessor path panel and never confirms/advances a segment by itself. （PR #214 后行为未在文档中说明，验收时需确认（UNKNOWN）；出处：PR #214；`docs/assignments/input-reliability-delivery-002.md`，不据提交标题推断新行为。）
- [ ] Chinese nine-key segmented focus: select `n`, press `GHI`, verify `m / n / o` remains and `n` stays selected; tapping an unselected sibling changes only the tentative value; tapping selected `n` advances to unselected `g / h` and never exposes fallback-only `i`. （PR #214 后行为未在文档中说明，验收时需确认（UNKNOWN）；出处：PR #214；`docs/assignments/input-reliability-delivery-002.md`，不据提交标题推断新行为。）
- [ ] Chinese nine-key **选定**: active T9 composition retitles space to `选定`; tapping it commits the highlighted/first Chinese candidate and does not advance pinyin focus. Delete from `n4` restores `m / n / o` with `n` selected. （PR #214 后行为未在文档中说明，验收时需确认（UNKNOWN）；出处：PR #214；`docs/assignments/input-reliability-delivery-002.md`，不据提交标题推断新行为。）
- [ ] Each `m → n → o → m` selection displays that exact value as host marked text, even when the highlighted/first RIME candidate comment contains a longer full pinyin; a failed cycle restores the previous marked value and highlight. （PR #214 后行为未在文档中说明，验收时需确认（UNKNOWN）；出处：PR #214；`docs/assignments/input-reliability-delivery-002.md`，不据提交标题推断新行为。）
- [ ] Chinese nine-key precise path: direct tap and cycle both narrow Chinese candidates without host-committing letters; continue typing/delete/re-select works; mixed raw (e.g. after refine + digit) never leaks via Space/Return without candidates. （PR #214 后行为未在文档中说明，验收时需确认（UNKNOWN）；出处：PR #214；`docs/assignments/input-reliability-delivery-002.md`，不据提交标题推断新行为。）
- [ ] Multi-key path bar degrades safely when compatible RIME comments are empty; basic digit T9 input still works and stale single-key choices do not survive new input, Delete, commit, page/language, visibility, fallback, or recovery.
- [ ] Switching host apps discards unfinished composition and starts clean on return.
- [ ] Killing/relaunching the Extension creates a fresh session from deployed data. （PR #213 后行为未在文档中说明，验收时需确认（UNKNOWN）；出处：PR #213；`docs/assignments/input-reliability-delivery-001.md`，不据提交标题推断新行为。）
- [ ] Session recovery does not invoke deployment or block a key event with file work. （PR #213 后行为未在文档中说明，验收时需确认（UNKNOWN）；出处：PR #213；`docs/assignments/input-reliability-delivery-001.md`，不据提交标题推断新行为。）
- [ ] Light/dark mode, VoiceOver, Dynamic Type and compact keyboard height remain usable. Include user-adjustable keyboard row height and candidate font size, while retaining the documented default geometry; use the new Changes Since Build 132 checks below. (PR #234/#236; `CHANGELOG.md:5-6,16-19`; `docs/product-decisions/UI3-CANDIDATE-FONT-SIZE-001-product-contract.md` §8; `docs/product-decisions/UI4-KEYBOARD-HEIGHT-001-product-contract.md` §10.)
- [ ] Key sound/haptic settings refresh and do not double-fire.
- [ ] Typing Intelligence counts candidate, Space, Return, direct key, direct text and Emoji commits exactly once.
- [ ] Marked-text updates, Delete and visibility abandonment do not increment statistics.
- [ ] Full Access off keeps basic typing usable and does not claim shared statistics are active.
- [ ] Extension process death loses at most a bounded pending batch and resumes from a valid snapshot.
- [ ] In Chinese mode, `吃了 -> 吗 -> ？` works through the normal candidate bar and each selection inserts text exactly once.
- [ ] Active composition hides continuation items; newline, host Delete, English mode, visibility change and disabling the setting prevent stale suggestions.
- [ ] Unknown suffixes safely show no continuation, and continuation items do not expose RIME paging/selection-reference behavior.
- [ ] The current synthetic quality benchmark passes, including its registered Top-3, reviewed Top-1 and ambiguous-suffix suppression fixtures, and its result is not reported as real-user coverage or acceptance-rate evidence.
- [ ] The bundled continuation resource passes size, entry-count, length, duplicate and suggestion-count validation.

## Changes Since Build 132

本节条目均待本次候选验收，不引用历史通过替代本次证明；涉及完全访问的新增条目只在开启完全访问时验收（TD-004 有范围的跳过，依据本文件 TD-004 行），不声称关闭时的表现。

- [ ] UI-3：默认档的候选词、组字拼音、提示字号与字重和栏高逐项保持原状，留测试与真机照片。（来源：PR #236；`docs/product-decisions/UI3-CANDIDATE-FONT-SIZE-001-product-contract.md` §8。）
- [ ] UI-3：固定档 13–22 在候选栏与展开面板生效，组字拼音比候选小 2，26 键与九宫格一致。（来源：PR #236；`docs/product-decisions/UI3-CANDIDATE-FONT-SIZE-001-product-contract.md` §8。）
- [ ] UI-3：最大档 22 下，26 键与九宫格各用最长真实候选（含长词/短语）检查：不换行、不挤按键、不改变栏高，只截断候选尾部且仍可点按。（来源：PR #236；`docs/product-decisions/UI3-CANDIDATE-FONT-SIZE-001-product-contract.md` §8。）
- [ ] UI-3：保存后杀掉 App 再打开，键盘下次出现时采用新档位，不先闪现旧字号。（来源：PR #236；`docs/product-decisions/UI3-CANDIDATE-FONT-SIZE-001-product-contract.md` §8。）
- [ ] UI-3：只在完全访问开启时验收设置生效；读不到值时回退默认档；本次不声称完全访问关闭时的表现（TD-004 有范围的跳过，依据本文件 TD-004 行）。（来源：PR #236；`docs/product-decisions/UI3-CANDIDATE-FONT-SIZE-001-product-contract.md` §8。）
- [ ] UI-3：确认渲染与测量同源，KEYBOARD_VALUES / UI_STYLE_GUIDE 同步，现有测试通过且未放宽 TD-020 相关测试。（来源：PR #236；`docs/product-decisions/UI3-CANDIDATE-FONT-SIZE-001-product-contract.md` §8。）
- [ ] UI-3：系统“更大字体”开启时默认档仍跟随并封顶 28，固定档不随系统变化；模拟器可测，真机复核一次。（来源：PR #236；`docs/product-decisions/UI3-CANDIDATE-FONT-SIZE-001-product-contract.md` §8。）
- [ ] UI-4：没有保存值时，默认高度逐项保持原状，留测试与真机照片。（来源：PR #234；`docs/product-decisions/UI4-KEYBOARD-HEIGHT-001-product-contract.md` §10；`docs/assignments/ui4-height-001.md` Exit evidence。）
- [ ] UI-4：调节态按键与删除键均不能输入，留日志或测试证据；重置、取消、确定、拖动符合产品决定第 3 节。（来源：PR #234；`docs/product-decisions/UI4-KEYBOARD-HEIGHT-001-product-contract.md` §10；`docs/assignments/ui4-height-001.md` Exit evidence。）
- [ ] UI-4：保存后杀掉 App 再打开仍使用新高度，下次出现时不先闪现默认高度。（来源：PR #234；`docs/product-decisions/UI4-KEYBOARD-HEIGHT-001-product-contract.md` §10；`docs/assignments/ui4-height-001.md` Exit evidence。）
- [ ] UI-4：本次只在完全访问开启时验收调节与保存；不声称关闭时的表现（TD-004 有范围的跳过，依据本文件 TD-004 行）。（来源：PR #234；`docs/product-decisions/UI4-KEYBOARD-HEIGHT-001-product-contract.md` §10；`docs/assignments/ui4-height-001.md` Exit evidence。）
- [ ] UI-4：竖横屏封顶按产品决定第 5 节生效，夹低不写回；九宫格组字含路径栏满足封顶，宿主压缩时不裁按键、不使候选栏出屏。（来源：PR #234；`docs/product-decisions/UI4-KEYBOARD-HEIGHT-001-product-contract.md` §10；`docs/assignments/ui4-height-001.md` Exit evidence。）
- [ ] UI-4：逐一保留确定、取消、离开页面、切换键盘、窗口消失的退出证据，核对产品决定第 7 节同一标记不重入要求；已有有限去重边界仍见 Assignment，不外推永久保证。（来源：PR #234；`docs/product-decisions/UI4-KEYBOARD-HEIGHT-001-product-contract.md` §10；`docs/assignments/ui4-height-001.md` Exit evidence。）
- [ ] UI-4：现有测试通过，TD-020 相关测试不被放宽，KEYBOARD_VALUES 已同步。（来源：PR #234；`docs/product-decisions/UI4-KEYBOARD-HEIGHT-001-product-contract.md` §10；`docs/assignments/ui4-height-001.md` Exit evidence。）
- [ ] UI-4：记录下限 40pt 的真机手测。（来源：PR #234；`docs/product-decisions/UI4-KEYBOARD-HEIGHT-001-product-contract.md` §10；`docs/assignments/ui4-height-001.md` Exit evidence。）
- [ ] UI-1：核对 26 键 / 九键的 46pt 紧凑候选行、56pt 操作区、22pt 图标、viewport 裁剪及不侵入候选的操作区命中，保留展开/关闭、滚动分页与恢复阻断。（来源：PR #216；`CHANGELOG.md:36-39,43-45,50-52`。）
- [ ] UI-1：核对部分可见候选、阅读锚点、展开后的前后浏览、未拖动原偏移恢复与拖动后的阅读位置回传；展开面板从原候选栏位置开始。（来源：PR #216；`CHANGELOG.md:36-39,43-45,50-52`。）
- [ ] UI-1：真机外观、宿主留白、动画、材质与 VoiceOver 仍待 Human 验收；核对系统材质及降低透明度兜底，不把进程内 UIKit 结果当成真机验收。（来源：PR #216；`CHANGELOG.md:36-39,43-45,50-52`。）
- [ ] UI-2：标点面板后首次按键立即显示路径。（来源：PR #217；`docs/evidence/keyboard-t9-adaptive-row-001/acceptance-20261021/human-acceptance.md:10-16`（历史 Human 观察，不是本候选通过证明）；`CHANGELOG.md:24-26,31-32`。）
- [ ] UI-2：颜文字面板后首次按键立即显示路径。（来源：PR #217；`docs/evidence/keyboard-t9-adaptive-row-001/acceptance-20261021/human-acceptance.md:10-16`（历史 Human 观察，不是本候选通过证明）；`CHANGELOG.md:24-26,31-32`。）
- [ ] UI-2：第二键与连续输入正常。（来源：PR #217；`docs/evidence/keyboard-t9-adaptive-row-001/acceptance-20261021/human-acceptance.md:10-16`（历史 Human 观察，不是本候选通过证明）；`CHANGELOG.md:24-26,31-32`。）
- [ ] UI-2：快速输入并删除至空，无异常或崩溃。（来源：PR #217；`docs/evidence/keyboard-t9-adaptive-row-001/acceptance-20261021/human-acceptance.md:10-16`（历史 Human 观察，不是本候选通过证明）；`CHANGELOG.md:24-26,31-32`。）
- [ ] UI-2：Sticky 行的提交、删除与复位正常。（来源：PR #217；`docs/evidence/keyboard-t9-adaptive-row-001/acceptance-20261021/human-acceptance.md:10-16`（历史 Human 观察，不是本候选通过证明）；`CHANGELOG.md:24-26,31-32`。）
- [ ] UI-2：隐藏、重新唤醒、切换布局与旋转正常。（来源：PR #217；`docs/evidence/keyboard-t9-adaptive-row-001/acceptance-20261021/human-acceptance.md:10-16`（历史 Human 观察，不是本候选通过证明）；`CHANGELOG.md:24-26,31-32`。）
- [ ] UI-2：面板、遮罩、路径触控与阅读位置正常；核对空闲 0pt / 首次组字展开 34pt 后 Sticky 的当前行为，真实集成动态高度与动画仍须 Human 复验。（来源：PR #217；`docs/evidence/keyboard-t9-adaptive-row-001/acceptance-20261021/human-acceptance.md:10-16`（历史 Human 观察，不是本候选通过证明）；`CHANGELOG.md:24-26,31-32`。）
- [ ] 恢复提示：恢复提示占用现有候选行，阻断失效候选、Path、展开与提交控件；相关终结路径不使内部 T9 数字上屏。（来源：PR #215；`CHANGELOG.md:60`。）

## RIME, Lua And OpenCC

OpenCC current integration ownership is defined in
[`architecture/opencc-integration.md`](architecture/opencc-integration.md); this checklist owns release evidence only.

- [ ] `luna_pinyin` and `rime_ice` (when shipped) produce representative candidates.
- [ ] Active schema survives fresh keyboard process creation. The containing App must first establish successful deployment with a usable librime identity; nil/blank/sentinel identity stays pending, not successful. (PR #139; `CHANGELOG.md:69`; `docs/assignments/typo-correction-002-f01-remediation-001.md`.)
- [ ] Simplified/traditional switching is verified through deployed OpenCC data.
- [ ] Fuzzy-pinyin enabled/disabled examples match `docs/RIME_FUZZY_PINYIN.md`.
- [ ] Lua runtime smoke test is executed with a real prepared fixture for release claims.
- [ ] Lua failures identify whether capability, schema, files, deployment or runtime output failed.
- [ ] Extension remains usable when Lua capability is unavailable or a scheme is incomplete.

## Lifecycle, Performance And Failure Recovery

- [ ] No synchronous download, file scan, hash, backup or deployment occurs in key handling.
- [ ] Engine initialization and representative key/UI performance logs show no unexplained regression against the previous accepted build. For this external candidate, the previous accepted comparator is Build 132 on the same iPhone 13 Pro, OS, host and schema; assess no unexplained regression without an absolute numeric threshold (Human 2026-10-25 Asia/Shanghai). (PR #216/#217/#234/#236; `CHANGELOG.md:5-6,16-19,24-26,31-39`; Human decision in `docs/assignments/release-checklist-refresh-001.md`.)
- [ ] With AirPods connected to iPhone and another Apple device already playing audio, presenting/typing on the keyboard does not activate a Universe Keyboard audio session or transfer route ownership; silent mode and the system keyboard-feedback sound setting are recorded.
- [ ] No sustained memory growth is observed during typing, candidate paging and repeated app switching. UI/layout changes do not establish a memory result; collect current comparable evidence, with no invented numeric threshold (UNKNOWN until measured). (PR #216/#217/#234/#236; `CHANGELOG.md:5-8,16-19,24-26,31-39`; `docs/PERFORMANCE_BASELINE.md`.)
- [ ] Missing runtime directories produce fallback plus actionable main-App recovery.
- [ ] Failed deployment remains pending and succeeds after retry. A nil, blank, `(no api)` or `(unknown)` librime identity also keeps deployment pending; retry must meet the usable-identity success gate. (PR #139; `CHANGELOG.md:69`; `docs/assignments/typo-correction-002-f01-remediation-001.md`.)
- [ ] Interrupted/incomplete scheme installation is recoverable by main-App reinstall/redownload.
- [ ] Typing Intelligence classification/enqueue adds no unexplained key-path regression against the disabled baseline.
- [ ] Typing Intelligence persistence is coalesced, bounded and absent from synchronous key handling.
- [ ] Post-commit continuation performs no per-key file I/O; disabled/enabled startup, final-commit, candidate refresh and memory evidence show no unexplained regression.
- [ ] Reset epoch prevents delayed writes from restoring cleared statistics.
- [ ] Sync hashing, encryption, file access, WebDAV and merge work remain main-App-only and absent from key handling.
- [ ] Foreground private-settings maintenance follows the selected daily or seven-day attempt cooldown, does not repeat its success Toast on every launch and does not claim guaranteed real-time/background delivery.
- [ ] Interrupted or conflicting sync keeps the last local settings usable and converges after a fresh conditional retry.
- [ ] First standard RIME sync is manual, main-App-only and performed only after the user confirms the keyboard is not in use. Automatic follow-up verifies valid folder access, elapsed cooldown and inactive keyboard heartbeat; it never enters key handling or the Extension.
- [ ] The first successful manual standard sync unlocks automatic-sync eligibility and resets cooldown clocks but leaves the master switch off. Automatic work starts only after the user explicitly enables the master switch; both child scopes default on at that moment.
- [ ] Existing users with missing child values migrate the child defaults to on without changing the master switch. An explicit retained scope survives relaunch and later manual sync.
- [ ] Each automatic child switch gates only its documented path: standard sync uses a safe background opportunity; Universe settings may use a cadence-gated foreground opportunity or follow a standard background sync. Turning off the last child also turns off the master switch and cancels background scheduling.
- [ ] Automatic sync offers daily and seven-day shared cooldowns, never claims fixed timing, skips standard sync safely while the keyboard is visible, and retries only in a later system opportunity. A successful manual sync resets both cooldown clocks but remains a complete two-part action regardless of child-switch choices.
- [ ] Notification permission is requested only after the user explicitly enables “允许 App 通知” or the shared RIME notification category. New users default off; denied permission turns the App master switch off, preserves category choices, offers a System Settings link and does not disable syncing.
- [ ] The global notification page and RIME sync page show the same effective RIME category and child-notification states. Closing the last child closes the category and master switch; disconnecting or reselecting the sync folder does not reset notification or Toast preferences. Notification choices never change the actual automatic-sync master or scope switches.
- [ ] Allowed RIME notifications cover manual and automatic start/completion/failure or cancellation, accurately identify RIME standard data, Universe settings or both, and reveal no user data. Both child notifications combine into one operation-level start/result pair; one selected child reports only its real phase and never attributes another phase's failure to it. With the App foregrounded, enabled operation Toasts suppress the duplicate banner/sound but keep the Notification Center entry; disabled Toasts allow banner/list/sound.
- [ ] Turning off “操作状态提示” immediately hides the current global Toast and suppresses later sync/download/deployment/dictionary Toasts without hiding detail-page state; re-enabling does not replay old events.

The post-commit continuation row has a dated feature-specific V1.3 snapshot at
[`evidence/post-commit-continuation-v1.3-physical-device-2026-07-16.md`](evidence/post-commit-continuation-v1.3-physical-device-2026-07-16.md).
It may be checked only for the exact Release commit, device/OS, schema, access
state and method recorded there. It does not close the broader TD-003 baseline,
jetsam, sustained-leak, Full Access-off or compatibility gates for a future
TestFlight/App Store release.

The project does not yet have numeric Extension latency or memory budgets. Follow `docs/PERFORMANCE_BASELINE.md`, record real measurements and regressions, and do not mark this section passed solely because no crash was observed.

## Privacy And App Store Metadata

- [ ] Main App and Keyboard Extension bundles contain valid `PrivacyInfo.xcprivacy` files.
- [ ] Required Reason API declarations match the final binary API inventory and approved reasons.
- [ ] `NSPrivacyCollectedDataTypes` and App Store privacy answers reflect off-device collection, not merely local processing.
- [ ] No keyboard text, surrounding text, candidates, diagnostics or Typing Intelligence aggregates enter any sync package or leave the device.
- [ ] Standard RIME sync transfers only user-approved librime snapshots and YAML/TXT backups to the selected folder; it does not copy live `*.userdb*` files and its non-encrypted storage boundary is disclosed.
- [ ] User-enabled RIME settings sync sends only authenticated ciphertext plus the documented minimal format metadata to the selected destination.
- [ ] App Store privacy answers distinguish user-directed encrypted storage transfer from developer collection and match current App Review requirements.
- [ ] No analytics, advertising or tracking SDK receives keyboard-derived data.
- [ ] The in-app privacy page and externally hosted privacy-policy URL match `docs/PRIVACY_POLICY.md`.
- [ ] App Review notes explain Full Access, local RIME resources and on-device Typing Intelligence in plain language.
- [ ] Current App Review Guidelines are rechecked at submission time; prior review behavior is not treated as a guarantee.

## Documentation And Release Record

- [ ] README feature status matches current behavior and contains no hardcoded test count.
- [ ] `CHANGELOG.md` records the release-relevant behavior and known limitations.
- [ ] Architecture docs are updated when an invariant or ownership boundary changed.
- [ ] Completed plans remain marked archived and are not presented as current truth.
- [ ] Manual acceptance evidence is written into the repository with commit/device/OS/schema details.
- [ ] Every skipped gate is explicit; an unexplained skip blocks release.

### KEYBOARD-LAYOUT-9KEY-PINYIN-002 Amendments E/F/G

- [ ] 新建空白输入，依次按 `TUV / MNO / TUV`；marked text 必须依次为 `t / to / tou`，首次不得显示 `ta`，全程不得显示数字。
- [ ] 输入 `toutoumaiqiule`、选择「偷偷买」、在 Path Bar 选择 `qiu`；marked text 只到「偷偷买qiu」，候选必须属于 `qiu` 分支，不得仍为「填了/停了」。
- [ ] 同一路径的下一层 Path Bar 必须包含经 RIME 授权的完整 `le`，不得仅剩 `ke` 与 `j/k/l` 单字母后备。
- [ ] 重复执行 Delete、切换前后台和候选翻页，确认锚定 raw、marked text 与候选始终一致；记录 iPhone、iOS、构建和可感知延迟。

### Amendment H manual sequence

- [ ] `toutoumaiqiule → 偷偷买 → qiu` 显示 `偷偷买qiule`；改选 `shu` 显示 `偷偷买shule`，后缀 `le` 不得被截断或改成 `ke`。
- [ ] 从 `偷偷买qiule` 选择候选「球」后，第一次 Delete 恢复 `偷偷买qiule`，第二次 Delete 删除最后输入的 `e` 后显示 `偷偷买qiul`。
- [ ] 上述每一步输入框均不得出现 `5`、`3` 或任何其他内部数字；候选与 Path Bar 仍须匹配当前锚定分支。
