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

/// The warm-up drawn as it happens: the climb toward the temperature the
/// session starts at. `TimedGraph` takes over once it gets there.
struct HeatTrace: View {
    let display: RigDisplay
    let tint: Color
    @AppStorage(Prefs.units) private var units: Units = .f

    var body: some View {
        let samples = display.trace
        let elapsed = Double(samples.last?.t ?? 0)
        // Room on the right, so the line grows across the box instead of rescaling under it.
        let span = max(elapsed * 1.15, 30)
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
                Text(samples.count > 1 ? "Warming up · \(clockText(Int(elapsed)))" : "Waiting for the first readings")
                    .foregroundStyle(Theme.ink2)
                Spacer()
                Text("\(display.curve == .steady ? "Target" : "Starts at") \(tempText(display.targetF, units))°").foregroundStyle(Theme.ink3)
            }
            .font(.rig(13)).monospacedDigit()
            .padding(.horizontal, 6)
        }
        .accessibilityHidden(true)
    }
}

/// The timed part of a session: solid is what the chamber has done, the dot
/// is now, dotted is where the profile is expected to go. Time runs along
/// the bottom and real temperatures up the side.
struct TimedGraph: View {
    let display: RigDisplay
    let tint: Color
    let forecast: TimedHeat.Forecast?
    @AppStorage(Prefs.units) private var units: Units = .f

    private var ahead: [HeatSample] {
        guard let forecast, let now = display.temperatureF else { return [] }
        return TimedHeat.ahead(forecast, now: now, start: display.targetF ?? now, elapsed: display.elapsed, total: display.holdTotal)
    }

    /// Whole tens in the shown unit, at least forty apart, so the scale rarely moves and noise stays small.
    private func scale(_ samples: [HeatSample]) -> (low: Int, high: Int) {
        let f = samples.map(\.f) + [display.targetF].compactMap { $0 }
        let shown = f.compactMap { Int(tempText($0, units)) }
        guard let least = shown.min(), let most = shown.max() else { return (0, 40) }
        var low = Int((Double(least - 4) / 10).rounded(.down)) * 10
        var high = Int((Double(most + 4) / 10).rounded(.up)) * 10
        while high - low < 40 { if (high - low) % 20 == 0 { high += 10 } else { low -= 10 } }
        return (low, high)
    }

    private var caption: String {
        switch forecast {
        case let .recorded(line): "Dotted: last time, it ended at \(tempText(line.last?.f, units))°"
        case .rough: "Dotted: a rough guess until one full session"
        case .known: display.curve == .custom ? "Dotted: your curve" : "Dotted: your set temperature"
        case nil: "Solid: measured so far"
        }
    }

    var body: some View {
        let done = display.timed
        let ahead = ahead
        let scale = scale(done + ahead)
        let total = Double(max(1, display.holdTotal))
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .trailing) {
                    Text("\(scale.high)°")
                    Spacer(minLength: 0)
                    Text("\(scale.low)°")
                }
                .frame(minWidth: 36, alignment: .trailing)
                Canvas { ctx, size in
                    func at(_ s: HeatSample) -> CGPoint {
                        let shown = units == .f ? Double(s.f) : Double(s.f - 32) * 5 / 9
                        let x = min(1, max(0, Double(s.t) / total))
                        let y = (shown - Double(scale.low)) / Double(scale.high - scale.low)
                        // Inset so the dot is never cut by the edge.
                        return CGPoint(x: 7 + x * (size.width - 14), y: 8 + (1 - min(1, max(0, y))) * (size.height - 16))
                    }
                    func line(_ samples: [HeatSample]) -> Path {
                        var p = Path()
                        p.addLines(samples.map(at))
                        return p
                    }
                    for y in [8, size.height - 8] {
                        var rule = Path()
                        rule.move(to: CGPoint(x: 0, y: y)); rule.addLine(to: CGPoint(x: size.width, y: y))
                        ctx.stroke(rule, with: .color(Theme.ink3.opacity(0.35)), lineWidth: 1)
                    }
                    ctx.stroke(line(ahead), with: .color(Theme.ink2), style: StrokeStyle(lineWidth: 2.5, lineCap: .round, dash: [0.5, 7]))
                    guard let last = done.last else { return }
                    var glow = ctx
                    glow.addFilter(.shadow(color: tint.opacity(0.8), radius: 6))
                    if done.count > 1 {
                        glow.stroke(line(done), with: .color(tint), style: StrokeStyle(lineWidth: 3.5, lineCap: .round, lineJoin: .round))
                    }
                    let dot = at(last)
                    glow.fill(Path(ellipseIn: CGRect(x: dot.x - 6, y: dot.y - 6, width: 12, height: 12)), with: .color(.white))
                }
            }
            .frame(height: 108)
            HStack {
                Text("0:00")
                Spacer()
                Text(clockText(display.holdTotal / 2))
                Spacer()
                Text(clockText(display.holdTotal))
            }
            .padding(.leading, 44)
            Text(caption).foregroundStyle(Theme.ink2).padding(.top, 2).fixedSize(horizontal: false, vertical: true)
        }
        .font(.rig(13)).monospacedDigit().foregroundStyle(Theme.ink2)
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
