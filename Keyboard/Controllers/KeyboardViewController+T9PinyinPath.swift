import KeyboardCore
import KeyboardPreviewUI
import UIKit

/// Archived adaptive behavior remains build-selectable, not a user setting.
enum T9PathRowReservation {
    case always
    case adaptive

    static let production: Self = .always
}

extension KeyboardViewController {
    /// 样式预览的版式：直接读预览通知里的 `layoutKey`。
    ///
    /// 不能复用 `previewedLayoutStyle`——那是 `addKeyboardRows` 渲染时写下的缓存，
    /// 而调用方（`reloadKeyboard` 装拼音栏）在渲染之前就要知道版式，缓存此刻还是上一轮的值。
    var stylePreviewLayoutStyle: KeyboardLayoutStyle? {
        guard isStylePreview else { return nil }
        return KeyboardLayoutStyle.resolve(
            sharedDefaults?.string(forKey: KeyboardPreviewNotification.layoutKey))
    }

    var shouldReserveT9PinyinPathBar: Bool {
        // 样式预览（human-verify #3）：只看预览版式，九键预览必须有专用拼音栏，
        // 26 键预览不得占用这一行。预览态没有真实 Core 会话，因此必须放在 controller 守卫之前。
        if isStylePreview { return stylePreviewLayoutStyle == .nineKey }
        // `preferredKeyboardHeight` is queried during bootstrap before Core is installed.
        // The pre-controller surface is always the fail-closed 26-key layout.
        guard let controller else { return false }
        return controller.state.inputMode == .chinese
            && controller.state.currentPage == .letters
            && cachedLayoutStyle == .nineKey
            && cachedT9ReadinessMatched
    }

    /// 样式预览没有真实合成，用与样例候选配套的示例音节填充专用拼音栏（human-verify #3）：
    /// 输入「ni hao」应出现在拼音栏里（首音节选中），候选栏只放候选词。
    var stylePreviewT9Paths: [T9PinyinPath] {
        [
            T9PinyinPath(
                displayText: "ni", replacementRawInput: "ni", compositionRevision: 1, focusSlotStart: 0,
                focusSlotEnd: 2),
            T9PinyinPath(
                displayText: "hao", replacementRawInput: "hao", compositionRevision: 1, focusSlotStart: 2,
                focusSlotEnd: 5),
        ]
    }

    /// Once expanded, only a confirmed new presentation can release the UI latch.
    /// Composition signals are used to expand, never to collapse within a cycle.
    func shouldShowT9PinyinPathBar(_ snapshot: T9CompositionPresentationSnapshot) -> Bool {
        guard shouldReserveT9PinyinPathBar else { return false }
        if hasExpandedT9PinyinRowInPresentation || shouldBlockT9RecoveryPresentation { return true }
        return !snapshot.paths.isEmpty
            || !snapshot.sourceDigits.isEmpty
            || !(snapshot.rimeRawInput ?? "").isEmpty
            || !snapshot.visiblePreedit.isEmpty
            || !snapshot.compositionPreedit.isEmpty
            || !snapshot.confirmedSyllables.isEmpty
            || !(snapshot.lockedLetterPrefix ?? "").isEmpty
            || snapshot.provisionalPathID != nil
            || snapshot.selectedPathID != nil
            || !controller.state.currentComposition.isEmpty
            || controller.state.partialCommit != nil
    }

    /// A completed disappearance is usable only with the existing hidden gate and
    /// a detached view. Host resign/activate, proxy changes and willAppear alone
    /// are ambiguous and must not clear an expanded row.
    func noteT9PinyinPresentationDidDisappear(hasWindow: Bool) {
        guard hostLifecycleRecoveryGate.phase == .hidden, !hasWindow else { return }
        hasEndedT9PinyinPresentation = true
    }

    func beginT9PinyinPresentationIfNeeded() {
        guard hasEndedT9PinyinPresentation, hostLifecycleRecoveryGate.phase == .appearing else { return }
        hasEndedT9PinyinPresentation = false
        hasExpandedT9PinyinRowInPresentation = false
        // Existing composition / Partial Commit / Recovery immediately wins over
        // compactness. Reused content receives the same request as a new row.
        refreshT9PinyinPathBarVisibility()
    }

