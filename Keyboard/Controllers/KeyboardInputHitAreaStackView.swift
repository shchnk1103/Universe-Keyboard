import KeyboardCore
import UIKit
import KeyboardPreviewUI

/// A persistent, invisible UIControl for the part of one touch cell that lies
/// outside the visible key. The real button remains responsible for rendering,
/// accessibility, targets and gestures on its face; this control only forwards
/// gap taps through that same button's existing target-action wiring.
private final class KeyboardTouchCellControl: UIControl, OrdinaryRolloverTouchControl {
    weak var sourceButton: KeyboardKeyButton?
    private var visualFrameInBounds = CGRect.zero
    private var activeTouchID: ObjectIdentifier?
    private var didLeaveTouchCell = false
    private var longPressRecognizer: UILongPressGestureRecognizer?

    /// PF-062 seam. Recorded on touch-down, never read by 010A behavior.
    var touchSequence: UInt64 = 0

    var ordinaryRolloverSourceButton: KeyboardKeyButton? {
        sourceButton
    }

    var isTrackingOrdinaryRolloverTouch: Bool {
        activeTouchID != nil
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        // Keyboard extensions have historically dropped touches on fully clear
        // gap surfaces. Match the candidate-bar precedent: this backing is
        // visually imperceptible but remains a stable UIKit event surface.
        backgroundColor = UIColor.systemGray.withAlphaComponent(0.001)
        isOpaque = false
        isAccessibilityElement = false
        // PF-060: a finger resting in a gap must not block touches on other keys.
        isExclusiveTouch = false
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(sourceButton: KeyboardKeyButton, visualFrameInCanvas: CGRect) {
        self.sourceButton = sourceButton
        sourceButton.ordinaryRolloverGapControl = self
        visualFrameInBounds = convert(visualFrameInCanvas, from: superview)
        configureLongPressIfNeeded(for: sourceButton)
    }

    func resetTrackingState() {
        activeTouchID = nil
        didLeaveTouchCell = false
    }

    private func configureLongPressIfNeeded(for sourceButton: KeyboardKeyButton) {
        if sourceButton.isOrdinaryRolloverParticipant,
            sourceButton.supportsOrdinaryLongPressVariants,
            let target = sourceButton.ordinaryLongPressTarget,
            let action = sourceButton.ordinaryLongPressAction
        {
            if let existing = longPressRecognizer {
                existing.delegate = sourceButton.ordinaryLongPressDelegate
            } else {
                let recognizer = UILongPressGestureRecognizer(target: target, action: action)
                recognizer.minimumPressDuration = 0.3
                recognizer.delegate = sourceButton.ordinaryLongPressDelegate
                addGestureRecognizer(recognizer)
                longPressRecognizer = recognizer
            }
        } else if let existing = longPressRecognizer {
            removeGestureRecognizer(existing)
            longPressRecognizer = nil
        }
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard let sourceButton,
            sourceButton.isEnabled,
            sourceButton.isUserInteractionEnabled,
            !sourceButton.isHidden,
            sourceButton.alpha > 0.01
        else {
            return false
        }

        // The visible face must keep its native UIButton path so long press,
        // cursor movement and other gestures remain unchanged.
        return bounds.contains(point) && !visualFrameInBounds.contains(point)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let canvas = superview as? KeyboardTouchRoutingCanvas {
            touchSequence = canvas.claimNextTouchSequence()
        }
        super.touchesBegan(touches, with: event)
    }

    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        guard activeTouchID == nil, let sourceButton else {
            return false
        }
        if sourceButton.isOrdinaryRolloverParticipant,
            !(sourceButton.canBeginOrdinaryRolloverTouch?(sourceButton) ?? true)
        {
            return false
        }
        guard super.beginTracking(touch, with: event) else {
            return false
        }
        let touchID = ObjectIdentifier(touch)
        activeTouchID = touchID
        didLeaveTouchCell = false
        sourceButton.sendActions(for: .touchDown)
        if sourceButton.isOrdinaryRolloverParticipant {
            sourceButton.onOrdinaryRolloverTrackingEvent?(sourceButton, .began(touchID))
        }
        #if DEBUG
            sourceButton.trackingEventHandler?(sourceButton, .began)
        #endif
        return true
    }

