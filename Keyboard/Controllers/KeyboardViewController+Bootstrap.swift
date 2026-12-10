import KeyboardCore
import KeyboardPreviewUI
import RimeBridge
import UIKit

extension KeyboardViewController {
    /// 009 S1c: process-level pump install (once); never touched from the key path.
    func installT9DiagnosticsPumpIfNeeded() {
        guard t9DiagnosticsPump == nil else { return }
        t9DiagnosticsPump = T9DiagnosticsJournalPump(
            admission: .shared,
            runtime: diagnosticsJournal,
            isSwitchEnabled: { Logger.isLiveCategoryEnabled(.engine) },
            closeGeneration: { DiagnosticsCloseGeneration.liveRead() }
        )
    }

    /// Configures only lightweight session work required before the keyboard can accept input.
    func bootstrapKeyboard() {
        let startupTime = CACurrentMediaTime()
        captureFirstKeyProcessAnchors(monotonicAtBootstrap: startupTime)
        // PERF-107-IOS17-P0-FIX-001 (P0-b): compare the previous session's
        // appearance record with this process. A previous process that began
        // an appearance and never ended it was terminated by the system
        // (watchdog / JetSam) instead of exiting gracefully.
        reportPreviousAppearanceTerminationOutcomeIfNeeded()
        prepareCandidateFontForAppearance()

        // Request a compact keyboard height while keeping the system-provided outer container.
        view.isOpaque = false
        view.backgroundColor = .clear
        prepareKeyboardHeightForAppearance()
        installPreferredKeyboardHeight()

        let keyboardType = KeyboardType.from(uiKeyboardType: textDocumentProxy.keyboardType)
        var initialState = KeyboardState(activeKeyboardType: keyboardType)
        // 键盘扩展首次出现即落在地址类字段时没有类型“变化”回调；把首次出现视为
        // 会话入口：快照默认中文模式并直接进入英文，与 handleKeyboardTypeChanged 同语义。
        if AddressLikeKeyboardType(keyboardType: keyboardType) != nil {
            initialState.addressLikeSession = AddressLikeSessionState(originalMode: .chinese)
            initialState.inputMode = .english
        }
        controller = KeyboardController(
            state: initialState,
            continuationSuggestionProvider: makeContinuationProvider()
        )
        // PERF-107-IOS17-P0-FIX-001 (P0-a): the predict database opens on a
        // background queue, so the first post-commit lookup can return an
        // empty page. The load completion refreshes the visible candidates.
        installPredictLoadRefreshHook()
        // PB-016 PR-1: quick-menu session command gateway. Dispatch re-queries
        // the dual gates and owner readiness on every call; the §3.2 release
        // hooks below drop any in-flight selection without owner round-trips.
        controller.quickMenuSessionCommandConsumer = RimeSessionCommandGateway(controller: controller)
        installT9DiagnosticsPumpIfNeeded()
        // R2: when the responsive gate is on, deferred snapshot apply must re-enter UI.
        // Gate defaults off — this bridge is inert until Product enables the gate.
        controller.onResponsivePresentationNeeded = { [weak self] effects in
            guard let self else { return }
            #if DEBUG
                T9QA001DeviceTrace.shared.record(.published, owner: self)
            #endif
            #if DEBUG
                if self.isHighFidelityDiagnosticsActive {
                    self.diagnosticsJournal.record(
                        code: .rimeOwnerPublished,
                        category: .engine,
                        appearanceID: self.diagnosticsAppearanceID,
                        fields: [
                            .count(.revision, Int(clamping: self.controller.state.compositionRevision)),
                            .count(
                                .sessionEpoch,
                                Int(
                                    clamping: self.controller.threadAffineRimeCoordinator?
                                        .diagnostics.sessionEpoch ?? 0
                                )
                            ),
                        ]
                    )
                }
            #endif
            self.syncUI(with: effects)
            #if DEBUG
                if self.isHighFidelityDiagnosticsActive {
                    self.diagnosticsJournal.record(
                        code: .uiApplied,
                        category: .display,
                        appearanceID: self.diagnosticsAppearanceID,
                        fields: [
                            .count(.revision, Int(clamping: self.controller.state.compositionRevision)),
                            .count(
                                .candidateCount,
                                self.controller.state.lastRimeOutput?.candidates.count ?? 0
                            ),
                            .count(
                                .visibleCandidateCellCount,
                                self.candidateCollectionView?.visibleCells.count ?? 0
                            ),
                        ]
                    )
                }
            #endif
            #if DEBUG && T9_P3_D1_LIFECYCLE_HARNESS
                self.p3d1LifecycleAppliedCount &+= 1
                self.p3d1RecordLifecycleMarker("PUBLISH", reason: "ownerApply")
            #endif
        }
        #if T9_RESPONSIVE_CANARY_INTERNAL
            controller.onResponsiveCanaryPresentationNeeded = { [weak self] effects in
                guard let self else { return false }
                self.syncUI(with: effects)
                return true
            }
            controller.onResponsiveCanaryPresentationTerminal = { [weak self] terminal in
                guard let self else { return }
                if !self.responsiveCanaryModeCoordinator.recordPresentationTerminal(terminal) {
                    if case .visibilityEnding = self.responsiveCanaryModeCoordinator.state {
                        // Do not mutate the mode state until the visibility path has
                        // unconditionally destroyed the still-live owner.
                        self.responsiveCanaryVisibilityContractFailure = true
                    } else {
                        self.terminateActiveCanary(reason: "presentationContractFailure")
                    }
                }
            }
            controller.onResponsiveCanaryRuntimeSelection = { [weak self] selection in
                self?.applyRealizedRuntimeSelection(selection)
            }
        #endif
        #if T9_AUTO_ANCHOR_DEVICE_PREFLIGHT_ENABLED && !T9_AUTO_ANCHOR_DEVICE_PREFLIGHT
            #error("T9_AUTO_ANCHOR_DEVICE_PREFLIGHT_ENABLED requires T9_AUTO_ANCHOR_DEVICE_PREFLIGHT")
        #endif
        #if T9_AUTO_ANCHOR_ROLLING_PREFLIGHT_ENABLED && !T9_AUTO_ANCHOR_DEVICE_PREFLIGHT_ENABLED
            #error("T9_AUTO_ANCHOR_ROLLING_PREFLIGHT_ENABLED requires the A1 preflight gate")
        #endif
        #if T9_AUTO_ANCHOR_TRIPLE_ROLLING_PREFLIGHT_ENABLED && !T9_AUTO_ANCHOR_ROLLING_PREFLIGHT_ENABLED
            #error("T9_AUTO_ANCHOR_TRIPLE_ROLLING_PREFLIGHT_ENABLED requires the B2 rolling preflight gate")
        #endif
        #if T9_AUTO_ANCHOR_EARLIER_FIRST_PREFLIGHT_ENABLED && !T9_AUTO_ANCHOR_DEVICE_PREFLIGHT_ENABLED
            #error("T9_AUTO_ANCHOR_EARLIER_FIRST_PREFLIGHT_ENABLED requires the A1 preflight gate")
        #endif
        #if DEBUG
            // ADR 0024 Stage 2: explicit diagnostic gate. Release keeps the
            // controller capability off until Product/Architecture/Quality review.
            controller.isReversibleT9AutoAnchorEnabled = true
        #elseif T9_AUTO_ANCHOR_DEVICE_PREFLIGHT_ENABLED
            // S6-A internal B arm only. This condition is injected by the reviewed
            // command line and must never appear in project/archive defaults.
            controller.isReversibleT9AutoAnchorEnabled = true
        #endif
        #if T9_AUTO_ANCHOR_ROLLING_PREFLIGHT_ENABLED
            // S2.1 internal B2 arm only. Ordinary Debug/A1 and Release stay on the
            // established one-anchor behavior unless this explicit flag is added.
            controller.isRollingT9AutoAnchorEnabled = true
        #endif
        #if T9_AUTO_ANCHOR_TRIPLE_ROLLING_PREFLIGHT_ENABLED
            // S2.2 internal B3 arm only. Nested on B2; never a project default.
            controller.isTripleRollingT9AutoAnchorEnabled = true
        #endif
        #if T9_AUTO_ANCHOR_EARLIER_FIRST_PREFLIGHT_ENABLED
            // S2.3 internal earlier-first arm only. Orthogonal to rolling/triple;
            // requires A1; never a project default.
            controller.isEarlierFirstT9AutoAnchorEnabled = true
        #endif
        #if T9_RESPONSIVE_CANARY_INTERNAL
            // CANARY-001 v1 excludes reversible auto-anchor before any live RIME
            // access, even when the internal artifact also uses a Debug configuration.
            controller.isReversibleT9AutoAnchorEnabled = false
            controller.isRollingT9AutoAnchorEnabled = false
            controller.isTripleRollingT9AutoAnchorEnabled = false
            controller.isEarlierFirstT9AutoAnchorEnabled = false
        #endif
        #if T9_AUTO_ANCHOR_DEVICE_PREFLIGHT
            if !consumeFreshPreparedDevicePreflightRunIfAvailable() {
                recordDevicePreflightMarker(
                    runToken: devicePreflightRunToken ?? "invalid"
                )
            }
        #endif
        controller.textClient = traceClient(
            UITextDocumentProxyAdapter(
                proxy: textDocumentProxy,
                diagnosticsJournal: diagnosticsJournal,
                diagnosticContext: { [weak self] in
                    self?.wakeDiagnosticContext ?? .disabled
                }
            ))
        controller.documentContextBeforeInput = { [weak self] in
            // ADR 0007: read-only context for spacing decisions. Never logged.
            self?.textDocumentProxy.documentContextBeforeInput
        }
        installPasteInputObservation()
        controller.onTypoCorrectionSelected = { [weak self] correction in
            guard let self else { return }
            self.controller.typoCorrectionLearningSnapshot = self.typoCorrectionLearningStore.recordSelection(
                correction)
        }
        controller.onCommittedText = { [weak self] event in
            guard let self, self.cachedTypingIntelligenceEnabled else { return }
            let delta = TypingStatisticsClassifier.classify(event.text)
            self.typingStatisticsWriter.record(
                delta,
                source: event.source,
                at: Date(),
                resetEpoch: self.cachedTypingIntelligenceResetEpoch
            )
        }
        // PF054: content-free partial-commit splice diagnostics. Same display
        // gate as commitTrace; record() only enqueues, so the key path never
        // touches App Group or filesystem.
        controller.onPartialCommitOverlap = { [weak self] diagnostic in
            guard let self, Logger.isLiveCategoryEnabled(.display) else { return }
            self.diagnosticsJournal.record(
                code: .partialCommitOverlap,
                category: .display,
                appearanceID: self.diagnosticsAppearanceID,
                fields: [
                    .reason(
                        diagnostic.path == .finish
                            ? .partialCommitPathFinish
                            : .partialCommitPathPreserve
                    ),
                    .flag(.partialCommitCommittedHasPrefix, diagnostic.committedHasPrefix),
                    .count(.partialCommitConfirmedLen, diagnostic.confirmedLen),
                    .count(.partialCommitCommittedLen, diagnostic.committedLen),
                    .count(.partialCommitOverlapLen, diagnostic.overlapLen),
                ]
            )
        }

        Logger.shared.info("viewDidLoad, keyboardType=\(keyboardType)", category: .general)
        prepareRimeRuntimeAvailability()
        observeExtensionHostLifecycle()
        #if T9_RESPONSIVE_CANARY_INTERNAL
            observeResponsiveCanaryKillSwitch()
        #endif

        Logger.shared.performance(
            "viewDidLoad complete",
            durationMs: (CACurrentMediaTime() - startupTime) * 1000
        )
        Logger.shared.requestFlush()

        if controller.state.inputMode == .english {
            _ = controller.applyAutoCapitalization(
                contextBeforeInput: textDocumentProxy.documentContextBeforeInput
            )
        }

        refreshCachedSettings(source: "viewDidLoad")

        #if DEBUG && T9_P3_D1_LIFECYCLE_HARNESS
            p3d1RecordLifecycleMarker("LOAD")
        #endif
    }

