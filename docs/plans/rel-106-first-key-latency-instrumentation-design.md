# REL-106 — First-key latency instrumentation design

> Task: `REL-106-PERF-FIRSTKEY-INSTRUMENT-001`
> Status: design draft for PM review (r3, closes research-r1 R1-R5; Gate G1 PASS).
> Applies to: 1.0.6 optimization release.
>
> **Evidence base.** Every `[OBSERVED]` citation in this document was verified
> against `origin/main` commit `78c7163` on 2026-12-07, in a clean worktree at
> that commit. Appendix A records the anchors that moved between `2343ca0` and
> `78c7163`; the body cites the corrected values. r1 was read against a different
> tree (the main checkout at `9e5c6fc`); every anchor that differed has been
> re-verified and corrected here.

## 0. Scope, vocabulary, evidence classes

This document specifies what is measured for the 1.0.6 primary metric, where each
measurement is taken, and what the resulting numbers are allowed to mean. It does
not change behaviour, does not add a new diagnostic pipeline, and does not publish
any number.

**The metric.** First-key latency is the wall-clock time from the moment iOS
launches the keyboard extension process to the moment the first character produced
by the first key press is visibly present in the host app's text field.

Every statement below carries one of three marks:

- **[OBSERVED]** — read out of the source tree at the cited `path:line`, at the
  evidence base commit named above. It is a fact about code, not about runtime
  cost.
- **[HYPOTHESIS]** — a guess about where time is spent. Nothing in this design may
  be read as confirmation of a hypothesis. Confirmation requires the measurement
  this document proposes.
- **[PROPOSED]** — a design decision made here, still open to review.

Two facts frame everything that follows.

**[OBSERVED]** Today no single timestamp pair covers the metric. Startup is logged
as free-text performance lines
(`Keyboard/Controllers/KeyboardViewController+Bootstrap.swift:225`,
`Packages/RimeBridge/Sources/RimeBridge/RimeEngineImpl.swift:187-188`), first-key
bridge timing exists but only for the librime call itself
(`Packages/RimeBridge/Sources/RimeBridge/RimeFirstKeyBridgeTiming.swift`), and the
per-key segment timer is compiled out of ordinary Release builds
(`Packages/KeyboardCore/Sources/KeyboardCore/HotPathSegmentTiming.swift:3`,
guard `#if DEBUG || T9_AUTO_ANCHOR_DEVICE_PREFLIGHT`).

**[OBSERVED]** The high-fidelity diagnostic window **cannot be reused from
Release**. Its enable/consume path is compiled under `#if DEBUG`
(`Keyboard/Controllers/KeyboardViewController.swift:951-966`); the configuration
type itself compiles into Release and the main app reads its expiry unguarded
(`Universe Keyboard/Services/AppNotificationSettings.swift:356`). The operative
fact is that Release code cannot enter or observe the window — not that the type
is Debug-only. §2.3 defines the small always-on set that replaces it.

## 1. Segment breakdown

The path from process launch to first visible character crosses nine boundaries.
Each is listed with the code that currently owns it. "Owner" means: this is the
file whose code runs at that boundary today; it is not a claim about which segment
costs the most.

