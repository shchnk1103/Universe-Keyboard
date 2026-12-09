import Foundation

/// 本地诊断 journal 的内容无关事件。
///
/// 这个类型是跨 target 的持久化协议，不接受自由文本。若需要新的诊断维度，
/// 必须先扩展下面的受控枚举并经过 ADR 0027 要求的字段审查。
public struct DiagnosticEvent: Codable, Sendable, Equatable {
    public static let schemaVersion = 5

    // Reader compatibility is independent of the production writer. Never admit future versions
    // implicitly: each supported version must retain its own code/payload contract.
    static func supportsReading(schemaVersion: Int) -> Bool {
        [3, 4, 5, 6, 7].contains(schemaVersion)
    }

    static func supportsWakeMarkers(schemaVersion: Int) -> Bool {
        schemaVersion == 4 || schemaVersion == 6 || schemaVersion == 7
    }

    /// S1c: the two T9 codes and their payload exist only in schema v7.
    static func supportsT9Diagnostics(schemaVersion: Int) -> Bool {
        schemaVersion == 7
    }

    /// REL-106: the Tier A first-key vocabulary (14 durations, the device class
    /// kind, the prewarm flags/reason and the appearance ordinal) exists only in
    /// schema v7. Older readers must reject the record instead of partially
    /// reading it, so the gate is not folded into any earlier version.
    public static func supportsFirstKeyDiagnostics(schemaVersion: Int) -> Bool {
        schemaVersion == 7
    }

    /// RIME-PERF-107 P1: closed deploy-stage timers exist only in schema v7.
    /// Older readers must reject the record (incomplete) instead of partially
    /// reading unknown duration names.
    public static func supportsDeployStageTimers(schemaVersion: Int) -> Bool {
        schemaVersion == 7
    }

    static func supportsTypoRecall(schemaVersion: Int) -> Bool {
        schemaVersion == 5 || schemaVersion == 6 || schemaVersion == 7
    }

    public enum Origin: String, Codable, CaseIterable, Sendable {
        case mainApp = "main_app"
        case keyboardExtension = "keyboard_extension"
    }

    public enum Code: String, Codable, CaseIterable, Sendable {
        case journalStarted = "journal.started"
        case journalResumed = "journal.resumed"
        case journalDropped = "journal.dropped"
        case journalUnavailable = "journal.unavailable"
        case presentationAppeared = "presentation.appeared"
        case presentationFrame = "presentation.frame"
        case touchTerminal = "touch.terminal"
        case inputAction = "input.action"
        case rimeOwnerPublished = "rime.owner.published"
        case uiApplied = "ui.applied"
        case candidateVisibilityChanged = "candidate.visibility_changed"
        case candidateTouchRouted = "candidate.touch_routed"
        case candidateGestureTerminal = "candidate.gesture_terminal"
        case candidateSelectionDelivered = "candidate.selection_delivered"
        case candidateCommitTrace = "candidate.commit_trace"
        /// PF054: content-free partial-commit `finalText` splice observation.
        case partialCommitOverlap = "partial_commit.overlap"
        case schemeDeliveryPhaseChanged = "scheme_delivery.phase_changed"
        case schemeDeliveryIntegrityFailed = "scheme_delivery.integrity_failed"
        case schemeDeliveryFallback = "scheme_delivery.fallback"
        case schemeDeliveryTerminal = "scheme_delivery.terminal"
        case runtimeRoutePhaseChanged = "runtime_route.phase_changed"
        case rimeSyncInvoked = "rime_sync.invoked"
        case rimeSyncPhaseChanged = "rime_sync.phase_changed"
        case rimeSyncSkipped = "rime_sync.skipped"
        case rimeSyncTerminal = "rime_sync.terminal"
        /// REL-105-D3A (G-A1/G-A2): one content-free schema-switch anchor.
        case schemaSwitchAnchored = "schema_switch.anchored"
        /// INT-003: debounce work-item armed after eligibility (HF-gated).
        case typoRecallDebounceScheduled = "typo_recall.debounce_scheduled"
        /// INT-003: prior pending debounce cancelled on re-schedule or invalidate.
        case typoRecallDebounceCancelled = "typo_recall.debounce_cancelled"
        /// INT-003: hard invalidate bumped recallEpoch.
        case typoRecallEpochBumped = "typo_recall.epoch_bumped"
        /// INT-003: in-flight fence / yield / apply discarded as stale.
        case typoRecallFenceDiscarded = "typo_recall.fence_discarded"
        /// INT-003: contextual correction query about to run.
        case typoRecallQueryBegin = "typo_recall.query_begin"
        /// INT-003: contextual correction query finished with a finite Reason.
        case typoRecallQueryOutcome = "typo_recall.query_outcome"
        /// INT-003 P1: one content-free terminal measurement per facade invocation.
        case typoRecallQueryMeasured = "typo_recall.query_measured"
        case keyboardLifecyclePhaseChanged = "keyboard.lifecycle.phase_changed"
        case rimeResumePhaseChanged = "rime.resume.phase_changed"
        case textProxyOperationPhaseChanged = "text_proxy.operation_phase_changed"
        /// 009 S1c: one T9 pinyin-cycle terminal result (v7 only, typed payload).
        case t9CycleResult = "t9.cycle_result"
        /// 009 S1c: one T9 delete-path result (v7 only, typed payload).
        case t9DeletePath = "t9.delete_path"
        /// PERF-106-PHASE1-001: one content-free memory-warning anchor carrying
        /// the bounded memory/thermal fields. Rime lifecycle is never touched.
        case memoryWarning = "memory.warning"
        /// REL-105-D3B: main-App drag-end commitIntensity entry (instrumentation only).
        case hapticCompletionCommit = "haptic.completion_commit"
        /// REL-105-D3B: main-App silent-gate exit in commitIntensity (haptic disabled).
        case hapticSilentGate = "haptic.silent_gate"
        /// REL-105-D3B: main-App preview coordinator impactOccurred invocation.
        case hapticCompletionImpact = "haptic.completion_impact"
        /// REL-105-D3B: keyboard-extension playHaptic impactOccurred invocation.
        case hapticExtensionImpact = "haptic.extension_impact"
        /// RIME-PERF-107 P1: main-App deploy-stage timers (prepare/maintenance/smoke/publish).
        case deployStageTimed = "deploy.stage_timed"
    }

    public enum Reason: String, Codable, CaseIterable, Sendable {
        case queueFull = "queue_full"
        case suspended = "suspended"
        case appGroupUnavailable = "app_group_unavailable"
        case directoryUnavailable = "directory_unavailable"
        case lockBusy = "lock_busy"
        case diskFull = "disk_full"
        case ioFailure = "io_failure"
        case generationChanged = "generation_changed"
        case writerReclaimed = "writer_reclaimed"
        case highFidelityExpired = "high_fidelity_expired"
        /// INT-003 query outcome: fence held and candidates returned.
        case typoRecallQuerySucceeded = "typo_recall_query_succeeded"
        /// INT-003 query outcome: fence mismatch / stale discard after query.
        case typoRecallQueryDiscarded = "typo_recall_query_discarded"
        /// INT-003 query outcome: operation cancelled before/during query.
        case typoRecallQueryCancelled = "typo_recall_query_cancelled"
        /// PF054 splice-point marker: `finishNormalCandidateSelection`.
        case partialCommitPathFinish = "partial_commit_path_finish"
        /// PF054 splice-point marker: `applyRimeOutputPreservingPartialCommit`.
        case partialCommitPathPreserve = "partial_commit_path_preserve"
        /// REL-105-D3B: commitIntensity exited at the silent gate because the
        /// haptic toggle is disabled — no vibration was attempted.
        case hapticDisabled = "haptic_disabled"
        /// REL-106: the S0 clock-domain validation failed, so the process start
        /// (and therefore prewarmed / since_process_start) is unavailable.
        case prewarmUnknown = "prewarm_unknown"
    }

    public enum CountMetric: String, Codable, CaseIterable, Sendable {
        case traceEntry = "trace_entry"
        case traceSyncInsert = "sync_insert"
        case traceSyncSetMarked = "sync_set_marked"
        case traceSyncClearMarked = "sync_clear_marked"
        case traceSyncUnmark = "sync_unmark"
        case traceSyncDelete = "sync_delete"
        case traceAsyncInsert = "async_insert"
        case traceAsyncSetMarked = "async_set_marked"
        case traceAsyncClearMarked = "async_clear_marked"
        case traceAsyncUnmark = "async_unmark"
        case traceAsyncDelete = "async_delete"
        case traceSinceMarked = "did_change_since_marked_write"
        case traceChanges = "did_change_in_window"
        case traceSuppressed = "repeat_suppressed"
        case traceRejected = "guard_rejected"
        case traceOccurrencePre = "occurrence_pre_commit"
        case traceOccurrenceFirstChange = "occurrence_first_did_change"
        case traceOccurrenceClose = "occurrence_at_close"
        case traceCloseReason = "close_reason"

        case partialCommitConfirmedLen = "partial_commit_confirmed_len"
        case partialCommitCommittedLen = "partial_commit_committed_len"
        case partialCommitOverlapLen = "partial_commit_overlap_len"

        case droppedEventCount = "dropped_event_count"
        case queueDepth = "queue_depth"
        case candidateCount = "candidate_count"
        case visibleCandidateCellCount = "visible_candidate_cell_count"
        case highlightedKeyCount = "highlighted_key_count"
        case revision = "revision"
        case sessionEpoch = "session_epoch"
        case generation = "generation"
        /// 0 = upper, 1 = middle, 2 = lower. Kept coarse so diagnostics never
        /// persist precise pointer coordinates.
        case candidateTouchBand = "candidate_touch_band"
        /// Typo-recall fence epoch (content-free).
        case recallEpoch = "recall_epoch"
        /// Typo-recall composition revision (content-free).
        case compositionRevision = "composition_revision"
        /// Typo-recall operation ordinal (content-free).
        case operationOrdinal = "operation_ordinal"
        /// Normalized composition length only — never the text itself.
        case compositionLength = "composition_length"
        /// FNV-1a 32-bit of normalized composition; correlation fingerprint only.
        case compositionFingerprint = "composition_fingerprint"
        /// REL-105-D3B: rendered haptic intensity as integer percent 0–100
        /// (content-free; never the slider label text or any user text).
        case hapticIntensityPercent = "haptic_intensity_percent"
        /// REL-105-D3B: coarse hardware style ordinal (light=1, medium=2, heavy=3).
        case hapticStyleOrdinal = "haptic_style_ordinal"
        /// REL-106: 1 for the first appearance of the process, 2+ afterwards.
        /// Clamped to 1...255 so "255" means "255+".
        case appearanceOrdinal = "appearance_ordinal"
        /// PERF-106-PHASE1-001: process phys_footprint in whole megabytes,
        /// clamped to 0...4095 (Tier A bounded, content-free).
        case physFootprintMB = "phys_footprint_mb"
        /// PERF-106-PHASE1-001: os_proc_available_memory() headroom in whole
        /// megabytes, clamped to 0...4095 (Tier A bounded, content-free).
        case availableMemoryMB = "available_memory_mb"
    }

    public enum DurationMetric: String, Codable, CaseIterable, Sendable {
        case traceFirstWrite = "first_write_ms"
        case traceWindow = "window_ms"
        case traceSincePrevious = "since_previous_selection_ms"
        case elapsedMilliseconds = "elapsed_ms"
        case presentationAgeMilliseconds = "presentation_age_ms"

        // MARK: REL-106 first-key latency segments (schema v7 only)

