import KeyboardCore
import UIKit

/// Shared UIKit keyboard composition: real candidate bar, T9 path bar, key factory, and row geometry.
public final class KeyboardSurfaceView: UIView, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
    public let candidateBar: CandidateBarView
    public let pathBar: T9PinyinPathBarView
    public private(set) var keyButtons: [KeyboardKeyButton] = []
    public private(set) var appliedSnapshot: KeyboardPreviewSnapshot?

    private let column = UIStackView()
    private let rowsHost = UIStackView()
    /// 行高约束与它的行数/额外高度，供布局后按实际帧重算行高。
    private struct RowHeightPin {
        let constraint: NSLayoutConstraint
        let rows: CGFloat
        let extra: CGFloat
    }
    private var rowHeightPins: [RowHeightPin] = []
    private var pinnedRowHeight: CGFloat?
    private var items: [CandidateItem] = []
    private var fontSnapshot = CandidateFontSnapshot(
        settings: CandidateFontSettings(savedValue: 17), traits: UITraitCollection(userInterfaceStyle: .light))
    private var environment = PreviewEnvironment(
        snapshot: KeyboardPreviewSnapshot(
            layout: .twentySixKey,
            rowHeight: 45,
            interfaceStyle: .light,
            candidateTier: 17,
            keyStyle: CharacterKeyStyle(
                size: 17, bold: false, chinese26: .upper, chinese9: .upper, english26: .followShift),
            shiftActive: false,
            composition: KeyboardPreviewSnapshot.sampleComposition,
            candidates: KeyboardPreviewSnapshot.sampleCandidates,
            paths: [],
            metrics: KeyboardKeyMetrics(
                characterPointSize: 17, functionPointSize: 15, spacePointSize: 14, symbolPointSize: 22,
                cornerRadius: 9, bold: false, rowHeight: 45, horizontalSpacing: 6,
                verticalSpacing: KeyboardSurfaceBudget.verticalSpacing,
                groupSpacing: KeyboardSurfaceBudget.groupSpacing, liquidGlassEnabled: false),
            accessibilityLabel: KeyboardPreviewSnapshot.accessibilityDescription
        )
    )

    /// Production chrome host. The extension installs material, fill, highlight and the
    /// hit-area stack itself. This path does not build sample keys, does not become one
    /// accessibility element, and does not disable interaction.
    public init(productionHost: ()) {
        candidateBar = KeyboardSurfaceComposer.makeCandidateBar(
            backgroundColor: .clear,
            interactionTarget: nil,
            expandAction: #selector(KeyboardSurfaceView.previewNop)
        )
        pathBar = KeyboardSurfaceComposer.makePathBar(
            height: KeyboardDesignTokens.T9PinyinBar.visibleHeight,
            target: nil,
            selectAction: #selector(KeyboardSurfaceView.previewNop)
        )
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        backgroundColor = .clear
        isAccessibilityElement = false
    }

    /// Places the extension's existing chrome inside the shared surface.
    /// Order matches the previous plain-UIView host: material, fill, highlight, content.
    public func installProductionChrome(material: UIView, fill: UIView, highlight: UIView, content: UIView) {
        addSubview(material)
        addSubview(fill)
        addSubview(highlight)
        addSubview(content)
    }

    public override init(frame: CGRect) {
        candidateBar = KeyboardSurfaceComposer.makeCandidateBar(
            backgroundColor: .clear,
            interactionTarget: nil,
            expandAction: #selector(KeyboardSurfaceView.previewNop)
        )
        pathBar = KeyboardSurfaceComposer.makePathBar(
            height: KeyboardDesignTokens.T9PinyinBar.visibleHeight,
            target: nil,
            selectAction: #selector(KeyboardSurfaceView.previewNop)
        )
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        backgroundColor = KeyboardKeyStyler.keyboardBackgroundColor
        isAccessibilityElement = true
        accessibilityTraits = .image
        accessibilityLabel = KeyboardPreviewSnapshot.accessibilityDescription

        column.axis = .vertical
        column.spacing = 0
        column.translatesAutoresizingMaskIntoConstraints = false
        rowsHost.axis = .vertical
        rowsHost.spacing = 8
        rowsHost.translatesAutoresizingMaskIntoConstraints = false
        addSubview(column)
        column.addArrangedSubview(pathBar)
        column.addArrangedSubview(candidateBar)
        column.addArrangedSubview(rowsHost)
        // 边距与生产 `setupRootStack` 同一组数：左右 7，顶部 2，底部 0。
        NSLayoutConstraint.activate([
            column.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7),
            column.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7),
            column.topAnchor.constraint(
                equalTo: topAnchor, constant: KeyboardSurfaceBudget.contentTopInset),
            column.bottomAnchor.constraint(
                equalTo: bottomAnchor, constant: -KeyboardSurfaceBudget.contentBottomInset),
        ])
        candidateBar.collectionView.dataSource = self
        candidateBar.collectionView.delegate = self
        disableInteraction(candidateBar)
        disableInteraction(pathBar)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public func apply(_ snapshot: KeyboardPreviewSnapshot, environment: PreviewEnvironment) {
        self.environment = environment
        appliedSnapshot = snapshot
        // 预览与生产共用同一套颜色解析；主题态随快照传入，关闭时与改动前完全一致。
        KeyboardKeyStyler.seasonalContext = .init(
            isEnabled: snapshot.seasonalThemeEnabled,
            isNineKeyLayout: snapshot.layout == .nineKey)
        overrideUserInterfaceStyle = snapshot.interfaceStyle
        accessibilityLabel = snapshot.accessibilityLabel
        fontSnapshot = CandidateFontSnapshot(
            settings: CandidateFontSettings(savedValue: snapshot.candidateTier),
            traits: UITraitCollection(userInterfaceStyle: snapshot.interfaceStyle)
        )
        // 拼音留在路径条。候选栏只放真正的候选，和生产键盘一致，不另造一条 composition。
        items = snapshot.candidates.map { CandidateItem(title: $0, kind: .candidate) }
        rebuildKeys(snapshot)
        let showPaths = snapshot.layout == .nineKey
        pathBar.setRowVisible(showPaths)
        if showPaths {
            let paths = snapshot.paths.map { T9PinyinPath(displayText: $0, replacementRawInput: $0) }
            pathBar.setPaths(paths, selected: paths.first, compositionRevision: 1)
        } else {
            pathBar.setPaths([], selected: nil, compositionRevision: 0)
        }
        candidateBar.collectionView.reloadData()
        disableInteraction(candidateBar)
        disableInteraction(pathBar)
    }

    public func button(identifier: String) -> KeyboardKeyButton? {
        keyButtons.first { $0.accessibilityIdentifier == identifier }
    }

    public func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        items.count
    }

    public func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath)
        -> UICollectionViewCell
    {
        guard
            let cell = collectionView.dequeueReusableCell(
                withReuseIdentifier: CandidateCollectionCell.barReuseIdentifier, for: indexPath
            ) as? CandidateCollectionCell
        else { return UICollectionViewCell() }
        let item = items[indexPath.item]
        cell.configure(
            with: item, preferred: indexPath.item == 0, expanded: false,
            fontSnapshot: fontSnapshot)
        cell.isUserInteractionEnabled = false
        cell.isAccessibilityElement = false
        return cell
    }

    public func collectionView(
        _ collectionView: UICollectionView,
        layout collectionViewLayout: UICollectionViewLayout,
        sizeForItemAt indexPath: IndexPath
    ) -> CGSize {
        let item = items[indexPath.item]
        let preferred = indexPath.item == 0
        return CandidateBarItemSizing.size(
            title: item.title,
            correctionHint: nil,
            preferred: preferred,
            expanded: false,
            font: fontSnapshot.titleFont(kind: item.kind, preferred: preferred),
            hintFont: fontSnapshot.correctionHintFont,
            collectionWidth: collectionView.bounds.width
        )
    }

    private func rebuildKeys(_ snapshot: KeyboardPreviewSnapshot) {
        rowsHost.arrangedSubviews.forEach { $0.removeFromSuperview() }
        keyButtons.removeAll()
        rowHeightPins.removeAll()
        pinnedRowHeight = nil
        rowsHost.spacing = snapshot.metrics.verticalSpacing
        if snapshot.layout == .nineKey {
            rowsHost.addArrangedSubview(nineKeyChrome(snapshot))
        } else {
            let top = letterRow("qwertyuiop", snapshot: snapshot, inset: 0)
            let middle = letterRow("asdfghjkl", snapshot: snapshot, inset: 18)
            KeyboardSurfaceComposer.installTwentySixLetterPage(
                into: rowsHost,
                top: top,
                middle: middle,
                third: twentySixThirdRow(snapshot),
                bottom: twentySixBottomRow(snapshot),
                groupSpacing: snapshot.metrics.groupSpacing
            )
        }
    }

    /// 预览的帧就是「键盘总高」。行高不是设置页自己算好塞进来的常量，
    /// 而是用共享预算把这帧换算成四行：多给少给都由一行不少地分摊，
    /// 不会出现底行比其余三行高（或矮）的情况。
    public override func layoutSubviews() {
        super.layoutSubviews()
        adoptFrameRowHeight()
    }

    private func adoptFrameRowHeight() {
        guard let snapshot = appliedSnapshot, bounds.height > 0, !rowHeightPins.isEmpty else { return }
        guard
            let rowHeight = KeyboardSurfaceBudget.rowHeight(
                surfaceHeight: bounds.height,
                verticalSpacing: snapshot.metrics.verticalSpacing,
                groupSpacing: snapshot.metrics.groupSpacing,
                includesPathBar: snapshot.layout == .nineKey)
        else { return }
        guard pinnedRowHeight != rowHeight else { return }
        pinnedRowHeight = rowHeight
        for pin in rowHeightPins {
            let constant = rowHeight * pin.rows + pin.extra
            if pin.constraint.constant != constant {
                pin.constraint.constant = constant
            }
        }
    }

    private func twentySixThirdRow(_ snapshot: KeyboardPreviewSnapshot) -> UIStackView {
        let letters = KeyboardSurfaceComposer.makeEqualWidthRow(
            letterFaces("zxcvbnm").map { makeKey($0, snapshot: snapshot) },
            spacing: snapshot.metrics.horizontalSpacing
        )
        return KeyboardSurfaceComposer.assembleEdgeWrappedRow(
            leading: makeKey(.shift, snapshot: snapshot),
            middle: letters,
            trailing: makeKey(.delete, snapshot: snapshot),
            spacing: KeyboardSurfaceComposer.functionRowSpacing,
            edgeWidth: KeyboardSurfaceComposer.functionKeyWidth,
            rowHeight: previewRowHeight(snapshot)
        )
    }

    private func twentySixBottomRow(_ snapshot: KeyboardPreviewSnapshot) -> UIStackView {
        let globe = snapshot.needsInputModeSwitchKey ? makeKey(.globe, snapshot: snapshot) : nil
        return KeyboardSurfaceComposer.assembleBottomRow(
            globe: globe,
            pageSwitch: makeKey(.pageSwitch("123"), snapshot: snapshot),
            leading: makeKey(.inputMode("中"), snapshot: snapshot),
            space: makeKey(.space(spaceTitle), snapshot: snapshot),
            trailing: nil,
            delete: nil,
            returnKey: makeKey(.returnKey, snapshot: snapshot),
            spacing: snapshot.metrics.horizontalSpacing,
            functionWidth: KeyboardSurfaceComposer.functionKeyWidth,
            rowHeight: previewRowHeight(snapshot)
        )
    }

    private func nineKeyBottomRow(_ snapshot: KeyboardPreviewSnapshot) -> UIStackView {
        let globe = snapshot.needsInputModeSwitchKey ? makeKey(.globe, snapshot: snapshot) : nil
        return KeyboardSurfaceComposer.assembleT9BottomRow(
            .init(
                globe: globe,
                emoji: makeKey(.emojiSwitch, snapshot: snapshot),
                selectPinyin: makeKey(.selectPinyin, snapshot: snapshot),
                space: makeKey(.space(spaceTitle), snapshot: snapshot)
            ),
            spacing: snapshot.metrics.horizontalSpacing,
            rowHeight: previewRowHeight(snapshot)
        )
    }

    /// 预览里的空格键文案。生产用 `spaceButtonTitle`（中文键盘同为“空格”）。
    private var spaceTitle: String { "空格" }

    /// Mirrors `KeyboardViewController.makeT9NineKeyChrome`: a four-column pad
    /// plus a right column (delete, 颜表情, double-height return).
    private func nineKeyChrome(_ snapshot: KeyboardPreviewSnapshot) -> UIView {
        let host = UIStackView()
        _ = KeyboardSurfaceComposer.assembleT9NineKeyChrome(
            host: host,
            controls: .init(
                numbers: makeKey(.numbersPage, snapshot: snapshot),
                punctuation: makeKey(.punctuation, snapshot: snapshot),
                abc: makeKey(.t9Letters("ABC", digit: "2"), snapshot: snapshot),
                def: makeKey(.t9Letters("DEF", digit: "3"), snapshot: snapshot),
                symbols: makeKey(.symbolsPage, snapshot: snapshot),
                ghi: makeKey(.t9Letters("GHI", digit: "4"), snapshot: snapshot),
                jkl: makeKey(.t9Letters("JKL", digit: "5"), snapshot: snapshot),
                mno: makeKey(.t9Letters("MNO", digit: "6"), snapshot: snapshot),
                inputMode: makeKey(.inputMode("中"), snapshot: snapshot),
                pqrs: makeKey(.t9Letters("PQRS", digit: "7"), snapshot: snapshot),
                tuv: makeKey(.t9Letters("TUV", digit: "8"), snapshot: snapshot),
                wxyz: makeKey(.t9Letters("WXYZ", digit: "9"), snapshot: snapshot),
                delete: makeKey(.delete, snapshot: snapshot),
                kaomoji: makeKey(.kaomoji, snapshot: snapshot),
                returnKey: makeKey(.returnKey, snapshot: snapshot),
                bottom: nineKeyBottomRow(snapshot)
            ),
            horizontalSpacing: snapshot.metrics.horizontalSpacing,
            verticalSpacing: snapshot.metrics.verticalSpacing,
            groupSpacing: snapshot.metrics.groupSpacing,
            rowHeight: previewRowHeight(snapshot)
        )
        return host
    }

    private func letterRow(
        _ keys: String, snapshot: KeyboardPreviewSnapshot, inset: CGFloat
    ) -> UIStackView {
        let row = KeyboardSurfaceComposer.makeEqualWidthRow(
            letterFaces(keys).map { makeKey($0, snapshot: snapshot) },
            spacing: snapshot.metrics.horizontalSpacing,
            horizontalInset: inset
        )
        previewRowHeight(snapshot)(row, 1, 0).isActive = true
        return row
    }

    private func previewRowHeight(_ snapshot: KeyboardPreviewSnapshot) -> KeyboardSurfaceComposer.RowHeight {
        { [weak self] view, rows, extra in
            let constraint = KeyboardRowGeometry.heightConstraint(
                for: view, rowHeight: snapshot.rowHeight, rows: rows, extraHeight: extra)
            self?.rowHeightPins.append(RowHeightPin(constraint: constraint, rows: rows, extra: extra))
            return constraint
        }
    }

    /// 26 键预览画的是中文键盘的字母页，字符键跟 `.chinese26` 大小写规则。
    private func letterFaces(_ keys: String) -> [KeyboardKeyFace] {
        keys.map {
            KeyboardKeyFace.letter(String($0), layout: KeyboardKeyFace.letterLayout(chinese: true))
        }
    }

    private func makeKey(_ face: KeyboardKeyFace, snapshot: KeyboardPreviewSnapshot) -> KeyboardKeyButton {
        let button = KeyboardSurfaceComposer.makeKeyButton(
            title: face.title,
            characterPointSize: snapshot.metrics.characterPointSize,
            bold: snapshot.metrics.bold
        )
        KeyboardKeyFaceApplier.apply(
            face, to: button, metrics: snapshot.metrics, traits: traitCollection,
            keyStyle: snapshot.keyStyle, shifted: snapshot.shiftActive)
        button.accessibilityIdentifier = face.identifier
        button.isUserInteractionEnabled = false
        button.isAccessibilityElement = false
        button.accessibilityElementsHidden = true
        keyButtons.append(button)
        return button
    }

    private func disableInteraction(_ view: UIView) {
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        view.accessibilityElementsHidden = true
        for child in view.subviews {
            disableInteraction(child)
        }
    }

    @objc private func previewNop() {}
}