    var presentedT9PinyinPathBarHeight: CGFloat {
        guard shouldReserveT9PinyinPathBar else { return 0 }
        if t9PathRowReservation == .always || isStylePreview { return t9PinyinPathBarHeight }
        guard let controller else { return 0 }
        return shouldShowT9PinyinPathBar(controller.t9CompositionPresentationSnapshot())
            ? t9PinyinPathBarHeight : 0
    }

    func refreshT9PinyinPathBarVisibility(_ snapshot: T9CompositionPresentationSnapshot? = nil) {
        guard let bar = t9PinyinPathBarView else { return }
        // 样式预览没有真实 Core 快照，走示例内容分支。
        if isStylePreview {
            refreshStylePreviewT9PinyinPathBar(bar)
            return
        }
        guard let controller else { return }
        let snapshot = snapshot ?? controller.t9CompositionPresentationSnapshot()
        UIView.performWithoutAnimation {
            let visible = shouldShowT9PinyinPathBar(snapshot)
            if visible { hasExpandedT9PinyinRowInPresentation = true }
            // Reservation and content are independent: blank idle chrome must
            // keep the same real row and budget as the first composition.
            let reserved = shouldReserveT9PinyinPathBar && (t9PathRowReservation == .always || visible)
            bar.setRowVisible(reserved)
            bar.setReservedContentVisible(
                t9PathRowReservation == .adaptive || !snapshot.paths.isEmpty,
                interactionAllowed: !shouldBlockT9RecoveryPresentation
            )
            installPreferredKeyboardHeight(pathHeight: reserved ? t9PinyinPathBarHeight : 0)
        }
    }

    /// 样式预览专用：九键预览保留并填充拼音栏，26 键预览不占行（human-verify #3）。
    func refreshStylePreviewT9PinyinPathBar(_ bar: T9PinyinPathBarView) {
        let reserved = shouldReserveT9PinyinPathBar
        UIView.performWithoutAnimation {
            bar.setRowVisible(reserved)
            bar.setReservedContentVisible(reserved, interactionAllowed: false)
            if reserved {
                let paths = stylePreviewT9Paths
                bar.setPaths(
                    paths,
                    selected: paths.first,
                    compositionRevision: 1,
                    idleHintText: nil,
                    sourceDigits: Self.stylePreviewT9SourceDigits
                )
            } else {
                bar.setPaths([], selected: nil, compositionRevision: 1)
            }
            installPreferredKeyboardHeight(pathHeight: reserved ? t9PinyinPathBarHeight : 0)
        }
    }

    /// 与「ni hao」对应的九键数字串，纯展示用。
    static let stylePreviewT9SourceDigits = "446426"

    func makeT9PinyinPathBar() -> UIView {
        #if DEBUG
            T9PathBarTraceInstaller.install()
        #endif
        let bar = KeyboardSurfaceComposer.makePathBar(
            height: t9PinyinPathBarHeight,
            target: self,
            selectAction: #selector(handleT9PinyinPathButton(_:))
        )
        t9PinyinPathBarView = bar
        refreshT9PinyinPathBar()
        return bar
    }

    /// True while nine-key T9 composition presentation must be atomic (ADR 0023).
    var shouldPublishAtomicT9Presentation: Bool {
        controller.usesT9InputSemantics
            && controller.state.inputMode == .chinese
            && controller.state.currentPage == .letters
            && cachedLayoutStyle == .nineKey
            && T9CompositionCommitPolicy.isActiveT9Composition(
                usesT9InputSemantics: true,
                rawInput: controller.state.lastRimeOutput?.rawInput
                    ?? controller.state.t9PinyinPathState.trackedRawInput
            )
    }

    /// Capture one Core snapshot and publish Path Bar + candidates together.
    func refreshT9PresentationFromCoreSnapshot() {
        #if DEBUG
            T9QA001DeviceTrace.shared.record(.refresh, owner: self, extra: ["entry": 2])
        #endif
        #if DEBUG || T9_AUTO_ANCHOR_DEVICE_PREFLIGHT
            if B107CandidateTrace.isArmed {
                let raw = controller.state.lastRimeOutput?.rawInput ?? "nil"
                let band = B107CandidateTrace.describeCandidates(
                    controller.state.lastRimeOutput?.candidates ?? [])
                B107CandidateTrace.log(
                    "SNAPSHOT_PUBLISH_ENTER",
                    "rev=\(controller.state.compositionRevision) raw=\(raw) bandBeforePublish=[\(band)]",
                    category: .engine)
            }
        #endif
        let snapshot = controller.t9CompositionPresentationSnapshot()
        applyT9PresentationSnapshot(snapshot)
    }

