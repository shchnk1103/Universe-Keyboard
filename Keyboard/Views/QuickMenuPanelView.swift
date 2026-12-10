import KeyboardCore
import KeyboardPreviewUI
import UIKit

// MARK: - Quick menu presentation model (PB-016 PR-2)
//
// Pure view + row model + frozen state semantics (r3 §3.2/§4.1/§4.2/§5.1).
// No controller or business state lives here; `KeyboardViewController+QuickMenu.swift`
// owns the mutable machine and wiring.

/// The four-state quick-menu presentation machine (r3 §3.2/§4.2).
/// `nonisolated`: pure value semantics, usable from any isolation domain
/// (the controller wiring, the panel, and unit tests alike).
nonisolated enum QuickMenuPresentationState: Equatable {
    case idle
    case menuOpening
    case closing
    case layoutSwitching

    /// A panel (or its teardown) is currently up over the covered keys.
    var isPanelPresented: Bool {
        switch self {
        case .idle, .layoutSwitching: return false
        case .menuOpening, .closing: return true
        }
    }

    /// `forceDismissQuickMenu` behavior table (r3 §4.2). `.idle` with a
    /// completed teardown is the ONLY no-op; opening/closing force a
    /// synchronous teardown; `layoutSwitching` only tears the panel down and
    /// the in-flight layout transaction releases through §3.2 paths #4–#6.
    var forceDismissOutcome: QuickMenuForceDismissOutcome {
        switch self {
        case .idle: return .none
        case .menuOpening, .closing, .layoutSwitching: return .teardownPanel
        }
    }
}

nonisolated enum QuickMenuForceDismissOutcome: Equatable {
    case none
    case teardownPanel
}

/// Pure entry-visibility recompute (r3 §4.1): reads the quick-menu state plus
/// the mutually exclusive chrome states. The number-pad shortcut strip's
/// early-return branch is covered because the single hook runs before it.
///
/// PB-016-UK-ENTRY-IDLE-AND-LOGO-FIX-001: the entry is visible only while the
/// candidate bar is fully idle — any active preedit/composition or non-empty
/// presented candidates suppress it. Idle restore is automatic because the
/// single hook re-runs on every candidate fill (`refreshPasteToolbar` defer).
nonisolated enum QuickMenuEntryVisibility {
    static func isVisible(
        quickMenuState: QuickMenuPresentationState,
        isCandidateExpanded: Bool,
        isPinyinPathExpanded: Bool,
        isNumberPadShortcutStripActive: Bool,
        isRecoveryBlocked: Bool,
        hasActiveComposition: Bool,
        hasPresentedCandidates: Bool
    ) -> Bool {
        guard !isCandidateExpanded, !isPinyinPathExpanded, !isNumberPadShortcutStripActive,
            !isRecoveryBlocked, !hasActiveComposition, !hasPresentedCandidates
        else { return false }
        // While the menu is open the entry stays visible: tapping it again is
        // dismiss path #1. During closing/layoutSwitching the entry is down.
        switch quickMenuState {
        case .idle, .menuOpening: return true
        case .closing, .layoutSwitching: return false
        }
    }
}

/// The frozen minimal set: exactly four rows (design r1 §3.2).
nonisolated enum QuickMenuRow: CaseIterable, Equatable, Sendable {
    case layoutToggle
    case simplification
    case keyClick
    case haptic

    var title: String {
        switch self {
        case .layoutToggle: return NSLocalizedString("切换布局", comment: "Keyboard extension UI copy")
        case .simplification: return NSLocalizedString("简繁切换", comment: "Keyboard extension UI copy")
        case .keyClick: return NSLocalizedString("按键音", comment: "Keyboard extension UI copy")
        // REL-105-D3 copy fix: user-facing 触感反馈 → 按键震动 (identifier `.haptic` stays).
        case .haptic: return NSLocalizedString("按键震动", comment: "Keyboard extension UI copy")
        }
    }

    var accessibilityIdentifierValue: String {
        switch self {
        case .layoutToggle: return "quickMenu.row.layoutToggle"
        case .simplification: return "quickMenu.row.simplification"
        case .keyClick: return "quickMenu.row.keyClick"
        case .haptic: return "quickMenu.row.haptic"
        }
    }

    /// Preferred SF Symbol. The tile resolves a fallback at runtime when the
    /// name is missing from the symbol catalog.
    var symbolName: String {
        switch self {
        case .layoutToggle: return "keyboard"
        case .simplification: return "character.book.closed"
        case .keyClick: return "speaker.wave.2"
        case .haptic: return "hand.tap"
        }
    }
}