    /// 把「第一次输入」接到 Core 的动作观察上。测试跳过 viewDidLoad 时也要调用这一次。
    func installPasteInputObservation() {
        controller.onActionObserved = { [weak self] action in
            guard let self else { return }
            self.commitTrace.observeAction(action)
            if pastePresentationCounts(action) {
                // 在 Core 处理之前消耗。组字开始后再删光，条也不会回来。
                self.pasteSession.noteCountedInput()
                self.refreshPasteToolbar()
                return
            }
            if pasteDiscardsReadingPreview(action), self.pasteSession.preview == .reading {
                self.pasteSession.discardPreview()
                self.refreshPasteToolbar()
            }
        }
    }

    func handleKeyboardDidAppear() {
        // Suppress the old appearance while settings and transient state are refreshed.
        pasteToolbarSuspended = true
        defer {
            pasteToolbarSuspended = false
            refreshPasteToolbar()
        }
        #if DEBUG
            recordKeyboardVisualDiagnostic("HANDLE_DID_APPEAR_BEGIN")
        #endif
        let isReturningToExistingKeyboard = hasViewAppeared
        hasViewAppeared = true

        if isReturningToExistingKeyboard {
            // 首次显示沿用 viewDidLoad 刚生成的快照；只有真正返回时才重新读取共享设置。
            refreshCachedSettings(source: "viewDidAppear")
            let effects = cleanupTransientKeyboardState(
                reason: "viewDidAppear",
                abandonsComposition: true
            )
            if !effects.isEmpty, isKeyboardUIInstalled {
                syncUI(with: effects)
            }
            #if DEBUG
                recordKeyboardVisualDiagnostic("HANDLE_DID_APPEAR_RETURN_CLEAN", effects: effects)
            #endif
            Logger.shared.info(
                "viewDidAppear: stale input and press state cleared after keyboard return",
                category: .engine
            )

            #if DEBUG && T9_P3_D1_LIFECYCLE_HARNESS
                p3d1RecordLifecycleMarker(
                    "RETURN_CLEAN",
                    reason: "viewDidAppear",
                    cleared: true
                )
            #endif
        }

        Logger.shared.debug("viewDidAppear: bounds=\(view.bounds)", category: .display)
        // 结果 X：清理完旧组字后再武装，避免返回时的清理被当成第一次输入。
        pasteSession.noteAppearance()
        // m1: 键盘重新出现无法证明仍是进入时的同一字段；丢弃地址类临时快照（fail-safe）。
        // 同一地址类字段继续输入时类型回调不变、会话已不重建，已生效英文保持。
        controller?.clearAddressLikeSessionSnapshot()
        #if DEBUG
            recordKeyboardVisualDiagnostic("HANDLE_DID_APPEAR_END")
        #endif
    }

    @discardableResult
    func cleanupTransientKeyboardState(
        reason: String,
        abandonsComposition: Bool
    ) -> KeyboardEffect {
        #if DEBUG
            recordKeyboardVisualDiagnostic("CLEANUP_BEGIN_((reason)")
        #endif
        endDeleteGestureSession(restoreAppearance: false, reason: .disappeared)
        dismissVariantPopup(animated: false)
        keyCalloutView?.dismiss()
        if isCandidateExpanded {
            isCandidateExpanded = false
            dismissExpandedCandidatePanel(animated: false)
        }
        // PB-016 PR-2 (r3 §4.1 rule 2): cleanup tears the quick menu down even
        // when no candidate refresh follows (async completion paths).
        forceDismissQuickMenu()
        resetAllKeyPressVisualState()
        resetCandidatePresentationState()

        // PB-016 §3.2 #4: visibility/document/reload cleanup releases any
        // in-flight quick-menu selection immediately; the owner result is
        // discarded on arrival (#2) — no chrome rebuild, no preference
        // write-back, no menu revival.
        controller.quickMenuSessionCommandConsumer?.abandonInFlightSelection()
        refreshQuickMenuEntryVisibility()

        let effects =
            abandonsComposition
            ? controller.abandonCompositionForVisibilityChange()
            : KeyboardEffect()

        Logger.shared.debug(
            "\(reason): transient keyboard state cleared, abandonComposition=\(abandonsComposition)",
            category: .display
        )
        #if DEBUG
            recordKeyboardVisualDiagnostic("CLEANUP_END_((reason)", effects: effects)
        #endif

        #if DEBUG && T9_P3_D1_LIFECYCLE_HARNESS
            p3d1RecordLifecycleMarker(
                "CLEAR",
                reason: reason,
                cleared: abandonsComposition
            )
        #endif
        return effects
    }

    func resetCandidatePresentationState() {
        accumulatedCandidates = []
        hasMoreCandidates = false
        isLoadingMoreCandidates = false
        candidatePageDepth = 0
        nextCandidateGlobalIndex = 0
        candidateSnapshotRawInput = nil
        candidateSnapshotGeneration += 1
        candidatePrefetchMode = .bar
        isCandidateScrollInteracting = false
        deferredCandidatePrefetchMode = nil
        candidatePrefetchRequestSerial += 1
        candidateCellSizeCache.removeAll(keepingCapacity: true)
    }

    /// `viewDidLoad` 可能只是系统的预创建阶段，而非真正展示键盘。
    /// 此处只解析只读路径并安装内存回退引擎，绝不打开 librime 用户词典。
    private func prepareRimeRuntimeAvailability() {
        applyResolvedRimeRuntimeDirectories(RimeConfigManager.runtimeDirectories())
    }

