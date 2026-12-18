import SwiftUI

/// Lightweight deterministic winter snowfall rendered via `TimelineView` + `Canvas`.
/// Pauses cleanly when `enabled == false` or `accessibilityReduceMotion` is active.
struct SnowfallCanvas: View {
    let enabled: Bool
    var flakeCount: Int = 34
    var tint: Color = .white

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if enabled && !reduceMotion && !PointeEnvironment.isIsolatedRun {
            // Use `.periodic` rather than `.animation(minimumInterval:)` so SwiftUI does not
            // pull ProMotion displays down to a 20–24 Hz CAFrameRateRange while the window is open.
            TimelineView(.periodic(from: .now, by: 1.0 / 20.0)) { context in
                let t = context.date.timeIntervalSinceReferenceDate
                Canvas { graphics, size in
                    guard size.width > 4, size.height > 4 else { return }
                    for i in 0..<flakeCount {
                        let seed = Double(i + 1)
                        let baseX = fract(sin(seed * 12.9898) * 43758.5453)
                        let speed = 0.045 + fract(sin(seed * 78.233) * 19341.123) * 0.065
                        let phase = fract(sin(seed * 39.425) * 28471.917)
                        let radius = 1.1 + fract(sin(seed * 91.771) * 11432.612) * 2.1
                        let swayAmp = 6.0 + fract(sin(seed * 53.112) * 9812.431) * 14.0
                        let swayFreq = 0.65 + fract(sin(seed * 17.619) * 5123.812) * 0.9

                        let yNorm = fract(phase + t * speed)
                        let x = baseX * size.width + sin(t * swayFreq + seed * 1.7) * swayAmp
                        let y = yNorm * (size.height + 16) - 8
                        let edgeFade = sin(yNorm * .pi)
                        let alpha = min(0.58, max(0, (0.20 + (radius / 3.2) * 0.36) * edgeFade))

                        let rect = CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2)
                        graphics.fill(Path(ellipseIn: rect), with: .color(tint.opacity(alpha)))
                    }
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private func fract(_ value: Double) -> Double {
        value - floor(value)
    }
}