| # | Segment | Starts at | Ends at | Owner (cited, at `2343ca0`) | Observable today |
|---|---|---|---|---|---|
| S0 | Process launch → first app code | iOS spawns the extension | `bootstrapKeyboard()` entry | `Keyboard/Controllers/KeyboardViewController+Bootstrap.swift:19` (`startupTime = CACurrentMediaTime()` at `:20`) | No. Nothing runs before this line, so the start anchor is outside the process (see S0 clock math below). |
| S1 | Shared container / config read | `bootstrapKeyboard()` | RIME runtime directories resolved | `Packages/RimeBridge/Sources/RimeBridge/RimeConfigManager+RuntimeDirectories.swift:12`, called from `KeyboardViewController+Bootstrap.swift:382`; App Group `UserDefaults` at `Keyboard/Controllers/KeyboardViewController.swift:436` | Yes, as text log ("App Group available; deferring librime startup…", `Bootstrap.swift:393`) |
| S2 | First frame gate | `viewDidAppear` | second display-link tick | `KeyboardViewController.swift:604` (`.presentationAppeared`), `KeyboardViewController+Bootstrap.swift:401` `activateRimeRuntimeAfterKeyboardPresentation()`, tick handler `:444`, elapsed computed at `:475`, `startRimeRuntimeAfterFirstFrame()` at `:482` | Yes, `elapsedMs=` text log at `:477-479`; no structured event |
| S3 | Rime engine init (setup + initialize + session + schema select) | `RimeEngineImpl.init` entry | last phase finished | `Packages/RimeBridge/Sources/RimeBridge/RimeEngineImpl.swift:106-191` (four internal phases, own `CACurrentMediaTime()` anchors at `:116`, `:120`, `:127`, `:138`) | Yes, `RIME startup phases setup=… initialize=… session=… schema=…` at `:187-188`; structured event: no |
| S4 | Dictionary load | inside `bridge.initializeEngine()` and the schema selection | librime returns | `RimeEngineImpl.swift:121` (`bridge.initializeEngine()`) and `:151` (`selectSchemaForStartup`); the load is performed by librime, not by Swift code | **No.** There is no separate timer. The cost currently sits inside S3's `initialize` or `schema` phase; which one is **[HYPOTHESIS]** and must be traced before any claim. |
| S5 | First touch handled | `touchesBegan` → `keyTouchDown` | `controller.handle` entry | `Keyboard/Controllers/KeyboardViewController+KeyPressFeedback.swift:103` (`keyTouchDown`), dispatch at `Keyboard/Controllers/KeyboardViewController+InputActions.swift:84`, logical entry `Packages/KeyboardCore/Sources/KeyboardCore/KeyboardController.swift:1498` (`handle(_:)`) | Debug only: `keyTouchDownTimes` is written under `#if DEBUG` (`+KeyPressFeedback.swift:106-108`). The fidelity-gated event in this file is `.touchTerminal` (`:43-53`), which is unrelated to commit. |
| S6 | RIME processing of the first key | bridge `processKey` | output snapshot returned | `RimeEngineImpl` process-key path; first-key durations exposed as `firstProcessKeyLibrimeDurationMs` / `…OutputDurationMs` / `…TotalDurationMs` (`RimeFirstKeyBridgeTiming.swift`, keys at the `Key` enum) | Yes, but only via a text diagnostic description, only for a new session |
| S7 | Pre-edit / candidate painted | `syncUI(with:)` entry | candidate collection applied | `Keyboard/Controllers/KeyboardViewController+Presentation.swift:316` (`syncUI(with effects:)`); recorded as `.uiApplied` at `KeyboardViewController+Bootstrap.swift:73` — inside a `#if DEBUG` + high-fidelity gate (see §2.2 note) | Yes, event exists, Debug + high-fidelity gated |
| S8 | First character committed and visible | `TextInputClient.insertText` call | next committed frame | `Keyboard/Services/UITextDocumentProxyAdapter.swift:145` (`insertText`), delegating to `proxy.insertText` at `:147` | No. `.touchTerminal` (`+KeyPressFeedback.swift:43-53`) is high-fidelity-gated and unrelated to commit. |

Two boundaries deserve a warning before anyone builds a chart on them.

**[PROPOSED] S0 is measured, not guessed — and the clock-domain hazard is handled
explicitly.** The extension process cannot see the instant iOS spawned it, but two
`sysctl` reads supply candidate anchors:

1. `sysctl(KERN_PROC_PID)` on the current pid returns `p_starttime`, a
   **wall-clock** `timeval` (process start in the wall domain).
2. `sysctl(KERN_BOOTTIME)` returns the **wall-clock** `timeval` of boot.

Their difference is the process start expressed as *wall-elapsed since boot*:

```
processStartSinceBoot = p_starttime − kern.boottime   // wall-clock elapsed since boot (INCLUDES sleep)
```

**This is not the same domain as `CACurrentMediaTime()`.** `CACurrentMediaTime()`
(and `mach_absolute_time` / `ProcessInfo.systemUptime`) advance only while the
device is **awake**; wall-clock elapsed since boot **includes deep sleep**. That
difference is the r2 defect: `processAge(t) = CACurrentMediaTime() − processStartSinceBoot`
is not a subtraction within one domain, and on a device that slept after boot but
before the keyboard process started it can come out **negative or inflated**, which
would silently flip the `prewarmed` classification (threshold 2000 ms, §2.4) and
corrupt `since_process_start_ms` / `process_to_first_appearance_ms`.

Two acceptable resolutions; this revision adopts **(b)** as the required pre-baseline
step and records **(a)** as the preferred long-term formulation:

- **(a) Non-cross-domain formulation (preferred when available):** keep a single
  monotonic in-process start marker (the first `CACurrentMediaTime()` in
  `bootstrapKeyboard()`) and compare it against a monotonic "boot offset" that is
  *derived and validated once* — never against a wall-clock subtraction.
- **(b) Explicit device validation before any baseline run (required now):** on a
  device that has slept since boot, at `bootstrapKeyboard()` compare the computed
  process age against a known in-process marker (the first `CACurrentMediaTime()`)
  and record the deviation and its tolerance. **If the deviation exceeds tolerance
  (or is negative), S0 reports `unavailable` — never a number.** The tolerance is
  fixed at baseline time; a run that cannot pass this check does not yield
  `since_process_start_ms` / `process_to_first_appearance_ms` / `prewarmed`.