    /// When the first resolution left no pending dirs, re-check App Group on
    /// appearance so a Main App deploy can arm `RimeEngineImpl` without killing
    /// the Extension process. Never runs after the visible runtime is active.
    private func reResolveRimeRuntimeAvailabilityIfNeeded() {
        let resolution = RimeRuntimeAppearanceReResolve.resolvePendingDirectories(
            pendingDirectoriesAreNil: pendingRimeRuntimeDirectories == nil,
            hasActivatedVisibleRimeRuntime: hasActivatedVisibleRimeRuntime,
            resolve: { RimeConfigManager.runtimeDirectories() }
        )
        guard resolution.didAttempt else { return }
        applyResolvedRimeRuntimeDirectories(resolution.directories)
    }

    private func applyResolvedRimeRuntimeDirectories(
        _ directories: (sharedDir: String, userDir: String)?
    ) {
        guard let (sharedDir, userDir) = directories else {
            controller.enableDefaultRimeEngine()
            Logger.shared.warning(
                "RIME runtime data is unavailable; finish deployment in the main app before typing",
                category: .engine
            )
            return
        }

        pendingRimeRuntimeDirectories = (sharedDir, userDir)
        controller.enableDefaultRimeEngine()
        Logger.shared.info(
            "App Group available; deferring librime startup until keyboard is visible",
            category: .engine
        )
    }

    /// 只有键盘已经跨过首帧提交后，才允许 librime 打开用户词典和创建 session。
    /// 若系统在预创建后直接挂起，前面的回退引擎不持有文件锁，因此可安全终止。
    func activateRimeRuntimeAfterKeyboardPresentation() {
        reResolveRimeRuntimeAvailabilityIfNeeded()
        guard !hasActivatedVisibleRimeRuntime, pendingRimeRuntimeDirectories != nil else { return }

        let hasWindow = view.window != nil
        let generation = hostLifecycleRecoveryGate.presentationGeneration
        guard let token = hostLifecycleRecoveryGate.beginFirstFrameArm(hasWindow: hasWindow) else {
            // Leftover link only. Do not invalidate a token the gate just issued.
            cancelRimeFirstFrameGate()
            return
        }
        if let currentTarget = rimeFirstFrameDisplayLinkTarget,
            currentTarget.armToken == token,
            currentTarget.generation == generation,
            rimeFirstFrameDisplayLink != nil
        {
            return
        }

        cancelRimeFirstFrameGate()
        rimeFirstFrameGateTickCount = 0
        rimeFirstFrameGateStartTime = CACurrentMediaTime()
        let target = KeyboardFirstFrameDisplayLinkTarget(
            controller: self,
            armToken: token,
            generation: generation
        )
        let displayLink = CADisplayLink(
            target: target,
            selector: #selector(KeyboardFirstFrameDisplayLinkTarget.displayLinkDidFire(_:))
        )
        // 两个节拍让 UIKit 先提交并跨过首个可见刷新；不使用固定延迟，
        // 因而可随 60/120Hz 与系统节能帧率自然调整。
        displayLink.add(to: .main, forMode: .common)
        rimeFirstFrameDisplayLinkTarget = target
        rimeFirstFrameDisplayLink = displayLink
        Logger.shared.info(
            "RIME first-frame gate armed displayTicks=2 token=\(token)",
            category: .performance
        )
    }

    /// 由弱代理持有的 display link 在 MainActor 回调。
    /// 第二个节拍才允许创建 owner，避免 librime 首次打开词典与键盘首帧竞争资源。
    func handleRimeFirstFrameDisplayLinkTick(
        displayLink: CADisplayLink,
        generation: UInt64,
        armToken: UInt64
    ) {
        let isCurrentLink = rimeFirstFrameDisplayLink === displayLink
        let isCurrentArm =
            rimeFirstFrameDisplayLinkTarget?.armToken == armToken
            && rimeFirstFrameDisplayLinkTarget?.generation == generation
        if !isCurrentLink || !isCurrentArm {
            displayLink.invalidate()
            return
        }

        let hasWindow = view.window != nil
        let preview = hostLifecycleRecoveryGate.previewFirstFrameTick(
            token: armToken,
            generation: generation,
            hasWindow: hasWindow
        )
        let permission = resolveHostRecoveryCanaryPermission(
            grantVisibilityResume: preview == .completeFirstFrameActivation
        )
        let action = hostLifecycleRecoveryGate.noteFirstFrameTick(
            token: armToken,
            generation: generation,
            hasWindow: hasWindow,
            canary: permission
        )
        switch action {
        case .completeFirstFrameActivation:
            let elapsedMilliseconds = (CACurrentMediaTime() - rimeFirstFrameGateStartTime) * 1_000
            cancelRimeFirstFrameGate()
            Logger.shared.info(
                "RIME first-frame gate passed displayTicks=2 elapsedMs="
                    + String(format: "%.1f", elapsedMilliseconds),
                category: .performance
            )
            startRimeRuntimeAfterFirstFrame()
        case .none:
            let tokenStillLive =
                hostLifecycleRecoveryGate.hasLiveFirstFrameArm
                && hostLifecycleRecoveryGate.firstFrameArmToken == armToken
            if !tokenStillLive {
                cancelRimeFirstFrameGate()
            }
        case .suspendRuntime, .performSharedResume, .rearmFirstFrameGate:
            break
        }
    }

    /// A visibility exit can precede the next display tick. Cancelling here is
    /// required so a hidden/precreated extension never opens the user database.
    /// This must not call `invalidateFirstFrameArm()`: a newly issued token can
    /// outlive the previous CADisplayLink while the replacement is installed.
    func cancelRimeFirstFrameGate() {
        rimeFirstFrameDisplayLink?.invalidate()
        rimeFirstFrameDisplayLink = nil
        rimeFirstFrameDisplayLinkTarget = nil
        rimeFirstFrameGateTickCount = 0
        rimeFirstFrameGateStartTime = 0
    }

    private func startRimeRuntimeAfterFirstFrame() {
        #if DEBUG && T9_P3_D1_LIFECYCLE_HARNESS
            if installP3D1LifecycleHarnessIfArmed() {
                hasActivatedVisibleRimeRuntime = true
                return
            }
        #endif

        guard !hasActivatedVisibleRimeRuntime,
            let directories = pendingRimeRuntimeDirectories
        else { return }

        // Product Gate default-on (dual-gate) with fail-closed fallback to sync.
        // Canary-internal builds keep their own arming path.
        if installResponsiveDualGatePreflightIfArmed(directories: directories) {
            hasActivatedVisibleRimeRuntime = true
            return
        }

        Logger.shared.info("Keyboard visible; creating RimeEngineImpl", category: .engine)
        typoCorrectionRecallCoordinator.invalidateTypoCorrectionRecall()
        guard
            let engine = SynchronousRimeFallbackInstaller.install(
                on: controller,
                makeEngine: {
                    RimeEngineImpl(
                        sharedDataDir: directories.sharedDataDir,
                        userDataDir: directories.userDataDir
                    )
                },
                onRuntimeSelectionChanged: { [weak self] selection in
                    self?.applyRealizedRuntimeSelection(selection)
                }
            )
        else {
            // Residual owner state must never create a second native entry.
            Logger.shared.warning("RIME sync install refused residual responsive state", category: .engine)
            return
        }
        installTypoCorrectionSidecarOwner(engine)
        // Rebuild bridge if responsive gate is ever enabled before/after engine install.
        controller.rebuildResponsiveRimeCoordinatorIfNeeded()
        applyRealizedRuntimeSelection(from: engine)
        hasActivatedVisibleRimeRuntime = true
        if let durations = (engine as FirstKeyRimeTimingProviding).firstKeyStartupPhaseDurations {
            recordFirstKeyEngineReady(durations)
        }
        #if DEBUG || T9_AUTO_ANCHOR_DEVICE_PREFLIGHT
            // Content-free path marker. Explicit device preflight uses the
            // mandatory channel; ordinary Debug keeps the existing engine logger.
            recordResponsivePreflightMarker(
                ResponsiveRimePreflight.pathMarkerLine(
                    path: controller.isResponsiveRimePipelineEnabled
                        ? .mainActorResponsive
                        : .sync,
                    dualGateRequested: false,
                    dualGateActive: false,
                    runToken: responsivePreflightRunToken
                )
            )
        #endif
        Logger.shared.info("RIME session prepared for visible keyboard input", category: .engine)
    }