    func applyT9PresentationSnapshot(_ snapshot: T9CompositionPresentationSnapshot) {
        #if DEBUG
            T9QA001DeviceTrace.shared.model(snapshot, owner: self)
        #endif
        #if DEBUG || T9_AUTO_ANCHOR_DEVICE_PREFLIGHT
            // UI 最终发布的候选带（用户眼睛看到的那一条）。
            if B107CandidateTrace.isArmed {
                let band = B107CandidateTrace.describeCandidates(snapshot.candidates)
                B107CandidateTrace.log(
                    "UI_PUBLISH_BAND",
                    "rev=\(snapshot.revision) raw=\(snapshot.rimeRawInput ?? "nil") "
                        + "origin=\(String(describing: snapshot.candidateOrigin)) "
                        + "preedit=\(snapshot.visiblePreedit) band=[\(band)]",
                    category: .engine)
            }
        #endif
        defer { refreshT9PinyinPathBarVisibility(snapshot) }
        // Path bar
        if let bar = t9PinyinPathBarView {
            let selected = snapshot.paths.first { $0.id == snapshot.selectedPathID }
            let idleHint = t9IdlePathHintText(pathCount: snapshot.paths.count)
            #if DEBUG || T9_AUTO_ANCHOR_DEVICE_PREFLIGHT
                HotPathSegmentTiming.measure(.pathUI) {
                    bar.setPaths(
                        snapshot.paths,
                        selected: selected,
                        compositionRevision: snapshot.revision,
                        idleHintText: idleHint, sourceDigits: snapshot.sourceDigits
                    )
                }
            #else
                bar.setPaths(
                    snapshot.paths,
                    selected: selected,
                    compositionRevision: snapshot.revision,
                    idleHintText: idleHint, sourceDigits: snapshot.sourceDigits
                )
            #endif
        }
        t9SpaceButton?.setTitle(spaceButtonTitle, for: .normal)
        if let t9SpaceButton {
            configureKeyAccessibility(
                t9SpaceButton,
                title: spaceButtonTitle,
                action: #selector(insertSpace(_:))
            )
        }
        // Candidate bar from the same snapshot candidates/revision
        if candidateCollectionView != nil {
            #if DEBUG || T9_AUTO_ANCHOR_DEVICE_PREFLIGHT
                HotPathSegmentTiming.measure(.candidateUI) {
                    resetCandidateSnapshot(from: snapshot)
                    fillCandidateBar()
                    if candidateScrollView.contentOffset.x != 0 {
                        candidateScrollView.setContentOffset(.zero, animated: false)
                    }
                    if isCandidateExpanded {
                        refreshExpandedPanel()
                    }
                    if hasMoreCandidates {
                        scheduleCandidatePrefetch(mode: candidatePrefetchMode)
                    }
                }
            #else
                resetCandidateSnapshot(from: snapshot)
                fillCandidateBar()
                if candidateScrollView.contentOffset.x != 0 {
                    candidateScrollView.setContentOffset(.zero, animated: false)
                }
                if isCandidateExpanded {
                    refreshExpandedPanel()
                }
                if hasMoreCandidates {
                    scheduleCandidatePrefetch(mode: candidatePrefetchMode)
                }
            #endif
        }
        // Expanded path panel also binds the same revision paths
        if isPinyinPathExpanded {
            pinyinPathPanelGeneration = snapshot.revision
            pinyinPathPanelProvenanceRevision = controller.state.t9PinyinPathState.provenanceRevision
            accumulatedPinyinPaths = snapshot.paths
            pinyinPathNextGlobalIndex = snapshot.paths.count
            pinyinPathHasMore = false
            pinyinPathCollectionView?.reloadData()
        }
        updateSelectPinyinButtonAvailability()
    }

