import RigKit
import SwiftUI

/// The measured chamber temperature over a session, as a line.
enum HeatTraceGeometry {
    /// The line through `samples`, in a box of `size`. Time runs to `span`
    /// seconds across the width; temperature runs `low` to `high` up the height.
    static func path(_ samples: [HeatSample], in size: CGSize, span: Double, low: Double, high: Double) -> Path {
        var p = Path()
        for (i, s) in samples.enumerated() {
            let pt = point(s, in: size, span: span, low: low, high: high)
            if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
        }
        return p
    }

    static func point(_ s: HeatSample, in size: CGSize, span: Double, low: Double, high: Double) -> CGPoint {
        let x = span > 0 ? min(1, Double(s.t) / span) : 0
        let y = high > low ? (Double(s.f) - low) / (high - low) : 0
        return CGPoint(x: x * size.width, y: (1 - min(1, max(0, y))) * size.height)
    }

    static func range(_ samples: [HeatSample], target: Int?) -> (low: Double, high: Double) {
        let temps = samples.map(\.f)
        let top = max(temps.max() ?? 0, target ?? 0)
        let bottom = min(temps.min() ?? 70, (target ?? 300) - 60)
        return (Double(bottom) - 8, Double(top) + 12)
    }
}

/// The running session drawn as it happens: what the chamber has actually
/// done so far, against a dashed line at the target.
struct HeatTrace: View {
    let display: RigDisplay
    let tint: Color
    @AppStorage(Prefs.units) private var units: Units = .f

    var body: some View {
        let samples = display.trace
        let elapsed = Double(samples.last?.t ?? 0)
        // Room on the right for the rest of the session, so the line grows across the box instead of rescaling under it.
        let span = display.phase == .holding ? elapsed + Double(display.secondsLeft) : max(elapsed, 24) + Double(display.holdTotal)
        let range = HeatTraceGeometry.range(samples, target: display.targetF)
        VStack(spacing: 8) {
            Canvas { ctx, size in
                let inner = CGSize(width: size.width - 14, height: size.height - 14)
                ctx.translateBy(x: 7, y: 7)
                if let target = display.targetF {
                    let y = HeatTraceGeometry.point(HeatSample(t: 0, f: target), in: inner, span: span, low: range.low, high: range.high).y
                    var line = Path()
                    line.move(to: CGPoint(x: 0, y: y))
                    line.addLine(to: CGPoint(x: inner.width, y: y))
                    ctx.stroke(line, with: .color(Theme.ink3.opacity(0.8)), style: StrokeStyle(lineWidth: 1, dash: [3, 5]))
                }
                guard let last = samples.last else { return }
                var glow = ctx
                glow.addFilter(.shadow(color: tint.opacity(0.8), radius: 6))
                if samples.count > 1 {
                    glow.stroke(HeatTraceGeometry.path(samples, in: inner, span: span, low: range.low, high: range.high),
                                with: .color(tint), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                }
                let dot = HeatTraceGeometry.point(last, in: inner, span: span, low: range.low, high: range.high)
                glow.fill(Path(ellipseIn: CGRect(x: dot.x - 5.5, y: dot.y - 5.5, width: 11, height: 11)), with: .color(.white))
            }
            .frame(height: 112)
            HStack {
                Text(samples.count > 1 ? "Measured · \(clockText(Int(elapsed)))" : "Waiting for the first readings")
                    .foregroundStyle(Theme.ink2)
                Spacer()
                Text("Target \(tempText(display.targetF, units))°").foregroundStyle(Theme.ink3)
            }
            .font(.rig(13)).monospacedDigit()
            .padding(.horizontal, 6)
        }
        .accessibilityHidden(true)
    }
}

/// A finished session's trace, small enough for a list row.
struct TraceSparkline: View {
    let entry: SessionEntry

    var body: some View {
        let samples = entry.trace
        let span = Double(samples.last?.t ?? 1)
        let range = HeatTraceGeometry.range(samples, target: entry.targetF)
        Canvas { ctx, size in
            let inner = CGSize(width: size.width - 4, height: size.height - 4)
            ctx.translateBy(x: 2, y: 2)
            if let target = entry.targetF {
                let y = HeatTraceGeometry.point(HeatSample(t: 0, f: target), in: inner, span: span, low: range.low, high: range.high).y
                var line = Path()
                line.move(to: CGPoint(x: 0, y: y))
                line.addLine(to: CGPoint(x: inner.width, y: y))
                ctx.stroke(line, with: .color(Theme.faint), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
            }
            ctx.stroke(HeatTraceGeometry.path(samples, in: inner, span: span, low: range.low, high: range.high),
                       with: .color(Theme.heatInk(Double(entry.targetF ?? 450))), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
        }
        .frame(width: 58, height: 26)
        .accessibilityHidden(true)
    }
}