    /// Dual-gate arm for ordinary builds (Product Gate default-on) and legacy
    /// Debug/preflight arms. Returns `true` when dual-gate was installed.
    /// Fail-closed: install errors clear flags so the sync path can proceed.
    @discardableResult
    func installResponsiveDualGatePreflightIfArmed(
        directories: (sharedDataDir: String, userDataDir: String)
    ) -> Bool {
        #if T9_RESPONSIVE_CANARY_INTERNAL
            return installProductionShapedCanaryIfArmed(directories: directories)
        #else
            let compileFlagEnabled: Bool = {
                #if T9_RESPONSIVE_DEVICE_PREFLIGHT_ENABLED
                    return true
                #else
                    return false
                #endif
            }()
            #if DEBUG
                let isDebugBuild = true
            #else
                let isDebugBuild = false
            #endif
            let dualGateRequested = ResponsiveRimePreflight.shouldArmDualGate(
                defaults: sharedDefaults,
                isDebugBuild: isDebugBuild,
                compileFlagEnabled: compileFlagEnabled,
                productDefaultOn: ResponsiveRimePreflight.productGateReleaseDefaultOn
            )
            guard dualGateRequested else { return false }

            guard !directories.sharedDataDir.isEmpty, !directories.userDataDir.isEmpty else {
                recordResponsivePreflightMarker(
                    ResponsiveRimePreflight.fallbackMarkerLine(
                        reason: "missing-runtime",
                        runToken: responsivePreflightRunToken
                    ),
                    level: .warning
                )
                return false
            }

            typoCorrectionRecallCoordinator.invalidateTypoCorrectionRecall()
            // Bootstrap-only: no MainActor live RimeEngineImpl session when dual-gate is active.
            controller.isResponsiveRimePipelineEnabled = true
            controller.isThreadAffineRimeOwnerEnabled = true
            controller.threadAffineEngineBootstrap = AnyThreadAffineRimeEngineBootstrap(
                ThreadAffineRimeEngineImplBootstrap(
                    sharedDataDir: directories.sharedDataDir,
                    userDataDir: directories.userDataDir,
                    preferredSchemaID: nil
                )
            )
            // Preflight residual: typo sidecar uses provider adapter (not live librime session).
            installTypoCorrectionSidecarOwner(
                CandidateProviderTypoCorrectionQuery(
                    candidateProvider: controller.candidateProvider
                )
            )
            controller.rebuildResponsiveRimeCoordinatorIfNeeded()

            let active =
                controller.threadAffineRimeCoordinator != nil
                && controller.rimeEngine is ThreadAffineRimeEngineBridge
            let ownerReady = controller.threadAffineRimeCoordinator?.isOwnerReady == true
            // REL-106: emit the engine-ready anchor on the default Release
            // dual-gate path too, not only on the synchronous fallback.
            emitThreadAffineFirstKeyEngineReadyWhenReady()
            recordResponsivePreflightMarker(
                ResponsiveRimePreflight.pathMarkerLine(
                    path: active ? .threadAffine : .fallbackMissingRuntime,
                    dualGateRequested: true,
                    dualGateActive: active,
                    runToken: responsivePreflightRunToken
                )
            )
            guard active else {
                recordResponsivePreflightMarker(
                    ResponsiveRimePreflight.fallbackMarkerLine(
                        reason: "rebuild-inactive",
                        runToken: responsivePreflightRunToken
                    ),
                    level: .warning
                )
                // Fail closed: tear down any partial dual-gate owner *before* the
                // caller creates a MainActor RimeEngineImpl (A-P1-01: at most one
                // live librime session entry in use).
                controller.isThreadAffineRimeOwnerEnabled = false
                controller.isResponsiveRimePipelineEnabled = false
                controller.threadAffineEngineBootstrap = nil
                controller.rebuildResponsiveRimeCoordinatorIfNeeded()
                return false
            }

            if ownerReady {
                recordResponsivePreflightMarker(
                    ResponsiveRimePreflight.ownerReadinessMarkerLine(
                        runToken: responsivePreflightRunToken ?? "invalid",
                        isReady: true
                    )
                )
            } else {
                Logger.shared.info(
                    "RIME owner is bootstrapping asynchronously; keyboard presentation will not wait",
                    category: .engine
                )
            }
            return true
        #endif
    }

    #if T9_RESPONSIVE_CANARY_INTERNAL
        /// Installs the real thread-affine owner only after the unique mode
        /// coordinator accepts one atomically parsed configuration snapshot.
        private func installProductionShapedCanaryIfArmed(
            directories: (sharedDataDir: String, userDataDir: String)
        ) -> Bool {
            let configuration = ResponsiveRimePreflight.canaryConfiguration(
                defaults: sharedDefaults,
                bootstrapAvailable:
                    !directories.sharedDataDir.isEmpty && !directories.userDataDir.isEmpty
            )
            let nowUnixSeconds = Date().timeIntervalSince1970
            let decision = responsiveCanaryModeCoordinator.evaluateStartup(
                configuration,
                nowUnixSeconds: nowUnixSeconds
            )
            let receiptDecision: ResponsiveRimePreflight.CanaryConfigDecision = {
                switch decision {
                case .startCanary:
                    return .startCanary
                case .useBaseline:
                    return .baseline
                }
            }()
            recordResponsivePreflightMarker(
                ResponsiveRimePreflight.extensionConfigReceipt(
                    phase: .startup,
                    configuration: configuration,
                    nowUnixSeconds: nowUnixSeconds,
                    decision: receiptDecision
                ).markerLine
            )
            guard case .startCanary = decision else {
                responsiveCanaryExpiryTimer?.invalidate()
                responsiveCanaryExpiryTimer = nil
                responsiveCanaryConfigurationMonitor?.invalidate()
                responsiveCanaryConfigurationMonitor = nil
                responsiveCanaryRunID = ""
                return false
            }

            typoCorrectionRecallCoordinator.invalidateTypoCorrectionRecall()
            responsiveCanaryRunID = configuration.runID
            controller.isResponsiveRimePipelineEnabled = true
            controller.isThreadAffineRimeOwnerEnabled = true
            controller.threadAffineEngineBootstrap = AnyThreadAffineRimeEngineBootstrap(
                ThreadAffineRimeEngineImplBootstrap(
                    sharedDataDir: directories.sharedDataDir,
                    userDataDir: directories.userDataDir,
                    preferredSchemaID: nil
                )
            )
            // CANARY-001 v1 forbids a second live typo-correction session.
            installTypoCorrectionSidecarOwner(
                CandidateProviderTypoCorrectionQuery(
                    candidateProvider: controller.candidateProvider
                )
            )
            controller.rebuildResponsiveRimeCoordinatorIfNeeded()

            guard let affine = controller.threadAffineRimeCoordinator,
                affine.isOwnerReady
            else {
                return closeFailedCanaryStartup(permitBaselineAfterTeardown: true)
            }
            guard let sessionInstance = responsiveCanaryModeCoordinator.markCanaryReady() else {
                return closeFailedCanaryStartup(permitBaselineAfterTeardown: false)
            }
            controller.markResponsiveCanaryOwnerInstalled(
                runID: configuration.runID,
                modeGeneration: responsiveCanaryModeCoordinator.modeGeneration,
                sessionInstance: sessionInstance
            )
            controller.applyRealizedSelectionFromEngine()
            if let selection = controller.rimeEngine?.runtimeSelection {
                applyRealizedRuntimeSelection(selection)
            }
            scheduleResponsiveCanaryExpiry(at: configuration.expiresAtUnixSeconds)
            startResponsiveCanaryConfigurationMonitor()
            return true
        }

        /// Returns false only after positive teardown proves that baseline creation
        /// is safe. A non-positive result consumes the activation attempt and leaves
        /// the Extension fenced without creating a second live session.
        private func closeFailedCanaryStartup(
            permitBaselineAfterTeardown: Bool
        ) -> Bool {
            guard let affine = controller.threadAffineRimeCoordinator,
                let fence = affine.issueActiveKillFence(),
                let result = affine.drainActiveKillAndShutdown(after: fence),
                result.isPositive
            else {
                responsiveCanaryModeCoordinator.failClosed("startupTeardownIncomplete")
                return true
            }

            controller.clearResponsiveCanaryAfterPositiveShutdown()
            if permitBaselineAfterTeardown {
                responsiveCanaryModeCoordinator.markFailedStartupTeardownComplete()
            } else {
                responsiveCanaryModeCoordinator.failClosed("ownerReadyRejected")
            }
            responsiveCanaryRunID = ""
            responsiveCanaryExpiryTimer?.invalidate()
            responsiveCanaryExpiryTimer = nil
            responsiveCanaryConfigurationMonitor?.invalidate()
            responsiveCanaryConfigurationMonitor = nil
            return !permitBaselineAfterTeardown
        }

