import KeyboardCore
import KeyboardPreviewUI
import UIKit

extension KeyboardViewController {
    /// 在系统输入容器中安装内容；所有行与总高使用同一份有效行高。
    func setupRootStack() {
        keyboardSurfaceView = KeyboardSurfaceView(productionHost: ())

        keyboardSurfaceMaterialView = UIVisualEffectView(effect: nil)
        keyboardSurfaceMaterialView.translatesAutoresizingMaskIntoConstraints = false

        keyboardSurfaceFillView = UIView()
        keyboardSurfaceFillView.translatesAutoresizingMaskIntoConstraints = false

        keyboardSurfaceHighlightView = UIView()
        keyboardSurfaceHighlightView.translatesAutoresizingMaskIntoConstraints = false

        rootStack = KeyboardInputHitAreaStackView()
        rootStack.axis = .vertical
        rootStack.spacing = keySpacing
        rootStack.distribution = .fill
        rootStack.alignment = .fill
        rootStack.translatesAutoresizingMaskIntoConstraints = false

        view.clipsToBounds = true
        applyKeyboardSurfaceStyle()

        view.addSubview(keyboardSurfaceView)
        keyboardSurfaceView.installProductionChrome(
            material: keyboardSurfaceMaterialView,
            fill: keyboardSurfaceFillView,
            highlight: keyboardSurfaceHighlightView,
            content: rootStack
        )
        NSLayoutConstraint.activate([
            keyboardSurfaceView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            keyboardSurfaceView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            keyboardSurfaceView.topAnchor.constraint(equalTo: view.topAnchor),
            keyboardSurfaceView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            keyboardSurfaceMaterialView.leadingAnchor.constraint(equalTo: keyboardSurfaceView.leadingAnchor),
            keyboardSurfaceMaterialView.trailingAnchor.constraint(equalTo: keyboardSurfaceView.trailingAnchor),
            keyboardSurfaceMaterialView.topAnchor.constraint(equalTo: keyboardSurfaceView.topAnchor),
            keyboardSurfaceMaterialView.bottomAnchor.constraint(equalTo: keyboardSurfaceView.bottomAnchor),

            keyboardSurfaceFillView.leadingAnchor.constraint(equalTo: keyboardSurfaceView.leadingAnchor),
            keyboardSurfaceFillView.trailingAnchor.constraint(equalTo: keyboardSurfaceView.trailingAnchor),
            keyboardSurfaceFillView.topAnchor.constraint(equalTo: keyboardSurfaceView.topAnchor),
            keyboardSurfaceFillView.bottomAnchor.constraint(equalTo: keyboardSurfaceView.bottomAnchor),

            keyboardSurfaceHighlightView.leadingAnchor.constraint(
                equalTo: keyboardSurfaceView.leadingAnchor, constant: 18),
            keyboardSurfaceHighlightView.trailingAnchor.constraint(
                equalTo: keyboardSurfaceView.trailingAnchor, constant: -18),
            keyboardSurfaceHighlightView.topAnchor.constraint(equalTo: keyboardSurfaceView.topAnchor, constant: 1),
            keyboardSurfaceHighlightView.heightAnchor.constraint(equalToConstant: 1),

            rootStack.leadingAnchor.constraint(equalTo: keyboardSurfaceView.leadingAnchor, constant: 7),
            rootStack.trailingAnchor.constraint(equalTo: keyboardSurfaceView.trailingAnchor, constant: -7),
            rootStack.topAnchor.constraint(equalTo: keyboardSurfaceView.topAnchor, constant: keyboardContentTopInset),
            rootStack.bottomAnchor.constraint(
                equalTo: keyboardSurfaceView.bottomAnchor, constant: -keyboardContentBottomInset),
        ])
        #if DEBUG
            // Read from the extension bundle so the label identifies the running keyboard.
            let stampURL = Bundle.main.bundleURL.appendingPathComponent("BuildStamp.txt")
            let stamp = (try? String(contentsOf: stampURL, encoding: .utf8)) ?? "unknown build"
            Logger.shared.info(
                "t9.diagnostic.keyboard-start stamp=\(stamp.trimmingCharacters(in: .whitespacesAndNewlines))",
                category: .display, bypassCategoryFilter: true
            )
            let stampLabel = UILabel()
            stampLabel.text = stamp.trimmingCharacters(in: .whitespacesAndNewlines)
            stampLabel.font = .monospacedSystemFont(ofSize: 9, weight: .medium)
            stampLabel.textColor = .white
            stampLabel.backgroundColor = UIColor.black.withAlphaComponent(0.75)
            stampLabel.isUserInteractionEnabled = false
            stampLabel.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(stampLabel)
            NSLayoutConstraint.activate([
                stampLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -2),
                stampLabel.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -2),
                stampLabel.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 2),
            ])
        #endif
        #if DEBUG && T9_P3_D1_LIFECYCLE_HARNESS
            p3d1InstallLifecycleAccessibilityElementIfNeeded()
        #endif
        Logger.shared.debug(
            "setupRootStack: transparent surface, content top+\(keyboardContentTopInset), "
                + "bottom-\(keyboardContentBottomInset), hMargin=7",
            category: .display
        )
    }

    private func installCandidateBarRow() {
        // The arranged row obeys the key margins. Only its ordinary child extends to the surface;
        // UIStackView therefore never has to contain an oversized arrangedSubview.
        let row = CandidateBarRowView(header: candidateBar)
        rootStack.addArrangedSubview(row)
        rootStack.setCustomSpacing(0, after: row)
        NSLayoutConstraint.activate([
            candidateBar.leadingAnchor.constraint(equalTo: keyboardSurfaceView.leadingAnchor),
            candidateBar.trailingAnchor.constraint(equalTo: keyboardSurfaceView.trailingAnchor),
        ])
    }

    /// UI-107-REMOVE-OPEN-FLASH-001: every rebuild path (open, Chinese/English,
    /// T9/26-key/Numpad switches, quick menu, style preview) routes through this
    /// single entry, so the implicit-animation prohibition lives here instead of
    /// at each caller. The body runs with UIView implicit animations disabled
    /// and a CATransaction that suppresses layer actions: recycled buttons get
    /// their titles/icons re-applied in the same frame, never cross-fading.
    /// User-triggered animations elsewhere (callout fade, panel expand) are
    /// separate transactions and unaffected.
    func reloadKeyboard() {
        UIView.performWithoutAnimation {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            reloadKeyboardBody()
            CATransaction.commit()
        }
    }

    private func reloadKeyboardBody() {
        // PB-016 §3.2 #5: a direct keyboard rebuild releases any in-flight
        // quick-menu selection so the gate never outlives the chrome it was
        // opened against; the owner result is discarded on arrival (#2).
        forceDismissQuickMenu()
        controller.quickMenuSessionCommandConsumer?.abandonInFlightSelection()
        isCandidateExpanded = false
        isPinyinPathExpanded = false
        candidateExpandedPanel?.removeFromSuperview()
        candidateExpandedPanel = nil
        pinyinPathExpandedPanel?.removeFromSuperview()
        pinyinPathExpandedPanel = nil
        pinyinPathCollectionView = nil
        t9PinyinPathBarView = nil
        candidateCollectionView = nil
        expandedPanelScrollView = nil
        expandedCandidateCollectionView = nil
        candidateCellSizeCache.removeAll(keepingCapacity: true)
        rootStack.alpha = 1
        rootStack.isHidden = false
        rootStack.isUserInteractionEnabled = !isStylePreview
        clearAllRows()
        if shouldReserveT9PinyinPathBar {
            let pathBar = makeT9PinyinPathBar()
            rootStack.addArrangedSubview(pathBar)
            rootStack.setCustomSpacing(0, after: pathBar)
        }
        candidateBar = makeCandidateBar()
        #if DEBUG && KEYBOARD_WAKE_OWNER_PROBE
            // Construction refreshes the old bar; bind the new bar before updating its probe.
            refreshWakeOwnerProbeControls()
        #endif
        installCandidateBarRow()
        refreshQuickMenuEntryVisibility()
        addKeyboardRows(for: controller.state)
        updateReturnKeyAppearance()
        updateSelectPinyinButtonAvailability()
        installPreferredKeyboardHeight()
        installKeyCallout()
        Logger.shared.debug(
            "reloadKeyboard: candidateBar=\(candidateBar != nil ? "OK" : "nil"), rows=\(rootStack.arrangedSubviews.count)",
            category: .display
        )
        #if DEBUG
            applyDebugKeyHitboxOverlaySetting()
        #endif
    }

    func installKeyboardUIIfNeeded() {
        if isKeyboardHeightManaged {
            let resolved = resolveKeyboardRowHeight(pathHeight: presentedT9PinyinPathBarHeight)
            if !resolved {
                let geometryKnown = currentKeyboardHeightGeometry() != nil
                if !(geometryKnown || keyboardHeightFallbackApplied) {
                    return
                }
                if !keyboardHeightFallbackApplied {
                    applyKeyboardHeightFallback(reason: "heightFallbackApplied")
                }
            }
        }
        guard !isKeyboardUIInstalled else { return }
        isKeyboardUIInstalled = true
        view.backgroundColor = .clear
        setupRootStack()
        UIView.performWithoutAnimation {
            reloadKeyboard()
            view.layoutIfNeeded()
        }
        if isKeyboardHeightManaged { view.alpha = 1 }
        Logger.shared.debug("installKeyboardUI: systemBounds=\(view.bounds)", category: .display)
        Logger.shared.requestFlush()
    }

    // MARK: - Key Callout (PB-019 PR-1)

    /// Resident single-instance callout lookup. The view holds at most one
    /// `KeyCalloutView`; the scan is a small constant-time subview walk with no
    /// allocation, safe for the press hot path.
    var keyCalloutView: KeyCalloutView? {
        view.subviews.first(where: { $0 is KeyCalloutView }) as? KeyCalloutView
    }

    /// Installs the callout once per keyboard UI build and force-hides it: a
    /// `reloadKeyboard` rebuild (mode/page/rotation) must never leave a stale
    /// bubble visible.
    func installKeyCallout() {
        keyCalloutView?.dismiss()
        guard !view.subviews.contains(where: { $0 is KeyCalloutView }) else { return }
        let callout = KeyCalloutView()
        callout.isHidden = true
        view.addSubview(callout)
    }

    func reloadKeyboardContent(with precomputedCandidates: [CandidateItem]? = nil) {
        candidateCellSizeCache.removeAll(keepingCapacity: true)
        clearAllRows()
        if isCandidateExpanded {
            let panel = makeExpandedCandidatePanel(with: precomputedCandidates)
            rootStack.addArrangedSubview(panel)
            candidateExpandedPanel = panel
        } else if isPinyinPathExpanded {
            if shouldReserveT9PinyinPathBar {
                let pathBar = makeT9PinyinPathBar()
                rootStack.addArrangedSubview(pathBar)
                rootStack.setCustomSpacing(0, after: pathBar)
            }
            candidateBar = makeCandidateBar()
            #if DEBUG && KEYBOARD_WAKE_OWNER_PROBE
                // Construction refreshes the old bar; bind the new bar before updating its probe.
                refreshWakeOwnerProbeControls()
            #endif
            installCandidateBarRow()
            let panel = makePinyinPathExpandedPanel()
            rootStack.addArrangedSubview(panel)
            pinyinPathExpandedPanel = panel
        } else {
            if shouldReserveT9PinyinPathBar {
                let pathBar = makeT9PinyinPathBar()
                rootStack.addArrangedSubview(pathBar)
                rootStack.setCustomSpacing(0, after: pathBar)
            }
            candidateBar = makeCandidateBar()
            #if DEBUG && KEYBOARD_WAKE_OWNER_PROBE
                // Construction refreshes the old bar; bind the new bar before updating its probe.
                refreshWakeOwnerProbeControls()
            #endif
            installCandidateBarRow()
            addKeyboardRows(for: controller.state)
        }
        updateSelectPinyinButtonAvailability()
        installPreferredKeyboardHeight()
    }

    func addKeyboardRows(for state: KeyboardState) {
        letterButtons.removeAll()
        #if T9_AUTO_ANCHOR_DEVICE_PREFLIGHT
            devicePreflightT9LetterGroupButtons.removeAll()
            devicePreflightPreparedGeometryDigest = nil
            devicePreflightDidRecordExecutionGeometry = false
        #endif
        candidateExpandedPanel = nil
        expandedPanelScrollView = nil
        if isStylePreview {
            let layout = KeyboardLayoutStyle.resolve(
                sharedDefaults?.string(forKey: KeyboardPreviewNotification.layoutKey))
            previewedLayoutStyle = layout
            if layout == .nineKey {
                for row in makeT9NineKeyChrome() { rootStack.addArrangedSubview(row) }
            } else {
                let top = makeLetterRow(["q", "w", "e", "r", "t", "y", "u", "i", "o", "p"])
                let middle = makeLetterRow(["a", "s", "d", "f", "g", "h", "j", "k", "l"], horizontalInset: 18)
                let third = makeLetterThirdRow()
                let bottom = makeBottomRow(pageSwitchTitle: pageSwitchTitle, includeDelete: false)
                KeyboardSurfaceComposer.installTwentySixLetterPage(
                    into: rootStack, top: top, middle: middle, third: third, bottom: bottom,
                    groupSpacing: keyboardGroupSpacing)
            }
            return
        }
        previewedLayoutStyle = nil
        switch state.currentPage {
        case .letters:
            let usesT9Chrome =
                state.inputMode == .chinese
                && cachedLayoutStyle == .nineKey
                && cachedT9ReadinessMatched
            if usesT9Chrome {
                // Single host: left 4-col pad + right delete/reinput/tall return.
                for view in makeT9NineKeyChrome() {
                    rootStack.addArrangedSubview(view)
                }
            } else {
                let top = makeLetterRow(["q", "w", "e", "r", "t", "y", "u", "i", "o", "p"])
                let middle = makeLetterRow(["a", "s", "d", "f", "g", "h", "j", "k", "l"], horizontalInset: 18)
                let thirdRow = makeLetterThirdRow()
                let bottom = makeBottomRow(pageSwitchTitle: pageSwitchTitle, includeDelete: false)
                KeyboardSurfaceComposer.installTwentySixLetterPage(
                    into: rootStack, top: top, middle: middle, third: thirdRow, bottom: bottom,
                    groupSpacing: keyboardGroupSpacing
                )
            }
        case .numbers:
            if (state.inputMode == .chinese && cachedLayoutStyle == .nineKey && cachedT9ReadinessMatched)
                || (cachedLayoutStyle == .twentySixKey && cachedTwentySixKeyNumberPadEnabled)
            {
                for view in makeT9NumbersChrome() {
                    rootStack.addArrangedSubview(view)
                }
                break
            }
            rootStack.addArrangedSubview(makeTextRow(["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"]))
            if state.inputMode == .chinese {
                rootStack.addArrangedSubview(makeTextRow(["-", "/", "：", "；", "（", "）", "¥", "@", "“", "”"]))
                let thirdRow = makeChineseNumbersThirdRow()
                rootStack.addArrangedSubview(thirdRow)
                rootStack.setCustomSpacing(keyboardGroupSpacing, after: thirdRow)
                rootStack.addArrangedSubview(makeSymbolicBottomRow(languageTitle: String(localized: "拼音")))
            } else {
                rootStack.addArrangedSubview(
                    makeTextRow(
                        ["-", "/", ":", ";", "(", ")", "$", "&", "@", "”"],
                        actionOverrides: [
                            "”": #selector(insertSmartDoubleQuote(_:))
                        ]))
                let thirdRow = makeEnglishNumbersThirdRow()
                rootStack.addArrangedSubview(thirdRow)
                rootStack.setCustomSpacing(keyboardGroupSpacing, after: thirdRow)
                rootStack.addArrangedSubview(makeSymbolicBottomRow(languageTitle: "English"))
            }
        case .symbols:
            if state.inputMode == .chinese {
                rootStack.addArrangedSubview(makeTextRow(["【", "】", "｛", "｝", "#", "%", "^", "*", "+", "="]))
                rootStack.addArrangedSubview(makeTextRow(["_", "—", "\\", "｜", "～", "《", "》", "$", "&", "·"]))
                let thirdRow = makeChineseSymbolsThirdRow()
                rootStack.addArrangedSubview(thirdRow)
                rootStack.setCustomSpacing(keyboardGroupSpacing, after: thirdRow)
                rootStack.addArrangedSubview(makeSymbolicBottomRow(languageTitle: String(localized: "拼音")))
            } else {
                rootStack.addArrangedSubview(makeTextRow(["[", "]", "{", "}", "#", "%", "^", "*", "+", "="]))
                rootStack.addArrangedSubview(makeTextRow(["_", "\\", "|", "~", "<", ">", "€", "£", "¥", "•"]))
                let thirdRow = makeEnglishSymbolsThirdRow()
                rootStack.addArrangedSubview(thirdRow)
                rootStack.setCustomSpacing(keyboardGroupSpacing, after: thirdRow)
                rootStack.addArrangedSubview(makeSymbolicBottomRow(languageTitle: "English"))
            }
        case .emoji:
            rootStack.addArrangedSubview(makeEmojiPage())
            rootStack.addArrangedSubview(makeBottomRow(pageSwitchTitle: pageSwitchTitle, includeDelete: true))
        }
    }

    func clearAllRows() {
        invalidateOrdinaryKeyRollover()
        candidateCellSizeCache.removeAll(keepingCapacity: true)
        (rootStack as? KeyboardInputHitAreaStackView)?.invalidateKeyTouchGeometry()
        // PERF-106-PHASE2-001 (item 2): recycle key buttons into the pool
        // before the row tree is torn down, so the next page/mode switch can
        // reuse them instead of allocating a fresh set.
        recycleKeyButtons(in: rootStack)
        for view in rootStack.arrangedSubviews {
            rootStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        expandedPanelScrollView = nil
        expandedCandidateCollectionView = nil
    }

    /// Collects every `KeyboardKeyButton` under `view` into the reuse pool.
    /// The pool is bounded so an unusually large layout cannot grow it without
    /// limit; the bound is well above the largest page this keyboard builds.
    ///
    /// PERF-106-PHASE2-001 code-r2 (B1, option b): buttons the controller keeps
    /// a stored reference to are NEVER pooled. Their references would otherwise
    /// outlive the row they were built for, so a later T9 state refresh
    /// (`updateSelectPinyinButtonAvailability`, the input-recovery presentation)
    /// could disable or dim a recycled button already sitting in a visible
    /// 26-key row. Dropping them with the row lets the weak references nil out
    /// and keeps the strong ones (next/shift/return) owned by their own row.
    func recycleKeyButtons(in view: UIView) {
        if let button = view as? KeyboardKeyButton {
            guard !isControllerOwnedKeyButton(button) else { return }
            if recycledKeyButtonPool.count < KeyboardViewController.keyButtonPoolLimit {
                recycledKeyButtonPool.append(button)
            }
            return
        }
        for subview in view.subviews {
            recycleKeyButtons(in: subview)
        }
    }

    /// True for key buttons the controller stores a reference to across row
    /// lifetimes. Such a button must not enter the reuse pool (B1).
    func isControllerOwnedKeyButton(_ button: KeyboardKeyButton) -> Bool {
        if button === nextKeyboardButton || button === shiftButton || button === returnButton {
            return true
        }
        if let selectPinyin = t9SelectPinyinButton, button === selectPinyin { return true }
        if let space = t9SpaceButton, button === space { return true }
        return false
    }

    func removeContentRows() {
        var foundBar = false
        for view in rootStack.arrangedSubviews {
            if view === candidateBar {
                foundBar = true
                continue
            }
            if foundBar {
                rootStack.removeArrangedSubview(view)
                view.removeFromSuperview()
            }
        }
    }

    func syncUI(with effects: KeyboardEffect) {
        // 不再在这里清失败行：出现后的同一次刷新会把刚显示的失败行抹掉。
        refreshPasteToolbar()
        defer { refreshPasteToolbar() }
        // Refresh last so normal presentation cannot re-enable recovery-blocked controls.
        defer { refreshT9InputRecoveryPresentation() }
        #if DEBUG
            let startTime = CACurrentMediaTime()
            defer { logKeyPerformance("syncUI \(effects)", startTime: startTime) }
        #endif
        updateReturnKeyAppearance()
        if effects.contains(.pageChanged) || effects.contains(.inputModeChanged)
            || effects.contains(.keyboardTypeChanged)
        {
            if effects.refreshesCandidatePresentation {
                resetCandidateSnapshotFromController()
            }
            if hasViewAppeared {
                reloadKeyboard()
            } else {
                UIView.performWithoutAnimation { reloadKeyboard() }
            }
            return
        }
        if effects.refreshesCandidatePresentation {
            if shouldPublishAtomicT9Presentation {
                // One Core snapshot feeds candidates + Path + panel for this revision.
                refreshT9PresentationFromCoreSnapshot()
            } else {
                refreshCandidateBar()
                refreshT9PinyinPathBar()
            }
            scheduleContextualTypoCorrectionRefresh()
            if isPinyinPathExpanded {
                let stillComposing = T9CompositionCommitPolicy.isActiveT9Composition(
                    usesT9InputSemantics: controller.usesT9InputSemantics,
                    rawInput: controller.state.lastRimeOutput?.rawInput
                )
                if !stillComposing {
                    dismissPinyinPathExpandedPanel(animated: false)
                } else if !shouldPublishAtomicT9Presentation {
                    refreshPinyinPathExpandedPanel()
                }
            }
        } else if effects.contains(.t9PinyinPathsChanged) {
            if shouldPublishAtomicT9Presentation {
                refreshT9PresentationFromCoreSnapshot()
            } else {
                refreshT9PinyinPathBar()
            }
        }
        if effects.contains(.shiftStateChanged) {
            refreshLetterButtons()
            updateShiftButtonAppearance()
        }
    }
}
