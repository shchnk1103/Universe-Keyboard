import KeyboardCore
import SwiftUI
import UIKit

/// Crisp Retina vector icons for the seasonal main-app TabBar (`v5d`).
/// Rendered with `.alwaysOriginal` so the native iOS TabView keeps multi-color ornaments intact.
@MainActor
enum SeasonalTabIcons {
    static func treeImage(isDark: Bool) -> UIImage {
        let size = CGSize(width: 24, height: 24)
        let renderer = UIGraphicsImageRenderer(size: size)
        let image = renderer.image { ctx in
            let cg = ctx.cgContext
            cg.setAllowsAntialiasing(true)
            cg.setShouldAntialias(true)

            // Trunk
            cg.setFillColor(UIColor(red: 0.545, green: 0.369, blue: 0.235, alpha: 1).cgColor)
            let trunk = UIBezierPath(
                roundedRect: CGRect(x: 10.6, y: 18.6, width: 2.8, height: 3.2),
                cornerRadius: 1.1
            )
            trunk.fill()

            // Rounded three-tier pine silhouette
            let bodyColor =
                isDark
                ? UIColor(red: 0.24, green: 0.55, blue: 0.40, alpha: 1)
                : UIColor(red: 0.18, green: 0.42, blue: 0.31, alpha: 1)
            cg.setFillColor(bodyColor.cgColor)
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
            tree.lineJoinStyle = .round
            tree.fill()

            // Top star
            cg.setFillColor(UIColor(red: 0.949, green: 0.808, blue: 0.522, alpha: 1).cgColor)
            starPath(center: CGPoint(x: 12, y: 4.5), outer: 3.1, inner: 1.4).fill()

            // Three tiny warm baubles
            cg.setFillColor(UIColor(red: 0.949, green: 0.808, blue: 0.522, alpha: 1).cgColor)
            UIBezierPath(ovalIn: CGRect(x: 9.3, y: 10.2, width: 2.0, height: 2.0)).fill()
            cg.setFillColor(UIColor(red: 0.784, green: 0.275, blue: 0.235, alpha: 1).cgColor)
            UIBezierPath(ovalIn: CGRect(x: 12.6, y: 13.2, width: 2.0, height: 2.0)).fill()
            cg.setFillColor(UIColor(red: 0.984, green: 0.969, blue: 0.925, alpha: 1).cgColor)
            UIBezierPath(ovalIn: CGRect(x: 9.1, y: 14.4, width: 1.8, height: 1.8)).fill()
        }
        return image.withRenderingMode(.alwaysOriginal)
    }