    func refreshT9PinyinPathBar() {
        #if DEBUG
            T9QA001DeviceTrace.shared.record(.refresh, owner: self, extra: ["entry": 1])
        #endif
        // 样式预览没有真实合成，直接铺示例音节并同步行可见性。
        if isStylePreview {
            refreshT9PinyinPathBarVisibility()
            return
        }
        // Prefer full atomic publish when T9 composition is active.
        if shouldPublishAtomicT9Presentation {
            refreshT9PresentationFromCoreSnapshot()
            return
        }
        guard let bar = t9PinyinPathBarView else { return }
        let snapshot = controller.t9CompositionPresentationSnapshot()
        #if DEBUG
            T9QA001DeviceTrace.shared.model(snapshot, owner: self)
        #endif
        defer { refreshT9PinyinPathBarVisibility(snapshot) }
        let selected = snapshot.paths.first { $0.id == snapshot.selectedPathID }
        bar.setPaths(
            snapshot.paths,
            selected: selected,
            compositionRevision: snapshot.revision,
            idleHintText: t9IdlePathHintText(pathCount: snapshot.paths.count), sourceDigits: snapshot.sourceDigits
        )
        t9SpaceButton?.setTitle(spaceButtonTitle, for: .normal)
        if let t9SpaceButton {
            configureKeyAccessibility(
                t9SpaceButton,
                title: spaceButtonTitle,
                action: #selector(insertSpace(_:))
            )
        }
        updateSelectPinyinButtonAvailability()
    }

    /// Idle Path-bar education copy, or `nil` when composition/Path is active.
    /// Hides on first digit because active T9 raw fails the policy gate.
    func t9IdlePathHintText(pathCount: Int) -> String? {
        let pathState = controller.state.t9PinyinPathState
        let rawInput = controller.state.lastRimeOutput?.rawInput ?? pathState.trackedRawInput
        let show = T9IdlePathHintPolicy.shouldShow(
            isNineKeyChineseLettersSurface: shouldReserveT9PinyinPathBar,
            usesT9InputSemantics: controller.usesT9InputSemantics,
            rawInput: rawInput,
            segmentSourceDigits: pathState.segmentSourceDigits,
            pathCount: pathCount
        )
        return show ? T9IdlePathHintPolicy.displayText : nil
    }

    func updateSelectPinyinButtonAvailability() {
        let state = controller.state.t9PinyinPathState
        let enabled = !shouldBlockT9RecoveryPresentation && !state.compactPaths.isEmpty
        t9SelectPinyinButton?.isEnabled = enabled
        t9SelectPinyinButton?.alpha = enabled ? 1 : 0.45
        t9SelectPinyinButton?.accessibilityLabel = NSLocalizedString("选拼音", comment: "Keyboard UI copy")

        if let selectedPath = state.selectedPath {
            t9SelectPinyinButton?.accessibilityValue = selectedPath.displayText
            t9SelectPinyinButton?.accessibilityHint = NSLocalizedString("选择下一个拼音", comment: "Keyboard UI copy")
        } else {
            t9SelectPinyinButton?.accessibilityValue = nil
            t9SelectPinyinButton?.accessibilityHint =
                enabled
                ? NSLocalizedString("选择第一个拼音", comment: "Keyboard UI copy")
                : NSLocalizedString("请先输入九键拼音", comment: "Keyboard UI copy")
        }
        if enabled {
            t9SelectPinyinButton?.accessibilityTraits = .button
        } else {
            t9SelectPinyinButton?.accessibilityTraits = [.button, .notEnabled]
        }
    }

    @objc func handleT9PinyinPathButton(_ sender: UIButton) {
        guard !isKeyboardHeightAdjusting else { return }
        emitKeyPressFeedbackIfNeeded(for: sender)
        guard let pathButton = sender as? T9PinyinPathButton,
            let path = pathButton.path
        else {
            return
        }
        // Fail closed: Core must have issued this path for the current revision.
        let pathState = controller.state.t9PinyinPathState
        let authorized =
            pathState.issuedPathIDs.contains(path.id)
            || pathState.issuedReplacementKeys.contains(path.replacementRawInput)
            || pathState.compactPaths.contains {
                $0.displayText == path.displayText
                    && $0.replacementRawInput == path.replacementRawInput
            }
        guard authorized else { return }
        if path.compositionRevision != 0,
            path.compositionRevision != controller.state.compositionRevision
        {
            return
        }

        let effects = controller.handle(.selectT9PinyinPath(path))
        #if DEBUG || T9_AUTO_ANCHOR_DEVICE_PREFLIGHT
            B107CandidateTrace.log(
                "PRESELECT_TAP",
                "pathKind=\(path.kind) label=\(path.displayText) replacement=\(path.replacementRawInput) revision=\(path.compositionRevision)",
                category: .engine)
        #endif
        syncUI(with: effects.union(.t9PinyinPathsChanged))
    }

