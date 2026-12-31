#if DEBUG
import SwiftUI

/// Every Live Activity phase, for screenshots: `-open activity` (heating,
/// holding), `-open activity2` (reconnecting, done) and `-open activity3`
/// (a holding activity the system has marked stale).
/// The system draws the real containers; these frames only approximate them.
struct ActivityGallery: View {
    private let a = RigActivityAttributes(rigName: "Zuko", profile: "Descent", unitsCelsius: false)

    /// Drawn as the widget draws content the system calls stale.
    private var stale: Bool { DebugLaunch.open == "activity3" }

    private var samples: [(String, ActivityState)] {
        let holding = ActivityState(phase: .holding, temperatureF: 498, targetF: 500, holdEnds: .now.addingTimeInterval(18), holdSeconds: 30, startF: 71)
        if stale {
            return [("Stale: no updates arriving", holding.shown(isStale: true)), ("The same content while live", holding)]
        }
        let all: [(String, ActivityState)] = [
            ("Heating", .init(phase: .heating, temperatureF: 318, targetF: 500, holdEnds: nil, holdSeconds: 30, startF: 71)),
            ("Holding", .init(phase: .holding, temperatureF: 498, targetF: 500, holdEnds: .now.addingTimeInterval(18), holdSeconds: 30, startF: 71, motion: "Easing down")),
            ("Reconnecting", .init(phase: .lost, temperatureF: 498, targetF: 500, holdEnds: nil, holdSeconds: 30, startF: 71)),
            ("Done", .init(phase: .done, temperatureF: 487, targetF: 500, holdEnds: nil, holdSeconds: 30, startF: 71)),
        ]
        return DebugLaunch.open == "activity2" ? Array(all.suffix(2)) : Array(all.prefix(2))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(Array(samples.enumerated()), id: \.offset) { i, sample in
                    let name = sample.0, s = sample.1
                    Text(name.uppercased()).font(.geist(11)).tracking(1.2).foregroundStyle(Theme.ink3)
                    HStack(spacing: 10) {
                        pill { ActivityCompactLeading(state: s, attributes: a) } trailing: { ActivityCompactTrailing(state: s) }
                    }
                    ActivityLockScreen(attributes: a, state: s)
                        .environment(\.rigActivityStale, stale && i == 0)
                        .background(Theme.background)
                        .clipShape(RoundedRectangle(cornerRadius: 22))
                    island(s)
                        .environment(\.rigActivityStale, stale && i == 0)
                }
            }
            .padding(16)
        }
        .background(Color(hex: 0x2A2D33))
    }

    private func pill<L: View, T: View>(@ViewBuilder _ leading: () -> L, @ViewBuilder trailing: () -> T) -> some View {
        HStack {
            leading()
            Spacer(minLength: 90)
            trailing()
        }
        .padding(.horizontal, 14)
        .frame(width: 250, height: 37)
        .background(Capsule().fill(.black))
        .frame(maxWidth: .infinity)
    }

    private func island(_ s: ActivityState) -> some View {
        VStack(spacing: 10) {
            HStack {
                ActivityTemperature(state: s, attributes: a, size: 40)
                Spacer()
                ActivityTrailing(state: s, size: 22)
            }
            ActivityExpandedBottom(attributes: a, state: s)
        }
        .padding(.horizontal, 24).padding(.vertical, 18)
        .foregroundStyle(Theme.ink)
        .background(RoundedRectangle(cornerRadius: 44).fill(.black))
    }
}
#endif
