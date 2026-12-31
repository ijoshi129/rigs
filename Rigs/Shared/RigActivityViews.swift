import AppIntents
import SwiftUI

/// The Live Activity's views, shared so the app's Debug gallery can render
/// every phase without a running session. The widget wraps them.

typealias ActivityState = RigActivityAttributes.ContentState

extension ActivityState {
    /// 0…1 from where heating started to the target.
    var heatProgress: Double {
        let start = Double(startF ?? 72), target = Double(targetF)
        guard target > start + 1 else { return 1 }
        return min(1, max(0, (Double(temperatureF) - start) / (target - start)))
    }

    var isLive: Bool { phase == .heating || phase == .holding }

    /// Whether the hold can take another 10 s.
    var canExtend: Bool { phase == .holding && (extendSteps ?? 0) < 9 }

    /// What to draw. Content the system has marked stale is drawn as out of
    /// touch: no updates are arriving, so a temperature or a countdown shown
    /// as current would be a guess.
    func shown(isStale: Bool) -> ActivityState {
        guard isStale, isLive else { return self }
        var s = self
        s.phase = .lost
        s.holdEnds = nil
        return s
    }
}

private struct ActivityStaleKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// True when the system marked the Live Activity's content stale: the
    /// app has stopped updating it, which is not the same as reconnecting.
    var rigActivityStale: Bool {
        get { self[ActivityStaleKey.self] }
        set { self[ActivityStaleKey.self] = newValue }
    }
}

/// Heat color that stays readable on the black of the Lock Screen and the
/// Dynamic Island. The app's own ramp starts at slate and deep rust, which
/// all but disappear there; this one runs pale amber, ember orange, gold,
/// white-hot, and never drops below about 9:1 against black.
func activityHeatColor(_ fahrenheit: Int) -> Color {
    let stops: [(Double, (Double, Double, Double))] = [
        (150, (255, 226, 196)),
        (350, (255, 170, 96)),
        (500, (255, 158, 64)),
        (600, (255, 205, 120)),
        (700, (255, 243, 214)),
    ]
    let f = min(max(Double(fahrenheit), stops.first!.0), stops.last!.0)
    for i in 1..<stops.count where f <= stops[i].0 {
        let (f0, c0) = stops[i - 1], (f1, c1) = stops[i]
        let t = (f - f0) / (f1 - f0)
        func mix(_ a: Double, _ b: Double) -> Double { (a + (b - a) * t) / 255 }
        return Color(red: mix(c0.0, c1.0), green: mix(c0.1, c1.1), blue: mix(c0.2, c1.2))
    }
    return Color(red: 1, green: 243.0 / 255, blue: 214.0 / 255)
}

/// The numeral's color in every size: white when cool, the readable heat
/// ramp when hot, grey when the reading is no longer live.
func activityNumeralColor(_ state: ActivityState) -> Color {
    if state.phase == .lost { return Theme.ink2 }
    return state.temperatureF > 150 ? activityHeatColor(state.temperatureF) : Theme.ink
}

func activitySpokenTemp(_ f: Int, _ a: RigActivityAttributes) -> String {
    "\(activityTemp(f, a)) degrees \(a.unitsCelsius ? "Celsius" : "Fahrenheit")"
}

func activityTemp(_ f: Int, _ a: RigActivityAttributes) -> String {
    formatTemp(f, a.unitsCelsius ? .c : .f)
}

/// Lock Screen and banner.
struct ActivityLockScreen: View {
    let attributes: RigActivityAttributes
    let state: ActivityState