        /// First key of the appearance: key path entry to the commit call.
        case firstKeyTotal = "first_key_total_ms"
        /// Process start to the anchor of the event carrying it.
        case sinceProcessStart = "since_process_start_ms"
        /// Appearance boundary to the anchor of the event carrying it.
        case sinceAppearance = "since_appearance_ms"
        /// Process start to the appearance boundary (the prewarm evidence).
        case processToFirstAppearance = "process_to_first_appearance_ms"
        /// librime `process_key`.
        case rimeProcessKey = "rime_process_key_ms"
        /// Output snapshot construction after `process_key`.
        case rimeOutputCollect = "rime_output_collect_ms"
        /// Engine return to the applied UI sync.
        case uiApply = "ui_apply_ms"
        /// `insertText` call duration.
        case commit = "commit_ms"
        /// Commit return to the next display tick (secondary, asynchronous).
        case commitToNextFrame = "commit_to_next_frame_ms"
        /// `RimeEngineImpl` startup phases, promoted from text to structured fields.
        case engineSetup = "engine_setup_ms"
        case engineInitialize = "engine_initialize_ms"
        case engineSession = "engine_session_ms"
        case engineSchema = "engine_schema_ms"
        /// Reserved: librime owns the load and exposes no timer, so this field is
        /// currently always unavailable and must never be reported as 0.
        case dictionaryLoad = "dictionary_load_ms"

        // MARK: RIME-PERF-107 P1 deploy-stage timers (schema v7 only, main-App)

        /// Builtin closure / App Group prepare before librime maintenance.
        case prepare = "prepare_ms"
        /// librime `start_maintenance` / join (and today the deployment-service
        /// schema/lua smoke that still runs inside the same `deploy()` call).
        case maintenance = "maintenance_ms"
        /// Post-maintenance verifies owned by the main-App deploy path.
        case smoke = "smoke_ms"
        /// Independent nine-key readiness publish after a successful deploy.
        case publish = "publish_ms"
    }

    /// Shared deploy-stage vocabulary so timer names cannot drift from the runbook.
    public enum DeployStage: String, Codable, CaseIterable, Sendable {
        case prepare
        case maintenance
        case smoke
        case publish

        public var durationMetric: DurationMetric {
            switch self {
            case .prepare: return .prepare
            case .maintenance: return .maintenance
            case .smoke: return .smoke
            case .publish: return .publish
            }
        }
    }

    public enum TypoRecallCandidateBucket: String, Codable, CaseIterable, Sendable {
        case zero
        case oneToThree = "one_to_three"
        case notApplicable = "not_applicable"

        public static func classify(
            candidates: [RimeCandidate],
            resultState: TypoCorrectionQueryResultState
        ) -> Self {
            guard resultState == .candidatesReturned else { return .notApplicable }
            return candidates.prefix(TypoCorrectionRecallRuntimeBudget.candidateLimit).isEmpty
                ? .zero
                : .oneToThree
        }
    }

    public enum TypoRecallQueryDisposition: String, Codable, CaseIterable, Sendable {
        case applied
        case discardedAfterFacade = "discarded_after_facade"
    }

    public enum TypoRecallQueryDurationState: String, Codable, CaseIterable, Sendable {
        case measured
        case saturated
        case clockRegression = "clock_regression"
    }

    public enum KeyboardLifecyclePhase: String, Codable, CaseIterable, Sendable {
        case viewWillAppear = "view_will_appear"
        case viewDidAppear = "view_did_appear"
        case viewWillDisappear = "view_will_disappear"
        case hostWillResignActive = "host_will_resign_active"
        case hostDidBecomeActive = "host_did_become_active"
    }

    public struct KeyboardLifecyclePayload: Codable, Sendable, Equatable {
        public let phase: KeyboardLifecyclePhase

        public init(phase: KeyboardLifecyclePhase) {
            self.phase = phase
        }
    }

    public enum RimeResumePhase: String, Codable, CaseIterable, Sendable {
        case started
        case sessionCreated = "session_created"
        case schemaSelected = "schema_selected"
        case ownerReady = "owner_ready"
        case completed
        case failed
    }

    public enum RimeResumeFailure: String, Codable, CaseIterable, Sendable {
        case engineUnavailable = "engine_unavailable"
        case sessionCreationFailed = "session_creation_failed"
        case schemaSelectionFailed = "schema_selection_failed"
        case ownerNotReady = "owner_not_ready"
    }

    public struct RimeResumePayload: Codable, Sendable, Equatable {
        public let phase: RimeResumePhase
        public let failure: RimeResumeFailure?
        public let sessionEpoch: UInt64?
        public let revision: UInt64?

        public init(
            phase: RimeResumePhase,
            failure: RimeResumeFailure? = nil,
            sessionEpoch: UInt64? = nil,
            revision: UInt64? = nil
        ) {
            precondition((phase == .failed) == (failure != nil))
            self.phase = phase
            self.failure = failure
            self.sessionEpoch = sessionEpoch
            self.revision = revision
        }

        fileprivate var isValid: Bool {
            (phase == .failed) == (failure != nil)
        }
    }

    public enum TextProxyOperation: String, Codable, CaseIterable, Sendable {
        case setMarkedText = "set_marked_text"
        case insertText = "insert_text"
        case unmarkText = "unmark_text"
    }

    public enum TextProxyPhase: String, Codable, CaseIterable, Sendable {
        case entered
        case returned
    }

    /// Closed 009 S1c payload. Cycle events carry the five cycle fields, delete events
    /// carry `branch`/`restored`; both carry the admission sequence and prior drops.
    /// No free text, candidate, raw input or composition content can be represented.
    public struct T9Payload: Codable, Sendable, Equatable {
        public let admissionSequence: UInt64
        public let priorDrops: Int
        public let terminal: T9CycleDiagnostic.Terminal?
        public let candidateBand: T9CycleDiagnostic.Band?
        public let preeditShape: T9CycleDiagnostic.Shape?
        public let usable: T9CycleDiagnostic.Flag?
        public let exact: T9CycleDiagnostic.Flag?
        public let branch: T9DeleteDiagnostic.Branch?
        public let restored: T9DeleteDiagnostic.Restored?

        public init(cycle: T9CycleDiagnostic) {
            admissionSequence = cycle.sequence
            priorDrops = min(max(cycle.priorDrops, 0), 255)
            terminal = cycle.terminal
            candidateBand = cycle.candidateBand
            preeditShape = cycle.preeditShape
            usable = cycle.usable
            exact = cycle.exact
            branch = nil
            restored = nil
        }

        public init(delete: T9DeleteDiagnostic) {
            admissionSequence = delete.sequence
            priorDrops = min(max(delete.priorDrops, 0), 255)
            terminal = nil
            candidateBand = nil
            preeditShape = nil
            usable = nil
            exact = nil
            branch = delete.branch
            restored = delete.restored
        }

        var isCyclePayload: Bool {
            terminal != nil && candidateBand != nil && preeditShape != nil
                && usable != nil && exact != nil && branch == nil && restored == nil
        }

        var isDeletePayload: Bool {
            branch != nil && restored != nil && terminal == nil && candidateBand == nil
                && preeditShape == nil && usable == nil && exact == nil
        }

        func isValid(for code: Code) -> Bool {
            guard (0...255).contains(priorDrops) else { return false }
            switch code {
            case .t9CycleResult: return isCyclePayload
            case .t9DeletePath: return isDeletePayload
            default: return false
            }
        }
    }

    public struct TextProxyPayload: Codable, Sendable, Equatable {
        public let operation: TextProxyOperation
        public let phase: TextProxyPhase

        public init(operation: TextProxyOperation, phase: TextProxyPhase) {
            self.operation = operation
            self.phase = phase
        }
    }

    /// Closed query metadata. This intentionally has no field for input, candidates,
    /// host content or a composition fingerprint.
    public struct TypoRecallQueryPayload: Codable, Sendable, Equatable {
        public let operationOrdinal: UInt64
        public let stage: TypoCorrectionRecallStage
        public let readiness: TypoCorrectionQueryReadiness
        public let resultState: TypoCorrectionQueryResultState
        public let returnedCandidateBucket: TypoRecallCandidateBucket
        public let disposition: TypoRecallQueryDisposition
        public let facadeElapsedMicroseconds: UInt32
        public let durationState: TypoRecallQueryDurationState

        public init(
            operationOrdinal: UInt64,
            stage: TypoCorrectionRecallStage,
            readiness: TypoCorrectionQueryReadiness,
            resultState: TypoCorrectionQueryResultState,
            returnedCandidateBucket: TypoRecallCandidateBucket,
            disposition: TypoRecallQueryDisposition,
            facadeElapsedMicroseconds: UInt32,
            durationState: TypoRecallQueryDurationState
        ) {
            precondition(
                Self.isValid(
                    readiness: readiness,
                    resultState: resultState,
                    returnedCandidateBucket: returnedCandidateBucket,
                    facadeElapsedMicroseconds: facadeElapsedMicroseconds,
                    durationState: durationState
                ),
                "Invalid typo-recall query measurement"
            )
            self.operationOrdinal = operationOrdinal
            self.stage = stage
            self.readiness = readiness
            self.resultState = resultState
            self.returnedCandidateBucket = returnedCandidateBucket
            self.disposition = disposition
            self.facadeElapsedMicroseconds = facadeElapsedMicroseconds
            self.durationState = durationState
        }

        private enum CodingKeys: String, CodingKey {
            case operationOrdinal, stage, readiness, resultState
            case returnedCandidateBucket, disposition, facadeElapsedMicroseconds, durationState
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let operationOrdinal = try container.decode(UInt64.self, forKey: .operationOrdinal)
            let stage = try container.decode(TypoCorrectionRecallStage.self, forKey: .stage)
            let readiness = try container.decode(
                TypoCorrectionQueryReadiness.self,
                forKey: .readiness
            )
            let resultState = try container.decode(
                TypoCorrectionQueryResultState.self,
                forKey: .resultState
            )
            let bucket = try container.decode(
                TypoRecallCandidateBucket.self,
                forKey: .returnedCandidateBucket
            )
            let disposition = try container.decode(
                TypoRecallQueryDisposition.self,
                forKey: .disposition
            )
            let elapsed = try container.decode(UInt32.self, forKey: .facadeElapsedMicroseconds)
            let durationState = try container.decode(
                TypoRecallQueryDurationState.self,
                forKey: .durationState
            )
            guard
                Self.isValid(
                    readiness: readiness,
                    resultState: resultState,
                    returnedCandidateBucket: bucket,
                    facadeElapsedMicroseconds: elapsed,
                    durationState: durationState
                )
            else {
                throw DecodingError.dataCorruptedError(
                    forKey: .resultState,
                    in: container,
                    debugDescription: "Invalid typo-recall query measurement"
                )
            }
            self.operationOrdinal = operationOrdinal
            self.stage = stage
            self.readiness = readiness
            self.resultState = resultState
            returnedCandidateBucket = bucket
            self.disposition = disposition
            facadeElapsedMicroseconds = elapsed
            self.durationState = durationState
        }

        public func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(operationOrdinal, forKey: .operationOrdinal)
            try container.encode(stage, forKey: .stage)
            try container.encode(readiness, forKey: .readiness)
            try container.encode(resultState, forKey: .resultState)
            try container.encode(returnedCandidateBucket, forKey: .returnedCandidateBucket)
            try container.encode(disposition, forKey: .disposition)
            try container.encode(facadeElapsedMicroseconds, forKey: .facadeElapsedMicroseconds)
            try container.encode(durationState, forKey: .durationState)
        }

