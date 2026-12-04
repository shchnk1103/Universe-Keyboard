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
    private var items: [CandidateItem] = []
    private var fontSnapshot = CandidateFontSnapshot(
        settings: CandidateFontSettings(savedValue: 17), traits: UITraitCollection(userInterfaceStyle: .light))
    private var environment = PreviewEnvironment(
        snapshot: KeyboardPreviewSnapshot(
            layout: .twentySixKey,
            rowHeight: 45,
            interfaceStyle: .light,
            candidateTier: 17,
            keyStyle: CharacterKeyStyle(size: 17, bold: false, chinese26: .upper, chinese9: .upper, english26: .followShift),
            shiftActive: false,
            composition: KeyboardPreviewSnapshot.sampleComposition,
            candidates: KeyboardPreviewSnapshot.sampleCandidates,
            paths: [],
            metrics: KeyboardKeyMetrics(
                characterPointSize: 17, functionPointSize: 15, spacePointSize: 14, symbolPointSize: 22,
                cornerRadius: 9, bold: false, rowHeight: 45, horizontalSpacing: 6, verticalSpacing: 8,
                groupSpacing: 10, liquidGlassEnabled: false),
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
        NSLayoutConstraint.activate([
            column.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7),
            column.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7),
            column.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            column.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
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
        overrideUserInterfaceStyle = snapshot.interfaceStyle
        accessibilityLabel = snapshot.accessibilityLabel
        fontSnapshot = CandidateFontSnapshot(
            settings: CandidateFontSettings(savedValue: snapshot.candidateTier),
            traits: UITraitCollection(userInterfaceStyle: snapshot.interfaceStyle)
        )
        items = [CandidateItem(title: snapshot.composition, kind: .composition)]
            + snapshot.candidates.map { CandidateItem(title: $0, kind: .candidate) }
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
        cell.configure(with: item, preferred: item.kind == .candidate && indexPath.item == 1, expanded: false, fontSnapshot: fontSnapshot)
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
        let preferred = item.kind == .candidate && indexPath.item == 1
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
        rowsHost.spacing = snapshot.metrics.verticalSpacing
        let rows = snapshot.layout == .nineKey ? nineRows(snapshot) : twentySixRows(snapshot)
        for (index, titles) in rows.enumerated() {
            let inset: CGFloat = snapshot.layout == .twentySixKey && index == 1 ? 18 : 0
            let buttons = titles.map { makeKey($0, snapshot: snapshot) }
            let row = KeyboardSurfaceComposer.makeEqualWidthRow(
                buttons, spacing: snapshot.metrics.horizontalSpacing, horizontalInset: inset)
            KeyboardRowGeometry.heightConstraint(for: row, rowHeight: snapshot.rowHeight).isActive = true
            rowsHost.addArrangedSubview(row)
        }
    }

    private func twentySixRows(_ snapshot: KeyboardPreviewSnapshot) -> [[KeyFace]] {
        let chinese = CharacterKeyStyle.Layout.chinese26
        let english = CharacterKeyStyle.Layout.english26
        return [
            letters("qwertyuiop", layout: chinese),
            [KeyFace(title: "a", layout: english, identifier: "english-sample")]
                + letters("asdfghjkl", layout: chinese),
            letters("zxcvbnm", layout: chinese),
            [
                KeyFace(title: "中", layout: nil, identifier: "mode", style: .function),
                KeyFace(title: "空格", layout: nil, identifier: "space", style: .space),
                KeyFace(title: "回车", layout: nil, identifier: "return", style: .returnKey),
            ],
        ]
    }

    private func nineRows(_ snapshot: KeyboardPreviewSnapshot) -> [[KeyFace]] {
        let layout = CharacterKeyStyle.Layout.chinese9
        return [
            [
                KeyFace(title: "符", layout: nil, identifier: "punct", style: .function),
                KeyFace(title: "ABC", layout: layout, identifier: "2"),
                KeyFace(title: "DEF", layout: layout, identifier: "3"),
                KeyFace(title: "⌫", layout: nil, identifier: "delete", style: .function),
            ],
            [
                KeyFace(title: "GHI", layout: layout, identifier: "4"),
                KeyFace(title: "JKL", layout: layout, identifier: "5"),
                KeyFace(title: "MNO", layout: layout, identifier: "6"),
                KeyFace(title: "表情", layout: nil, identifier: "emoji", style: .function),
            ],
            [
                KeyFace(title: "中", layout: nil, identifier: "mode", style: .function),
                KeyFace(title: "PQRS", layout: layout, identifier: "7"),
                KeyFace(title: "TUV", layout: layout, identifier: "8"),
                KeyFace(title: "WXYZ", layout: layout, identifier: "9"),
            ],
            [
                KeyFace(title: "空格", layout: nil, identifier: "space", style: .space),
                KeyFace(title: "回车", layout: nil, identifier: "return", style: .returnKey),
            ],
        ]
    }

    private func letters(_ keys: String, layout: CharacterKeyStyle.Layout) -> [KeyFace] {
        keys.map { KeyFace(title: String($0), layout: layout, identifier: String($0)) }
    }

    private func makeKey(_ face: KeyFace, snapshot: KeyboardPreviewSnapshot) -> KeyboardKeyButton {
        let shown: String
        if let layout = face.layout {
            shown = snapshot.keyStyle.displayTitle(face.title, layout: layout, shifted: snapshot.shiftActive)
        } else {
            shown = face.title
        }
        let button = KeyboardSurfaceComposer.makeKeyButton(
            title: shown,
            characterPointSize: snapshot.metrics.characterPointSize,
            bold: snapshot.metrics.bold
        )
        KeyboardKeyFaceFactory.configureInsertKeyTitle(button, identifier: face.identifier)
        KeyboardKeyStyler.apply(face.style, to: button, metrics: snapshot.metrics, traits: traitCollection)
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

    private struct KeyFace {
        var title: String
        var layout: CharacterKeyStyle.Layout?
        var identifier: String
        var style: KeyVisualStyle = .character
    }
}