        func observeResponsiveCanaryKillSwitch() {
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(responsiveCanaryConfigurationDidChange),
                name: UserDefaults.didChangeNotification,
                object: sharedDefaults
            )
        }

        @objc private func responsiveCanaryConfigurationDidChange() {
            applyResponsiveCanaryKillSwitchIfNeeded()
        }

        private func scheduleResponsiveCanaryExpiry(at unixSeconds: TimeInterval) {
            responsiveCanaryExpiryTimer?.invalidate()
            let delay = max(0, unixSeconds - Date().timeIntervalSince1970)
            responsiveCanaryExpiryTimer = Timer.scheduledTimer(
                withTimeInterval: delay,
                repeats: false
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.applyResponsiveCanaryKillSwitchIfNeeded()
                }
            }
        }

        /// App Group defaults notifications are process-local. This bounded
        /// internal-artifact timer observes an external kill without adding shared
        /// defaults I/O to the input hot path.
        func startResponsiveCanaryConfigurationMonitor() {
            responsiveCanaryConfigurationMonitor?.invalidate()
            responsiveCanaryConfigurationMonitor = Timer.scheduledTimer(
                withTimeInterval: 1,
                repeats: true
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.applyResponsiveCanaryKillSwitchIfNeeded()
                }
            }
        }

        /// Re-evaluates a complete snapshot on configuration notification. Disable,
        /// expiry or malformed configuration is treated as an asserted kill while
        /// active; no caller reads one flag and chooses a mode independently.
        func applyResponsiveCanaryKillSwitchIfNeeded() {
            guard case .canaryActive = responsiveCanaryModeCoordinator.state,
                let directories = pendingRimeRuntimeDirectories
            else { return }

            let configuration = ResponsiveRimePreflight.canaryConfiguration(
                defaults: sharedDefaults,
                bootstrapAvailable:
                    !directories.sharedDataDir.isEmpty && !directories.userDataDir.isEmpty
            )
            let nowUnixSeconds = Date().timeIntervalSince1970
            let shouldKill = ResponsiveRimePreflight.shouldTerminateActiveCanary(
                configuration: configuration,
                currentRunID: responsiveCanaryRunID,
                nowUnixSeconds: nowUnixSeconds
            )
            guard shouldKill else { return }
            recordResponsivePreflightMarker(
                ResponsiveRimePreflight.extensionConfigReceipt(
                    phase: .kill,
                    configuration: configuration,
                    nowUnixSeconds: nowUnixSeconds,
                    decision: .kill
                ).markerLine
            )
            terminateActiveCanary(reason: "configurationKill")
        }

        private func terminateActiveCanary(reason: String) {
            guard case .canaryActive = responsiveCanaryModeCoordinator.state,
                let affine = controller.threadAffineRimeCoordinator,
                let ownerFence = affine.issueActiveKillFence(),
                let transitionKey = responsiveCanaryModeCoordinator.beginActiveKill(
                    runID: responsiveCanaryRunID,
                    acceptedThroughRevision: ownerFence.acceptedThroughRevision
                )
            else {
                responsiveCanaryModeCoordinator.failClosed("\(reason)FenceUnavailable")
                return
            }

            controller.beginResponsiveCanaryPresentationFence()

            guard let result = affine.drainActiveKillAndShutdown(after: ownerFence),
                result.acceptedBacklogDrained
            else {
                responsiveCanaryModeCoordinator.failClosed("\(reason)DrainIncomplete")
                return
            }
            controller.finalizeResponsiveCanaryFencedPresentations()
            guard result.ownerDestroyed,
                !responsiveCanaryModeCoordinator.recordPositiveTerminal(
                    .ownerDestroyed,
                    key: transitionKey
                ),
                result.mailboxTerminal,
                !responsiveCanaryModeCoordinator.recordPositiveTerminal(
                    .mailboxTerminal,
                    key: transitionKey
                ),
                result.deliveryDrained,
                responsiveCanaryModeCoordinator.recordPositiveTerminal(
                    .deliveryDrained,
                    key: transitionKey
                ),
                responsiveCanaryModeCoordinator.permitsBaselineCreation
            else {
                responsiveCanaryModeCoordinator.failClosed("\(reason)TerminalIncomplete")
                return
            }

            controller.clearResponsiveCanaryAfterPositiveShutdown()
            responsiveCanaryRunID = ""
            responsiveCanaryExpiryTimer?.invalidate()
            responsiveCanaryExpiryTimer = nil
            responsiveCanaryConfigurationMonitor?.invalidate()
            responsiveCanaryConfigurationMonitor = nil
            hasActivatedVisibleRimeRuntime = false
            activateRimeRuntimeAfterKeyboardPresentation()
        }
    #endif

    /// Content-free PATH/READY/FALLBACK markers are mandatory only for an
    /// explicitly compiled device-preflight build. Ordinary Debug retains the
    /// existing engine-category logger and therefore no new default persistence
    /// side effect is introduced for users.
    private func recordResponsivePreflightMarker(
        _ message: String,
        level: Logger.Level = .info
    ) {
        #if T9_AUTO_ANCHOR_DEVICE_PREFLIGHT
            Logger.shared.devicePreflightPerformance(message, level: level)
            Logger.shared.requestFlush()
        #else
            switch level {
            case .debug:
                Logger.shared.debug(message, category: .engine)
            case .info:
                Logger.shared.info(message, category: .engine)
            case .warning:
                Logger.shared.warning(message, category: .engine)
            case .error:
                Logger.shared.error(message, category: .engine)
            }
        #endif
    }

    private var responsivePreflightRunToken: String? {
        #if T9_AUTO_ANCHOR_DEVICE_PREFLIGHT
            return devicePreflightRunToken ?? "invalid"
        #else
            return nil
        #endif
    }

    /// Align chrome + controller T9 semantics with the schema librime actually selected.
    func applyRealizedRuntimeSelection(from engine: RimeEngineImpl) {
        guard let realized = engine.runtimeSelection else { return }
        applyRealizedRuntimeSelection(realized)
    }

    /// Align chrome + controller with a published realized selection.
    /// Reloads the key grid when the realized layout diverges from provisional chrome.
    func applyRealizedRuntimeSelection(_ realized: RimeRuntimeSelection) {
        let previousLayout = cachedLayoutStyle
        let previousSemantics = controller.usesT9InputSemantics
        let previousShuangpinLegendTable = cachedShuangpinLegendTable
        controller.applyRealizedSelectionFromEngine()
        (candidateBar as? CandidateBarView)?.setSchemaMismatchVisible(controller.realizedSchemaMismatch != nil)
        controller.usesT9InputSemantics = realized.usesT9InputSemantics
        let surface = realized.surface
        cachedT9ReadinessMatched = surface.t9ReadinessMatched
        cachedLayoutStyle = surface.layoutStyle
        cachedShuangpinLegendTable =
            surface.usesT9InputSemantics
            ? nil
            : ShuangpinLegendTable.table(forSchemaID: realized.effectiveSchemaID)
        Logger.shared.info(
            "Applied realized selection schema=\(realized.effectiveSchemaID) "
                + "layout=\(surface.layoutStyle.rawValue) usesT9=\(surface.usesT9InputSemantics)",
            category: .engine
        )
        // PB-017 PR-2：双拼方案在 26 键槽位内切换（如 小鹤↔自然码）不改变布局，
        // 但键帽副标内容随 schema 变化，同样需要重建键帽。
        let layoutChanged =
            previousLayout != cachedLayoutStyle || previousSemantics != controller.usesT9InputSemantics
            || previousShuangpinLegendTable != cachedShuangpinLegendTable
        if layoutChanged, isKeyboardUIInstalled {
            reloadKeyboard()
        }
    }

    /// UIKit does not guarantee viewWillDisappear when the host replaces a keyboard
    /// controller. The extension-host notification is the last documented boundary
    /// before the process may be suspended, so runtime locks must be released here.
    func observeExtensionHostLifecycle() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(extensionHostWillResignActive(_:)),
            name: .NSExtensionHostWillResignActive,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(extensionHostDidBecomeActive(_:)),
            name: .NSExtensionHostDidBecomeActive,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(pasteboardDidChange(_:)),
            name: UIPasteboard.changedNotification,
            object: nil
        )
    }

    @objc private func pasteboardDidChange(_ notification: Notification) {
        pasteSession.noteClipboardChanged()
        refreshPasteToolbar()
    }

    func executeHostRecoveryAction(
        _ action: KeyboardHostRecoveryAction,
        canaryResumeRequested: Bool
    ) {
        switch action {
        case .none:
            break
        case .suspendRuntime:
            suspendKeyboardRuntime(reason: "extensionHostWillResignActive", updateUI: false)
        case .performSharedResume:
            Logger.shared.resumePersistenceForExtensionLifecycle()
            diagnosticsJournal.resumeForExtensionLifecycle()
            t9DiagnosticsPump?.enable()
            performHostSharedResumeAfterLicense(canaryResumeRequested: canaryResumeRequested)
        case .rearmFirstFrameGate:
            activateRimeRuntimeAfterKeyboardPresentation()
        case .completeFirstFrameActivation:
            startRimeRuntimeAfterFirstFrame()
        }
    }

    @objc private func extensionHostWillResignActive(_ notification: Notification) {
        pasteToolbarSuspended = true
        pasteSession.noteHostResign()
        refreshPasteToolbar()
        // m1: 宿主失活无法证明回来后仍是同一字段；丢弃地址类临时快照（fail-safe）。
        controller?.clearAddressLikeSessionSnapshot()
        guard hostNotificationMatchesCurrentExtensionContext(notification) else { return }
        #if DEBUG
            recordKeyboardVisualDiagnostic("HOST_RESIGN_BEFORE")
        #endif
        #if DEBUG && T9_P3_D1_LIFECYCLE_HARNESS
            p3d1RecordLifecycleMarker("HOST_RESIGN_BEGIN", reason: "extensionHost")
        #endif
        KeyboardWakeDiagnosticProducer.recordKeyboardLifecycle(
            .hostWillResignActive,
            journal: diagnosticsJournal,
            context: wakeDiagnosticContext
        )
        let action = hostLifecycleRecoveryGate.handleHostWillResignActive(
            context: currentHostExtensionContextID(),
            activatedAtSuspend: hasActivatedVisibleRimeRuntime
        )
        executeHostRecoveryAction(action, canaryResumeRequested: false)
        #if DEBUG
            recordKeyboardVisualDiagnostic("HOST_RESIGN_AFTER")
        #endif
    }

    @objc private func extensionHostDidBecomeActive(_ notification: Notification) {
        pasteToolbarSuspended = false
        if controller != nil {
            refreshCachedSettings(source: "hostDidBecomeActive")
        }
        // 结果 Y 只在仍挂着 pendingReturn 时重置。出现已经清过的不再加一代。
        pasteSession.noteHostBecomeActive()
        defer { refreshPasteToolbar() }
        guard hostNotificationMatchesCurrentExtensionContext(notification) else { return }
        #if DEBUG
            recordKeyboardVisualDiagnostic("HOST_ACTIVE_BEFORE")
        #endif
        KeyboardWakeDiagnosticProducer.recordKeyboardLifecycle(
            .hostDidBecomeActive,
            journal: diagnosticsJournal,
            context: wakeDiagnosticContext
        )
        let hasWindow = view.window != nil
        let preview = hostLifecycleRecoveryGate.previewHostDidBecomeActive(
            context: currentHostExtensionContextID(),
            hasWindow: hasWindow
        )
        let permission = resolveHostRecoveryCanaryPermission(
            grantVisibilityResume: preview == .performSharedResume
        )
        let canaryResumeRequested: Bool = {
            if case .visibilitySuspended(let granted) = permission {
                return granted
            }
            return false
        }()
        let action = hostLifecycleRecoveryGate.handleHostDidBecomeActive(
            context: currentHostExtensionContextID(),
            hasWindow: hasWindow,
            canary: permission
        )
        executeHostRecoveryAction(action, canaryResumeRequested: canaryResumeRequested)
        #if DEBUG
            recordKeyboardVisualDiagnostic("HOST_ACTIVE_AFTER")
        #endif
    }

}