/// One menu row's display state. `isEnabled == false` renders the row
/// untappable and unread as a value (capability-gated rows fail closed).
/// Disabled rows drop any supplied value so a caller cannot fabricate state.
nonisolated struct QuickMenuRowModel: Equatable, Sendable {
    let row: QuickMenuRow
    let title: String
    let valueText: String?
    let isEnabled: Bool
    let symbolName: String
    let isSelected: Bool
    let accessibilityHint: String?

    init(
        row: QuickMenuRow,
        title: String,
        valueText: String?,
        isEnabled: Bool,
        symbolName: String? = nil,
        isSelected: Bool = false,
        accessibilityHint: String? = nil
    ) {
        self.row = row
        self.title = title
        self.valueText = isEnabled ? valueText : nil
        self.isEnabled = isEnabled
        self.symbolName = symbolName ?? row.symbolName
        self.isSelected = isEnabled && isSelected
        self.accessibilityHint = isEnabled ? accessibilityHint : nil
    }
}

/// T/S capability resolution. Upstream rime_ice owns `traditionalization`
/// (true = 繁). Builtin luna's simplifier listens to `zh_hans` (true = 简);
/// a free `simplification` option does not change its OpenCC filter.
/// Everything else (incl. ambiguous schemas) resolves to `nil` → row disabled.
nonisolated struct QuickMenuSimplificationCapability: Equatable, Sendable {
    let optionName: String
    /// `true` when the engine option value `true` means traditional output.
    let engineValueMeansTraditional: Bool

    static func resolve(schemaID: String) -> QuickMenuSimplificationCapability? {
        switch RimeSchemeCapabilityMatrix.normalizeRegisteredSchemaID(schemaID) {
        case "rime_ice":
            return QuickMenuSimplificationCapability(
                optionName: "traditionalization", engineValueMeansTraditional: true)
        case "luna_pinyin":
            return QuickMenuSimplificationCapability(optionName: "zh_hans", engineValueMeansTraditional: false)
        default:
            return nil
        }
    }

    /// Session options that must move together for this engine value of
    /// `optionName`. The primary name is always included. Companions cover the
    /// other schema shape (minimal-template `simplification`, or luna's
    /// OpenCC group) without inventing a user-facing setting.
    func liveOptionAssignments(engineValue: Bool) -> [(name: String, value: Bool)] {
        let traditional = engineValueMeansTraditional(engineValue)
        let simplified = !traditional
        switch optionName {
        case "traditionalization":
            return [
                ("traditionalization", traditional),
                ("simplification", simplified),
            ]
        case "zh_hans":
            return [
                ("zh_hans", simplified),
                ("zh_hant", traditional),
                ("zh_hant_hk", false),
                ("zh_hant_tw", false),
                ("simplification", simplified),
            ]
        default:
            return [(optionName, engineValue)]
        }
    }

    /// Maps an engine option value onto the user-facing 繁/简 axis.
    func engineValueMeansTraditional(_ engineValue: Bool) -> Bool {
        engineValueMeansTraditional ? engineValue : !engineValue
    }
}

