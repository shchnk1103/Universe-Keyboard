import QuartzCore
import UIKit

/// Shared lightweight scheduler for progressive snow caps on keyboard keycaps.
/// Uses a single 1 Hz timer across all visible keys instead of per-key timers or emitters.
@MainActor
public final class KeyboardSnowAccumulationController {
    public static let shared = KeyboardSnowAccumulationController()

    private let registeredButtons = NSHashTable<KeyboardKeyButton>.weakObjects()
    private var timer: Timer?

    private init() {}

    func register(_ button: KeyboardKeyButton) {
        registeredButtons.add(button)
        startTimerIfNeeded()
    }

    func unregister(_ button: KeyboardKeyButton) {
        registeredButtons.remove(button)
        stopTimerIfIdle()
    }

    public func refreshTimerState() {
        if KeyboardKeyStyler.seasonalContext.isEnabled,
            !UIAccessibility.isReduceMotionEnabled,
            registeredButtons.allObjects.contains(where: { $0.window != nil && !$0.isHidden })
        {
            startTimerIfNeeded()
        } else {
            stopTimer()
        }
    }

    private func startTimerIfNeeded() {
        guard timer == nil else { return }
        guard KeyboardKeyStyler.seasonalContext.isEnabled else { return }
        guard !UIAccessibility.isReduceMotionEnabled else { return }

        let newTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.tick()
            }
        }
        newTimer.tolerance = 0.25
        timer = newTimer
    }

    private func stopTimerIfIdle() {
        if registeredButtons.allObjects.isEmpty {
            stopTimer()
        }
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        guard KeyboardKeyStyler.seasonalContext.isEnabled else {
            for button in registeredButtons.allObjects {
                button.updateSnowCap(now: CACurrentMediaTime())
            }
            stopTimer()
            return
        }

        let now = CACurrentMediaTime()
        var hasVisibleButton = false
        for button in registeredButtons.allObjects {
            guard button.window != nil, !button.isHidden else { continue }
            hasVisibleButton = true
            button.updateSnowCap(now: now)
        }
        if !hasVisibleButton {
            stopTimer()
        }
    }
}

/// Builds a silky, rounded snow drift path sitting along the top edge of a keycap.
/// Uses a zero-slope cosine taper (`sin^1.65`) and quadratic midpoint smoothing so edges
/// melt gently into the rounded keycap shoulders.
enum KeyboardSnowCapGeometry {
    static func path(
        for bounds: CGRect,
        cornerRadius: CGFloat,
        depth: CGFloat,
        maxHeight: CGFloat,
        phase: CGFloat
    ) -> CGPath {
        let clampedDepth = max(0, min(1, depth))
        let path = UIBezierPath()
        let inset = max(2.0, min(cornerRadius * 0.55, bounds.width * 0.16))
        guard clampedDepth > 0.02, bounds.width > inset * 2 + 6 else { return path.cgPath }

        let startX = bounds.minX + inset
        let endX = bounds.maxX - inset
        let span = endX - startX
        let baselineY = bounds.minY + 1.2
        let sampleCount = max(12, Int(span / 6.0))
        let primaryWaves = max(3.0, span / 26.0)
        let secondaryWaves = primaryWaves * 2.1

        var points: [CGPoint] = []
        points.reserveCapacity(sampleCount + 1)

        for index in 0...sampleCount {
            let t = CGFloat(index) / CGFloat(sampleCount)
            let x = startX + span * t
            let sine = max(0, sin(t * .pi))
            let taper = pow(sine, 1.65)
            let ridgeA = 0.72 + 0.28 * sin(t * .pi * primaryWaves + phase)
            let ridgeB = 0.88 + 0.12 * sin(t * .pi * secondaryWaves + phase * 1.6)
            let height = maxHeight * clampedDepth * taper * ridgeA * ridgeB
            points.append(CGPoint(x: x, y: baselineY - height))
        }

        guard let first = points.first, let last = points.last else { return path.cgPath }

        path.move(to: CGPoint(x: startX, y: baselineY))
        path.addLine(to: first)

        for index in 1..<(points.count - 1) {
            let mid = CGPoint(
                x: (points[index].x + points[index + 1].x) * 0.5,
                y: (points[index].y + points[index + 1].y) * 0.5
            )
            path.addQuadCurve(to: mid, controlPoint: points[index])
        }

        path.addQuadCurve(to: CGPoint(x: endX, y: baselineY), controlPoint: last)
        path.close()
        return path.cgPath
    }
}

/// Delicate multi-layer falling snow overlay for the keyboard extension.
/// Uses soft radial-gradient sprites at small physical point sizes with three
/// varied drift layers so flakes wander organically instead of falling as rigid disks.
@MainActor
public final class KeyboardSnowFallView: UIView {
    private let emitter = CAEmitterLayer()
    private var lastIsDark: Bool?