    override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        guard let sourceButton, activeTouchID == ObjectIdentifier(touch) else { return false }
        let remainsInside = bounds.contains(touch.location(in: self))
        if !remainsInside, !didLeaveTouchCell {
            didLeaveTouchCell = true
            sourceButton.sendActions(for: .touchDragExit)
            if sourceButton.isOrdinaryRolloverParticipant {
                sourceButton.onOrdinaryRolloverTrackingEvent?(
                    sourceButton, .dragExit(ObjectIdentifier(touch)))
            }
        }
        return super.continueTracking(touch, with: event)
    }

    override func endTracking(_ touch: UITouch?, with event: UIEvent?) {
        if let touch, let activeTouchID, ObjectIdentifier(touch) != activeTouchID {
            return
        }
        let previousTouchID = activeTouchID
        activeTouchID = nil
        if let sourceButton {
            let endedInside =
                !didLeaveTouchCell
                && touch.map { bounds.contains($0.location(in: self)) } == true
            if sourceButton.isOrdinaryRolloverParticipant {
                let touchID = touch.map(ObjectIdentifier.init) ?? previousTouchID
                sourceButton.onOrdinaryRolloverTrackingEvent?(
                    sourceButton,
                    endedInside ? .endedInside(touchID) : .endedOutside(touchID)
                )
            } else {
                sourceButton.sendActions(for: endedInside ? .touchUpInside : .touchUpOutside)
            }
            #if DEBUG
                sourceButton.trackingEventHandler?(
                    sourceButton,
                    endedInside ? .endedInside : .endedOutside
                )
            #endif
        }
        didLeaveTouchCell = false
        super.endTracking(touch, with: event)
    }

    override func cancelTracking(with event: UIEvent?) {
        let previousTouchID = activeTouchID
        activeTouchID = nil
        didLeaveTouchCell = false
        if let sourceButton {
            if sourceButton.isOrdinaryRolloverParticipant {
                sourceButton.onOrdinaryRolloverTrackingEvent?(
                    sourceButton, .cancelled(previousTouchID))
            } else {
                sourceButton.sendActions(for: .touchCancel)
            }
            #if DEBUG
                sourceButton.trackingEventHandler?(sourceButton, .cancelled)
            #endif
        }
        super.cancelTracking(with: event)
    }
}

/// Sibling of the visual stack that owns only gap interaction. Returning nil
/// over a visible key lets UIKit continue to the original UIButton underneath.
private final class KeyboardTouchRoutingCanvas: UIView {
    private var controls: [KeyboardTouchCellControl] = []
    private weak var geometryRoot: KeyboardInputHitAreaStackView?
    private var publishedRootBounds = CGRect.zero
    private var publishedFrame = CGRect.zero
    private var publishedVisuals: [(button: KeyboardKeyButton, frame: CGRect)] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        isAccessibilityElement = false
        // Touch `hitTest` returns nil over visible key faces so UIKit can
        // reach the UIButton underneath. Accessibility hit-testing uses
        // frames, not that override. Hiding AX elements on this full-frame
        // overlay occupies the key region and conceals sibling
        // `KeyboardKeyButton`s from the Simulator AX tree. Gap controls stay
        // non-elements; this canvas must not occupy AX space.
        accessibilityElementsHidden = false
    }

    override var accessibilityFrame: CGRect {
        get { .null }
        set { super.accessibilityFrame = .null }
    }

    override var accessibilityElements: [Any]? {
        get { [] }
        set { /* overlay never vends AX children; keys remain siblings underneath */  }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func render(
        root: KeyboardInputHitAreaStackView, items: [(button: KeyboardKeyButton, touch: CGRect, visual: CGRect)]
    ) {
        geometryRoot = root
        publishedRootBounds = root.bounds
        publishedFrame = frame
        // Use the same root-space conversion as the snapshot builder/check.
        // A canvas round trip would add a different floating-point path.
        publishedVisuals = items.map { ($0.button, $0.button.touchLayoutFrame(in: root)) }
        while controls.count < items.count {
            let control = KeyboardTouchCellControl()
            addSubview(control)
            controls.append(control)
        }
        while controls.count > items.count {
            let removed = controls.removeLast()
            removed.resetTrackingState()
            removed.removeFromSuperview()
        }

        for (control, item) in zip(controls, items) {
            control.frame = item.touch
            control.configure(
                sourceButton: item.button,
                visualFrameInCanvas: item.visual
            )
        }
    }

    fileprivate func claimNextTouchSequence() -> UInt64 {
        geometryRoot?.claimNextTouchSequence() ?? 0
    }

    func resetAllControlTrackingState() {
        for control in controls {
            control.resetTrackingState()
        }
    }

    private func matchesPublishedGeometry() -> Bool {
        // Zero-point tolerance, with no pixel quantization: even a subpixel
        // key move can change which side of a midline owns a touch.
        guard let geometryRoot else { return false }
        return geometryRoot.bounds == publishedRootBounds
            && frame == publishedFrame
            && geometryRoot.convert(geometryRoot.bounds, to: superview) == frame
            && publishedVisuals.allSatisfy { $0.button.touchLayoutFrame(in: geometryRoot) == $0.frame }
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard isUserInteractionEnabled, !isHidden, alpha > 0.01,
            let geometryRoot
        else { return nil }

        let routingPoint: CGPoint
        if matchesPublishedGeometry() {
            routingPoint = point
        } else {
            // Repair once from CURRENT geometry, without triggering layout in
            // the touch path. Returning nil here would leave inter-row gaps dead.
            // Publishing can move the canvas; retain the point in root space.
            let pointInRoot = geometryRoot.convert(point, from: self)
            guard geometryRoot.publishCurrentKeyTouchGeometry() else { return nil }
            routingPoint = convert(pointInRoot, from: geometryRoot)
        }
        for control in controls.reversed() {
            let localPoint = control.convert(routingPoint, from: self)
            if let hit = control.hitTest(localPoint, with: event) {
                return hit
            }
        }
        // Visible key faces keep their native UIButton path underneath.
        return nil
    }
}