/// Three-state T/S rollback policy (r3 §5.1): `confirmed(value)` commits and
/// may write the preference back; a real `false` value is the legitimate
/// simplified result (case 2), not a failure; `sessionInvalid`/`bridgeError`
/// roll the row back and never write the preference.
nonisolated enum QuickMenuSimplificationResolution: Equatable, Sendable {
    case confirmed(engineValue: Bool)
    case rolledBack(previousEngineValue: Bool)

    var shouldWritePreferenceBack: Bool {
        if case .confirmed = self { return true }
        return false
    }

    var shouldRollBackRowValue: Bool {
        if case .rolledBack = self { return true }
        return false
    }

    /// REL-105-D3: a confirmed switch (either engine value — a real `false`
    /// is the legitimate simplified result) closes the quick menu; a rollback
    /// keeps it open so the user sees the error state (row value + announcement).
    var shouldAutoDismissMenu: Bool {
        if case .confirmed = self { return true }
        return false
    }

    static func resolve(
        outcome: RimeOptionResult,
        previousEngineValue: Bool
    ) -> QuickMenuSimplificationResolution {
        switch outcome {
        case .confirmed(let value):
            return .confirmed(engineValue: value)
        case .sessionInvalid, .bridgeError:
            return .rolledBack(previousEngineValue: previousEngineValue)
        }
    }
}

/// REL-105-D3: outcome classification for the local App Group toggle rows
/// (按键音 / 按键震动). `applied` means the preference write actually landed;
/// `failedOrNoOp` covers a missing shared container (nil `UserDefaults`) — the
/// menu stays open so the user sees that the switch did not take effect.
nonisolated enum QuickMenuToggleOutcome: Equatable, Sendable {
    case applied
    case failedOrNoOp

    var shouldAutoDismissMenu: Bool {
        if case .applied = self { return true }
        return false
    }
}

/// Confirmed local App Group toggles. `.unavailable` is fail-closed: no value
/// is invented when the shared container cannot persist the change.
nonisolated enum QuickMenuLocalToggleState: Equatable, Sendable {
    case unavailable
    case confirmed(isOn: Bool)
}

/// Confirmed traditional/simplified state. Unknown schemas and unknown engine
/// values stay `.unavailable` so the tile cannot show a fabricated 简/繁 value.
nonisolated enum QuickMenuSimplificationDisplayState: Equatable, Sendable {
    case unavailable
    case confirmed(isTraditional: Bool)
}