    var body: some View {
        HStack(alignment: .center, spacing: 18) {
            ActivityTemperature(state: state, attributes: attributes, size: 56)
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    ActivityStatusLine(state: state, attributes: attributes)
                    Spacer(minLength: 4)
                    ActivityTrailing(state: state, size: 17)
                }
                ActivityBar(state: state)
                HStack {
                    // With two buttons in the row there is only room for the name.
                    Text(state.canExtend ? attributes.rigName : "\(attributes.rigName) · \(attributes.profile)")
                        .font(.geist(12)).foregroundStyle(Theme.ink2).lineLimit(1)
                    Spacer(minLength: 4)
                    if state.canExtend { ActivityExtendButton() }
                    if state.isLive { ActivityStopButton() }
                }
            }
        }
        .padding(18)
        .foregroundStyle(Theme.ink)
    }
}

/// The number, colored by heat; grey while the reading is not live.
struct ActivityTemperature: View {
    let state: ActivityState
    let attributes: RigActivityAttributes
    let size: CGFloat

    private var color: Color { activityNumeralColor(state) }

    var body: some View {
        HStack(alignment: .top, spacing: 2) {
            Text(activityTemp(state.temperatureF, attributes))
                .font(.geist(size, .extraLight)).monospacedDigit()
                .tracking(-size * 0.04)
                .foregroundStyle(color)
                .contentTransition(.numericText(value: Double(state.temperatureF)))
            Text(attributes.unitsCelsius ? "°C" : "°F").font(.geist(size * 0.3, .light)).padding(.top, size * 0.08)
                .foregroundStyle(state.phase == .lost ? Theme.ink2 : Theme.ink)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(state.phase == .lost
            ? "Last reading \(activitySpokenTemp(state.temperatureF, attributes))"
            : activitySpokenTemp(state.temperatureF, attributes))
    }
}

struct ActivityStatusLine: View {
    let state: ActivityState
    let attributes: RigActivityAttributes
    @Environment(\.rigActivityStale) private var stale

    var body: some View {
        let text = switch state.phase {
        case .heating: "Heating to \(activityTemp(state.targetF, attributes))°"
        case .holding: state.motion ?? "Holding"
        case .done: "Done"
        // Stale means the app itself has gone quiet, so it can't promise a reconnect.
        case .lost: stale ? "No signal from rig" : "Reconnecting…"
        }
        Text(text).font(.geist(15)).foregroundStyle(state.phase == .lost ? Theme.ink2 : Theme.ink)
    }
}

/// Countdown while holding; otherwise an icon for the phase.
struct ActivityTrailing: View {
    let state: ActivityState
    let size: CGFloat

    var body: some View {
        if state.phase == .holding, let end = state.holdEnds, end > .now {
            Text(timerInterval: Date.now...end, countsDown: true, showsHours: false)
                .font(.geist(size, .medium)).monospacedDigit()
                .multilineTextAlignment(.trailing)
                .foregroundStyle(Theme.accent)
        } else {
            Image(systemName: icon)
                .font(.system(size: size * 0.9))
                .foregroundStyle(state.phase == .lost ? Theme.ink2 : Theme.accent)
                .accessibilityLabel(label)
        }
    }

    private var label: String {
        switch state.phase {
        case .heating: "Heating"
        case .holding: state.motion ?? "Holding"
        case .done: "Done"
        case .lost: "Not connected"
        }
    }

    private var icon: String {
        switch state.phase {
        case .heating, .holding: "flame"
        case .done: "checkmark"
        case .lost: "antenna.radiowaves.left.and.right.slash"
        }
    }
}

/// Fills while heating, drains over the hold, full when done.
struct ActivityBar: View {
    let state: ActivityState

    var body: some View {
        switch state.phase {
        case .holding:
            if let end = state.holdEnds, end > .now {
                ProgressView(timerInterval: end.addingTimeInterval(-Double(max(state.holdSeconds, 1)))...end, countsDown: true) { EmptyView() } currentValueLabel: { EmptyView() }
                    .progressViewStyle(.linear)
                    .tint(Theme.accent)
            } else {
                line(1)
            }
        case .heating: line(state.heatProgress)
        case .done: line(1)
        case .lost: line(0)
        }
    }