    @objc func t9SelectPinyin(_ sender: UIButton) {
        guard !isKeyboardHeightAdjusting else { return }
        emitKeyPressFeedbackIfNeeded(for: sender)
        guard !controller.state.t9PinyinPathState.compactPaths.isEmpty else {
            updateSelectPinyinButtonAvailability()
            return
        }

        let effects = controller.handle(.cycleT9PinyinPath)
        #if DEBUG || T9_AUTO_ANCHOR_DEVICE_PREFLIGHT
            B107CandidateTrace.log(
                "PRESELECT_CYCLE",
                "selected=\(controller.state.t9PinyinPathState.selectedPath?.displayText ?? "nil")",
                category: .engine)
        #endif
        syncUI(with: effects.union(.t9PinyinPathsChanged))
    }

    func presentPinyinPathExpandedPanel() {
        isPinyinPathExpanded = true
        // Bind the panel to the same Core composition revision as marked text,
        // candidates and compact paths.
        let pathState = controller.state.t9PinyinPathState
        pinyinPathPanelGeneration = pathState.compositionRevision
        pinyinPathPanelProvenanceRevision = pathState.provenanceRevision
        let window = controller.t9PinyinPathWindow(
            from: 0,
            limit: T9PinyinPathExtractor.panelWindowLimit
        )
        accumulatedPinyinPaths = window.paths
        pinyinPathNextGlobalIndex = window.nextGlobalIndex
        pinyinPathHasMore = window.hasMoreCandidates

        let panel = makePinyinPathExpandedPanel()
        rootStack.arrangedSubviews
            .filter { $0 !== candidateBar?.superview && $0 !== t9PinyinPathBarView }
            .forEach { $0.removeFromSuperview() }
        rootStack.addArrangedSubview(panel)
        pinyinPathExpandedPanel = panel
        updateSelectPinyinButtonAvailability()
        view.layoutIfNeeded()
    }

    func dismissPinyinPathExpandedPanel(animated: Bool) {
        guard isPinyinPathExpanded || pinyinPathExpandedPanel != nil else { return }
        isPinyinPathExpanded = false
        pinyinPathExpandedPanel?.removeFromSuperview()
        pinyinPathExpandedPanel = nil
        pinyinPathCollectionView = nil
        accumulatedPinyinPaths = []
        pinyinPathHasMore = false
        if hasViewAppeared {
            reloadKeyboardContent()
            refreshCandidateBar()
            refreshT9PinyinPathBar()
        }
    }

    func makePinyinPathExpandedPanel() -> UIView {
        let container = UIView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.backgroundColor = .secondarySystemBackground

        let layout = UICollectionViewFlowLayout()
        layout.scrollDirection = .vertical
        layout.minimumInteritemSpacing = 8
        layout.minimumLineSpacing = 8
        layout.sectionInset = UIEdgeInsets(top: 12, left: 12, bottom: 12, right: 56)

        let collection = UICollectionView(frame: .zero, collectionViewLayout: layout)
        collection.translatesAutoresizingMaskIntoConstraints = false
        collection.backgroundColor = .clear
        collection.dataSource = self
        collection.delegate = self
        collection.register(T9PinyinPathCell.self, forCellWithReuseIdentifier: T9PinyinPathCell.reuseID)
        collection.accessibilityIdentifier = "t9PinyinPathExpandedPanel"
        pinyinPathCollectionView = collection

        let close = UIButton(type: .system)
        close.translatesAutoresizingMaskIntoConstraints = false
        close.setImage(UIImage(systemName: "chevron.down"), for: .normal)
        close.accessibilityLabel = NSLocalizedString("关闭拼音路径", comment: "Keyboard UI copy")
        close.addTarget(self, action: #selector(closePinyinPathPanel(_:)), for: .touchUpInside)

        container.addSubview(collection)
        container.addSubview(close)
        NSLayoutConstraint.activate([
            preferredRowHeightConstraint(
                for: container, rows: 4, extraHeight: keySpacing * 3, minimum: true
            ),
            collection.topAnchor.constraint(equalTo: container.topAnchor),
            collection.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            collection.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            collection.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            close.topAnchor.constraint(equalTo: container.topAnchor, constant: 4),
            close.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -8),
            close.widthAnchor.constraint(equalToConstant: 44),
            close.heightAnchor.constraint(equalToConstant: 44),
        ])
        return container
    }