    static func bellImage(isDark: Bool) -> UIImage {
        let size = CGSize(width: 24, height: 24)
        let renderer = UIGraphicsImageRenderer(size: size)
        let image = renderer.image { ctx in
            let cg = ctx.cgContext
            cg.setAllowsAntialiasing(true)
            cg.setShouldAntialias(true)

            // Golden clapper
            cg.setFillColor(UIColor(red: 0.949, green: 0.808, blue: 0.522, alpha: 1).cgColor)
            UIBezierPath(ovalIn: CGRect(x: 9.9, y: 17.0, width: 4.2, height: 4.2)).fill()

            // Plump bell body
            let bellColor =
                isDark
                ? UIColor(red: 0.949, green: 0.808, blue: 0.522, alpha: 1)
                : UIColor(red: 0.784, green: 0.561, blue: 0.165, alpha: 1)
            cg.setFillColor(bellColor.cgColor)
            let body = UIBezierPath()
            body.move(to: CGPoint(x: 12, y: 4.4))
            body.addCurve(
                to: CGPoint(x: 6.4, y: 9.8),
                controlPoint1: CGPoint(x: 8.9, y: 4.4),
                controlPoint2: CGPoint(x: 6.6, y: 6.7)
            )
            body.addLine(to: CGPoint(x: 6.0, y: 14.1))
            body.addQuadCurve(to: CGPoint(x: 4.8, y: 16.5), controlPoint: CGPoint(x: 5.9, y: 15.5))
            body.addQuadCurve(to: CGPoint(x: 5.4, y: 18.0), controlPoint: CGPoint(x: 4.2, y: 17.3))
            body.addLine(to: CGPoint(x: 18.6, y: 18.0))
            body.addQuadCurve(to: CGPoint(x: 19.2, y: 16.5), controlPoint: CGPoint(x: 19.8, y: 17.3))
            body.addQuadCurve(to: CGPoint(x: 18.0, y: 14.1), controlPoint: CGPoint(x: 18.1, y: 15.5))
            body.addLine(to: CGPoint(x: 17.6, y: 9.8))
            body.addCurve(
                to: CGPoint(x: 12, y: 4.4),
                controlPoint1: CGPoint(x: 17.4, y: 6.7),
                controlPoint2: CGPoint(x: 15.1, y: 4.4)
            )
            body.close()
            body.fill()

            // Highlight arc
            let highlight = UIBezierPath()
            highlight.move(to: CGPoint(x: 9.4, y: 8.8))
            highlight.addQuadCurve(
                to: CGPoint(x: 11.4, y: 6.4),
                controlPoint: CGPoint(x: 9.8, y: 7.0)
            )
            highlight.lineWidth = 1.25
            highlight.lineCapStyle = .round
            UIColor.white.withAlphaComponent(0.55).setStroke()
            highlight.stroke()

            // Tiny red bow
            cg.setFillColor(UIColor(red: 0.784, green: 0.275, blue: 0.235, alpha: 1).cgColor)
            let leftWing = UIBezierPath(
                ovalIn: CGRect(x: 8.3, y: 3.1, width: 3.6, height: 2.3)
            )
            let rightWing = UIBezierPath(
                ovalIn: CGRect(x: 12.1, y: 3.1, width: 3.6, height: 2.3)
            )
            leftWing.fill()
            rightWing.fill()
            cg.setFillColor(UIColor(red: 0.949, green: 0.808, blue: 0.522, alpha: 1).cgColor)
            UIBezierPath(ovalIn: CGRect(x: 10.9, y: 3.3, width: 2.2, height: 2.2)).fill()
        }
        return image.withRenderingMode(.alwaysOriginal)
    }

