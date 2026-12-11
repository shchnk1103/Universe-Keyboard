import UIKit

/// Content-free UIKit tracking terminals used only by Debug diagnostics.
/// They describe pointer lifecycle, never the key label or document content.
public enum KeyboardKeyTrackingPhase: String {
    case began
    case endedInside
    case endedOutside
    case cancelled
}

/// Tracking lifecycle events forwarded from an ordinary character key button
/// to `KeyboardViewController`'s press-order rollover coordinator.
public enum OrdinaryKeyTrackingEvent {
    case began(ObjectIdentifier)
    case dragExit(ObjectIdentifier)
    case endedInside(ObjectIdentifier?)
    case endedOutside(ObjectIdentifier?)
    case cancelled(ObjectIdentifier?)
}

/// Unifies visible key face buttons and gap controls for long-press ownership
/// resolution and same-key multi-touch gating.
@MainActor
public protocol OrdinaryRolloverTouchControl: UIControl {
    var ordinaryRolloverSourceButton: KeyboardKeyButton? { get }
    var isTrackingOrdinaryRolloverTouch: Bool { get }
}

final public class KeyboardKeyButton: UIButton, OrdinaryRolloverTouchControl {
    /// UIControl still asks the target button whether a tracked touch is inside.
    /// The root hit-test stack assigns visual gaps to explicit per-key cells, and
    /// this slop keeps small finger drift valid through touch-up and long press.
    public var touchSlop: CGFloat = 4
    public var expandedTouchOutsets: UIEdgeInsets = .zero
    /// Same snapshot `touchFrame`, in this button's coordinates. Overlay on/off
    /// must not change this; `touchUpInside` reads it instead of a second box.
    public var localTouchBounds: CGRect?
    public var visualStyle: KeyVisualStyle = .character
    /// 最后一次应用到本键的键面描述。设置预览改字号时据此就地刷新，不重建按钮。
    public var appliedKeyFace: KeyboardKeyFace?
    /// Per r3 §3: only ordinary character keys (26-key letters, text-row insertKey
    /// keys, and nine-key 2–9) participate in press-order rollover; function keys stay false.
    public var isOrdinaryRolloverParticipant = false
    public var supportsOrdinaryLongPressVariants = false
    weak public var ordinaryRolloverGapControl: UIControl?
    weak public var ordinaryLongPressTarget: AnyObject?
    public var ordinaryLongPressAction: Selector?
    weak public var ordinaryLongPressDelegate: (any UIGestureRecognizerDelegate)?
    public var canBeginOrdinaryRolloverTouch: ((KeyboardKeyButton) -> Bool)?
    public var onOrdinaryRolloverTrackingEvent: ((KeyboardKeyButton, OrdinaryKeyTrackingEvent) -> Void)?
    private var activeRolloverTouchID: ObjectIdentifier?
    private var didEmitRolloverDragExit = false
    /// 同一次触摸里，符号页会先交标点再拆掉整页。这颗键会被回收成字母键，
    /// UIKit 随后仍会把松开送给它。标记必须活过 `prepareForReuse`，
    /// 否则松开的后半段会按新字母再交一次。`touchesEnded` 结束时才清掉。
    var isSuppressingTrackingTouchUpInsideInsert = false

    public var isTrackingOrdinaryRolloverTouch: Bool {
        activeRolloverTouchID != nil
    }

    /// PERF-106-PHASE2-001 (item 2): reset every piece of per-layout state so a
    /// pooled button can be handed to a different key on the next page/mode
    /// switch. Target-action pairs, gesture recognizers and the shuangpin
    /// sublegend are cleared here; the key factory then re-applies title,
    /// style, accessibility and actions exactly like a fresh button.
    public func prepareForReuse() {
        removeTarget(nil, action: nil, for: .touchUpInside)
        removeTarget(nil, action: nil, for: .touchDown)
        removeTarget(nil, action: nil, for: .touchUpOutside)
        removeTarget(nil, action: nil, for: .touchDragExit)
        removeTarget(nil, action: nil, for: .touchCancel)
        gestureRecognizers?.forEach { removeGestureRecognizer($0) }
        viewWithTag(KeyboardKeyFaceFactory.shuangpinSublegendTag)?.removeFromSuperview()
        // Drop self-owned constant size constraints (function keys carry
        // `width == 46/78` from the weighted-row builder). Leaving them active
        // would fight the equal-width row the button is recycled into.
        for constraint in constraints where constraint.isActive {
            guard constraint.secondItem == nil,
                constraint.firstItem === self,
                constraint.firstAttribute == .width || constraint.firstAttribute == .height
            else { continue }
            constraint.isActive = false
        }
        setTitle(nil, for: .normal)
        setAttributedTitle(nil, for: .normal)
        setImage(nil, for: .normal)
        setPreferredSymbolConfiguration(nil, forImageIn: .normal)
        accessibilityIdentifier = nil
        accessibilityLabel = nil
        accessibilityHint = nil
        accessibilityValue = nil
        appliedKeyFace = nil
        isOrdinaryRolloverParticipant = false
        supportsOrdinaryLongPressVariants = false
        ordinaryLongPressTarget = nil
        ordinaryLongPressAction = nil
        ordinaryLongPressDelegate = nil
        ordinaryRolloverGapControl = nil
        localTouchBounds = nil
        expandedTouchOutsets = .zero
        activeRolloverTouchID = nil
        didEmitRolloverDragExit = false
        // 故意不清除 isSuppressingTrackingTouchUpInsideInsert。
        // 回收就发生在这次 touchesEnded 的中途，清掉的话松开还会打出新字母。
        // Visual state the previous page may have left behind (menu overlays
        // dim or disable key rows; a shift press keeps a highlighted state).
        isEnabled = true
        isHidden = false
        isUserInteractionEnabled = true
        alpha = 1
        isHighlighted = false
        isSelected = false
        transform = .identity
    }

