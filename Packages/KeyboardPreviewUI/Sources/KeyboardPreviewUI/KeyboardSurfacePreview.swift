import SwiftUI
import UIKit

/// SwiftUI host for the shared UIKit surface. The shield sits above the keys and
/// candidates; it is not an accessibility element and does not forward gestures.
public struct KeyboardSurfacePreview: UIViewRepresentable {
    public var environment: PreviewEnvironment

    public init(environment: PreviewEnvironment) {
        self.environment = environment
    }

    public func makeUIView(context: Context) -> KeyboardPreviewHostView {
        let host = KeyboardPreviewHostView()
        host.apply(environment)
        return host
    }

    public func updateUIView(_ uiView: KeyboardPreviewHostView, context: Context) {
        uiView.apply(environment)
    }

    public static func dismantleUIView(_ uiView: KeyboardPreviewHostView, coordinator: ()) {
        uiView.prepareForTeardown()
    }
}

public final class KeyboardPreviewHostView: UIView {
    public let surface = KeyboardSurfaceView()
    public let shield = UIView()

    public override init(frame: CGRect) {
        super.init(frame: frame)
        surface.translatesAutoresizingMaskIntoConstraints = false
        shield.translatesAutoresizingMaskIntoConstraints = false
        shield.backgroundColor = .clear
        shield.isUserInteractionEnabled = true
        shield.isAccessibilityElement = false
        shield.accessibilityElementsHidden = true
        addSubview(surface)
        addSubview(shield)
        NSLayoutConstraint.activate([
            surface.leadingAnchor.constraint(equalTo: leadingAnchor),
            surface.trailingAnchor.constraint(equalTo: trailingAnchor),
            surface.topAnchor.constraint(equalTo: topAnchor),
            surface.bottomAnchor.constraint(equalTo: bottomAnchor),
            shield.leadingAnchor.constraint(equalTo: surface.leadingAnchor),
            shield.trailingAnchor.constraint(equalTo: surface.trailingAnchor),
            shield.topAnchor.constraint(equalTo: surface.topAnchor),
            shield.bottomAnchor.constraint(equalTo: surface.bottomAnchor),
        ])
        isAccessibilityElement = false
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public func apply(_ environment: PreviewEnvironment) {
        surface.apply(environment.snapshot, environment: environment)
    }

    public func prepareForTeardown() {
        surface.candidateBar.collectionView.dataSource = nil
        surface.candidateBar.collectionView.delegate = nil
    }

    public override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard bounds.contains(point), !isHidden, alpha > 0.01 else { return nil }
        let local = shield.convert(point, from: self)
        if shield.point(inside: local, with: event) { return shield }
        return nil
    }
}