/// Keeps the stack's required horizontal canvas constraints separate from the full-width header.
final class CandidateBarRowView: UIView {
    let header: UIView

    init(header: UIView) {
        self.header = header
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        header.translatesAutoresizingMaskIntoConstraints = false
        addSubview(header)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: topAnchor),
            header.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        header.point(inside: header.convert(point, from: self), with: event)
    }
}

/// Root stack for the key area.
///
/// Visual keys intentionally leave breathing room. Their touch cells do not:
/// neighboring gaps are divided at the midpoint so fast typing can use the
/// complete key region. Hit testing, UIControl tracking, and the Debug overlay
/// all consume the same immutable snapshot.
final class KeyboardInputHitAreaStackView: UIStackView {
    private var keyTouchSnapshot: [(button: KeyboardKeyButton, cell: KeyTouchCell)] = []
    private var snapshotPath = "flat"
    private var isPublishingGeometry = false
    private var snapshotBounds = CGRect.zero
    private weak var touchRoutingCanvas: KeyboardTouchRoutingCanvas?
    /// Last laid-out candidate header maxY. Reused when a hit arrives before
    /// the header frame is valid, so `completingLayout == false` never lays out.
    private var cachedExcludedHeaderMaxY: CGFloat?
    private var nextTouchSequence: UInt64 = 0

