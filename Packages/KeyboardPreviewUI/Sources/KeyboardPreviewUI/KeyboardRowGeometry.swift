import UIKit

/// Row stack geometry shared by the live keyboard factory and the settings preview.
@MainActor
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

    /// 行高收口：把一组兄弟行锁成等高。
    ///
    /// 行高数值仍由调用方的 `.defaultHigh` 约束表达 —— 宿主压缩键盘时这些约束照旧
    /// 先让步，生产的压缩语义不变。但容器比「行高之和 + chrome」多给或少给的那些点
    /// 会在行之间均分：`UIStackView` 的 `.fill` 分布约束是 999，比行高约束的 750 强，
    /// 没有这层等高约束时缺口会整段落到最后一个 arrangedSubview（底行）上。
    @discardableResult
    public static func equalizeRowHeights(_ rows: [UIView]) -> [NSLayoutConstraint] {
        let visible = rows.filter { !$0.isHidden }
        guard let reference = visible.first, visible.count > 1 else { return [] }
        let constraints = visible.dropFirst().map {
            $0.heightAnchor.constraint(equalTo: reference.heightAnchor)
        }
        NSLayoutConstraint.activate(constraints)
        return constraints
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