    private func line(_ fraction: Double) -> some View {
        // Theme.line is almost invisible on the island's black.
        Rectangle().fill(Theme.controlBorder).frame(height: 2)
            .overlay(alignment: .leading) {
                GeometryReader { g in
                    Rectangle().fill(Theme.accent).frame(width: g.size.width * fraction)
                        .shadow(color: Theme.accent.opacity(0.6), radius: 3)
                }
            }
            .frame(height: 2)
    }
}

/// Small ring for the compact Dynamic Island while heating.
struct ActivityRing: View {
    let fraction: Double
    var size: CGFloat = 16

    var body: some View {
        ZStack {
            Circle().stroke(Theme.controlBorder, lineWidth: 2.5)
            Circle().trim(from: 0, to: fraction).stroke(Theme.accent, style: StrokeStyle(lineWidth: 2.5, lineCap: .butt))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: size, height: size)
    }
}

/// Compact leading: the temperature.
struct ActivityCompactLeading: View {
    let state: ActivityState
    let attributes: RigActivityAttributes

    var body: some View {
        Text(activityTemp(state.temperatureF, attributes) + "°")
            .font(.geist(15, .medium)).monospacedDigit()
            .foregroundStyle(activityNumeralColor(state))
            .accessibilityLabel(activitySpokenTemp(state.temperatureF, attributes))
    }
}

/// Minimal Dynamic Island: the temperature, or a no-link icon.
struct ActivityMinimal: View {
    let state: ActivityState
    let attributes: RigActivityAttributes

    var body: some View {
        if state.phase == .lost {
            Image(systemName: "antenna.radiowaves.left.and.right.slash").foregroundStyle(Theme.ink2)
                .accessibilityLabel("Not connected")
        } else {
            Text(activityTemp(state.temperatureF, attributes))
                .font(.geist(13, .medium)).monospacedDigit()
                .foregroundStyle(activityNumeralColor(state))
                .accessibilityLabel(activitySpokenTemp(state.temperatureF, attributes))
        }
    }
}

/// Compact trailing: countdown when holding, ring while heating.
struct ActivityCompactTrailing: View {
    let state: ActivityState

    var body: some View {
        switch state.phase {
        case .heating: ActivityRing(fraction: state.heatProgress)
        case .holding, .done, .lost: ActivityTrailing(state: state, size: 15).frame(maxWidth: 44)
        }
    }
}

/// Stops the session from the Lock Screen or Dynamic Island.
struct ActivityStopButton: View {
    var body: some View {
        Button(intent: StopSessionIntent()) {
            HStack(spacing: 6) {
                Rectangle().frame(width: 8, height: 8)
                Text("Stop").font(.geist(13, .medium))
            }
            .foregroundStyle(Theme.accent)
            .padding(.horizontal, 12)
            .frame(height: 28)
            .overlay(Rectangle().strokeBorder(Theme.accent.opacity(0.6), lineWidth: 1))
            .fixedSize()
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Stop heating")
    }
}

/// Adds 10 seconds to the hold from the Lock Screen or Dynamic Island.
struct ActivityExtendButton: View {
    var body: some View {
        Button(intent: ExtendSessionIntent()) {
            Text("+10 s").font(.geist(13, .medium)).monospacedDigit()
                .foregroundStyle(Theme.ink)
                .padding(.horizontal, 10)
                .frame(height: 28)
                .overlay(Rectangle().strokeBorder(Theme.controlBorder, lineWidth: 1))
                .fixedSize()
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Add 10 seconds")
    }
}

/// Expanded Dynamic Island, bottom region.
struct ActivityExpandedBottom: View {
    let attributes: RigActivityAttributes
    let state: ActivityState

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                ActivityStatusLine(state: state, attributes: attributes)
                Spacer(minLength: 4)
                if state.canExtend { ActivityExtendButton() }
                if state.isLive { ActivityStopButton() }
            }
            ActivityBar(state: state)
        }
    }
}