    #if DEBUG
        private var showsRealTouchRangeOverlay = false
        private var lastTouchProbeDigest = ""
    #endif

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = true
    }

    required init(coder: NSCoder) {
        super.init(coder: coder)
        isUserInteractionEnabled = true
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard isUserInteractionEnabled, !isHidden, alpha > 0.01 else { return false }
        if super.point(inside: point, with: event) { return true }
        // Only the full-width header escapes the stack's 7pt key margins.
        // Let its visible edge receive touches without widening any key touch cell.
        return arrangedSubviews.contains { child in
            guard let header = child as? CandidateBarRowView else { return false }
            return header.point(inside: header.convert(point, from: self), with: event)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        refreshKeyTouchGeometry()
    }

    /// UIKit may call the controller before the deeper nine-key stacks finish.
    /// Complete their pending layout explicitly, then publish all consumers in
    /// one synchronous transaction. No invalidation, scheduling or retry loop.
    func refreshKeyTouchGeometry() {
        publishKeyTouchGeometry(completingLayout: true)
    }

    /// A hit may arrive between a nested geometry change and the next layout
    /// callback. Publish current cells once; never run Auto Layout from hitTest.
    fileprivate func publishCurrentKeyTouchGeometry() -> Bool {
        publishKeyTouchGeometry(completingLayout: false)
    }

    fileprivate func claimNextTouchSequence() -> UInt64 {
        let issued = nextTouchSequence
        nextTouchSequence &+= 1
        return issued
    }

    /// Candidate header bottom in stack space, without Auto Layout.
    /// A zero frame is an unfinished layout pass: keep the previous snapshot.
    private func resolvedExcludedHeaderMaxY() -> CGFloat? {
        guard let header = arrangedSubviews.first(where: { $0 is CandidateBarRowView }),
            !header.isHidden
        else {
            return nil
        }
        if header.frame.height > 0, header.frame.maxY.isFinite {
            cachedExcludedHeaderMaxY = header.frame.maxY
            return header.frame.maxY
        }
        return cachedExcludedHeaderMaxY
    }

    private func currentKeyRegion() -> CGRect {
        KeyTouchCellLayout.keyRegion(
            containerBounds: bounds,
            excludedHeaderMaxY: resolvedExcludedHeaderMaxY()
        )
    }

    @discardableResult
    private func publishKeyTouchGeometry(completingLayout: Bool) -> Bool {
        guard !isPublishingGeometry else { return false }
        isPublishingGeometry = true
        defer { isPublishingGeometry = false }
        if completingLayout {
            for child in subviews { child.layoutIfNeeded() }
        }
        let keys = allKeyboardKeys()
        guard !keys.isEmpty else {
            invalidateKeyTouchGeometry()
            return false
        }

        let identified: [KeyTouchIdentifiedCell]
        if let host = firstNineKeyHost(in: self), !host.isHidden {
            guard let structured = makeNineKeyCells(host: host, keys: keys) else {
                rejectInvalidSnapshot(currentKeys: keys, path: "t9")
                return false
            }
            identified = structured
            snapshotPath = "t9"
        } else {
            let visuals = keys.enumerated().map { index, button in
                KeyTouchIdentifiedVisual(
                    id: index,
                    frame: button.touchLayoutFrame(in: self)
                )
            }
            guard visuals.allSatisfy({ isValidFrame($0.frame) }) else {
                rejectInvalidSnapshot(currentKeys: keys, path: "flat")
                return false
            }
            identified = KeyTouchCellLayout.makeIdentifiedCells(
                visuals: visuals,
                containerBounds: currentKeyRegion()
            )
            snapshotPath = "flat"
        }

        guard identified.count == keys.count,
            identified.allSatisfy({ isValidCell($0.cell) })
        else {
            rejectInvalidSnapshot(currentKeys: keys, path: snapshotPath)
            return false
        }

        let buttonsByID = Dictionary(
            uniqueKeysWithValues: keys.enumerated().map { ($0.offset, $0.element) }
        )
        let snapshot = identified.compactMap { item -> (KeyboardKeyButton, KeyTouchCell)? in
            guard let button = buttonsByID[item.id] else { return nil }
            return (button, item.cell)
        }
        guard snapshot.count == keys.count else {
            rejectInvalidSnapshot(currentKeys: keys, path: snapshotPath)
            return false
        }

        keyTouchSnapshot = snapshot
        snapshotBounds = bounds
        applySnapshotToButtons(currentKeys: keys)
        refreshTouchRoutingCanvas()
        #if DEBUG
            emitTouchProbeIfNeeded()
            refreshKeyTouchOverlays()
        #endif
        return true
    }

    /// Clears references before a keyboard page replaces its buttons.
    func invalidateKeyTouchGeometry() {
        for item in keyTouchSnapshot {
            item.button.expandedTouchOutsets = .zero
            item.button.localTouchBounds = nil
            item.button.ordinaryRolloverGapControl = nil
        }
        keyTouchSnapshot = []
        touchRoutingCanvas?.resetAllControlTrackingState()
        touchRoutingCanvas?.removeFromSuperview()
        #if DEBUG
            emitTouchProbeIfNeeded()
            refreshKeyTouchOverlays()
        #endif
    }

    private func makeNineKeyCells(
        host: T9NineKeyChromeHost,
        keys: [KeyboardKeyButton]
    ) -> [KeyTouchIdentifiedCell]? {
        guard !host.touchColumns.isEmpty else { return nil }
        let idByButton = Dictionary(
            uniqueKeysWithValues: keys.enumerated().map {
                (ObjectIdentifier($0.element), $0.offset)
            }
        )

        let columns = host.touchColumns.compactMap {
            column -> (bounds: CGRect, rows: [[KeyTouchIdentifiedVisual]])? in
            let columnBounds = column.container.convert(column.container.bounds, to: self)
            guard isValidFrame(columnBounds) else { return nil }

            let rows = column.rows.compactMap { row -> [KeyTouchIdentifiedVisual]? in
                let visuals = row.compactMap { button -> KeyTouchIdentifiedVisual? in
                    guard isHitEligible(button),
                        let id = idByButton[ObjectIdentifier(button)]
                    else {
                        return nil
                    }
                    let frame = button.touchLayoutFrame(in: self)
                    guard isValidFrame(frame) else { return nil }
                    return KeyTouchIdentifiedVisual(id: id, frame: frame)
                }
                return visuals.isEmpty ? nil : visuals
            }
            return rows.isEmpty ? nil : (bounds: columnBounds, rows: rows)
        }
        guard columns.count == host.touchColumns.count else { return nil }
        // Stretch each column to keyRegion vertically. X stays in the column,
        // so return cannot cross into the pad.
        let region = currentKeyRegion()
        let aligned = columns.map { column in
            (
                bounds: CGRect(
                    x: column.bounds.minX,
                    y: region.minY,
                    width: column.bounds.width,
                    height: max(0, region.maxY - region.minY)
                ),
                rows: column.rows
            )
        }
        return KeyTouchCellLayout.makeIdentifiedStructuredCells(columns: aligned)
    }

    /// A failed refresh may be a transient UIKit pass. Preserve a snapshot only
    /// when both its buttons and layout geometry are unchanged. A changed
    /// geometry must never retain an old gap exclusion region.
    private func rejectInvalidSnapshot(
        currentKeys: [KeyboardKeyButton],
        path: String
    ) {
        let currentIDs = Set(currentKeys.map(ObjectIdentifier.init))
        let snapshotIDs = Set(keyTouchSnapshot.map { ObjectIdentifier($0.button) })
        let geometryMatches =
            snapshotBounds == bounds
            && keyTouchSnapshot.allSatisfy {
                $0.button.touchLayoutFrame(in: self) == $0.cell.visualFrame
            }
        if currentIDs != snapshotIDs || !geometryMatches {
            invalidateKeyTouchGeometry()
        }
        #if DEBUG
            let line = "TOUCHPROBE path=\(path) rejected=1 k=\(keyTouchSnapshot.count)"
            DebugHitboxOverlayPresentation.publishProbeLine(line)
            Logger.shared.debug(line, category: .display)
        #endif
    }

    private func applySnapshotToButtons(currentKeys: [KeyboardKeyButton]) {
        var seen = Set<ObjectIdentifier>()
        for item in keyTouchSnapshot {
            seen.insert(ObjectIdentifier(item.button))
            let touchInButton = item.button.touchLayoutBounds(item.cell.touchFrame, from: self)
            let insets = KeyTouchCellLayout.insets(
                visualBounds: item.button.bounds,
                touchBounds: touchInButton
            )
            item.button.expandedTouchOutsets = UIEdgeInsets(
                top: insets.top,
                left: insets.left,
                bottom: insets.bottom,
                right: insets.right
            )
            item.button.localTouchBounds = touchInButton
        }
        for button in currentKeys where !seen.contains(ObjectIdentifier(button)) {
            button.expandedTouchOutsets = .zero
            button.localTouchBounds = nil
        }
    }

    /// Keeps the event-receiving surface independent from Debug paint. The
    /// canvas is recreated only with keyboard pages, never with overlay state.
    private func refreshTouchRoutingCanvas() {
        guard let surface = superview else { return }
        let canvas: KeyboardTouchRoutingCanvas
        if let touchRoutingCanvas {
            canvas = touchRoutingCanvas
        } else {
            canvas = KeyboardTouchRoutingCanvas()
            surface.insertSubview(canvas, aboveSubview: self)
            touchRoutingCanvas = canvas
        }

        canvas.frame = convert(bounds, to: surface)
        canvas.render(
            root: self,
            items: keyTouchSnapshot.map { item in
                (
                    button: item.button,
                    touch: canvas.convert(item.cell.touchFrame, from: self),
                    visual: canvas.convert(item.cell.visualFrame, from: self)
                )
            }
        )
    }

    private func firstNineKeyHost(in view: UIView) -> T9NineKeyChromeHost? {
        if let host = view as? T9NineKeyChromeHost {
            return host
        }
        for subview in view.subviews {
            if let host = firstNineKeyHost(in: subview) {
                return host
            }
        }
        return nil
    }

    private func allKeyboardKeys() -> [KeyboardKeyButton] {
        var result: [KeyboardKeyButton] = []
        collectKeyboardKeys(in: self, into: &result)
        return result
    }

    private func collectKeyboardKeys(
        in view: UIView,
        into result: inout [KeyboardKeyButton]
    ) {
        for subview in view.subviews {
            if let button = subview as? KeyboardKeyButton, isHitEligible(button) {
                result.append(button)
                continue
            }
            collectKeyboardKeys(in: subview, into: &result)
        }
    }

    private func isHitEligible(_ button: KeyboardKeyButton) -> Bool {
        button.isUserInteractionEnabled && !button.isHidden && button.alpha > 0.01
    }

    private func isValidFrame(_ frame: CGRect) -> Bool {
        !frame.isNull && !frame.isInfinite && frame.width > 0 && frame.height > 0
            && frame.minX.isFinite && frame.minY.isFinite
            && frame.maxX.isFinite && frame.maxY.isFinite
    }

    private func isValidCell(_ cell: KeyTouchCell) -> Bool {
        isValidFrame(cell.visualFrame) && isValidFrame(cell.touchFrame)
    }

    #if DEBUG
        func setShowsRealTouchRangeOverlay(_ shows: Bool) {
            showsRealTouchRangeOverlay = shows
            emitTouchProbeIfNeeded()
            refreshKeyTouchOverlays()
        }

        private func refreshKeyTouchOverlays() {
            guard let surface = superview else { return }
            if !showsRealTouchRangeOverlay {
                surface.viewWithTag(Self.touchRangeOverlayHostTag)?.removeFromSuperview()
                return
            }

            let canvas: DebugKeyTouchRangeOverlayCanvas
            if let existing = surface.viewWithTag(Self.touchRangeOverlayHostTag)
                as? DebugKeyTouchRangeOverlayCanvas
            {
                canvas = existing
            } else {
                canvas = DebugKeyTouchRangeOverlayCanvas()
                canvas.tag = Self.touchRangeOverlayHostTag
                surface.addSubview(canvas)
            }
            canvas.frame = convert(bounds, to: surface)
            canvas.render(
                items: keyTouchSnapshot.map { item in
                    (
                        touch: canvas.convert(item.cell.touchFrame, from: self),
                        visual: canvas.convert(item.cell.visualFrame, from: self)
                    )
                }
            )
            canvas.setProbeDigest(lastTouchProbeDigest)
            surface.bringSubviewToFront(canvas)
        }

        private func emitTouchProbeIfNeeded() {
            let cells = keyTouchSnapshot.map(\.cell)
            let faceSized = cells.filter { cell in
                abs(cell.touchFrame.width - cell.visualFrame.width) <= 6
                    && abs(cell.touchFrame.height - cell.visualFrame.height) <= 6
            }.count
            let maxVisualHeight = cells.map(\.visualFrame.height).max() ?? 0
            let maxTouchHeight = cells.map(\.touchFrame.height).max() ?? 0
            let digest =
                "TOUCHPROBE path=\(snapshotPath) ov=\(showsRealTouchRangeOverlay ? 1 : 0) "
                + "k=\(cells.count) face=\(faceSized) fill=\(cells.count - faceSized) "
                + "maxVH=\(Int(maxVisualHeight.rounded())) maxTH=\(Int(maxTouchHeight.rounded()))"
            guard digest != lastTouchProbeDigest else { return }
            lastTouchProbeDigest = digest
            DebugHitboxOverlayPresentation.publishProbeLine(digest)
            Logger.shared.debug(digest, category: .display)
        }

        private static let touchRangeOverlayHostTag = 8_260_014
    #endif
}