    /// Red & cream candy cane tilted 45° toward the upper-left to echo a magnifying glass.
    static func searchCandyCaneImage() -> UIImage {
        let size = CGSize(width: 24, height: 24)
        let renderer = UIGraphicsImageRenderer(size: size)
        let image = renderer.image { ctx in
            let cg = ctx.cgContext
            cg.setAllowsAntialiasing(true)
            cg.setShouldAntialias(true)
            cg.saveGState()
            cg.translateBy(x: 12, y: 12)
            cg.rotate(by: -.pi / 4.0)
            cg.translateBy(x: -12, y: -12)

            let cane = UIBezierPath()
            cane.move(to: CGPoint(x: 13.8, y: 20.6))
            cane.addLine(to: CGPoint(x: 13.8, y: 8.2))
            cane.addArc(
                withCenter: CGPoint(x: 9.8, y: 8.2),
                radius: 4.0,
                startAngle: 0,
                endAngle: .pi,
                clockwise: false
            )
            cane.lineCapStyle = .round
            cane.lineWidth = 3.8

            UIColor(red: 0.984, green: 0.969, blue: 0.925, alpha: 1).setStroke()
            cane.stroke()

            let stroked = cane.cgPath.copy(
                strokingWithWidth: 3.8,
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
            cg.translateBy(x: -16, y: -18)
            var y: CGFloat = 0
            while y < 40 {
                cg.fill(CGRect(x: 0, y: y, width: 34, height: 2.3))
                y += 5.1
            }
            cg.restoreGState()

            // Tiny gold ribbon dot
            UIColor(red: 0.949, green: 0.808, blue: 0.522, alpha: 1).setFill()
            UIBezierPath(ovalIn: CGRect(x: 12.1, y: 12.2, width: 3.2, height: 2.2)).fill()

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

/// Vintage pear-shaped fairy lights garland draped across the top-right corner of HomeTab,
/// accented with a hanging bell, striped candy cane, holly berries, and a twinkling star charm.
/// Gently alternates warm glow across staggered phases; pauses in Reduce Motion / background.
struct SeasonalFairyLightsOverlay: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    private var seasonal: AppSeasonalState { .shared }
    private var isRunning: Bool { seasonal.isActive && scenePhase == .active && !reduceMotion }

    private struct BulbSpec {
        let x: CGFloat
        let y: CGFloat
        let color: Color
        let phaseOffset: Double
        let period: Double
    }

    var body: some View {
        if seasonal.isActive {
            let isDark = colorScheme == .dark
            let bulbs: [BulbSpec] = [
                .init(
                    x: 34, y: 26,
                    color: isDark
                        ? Color(red: 1.0, green: 0.45, blue: 0.40) : Color(red: 0.84, green: 0.28, blue: 0.24),
                    phaseOffset: 0.0, period: 2.8
                ),
                .init(
                    x: 86, y: 46,
                    color: isDark
                        ? Color(red: 1.0, green: 0.85, blue: 0.49) : Color(red: 0.90, green: 0.67, blue: 0.22),
                    phaseOffset: 1.1, period: 3.3
                ),
                .init(
                    x: 138, y: 44,
                    color: isDark
                        ? Color(red: 0.39, green: 0.84, blue: 0.60) : Color(red: 0.18, green: 0.46, blue: 0.33),
                    phaseOffset: 2.2, period: 3.8
                ),
                .init(
                    x: 192, y: 34,
                    color: isDark
                        ? Color(red: 1.0, green: 0.45, blue: 0.40) : Color(red: 0.84, green: 0.28, blue: 0.24),
                    phaseOffset: 0.6, period: 3.1
                ),
                .init(
                    x: 244, y: 46,
                    color: isDark
                        ? Color(red: 1.0, green: 0.85, blue: 0.49) : Color(red: 0.90, green: 0.67, blue: 0.22),
                    phaseOffset: 1.8, period: 3.6
                ),
            ]

            TimelineView(.animation(minimumInterval: 1.0 / 15.0, paused: !isRunning)) { timeline in
                let t = reduceMotion ? 0 : timeline.date.timeIntervalSinceReferenceDate
                ZStack(alignment: .topTrailing) {
                    Canvas { context, size in
                        let cordColor =
                            isDark
                            ? Color(red: 0.95, green: 0.81, blue: 0.52).opacity(0.46)
                            : Color(red: 0.12, green: 0.29, blue: 0.22).opacity(0.44)

                        // Shift internal drawing right/down inside the full-width canvas so the
                        // left anchor sweeps gracefully off the top-left screen edge unclipped.
                        let ox = size.width - 276
                        let oy: CGFloat = 56
                        context.translateBy(x: ox, y: oy)

                        // Graceful deeper-draping upper garland cord extending off both screen edges
                        var cord = Path()
                        cord.move(to: CGPoint(x: -ox - 12, y: -oy - 2))
                        cord.addQuadCurve(
                            to: CGPoint(x: -6, y: 8),
                            control: CGPoint(x: -ox * 0.45, y: 6)
                        )
                        cord.addQuadCurve(
                            to: CGPoint(x: 146, y: 42),
                            control: CGPoint(x: 74, y: 58)
                        )
                        cord.addQuadCurve(
                            to: CGPoint(x: 288, y: 54),
                            control: CGPoint(x: 212, y: 20)
                        )
                        context.stroke(cord, with: .color(cordColor), lineWidth: 1.5)

                        // Subtle hanging twine strings for ornaments
                        var bellString = Path()
                        bellString.move(to: CGPoint(x: 164, y: 38))
                        bellString.addLine(to: CGPoint(x: 164, y: 66))
                        context.stroke(bellString, with: .color(cordColor.opacity(0.75)), lineWidth: 1.0)

                        var caneString = Path()
                        caneString.move(to: CGPoint(x: 222, y: 38))
                        caneString.addLine(to: CGPoint(x: 222, y: 62))
                        context.stroke(caneString, with: .color(cordColor.opacity(0.75)), lineWidth: 1.0)

                        var starString = Path()
                        starString.move(to: CGPoint(x: 112, y: 46))
                        starString.addLine(to: CGPoint(x: 112, y: 74))
                        context.stroke(starString, with: .color(cordColor.opacity(0.70)), lineWidth: 0.9)

                        // Twinkling star charm
                        let starGlow = 0.55 + 0.45 * sin(t * 2.2 + 0.4)
                        let starCenter = CGPoint(x: 112, y: 80)
                        var star = Path()
                        for i in 0..<10 {
                            let angle = CGFloat(i) * .pi / 5.0 - .pi / 2.0
                            let radius: CGFloat = i.isMultiple(of: 2) ? 7.5 : 3.4
                            let pt = CGPoint(
                                x: starCenter.x + cos(angle) * radius, y: starCenter.y + sin(angle) * radius)
                            if i == 0 { star.move(to: pt) } else { star.addLine(to: pt) }
                        }
                        star.closeSubpath()
                        context.fill(
                            star,
                            with: .color(Color(red: 0.95, green: 0.81, blue: 0.52).opacity(0.75 + 0.25 * starGlow)))

                        // Small holly leaves & berries near the right anchor
                        let hollyColor =
                            isDark
                            ? Color(red: 0.26, green: 0.58, blue: 0.42)
                            : Color(red: 0.16, green: 0.42, blue: 0.29)
                        let leftLeaf = Path(ellipseIn: CGRect(x: 242, y: 34, width: 14, height: 7))
                        let rightLeaf = Path(ellipseIn: CGRect(x: 253, y: 38, width: 14, height: 7))
                        var lCtx = context
                        lCtx.translateBy(x: 249, y: 37.5)
                        lCtx.rotate(by: .degrees(-24))
                        lCtx.translateBy(x: -249, y: -37.5)
                        lCtx.fill(leftLeaf, with: .color(hollyColor))
                        var rCtx = context
                        rCtx.translateBy(x: 260, y: 41.5)
                        rCtx.rotate(by: .degrees(26))
                        rCtx.translateBy(x: -260, y: -41.5)
                        rCtx.fill(rightLeaf, with: .color(hollyColor))
                        context.fill(
                            Path(ellipseIn: CGRect(x: 250, y: 38, width: 5, height: 5)),
                            with: .color(Color(red: 0.82, green: 0.27, blue: 0.23)))
                        context.fill(
                            Path(ellipseIn: CGRect(x: 254, y: 41, width: 4.5, height: 4.5)),
                            with: .color(Color(red: 0.82, green: 0.27, blue: 0.23)))

                        for bulb in bulbs {
                            let wave = 0.5 + 0.5 * sin(t * (2 * .pi / bulb.period) + bulb.phaseOffset)
                            let glow = reduceMotion ? 0.85 : (0.42 + 0.58 * wave)

                            // Soft radial halo
                            let haloRect = CGRect(x: bulb.x - 15, y: bulb.y - 3, width: 30, height: 30)
                            context.fill(
                                Path(ellipseIn: haloRect),
                                with: .radialGradient(
                                    Gradient(colors: [
                                        bulb.color.opacity(glow * (isDark ? 0.58 : 0.34)),
                                        bulb.color.opacity(0.0),
                                    ]),
                                    center: CGPoint(x: bulb.x, y: bulb.y + 11),
                                    startRadius: 1,
                                    endRadius: 15
                                )
                            )

                            // Dark metallic socket
                            let socketRect = CGRect(x: bulb.x - 2.6, y: bulb.y - 2.0, width: 5.2, height: 4.5)
                            context.fill(
                                Path(roundedRect: socketRect, cornerRadius: 1.2),
                                with: .color(Color(red: 0.16, green: 0.25, blue: 0.20))
                            )

                            // Vintage pear-shaped glass bulb
                            var glass = Path()
                            glass.move(to: CGPoint(x: bulb.x, y: bulb.y + 1.8))
                            glass.addCurve(
                                to: CGPoint(x: bulb.x - 4.4, y: bulb.y + 8.6),
                                control1: CGPoint(x: bulb.x - 2.8, y: bulb.y + 2.0),
                                control2: CGPoint(x: bulb.x - 4.4, y: bulb.y + 5.2)
                            )
                            glass.addCurve(
                                to: CGPoint(x: bulb.x, y: bulb.y + 14.0),
                                control1: CGPoint(x: bulb.x - 4.4, y: bulb.y + 11.6),
                                control2: CGPoint(x: bulb.x - 2.2, y: bulb.y + 14.0)
                            )
                            glass.addCurve(
                                to: CGPoint(x: bulb.x + 4.4, y: bulb.y + 8.6),
                                control1: CGPoint(x: bulb.x + 2.2, y: bulb.y + 14.0),
                                control2: CGPoint(x: bulb.x + 4.4, y: bulb.y + 11.6)
                            )
                            glass.addCurve(
                                to: CGPoint(x: bulb.x, y: bulb.y + 1.8),
                                control1: CGPoint(x: bulb.x + 4.4, y: bulb.y + 5.2),
                                control2: CGPoint(x: bulb.x + 2.8, y: bulb.y + 2.0)
                            )
                            glass.closeSubpath()
                            context.fill(glass, with: .color(bulb.color.opacity(0.68 + 0.32 * glow)))

                            // Specular filament dot
                            let glintRect = CGRect(x: bulb.x - 2.0, y: bulb.y + 5.2, width: 1.9, height: 3.3)
                            context.fill(
                                Path(ellipseIn: glintRect),
                                with: .color(Color.white.opacity(0.65 * glow + 0.15))
                            )
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 168)

                    // Hanging golden bell ornament (reuses crisp TabBar vector)
                    Image(uiImage: SeasonalTabIcons.bellImage(isDark: isDark))
                        .resizable()
                        .frame(width: 22, height: 22)
                        .rotationEffect(.degrees(reduceMotion ? 0 : sin(t * 1.4) * 5.0), anchor: .top)
                        .offset(x: -101, y: 119)

                    // Hanging striped candy cane ornament
                    Image(uiImage: SeasonalGarlandIcons.hangingCandyCane())
                        .resizable()
                        .frame(width: 22, height: 28)
                        .rotationEffect(.degrees(reduceMotion ? 10 : 10 + sin(t * 1.1 + 1.2) * 4.0), anchor: .top)
                        .offset(x: -43, y: 114)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 168, alignment: .topTrailing)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

@MainActor
enum SeasonalGarlandIcons {
    static func hangingCandyCane() -> UIImage {
        let size = CGSize(width: 24, height: 32)
        let renderer = UIGraphicsImageRenderer(size: size)
        let image = renderer.image { ctx in
            let cg = ctx.cgContext
            cg.setAllowsAntialiasing(true)
            cg.setShouldAntialias(true)

            let cane = UIBezierPath()
            cane.move(to: CGPoint(x: 15.0, y: 27.5))
            cane.addLine(to: CGPoint(x: 15.0, y: 9.5))
            cane.addArc(
                withCenter: CGPoint(x: 10.5, y: 9.5),
                radius: 4.5,
                startAngle: 0,
                endAngle: .pi,
                clockwise: false
            )
            cane.lineCapStyle = .round
            cane.lineWidth = 4.6

            // Cream base
            UIColor(red: 0.984, green: 0.969, blue: 0.925, alpha: 1).setStroke()
            cane.stroke()

            // Diagonal red stripes clipped to cane stroke
            let stroked = cane.cgPath.copy(
                strokingWithWidth: 4.6,
                lineCap: .round,
                lineJoin: .round,
                miterLimit: 4
            )
            cg.saveGState()
            cg.addPath(stroked)
            cg.clip()
            UIColor(red: 0.82, green: 0.27, blue: 0.23, alpha: 1).setFill()
            cg.translateBy(x: 12, y: 16)
            cg.rotate(by: .pi / 4.5)
            cg.translateBy(x: -20, y: -22)
            var y: CGFloat = 0
            while y < 48 {
                cg.fill(CGRect(x: 0, y: y, width: 42, height: 2.6))
                y += 5.8
            }
            cg.restoreGState()

            // Tiny gold ribbon bow
            UIColor(red: 0.949, green: 0.808, blue: 0.522, alpha: 1).setFill()
            UIBezierPath(ovalIn: CGRect(x: 13.0, y: 14.5, width: 4.0, height: 2.6)).fill()
        }
        return image.withRenderingMode(.alwaysOriginal)
    }
}