#if DEBUG && T9_P3_D1_LIFECYCLE_HARNESS

    // MARK: - P3-D1 T02/T03 controlled lifecycle seam

    private nonisolated struct P3D1LifecycleHarnessBootstrap: ThreadAffineRimeEngineBootstrap, Sendable {
        let delayNanoseconds: UInt64
        let runID: String

        func makeEngineOnOwnerThread() -> any RimeEngine {
            P3D1LifecycleHarnessRimeEngine(
                delayNanoseconds: delayNanoseconds,
                runID: runID
            )
        }
    }

    /// A content-free engine used only by the host-driven lifecycle proof.
    ///
    /// The fake intentionally has no candidate dictionary and never stores the key
    /// text. It only keeps a slot count so the owner can be delayed and still return
    /// a valid composition-shaped snapshot. This type is compiled only when the
    /// explicit harness flag is supplied to xcodebuild.
    private nonisolated final class P3D1LifecycleHarnessRimeEngine: RimeEngine {
        private let delayNanoseconds: UInt64
        private let runID: String
        private var compositionLength = 0

        init(delayNanoseconds: UInt64, runID: String) {
            self.delayNanoseconds = delayNanoseconds
            self.runID = runID
            Logger.shared.devicePreflightPerformance(
                "P3LIFE schema=v1 marker=OWNER_READY run=\(runID) "
                    + "ownerThread=background engine=fake delayMs=150"
            )
            Logger.shared.requestFlush()
        }

        var runtimeSelection: RimeRuntimeSelection? { nil }

        var onRuntimeSelectionChanged: ((RimeRuntimeSelection) -> Void)?

        var diagnosticSessionSnapshot: RimeSessionDiagnosticSnapshot? {
            // Fixed, content-free identity: it proves that one owner instance was
            // used without exposing a real session pointer or user input.
            RimeSessionDiagnosticSnapshot(identity: 0x5033_D031, isValid: true)
        }

        func processKey(_ key: String) -> RimeOutput {
            _ = key
            Logger.shared.devicePreflightPerformance(
                "P3LIFE schema=v1 marker=OWNER_BEGIN run=\(runID) "
                    + "ownerThread=background delayMs=150"
            )
            Logger.shared.requestFlush()
            Thread.sleep(forTimeInterval: TimeInterval(delayNanoseconds) / 1_000_000_000)
            compositionLength += 1
            let output = outputSnapshot()
            Logger.shared.devicePreflightPerformance(
                "P3LIFE schema=v1 marker=OWNER_END run=\(runID) "
                    + "ownerThread=background delayMs=150 slots=\(compositionLength)"
            )
            Logger.shared.requestFlush()
            return output
        }

        func selectCandidate(at index: Int) -> RimeOutput {
            _ = index
            return outputSnapshot()
        }

        func selectCandidate(globalIndex index: Int) -> RimeOutput {
            _ = index
            return outputSnapshot()
        }

        func candidateWindow(from globalIndex: Int, limit: Int) -> RimeCandidateWindow {
            _ = limit
            return RimeCandidateWindow(
                candidates: [],
                startIndex: globalIndex,
                nextIndex: globalIndex,
                hasMoreCandidates: false
            )
        }

        func deleteBackward() -> RimeOutput {
            compositionLength = max(0, compositionLength - 1)
            return outputSnapshot()
        }

        func replaceInput(_ input: String) -> RimeOutput {
            compositionLength = input.isEmpty ? 0 : max(1, input.count)
            return outputSnapshot()
        }

        func resetSession() {
            compositionLength = 0
        }

        func recoverSession() {
            compositionLength = 0
        }

        func suspendForVisibilityChange() {
            compositionLength = 0
        }

        func resumeAfterVisibilityChange() {
            compositionLength = 0
        }

        func isComposing() -> Bool {
            compositionLength > 0
        }

        func pageUp() -> RimeOutput {
            outputSnapshot()
        }

        func pageDown() -> RimeOutput {
            outputSnapshot()
        }

        private func outputSnapshot() -> RimeOutput {
            guard compositionLength > 0 else {
                return RimeOutput(composition: nil, candidates: [], highlightedIndex: -1)
            }

            let placeholder = String(repeating: "·", count: compositionLength)
            return RimeOutput(
                rawInput: nil,
                composition: RimeComposition(
                    preeditText: placeholder,
                    cursorPosition: placeholder.utf8.count,
                    length: placeholder.utf8.count
                ),
                candidates: [],
                highlightedIndex: -1
            )
        }
    }

    extension KeyboardViewController {
        /// Installs the controlled owner without requiring deployed App Group RIME
        /// data. The explicit compile flag is the only arm; no UserDefaults or
        /// Release setting can activate this seam.
        @discardableResult
        func installP3D1LifecycleHarnessIfArmed() -> Bool {
            if let coordinator = controller.threadAffineRimeCoordinator {
                let ownerReady = coordinator.isOwnerReady
                p3d1RecordLifecycleMarker(
                    ownerReady ? "VISIBLE_REUSE" : "VISIBLE_NOT_READY",
                    reason: ownerReady ? "ownerAlreadyInstalled" : "ownerResumeFailed"
                )
                return ownerReady
            }

            typoCorrectionRecallCoordinator.invalidateTypoCorrectionRecall()
            controller.isResponsiveRimePipelineEnabled = true
            controller.isThreadAffineRimeOwnerEnabled = true
            controller.threadAffineEngineBootstrap = AnyThreadAffineRimeEngineBootstrap(
                P3D1LifecycleHarnessBootstrap(
                    delayNanoseconds: 150_000_000,
                    runID: p3d1LifecycleRunID
                )
            )
            installTypoCorrectionSidecarOwner(
                CandidateProviderTypoCorrectionQuery(
                    candidateProvider: controller.candidateProvider
                )
            )
            controller.rebuildResponsiveRimeCoordinatorIfNeeded()

            let active =
                controller.threadAffineRimeCoordinator != nil
                && controller.rimeEngine is ThreadAffineRimeEngineBridge
            let ownerReady = controller.threadAffineRimeCoordinator?.isOwnerReady == true
            p3d1RecordLifecycleMarker(
                active && ownerReady ? "VISIBLE_READY" : "VISIBLE_NOT_READY",
                reason: active ? "fakeOwner" : "rebuildInactive"
            )
            return active && ownerReady
        }

        /// Emits only lifecycle counters and owner watermarks. It deliberately does
        /// not read composition, candidate, marked-text, or host-document content.
        func p3d1RecordLifecycleMarker(
            _ marker: String,
            reason: String = "none",
            cleared: Bool = false
        ) {
            p3d1LifecycleLastCleared = p3d1LifecycleLastCleared || cleared
            p3d1LifecycleLastReturnClean =
                p3d1LifecycleLastReturnClean || marker == "RETURN_CLEAN"
            let diagnostics = controller?.threadAffineRimeCoordinator?.diagnostics
            let coordinator = controller?.threadAffineRimeCoordinator
            let gate =
                controller?.isResponsiveRimePipelineEnabled == true
                && controller?.isThreadAffineRimeOwnerEnabled == true
            let revision =
                coordinator?.lastPublished?.revision
                ?? coordinator?.lastAcceptReceipt?.revision
                ?? 0
            let sanitizedReason =
                reason
                .replacingOccurrences(of: " ", with: "_")
                .replacingOccurrences(of: "=", with: "-")
            let line =
                "P3LIFE schema=v1 marker=\(marker) run=\(p3d1LifecycleRunID) "
                + "gate=\(gate ? 1 : 0) epoch=\(diagnostics?.sessionEpoch ?? 0) "
                + "rev=\(revision) pending=\(diagnostics?.pendingWorkDepth ?? 0) "
                + "accepted=\(coordinator?.lastAcceptReceipt?.revision ?? 0) "
                + "applied=\(p3d1LifecycleAppliedCount) "
                + "stale=\(diagnostics?.skippedStaleEpochCount ?? 0) "
                + "discard=\(diagnostics?.rejectedAtBoundCount ?? 0) "
                + "terminal=\(diagnostics?.isDeliveryTerminal == true ? 1 : 0) "
                + "ownerReady=\(coordinator?.isOwnerReady == true ? 1 : 0) "
                + "cleared=\(p3d1LifecycleLastCleared ? 1 : 0) "
                + "returnClean=\(p3d1LifecycleLastReturnClean ? 1 : 0) "
                + "reason=\(sanitizedReason)"
            p3d1LifecycleDiagnosticElement?.accessibilityValue = line
            Logger.shared.devicePreflightPerformance(line)
            Logger.shared.requestFlush()
        }

        /// A content-free accessibility handshake lets the host UI test validate
        /// that the installed appex really contains this harness. It is compiled
        /// only for the explicit DEBUG target flag and is never a Release surface.
        func p3d1InstallLifecycleAccessibilityElementIfNeeded() {
            guard p3d1LifecycleDiagnosticElement == nil,
                let keyboardSurfaceView
            else { return }

            let element = UIView(frame: .zero)
            element.translatesAutoresizingMaskIntoConstraints = false
            element.isAccessibilityElement = true
            element.accessibilityIdentifier = "P3D1LifecycleHarness"
            element.accessibilityLabel = "P3D1 lifecycle harness"
            element.isUserInteractionEnabled = false
            element.alpha = 0.01
            keyboardSurfaceView.addSubview(element)
            NSLayoutConstraint.activate([
                element.leadingAnchor.constraint(equalTo: keyboardSurfaceView.leadingAnchor),
                element.topAnchor.constraint(equalTo: keyboardSurfaceView.topAnchor),
                element.widthAnchor.constraint(equalToConstant: 1),
                element.heightAnchor.constraint(equalToConstant: 1),
            ])
            p3d1LifecycleDiagnosticElement = element
            p3d1RecordLifecycleMarker("SURFACE_READY", reason: "accessibilityHandshake")
        }
    }