/// Pure row snapshot for the 2×4 quick menu. The controller supplies confirmed
/// state; this builder only formats it.
nonisolated enum QuickMenuRowModelBuilder {
    static func models(
        layoutStyle: KeyboardLayoutStyle,
        canPersistLayoutChange: Bool,
        simplification: QuickMenuSimplificationDisplayState,
        keyClick: QuickMenuLocalToggleState,
        haptic: QuickMenuLocalToggleState
    ) -> [QuickMenuRowModel] {
        [
            layoutModel(style: layoutStyle, canPersist: canPersistLayoutChange),
            simplificationModel(simplification),
            toggleModel(
                row: .keyClick, state: keyClick,
                onHint: NSLocalizedString("关闭按键音", comment: "Keyboard extension UI copy"),
                offHint: NSLocalizedString("打开按键音", comment: "Keyboard extension UI copy")),
            toggleModel(
                row: .haptic, state: haptic, onHint: NSLocalizedString("关闭按键震动", comment: "Keyboard extension UI copy"),
                offHint: NSLocalizedString("打开按键震动", comment: "Keyboard extension UI copy")),
        ]
    }

    private static func layoutModel(style: KeyboardLayoutStyle, canPersist: Bool) -> QuickMenuRowModel {
        guard canPersist else {
            return QuickMenuRowModel(
                row: .layoutToggle, title: QuickMenuRow.layoutToggle.title, valueText: nil, isEnabled: false)
        }
        switch style {
        case .nineKey:
            return QuickMenuRowModel(
                row: .layoutToggle, title: QuickMenuRow.layoutToggle.title,
                valueText: NSLocalizedString("九宫格", comment: "Keyboard extension UI copy"),
                isEnabled: true, isSelected: true,
                accessibilityHint: NSLocalizedString("切换到全键盘", comment: "Keyboard extension UI copy"))
        case .twentySixKey:
            return QuickMenuRowModel(
                row: .layoutToggle, title: QuickMenuRow.layoutToggle.title,
                valueText: NSLocalizedString("全键盘", comment: "Keyboard extension UI copy"),
                isEnabled: true, isSelected: true,
                accessibilityHint: NSLocalizedString("切换到九宫格", comment: "Keyboard extension UI copy"))
        }
    }

    private static func simplificationModel(_ state: QuickMenuSimplificationDisplayState) -> QuickMenuRowModel {
        switch state {
        case .unavailable:
            return QuickMenuRowModel(
                row: .simplification, title: QuickMenuRow.simplification.title, valueText: nil, isEnabled: false)
        case .confirmed(let isTraditional):
            return QuickMenuRowModel(
                row: .simplification, title: QuickMenuRow.simplification.title,
                valueText: isTraditional
                    ? NSLocalizedString("繁体", comment: "Keyboard extension UI copy")
                    : NSLocalizedString("简体", comment: "Keyboard extension UI copy"), isEnabled: true, isSelected: true,
                accessibilityHint: isTraditional
                    ? NSLocalizedString("切换到简体", comment: "Keyboard extension UI copy")
                    : NSLocalizedString("切换到繁体", comment: "Keyboard extension UI copy"))
        }
    }

    private static func toggleModel(
        row: QuickMenuRow,
        state: QuickMenuLocalToggleState,
        onHint: String,
        offHint: String
    ) -> QuickMenuRowModel {
        switch state {
        case .unavailable:
            return QuickMenuRowModel(row: row, title: row.title, valueText: nil, isEnabled: false)
        case .confirmed(let isOn):
            return QuickMenuRowModel(
                row: row, title: row.title,
                valueText: isOn
                    ? NSLocalizedString("已开启", comment: "Keyboard extension UI copy")
                    : NSLocalizedString("已关闭", comment: "Keyboard extension UI copy"), isEnabled: true,
                isSelected: isOn, accessibilityHint: isOn ? onHint : offHint)
        }
    }
}

/// URL opened by the candidate-bar SwiftUI `Link`. The keyboard extension does
/// not reference the shared application type or walk the responder chain.
nonisolated enum QuickMenuContainingAppLink {
    static let settingsURLString = "universekeyboard://settings"
    static var settingsURL: URL { URL(string: settingsURLString)! }
    static let manualInstruction = NSLocalizedString(
        "无法从键盘直接打开设置。请手动打开 Universe Keyboard。", comment: "Keyboard extension UI copy")
}

/// Full-surface quick menu: four real tiles and four geometry-only slots,
/// directly under the candidate bar. No header and no extra tray color.
/// No outer card, no animation (Reduce Motion safe).
@MainActor
final class QuickMenuPanelView: UIView, UIGestureRecognizerDelegate {
    var onSelectRow: ((QuickMenuRow) -> Void)?
    var onDismissRequest: (() -> Void)?

    /// Shown on a disabled tile. This is availability, not a fabricated setting.
    static let unavailableIndication = NSLocalizedString("不可用", comment: "Keyboard UI copy")

    private let instructionLabel = UILabel()
    private var instructionZeroHeight: NSLayoutConstraint!
    private let scrollView = UIScrollView()
    private let contentView = UIView()
    private var tileButtons: [QuickMenuTileControl] = []
    private var geometrySlots: [UIView] = []
    private var latestModels: [QuickMenuRowModel] = []

