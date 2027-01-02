import Foundation

/// What a heating profile does during the timed part of a session: the part
/// after the chamber reaches the preset's temperature, while the rig's timer
/// runs. The preset's temperature is where a profile starts, not where it
/// is trying to stay; only Steady stays there.
///
/// The rig reports neither the end temperature of its built-in profiles nor
/// their exact shape. So a forecast is one of three things: the points of a
/// Custom curve, a recording of the same preset from last time, or a rough
/// shape scaled to what this session has done so far.
public enum TimedHeat {
    /// Which way the chamber is going.
    public enum Motion: String, Codable, Sendable {
        case holding, rising, falling

        /// "Easing down" and not "Cooling": the heater is still on, and
        /// "Cooling" is what the app says once it is off.
        public var word: String {
            switch self {
            case .holding: "Holding"
            case .rising: "Rising"
            case .falling: "Easing down"
            }
        }
    }

    /// Valley and Hill have turned once they are this far back from their
    /// lowest or highest reading, so sensor noise does not flip the word.
    static let turnF = 4

    /// Which way the profile is going, from the lowest and highest readings
    /// of the timed part. A Custom curve is read off its own points.
    public static func motion(_ profile: Switch2.HeatingProfile?, now: Int, low: Int, high: Int,
                              elapsed: Int = 0, points: [Switch2.CurvePoint] = []) -> Motion {
        switch profile {
        case .steady, nil: return .holding
        case .ascent: return .rising
        case .descent: return .falling
        case .valley: return now - low >= turnF ? .rising : .falling
        case .hill: return high - now >= turnF ? .falling : .rising
        case .custom:
            guard points.count > 1 else { return .holding }
            let step = value(points, at: Double(elapsed) + 3) - value(points, at: Double(elapsed))
            return step >= 1 ? .rising : step <= -1 ? .falling : .holding
        }
    }

    // MARK: Forecast

    public enum Forecast: Equatable, Sendable {
        /// The points of a Custom curve, or a Steady hold.
        case known([HeatSample])
        /// The same preset, recorded earlier. `t` is seconds into the timed part.
        case recorded([HeatSample])
        /// Nothing to go on but the profile's shape.
        case rough(Switch2.HeatingProfile)

        /// The same forecast for a session moved by + and − on the rig.
        public func shifted(by shift: Int) -> Forecast {
            func move(_ line: [HeatSample]) -> [HeatSample] { line.map { HeatSample(t: $0.t, f: $0.f + shift) } }
            return switch self {
            case let .known(line): .known(move(line))
            case let .recorded(line): .recorded(move(line))
            case .rough: self
            }
        }
    }

    public static func forecast(_ preset: Switch2.Preset, history: [SessionRecord]) -> Forecast? {
        guard let profile = preset.profile, let target = preset.fahrenheit, let seconds = preset.holdSeconds, seconds > 0 else { return nil }
        if profile == .steady { return .known([HeatSample(t: 0, f: target), HeatSample(t: seconds, f: target)]) }
        if profile == .custom {
            let points = preset.curvePoints.sorted { $0.seconds < $1.seconds }
            return points.count > 1 ? .known(points.map { HeatSample(t: $0.seconds, f: $0.fahrenheit) }) : nil
        }
        for e in history where e.targetF == target && e.profile == profile.name && e.holdSeconds == seconds && !e.extended && e.shiftF == nil {
            // Only a session that ran its full time shows where the profile ends.
            let run = e.timedTrace
            if let last = run.last, run.count > 4, last.t >= seconds * 9 / 10 { return .recorded(run) }
        }
        return .rough(profile)
    }

    /// What is still to come, from `now` at `elapsed` seconds to `total`.
    /// It starts at the current reading, and a recording's difference from it
    /// fades out by the end.
    public static func ahead(_ forecast: Forecast, now: Int, start: Int, elapsed: Int, total: Int) -> [HeatSample] {
        guard total > elapsed else { return [] }
        let from = Double(elapsed), span = Double(total - elapsed)
        let steps = min(40, max(2, total - elapsed))
        let at = (0...steps).map { from + span * Double($0) / Double(steps) }
        switch forecast {
        case let .known(line), let .recorded(line):
            let gap = Double(now) - value(line, at: from)
            return at.map { HeatSample(t: Int($0.rounded()), f: Int((value(line, at: $0) + gap * (1 - ($0 - from) / span)).rounded())) }
        case let .rough(profile):
            let done = shape(profile, from / Double(total))
            // Far enough in, this session's own pace says how big the swing is.
            let measured = abs(done) >= 0.2 ? Double(now - start) / done : nominalSwing
            let swing = min(120, max(10, measured))
            return at.map { HeatSample(t: Int($0.rounded()), f: Int((Double(now) + swing * (shape(profile, $0 / Double(total)) - done)).rounded())) }
        }
    }

    /// A first guess at how far a profile moves, in °F. Only ever drawn as rough.
    static let nominalSwing = 40.0

    /// The profile's direction over the timed part (`x` 0 to 1), as a share of its swing.
    static func shape(_ profile: Switch2.HeatingProfile, _ x: Double) -> Double {
        let x = min(1, max(0, x))
        return switch profile {
        case .ascent: x
        case .descent: -x
        case .valley: -sin(x * .pi)
        case .hill: sin(x * .pi)
        case .steady, .custom: 0
        }
    }

    static func value(_ points: [Switch2.CurvePoint], at t: Double) -> Double {
        value(points.sorted { $0.seconds < $1.seconds }.map { HeatSample(t: $0.seconds, f: $0.fahrenheit) }, at: t)
    }

    /// Straight lines between samples, flat outside them.
    static func value(_ line: [HeatSample], at t: Double) -> Double {
        guard let first = line.first, let last = line.last else { return 0 }
        if t <= Double(first.t) { return Double(first.f) }
        if t >= Double(last.t) { return Double(last.f) }
        for (a, b) in zip(line, line.dropFirst()) where t <= Double(b.t) {
            let w = b.t > a.t ? (t - Double(a.t)) / Double(b.t - a.t) : 1
            return Double(a.f) + Double(b.f - a.f) * w
        }
        return Double(last.f)
    }
}

extension SessionRecord {
    /// The trace from the moment the chamber reached the target, with `t`
    /// counted from there. Empty if it never got there, or if the app joined
    /// too late to have seen it.
    public var timedTrace: [HeatSample] {
        guard !joinedLate, let targetF, let i = trace.firstIndex(where: { $0.f >= targetF + min(0, shiftF ?? 0) - 5 }) else { return [] }
        return trace[i...].map { HeatSample(t: $0.t - trace[i].t, f: $0.f) }
    }
}

extension Array where Element == HeatSample {
    /// The timed part of a running session. The rig's timer decides where
    /// "now" is, so the line always agrees with the countdown. Without a
    /// target to look for, the timer also says where it began.
    public func timed(from target: Int?, elapsed: Int) -> [HeatSample] {
        guard let last else { return [] }
        var begin = target.map { t in firstIndex { $0.f >= t - 5 } ?? 0 } ?? firstIndex { last.t - $0.t <= elapsed } ?? 0
        // The last few degrees of the climb would draw as a notch.
        if let target {
            var skipped = 0
            while skipped < 3, begin < count - 1, self[begin].f < target, self[begin + 1].f > self[begin].f { begin += 1; skipped += 1 }
        }
        return self[begin...].map { HeatSample(t: Swift.max(0, elapsed - (last.t - $0.t)), f: $0.f) }
    }
}
