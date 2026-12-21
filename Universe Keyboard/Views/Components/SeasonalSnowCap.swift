import KeyboardCore
import SwiftUI

/// Smooth, pillowy snow drift silhouette perched along the top edge of a card or tab bar.
/// Uses a zero-slope cosine taper (`sin^1.65`) plus quadratic midpoint smoothing so both
/// ends feather seamlessly into rounded corners without sharp wedge edges.
nonisolated struct SeasonalSnowCapShape: Shape {
    var depth: Double
    var cornerInset: CGFloat
    var phase: Double

    var animatableData: Double {
        get { depth }
        set { depth = newValue }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let clampedDepth = max(0, min(1, depth))
        guard clampedDepth > 0.01, rect.width > cornerInset * 2 + 12 else { return path }

        let startX = rect.minX + cornerInset
        let endX = rect.maxX - cornerInset
        let span = endX - startX
        let baselineY = rect.maxY
        let sampleCount = max(20, Int(span / 12))
        let primaryWaves = max(4.5, Double(span / 54.0))
        let secondaryWaves = primaryWaves * 2.1

        var points: [CGPoint] = []
        points.reserveCapacity(sampleCount + 1)

        for index in 0...sampleCount {
            let t = Double(index) / Double(sampleCount)
            let x = startX + span * CGFloat(t)

            // Zero-slope taper at t=0 and t=1 keeps both edges silky and rounded.
            let sine = max(0, sin(t * .pi))
            let taper = pow(sine, 1.65)

            let ridgeA = 0.72 + 0.28 * sin(t * .pi * primaryWaves + phase)
            let ridgeB = 0.88 + 0.12 * sin(t * .pi * secondaryWaves + phase * 1.65)
            let height = rect.height * CGFloat(clampedDepth * taper * ridgeA * ridgeB)

            points.append(CGPoint(x: x, y: baselineY - height))
        }

        guard let first = points.first, let last = points.last else { return path }

        path.move(to: CGPoint(x: startX, y: baselineY))
        path.addLine(to: first)

        for index in 1..<(points.count - 1) {
            let mid = CGPoint(
                x: (points[index].x + points[index + 1].x) * 0.5,
                y: (points[index].y + points[index + 1].y) * 0.5
            )
            path.addQuadCurve(to: mid, control: points[index])
        }

        path.addQuadCurve(to: CGPoint(x: endX, y: baselineY), control: last)
        path.closeSubpath()
        return path
    }
}

/// Standalone progressive snow ridge view (used for cards and the floating TabBar pill).
struct SeasonalSnowCapView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    let cornerInset: CGFloat
    let maxHeight: CGFloat
    let phase: Double
    let resetDate: Date

    private var seasonal: AppSeasonalState { .shared }

    var body: some View {
        if seasonal.isActive {
            TimelineView(.periodic(from: .now, by: 0.5)) { timeline in
                let elapsed = max(0, timeline.date.timeIntervalSince(resetDate))
                // Cozy accumulation pace: ~56% at 10s, ~81% at 20s, ~95% at 36s.
                let depth = reduceMotion ? 0.72 : min(1.0, 1.0 - exp(-elapsed / 12.0))
                let isDark = colorScheme == .dark
                let shape = SeasonalSnowCapShape(
                    depth: depth,
                    cornerInset: cornerInset,
                    phase: phase
                )

                shape
                    .fill(
                        LinearGradient(
                            colors: isDark
                                ? [
                                    Color(red: 0.96, green: 0.98, blue: 1.0).opacity(0.95),
                                    Color(red: 0.85, green: 0.90, blue: 0.96).opacity(0.84),
                                ]
                                : [
                                    Color.white.opacity(0.98),
                                    Color(red: 0.91, green: 0.94, blue: 0.98).opacity(0.92),
                                ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .overlay {
                        shape.stroke(
                            isDark
                                ? Color.white.opacity(0.24)
                                : Color(red: 0.48, green: 0.58, blue: 0.70).opacity(0.32),
                            lineWidth: isDark ? 0.45 : 0.6
                        )
                    }
                    .shadow(
                        color: isDark
                            ? Color.black.opacity(0.16)
                            : Color(red: 0.45, green: 0.54, blue: 0.66).opacity(0.14),
                        radius: 1.5,
                        x: 0,
                        y: 0.8
                    )
                    .frame(height: maxHeight)
                    .animation(.easeOut(duration: 0.5), value: depth)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// Progressive snow accumulation modifier for main-app cards during the seasonal window.
private struct SeasonalSnowCapModifier: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    let cornerInset: CGFloat
    let maxHeight: CGFloat
    let phase: Double
    let resetOnTap: Bool

    @State private var resetDate: Date = .now

    private var seasonal: AppSeasonalState { .shared }
    private var isRunning: Bool { seasonal.isActive && scenePhase == .active && !reduceMotion }

    func body(content: Content) -> some View {
        if seasonal.isActive {
            content
                .overlay(alignment: .top) {
                    SeasonalSnowCapView(
                        cornerInset: cornerInset,
                        maxHeight: maxHeight,
                        phase: phase,
                        resetDate: resetDate
                    )
                    .offset(y: -maxHeight + 2.2)
                }
                .onAppear {
                    if isRunning {
                        resetDate = .now
                    }
                }
                .simultaneousGesture(
                    TapGesture().onEnded {
                        guard resetOnTap else { return }
                        withAnimation(.easeOut(duration: 0.25)) {
                            resetDate = .now
                        }
                    }
                )
        } else {
            content
        }
    }
}

/// Floating TabBar snow cap aligned to the top edge of the iOS 26 capsule TabBar.
struct SeasonalTabBarSnowOverlay: View {
    @State private var resetDate: Date = .now
    private var seasonal: AppSeasonalState { .shared }

    var body: some View {
        if seasonal.isActive {
            GeometryReader { proxy in
                let pillWidth = min(280, proxy.size.width * 0.67)
                VStack {
                    Spacer()
                    SeasonalSnowCapView(
                        cornerInset: 26,
                        maxHeight: 8.0,
                        phase: 3.1,
                        resetDate: resetDate
                    )
                    .frame(width: pillWidth)
                    .padding(.bottom, 80.5)
                }
                .frame(width: proxy.size.width, height: proxy.size.height)
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onAppear { resetDate = .now }
        }
    }
}

extension View {
    /// Adds a progressive seasonal snow ridge along the top edge of a card.
    func seasonalSnowCap(
        cornerInset: CGFloat = 14,
        maxHeight: CGFloat = 9.0,
        phase: Double = 0.4,
        resetOnTap: Bool = false
    ) -> some View {
        modifier(
            SeasonalSnowCapModifier(
                cornerInset: cornerInset,
                maxHeight: maxHeight,
                phase: phase,
                resetOnTap: resetOnTap
            )
        )
    }
}