    /// BUG-107: the panel itself stays `.clear`; this backing trio paints the
    /// same material, tint and highlight as the keyboard surface, so the strip
    /// between the candidate bar and the tile row is not a visible seam.
    private let backingMaterialView = UIVisualEffectView(effect: nil)
    private let backingFillView = UIView()
    private let backingHighlightView = UIView()
    /// Liquid Glass state handed in by `applyBackingStyle`, replayed on a trait
    /// change so a live Light/Dark switch keeps the surface tint.
    private var backingLiquidGlassEnabled = false

    /// BUG-107 test hook: the backing trio sits at the panel's bottom, below
    /// the instruction label, the scroll view and the tiles.
    var backingIsInstalled: Bool {
        subviews.count >= 3
            && subviews[0] === backingMaterialView
            && subviews[1] === backingFillView
            && subviews[2] === backingHighlightView
    }

    /// BUG-107 test hook: colour painted by the backing fill, `nil` when the
    /// backing is not installed.
    var installedBackingFillColor: UIColor? {
        backingIsInstalled ? backingFillView.backgroundColor : nil
    }

    /// First real control for the open-focus announcement.
    var preferredInitialAccessibilityElement: Any { tileButtons.first ?? self }

    init(models: [QuickMenuRowModel]) {
        super.init(frame: .zero)
        configureChrome()
        installInstruction()
        installGrid()
        installBackgroundTap()
        update(models: models)
        registerForTraitChanges(
            [UITraitUserInterfaceStyle.self, UITraitPreferredContentSizeCategory.self]
        ) { (panel: QuickMenuPanelView, _: UITraitCollection) in
            // The handler's trait collection is the one from BEFORE the change;
            // the panel's own traits are the current appearance the backing
            // must be painted with (BUG-107).
            panel.applyBackingStyle(
                traits: panel.traitCollection, liquidGlassEnabled: panel.backingLiquidGlassEnabled)
            panel.refreshTiles()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func configureChrome() {
        translatesAutoresizingMaskIntoConstraints = false
        backgroundColor = .clear
        isOpaque = false
        layer.cornerRadius = 0
        layer.borderWidth = 0
        clipsToBounds = false
        isAccessibilityElement = false
        installBacking()
    }

    /// BUG-107: three inert layers at the panel's bottom — material, tint fill
    /// and highlight — mirroring `keyboardSurfaceView`. They take no part in hit
    /// testing or the accessibility tree: the tiles and the background tap
    /// recognizer above them own both.
    private func installBacking() {
        for backing: UIView in [backingMaterialView, backingFillView, backingHighlightView] {
            backing.translatesAutoresizingMaskIntoConstraints = false
            backing.isUserInteractionEnabled = false
            backing.isAccessibilityElement = false
            backing.accessibilityElementsHidden = true
            addSubview(backing)
            NSLayoutConstraint.activate([
                backing.leadingAnchor.constraint(equalTo: leadingAnchor),
                backing.trailingAnchor.constraint(equalTo: trailingAnchor),
                backing.topAnchor.constraint(equalTo: topAnchor),
                backing.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
        }
    }

    func applySurfaceColor(_ color: UIColor) {
        backgroundColor = color
    }

    /// BUG-107: paint the backing with the exact chrome the keyboard surface
    /// uses. `KeyboardSurfaceChrome.apply` is the single source of the material,
    /// the tint and the highlight, so the panel cannot drift from
    /// `KeyboardViewController+KeyStyle.swift`.
    func applyBackingStyle(traits: UITraitCollection, liquidGlassEnabled: Bool) {
        backingLiquidGlassEnabled = liquidGlassEnabled
        KeyboardSurfaceChrome.apply(
            surface: self,
            material: backingMaterialView,
            fill: backingFillView,
            highlight: backingHighlightView,
            traits: traits,
            liquidGlassEnabled: liquidGlassEnabled
        )
        // `apply` never reorders subviews; keep the trio underneath the
        // instruction label, the scroll view and the tiles no matter when this
        // runs.
        sendSubviewToBack(backingHighlightView)
        sendSubviewToBack(backingFillView)
        sendSubviewToBack(backingMaterialView)
    }

    private func installInstruction() {
        instructionLabel.translatesAutoresizingMaskIntoConstraints = false
        instructionLabel.numberOfLines = 0
        instructionLabel.font = .preferredFont(forTextStyle: .footnote)
        instructionLabel.textColor = .label
        instructionLabel.textAlignment = .center
        instructionLabel.isHidden = true
        instructionLabel.isAccessibilityElement = false
        instructionLabel.accessibilityIdentifier = KeyboardDesignTokens.QuickMenu.manualInstructionIdentifier
        addSubview(instructionLabel)
        instructionZeroHeight = instructionLabel.heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            instructionLabel.leadingAnchor.constraint(
                equalTo: leadingAnchor, constant: KeyboardDesignTokens.QuickMenu.outerMargin),
            instructionLabel.trailingAnchor.constraint(
                equalTo: trailingAnchor, constant: -KeyboardDesignTokens.QuickMenu.outerMargin),
            instructionLabel.topAnchor.constraint(equalTo: topAnchor),
            instructionZeroHeight,
        ])
    }

    private func installGrid() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.backgroundColor = .clear
        scrollView.contentInsetAdjustmentBehavior = .never
        addSubview(scrollView)
        contentView.translatesAutoresizingMaskIntoConstraints = false
        contentView.backgroundColor = .clear
        scrollView.addSubview(contentView)
        let margin = KeyboardDesignTokens.QuickMenu.outerMargin
        let spacing = KeyboardDesignTokens.QuickMenu.gridSpacing
        let minimumHit = KeyboardDesignTokens.QuickMenu.minimumHitSize
        let columnCount = KeyboardDesignTokens.QuickMenu.columnCount
        let matchWidth = contentView.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor)
        matchWidth.priority = .defaultHigh
        let matchHeight = contentView.heightAnchor.constraint(equalTo: scrollView.frameLayoutGuide.heightAnchor)
        matchHeight.priority = .defaultHigh
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: instructionLabel.bottomAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
            contentView.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            contentView.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            contentView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            contentView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            matchWidth,
            matchHeight,
            contentView.widthAnchor.constraint(
                greaterThanOrEqualToConstant: KeyboardDesignTokens.QuickMenu.minimumContentWidth),
            contentView.heightAnchor.constraint(
                greaterThanOrEqualToConstant: KeyboardDesignTokens.QuickMenu.minimumGridHeight),
        ])
        for column in 0..<columnCount {
            let tile = QuickMenuTileControl()
            tile.addTarget(self, action: #selector(rowTapped(_:)), for: .touchUpInside)
            contentView.addSubview(tile)
            tileButtons.append(tile)
            let slot = UIView()
            slot.translatesAutoresizingMaskIntoConstraints = false
            slot.backgroundColor = .clear
            slot.isAccessibilityElement = false
            slot.accessibilityElementsHidden = true
            slot.isUserInteractionEnabled = false
            slot.accessibilityIdentifier = "quickMenu.geometrySlot.\(column)"
            contentView.addSubview(slot)
            geometrySlots.append(slot)
        }
        for index in tileButtons.indices {
            let tile = tileButtons[index]
            let slot = geometrySlots[index]
            tile.topAnchor.constraint(equalTo: contentView.topAnchor, constant: margin).isActive = true
            tile.heightAnchor.constraint(greaterThanOrEqualToConstant: minimumHit).isActive = true
            slot.topAnchor.constraint(equalTo: tile.bottomAnchor, constant: spacing).isActive = true
            slot.leadingAnchor.constraint(equalTo: tile.leadingAnchor).isActive = true
            slot.trailingAnchor.constraint(equalTo: tile.trailingAnchor).isActive = true
            slot.heightAnchor.constraint(equalTo: tile.heightAnchor).isActive = true
            slot.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -margin).isActive = true
            if index == 0 {
                tile.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: margin).isActive = true
            } else {
                let previous = tileButtons[index - 1]
                tile.leadingAnchor.constraint(equalTo: previous.trailingAnchor, constant: spacing).isActive = true
                tile.widthAnchor.constraint(equalTo: tileButtons[0].widthAnchor).isActive = true
                let equalHeight = tile.heightAnchor.constraint(equalTo: tileButtons[0].heightAnchor)
                // Required content-fit wins at accessibility sizes so a taller
                // label is not compressed back down to the first tile.
                equalHeight.priority = .defaultHigh
                equalHeight.isActive = true
            }
            if index == tileButtons.count - 1 {
                tile.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -margin).isActive = true
            }
        }
    }

    private func installBackgroundTap() {
        let tap = UITapGestureRecognizer(target: self, action: #selector(unoccupiedBackgroundTapped))
        tap.cancelsTouchesInView = false
        tap.delegate = self
        addGestureRecognizer(tap)
    }

    /// Rebuilds visible row state from the latest confirmed snapshot.
    func update(models: [QuickMenuRowModel]) {
        latestModels = models
        let byRow = Dictionary(models.map { ($0.row, $0) }, uniquingKeysWith: { _, latest in latest })
        for (row, tile) in zip(QuickMenuRow.allCases, tileButtons) {
            if let model = byRow[row] {
                tile.apply(model)
            }
        }
        rebuildAccessibilityElements()
    }

    func setManualOpenInstruction(_ text: String?) {
        let visible = text?.isEmpty == false
        instructionLabel.text = visible ? text : nil
        instructionLabel.isHidden = !visible
        instructionLabel.isAccessibilityElement = visible
        instructionLabel.accessibilityLabel = visible ? text : nil
        instructionZeroHeight.isActive = !visible
        rebuildAccessibilityElements()
    }

    private func refreshTiles() {
        update(models: latestModels)
    }

    private func rebuildAccessibilityElements() {
        var elements: [Any] = []
        if !instructionLabel.isHidden {
            elements.append(instructionLabel)
        }
        elements.append(contentsOf: tileButtons)
        accessibilityElements = elements
    }

    @objc func rowTapped(_ sender: UIButton) {
        guard sender.isEnabled, let index = tileButtons.firstIndex(where: { $0 === sender }) else { return }
        onSelectRow?(QuickMenuRow.allCases[index])
    }

    /// Unoccupied panel background, including the blank second-row slots.
    @objc func unoccupiedBackgroundTapped() {
        onDismissRequest?()
    }

    func shouldRouteUnoccupiedTap(from view: UIView?) -> Bool {
        var current = view
        while let node = current, node !== self {
            if node is UIControl { return false }
            current = node.superview
        }
        return view != nil
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        shouldRouteUnoccupiedTap(from: touch.view)
    }

    /// Dismiss path #3: VoiceOver escape routes to the controller dismiss.
    override func accessibilityPerformEscape() -> Bool {
        onDismissRequest?()
        return true
    }
}

