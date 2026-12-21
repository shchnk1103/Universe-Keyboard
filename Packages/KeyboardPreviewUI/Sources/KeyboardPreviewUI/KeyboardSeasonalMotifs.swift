import QuartzCore
import UIKit

/// Crisp vector motifs (`v5d`) for the seasonal keyboard extension.
/// Rendered directly as `.alwaysOriginal` UIImages so colors remain sharp at all Retina scales.
@MainActor
public enum KeyboardSeasonalMotifs {
    /// Cozy velvet-red Santa hat with fold highlight, cloud-puff fur brim, and glossy pom-pom.
    public static func santaHatImage(size: CGSize = CGSize(width: 26, height: 26)) -> UIImage {
        let renderer = UIGraphicsImageRenderer(size: size)
        let image = renderer.image { ctx in
            let cg = ctx.cgContext
            cg.saveGState()
            cg.scaleBy(x: size.width / 24.0, y: size.height / 24.0)
            cg.setAllowsAntialiasing(true)
            cg.setShouldAntialias(true)

            // Hat body with warm red velvet gradient
            let body = UIBezierPath()
            body.move(to: CGPoint(x: 4.2, y: 15.6))
            body.addCurve(
                to: CGPoint(x: 14.3, y: 4.0),
                controlPoint1: CGPoint(x: 4.7, y: 8.9),
                controlPoint2: CGPoint(x: 8.7, y: 4.4)
            )
            body.addCurve(
                to: CGPoint(x: 20.3, y: 8.3),
                controlPoint1: CGPoint(x: 17.2, y: 3.8),
                controlPoint2: CGPoint(x: 19.5, y: 5.3)
            )
            body.addCurve(
                to: CGPoint(x: 18.6, y: 10.0),
                controlPoint1: CGPoint(x: 20.6, y: 9.4),
                controlPoint2: CGPoint(x: 19.6, y: 10.3)
            )
            body.addCurve(
                to: CGPoint(x: 15.2, y: 10.5),
                controlPoint1: CGPoint(x: 17.1, y: 9.5),
                controlPoint2: CGPoint(x: 15.9, y: 9.7)
            )
            body.addCurve(
                to: CGPoint(x: 14.5, y: 15.6),
                controlPoint1: CGPoint(x: 14.3, y: 11.4),
                controlPoint2: CGPoint(x: 14.1, y: 13.0)
            )
            body.close()

            cg.saveGState()
            body.addClip()
            if let grad = CGGradient(
                colorsSpace: CGColorSpaceCreateDeviceRGB(),
                colors: [
                    UIColor(red: 0.87, green: 0.34, blue: 0.29, alpha: 1).cgColor,
                    UIColor(red: 0.78, green: 0.27, blue: 0.24, alpha: 1).cgColor,
                    UIColor(red: 0.62, green: 0.18, blue: 0.16, alpha: 1).cgColor,
                ] as CFArray,
                locations: [0.0, 0.55, 1.0]
            ) {
                cg.drawLinearGradient(
                    grad,
                    start: CGPoint(x: 4, y: 4),
                    end: CGPoint(x: 20, y: 16),
                    options: []
                )
            }
            cg.restoreGState()

            // Soft fold highlight
            let highlight = UIBezierPath()
            highlight.move(to: CGPoint(x: 6.4, y: 13.8))
            highlight.addCurve(
                to: CGPoint(x: 14.0, y: 6.2),
                controlPoint1: CGPoint(x: 7.3, y: 9.7),
                controlPoint2: CGPoint(x: 10.1, y: 6.7)
            )
            highlight.lineWidth = 1.2
            highlight.lineCapStyle = .round
            UIColor.white.withAlphaComponent(0.32).setStroke()
            highlight.stroke()

            // Cloud-puff fur brim made of overlapping soft circles
            let furColor = UIColor(red: 0.984, green: 0.969, blue: 0.925, alpha: 1)
            let furStroke = UIColor(red: 0.47, green: 0.41, blue: 0.35, alpha: 0.22)
            let puffs: [(CGFloat, CGFloat, CGFloat)] = [
                (4.7, 17.3, 2.3),
                (7.8, 17.1, 2.4),
                (11.1, 17.2, 2.5),
                (14.3, 17.1, 2.4),
                (16.9, 17.3, 2.2),
            ]
            for (x, y, r) in puffs {
                let circle = UIBezierPath(ovalIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
                furColor.setFill()
                circle.fill()
            }
            let brimOutline = UIBezierPath(
                roundedRect: CGRect(x: 2.6, y: 15.1, width: 16.2, height: 4.3),
                cornerRadius: 2.15
            )
            furStroke.setStroke()
            brimOutline.lineWidth = 0.45
            brimOutline.stroke()

            // Fluffy pom-pom with specular dot
            let pom = UIBezierPath(ovalIn: CGRect(x: 17.1, y: 7.4, width: 5.5, height: 5.5))
            furColor.setFill()
            pom.fill()
            furStroke.setStroke()
            pom.lineWidth = 0.45
            pom.stroke()
            UIColor.white.withAlphaComponent(0.92).setFill()
            UIBezierPath(ovalIn: CGRect(x: 18.2, y: 8.3, width: 1.7, height: 1.7)).fill()

            cg.restoreGState()
        }
        return image.withRenderingMode(.alwaysOriginal)
    }

    /// Deep pine Christmas tree for the golden spacebar.
    public static func christmasTreeImage(size: CGSize = CGSize(width: 22, height: 22)) -> UIImage {
        let renderer = UIGraphicsImageRenderer(size: size)
        let image = renderer.image { ctx in
            let cg = ctx.cgContext
            cg.saveGState()
            cg.scaleBy(x: size.width / 24.0, y: size.height / 24.0)
            cg.setAllowsAntialiasing(true)
            cg.setShouldAntialias(true)

            UIColor(red: 0.545, green: 0.369, blue: 0.235, alpha: 1).setFill()
            UIBezierPath(
                roundedRect: CGRect(x: 10.6, y: 18.6, width: 2.8, height: 3.2),
                cornerRadius: 1.1
            ).fill()

            UIColor(red: 0.118, green: 0.294, blue: 0.216, alpha: 1).setFill()
            let tree = UIBezierPath()
            tree.move(to: CGPoint(x: 12.0, y: 5.5))
            tree.addLine(to: CGPoint(x: 7.8, y: 10.4))
            tree.addQuadCurve(to: CGPoint(x: 8.6, y: 11.9), controlPoint: CGPoint(x: 7.1, y: 11.6))
            tree.addLine(to: CGPoint(x: 9.2, y: 11.9))
            tree.addLine(to: CGPoint(x: 6.4, y: 15.6))
            tree.addQuadCurve(to: CGPoint(x: 7.3, y: 17.5), controlPoint: CGPoint(x: 5.7, y: 17.1))
            tree.addLine(to: CGPoint(x: 16.7, y: 17.5))
            tree.addQuadCurve(to: CGPoint(x: 17.6, y: 15.6), controlPoint: CGPoint(x: 18.3, y: 17.1))
            tree.addLine(to: CGPoint(x: 14.8, y: 11.9))
            tree.addLine(to: CGPoint(x: 15.4, y: 11.9))
            tree.addQuadCurve(to: CGPoint(x: 16.2, y: 10.4), controlPoint: CGPoint(x: 16.9, y: 11.6))
            tree.close()
            tree.fill()

            UIColor(red: 0.984, green: 0.910, blue: 0.660, alpha: 1).setFill()
            starPath(center: CGPoint(x: 12, y: 4.5), outer: 3.1, inner: 1.4).fill()

            UIColor(red: 0.949, green: 0.808, blue: 0.522, alpha: 1).setFill()
            UIBezierPath(ovalIn: CGRect(x: 9.3, y: 10.2, width: 2.0, height: 2.0)).fill()
            UIColor(red: 0.784, green: 0.275, blue: 0.235, alpha: 1).setFill()
            UIBezierPath(ovalIn: CGRect(x: 12.6, y: 13.2, width: 2.0, height: 2.0)).fill()
            UIColor(red: 0.984, green: 0.969, blue: 0.925, alpha: 1).setFill()
            UIBezierPath(ovalIn: CGRect(x: 9.1, y: 14.4, width: 1.8, height: 1.8)).fill()

            cg.restoreGState()
        }
        return image.withRenderingMode(.alwaysOriginal)
    }

    /// Star-gold festive bell for the red return key.
    public static func returnBellImage(size: CGSize = CGSize(width: 22, height: 22)) -> UIImage {
        let renderer = UIGraphicsImageRenderer(size: size)
        let image = renderer.image { ctx in
            let cg = ctx.cgContext
            cg.saveGState()
            cg.scaleBy(x: size.width / 24.0, y: size.height / 24.0)
            cg.setAllowsAntialiasing(true)
            cg.setShouldAntialias(true)

            UIColor(red: 1.0, green: 0.953, blue: 0.824, alpha: 1).setFill()
            UIBezierPath(ovalIn: CGRect(x: 10.0, y: 17.1, width: 4.0, height: 4.0)).fill()
            UIBezierPath(
                roundedRect: CGRect(x: 10.9, y: 2.2, width: 2.2, height: 2.6),
                cornerRadius: 1.1
            ).fill()

            UIColor(red: 0.949, green: 0.808, blue: 0.522, alpha: 1).setFill()
            let body = UIBezierPath()
            body.move(to: CGPoint(x: 12, y: 4.5))
            body.addCurve(
                to: CGPoint(x: 6.5, y: 9.8),
                controlPoint1: CGPoint(x: 9.0, y: 4.5),
                controlPoint2: CGPoint(x: 6.7, y: 6.7)
            )
            body.addLine(to: CGPoint(x: 6.1, y: 14.0))
            body.addQuadCurve(to: CGPoint(x: 4.9, y: 16.4), controlPoint: CGPoint(x: 6.0, y: 15.4))
            body.addQuadCurve(to: CGPoint(x: 5.5, y: 17.9), controlPoint: CGPoint(x: 4.3, y: 17.2))
            body.addLine(to: CGPoint(x: 18.5, y: 17.9))
            body.addQuadCurve(to: CGPoint(x: 19.1, y: 16.4), controlPoint: CGPoint(x: 19.7, y: 17.2))
            body.addQuadCurve(to: CGPoint(x: 17.9, y: 14.0), controlPoint: CGPoint(x: 18.0, y: 15.4))
            body.addLine(to: CGPoint(x: 17.5, y: 9.8))
            body.addCurve(
                to: CGPoint(x: 12, y: 4.5),
                controlPoint1: CGPoint(x: 17.3, y: 6.7),
                controlPoint2: CGPoint(x: 15.0, y: 4.5)
            )
            body.close()
            body.fill()

            let highlight = UIBezierPath()
            highlight.move(to: CGPoint(x: 9.5, y: 8.6))
            highlight.addQuadCurve(
                to: CGPoint(x: 11.5, y: 6.4),
                controlPoint: CGPoint(x: 9.8, y: 6.9)
            )
            highlight.lineWidth = 1.25
            highlight.lineCapStyle = .round
            UIColor.white.withAlphaComponent(0.65).setStroke()
            highlight.stroke()

            cg.restoreGState()
        }
        return image.withRenderingMode(.alwaysOriginal)
    }

    /// Left-pointing red & cream striped candy cane for Backspace (`⌫`).
    public static func candyCaneImage(size: CGSize = CGSize(width: 24, height: 24)) -> UIImage {
        let renderer = UIGraphicsImageRenderer(size: size)
        let image = renderer.image { ctx in
            let cg = ctx.cgContext
            cg.saveGState()
            cg.scaleBy(x: size.width / 24.0, y: size.height / 24.0)
            cg.setAllowsAntialiasing(true)
            cg.setShouldAntialias(true)

            let cane = UIBezierPath()
            cane.move(to: CGPoint(x: 18.4, y: 10.6))
            cane.addLine(to: CGPoint(x: 9.6, y: 10.6))
            cane.addArc(
                withCenter: CGPoint(x: 9.6, y: 13.6),
                radius: 3.0,
                startAngle: -.pi / 2.0,
                endAngle: .pi / 2.0,
                clockwise: false
            )
            cane.lineCapStyle = .round
            cane.lineWidth = 4.2

            // Subtle drop shadow
            cg.saveGState()
            cg.translateBy(x: 0, y: 0.7)
            UIColor.black.withAlphaComponent(0.20).setStroke()
            cane.stroke()
            cg.restoreGState()

            // Base cream coat
            UIColor(red: 0.984, green: 0.969, blue: 0.925, alpha: 1).setStroke()
            cane.stroke()

            // Clipped diagonal red stripes
            let stroked = cane.cgPath.copy(
                strokingWithWidth: 4.2,
                lineCap: .round,
                lineJoin: .round,
                miterLimit: 4
            )
            cg.saveGState()
            cg.addPath(stroked)
            cg.clip()
            UIColor(red: 0.82, green: 0.27, blue: 0.23, alpha: 1).setFill()
            cg.translateBy(x: 12, y: 12)
            cg.rotate(by: .pi / 4.2)
            cg.translateBy(x: -18, y: -18)
            var x: CGFloat = 0
            while x < 38 {
                cg.fill(CGRect(x: x, y: 0, width: 2.3, height: 38))
                x += 5.1
            }
            cg.restoreGState()

            // Tiny gold accent knot
            UIColor(red: 0.949, green: 0.808, blue: 0.522, alpha: 1).setFill()
            UIBezierPath(ovalIn: CGRect(x: 12.6, y: 9.3, width: 2.6, height: 2.6)).fill()

            cg.restoreGState()
        }
        return image.withRenderingMode(.alwaysOriginal)
    }

    private static func starPath(center: CGPoint, outer: CGFloat, inner: CGFloat) -> UIBezierPath {
        let path = UIBezierPath()
        for i in 0..<10 {
            let angle = CGFloat(i) * .pi / 5.0 - .pi / 2.0
            let radius = i.isMultiple(of: 2) ? outer : inner
            let pt = CGPoint(x: center.x + cos(angle) * radius, y: center.y + sin(angle) * radius)
            if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
        }
        path.close()
        return path
    }
}

/// Tactile micro-animations for the festive return bell and backspace candy cane.
@MainActor
public enum KeyboardSeasonalAnimations {
    public static weak var activeReturnButton: UIButton?

