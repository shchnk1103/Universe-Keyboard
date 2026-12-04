import UIKit

/// Row stack geometry shared by the live keyboard factory and the settings preview.
public enum KeyboardRowGeometry {
    public static func makeEqualWidthRow(
        _ views: [UIView], spacing: CGFloat, horizontalInset: CGFloat = 0
    ) -> UIStackView {
        let row = UIStackView()
        row.axis = .horizontal
        row.spacing = spacing
        row.distribution = .fillEqually
        row.isLayoutMarginsRelativeArrangement = horizontalInset > 0
        row.layoutMargins = UIEdgeInsets(top: 0, left: horizontalInset, bottom: 0, right: horizontalInset)
        for view in views {
            row.addArrangedSubview(view)
        }
        return row
    }

    public static func heightConstraint(
        for view: UIView, rowHeight: CGFloat, rows: CGFloat = 1, extraHeight: CGFloat = 0, minimum: Bool = false
    ) -> NSLayoutConstraint {
        let height = rowHeight * rows + extraHeight
        let constraint =
            minimum
            ? view.heightAnchor.constraint(greaterThanOrEqualToConstant: height)
            : view.heightAnchor.constraint(equalToConstant: height)
        constraint.priority = minimum ? .required : .defaultHigh
        return constraint
    }
}