#endif

// MARK: - REL-106 first-key latency instrumentation (Tier A, release path)
//
// Everything the key path needs is captured here, once: the coarse device class,
// the validated S0 process-start anchor and the appearance ordinal. Emission
// sites below only build a bounded value-type event and push it into the
// existing ingress; the journal writer decides enablement.

extension KeyboardViewController {

    /// Once per process, at `bootstrapKeyboard()`: derive the device bucket and
    /// validate the S0 anchors. Both are cached, so no `sysctl` read can ever
    /// happen on the key path.
    func captureFirstKeyProcessAnchors(monotonicAtBootstrap: CFTimeInterval) {
        firstKeyDeviceClass = FirstKeyDeviceIdentity.deviceClass()
        firstKeyProcessStartSinceBoot = FirstKeyDeviceIdentity.validatedProcessStartSinceBoot(
            monotonicAtBootstrap: monotonicAtBootstrap
        )
    }

    /// Appearance boundary: bump the cached ordinal (1...255), reset the
    /// per-appearance caps and re-anchor `since_appearance_ms`.
    func beginFirstKeyAppearance(monotonic: CFTimeInterval = CACurrentMediaTime()) {
        firstKeyAppearanceOrdinal = min(
            firstKeyAppearanceOrdinal + 1,
            DiagnosticEvent.appearanceOrdinalRange.upperBound
        )
        firstKeyEmissionBudget.reset()
        firstKeyAppearanceAnchor = monotonic
        FirstKeyCommitObservation.disarm()
        cancelFirstKeyCommitFrameGate()
    }

    /// Tier A #1 (<=1 per appearance): `presentation.appeared` extended with the
    /// S0 evidence and the derived warm class.
    func recordFirstKeyAppearanceAnchor() {
        guard firstKeyEmissionBudget.take(.appeared) else { return }
        var fields: [DiagnosticEvent.Field] = [
            .count(.appearanceOrdinal, firstKeyAppearanceOrdinal),
            .deviceClass(firstKeyDeviceClass),
        ]
        let processToFirstAppearanceMilliseconds = firstKeyProcessStartSinceBoot.flatMap {
            DiagnosticEvent.firstKeyMilliseconds(fromSeconds: CACurrentMediaTime() - $0)
        }
        if let gap = processToFirstAppearanceMilliseconds {
            fields.append(.duration(.processToFirstAppearance, gap))
            // This event *is* the appearance anchor, so the process age and the
            // process-to-appearance gap coincide here.
            fields.append(.duration(.sinceProcessStart, gap))
        }
        let prewarm = DiagnosticEvent.classifyFirstKeyPrewarm(
            processToFirstAppearanceMilliseconds: processToFirstAppearanceMilliseconds
        )
        fields.append(.flag(.prewarmDetermined, prewarm.isDetermined))
        fields.append(.flag(.prewarmed, prewarm.isPrewarmed))
        if !prewarm.isDetermined {
            fields.append(.reason(.prewarmUnknown))
        }
        // PERF-106-PHASE1-001: bounded memory/thermal telemetry on the
        // presentation.appeared anchor (Tier A fields, zero user input).
        let memorySample = ExtensionMemorySample.capture()
        fields.append(contentsOf: memorySample.diagnosticFields())
        // PERF-106-PHASE1-001 code-r2 (F2): the same fresh sample drives the
        // proactive low-headroom release (<=15 MB); the english-mode guard and
        // the never-touch-Rime rule live inside the controller call.
        controller?.releaseLexiconMemoryForSampleIfLowHeadroom(memorySample)
        diagnosticsJournal.recordFirstKey(
            code: .presentationAppeared,
            fields: fields,
            appearanceID: diagnosticsAppearanceID
        )
    }