    public var ordinaryRolloverSourceButton: KeyboardKeyButton? {
        self
    }

    #if DEBUG
        /// Kept on the button so diagnostics see UIKit's real tracking terminals,
        /// including cancellations that do not result in a business key action.
        public var trackingEventHandler: ((KeyboardKeyButton, KeyboardKeyTrackingPhase) -> Void)?
    #endif

    /// Touch geometry follows layout, not the transient press-feedback scale.
    /// UIButton's center/bounds stay stable while its transform animates.
    public func touchLayoutFrame(in view: UIView) -> CGRect {
        guard let superview else { return .zero }
        return superview.convert(
            CGRect(
                x: center.x - bounds.width / 2, y: center.y - bounds.height / 2,
                width: bounds.width, height: bounds.height), to: view)
    }

    public func touchLayoutBounds(_ rect: CGRect, from view: UIView) -> CGRect {
        guard let superview else { return .zero }
        return superview.convert(rect, from: view).offsetBy(
            dx: bounds.minX - center.x + bounds.width / 2,
            dy: bounds.minY - center.y + bounds.height / 2)
    }

    override public func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard isEnabled, !isHidden, alpha > 0.01 else {
            return false
        }
        if let localTouchBounds {
            return localTouchBounds.contains(point)
        }
        let outsets = UIEdgeInsets(
            top: -max(touchSlop, expandedTouchOutsets.top),
            left: -max(touchSlop, expandedTouchOutsets.left),
            bottom: -max(touchSlop, expandedTouchOutsets.bottom),
            right: -max(touchSlop, expandedTouchOutsets.right)
        )
        return bounds.inset(by: outsets).contains(point)
    }

    override public func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        if isOrdinaryRolloverParticipant,
            activeRolloverTouchID != nil || !(canBeginOrdinaryRolloverTouch?(self) ?? true)
        {
            return false
        }
        let accepted = super.beginTracking(touch, with: event)
        if accepted, isOrdinaryRolloverParticipant {
            let touchID = ObjectIdentifier(touch)
            activeRolloverTouchID = touchID
            didEmitRolloverDragExit = false
            onOrdinaryRolloverTrackingEvent?(self, .began(touchID))
        }
        #if DEBUG
            if accepted {
                trackingEventHandler?(self, .began)
            }
        #endif
        return accepted
    }

    override public func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        let continued = super.continueTracking(touch, with: event)
        if isOrdinaryRolloverParticipant,
            let activeRolloverTouchID,
            ObjectIdentifier(touch) == activeRolloverTouchID,
            !didEmitRolloverDragExit,
            !point(inside: touch.location(in: self), with: event)
        {
            didEmitRolloverDragExit = true
            onOrdinaryRolloverTrackingEvent?(self, .dragExit(activeRolloverTouchID))
        }
        return continued
    }

    override public func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        if isOrdinaryRolloverParticipant {
            // UIControl dispatches `.touchUpInside` -> `sendAction` inside `touchesEnded`
            // *after* `endTracking` returns, so suppression must span `super.touchesEnded`.
            isSuppressingTrackingTouchUpInsideInsert = true
            defer { isSuppressingTrackingTouchUpInsideInsert = false }
            super.touchesEnded(touches, with: event)
            return
        }
        super.touchesEnded(touches, with: event)
    }

    override public func endTracking(_ touch: UITouch?, with event: UIEvent?) {
        let inside = touch.map { point(inside: $0.location(in: self), with: event) } ?? false
        #if DEBUG
            let phase: KeyboardKeyTrackingPhase = inside ? .endedInside : .endedOutside
            trackingEventHandler?(self, phase)
        #endif
        if isOrdinaryRolloverParticipant {
            let touchID = touch.map(ObjectIdentifier.init) ?? activeRolloverTouchID
            activeRolloverTouchID = nil
            didEmitRolloverDragExit = false
            onOrdinaryRolloverTrackingEvent?(
                self,
                inside ? .endedInside(touchID) : .endedOutside(touchID)
            )
            super.endTracking(touch, with: event)
            return
        }
        super.endTracking(touch, with: event)
    }

    override public func cancelTracking(with event: UIEvent?) {
        #if DEBUG
            trackingEventHandler?(self, .cancelled)
        #endif
        if isOrdinaryRolloverParticipant {
            let touchID = activeRolloverTouchID
            activeRolloverTouchID = nil
            didEmitRolloverDragExit = false
            onOrdinaryRolloverTrackingEvent?(self, .cancelled(touchID))
        }
        super.cancelTracking(with: event)
    }

    override public func sendAction(_ action: Selector, to target: Any?, for event: UIEvent?) {
        if isSuppressingTrackingTouchUpInsideInsert,
            NSStringFromSelector(action) == "insertKey:"
        {
            return
        }
        super.sendAction(action, to: target, for: event)
    }

}