    @objc private func closePinyinPathPanel(_ sender: UIButton) {
        emitKeyPressFeedbackIfNeeded(for: sender)
        dismissPinyinPathExpandedPanel(animated: true)
    }

    func refreshPinyinPathExpandedPanel() {
        guard isPinyinPathExpanded else { return }
        let pathState = controller.state.t9PinyinPathState
        let compositionRevision = pathState.compositionRevision
        let provenanceRevision = pathState.provenanceRevision
        if compositionRevision != pinyinPathPanelGeneration
            || provenanceRevision != pinyinPathPanelProvenanceRevision
        {
            // Either the composition or its live RIME provenance changed.
            pinyinPathPanelGeneration = compositionRevision
            pinyinPathPanelProvenanceRevision = provenanceRevision
            let window = controller.t9PinyinPathWindow(
                from: 0,
                limit: T9PinyinPathExtractor.panelWindowLimit
            )
            accumulatedPinyinPaths = window.paths
            pinyinPathNextGlobalIndex = window.nextGlobalIndex
            pinyinPathHasMore = window.hasMoreCandidates
        }
        pinyinPathCollectionView?.reloadData()
    }

    /// Composition-revision-guarded lazy paging for the full path panel.
    func loadMorePinyinPathsIfNeeded() {
        guard isPinyinPathExpanded, pinyinPathHasMore else { return }
        let pathState = controller.state.t9PinyinPathState
        let compositionRevision = pathState.compositionRevision
        let provenanceRevision = pathState.provenanceRevision
        guard compositionRevision == pinyinPathPanelGeneration,
            provenanceRevision == pinyinPathPanelProvenanceRevision
        else {
            refreshPinyinPathExpandedPanel()
            return
        }
        let startIndex = pinyinPathNextGlobalIndex
        let window = controller.t9PinyinPathWindow(
            from: startIndex,
            limit: T9PinyinPathExtractor.panelWindowLimit
        )
        guard window.compositionRevision == compositionRevision,
            window.provenanceRevision == provenanceRevision
        else {
            refreshPinyinPathExpandedPanel()
            return
        }

        var seen = Set(accumulatedPinyinPaths.map(\.replacementRawInput))
        var appended: [T9PinyinPath] = []
        for path in window.paths where seen.insert(path.replacementRawInput).inserted {
            appended.append(path)
        }

        let indexAdvanced = window.nextGlobalIndex > startIndex
        if !indexAdvanced, appended.isEmpty {
            // Empty window without progress — stop paging.
            pinyinPathHasMore = false
            return
        }

        accumulatedPinyinPaths.append(contentsOf: appended)
        pinyinPathNextGlobalIndex = window.nextGlobalIndex
        pinyinPathHasMore = window.hasMoreCandidates
        if !appended.isEmpty {
            pinyinPathCollectionView?.reloadData()
        } else if !window.hasMoreCandidates {
            pinyinPathHasMore = false
        }
    }
}

// MARK: - Cell

final class T9PinyinPathCell: UICollectionViewCell {
    static let reuseID = "T9PinyinPathCell"
    private let label = UILabel()
    private(set) var path: T9PinyinPath?

    override init(frame: CGRect) {
        super.init(frame: frame)
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = .systemFont(ofSize: 17, weight: .regular)
        label.textColor = .label
        label.textAlignment = .center
        contentView.addSubview(label)
        contentView.backgroundColor = .clear
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 8),
            label.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -8),
            label.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 6),
            label.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -6),
            contentView.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            contentView.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(path: T9PinyinPath) {
        self.path = path
        label.text = path.displayText
        accessibilityLabel = String(localized: "拼音 \(path.displayText)")
        accessibilityTraits = .button
    }
}