    public override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        clipsToBounds = true
        layer.addSublayer(emitter)
        emitter.emitterShape = .line
        emitter.renderMode = .unordered
        emitter.birthRate = 0
    }

    required init?(coder: NSCoder) { nil }

    public override func layoutSubviews() {
        super.layoutSubviews()
        emitter.frame = bounds
        emitter.emitterPosition = CGPoint(x: bounds.midX, y: -10)
        // Slightly wider than the keyboard so angled breezes never leave bare edges.
        emitter.emitterSize = CGSize(width: bounds.width * 1.25, height: 1)
    }

    public func update(isSeasonalActive: Bool, traits: UITraitCollection) {
        let shouldRun = isSeasonalActive && !UIAccessibility.isReduceMotionEnabled
        isHidden = !isSeasonalActive
        guard shouldRun else {
            emitter.birthRate = 0
            return
        }

        let isDark = traits.userInterfaceStyle == .dark
        if lastIsDark != isDark || emitter.emitterCells?.isEmpty != false {
            lastIsDark = isDark
            let softImage = makeSoftFlakeCGImage(isDark: isDark)
            emitter.emitterCells = [
                makeFarFlakes(contents: softImage, isDark: isDark),
                makeMidDriftLeftFlakes(contents: softImage, isDark: isDark),
                makeNearDriftRightFlakes(contents: softImage, isDark: isDark),
            ]
        }
        emitter.birthRate = 1
    }

    /// Tiny distant specks drifting slowly with wide angular spread.
    private func makeFarFlakes(contents: CGImage?, isDark: Bool) -> CAEmitterCell {
        let cell = CAEmitterCell()
        cell.name = "farSnow"
        cell.contents = contents
        cell.birthRate = 3.0
        cell.lifetime = 12.0
        cell.lifetimeRange = 4.0
        cell.velocity = 16
        cell.velocityRange = 8
        cell.emissionLongitude = .pi
        cell.emissionRange = 0.55
        cell.yAcceleration = 2.0
        cell.xAcceleration = 1.5
        cell.scale = 0.14  // ~2.2pt soft speck
        cell.scaleRange = 0.06
        cell.alphaRange = 0.18
        cell.alphaSpeed = -0.025
        cell.color =
            (isDark
            ? UIColor(red: 0.94, green: 0.97, blue: 1.0, alpha: 0.42)
            : UIColor(red: 0.18, green: 0.34, blue: 0.27, alpha: 0.20)).cgColor
        return cell
    }

    /// Gentle medium flakes wandering slightly left.
    private func makeMidDriftLeftFlakes(contents: CGImage?, isDark: Bool) -> CAEmitterCell {
        let cell = CAEmitterCell()
        cell.name = "midLeftSnow"
        cell.contents = contents
        cell.birthRate = 1.8
        cell.lifetime = 9.5
        cell.lifetimeRange = 3.5
        cell.velocity = 24
        cell.velocityRange = 12
        cell.emissionLongitude = .pi - 0.14
        cell.emissionRange = 0.48
        cell.yAcceleration = 3.5
        cell.xAcceleration = -4.5
        cell.scale = 0.22  // ~3.5pt soft flake
        cell.scaleRange = 0.09
        cell.alphaRange = 0.22
        cell.alphaSpeed = -0.035
        cell.color =
            (isDark
            ? UIColor(red: 0.96, green: 0.98, blue: 1.0, alpha: 0.58)
            : UIColor(red: 0.14, green: 0.30, blue: 0.23, alpha: 0.26)).cgColor
        return cell
    }

    /// Occasional soft foreground flakes curving gently right for natural parallax.
    private func makeNearDriftRightFlakes(contents: CGImage?, isDark: Bool) -> CAEmitterCell {
        let cell = CAEmitterCell()
        cell.name = "nearRightSnow"
        cell.contents = contents
        cell.birthRate = 1.1
        cell.lifetime = 7.5
        cell.lifetimeRange = 2.8
        cell.velocity = 32
        cell.velocityRange = 14
        cell.emissionLongitude = .pi + 0.12
        cell.emissionRange = 0.44
        cell.yAcceleration = 5.0
        cell.xAcceleration = 5.5
        cell.scale = 0.30  // ~4.8pt soft airy flake
        cell.scaleRange = 0.10
        cell.alphaRange = 0.22
        cell.alphaSpeed = -0.048
        cell.color =
            (isDark
            ? UIColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.64)
            : UIColor(red: 0.14, green: 0.30, blue: 0.23, alpha: 0.24)).cgColor
        return cell
    }

    /// Soft radial-gradient snow puff sprite (16x16pt base) so edges feather cleanly.
    private func makeSoftFlakeCGImage(isDark: Bool) -> CGImage? {
        let size = CGSize(width: 16, height: 16)
        let renderer = UIGraphicsImageRenderer(size: size)
        let image = renderer.image { ctx in
            let center = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
            let colorSpace = CGColorSpaceCreateDeviceRGB()
            let baseWhite: CGFloat = isDark ? 1.0 : 0.92
            let colors =
                [
                    UIColor(white: baseWhite, alpha: 1.0).cgColor,
                    UIColor(white: baseWhite, alpha: 0.65).cgColor,
                    UIColor(white: baseWhite, alpha: 0.15).cgColor,
                    UIColor(white: baseWhite, alpha: 0.0).cgColor,
                ] as CFArray
            let locations: [CGFloat] = [0.0, 0.32, 0.68, 1.0]
            if let gradient = CGGradient(
                colorsSpace: colorSpace,
                colors: colors,
                locations: locations
            ) {
                ctx.cgContext.drawRadialGradient(
                    gradient,
                    startCenter: center,
                    startRadius: 0,
                    endCenter: center,
                    endRadius: size.width * 0.5,
                    options: []
                )
            }
        }
        return image.cgImage
    }
}