        private static func isValid(
            readiness: TypoCorrectionQueryReadiness,
            resultState: TypoCorrectionQueryResultState,
            returnedCandidateBucket: TypoRecallCandidateBucket,
            facadeElapsedMicroseconds: UInt32,
            durationState: TypoRecallQueryDurationState
        ) -> Bool {
            let resultIsValid: Bool
            switch resultState {
            case .candidatesReturned:
                resultIsValid =
                    (readiness == .ready || readiness == .unknown)
                    && (returnedCandidateBucket == .zero || returnedCandidateBucket == .oneToThree)
            case .sidecarUnavailable:
                resultIsValid =
                    readiness == .unavailable
                    && returnedCandidateBucket == .notApplicable
            case .contextUnavailable:
                resultIsValid =
                    readiness == .ready
                    && returnedCandidateBucket == .notApplicable
            case .emptyInput, .zeroLimit:
                resultIsValid =
                    readiness == .unknown
                    && returnedCandidateBucket == .notApplicable
            }
            guard resultIsValid else { return false }
            switch durationState {
            case .measured:
                return true
            case .saturated:
                return facadeElapsedMicroseconds == UInt32.max
            case .clockRegression:
                return facadeElapsedMicroseconds == 0
            }
        }
    }

    public enum Flag: String, Codable, CaseIterable, Sendable {
        case tracePreeditBefore = "preedit_before"
        case tracePreeditAfter = "preedit_after_sync"
        case tracePartialAfter = "partial_after_sync"
        case traceDocumentChanged = "document_changed"
        case traceCounterCapped = "counter_capped"
        case partialCommitCommittedHasPrefix = "partial_commit_committed_has_prefix"
        case isHighFidelityEnabled = "high_fidelity_enabled"
        case isCandidateBarVisible = "candidate_bar_visible"
        case isKeyHighlighted = "key_highlighted"
        case didHitCandidateCell = "candidate_cell_hit"
        case didCandidatePanBegin = "candidate_pan_began"
        case wasCandidateTouchCancelled = "candidate_touch_cancelled"
        /// REL-105-D3B: extension-side cached haptic-enabled snapshot at
        /// impact invocation (content-free settings state only).
        case hapticEnabledCached = "haptic_enabled_cached"
        /// REL-106: the process existed well before the keyboard was requested.
        case prewarmed = "prewarmed"
        /// REL-106: the prewarm class could be determined (the S0 anchor is valid).
        case prewarmDetermined = "prewarm_determined"
        /// PERF-106-PHASE1-001: thermalState was .serious or .critical at the
        /// anchor (content-free, bounded).
        case thermalElevated = "thermal_elevated"
        /// PERF-106-PHASE1-001: Low Power Mode was enabled at the anchor.
        case lowPowerModeEnabled = "low_power_mode_enabled"
    }

    /// Content-free vertical bucket used by the Debug candidate touch probe.
    public enum CandidateTouchBand: Int, Codable, CaseIterable, Sendable {
        case upper = 0
        case middle = 1
        case lower = 2

        public static func classify(y: Double, height: Double) -> Self {
            guard height > 0 else { return .middle }
            let normalizedY = min(max(y / height, 0), 1)
            if normalizedY < 1.0 / 3.0 { return .upper }
            if normalizedY < 2.0 / 3.0 { return .middle }
            return .lower
        }
    }

    /// 每个字段的 name、type 和允许值均由枚举约束，避免日志绕过隐私审查。
    public enum Field: Codable, Sendable, Equatable {
        case count(CountMetric, Int)
        case duration(DurationMetric, Int)
        case flag(Flag, Bool)
        case reason(Reason)
        case typoRecallQuery(TypoRecallQueryPayload)
        /// REL-106: coarse, content-free hardware bucket. A new wire kind, not a
        /// new value in an existing one, so pre-change readers reject the record.
        case deviceClass(DeviceClass)

        private enum CodingKeys: String, CodingKey {
            case type
            case name
            case integerValue
            case booleanValue
            case reason
            case typoRecallQuery
        }

        private enum Kind: String, Codable {
            case count
            case duration
            case flag
            case reason
            case typoRecallQuery
            case deviceClass
        }

        /// The single pinned wire name of the device-class field.
        public static let deviceClassFieldName = "device_class"

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            switch try container.decode(Kind.self, forKey: .type) {
            case .count:
                self = .count(
                    try container.decode(CountMetric.self, forKey: .name),
                    try container.decode(Int.self, forKey: .integerValue)
                )
            case .duration:
                self = .duration(
                    try container.decode(DurationMetric.self, forKey: .name),
                    try container.decode(Int.self, forKey: .integerValue)
                )
            case .flag:
                self = .flag(
                    try container.decode(Flag.self, forKey: .name),
                    try container.decode(Bool.self, forKey: .booleanValue)
                )
            case .reason:
                self = .reason(try container.decode(Reason.self, forKey: .reason))
            case .typoRecallQuery:
                self = .typoRecallQuery(
                    try container.decode(TypoRecallQueryPayload.self, forKey: .typoRecallQuery)
                )
            case .deviceClass:
                self = .deviceClass(
                    try container.decode(DeviceClass.self, forKey: .integerValue)
                )
            }
        }

        public func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            switch self {
            case let .count(name, value):
                try container.encode(Kind.count, forKey: .type)
                try container.encode(name, forKey: .name)
                try container.encode(value, forKey: .integerValue)
            case let .duration(name, value):
                try container.encode(Kind.duration, forKey: .type)
                try container.encode(name, forKey: .name)
                try container.encode(value, forKey: .integerValue)
            case let .flag(name, value):
                try container.encode(Kind.flag, forKey: .type)
                try container.encode(name, forKey: .name)
                try container.encode(value, forKey: .booleanValue)
            case let .reason(reason):
                try container.encode(Kind.reason, forKey: .type)
                try container.encode(reason, forKey: .reason)
            case let .typoRecallQuery(payload):
                try container.encode(Kind.typoRecallQuery, forKey: .type)
                try container.encode(payload, forKey: .typoRecallQuery)
            case let .deviceClass(deviceClass):
                try container.encode(Kind.deviceClass, forKey: .type)
                try container.encode(Self.deviceClassFieldName, forKey: .name)
                try container.encode(deviceClass.rawValue, forKey: .integerValue)
            }
        }
    }

    public enum RimeSyncSource: String, Codable, CaseIterable, Sendable {
        case foregroundAutomatic = "foreground_automatic"
        case backgroundAutomatic = "background_automatic"
    }

    public enum RimeSyncPhase: String, Codable, CaseIterable, Sendable {
        case standardRimeData = "standard_rime_data"
        case privateSettings = "private_settings"
    }

    public enum RimeSyncPhaseResult: String, Codable, CaseIterable, Sendable {
        case started
        case completed
    }

    public enum RimeSyncSkipReason: String, Codable, CaseIterable, Sendable {
        case disabled
        case standardRimeDataDisabled = "standard_rime_data_disabled"
        case privateSettingsDisabled = "private_settings_disabled"
        case notConfigured = "not_configured"
        case waitingForFirstManualSync = "waiting_for_first_manual_sync"
        case coolingDown = "cooling_down"
        case keyboardActive = "keyboard_active"
        case processBusy = "process_busy"
        case modelBusy = "model_busy"
    }

    public enum RimeSyncTerminalResult: String, Codable, CaseIterable, Sendable {
        case completed
        case failed
        case cancelled
        case expired
    }

    /// Finite failure classes only. Raw error domains, paths and provider text
    /// are intentionally excluded from the persisted protocol.
    public enum RimeSyncFailure: String, Codable, CaseIterable, Sendable {
        case accessDenied = "access_denied"
        case keychainAccessDenied = "keychain_access_denied"
        case invalidInstallationID = "invalid_installation_id"
        case invalidInstallationConfiguration = "invalid_installation_configuration"
        case unavailableUserDirectory = "unavailable_user_directory"
        case unavailableSyncDirectory = "unavailable_sync_directory"
        case standardSynchronizationFailed = "standard_synchronization_failed"
        case missingEncryptionKey = "missing_encryption_key"
        case unsupportedFormat = "unsupported_format"
        case packageTooLarge = "package_too_large"
        case corruptedPackage = "corrupted_package"
        case remoteConflict = "remote_conflict"
        case transport
        case localIO = "local_io"
        case unknown
    }

    public struct RimeSyncContext: Codable, Sendable, Equatable {
        public let operationID: UUID
        public let source: RimeSyncSource

        public init(operationID: UUID, source: RimeSyncSource) {
            self.operationID = operationID
            self.source = source
        }
    }

    public struct RimeSyncInvocationEvent: Codable, Sendable, Equatable {
        public let context: RimeSyncContext
        public let requestedPhases: [RimeSyncPhase]

        public init(context: RimeSyncContext, requestedPhases: [RimeSyncPhase]) {
            self.context = context
            self.requestedPhases = requestedPhases
        }

        fileprivate var isValid: Bool {
            !requestedPhases.isEmpty && Set(requestedPhases).count == requestedPhases.count
        }
    }

    public struct RimeSyncPhaseEvent: Codable, Sendable, Equatable {
        public let context: RimeSyncContext
        public let phase: RimeSyncPhase
        public let result: RimeSyncPhaseResult

        public init(
            context: RimeSyncContext,
            phase: RimeSyncPhase,
            result: RimeSyncPhaseResult
        ) {
            self.context = context
            self.phase = phase
            self.result = result
        }
    }

    public struct RimeSyncSkippedEvent: Codable, Sendable, Equatable {
        public let context: RimeSyncContext
        public let reason: RimeSyncSkipReason

        public init(context: RimeSyncContext, reason: RimeSyncSkipReason) {
            self.context = context
            self.reason = reason
        }
    }

    public struct RimeSyncTerminalEvent: Codable, Sendable, Equatable {
        public let context: RimeSyncContext
        public let result: RimeSyncTerminalResult
        public let phase: RimeSyncPhase?
        public let failure: RimeSyncFailure?

        public init(
            context: RimeSyncContext,
            result: RimeSyncTerminalResult,
            phase: RimeSyncPhase? = nil,
            failure: RimeSyncFailure? = nil
        ) {
            self.context = context
            self.result = result
            self.phase = phase
            self.failure = failure
        }

        fileprivate var isValid: Bool {
            switch result {
            case .completed:
                return phase == nil && failure == nil
            case .failed:
                return phase != nil && failure != nil
            case .cancelled, .expired:
                return failure == nil
            }
        }
    }

    public enum RimeSyncPayload: Codable, Sendable, Equatable {
        case invoked(RimeSyncInvocationEvent)
        case phaseChanged(RimeSyncPhaseEvent)
        case skipped(RimeSyncSkippedEvent)
        case terminal(RimeSyncTerminalEvent)

        var code: Code {
            switch self {
            case .invoked: .rimeSyncInvoked
            case .phaseChanged: .rimeSyncPhaseChanged
            case .skipped: .rimeSyncSkipped
            case .terminal: .rimeSyncTerminal
            }
        }

        var isValid: Bool {
            switch self {
            case .invoked(let event): event.isValid
            case .phaseChanged, .skipped: true
            case .terminal(let event): event.isValid
            }
        }
    }

    /// REL-105-D3A (G-A1/G-A2): closed, content-free anchor vocabulary for the
    /// D3 schema-switch chain (materialize → schema_list_append → deployment
    /// trigger → startup selection). No free text: schema identity is a closed
    /// enum of the shipped schema IDs; anything unrepresented is omitted.
    public enum SchemaSwitchStage: String, Codable, CaseIterable, Sendable {
        case materialize
        case schemaListAppend = "schema_list_append"
        case deploymentTrigger = "deployment_trigger"
        case startupSelection = "startup_selection"
    }

    public enum SchemaSwitchOutcome: String, Codable, CaseIterable, Sendable {
        case started
        case succeeded
        case skipped
        /// Fail-closed style: realized schema ≠ requested schema.
        case degraded
        case failed
    }

    public enum SchemaSwitchSchema: String, Codable, CaseIterable, Sendable {
        case lunaPinyin = "luna_pinyin"
        case lunaPinyinT9 = "luna_pinyin_t9"
        case rimeIce = "rime_ice"
        case t9
        case wanxiang
        case wanxiangT9i = "wanxiang_t9i"
        case doublePinyinFlypy = "double_pinyin_flypy"
        case doublePinyinZrm = "double_pinyin"

        /// Nil for schema IDs outside the closed allowlist; callers omit the
        /// field instead of widening the protocol.
        public init?(schemaID: String) {
            self.init(rawValue: schemaID)
        }
    }

    public enum SchemaSwitchSkipReason: String, Codable, CaseIterable, Sendable {
        /// Deployment trigger arrived while another deployment was in flight.
        case deploymentInFlight = "deployment_in_flight"
        case materializedFileMissing = "materialized_file_missing"
        case pendingMismatch = "pending_mismatch"
        case enumerationUnavailable = "enumeration_unavailable"
    }

    public enum SchemaSwitchFailure: String, Codable, CaseIterable, Sendable {
        case materializeWriteFailed = "materialize_write_failed"
        case noSelectableSchema = "no_selectable_schema"
    }

    public struct SchemaSwitchAnchor: Codable, Sendable, Equatable {
        public let operationID: UUID
        public let stage: SchemaSwitchStage
        public let outcome: SchemaSwitchOutcome
        public let requestedSchema: SchemaSwitchSchema?
        public let realizedSchema: SchemaSwitchSchema?
        public let hostSchema: SchemaSwitchSchema?
        public let skipReason: SchemaSwitchSkipReason?
        public let failure: SchemaSwitchFailure?

        public init(
            operationID: UUID,
            stage: SchemaSwitchStage,
            outcome: SchemaSwitchOutcome,
            requestedSchema: SchemaSwitchSchema? = nil,
            realizedSchema: SchemaSwitchSchema? = nil,
            hostSchema: SchemaSwitchSchema? = nil,
            skipReason: SchemaSwitchSkipReason? = nil,
            failure: SchemaSwitchFailure? = nil
        ) {
            self.operationID = operationID
            self.stage = stage
            self.outcome = outcome
            self.requestedSchema = requestedSchema
            self.realizedSchema = realizedSchema
            self.hostSchema = hostSchema
            self.skipReason = skipReason
            self.failure = failure
        }

        var isValid: Bool {
            switch outcome {
            case .started, .succeeded:
                guard skipReason == nil, failure == nil else { return false }
                if stage == .materialize { return requestedSchema != nil }
                return true
            case .skipped:
                return skipReason != nil && failure == nil
            case .failed:
                guard failure != nil, skipReason == nil else { return false }
                if stage == .startupSelection { return realizedSchema == nil }
                return true
            case .degraded:
                return skipReason == nil && failure == nil
                    && requestedSchema != nil && realizedSchema != nil
                    && requestedSchema != realizedSchema
            }
        }
    }

    public enum SchemaSwitchPayload: Codable, Sendable, Equatable {
        case anchor(SchemaSwitchAnchor)

        var code: Code {
            .schemaSwitchAnchored
        }

        var isValid: Bool {
            switch self {
            case .anchor(let event): event.isValid
            }
        }
    }

    public enum SchemeArtifactIdentity: String, Codable, Sendable {
        case rimeIce20260630675D23B0 = "rime_ice_20260630_675d23b0"
        case rimeIceNightlyF60AA4F3 = "rime_ice_nightly_f60aa4f3"
        case wanxiang1759CNB9BFCGitHub73F8 = "wanxiang_17_5_9_cnb9bfc_github73f8"
    }

    public enum SchemeStagedIdentity: String, Codable, Sendable {
        case rimeIce20260630Plan1Post1 = "rime_ice_20260630_plan1_post1"
        case rimeIce20260630Plan2Post2 = "rime_ice_20260630_plan2_post2"
        case rimeIceNightlyPlan1Post1 = "rime_ice_nightly_plan1_post1"
        case wanxiang1759Plan1Post1 = "wanxiang_17_5_9_plan1_post1"
        case wanxiang1759Plan2Post2 = "wanxiang_17_5_9_plan2_post2"
    }

    public enum SchemeSource: String, Codable, Sendable {
        case nju
        case github
        case cnb
    }

    public enum SchemeHost: String, Codable, Sendable {
        case nju = "mirror.nju.edu.cn"
        case github = "github.com"
        case githubRelease = "release-assets.githubusercontent.com"
        case githubObjects = "objects.githubusercontent.com"
        case cnb = "cnb.cool"
        case cnbAsset = "asset.cnb.cool"
    }

    public enum SchemeDeliveryPhase: String, Codable, Sendable {
        case selecting
        case downloading
        case verifyingArchiveSize = "verifying_archive_size"
        case verifyingArchiveDigest = "verifying_archive_digest"
        case cleanup
        case extracting
        case postProcessing = "post_processing"
        case verifyingStagedContent = "verifying_staged_content"
        case installing
        case deploying
        case committingReceipt = "committing_receipt"
    }

    public enum SchemeDeliveryResult: String, Codable, Sendable {
        case started
        case succeeded
        case failed
        case cancelled
    }

    /// Content-free route reconciliation phases owned by the Main App.
    public enum RuntimeRoutePhase: String, Codable, Sendable {
        case before
        case reconciliation
        case fallbackDeploy = "fallback_deploy"
        case staging
        case commit
        case rollbackDeploy = "rollback_deploy"
        case inactive
    }

    public enum RuntimeRouteResult: String, Codable, Sendable {
        case started
        case succeeded
        case failed
        case skipped
        case recoveryIncomplete = "recovery_incomplete"
    }

    public enum RuntimeRouteSchema: String, Codable, Sendable {
        case lunaPinyin = "luna_pinyin"
        case rimeIce = "rime_ice"
        case wanxiang
        case t9
    }

    public enum RuntimeRouteLayout: String, Codable, Sendable {
        case twentySixKey = "26_key"
        case nineKey = "9_key"
    }

    public enum RuntimeRouteState: String, Codable, Sendable {
        case ready
        case failClosed = "fail_closed"
    }

    public enum SchemeDeliveryFallbackReason: String, Codable, Sendable {
        case archiveSize = "archive_size"
        case archiveDigest = "archive_digest"
        case transport
    }

    public enum SchemeDeliveryTerminalResult: String, Codable, Sendable {
        case completed
        case failed
        case cancelled
    }

    /// Finite terminal classification for local diagnosis. It deliberately
    /// carries no raw NSError text, URL or file path.
    public enum SchemeDeliveryTerminalFailure: String, Codable, Sendable {
        case transport
        case allSourcesUnavailable = "all_sources_unavailable"
        case sourceArtifactChanged = "source_artifact_changed"
        case allSourcesArchiveSize = "all_sources_archive_size"
        case allSourcesArchiveDigest = "all_sources_archive_digest"
        case allSourcesMixedIntegrity = "all_sources_mixed_integrity"
        case archiveSize = "archive_size"
        case archiveDigest = "archive_digest"
        case stagedContent = "staged_content"
        case invalidManifest = "invalid_manifest"
        case temporaryArtifact = "temporary_artifact"
        case cleanup
        case extraction
        case postProcessing = "post_processing"
        case localIO = "local_io"
        case deployment
    }

    public struct SchemeDeliveryAttempt: Codable, Sendable, Equatable {
        public let value: Int

        public init?(_ value: Int) {
            guard (1...8).contains(value) else { return nil }
            self.value = value
        }

        public init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer().decode(Int.self)
            guard let validated = Self(value) else {
                throw DecodingError.dataCorrupted(
                    .init(codingPath: decoder.codingPath, debugDescription: "attempt outside 1...8")
                )
            }
            self = validated
        }

        public func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            try container.encode(value)
        }
    }

    public struct DigestPrefix16: Codable, Sendable, Equatable {
        public let value: String

        public init?(fullDigest: String) {
            guard fullDigest.count == 64 else { return nil }
            self.init(rawValue: String(fullDigest.prefix(16)))
        }

        public init?(rawValue: String) {
            let allowed = CharacterSet(charactersIn: "0123456789abcdef")
            guard rawValue.count == 16,
                rawValue.unicodeScalars.allSatisfy(allowed.contains)
            else { return nil }
            value = rawValue
        }

        public init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer().decode(String.self)
            guard let validated = Self(rawValue: value) else {
                throw DecodingError.dataCorrupted(
                    .init(codingPath: decoder.codingPath, debugDescription: "invalid digest prefix")
                )
            }
            self = validated
        }

        public func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            try container.encode(value)
        }
    }

    public struct SchemeDeliveryContext: Codable, Sendable, Equatable {
        public let operationID: UUID
        public let artifact: SchemeArtifactIdentity
        public let stagedIdentity: SchemeStagedIdentity

        public init(
            operationID: UUID,
            artifact: SchemeArtifactIdentity,
            stagedIdentity: SchemeStagedIdentity
        ) {
            self.operationID = operationID
            self.artifact = artifact
            self.stagedIdentity = stagedIdentity
        }
    }

    /// Bounded probe metadata only: never include a raw URL, error string or input text.
    public enum SchemeSourceProbeFailure: String, Codable, Sendable {
        case transport
        case nonHTTP = "non_http"
        case httpStatus = "http_status"
        case redirectHost = "redirect_host"
        case archiveSize = "archive_size"
    }

    public struct SchemeDeliveryPhaseEvent: Codable, Sendable, Equatable {
        public let context: SchemeDeliveryContext
        public let attempt: SchemeDeliveryAttempt?
        public let source: SchemeSource?
        public let host: SchemeHost?
        public let phase: SchemeDeliveryPhase
        public let result: SchemeDeliveryResult
        public let probeFailure: SchemeSourceProbeFailure?

        public init(
            context: SchemeDeliveryContext,
            attempt: SchemeDeliveryAttempt?,
            source: SchemeSource?,
            host: SchemeHost?,
            phase: SchemeDeliveryPhase,
            result: SchemeDeliveryResult,
            probeFailure: SchemeSourceProbeFailure? = nil
        ) {
            self.context = context
            self.attempt = attempt
            self.source = source
            self.host = host
            self.phase = phase
            self.result = result
            self.probeFailure = probeFailure
        }
    }

    public enum SchemeIntegrityObservation: Codable, Sendable, Equatable {
        case archiveSize(expected: Int64, actual: Int64)
        case archiveDigest(expected: DigestPrefix16, actual: DigestPrefix16)
        case stagedContent(expected: DigestPrefix16, actual: DigestPrefix16)
    }

    public struct SchemeDeliveryIntegrityEvent: Codable, Sendable, Equatable {
        public let context: SchemeDeliveryContext
        public let attempt: SchemeDeliveryAttempt
        public let source: SchemeSource
        public let host: SchemeHost
        public let phase: SchemeDeliveryPhase
        public let observation: SchemeIntegrityObservation

        public init(
            context: SchemeDeliveryContext,
            attempt: SchemeDeliveryAttempt,
            source: SchemeSource,
            host: SchemeHost,
            observation: SchemeIntegrityObservation
        ) {
            self.context = context
            self.attempt = attempt
            self.source = source
            self.host = host
            switch observation {
            case .archiveSize: phase = .verifyingArchiveSize
            case .archiveDigest: phase = .verifyingArchiveDigest
            case .stagedContent: phase = .verifyingStagedContent
            }
            self.observation = observation
        }
    }

    public struct SchemeDeliveryFallbackEvent: Codable, Sendable, Equatable {
        public let context: SchemeDeliveryContext
        public let fromAttempt: SchemeDeliveryAttempt
        public let toAttempt: SchemeDeliveryAttempt
        public let from: SchemeSource
        public let to: SchemeSource
        public let fromHost: SchemeHost?
        public let toHost: SchemeHost?
        public let reason: SchemeDeliveryFallbackReason

        public init(
            context: SchemeDeliveryContext,
            fromAttempt: SchemeDeliveryAttempt,
            toAttempt: SchemeDeliveryAttempt,
            from: SchemeSource,
            to: SchemeSource,
            fromHost: SchemeHost?,
            toHost: SchemeHost?,
            reason: SchemeDeliveryFallbackReason
        ) {
            precondition(from != to, "fallback source must change")
            precondition(toAttempt.value > fromAttempt.value, "fallback attempt must advance")
            self.context = context
            self.fromAttempt = fromAttempt
            self.toAttempt = toAttempt
            self.from = from
            self.to = to
            self.fromHost = fromHost
            self.toHost = toHost
            self.reason = reason
        }
    }

    public struct SchemeDeliveryTerminalEvent: Codable, Sendable, Equatable {
        public let context: SchemeDeliveryContext
        public let result: SchemeDeliveryTerminalResult
        public let installed: Bool
        public let deployed: Bool
        public let failure: SchemeDeliveryTerminalFailure?

        public init(
            context: SchemeDeliveryContext,
            result: SchemeDeliveryTerminalResult,
            installed: Bool,
            deployed: Bool,
            failure: SchemeDeliveryTerminalFailure? = nil
        ) {
            precondition(!deployed || installed, "deployed delivery must also be installed")
            precondition(
                result != .completed || (installed && deployed),
                "completed delivery must be installed and deployed"
            )
            precondition(
                (result == .failed) == (failure != nil),
                "only failed delivery has a terminal failure classification"
            )
            self.context = context
            self.result = result
            self.installed = installed
            self.deployed = deployed
            self.failure = failure
        }

        public init(context: SchemeDeliveryContext, result: SchemeDeliveryTerminalResult) {
            switch result {
            case .completed:
                self.init(context: context, result: result, installed: true, deployed: true)
            case .cancelled:
                self.init(context: context, result: result, installed: false, deployed: false)
            case .failed:
                preconditionFailure("failed terminal event requires a classification")
            }
        }
    }

    public enum SchemeDeliveryPayload: Codable, Sendable, Equatable {
        case phaseChanged(SchemeDeliveryPhaseEvent)
        case integrityFailed(SchemeDeliveryIntegrityEvent)
        case fallback(SchemeDeliveryFallbackEvent)
        case terminal(SchemeDeliveryTerminalEvent)

        var code: Code {
            switch self {
            case .phaseChanged: .schemeDeliveryPhaseChanged
            case .integrityFailed: .schemeDeliveryIntegrityFailed
            case .fallback: .schemeDeliveryFallback
            case .terminal: .schemeDeliveryTerminal
            }
        }

        var isValid: Bool {
            switch self {
            case .phaseChanged(let event):
                guard event.probeFailure == nil || (event.phase == .selecting && event.result == .failed) else {
                    return false
                }
                switch event.phase {
                case .selecting:
                    // Selection starts without a source and completes with one,
                    // before an archive attempt exists.
                    return event.attempt == nil && event.host == nil
                        && ((event.result == .started && event.source == nil)
                            || (event.result == .succeeded && event.source != nil)
                            || (event.result == .failed && event.source != nil && event.probeFailure != nil))
                case .downloading:
                    return event.attempt != nil && event.source != nil
                        && (event.result == .started || event.result == .succeeded)
                        && (event.result != .succeeded || event.host != nil)
                case .committingReceipt:
                    return event.attempt == nil && event.source == nil && event.host == nil
                        && (event.result == .started || event.result == .succeeded)
                case .verifyingArchiveSize, .verifyingArchiveDigest, .cleanup, .extracting,
                    .postProcessing, .verifyingStagedContent, .installing, .deploying:
                    return event.attempt != nil && event.source != nil && event.host != nil
                        && (event.result == .started || event.result == .succeeded)
                }
            case .integrityFailed:
                return true
            case .fallback(let event):
                return event.from != event.to && event.toAttempt.value > event.fromAttempt.value
            case .terminal(let event):
                return (!event.deployed || event.installed)
                    && (event.result != .completed || (event.installed && event.deployed))
                    && ((event.result == .failed) == (event.failure != nil))
            }
        }
    }

    public struct RuntimeRoutePhaseEvent: Codable, Sendable, Equatable {
        public let operationID: UUID
        public let phase: RuntimeRoutePhase
        public let result: RuntimeRouteResult
        public let schema: RuntimeRouteSchema
        public let layout: RuntimeRouteLayout
        public let state: RuntimeRouteState
        /// Monotonic elapsed time since the owning uninstall operation began.
        /// It contains no user content and is bounded at construction.
        public let elapsedMilliseconds: Int

        public init(
            operationID: UUID,
            phase: RuntimeRoutePhase,
            result: RuntimeRouteResult,
            schema: RuntimeRouteSchema,
            layout: RuntimeRouteLayout,
            state: RuntimeRouteState,
            elapsedMilliseconds: Int = 0
        ) {
            precondition((0...600_000).contains(elapsedMilliseconds))
            self.operationID = operationID
            self.phase = phase
            self.result = result
            self.schema = schema
            self.layout = layout
            self.state = state
            self.elapsedMilliseconds = elapsedMilliseconds
        }
    }

    public let schemaVersion: Int
    public let utcTimestamp: Date
    public let monotonicNanoseconds: UInt64
    public let origin: Origin
    public let processInstanceID: UUID
    public let localSequence: UInt64
    public let appearanceID: UUID?
    public let actionSequence: UInt64?
    public let code: Code
    public let level: Logger.Level
    public let category: Logger.Category
    public let fields: [Field]
    public let schemeDeliveryPayload: SchemeDeliveryPayload?
    public let runtimeRoutePayload: RuntimeRoutePhaseEvent?
    public let rimeSyncPayload: RimeSyncPayload?
    public let schemaSwitchPayload: SchemaSwitchPayload?
    public let keyboardLifecyclePayload: KeyboardLifecyclePayload?
    public let rimeResumePayload: RimeResumePayload?
    public let textProxyPayload: TextProxyPayload?
    public let t9Payload: T9Payload?

    public init(
        utcTimestamp: Date,
        monotonicNanoseconds: UInt64,
        origin: Origin,
        processInstanceID: UUID,
        localSequence: UInt64,
        appearanceID: UUID? = nil,
        actionSequence: UInt64? = nil,
        code: Code,
        level: Logger.Level,
        category: Logger.Category,
        fields: [Field] = [],
        schemeDeliveryPayload: SchemeDeliveryPayload? = nil,
        runtimeRoutePayload: RuntimeRoutePhaseEvent? = nil,
        rimeSyncPayload: RimeSyncPayload? = nil,
        schemaSwitchPayload: SchemaSwitchPayload? = nil
    ) {
        precondition(
            schemeDeliveryPayload?.code == code
                || (schemeDeliveryPayload == nil && !Self.schemeDeliveryCodes.contains(code)),
            "DiagnosticEvent code and scheme-delivery payload must match"
        )
        precondition(
            schemeDeliveryPayload == nil || (fields.isEmpty && schemeDeliveryPayload!.isValid),
            "Scheme-delivery payload must be valid and cannot use generic fields"
        )
        precondition(
            rimeSyncPayload?.code == code
                || (rimeSyncPayload == nil && !Self.rimeSyncCodes.contains(code)),
            "DiagnosticEvent code and RIME-sync payload must match"
        )
        precondition(
            rimeSyncPayload == nil || (fields.isEmpty && rimeSyncPayload!.isValid),
            "RIME-sync payload must be valid and cannot use generic fields"
        )
        precondition(
            schemaSwitchPayload?.code == code
                || (schemaSwitchPayload == nil && !Self.schemaSwitchCodes.contains(code)),
            "DiagnosticEvent code and schema-switch payload must match"
        )
        precondition(
            schemaSwitchPayload == nil || (fields.isEmpty && schemaSwitchPayload!.isValid),
            "Schema-switch payload must be valid and cannot use generic fields"
        )
        precondition(
            runtimeRoutePayload == nil || (code == .runtimeRoutePhaseChanged && fields.isEmpty),
            "DiagnosticEvent code and runtime-route payload must match"
        )
        precondition(
            [
                schemeDeliveryPayload != nil,
                runtimeRoutePayload != nil,
                rimeSyncPayload != nil,
                schemaSwitchPayload != nil,
            ]
            .filter { $0 }.count <= 1,
            "DiagnosticEvent cannot contain multiple composite payloads"
        )
        precondition(
            !Self.v4OnlyCodes.contains(code),
            "Wake diagnostic marker codes are reader-only in the v5 candidate"
        )
        precondition(
            !Self.t9Codes.contains(code),
            "T9 diagnostic codes are only constructible through the typed v7 factory"
        )
        precondition(
            Self.isValidTypoRecallQuery(code: code, schemaVersion: Self.schemaVersion, fields: fields),
            "Typo-recall query measurement requires one schema-v5 typed field"
        )
        schemaVersion = Self.schemaVersion
        self.utcTimestamp = utcTimestamp
        self.monotonicNanoseconds = monotonicNanoseconds
        self.origin = origin
        self.processInstanceID = processInstanceID
        self.localSequence = localSequence
        self.appearanceID = appearanceID
        self.actionSequence = actionSequence
        self.code = code
        self.level = level
        self.category = category
        self.fields = fields
        self.schemeDeliveryPayload = schemeDeliveryPayload
        self.runtimeRoutePayload = runtimeRoutePayload
        self.rimeSyncPayload = rimeSyncPayload
        self.schemaSwitchPayload = schemaSwitchPayload
        keyboardLifecyclePayload = nil
        rimeResumePayload = nil
        textProxyPayload = nil
        t9Payload = nil
    }

    static let t9Codes: Set<Code> = [.t9CycleResult, .t9DeletePath]

    /// 009 S1c typed factory. Only the T9 pump bridge calls it; it accepts the closed
    /// payload and nothing else, so no free text can enter the event.
    public static func makeV7T9Event(
        payload: T9Payload,
        code: Code,
        utcTimestamp: Date,
        monotonicNanoseconds: UInt64,
        origin: Origin,
        processInstanceID: UUID,
        localSequence: UInt64
    ) -> DiagnosticEvent? {
        guard origin == .keyboardExtension, t9Codes.contains(code), payload.isValid(for: code) else {
            return nil
        }
        return DiagnosticEvent(
            schemaVersion: 7,
            utcTimestamp: utcTimestamp,
            monotonicNanoseconds: monotonicNanoseconds,
            origin: origin,
            processInstanceID: processInstanceID,
            localSequence: localSequence,
            appearanceID: nil,
            actionSequence: nil,
            code: code,
            level: .debug,
            category: .engine,
            fields: [],
            schemeDeliveryPayload: nil,
            runtimeRoutePayload: nil,
            rimeSyncPayload: nil,
            keyboardLifecyclePayload: nil,
            rimeResumePayload: nil,
            textProxyPayload: nil,
            t9Payload: payload
        )
    }

    // MARK: - REL-106 first-key latency (Tier A, schema v7 only)

    /// The only event codes a first-key Tier A event may carry. `.inputAction`
    /// existed and was never emitted before this change (design N-4).
    public static let firstKeyEventCodes: Set<Code> = [
        .presentationAppeared,
        .rimeOwnerPublished,
        .inputAction,
        .presentationFrame,
    ]

    static let firstKeyDurationMetrics: Set<DurationMetric> = [
        .firstKeyTotal,
        .sinceProcessStart,
        .sinceAppearance,
        .processToFirstAppearance,
        .rimeProcessKey,
        .rimeOutputCollect,
        .uiApply,
        .commit,
        .commitToNextFrame,
        .engineSetup,
        .engineInitialize,
        .engineSession,
        .engineSchema,
        .dictionaryLoad,
    ]

    // PERF-106-PHASE1-001 code-r2 (F1, option a): the memory/thermal sample
    // rides on the Tier A anchors, so its four bounded fields join the v7
    // first-key vocabulary. Counts and flags stay clamped/bounded by
    // `ExtensionMemorySample` (0...4095 MB; booleans).
    static let firstKeyCountMetrics: Set<CountMetric> = [
        .appearanceOrdinal, .physFootprintMB, .availableMemoryMB,
    ]
    static let firstKeyFlags: Set<Flag> = [
        .prewarmed, .prewarmDetermined, .thermalElevated, .lowPowerModeEnabled,
    ]
    static let firstKeyReasons: Set<Reason> = [.prewarmUnknown]

    /// `appearance_ordinal` is clamped, not rejected: 255 means "255+".
    public static let appearanceOrdinalRange = 1...255

    public static func clampAppearanceOrdinal(_ value: Int) -> Int {
        min(max(value, appearanceOrdinalRange.lowerBound), appearanceOrdinalRange.upperBound)
    }

    /// The pinned envelope of a Tier A event. Derived from the code so an
    /// emission site cannot pick a level or category that the writer filters out
    /// inconsistently with the existing same-code records.
    static func firstKeyEnvelope(for code: Code) -> (level: Logger.Level, category: Logger.Category) {
        switch code {
        case .rimeOwnerPublished:
            return (.debug, .engine)
        case .inputAction:
            return (.debug, .performance)
        case .presentationAppeared, .presentationFrame:
            return (.info, .display)
        default:
            return (.debug, .general)
        }
    }

    /// REL-106 typed factory. Accepts only the first-key event codes, only the
    /// extension origin and only the closed first-key field vocabulary, so an
    /// out-of-vocabulary field is rejected at construction rather than relying on
    /// the writer's re-stamp. Order is preserved; every metric may appear once.
    public static func makeV7FirstKeyEvent(
        code: Code,
        fields: [Field],
        utcTimestamp: Date,
        monotonicNanoseconds: UInt64,
        origin: Origin,
        processInstanceID: UUID,
        localSequence: UInt64,
        appearanceID: UUID? = nil,
        actionSequence: UInt64? = nil
    ) -> DiagnosticEvent? {
        guard supportsFirstKeyDiagnostics(schemaVersion: 7), origin == .keyboardExtension,
            firstKeyEventCodes.contains(code)
        else { return nil }

        var accepted: [Field] = []
        accepted.reserveCapacity(fields.count)
        var seenSlots: UInt32 = 0
        for field in fields {
            guard let (slot, normalized) = firstKeyFieldSlot(field) else { return nil }
            let bit = UInt32(1) << slot
            guard seenSlots & bit == 0 else { return nil }
            seenSlots |= bit
            accepted.append(normalized)
        }

        let envelope = firstKeyEnvelope(for: code)
        return DiagnosticEvent(
            schemaVersion: 7,
            utcTimestamp: utcTimestamp,
            monotonicNanoseconds: monotonicNanoseconds,
            origin: origin,
            processInstanceID: processInstanceID,
            localSequence: localSequence,
            appearanceID: appearanceID,
            actionSequence: actionSequence,
            code: code,
            level: envelope.level,
            category: envelope.category,
            fields: accepted,
            schemeDeliveryPayload: nil,
            runtimeRoutePayload: nil,
            rimeSyncPayload: nil,
            keyboardLifecyclePayload: nil,
            rimeResumePayload: nil,
            textProxyPayload: nil,
            t9Payload: nil
        )
    }

    /// Maps one candidate field onto its vocabulary slot, normalizing the only
    /// clampable value (the appearance ordinal). Returns nil when the field is
    /// outside the closed vocabulary or carries a value the schema forbids.
    private static func firstKeyFieldSlot(_ field: Field) -> (slot: UInt32, field: Field)? {
        switch field {
        case let .duration(name, milliseconds):
            guard milliseconds >= 0, let slot = firstKeyDurationSlot(name) else { return nil }
            return (slot, .duration(name, milliseconds))
        case let .count(.appearanceOrdinal, value):
            return (20, .count(.appearanceOrdinal, clampAppearanceOrdinal(value)))
        case let .count(.physFootprintMB, value):
            return (25, .count(.physFootprintMB, value))
        case let .count(.availableMemoryMB, value):
            return (26, .count(.availableMemoryMB, value))
        case .count:
            return nil
        case let .flag(.prewarmed, value):
            return (21, .flag(.prewarmed, value))
        case let .flag(.prewarmDetermined, value):
            return (22, .flag(.prewarmDetermined, value))
        case let .flag(.thermalElevated, value):
            return (27, .flag(.thermalElevated, value))
        case let .flag(.lowPowerModeEnabled, value):
            return (28, .flag(.lowPowerModeEnabled, value))
        case .flag:
            return nil
        case let .reason(reason):
            guard firstKeyReasons.contains(reason) else { return nil }
            return (23, .reason(reason))
        case .deviceClass:
            return (24, field)
        case .typoRecallQuery:
            return nil
        }
    }

    private static func firstKeyDurationSlot(_ metric: DurationMetric) -> UInt32? {
        switch metric {
        case .firstKeyTotal: return 0
        case .sinceProcessStart: return 1
        case .sinceAppearance: return 2
        case .processToFirstAppearance: return 3
        case .rimeProcessKey: return 4
        case .rimeOutputCollect: return 5
        case .uiApply: return 6
        case .commit: return 7
        case .commitToNextFrame: return 8
        case .engineSetup: return 9
        case .engineInitialize: return 10
        case .engineSession: return 11
        case .engineSchema: return 12
        case .dictionaryLoad: return 13
        case .traceFirstWrite, .traceWindow, .traceSincePrevious, .elapsedMilliseconds,
            .presentationAgeMilliseconds, .prepare, .maintenance, .smoke, .publish:
            return nil
        }
    }

    /// A non-negative millisecond value, or nil when the delta is negative or not
    /// finite. Callers omit the field instead of clamping it to 0, because 0
    /// would claim "no cost" for a measurement that does not exist.
    public static func firstKeyMilliseconds(fromSeconds seconds: Double) -> Int? {
        guard seconds.isFinite, seconds >= 0 else { return nil }
        return Int((seconds * 1_000).rounded())
    }

    // MARK: - RIME-PERF-107 P1 deploy-stage timers (schema v7 only, main-App)

    public static let deployStageDurationMetrics: Set<DurationMetric> = [
        .prepare, .maintenance, .smoke, .publish,
    ]

    /// Typed v7 factory for main-App deploy-stage timers. Rejects extension
    /// origin, non-deploy codes, free-text, negative durations and out-of-
    /// vocabulary fields at construction time.
    public static func makeV7DeployStageTimerEvent(
        fields: [Field],
        utcTimestamp: Date,
        monotonicNanoseconds: UInt64,
        origin: Origin,
        processInstanceID: UUID,
        localSequence: UInt64
    ) -> DiagnosticEvent? {
        guard supportsDeployStageTimers(schemaVersion: 7), origin == .mainApp else { return nil }
        guard !fields.isEmpty else { return nil }

        var accepted: [Field] = []
        accepted.reserveCapacity(fields.count)
        var seen: Set<DurationMetric> = []
        for field in fields {
            guard case let .duration(name, milliseconds) = field else { return nil }
            guard milliseconds >= 0, deployStageDurationMetrics.contains(name) else { return nil }
            guard seen.insert(name).inserted else { return nil }
            accepted.append(.duration(name, milliseconds))
        }

        return DiagnosticEvent(
            schemaVersion: 7,
            utcTimestamp: utcTimestamp,
            monotonicNanoseconds: monotonicNanoseconds,
            origin: origin,
            processInstanceID: processInstanceID,
            localSequence: localSequence,
            appearanceID: nil,
            actionSequence: nil,
            code: .deployStageTimed,
            level: .info,
            category: .deployment,
            fields: accepted,
            schemeDeliveryPayload: nil,
            runtimeRoutePayload: nil,
            rimeSyncPayload: nil,
            keyboardLifecyclePayload: nil,
            rimeResumePayload: nil,
            textProxyPayload: nil,
            t9Payload: nil
        )
    }

    // MARK: S0 process-start anchor (design §S0, resolution (b))

    /// Tolerance for the S0 clock-domain validation. Legitimate launch-to-
    /// `bootstrapKeyboard()` latency stays well below this on measured cold
    /// launches (low hundreds of ms); any deep-sleep cycle since boot is larger.
    public static let firstKeyAnchorDeviationToleranceMilliseconds = 5_000

    /// Validates the two `sysctl` wall-clock anchors against the first in-process
    /// `CACurrentMediaTime()` marker. Returns the wall-elapsed-since-boot process
    /// start only when the derivation is non-negative and inside tolerance; nil
    /// means "unavailable", never 0.
    public static func validatedFirstKeyProcessStartSinceBootSeconds(
        processStartWallSeconds: Double,
        bootWallSeconds: Double,
        monotonicAtBootstrapSeconds: Double
    ) -> Double? {
        guard processStartWallSeconds.isFinite, bootWallSeconds.isFinite,
            monotonicAtBootstrapSeconds.isFinite
        else { return nil }
        let processStartSinceBoot = processStartWallSeconds - bootWallSeconds
        guard processStartSinceBoot.isFinite, processStartSinceBoot >= 0 else { return nil }
        let deviationMilliseconds =
            (monotonicAtBootstrapSeconds - processStartSinceBoot) * 1_000
        guard deviationMilliseconds.isFinite, deviationMilliseconds >= 0,
            deviationMilliseconds <= Double(firstKeyAnchorDeviationToleranceMilliseconds)
        else { return nil }
        return processStartSinceBoot
    }

    // MARK: Prewarm classification (design §2.4)

    /// The 2 s boundary is a stated heuristic; the raw gap travels as well so the
    /// class can be re-derived offline.
    public static let firstKeyPrewarmThresholdMilliseconds = 2_000

    public struct FirstKeyPrewarmClassification: Sendable, Equatable {
        public let isDetermined: Bool
        public let isPrewarmed: Bool

        public init(isDetermined: Bool, isPrewarmed: Bool) {
            self.isDetermined = isDetermined
            self.isPrewarmed = isPrewarmed
        }
    }

    public static func classifyFirstKeyPrewarm(
        processToFirstAppearanceMilliseconds: Int?
    ) -> FirstKeyPrewarmClassification {
        guard let gap = processToFirstAppearanceMilliseconds, gap >= 0 else {
            return FirstKeyPrewarmClassification(isDetermined: false, isPrewarmed: false)
        }
        return FirstKeyPrewarmClassification(
            isDetermined: true,
            isPrewarmed: gap >= firstKeyPrewarmThresholdMilliseconds
        )
    }

    // MARK: Device class (design §2.2)

    /// Coarse hardware bucket: "is this an old phone", never a device
    /// fingerprint. The exact model identifier stays out of the journal.
    public enum DeviceClass: Int, Codable, CaseIterable, Sendable {
        case a11Older = 0
        case a12A13 = 1
        case a14A15 = 2
        case a16Plus = 3
        case simulator = 4
        case unknown = 5

        /// Closed prefix table over `sysctl hw.machine`. Prefixes map to the
        /// SoC generation of the model family; anything unmatched — including
        /// every iPad family, which this metric does not baseline — is `unknown`.
        ///
        /// The design's illustrative row ("iPhone12,* -> a14A15") named the
        /// iPhone 12 *product*, but `hw.machine` reports the hardware family:
        /// `iPhone12,x` is the A13 iPhone 11 / SE2 generation. The table below
        /// keeps the reviewed bucket names and maps them to the real family.
        static let machinePrefixTable: [(prefix: String, deviceClass: DeviceClass)] = [
            ("iPhone8,", .a11Older),
            ("iPhone9,", .a11Older),
            ("iPhone10,", .a11Older),
            ("iPhone11,", .a12A13),
            ("iPhone12,", .a12A13),
            ("iPhone13,", .a14A15),
            ("iPhone14,", .a14A15),
            ("iPhone15,", .a16Plus),
            ("iPhone16,", .a16Plus),
            ("iPhone17,", .a16Plus),
        ]

        /// Simulator runtimes report the host architecture instead of a family.
        static let simulatorMachineIdentifiers: Set<String> = ["x86_64", "arm64", "i386", "arm64e"]

        public static func classify(machineIdentifier: String?) -> DeviceClass {
            guard let machineIdentifier, !machineIdentifier.isEmpty else { return .unknown }
            if simulatorMachineIdentifiers.contains(machineIdentifier) { return .simulator }
            for entry in machinePrefixTable where machineIdentifier.hasPrefix(entry.prefix) {
                return entry.deviceClass
            }
            return .unknown
        }
    }

    // MARK: Per-appearance caps (design §2.3)

    /// Release policy as a value type: at most one of each Tier A kind per
    /// appearance. Reset at every appearance boundary; allocation-free.
    public struct FirstKeyEmissionBudget: Sendable, Equatable {
        public enum Slot: String, Sendable, CaseIterable {
            case appeared
            case engineReady
            case inputAction
            case commitFrame
        }

        private var consumed: UInt8 = 0

        public init() {}

        public static func slot(for code: Code) -> Slot? {
            switch code {
            case .presentationAppeared: return .appeared
            case .rimeOwnerPublished: return .engineReady
            case .inputAction: return .inputAction
            case .presentationFrame: return .commitFrame
            default: return nil
            }
        }

        /// Returns true only for the first attempt at this slot in this appearance.
        public mutating func take(_ slot: Slot) -> Bool {
            let bit = Self.bit(for: slot)
            guard consumed & bit == 0 else { return false }
            consumed |= bit
            return true
        }

        public func hasTaken(_ slot: Slot) -> Bool {
            consumed & Self.bit(for: slot) != 0
        }

        /// Called at the appearance boundary, before the new appearance emits.
        public mutating func reset() {
            consumed = 0
        }

        private static func bit(for slot: Slot) -> UInt8 {
            switch slot {
            case .appeared: return 1 << 0
            case .engineReady: return 1 << 1
            case .inputAction: return 1 << 2
            case .commitFrame: return 1 << 3
            }
        }
    }

    private static let schemeDeliveryCodes: Set<Code> = [
        .schemeDeliveryPhaseChanged,
        .schemeDeliveryIntegrityFailed,
        .schemeDeliveryFallback,
        .schemeDeliveryTerminal,
    ]

    private static let rimeSyncCodes: Set<Code> = [
        .rimeSyncInvoked,
        .rimeSyncPhaseChanged,
        .rimeSyncSkipped,
        .rimeSyncTerminal,
    ]
    private static let schemaSwitchCodes: Set<Code> = [.schemaSwitchAnchored]
    private static let runtimeRouteCodes: Set<Code> = [.runtimeRoutePhaseChanged]
    fileprivate static let v4OnlyCodes: Set<Code> = [
        .keyboardLifecyclePhaseChanged,
        .rimeResumePhaseChanged,
        .textProxyOperationPhaseChanged,
    ]

    static func isWakeMarkerCode(_ code: Code) -> Bool {
        v4OnlyCodes.contains(code)
    }
    fileprivate static let v5OnlyCodes: Set<Code> = [
        .typoRecallDebounceScheduled,
        .typoRecallDebounceCancelled,
        .typoRecallEpochBumped,
        .typoRecallFenceDiscarded,
        .typoRecallQueryBegin,
        .typoRecallQueryOutcome,
        .typoRecallQueryMeasured,
    ]
    private static let v5OnlyReasons: Set<Reason> = [
        .typoRecallQuerySucceeded,
        .typoRecallQueryDiscarded,
        .typoRecallQueryCancelled,
    ]
    private static let v5OnlyCountMetrics: Set<CountMetric> = [
        .recallEpoch,
        .compositionRevision,
        .operationOrdinal,
        .compositionLength,
        .compositionFingerprint,
    ]
    var isWritableV5: Bool {
        schemaVersion == Self.schemaVersion
            && !Self.v4OnlyCodes.contains(code)
            && keyboardLifecyclePayload == nil
            && rimeResumePayload == nil
            && textProxyPayload == nil
            && t9Payload == nil
    }

    /// Normalizes only new records. Retained v3/v4 events stay readable but cannot be
    /// relabeled by a writer; v5 ordinary events may be explicitly promoted to v6.
    func normalizedForWriting(
        as writerVersion: DiagnosticsJournalWriterVersion,
        origin expectedOrigin: Origin,
        processInstanceID expectedProcessInstanceID: UUID
    ) -> DiagnosticEvent? {
        guard origin == expectedOrigin else { return nil }

        switch writerVersion {
        case .v5:
            guard isWritableV5 else { return nil }
        case .v6:
            guard schemaVersion == 5 || schemaVersion == 6 else { return nil }
            if hasWakeMarkerData {
                guard isValidV6WakeMarker else { return nil }
            }
        case .v7:
            if hasWakeMarkerData {
                guard isValidV6WakeMarker || schemaVersion == 7 else { return nil }
            } else {
                guard schemaVersion == 5 || schemaVersion == 6 || schemaVersion == 7 else { return nil }
            }
        }

        return DiagnosticEvent(
            schemaVersion: writerVersion.rawValue,
            copying: self,
            origin: expectedOrigin,
            processInstanceID: expectedProcessInstanceID
        )
    }

    private var hasWakeMarkerData: Bool {
        Self.isWakeMarkerCode(code)
            || keyboardLifecyclePayload != nil
            || rimeResumePayload != nil
            || textProxyPayload != nil
    }

    private var isValidV6WakeMarker: Bool {
        guard
            schemaVersion == 6,
            origin == .keyboardExtension,
            level == .debug,
            fields.isEmpty,
            [
                keyboardLifecyclePayload != nil,
                rimeResumePayload != nil,
                textProxyPayload != nil,
            ].filter({ $0 }).count == 1,
            schemeDeliveryPayload == nil,
            runtimeRoutePayload == nil,
            rimeSyncPayload == nil
        else { return false }

        if keyboardLifecyclePayload != nil {
            return code == .keyboardLifecyclePhaseChanged && category == .display
        }
        if let rimeResumePayload {
            return code == .rimeResumePhaseChanged
                && category == .engine
                && rimeResumePayload.isValid
        }
        if textProxyPayload != nil {
            return code == .textProxyOperationPhaseChanged && category == .display
        }
        return false
    }

    static func makeV6KeyboardLifecycleEvent(
        phase: KeyboardLifecyclePhase,
        utcTimestamp: Date,
        monotonicNanoseconds: UInt64,
        origin: Origin,
        processInstanceID: UUID,
        localSequence: UInt64,
        appearanceID: UUID?
    ) -> DiagnosticEvent? {
        guard origin == .keyboardExtension else { return nil }
        return DiagnosticEvent(
            schemaVersion: 6,
            utcTimestamp: utcTimestamp,
            monotonicNanoseconds: monotonicNanoseconds,
            origin: origin,
            processInstanceID: processInstanceID,
            localSequence: localSequence,
            appearanceID: appearanceID,
            actionSequence: nil,
            code: .keyboardLifecyclePhaseChanged,
            level: .debug,
            category: .display,
            fields: [],
            schemeDeliveryPayload: nil,
            runtimeRoutePayload: nil,
            rimeSyncPayload: nil,
            keyboardLifecyclePayload: KeyboardLifecyclePayload(phase: phase),
            rimeResumePayload: nil,
            textProxyPayload: nil,
            t9Payload: nil
        )
    }

    static func makeV6RimeResumeEvent(
        phase: RimeResumePhase,
        failure: RimeResumeFailure?,
        sessionEpoch: UInt64?,
        revision: UInt64?,
        utcTimestamp: Date,
        monotonicNanoseconds: UInt64,
        origin: Origin,
        processInstanceID: UUID,
        localSequence: UInt64,
        appearanceID: UUID?
    ) -> DiagnosticEvent? {
        guard origin == .keyboardExtension, (phase == .failed) == (failure != nil) else { return nil }
        return DiagnosticEvent(
            schemaVersion: 6,
            utcTimestamp: utcTimestamp,
            monotonicNanoseconds: monotonicNanoseconds,
            origin: origin,
            processInstanceID: processInstanceID,
            localSequence: localSequence,
            appearanceID: appearanceID,
            actionSequence: nil,
            code: .rimeResumePhaseChanged,
            level: .debug,
            category: .engine,
            fields: [],
            schemeDeliveryPayload: nil,
            runtimeRoutePayload: nil,
            rimeSyncPayload: nil,
            keyboardLifecyclePayload: nil,
            rimeResumePayload: RimeResumePayload(
                phase: phase,
                failure: failure,
                sessionEpoch: sessionEpoch,
                revision: revision
            ),
            textProxyPayload: nil,
            t9Payload: nil
        )
    }

    static func makeV6TextProxyEvent(
        operation: TextProxyOperation,
        phase: TextProxyPhase,
        actionSequence: UInt64?,
        utcTimestamp: Date,
        monotonicNanoseconds: UInt64,
        origin: Origin,
        processInstanceID: UUID,
        localSequence: UInt64,
        appearanceID: UUID?
    ) -> DiagnosticEvent? {
        guard origin == .keyboardExtension else { return nil }
        return DiagnosticEvent(
            schemaVersion: 6,
            utcTimestamp: utcTimestamp,
            monotonicNanoseconds: monotonicNanoseconds,
            origin: origin,
            processInstanceID: processInstanceID,
            localSequence: localSequence,
            appearanceID: appearanceID,
            actionSequence: actionSequence,
            code: .textProxyOperationPhaseChanged,
            level: .debug,
            category: .display,
            fields: [],
            schemeDeliveryPayload: nil,
            runtimeRoutePayload: nil,
            rimeSyncPayload: nil,
            keyboardLifecyclePayload: nil,
            rimeResumePayload: nil,
            textProxyPayload: TextProxyPayload(operation: operation, phase: phase),
            t9Payload: nil
        )
    }

    private init(
        schemaVersion: Int,
        copying event: DiagnosticEvent,
        origin: Origin,
        processInstanceID: UUID
    ) {
        self.schemaVersion = schemaVersion
        utcTimestamp = event.utcTimestamp
        monotonicNanoseconds = event.monotonicNanoseconds
        self.origin = origin
        self.processInstanceID = processInstanceID
        localSequence = event.localSequence
        appearanceID = event.appearanceID
        actionSequence = event.actionSequence
        code = event.code
        level = event.level
        category = event.category
        fields = event.fields
        schemeDeliveryPayload = event.schemeDeliveryPayload
        runtimeRoutePayload = event.runtimeRoutePayload
        rimeSyncPayload = event.rimeSyncPayload
        schemaSwitchPayload = event.schemaSwitchPayload
        keyboardLifecyclePayload = event.keyboardLifecyclePayload
        rimeResumePayload = event.rimeResumePayload
        textProxyPayload = event.textProxyPayload
        t9Payload = event.t9Payload
    }

    private init(
        schemaVersion: Int,
        utcTimestamp: Date,
        monotonicNanoseconds: UInt64,
        origin: Origin,
        processInstanceID: UUID,
        localSequence: UInt64,
        appearanceID: UUID?,
        actionSequence: UInt64?,
        code: Code,
        level: Logger.Level,
        category: Logger.Category,
        fields: [Field],
        schemeDeliveryPayload: SchemeDeliveryPayload?,
        runtimeRoutePayload: RuntimeRoutePhaseEvent?,
        rimeSyncPayload: RimeSyncPayload?,
        schemaSwitchPayload: SchemaSwitchPayload? = nil,
        keyboardLifecyclePayload: KeyboardLifecyclePayload?,
        rimeResumePayload: RimeResumePayload?,
        textProxyPayload: TextProxyPayload?,
        t9Payload: T9Payload?
    ) {
        self.schemaVersion = schemaVersion
        self.utcTimestamp = utcTimestamp
        self.monotonicNanoseconds = monotonicNanoseconds
        self.origin = origin
        self.processInstanceID = processInstanceID
        self.localSequence = localSequence
        self.appearanceID = appearanceID
        self.actionSequence = actionSequence
        self.code = code
        self.level = level
        self.category = category
        self.fields = fields
        self.schemeDeliveryPayload = schemeDeliveryPayload
        self.runtimeRoutePayload = runtimeRoutePayload
        self.rimeSyncPayload = rimeSyncPayload
        self.schemaSwitchPayload = schemaSwitchPayload
        self.keyboardLifecyclePayload = keyboardLifecyclePayload
        self.rimeResumePayload = rimeResumePayload
        self.textProxyPayload = textProxyPayload
        self.t9Payload = t9Payload
    }

    private static func isValidTypoRecallQuery(
        code: Code,
        schemaVersion: Int,
        fields: [Field]
    ) -> Bool {
        let queryFields = fields.filter {
            if case .typoRecallQuery = $0 { return true }
            return false
        }
        if code == .typoRecallQueryMeasured {
            guard Self.supportsTypoRecall(schemaVersion: schemaVersion), fields.count == 1 else { return false }
            if case .typoRecallQuery = fields[0] { return true }
            return false
        }
        return queryFields.isEmpty
    }

    private static func isLegacyCompatibleField(_ field: Field) -> Bool {
        switch field {
        case .count(let name, _):
            return !v5OnlyCountMetrics.contains(name) && !firstKeyCountMetrics.contains(name)
        case .reason(let reason):
            return !v5OnlyReasons.contains(reason) && !firstKeyReasons.contains(reason)
        case .duration(let name, _):
            return !firstKeyDurationMetrics.contains(name)
                && !deployStageDurationMetrics.contains(name)
        case .flag(let name, _):
            return !firstKeyFlags.contains(name)
        case .typoRecallQuery, .deviceClass:
            return false
        }
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, utcTimestamp, monotonicNanoseconds, origin, processInstanceID
        case localSequence, appearanceID, actionSequence, code, level, category, fields
        case schemeDeliveryPayload, runtimeRoutePayload, rimeSyncPayload, schemaSwitchPayload
        case keyboardLifecyclePayload, rimeResumePayload, textProxyPayload, t9Payload
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
        guard Self.supportsReading(schemaVersion: schemaVersion) else {
            throw DecodingError.dataCorruptedError(
                forKey: .schemaVersion,
                in: container,
                debugDescription: "Unsupported diagnostic schema version"
            )
        }
        utcTimestamp = try container.decode(Date.self, forKey: .utcTimestamp)
        monotonicNanoseconds = try container.decode(UInt64.self, forKey: .monotonicNanoseconds)
        origin = try container.decode(Origin.self, forKey: .origin)
        processInstanceID = try container.decode(UUID.self, forKey: .processInstanceID)
        localSequence = try container.decode(UInt64.self, forKey: .localSequence)
        appearanceID = try container.decodeIfPresent(UUID.self, forKey: .appearanceID)
        actionSequence = try container.decodeIfPresent(UInt64.self, forKey: .actionSequence)
        code = try container.decode(Code.self, forKey: .code)
        level = try container.decode(Logger.Level.self, forKey: .level)
        category = try container.decode(Logger.Category.self, forKey: .category)
        fields = try container.decode([Field].self, forKey: .fields)
        schemeDeliveryPayload = try container.decodeIfPresent(
            SchemeDeliveryPayload.self,
            forKey: .schemeDeliveryPayload
        )
        runtimeRoutePayload = try container.decodeIfPresent(
            RuntimeRoutePhaseEvent.self,
            forKey: .runtimeRoutePayload
        )
        rimeSyncPayload = try container.decodeIfPresent(
            RimeSyncPayload.self,
            forKey: .rimeSyncPayload
        )
        schemaSwitchPayload = try container.decodeIfPresent(
            SchemaSwitchPayload.self,
            forKey: .schemaSwitchPayload
        )
        keyboardLifecyclePayload = try container.decodeIfPresent(
            KeyboardLifecyclePayload.self,
            forKey: .keyboardLifecyclePayload
        )
        rimeResumePayload = try container.decodeIfPresent(
            RimeResumePayload.self,
            forKey: .rimeResumePayload
        )
        textProxyPayload = try container.decodeIfPresent(
            TextProxyPayload.self,
            forKey: .textProxyPayload
        )
        t9Payload = try container.decodeIfPresent(T9Payload.self, forKey: .t9Payload)
        guard
            t9Payload != nil
                ? (Self.t9Codes.contains(code) && Self.supportsT9Diagnostics(schemaVersion: schemaVersion)
                    && fields.isEmpty && t9Payload!.isValid(for: code)
                    && origin == .keyboardExtension && level == .debug && category == .engine)
                : !Self.t9Codes.contains(code)
        else {
            throw DecodingError.dataCorruptedError(
                forKey: .t9Payload,
                in: container,
                debugDescription: "T9 diagnostic code, payload, schema or envelope do not match"
            )
        }
        let containsV4OnlyKey = [
            CodingKeys.keyboardLifecyclePayload,
            .rimeResumePayload,
            .textProxyPayload,
        ].contains(where: container.contains)
        guard
            Self.supportsWakeMarkers(schemaVersion: schemaVersion)
                || (!Self.v4OnlyCodes.contains(code) && !containsV4OnlyKey)
        else {
            throw DecodingError.dataCorruptedError(
                forKey: .schemaVersion,
                in: container,
                debugDescription: "Wake marker data requires schema v4 or v6"
            )
        }
        guard
            Self.supportsTypoRecall(schemaVersion: schemaVersion)
                || !Self.v5OnlyCodes.contains(code)
        else {
            throw DecodingError.dataCorruptedError(
                forKey: .schemaVersion,
                in: container,
                debugDescription: "v5-only diagnostic code cannot be labeled as an older schema"
            )
        }
        guard
            Self.supportsTypoRecall(schemaVersion: schemaVersion)
                || fields.allSatisfy(Self.isLegacyCompatibleField)
        else {
            throw DecodingError.dataCorruptedError(
                forKey: .fields,
                in: container,
                debugDescription: "v5-only diagnostic field cannot be labeled as an older schema"
            )
        }
        guard
            keyboardLifecyclePayload != nil
                ? (code == .keyboardLifecyclePhaseChanged && Self.supportsWakeMarkers(schemaVersion: schemaVersion))
                : code != .keyboardLifecyclePhaseChanged
        else {
            throw DecodingError.dataCorruptedError(
                forKey: .keyboardLifecyclePayload,
                in: container,
                debugDescription: "Keyboard lifecycle code and payload do not match"
            )
        }
        guard
            rimeResumePayload != nil
                ? (code == .rimeResumePhaseChanged && Self.supportsWakeMarkers(schemaVersion: schemaVersion))
                : code != .rimeResumePhaseChanged
        else {
            throw DecodingError.dataCorruptedError(
                forKey: .rimeResumePayload,
                in: container,
                debugDescription: "RIME resume code and payload do not match"
            )
        }
        guard
            textProxyPayload != nil
                ? (code == .textProxyOperationPhaseChanged && Self.supportsWakeMarkers(schemaVersion: schemaVersion))
                : code != .textProxyOperationPhaseChanged
        else {
            throw DecodingError.dataCorruptedError(
                forKey: .textProxyPayload,
                in: container,
                debugDescription: "Text proxy code and payload do not match"
            )
        }
        guard
            [
                keyboardLifecyclePayload != nil,
                rimeResumePayload != nil,
                textProxyPayload != nil,
            ].filter({ $0 }).count <= 1,
            keyboardLifecyclePayload == nil || fields.isEmpty,
            rimeResumePayload.map({ fields.isEmpty && $0.isValid }) ?? true,
            textProxyPayload == nil || fields.isEmpty
        else {
            throw DecodingError.dataCorruptedError(
                forKey: .keyboardLifecyclePayload,
                in: container,
                debugDescription: "Invalid wake marker payload pairing or generic fields"
            )
        }
        if keyboardLifecyclePayload != nil {
            guard origin == .keyboardExtension, level == .debug, category == .display else {
                throw DecodingError.dataCorruptedError(
                    forKey: .keyboardLifecyclePayload,
                    in: container,
                    debugDescription: "Invalid keyboard lifecycle event envelope"
                )
            }
        }
        if rimeResumePayload != nil {
            guard origin == .keyboardExtension, level == .debug, category == .engine else {
                throw DecodingError.dataCorruptedError(
                    forKey: .rimeResumePayload,
                    in: container,
                    debugDescription: "Invalid RIME resume event envelope"
                )
            }
        }
        if textProxyPayload != nil {
            guard origin == .keyboardExtension, level == .debug, category == .display else {
                throw DecodingError.dataCorruptedError(
                    forKey: .textProxyPayload,
                    in: container,
                    debugDescription: "Invalid text proxy event envelope"
                )
            }
        }
        guard Self.isValidTypoRecallQuery(code: code, schemaVersion: schemaVersion, fields: fields)
        else {
            throw DecodingError.dataCorruptedError(
                forKey: .fields,
                in: container,
                debugDescription: "Invalid typo-recall query code, schema or typed fields"
            )
        }
        guard
            schemeDeliveryPayload?.code == code
                || (schemeDeliveryPayload == nil && !Self.schemeDeliveryCodes.contains(code))
        else {
            throw DecodingError.dataCorruptedError(
                forKey: .schemeDeliveryPayload,
                in: container,
                debugDescription: "DiagnosticEvent code and scheme-delivery payload do not match"
            )
        }
        guard schemeDeliveryPayload == nil || (fields.isEmpty && schemeDeliveryPayload!.isValid) else {
            throw DecodingError.dataCorruptedError(
                forKey: .schemeDeliveryPayload,
                in: container,
                debugDescription: "Invalid scheme-delivery payload or forbidden generic fields"
            )
        }
        guard
            runtimeRoutePayload != nil
                ? (code == .runtimeRoutePhaseChanged && fields.isEmpty)
                : !Self.runtimeRouteCodes.contains(code)
        else {
            throw DecodingError.dataCorruptedError(
                forKey: .runtimeRoutePayload,
                in: container,
                debugDescription: "DiagnosticEvent code and runtime-route payload do not match"
            )
        }
        guard
            rimeSyncPayload?.code == code
                || (rimeSyncPayload == nil && !Self.rimeSyncCodes.contains(code))
        else {
            throw DecodingError.dataCorruptedError(
                forKey: .rimeSyncPayload,
                in: container,
                debugDescription: "DiagnosticEvent code and RIME-sync payload do not match"
            )
        }
        guard rimeSyncPayload == nil || (fields.isEmpty && rimeSyncPayload!.isValid) else {
            throw DecodingError.dataCorruptedError(
                forKey: .rimeSyncPayload,
                in: container,
                debugDescription: "Invalid RIME-sync payload or forbidden generic fields"
            )
        }
        guard
            schemaSwitchPayload?.code == code
                || (schemaSwitchPayload == nil && !Self.schemaSwitchCodes.contains(code))
        else {
            throw DecodingError.dataCorruptedError(
                forKey: .schemaSwitchPayload,
                in: container,
                debugDescription: "DiagnosticEvent code and schema-switch payload do not match"
            )
        }
        guard schemaSwitchPayload == nil || (fields.isEmpty && schemaSwitchPayload!.isValid) else {
            throw DecodingError.dataCorruptedError(
                forKey: .schemaSwitchPayload,
                in: container,
                debugDescription: "Invalid schema-switch payload or forbidden generic fields"
            )
        }
        guard
            [
                schemeDeliveryPayload != nil,
                runtimeRoutePayload != nil,
                rimeSyncPayload != nil,
                schemaSwitchPayload != nil,
            ]
            .filter({ $0 }).count <= 1
        else {
            throw DecodingError.dataCorruptedError(
                forKey: .schemaSwitchPayload,
                in: container,
                debugDescription: "DiagnosticEvent contains multiple composite payloads"
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(utcTimestamp, forKey: .utcTimestamp)
        try container.encode(monotonicNanoseconds, forKey: .monotonicNanoseconds)
        try container.encode(origin, forKey: .origin)
        try container.encode(processInstanceID, forKey: .processInstanceID)
        try container.encode(localSequence, forKey: .localSequence)
        try container.encodeIfPresent(appearanceID, forKey: .appearanceID)
        try container.encodeIfPresent(actionSequence, forKey: .actionSequence)
        try container.encode(code, forKey: .code)
        try container.encode(level, forKey: .level)
        try container.encode(category, forKey: .category)
        try container.encode(fields, forKey: .fields)
        try container.encodeIfPresent(schemeDeliveryPayload, forKey: .schemeDeliveryPayload)
        try container.encodeIfPresent(runtimeRoutePayload, forKey: .runtimeRoutePayload)
        try container.encodeIfPresent(rimeSyncPayload, forKey: .rimeSyncPayload)
        try container.encodeIfPresent(schemaSwitchPayload, forKey: .schemaSwitchPayload)
        try container.encodeIfPresent(keyboardLifecyclePayload, forKey: .keyboardLifecyclePayload)
        try container.encodeIfPresent(rimeResumePayload, forKey: .rimeResumePayload)
        try container.encodeIfPresent(textProxyPayload, forKey: .textProxyPayload)
        try container.encodeIfPresent(t9Payload, forKey: .t9Payload)
    }
}