    public static func triggerBellSwing(on button: UIButton?) {
        guard KeyboardKeyStyler.seasonalContext.isEnabled else { return }
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        guard let target = button?.imageView else { return }

        let swing = CAKeyframeAnimation(keyPath: "transform.rotation.z")
        swing.values = [0.0, -0.28, 0.22, -0.14, 0.07, 0.0]
        swing.keyTimes = [0.0, 0.18, 0.38, 0.58, 0.78, 1.0]
        swing.duration = 0.46
        swing.timingFunction = CAMediaTimingFunction(name: .easeOut)
        target.layer.add(swing, forKey: "festiveBellSwing")
    }

    public static func triggerCandyCaneNudge(on button: UIButton?) {
        guard KeyboardKeyStyler.seasonalContext.isEnabled else { return }
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        if let target = button?.imageView {
            let shift = CAKeyframeAnimation(keyPath: "transform.translation.x")
            shift.values = [0.0, -2.5, 1.0, 0.0]
            shift.keyTimes = [0.0, 0.32, 0.68, 1.0]
            shift.duration = 0.28
            shift.timingFunction = CAMediaTimingFunction(name: .easeOut)

            let tilt = CAKeyframeAnimation(keyPath: "transform.rotation.z")
            tilt.values = [0.0, -0.14, 0.07, 0.0]
            tilt.keyTimes = [0.0, 0.32, 0.68, 1.0]
            tilt.duration = 0.28
            tilt.timingFunction = CAMediaTimingFunction(name: .easeOut)

            let group = CAAnimationGroup()
            group.animations = [shift, tilt]
            group.duration = 0.28
            target.layer.add(group, forKey: "festiveCandyNudge")
        }
    }
}