    /// Tier A #2 (<=1 per appearance): the engine-ready anchor carrying the four
    /// `RimeEngineImpl` startup phases. `dictionary_load_ms` stays unavailable
    /// because librime owns that work and exposes no timer.
    func recordFirstKeyEngineReady(_ durations: FirstKeyStartupPhaseDurations) {
        guard firstKeyEmissionBudget.take(.engineReady) else { return }
        var fields: [DiagnosticEvent.Field] = [
            .count(.appearanceOrdinal, firstKeyAppearanceOrdinal)
        ]
        let phases: [(DiagnosticEvent.DurationMetric, Double)] = [
            (.engineSetup, durations.setupMs),
            (.engineInitialize, durations.initializeMs),
            (.engineSession, durations.sessionMs),
            (.engineSchema, durations.schemaMs),
        ]
        for (metric, milliseconds) in phases {
            guard let value = DiagnosticEvent.firstKeyMilliseconds(fromSeconds: milliseconds / 1_000)
            else { continue }
            fields.append(.duration(metric, value))
        }
        if let sinceAppearance = DiagnosticEvent.firstKeyMilliseconds(
            fromSeconds: CACurrentMediaTime() - firstKeyAppearanceAnchor
        ) {
            fields.append(.duration(.sinceAppearance, sinceAppearance))
        }
        // PERF-106-PHASE1-001: bounded memory/thermal telemetry on the
        // rime.owner.published anchor (Tier A fields, zero user input).
        let memorySample = ExtensionMemorySample.capture()
        fields.append(contentsOf: memorySample.diagnosticFields())
        // PERF-106-PHASE1-001 code-r2 (F2): second low-headroom check on the
        // engine-ready anchor; release decisions reuse the guard above.
        controller?.releaseLexiconMemoryForSampleIfLowHeadroom(memorySample)
        diagnosticsJournal.recordFirstKey(
            code: .rimeOwnerPublished,
            fields: fields,
            appearanceID: diagnosticsAppearanceID
        )
    }

    /// Arms the first-key probes for exactly one key per appearance. Every later
    /// key only pays this budget read.
    func beginFirstKeyMeasurement() -> Bool {
        guard firstKeyEmissionBudget.take(.inputAction) else { return false }
        FirstKeyCommitObservation.arm()
        (controller.rimeEngine as? FirstKeyRimeTimingProviding)?.armFirstKeyProcessKeyStageCapture()
        return true
    }

    /// Tier A #3 (<=1 per appearance): `.input.action` for the first key, with the
    /// segments that were actually measured. A segment that did not happen is
    /// omitted, never clamped to 0.
    func finishFirstKeyMeasurement(
        keyTotalSeconds: CFTimeInterval,
        uiApplySeconds: CFTimeInterval,
        engine: FirstKeyRimeTimingProviding?,
        actionSequence: UInt64?
    ) {
        var fields: [DiagnosticEvent.Field] = [
            .count(.appearanceOrdinal, firstKeyAppearanceOrdinal)
        ]
        if let total = DiagnosticEvent.firstKeyMilliseconds(fromSeconds: keyTotalSeconds) {
            fields.append(.duration(.firstKeyTotal, total))
        }
        if let engine, let stages = engine.takeFirstKeyProcessKeyStages() {
            if let processKey = DiagnosticEvent.firstKeyMilliseconds(
                fromSeconds: stages.processKeyMs / 1_000
            ) {
                fields.append(.duration(.rimeProcessKey, processKey))
            }
            if let collect = DiagnosticEvent.firstKeyMilliseconds(
                fromSeconds: stages.outputCollectMs / 1_000
            ) {
                fields.append(.duration(.rimeOutputCollect, collect))
            }
        }
        if let uiApply = DiagnosticEvent.firstKeyMilliseconds(fromSeconds: uiApplySeconds) {
            fields.append(.duration(.uiApply, uiApply))
        }
        if let commit = FirstKeyCommitObservation.take() {
            if let commitMilliseconds = DiagnosticEvent.firstKeyMilliseconds(
                fromSeconds: commit.milliseconds / 1_000
            ) {
                fields.append(.duration(.commit, commitMilliseconds))
                armFirstKeyCommitFrameGate(committedAt: commit.returnedAt)
            }
        }
        diagnosticsJournal.recordFirstKey(
            code: .inputAction,
            fields: fields,
            appearanceID: diagnosticsAppearanceID,
            actionSequence: actionSequence
        )
    }

    /// Arms the one-shot display link that carries the late
    /// `commit_to_next_frame_ms` value. Skipped when this appearance already spent
    /// its `.presentation.frame` slot.
    private func armFirstKeyCommitFrameGate(committedAt: CFTimeInterval) {
        guard !firstKeyEmissionBudget.hasTaken(.commitFrame) else { return }
        cancelFirstKeyCommitFrameGate()
        let target = KeyboardCommitFrameDisplayLinkTarget(controller: self)
        let displayLink = CADisplayLink(target: target, selector: #selector(target.displayLinkDidFire(_:)))
        displayLink.add(to: .main, forMode: .common)
        firstKeyCommitFrameTarget = target
        firstKeyCommitFrameDisplayLink = displayLink
        pendingFirstKeyCommitReturnTime = committedAt
    }

    /// Tier A #4 (<=1 per appearance): the late frame value. A tick outside the
    /// bound drops the field and emits nothing.
    func handleFirstKeyCommitFrameTick(_ displayLink: CADisplayLink) {
        guard displayLink === firstKeyCommitFrameDisplayLink else {
            displayLink.invalidate()
            return
        }
        let committedAt = pendingFirstKeyCommitReturnTime
        cancelFirstKeyCommitFrameGate()
        guard let committedAt else { return }
        let deltaMilliseconds = (CACurrentMediaTime() - committedAt) * 1_000
        guard deltaMilliseconds.isFinite,
            deltaMilliseconds >= 0,
            deltaMilliseconds <= FirstKeyCommitObservation.frameBoundMilliseconds,
            firstKeyEmissionBudget.take(.commitFrame),
            let value = DiagnosticEvent.firstKeyMilliseconds(fromSeconds: deltaMilliseconds / 1_000)
        else { return }
        diagnosticsJournal.recordFirstKey(
            code: .presentationFrame,
            fields: [
                .count(.appearanceOrdinal, firstKeyAppearanceOrdinal),
                .duration(.commitToNextFrame, value),
            ],
            appearanceID: diagnosticsAppearanceID
        )
    }

    func cancelFirstKeyCommitFrameGate() {
        firstKeyCommitFrameDisplayLink?.invalidate()
        firstKeyCommitFrameDisplayLink = nil
        firstKeyCommitFrameTarget = nil
        pendingFirstKeyCommitReturnTime = nil
    }

    /// REL-106: on the default Release dual-gate path the owner thread builds
    /// the live engine asynchronously. Wait a bounded amount at the appearance
    /// boundary, then give up (field unavailable, never zero).
    private func emitThreadAffineFirstKeyEngineReadyWhenReady(attempt: Int = 0) {
        if let durations = (controller.rimeEngine as? FirstKeyRimeTimingProviding)?
            .firstKeyStartupPhaseDurations
        {
            recordFirstKeyEngineReady(durations)
            return
        }
        guard attempt < 20 else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            try? await Task.sleep(nanoseconds: 50_000_000)
            self.emitThreadAffineFirstKeyEngineReadyWhenReady(attempt: attempt + 1)
        }
    }

}

/// REL-106: the only place that reads `sysctl`. Called once from
/// `bootstrapKeyboard()`; never from the key path.
nonisolated enum FirstKeyDeviceIdentity {

    /// `sysctl hw.machine` through a closed prefix table; unmatched is `unknown`.
    static func deviceClass() -> DiagnosticEvent.DeviceClass {
        DiagnosticEvent.DeviceClass.classify(machineIdentifier: machineIdentifier())
    }

    /// Validates the two wall-clock anchors against the first in-process monotonic
    /// marker (design §S0, resolution (b)). nil means unavailable, never zero.
    static func validatedProcessStartSinceBoot(
        monotonicAtBootstrap: CFTimeInterval
    ) -> Double? {
        guard let processStartWall = processStartWallSeconds(), let bootWall = bootTimeWallSeconds()
        else { return nil }
        return DiagnosticEvent.validatedFirstKeyProcessStartSinceBootSeconds(
            processStartWallSeconds: processStartWall,
            bootWallSeconds: bootWall,
            monotonicAtBootstrapSeconds: monotonicAtBootstrap
        )
    }

    static func machineIdentifier() -> String? {
        var size = 0
        guard sysctlbyname("hw.machine", nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var value = [UInt8](repeating: 0, count: size)
        guard sysctlbyname("hw.machine", &value, &size, nil, 0) == 0 else { return nil }
        return String(decoding: value.prefix { $0 != 0 }, as: UTF8.self)
    }

    static func bootTimeWallSeconds() -> Double? {
        var bootTime = timeval()
        var size = MemoryLayout<timeval>.stride
        var mib: [Int32] = [CTL_KERN, KERN_BOOTTIME]
        guard sysctl(&mib, 2, &bootTime, &size, nil, 0) == 0 else { return nil }
        return Double(bootTime.tv_sec) + Double(bootTime.tv_usec) / 1_000_000
    }

    static func processStartWallSeconds() -> Double? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let start = info.kp_proc.p_starttime
        return Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000
    }
}