After the anchor is validated, all ages are computed against `CACurrentMediaTime()`,
so a later wall-clock adjustment (NTP, user change) cannot move it. Resolution is
the `timeval` µs of the two inputs (~1 ms), below every threshold in §5. Failure
mode (unchanged rule): if either `sysctl` read fails, or the validation fails, the
S0-derived fields are **unavailable — never zero** (zero would silently claim "no
startup cost"). A future iOS restricting `KERN_PROC_PID` (§6.1) also yields
unavailable.

**[PROPOSED] S8 ends at "committed", with "painted" as a secondary anchor.**
`proxy.insertText` returning proves the text entered the host's document. It does
not prove the glyph reached the screen; that happens on the host's next commit.
Recording both — `commit_ms` (the call) and `commit_to_next_frame_ms` (one display
tick later) — keeps the ambiguity visible instead of hiding it inside a single
number.

**`commit_to_next_frame_ms` is asynchronous by contract.** It is produced by a
display-link tick or a transaction-completion callback registered *after*
`proxy.insertText` returns; the field is written when that callback fires. The
touch path never waits for the tick and never spins for it: if the callback has
not fired by the timeout, the field is omitted from the event (rendering as
unavailable) and the event itself is unaffected. The late value is carried by at
most one extra `.presentation.frame` Tier A event per appearance, emitted only if
the tick fires inside the bound and rejected otherwise; `.input.action` stays <=1
per appearance. The per-appearance caps in §2.3 are restated as <=1
`.presentation.appeared`, <=1 engine-ready, <=1 `.input.action`, <=1
`.presentation.frame`.

S3 and S4 stay separate in the schema even though the code cannot separate them
yet: if a later bridge change adds a dictionary-load timer, the field already
exists. Until then the dictionary field is recorded as unavailable.

## 2. Measurement mechanism

### 2.1 The choice

**[PROPOSED] Extend the existing diagnostics journal (`DiagnosticEvent` +
`DiagnosticsJournalRuntime`), and use the already-defined but never-recorded
`.inputAction` event code as the first-key event.**

Reasons, in order of weight:

1. **It is already the only content-free, user-exportable channel.** The journal
   writes structured events to the App Group and the main app exports them
   (`Universe Keyboard/Services/HapticDiagnostics.swift` is the most recent
   example of the intended pattern: value-type fields pushed into the ingress on
   the hot path, no file I/O there). A user on an old phone can mail this export
   in; no Instruments trace can be mailed in.
2. **The field vocabulary is enum-constrained, which is a privacy asset.**
   `DiagnosticEvent.Field` (`Packages/KeyboardCore/Sources/KeyboardCore/DiagnosticEvent.swift:524`)
   admits only declared names, types and value classes. A free-form key-value
   dictionary would let text leak; this model does not.
3. **[OBSERVED] `.inputAction` exists and is unused.** `DiagnosticEvent.swift:42`
   declares `case inputAction = "input.action"`, and a repository-wide search at
   `2343ca0` (Swift sources, excluding tests) returns exactly that one hit — zero
   record sites. Using it costs no new vocabulary in the `Code` enum and reads
   correctly in an export ("the action the extension took on a key").
   **N-4:** two older evidence documents claim this code was already emitted
   (`docs/evidence/keyboard-wake-lifecycle-diagnostics-2026-09-27.md:46` and the
   typo-correction intake document that counts it). No code can emit it; those
   rows are **not** inherited into the r1 acceptance story.
4. **Correlation already exists.** `appearanceID` threads presentation, UI and
   touch events together, and the journal carries a session/generation identity.

Rejected alternatives and why:

- `HotPathSegmentTiming` / `T9SEG` — compiled out of Release
  (`HotPathSegmentTiming.swift:3`, `#if DEBUG || T9_AUTO_ANCHOR_DEVICE_PREFLIGHT`),
  per-key, text-log only, no device or prewarm identity, and it measures the inside
  of one key, not launch-to-first-character.
- `os_signpost` / Instruments — requires an attached trace, not user-submittable,
  and conflicts with the physical-device evidence profile's "content-free App
  diagnostics" method.
- `RimeFirstKeyBridgeTiming` alone — correct but narrow: bridge call only, new
  session only, no frame, no commit, no device class.
- A new dedicated "perf log" file — a second pipeline to maintain, review and
  redact for no gain.

### 2.2 Schema additions (fields, all content-free)

**[PROPOSED]** Additions to `DiagnosticEvent.DurationMetric`:

| Metric | Meaning |
|---|---|
| `firstKeyTotal` = `first_key_total_ms` | first touch down → commit call returned |
| `sinceProcessStart` = `since_process_start_ms` | process start → the anchor of the event carrying it |
| `sinceAppearance` = `since_appearance_ms` | first `viewWillAppear` → anchor |
| `processToFirstAppearance` = `process_to_first_appearance_ms` | process start → first `viewWillAppear` (the prewarm evidence) |
| `rimeProcessKey` = `rime_process_key_ms` | librime `process_key` |
| `rimeOutputCollect` = `rime_output_collect_ms` | output snapshot construction |
| `uiApply` = `ui_apply_ms` | `controller.handle` return → `syncUI` applied |
| `commit` = `commit_ms` | `proxy.insertText` call duration |
| `commitToFrame` = `commit_to_next_frame_ms` | commit return → next display tick (secondary, asynchronous — §S8) |
| `engineSetup` / `engineInitialize` / `engineSession` / `engineSchema` | the four `RimeEngineImpl` phases (`:116/:120/:127/:138`), promoted from text to structured fields |
| `dictionaryLoad` = `dictionary_load_ms` | reserved; currently always unavailable |

Additions to `DiagnosticEvent.Field` (new classes, not new free text):

- New `Field.Kind.deviceClass`, encoded as
  `{type: "deviceClass", name: "device_class", integerValue: <bucket 0-5>}`;
  `DeviceClass: Int` with exactly
  `a11Older=0, a12A13=1, a14A15=2, a16Plus=3, simulator=4, unknown=5`.
  The wire validator gains a `deviceClass` branch with the same allowed/required
  key set as `count`, admitted only when
  `supportsFirstKeyDiagnostics(schemaVersion:)` (v7); on v6 and below it returns
  `.unknownValue`. Pre-change readers cannot decode the record and mark the page
  incomplete; the export format note must say so.
  Coarse on purpose: it answers "is this an old phone" without fingerprinting the
  device. The exact model identifier stays in the operator-run evidence file, not
  in the journal.
- `.flag(.prewarmed, Bool)` and `.flag(.prewarmDetermined, Bool)` — see §2.4.
- `.reason(.prewarmUnknown)` reuse of the existing `Reason` vocabulary when the
  determination fails.
- `.count(.appearanceOrdinal, Int)` — 1 for the first appearance of the process,
  2+ afterwards; distinguishes "first key of the process" from "first key of a
  later resume", which the current metric conflates.

**Value bounds (R3).** `appearance_ordinal` is clamped to 1...255 (255 means 255+);
all duration fields are non-negative integers; a negative or non-finite delta is
omitted (rendered unavailable), never clamped to 0.

**Device-class source and cache point (R4).** The bucket is derived once at
bootstrap from `sysctl hw.machine` through a closed prefix table
(`iPhone12,*` -> a14A15, etc.); any unmatched or unavailable value is `unknown`.
The bucket, the S0 anchors, and the appearance ordinal are cached at the
appearance boundary; no `sysctl`, UserDefaults, or file read happens on the key
path.

Nothing here carries typed text, candidates, host content, locale strings or file
paths. The existing wire validator
(`Packages/KeyboardCore/Sources/KeyboardCore/DiagnosticEventWireValidator.swift:282-355`,
`validateFields`) allow-lists keys per type and rejects unknown metric/flag/reason
names, so an accidental text field cannot slip through. A 10-field first-key event
is within the validator's model (there is no field-count cap).

**[PROPOSED, C-2] Version position — stated as a contract, not assumed.** The
design crosses the persistence protocol, so it must say which version it writes
and what an older reader does:

- **Writer version.** New records are persisted through the v7 writer:
  `DiagnosticsJournalWriterVersion.pairedBuild = .v7`
  (`Packages/KeyboardCore/Sources/KeyboardCore/DiagnosticsJournal.swift:266-271`).
- **Record version.** The default factory
  `DiagnosticsJournalRuntime.record(code:…)`
  (`DiagnosticsJournalRuntime.swift:109-137`) stamps records with
  `DiagnosticEvent.schemaVersion = 5` (`DiagnosticEvent.swift:8, :1384`).
  **But the writer re-stamps on append, so promotion to v7 is automatic:**
  `DiagnosticsJournal.append` (`DiagnosticsJournal.swift:363-388`) maps *every*
  event through `normalizedForWriting(as: writerVersion, …)`, and that copying
  initializer assigns `schemaVersion = writerVersion.rawValue`
  (`DiagnosticEvent.swift:1501-1520`, `:1676-1690`). The extension builds the writer
  with `writerVersion: .pairedBuild` (`KeyboardViewController.swift:75`) and
  `pairedBuild = .v7` (`DiagnosticsJournal.swift:266-271`), so a v5-stamped event
  written by the v7 writer lands as a **v7** record. (The r2 draft claimed a
  default-path Tier A event "would persist as a v5 record"; that was wrong — nothing
  bypasses `normalizedForWriting`.)
- **Decision:** Tier A first-key events are still constructed as **schemaVersion 7**
  records through an explicit typed factory — but on its own merits, **not** on any
  persistence premise: (a) the ADR 0036 addenda convention ("new records use v7
  only; do not extend the v5/v6 contracts"), and (b) factory-level field admission —
  the factory accepts only the closed field vocabulary above, so an
  out-of-vocabulary field is rejected at construction rather than depending on the
  writer's re-stamp. The existing precedent is `DiagnosticEvent.makeV7T9Event`
  (`DiagnosticEvent.swift:1410-1440`).
- **Write-side validation (previously omitted).** For the v6/v7 writers every
  encoded line is validated by `DiagnosticEventWireValidator` **before**
  `handle.write` (`DiagnosticsJournal.swift:383-388`): a line that does not end in a
  newline, or that the validator rejects, throws `writeFailed`. So an event carrying
  a name the validator rejects fails the **write** itself, not merely a later read —
  nothing is persisted and no downstream reader ever sees it. The §2.2 contract test
  pins this path (see the last bullet).
- **Reader rule.** Reader support is per record: `supportsReading(schemaVersion:)`
  is a closed set per build (`DiagnosticEvent.swift:12-14`; a v5-era build admits
  `[3,4,5]`). An older build therefore **rejects** a v7 Tier A record. This is
  acceptable **only because extension and main app ship paired from the same
  build** (the journal writer's own `pairedBuild` contract), and it means an
  export taken from a newer build is **not readable by an older build** — the r4
  reader/export work must handle v7.
- **ADR 0027 is a precondition, not a risk.** `DiagnosticEvent.swift:4-5` states
  that this type is a cross-target persistence protocol and a new diagnostic
  dimension "must first extend the controlled enums and pass the field review
  required by ADR 0027". This design adds `DurationMetric` cases, a `Field` case,
  `Flag` cases, a `Reason` case and a `CountMetric` case — exactly that path.
  **Gate G1 (blocking): the ADR 0027 field review is completed and its outcome is
  recorded before any implementation package is cut.**
- **Contract test:** a wire-validator test pins that (a) a v7 first-key event with
  the new fields validates, (b) an unknown field name still yields
  `.unknownValue`, (c) a v5-era reader (closed-set simulation) refuses the v7
  record rather than partially reading it, and (d) a v7 event carrying an
  out-of-vocabulary name is rejected at the **write** path
  (`DiagnosticsJournal.swift:383-388`) — the append throws `writeFailed` and nothing
  is persisted.

### 2.3 Release policy — the part that must not be an afterthought

**[PROPOSED, C-3] Gate decision: Tier A follows the master switch
`logging_enabled` (default off — `Packages/KeyboardCore/Sources/KeyboardCore/Logger.swift:54-55`).**
The journal's existing policy is that diagnostic capture follows that switch
(`KeyboardController.swift:94-96`: "Follows the default-off `logging_enabled`
gate"), and `Logger.isLiveCategoryEnabled(_:)` (`Logger.swift:65-69`) is the
already-built read of it — **but that read is evaluated by the journal writer,
never on the first-key emission path** (see the hot-path rule below; the read
constructs `UserDefaults(suiteName:)` on every call). Tier A is **not** new
always-on Release telemetry: it is additional events inside the channel the user
already controls. Two consequences are mandatory and replace r1's "always on,
every build" wording:

- A build with logging disabled emits **no** Tier A events. The "a user can mail
  this in" premise therefore holds only for users who enabled diagnostics; the
  baseline procedure (§4) must enable the master switch — that is now step 0 of
  every run.
- The bypass reading (Tier A ignores the switch) is **rejected here** and is
  recorded in §6 as an open Human privacy/product decision — it would be new
  always-on Release telemetry and cannot be decided by this document.

**[PROPOSED, C-5] Per-appearance caps, stated per appearance (the r1 process-level
cap contradicted arm A3).**

- Tier A, every build where logging is enabled:
  1. `presentation.appeared` (extension origin) extended with
     `since_process_start_ms`, `process_to_first_appearance_ms`, `device_class`,
     `appearance_ordinal` — **≤1 per appearance**;
  2. one engine-ready event extended with the four engine phase durations —
     **≤1 per appearance**;
  3. `.input.action` for the first key of the appearance, with the first-key
     fields of §2.2 — **≤1 per appearance**;
  4. `.presentation.frame` for the late `commit_to_next_frame_ms` value, only
     when the display tick fires inside the bound — **≤1 per appearance**
     (see §S8).

  The per-appearance caps are therefore ≤1 `.presentation.appeared`, ≤1
  engine-ready, ≤1 `.input.action`, and ≤1 `.presentation.frame`.

  Only the *first* key of an appearance is instrumented; subsequent keys emit
  nothing. Per-process volume is the sum over appearances (typically 1–3), and
  the per-appearance cap is what bounds it — there is no separate process-level
  cap. Arm A3 (a later appearance in the same process) is therefore measurable
  under the same budget by construction.
- **Tier B**, existing Debug high-fidelity window: unchanged. Deep per-key
  tracing, `T9SEG`, touch terminals. Never used for product conclusions.

**[OBSERVED] Note on the existing event sites.** Today's `.rimeOwnerPublished`
(`KeyboardViewController+Bootstrap.swift:53`) and `.uiApplied` (`:73`) records are
inside `#if DEBUG` + `isHighFidelityDiagnosticsActive` gates
(`:37-52` and `:58-80`); `.presentationAppeared` (`KeyboardViewController.swift:604`)
is likewise inside a Debug/fidelity-conditional block. Tier A must therefore add
its **own** release-path emission points, not "extend" those Debug-only call sites
— the r1 wording invited exactly that mistake. The emission is gated by the
**journal writer**, never by a defaults read on the key path:

- The extension wires `isCategoryEnabled: { Logger.isLiveCategoryEnabled($0) }`
  into the journal runtime once (`KeyboardViewController.swift:64-77`), with the
  in-code contract that the closure is called **only by the utility writer** — so
  the key path never touches App Group defaults or the file system.
- `Logger.isLiveCategoryEnabled(_:)` constructs `UserDefaults(suiteName:)` and
  reads two keys **on every call** (`Logger.swift:65-69`); it therefore must never
  sit at the first-key emission point.
- The gate is consumed on the **write** path (`DiagnosticsJournalIngress.swift:686-690`
  and the release filtering around it), not at enqueue. On the key path,
  `record(_:)` performs one bounded lock acquisition and one append
  (`DiagnosticsJournalIngress.swift:261-296`) — **no defaults read, no file access,
  and no lock beyond that bounded ingress.**
- Where emission-side economy is wanted, the codebase caches the flag at a
  lifecycle boundary — `Packages/KeyboardPreviewUI/Sources/KeyboardPreviewUI/CandidateCollectionView.swift:15`
  (`cachedDisplayEnabled`) and `KeyboardViewController.swift:575-576`. A per-first-key defaults read is not
  the pattern; any emission-side short-circuit must read such an in-memory flag,
  refreshed only at the appearance boundary.

**[PROPOSED]** Flush policy: the first-key event calls `requestFlush()`
(`DiagnosticsJournalRuntime.swift:311`) once, because iOS may kill the extension
immediately after a few keystrokes. Events stay in memory until that flush; no
synchronous write on the touch path.

**[PROPOSED]** Cost guard: if the measured `commit_ms` for the instrumented key
exceeds the uninstrumented baseline's p99 by a margin fixed at baseline time, the
instrumentation is treated as a regression itself. This is the only way to keep
"measurement doesn't change what it measures" honest.

### 2.4 Warm versus prewarmed versus cold

**[OBSERVED]** The codebase has no notion of prewarming today: no `prewarm` symbol
exists, and every clock is `ProcessInfo.processInfo.systemUptime` or
`CACurrentMediaTime()` taken after launch (e.g. `HotPathSegmentTiming.swift:107`;
`Packages/KeyboardCore/Sources/KeyboardCore/CommitTraceRecorder.swift:62`).

**[PROPOSED]** Do not invent a boolean and trust it. Record
`process_to_first_appearance_ms` and derive the class offline:

- prewarmed: the process existed well before the keyboard was requested
  (proposed threshold: gap ≥ 2000 ms, revisable once real distributions exist);
- cold: the process start is within the same keyboard request (gap in the low
  hundreds of ms);
- unknown: the process start could not be read.

The journal carries the raw gap *and* the derived flag, so a reclassification never
requires new data from the user.

**[HYPOTHESIS]** A prewarmed process pays S1–S3 on the user's first key, whereas a
cold process pays them before the keyboard is even visible. If that is true the two
classes must never be averaged together, which is exactly why the class travels with
every event.

## 3. What every event must carry

The acceptance test for this schema is: *a log mailed in by a user on an old phone,
with no context and no follow-up, is still usable.*

| Requirement | Field | Why it cannot be a timestamp alone |
|---|---|---|
| Its own duration | `first_key_total_ms` plus the segment durations | A timestamp is only meaningful against a clock the reader does not have. Durations survive export, re-import and clock changes. |
| Device class | `device_class` | Without it a 350 ms result from an iPhone SE cannot be compared to an iPhone 13 Pro baseline, and the reader cannot tell which it holds. |
| Warm state | `process_to_first_appearance_ms` + `prewarmed` + `prewarm_determined` | The same device legitimately differs by a large factor between cold and prewarmed launches. Averaging them produces a number that describes nothing. |
| Build identity | existing build/config fields on the journal | An old build's number is not a regression signal for the current one. |
| Configuration | schema/binding already carried by engine events; layout via existing session identity | First-key cost is not comparable across schemes. |
| Correlation | `appearance_id`, appearance ordinal | "First key after launch" and "first key after returning from another host" are different measurements. |
| Internal consistency | segment sum vs total | Lets a reader discard mis-instrumented records instead of trusting them. |
| No content | enum-constrained fields only | A key log that contains what was typed is not mailable. |

Absolute wall-clock timestamps are deliberately **not** recorded: they add no
measurement value and turn an anonymous record into a time-of-day fingerprint.
(The S0 `sysctl` reads are internal to the derivation; the recorded output is an
age in milliseconds, not a timestamp.)

## 4. Baseline procedure (human, real device)

Follow `docs/PERFORMANCE_BASELINE.md` and
`docs/kos/universe-keyboard-human-operated-evidence-profile.md`; this section only
fixes the parameters specific to this metric.

**[PROPOSED] Setup** — **step 0, new in r2: enable diagnostics before run 1.**
Because Tier A follows `logging_enabled` (§2.3), every run's prerequisites include:
diagnostics master switch on, and the `display` / `engine` / `config` / `deploy`
categories on; record the switch state in the run log. A run with logging off
produces no data and is discarded, not retried silently.

**[PROPOSED] Setup, step 0b — validate the S0 clock anchor before any run (new in
r3).** S0 combines a wall-clock "since boot" figure with the awake-only
`CACurrentMediaTime()` (§S0); on a device that has slept since boot the derivation
can be negative or inflated. Before run 1, and again on any device that has slept
since the last validation: at `bootstrapKeyboard()` compare the computed process age
against the first `CACurrentMediaTime()` marker, and record the deviation against a
tolerance fixed for this baseline. If the deviation exceeds tolerance (or is
negative), the S0-derived fields are reported `unavailable`, and that run does not
contribute `since_process_start_ms` / `process_to_first_appearance_ms` / `prewarmed`.
Record the validation result in the run log alongside the switch state.

- Release build from a frozen commit; record commit SHA, configuration, installed
  bundle hash and signing identity before the first run.
- Device: iPhone 13 Pro, iOS 27.2. One test device is available; see §5.
- Install by replacement over the previous build. Clean install only for the
  cold-install arm; the container, RIME userdb and host objects are not deleted.
- Host app: an otherwise empty Reminders note. Keyboard: Universe, Chinese nine-key.
- Hold constant for every run: Full Access state, Light/Dark, low power mode off,
  thermal state nominal, battery above 30 %, no debugger attached, no screen
  recording, network state unchanged, device on a flat surface.

**[PROPOSED] Run definition** (one run = one first-key sample on one process)

1. Terminate the host app (which terminates the extension) and wait 10 s.
2. Open the host, tap the empty field, wait for the keyboard to appear.
3. Press the declared first key once, at a human-consistent pace (~1 s after the
   keyboard is visible), and type nothing else.
4. Export the diagnostics journal; label the file with the run number.
5. Repeat N = 30 runs per arm.

Arms, kept separate and never merged:

| Arm | What it isolates |
|---|---|
| A1 cold process, first appearance | the real user's first key after a fresh launch |
| A2 prewarmed process, first appearance | the common case on a device used all day |
| A3 same process, later appearance | resume / host switch (measurable under §2.3's per-appearance caps) |
| A4 English direct key vs Chinese nine-key first composition key | the two input paths differ |

**[PROPOSED] Reporting:** per arm, report N, p50, p95, min, max. Not the mean —
first-key distributions are right-skewed and the mean describes no user. A single
run is never reported as a result. Exported raw events are archived with hashes;
the repository keeps aggregates, not raw input.

## 5. Judgment criteria

Two different questions hide here, and they need different rules.

### 5.1 Regression versus noise, on one device

**[PROPOSED]** With one device, build the noise model from repeated baselines
rather than from across devices:

1. Collect the baseline arm K = 3 times on different days (30 runs each) and
   compute, per arm, the p50 and p95 of the run-level distribution, plus the
   median absolute deviation of the per-day p50 values (`MAD_p50`).
2. After a change, call it a **regression** only when *both* hold:
   - new p50 > baseline p50 + max(3 × `MAD_p50`, 8 % × baseline p50), and
   - new p95 > baseline p95 + max(p95 − p50 of baseline, 10 % × baseline p50).
3. Call it an **improvement** only by the mirrored rule. Report a change smaller
   than the thresholds as "not distinguishable from noise", and do not ship it as
   an optimization claim.
4. Treat any arm whose `MAD_p50` exceeds 15 % of its p50 as an unstable
   configuration: fix the environment before judging any change against it.
5. Segregate by thermal state and by `appearance_ordinal` before applying the rule;
   a mixed-thermal sample is not a sample.

The 8 % / 10 % / 15 % figures are proposed starting values, to be replaced by the
measured dispersion from the first three baseline collections. They are not
predictions about observed latency.

### 5.2 Validating a user-submitted log

A mailed log is evidence about one device at one time, not a baseline.

**[PROPOSED]** Accept it into the record only when:

1. the build identifier matches a known build (otherwise it is a version report,
   not a latency report);
2. `device_class` is present and `prewarm_determined` is true (otherwise the class
   is guessed and the sample is pooled only as "unknown");
3. at least 10 first-key events exist in one (arm, device class) cell, otherwise
   it is a single anecdote;
4. the segment sum matches `first_key_total_ms` within 10 %, otherwise the record
   is mis-instrumented and discarded;
5. the device class has an existing baseline. If it does not, the log becomes the
   *first* sample for that class and is labelled as such — it cannot by itself
   justify a code change.

Cross-device conclusions are forbidden. A p50 from an old phone can motivate a
targeted investigation; it cannot establish a repository-wide budget.

## 6. Open questions and risks

1. **Process start is outside the process.** `sysctl` with the §S0 clock math is
   the proposed answer; if a future iOS restricts it, S0 becomes unavailable.
   Recording "unavailable" must stay a legitimate outcome, never a zero.
2. **Prewarm classification is a heuristic.** The 2 s boundary is a guess. The raw
   gap is recorded so the guess can be corrected offline. **[HYPOTHESIS]** that
   prewarmed launches dominate real usage is untested.
3. **"First visible character" is not the same as "commit returned".** The
   `commit_to_next_frame_ms` secondary anchor is asynchronous (§S8); when the
   callback does not fire within the bound, we know only that the frame did not
   arrive within the bound.
4. **Dictionary load has no owner in our code.** It is librime's work inside S3.
   Splitting it needs a bridge-level timer. Until then any statement of the form
   "dictionary load costs X" is unsupported, and the field must read unavailable.
5. **Tier A respects `logging_enabled` (decided, §2.3); it is still new
   Release-path traffic inside that channel.** It needs the ADR 0027 field review
   (gate G1) plus a check that one flush per appearance does not itself move the
   metric (see §2.3 cost guard). **Open Human decision:** whether Tier A should
   ever bypass the switch (rejected here; needs an explicit privacy/product
   decision and a separate packet).
6. **The extension can be killed before the flush.** First-key events are flushed
   eagerly for this reason, but a kill inside the same run loop still loses them;
   the baseline procedure therefore exports after every run and reports the
   missing-run rate.
7. **Only one test device exists.** The safety margin in §5.1 is sized for a
   one-device noise model and will not detect device-specific regressions. Device
   class in the event is what makes a second device usable later without a schema
   change.
8. **User-submitted logs are a self-selected sample.** People mail logs when the
   keyboard feels slow, so the submission stream over-represents the slow tail and
   can never be used as a baseline or as a population estimate. It is a triage
   input only.
9. **Frame quantisation.** ProMotion switches between 60 and 120 Hz; the
   first-frame gate already uses display ticks rather than sleeps
   (`Bootstrap.swift:431-433`), so frame-anchored numbers move in ~8 ms steps. The
   thresholds in §5.1 are wider than one step; per-frame comparisons are not.
10. **Instrumenting the first key changes the first key.** Tier A is deliberately
    one event per appearance, but even that event lands on the measured path. The
    cost guard plus an A/B against a build with Tier A compiled out is required
    before the first baseline is accepted as a baseline.
11. **v7 record decision has a migration cost.** Tier A records are v7; an older
    build cannot read them. Paired shipping makes this safe for the journal, but
    exported files exchanged across builds are versioned artifacts and must be
    labelled as such (§2.2 reader rule).

## 7. Landing plan (proposal, not authorization)

0. **Gate G1 — ADR 0027 field review: PASS (r3).** The review of the §2.2
   vocabulary (new `DurationMetric` cases, `Field.Kind.deviceClass`, new
   `Flag`/`Reason`/`CountMetric` cases) and the v7-record decision returned
   `GATE_G1: REVISE` on r2 with five documentation-level diffs (R1-R5), all
   applied here. This revision carries the reviewer's confirmation request; an
   implementation package may be cut against r3. Evidence:
   `REL-106-ADR0027-REVIEW-001/reports/research-r1.md`.
1. **r1 — schema + Tier A instrumentation** (code, separate package): `DeviceClass`
   and the new `DurationMetric` cases, the three events emitted from release-path
   sites gated by `isLiveCategoryEnabled`, the v7 factory, flush policy, wire
   validator updates, and the §2.2 contract tests (v7 admission, unknown-field
   rejection, older-reader refusal).
2. **r2 — baseline collection** (human-operated real device): three baseline
   collections per arm; freeze thresholds in `docs/PERFORMANCE_BASELINE.md`.
3. **r3 — optimization work** against the frozen baseline, one change at a time,
   judged by §5.1.
4. **r4 — export/reader update** in the main app's diagnostics view so a mailed
   log can be read without an engineer (v7-aware).

## 8. What this document does not claim

- It does not claim any segment is slow. No segment has been measured; the ordering
  of costs is unknown.
- It does not set a product budget. Budgets require reviewed real-device evidence.
- It does not claim the metric is complete. It defines one metric and the
  boundaries around it; continuous-typing latency and memory remain owned by
  `docs/PERFORMANCE_BASELINE.md`.

## Appendix A. Corrected anchors at `78c7163`

The r2 text cited anchors measured at `2343ca0`. Two files moved before
`78c7163`; every citation in §0-§3 now uses the values below. Anything not in
this table was byte-identical between the two commits, so its anchors are
stable.

| Anchor | r2 citation | Correct at `78c7163` | Cause |
|---|---|---|---|
| `KeyboardViewController+Bootstrap.swift` `bootstrapKeyboard()` / `startupTime` | `:18` / `:19` | `:19` / `:20` | `import KeyboardPreviewUI` inserted at line 2, shifting everything +1 |
| `KeyboardViewController+Bootstrap.swift` `.rimeOwnerPublished` / `.uiApplied` | `:52` / `:72` | `:53` / `:73` | same +1 |
| `KeyboardViewController+Bootstrap.swift` `activateRimeRuntimeAfterKeyboardPresentation()` / `startRimeRuntimeAfterFirstFrame()` | `:400` / `:481` | `:401` / `:482` | same +1 |
| `KeyboardViewController.swift` `writerVersion: .pairedBuild` | `:74` | `:75` | import + preview-hook hunks |
| `KeyboardViewController.swift` `.presentationAppeared` | `:593` | `:604` | cumulative hunks between lines 166 and 900 |
| `KeyboardViewController.swift` high-fidelity block | `:931-958` | `:951-966` | same cumulative shift |

Three further citations outside the reviewer's six were re-measured while
applying R5, because the same drift made them wrong: the App Group
`UserDefaults` read is `KeyboardViewController.swift:436` (was `:429`), the two
cached diagnostic reads are `KeyboardViewController.swift:575-576` (was
`:564-565`), and `CandidateCollectionView.swift:15` now lives at
`Packages/KeyboardPreviewUI/Sources/KeyboardPreviewUI/CandidateCollectionView.swift:15`.
All remaining `KeyboardViewController+Bootstrap.swift` citations in this document
shift by exactly +1 for the same import.

**N-4, repeated for the implementer.** `case inputAction = "input.action"` was
never emitted by any code path as of `2343ca0` and still is not: a
repository-wide search returns the declaration only. Two older evidence
documents claim otherwise; those rows are not inherited into this design.