/// One real quick-menu tile. Custom subviews, never `UIButton.Configuration`.
@MainActor
private final class QuickMenuTileControl: UIButton {
    let symbolView = UIImageView()
    let captionLabel = UILabel()
    let stateLabel = UILabel()
    let checkmarkView = UIImageView()
    private let stateRow = UIStackView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        clipsToBounds = true
        layer.cornerRadius = KeyboardDesignTokens.QuickMenu.tileCornerRadius
        layer.cornerCurve = .continuous
        layer.borderWidth = 0
        isAccessibilityElement = true
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        setContentHuggingPriority(.defaultLow, for: .vertical)
        for label in [captionLabel, stateLabel] {
            label.isAccessibilityElement = false
            label.numberOfLines = 0
            label.textAlignment = .center
            label.adjustsFontSizeToFitWidth = false
            label.lineBreakMode = .byWordWrapping
            label.adjustsFontForContentSizeCategory = true
            label.setContentCompressionResistancePriority(.required, for: .vertical)
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        setContentCompressionResistancePriority(.required, for: .vertical)
        applyScalableFonts()
        symbolView.translatesAutoresizingMaskIntoConstraints = false
        symbolView.isAccessibilityElement = false
        symbolView.contentMode = .scaleAspectFit
        checkmarkView.translatesAutoresizingMaskIntoConstraints = false
        checkmarkView.isAccessibilityElement = false
        checkmarkView.contentMode = .scaleAspectFit
        checkmarkView.image = UIImage(
            systemName: "checkmark",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .bold)
        )?.withRenderingMode(.alwaysTemplate)
        stateRow.translatesAutoresizingMaskIntoConstraints = false
        stateRow.axis = .horizontal
        stateRow.alignment = .center
        stateRow.spacing = 2
        stateRow.isUserInteractionEnabled = false
        stateRow.addArrangedSubview(stateLabel)
        stateRow.addArrangedSubview(checkmarkView)
        let stack = UIStackView(arrangedSubviews: [symbolView, captionLabel, stateRow])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 1
        stack.isUserInteractionEnabled = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        let contentFit = heightAnchor.constraint(greaterThanOrEqualTo: stack.heightAnchor, constant: 8)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 4),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -4),
            contentFit,
            symbolView.heightAnchor.constraint(equalToConstant: 16),
            symbolView.widthAnchor.constraint(equalToConstant: 16),
            checkmarkView.widthAnchor.constraint(equalToConstant: 12),
            checkmarkView.heightAnchor.constraint(equalToConstant: 12),
        ])
    }

    func applyScalableFonts() {
        captionLabel.font = UIFontMetrics(forTextStyle: .caption1).scaledFont(
            for: .systemFont(ofSize: 12, weight: .semibold), compatibleWith: traitCollection)
        stateLabel.font = UIFontMetrics(forTextStyle: .caption2).scaledFont(
            for: .systemFont(ofSize: 11, weight: .regular), compatibleWith: traitCollection)
        captionLabel.adjustsFontForContentSizeCategory = true
        stateLabel.adjustsFontForContentSizeCategory = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func apply(_ model: QuickMenuRowModel) {
        applyScalableFonts()
        captionLabel.text = model.title
        captionLabel.textColor = model.isEnabled ? .label : .secondaryLabel
        let unavailable = !model.isEnabled
        stateLabel.text = unavailable ? QuickMenuPanelView.unavailableIndication : model.valueText
        stateLabel.textColor = unavailable ? .tertiaryLabel : .secondaryLabel
        stateLabel.isHidden = stateLabel.text == nil
        checkmarkView.isHidden = !model.isSelected || unavailable
        stateRow.isHidden = stateLabel.isHidden && checkmarkView.isHidden
        isEnabled = model.isEnabled
        accessibilityIdentifier = model.row.accessibilityIdentifierValue
        accessibilityLabel = model.title
        accessibilityValue = unavailable ? QuickMenuPanelView.unavailableIndication : model.valueText
        accessibilityHint = model.accessibilityHint
        accessibilityTraits = model.isEnabled ? .button : [.button, .notEnabled]
        symbolView.tintColor = model.isEnabled ? .label : .tertiaryLabel
        checkmarkView.tintColor = .label
        symbolView.image = Self.resolvedSymbol(named: model.symbolName)
        if unavailable {
            backgroundColor = .tertiarySystemFill
        } else {
            backgroundColor =
                model.isSelected
                ? KeyboardDesignTokens.QuickMenu.tileSelectedFill : KeyboardDesignTokens.QuickMenu.tileFill
        }
    }

    private static func resolvedSymbol(named name: String) -> UIImage? {
        let configuration = UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold)
        for candidate in [name, "circle"] {
            if let image = UIImage(systemName: candidate, withConfiguration: configuration) {
                return image.withRenderingMode(.alwaysTemplate)
            }
        }
        return nil
    }
}
