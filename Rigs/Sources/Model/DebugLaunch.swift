import Foundation
import Observation
import RigKit

/// Launch arguments for screenshots in Debug builds. Release builds ignore them.
///
/// - `-tab session|presets|lights|history|settings`
/// - `-open connect|help|diagnostics|activity|activity2|preset:2|settings|settingshelp`
/// - `-connect searching|connecting|waiting|failed|off|denied|unsupported`: the connect screen in that state
/// - `-scene starting|heating|holding|stopping|stopfailed|done|stopped|lost|lostidle|syncing|lowbattery|error|ascent|ascentnew|ascentearly|valley|steady|shifted|shiftedheating`:
///   the rig drawn in that state.
///   The controls still talk to the real (or simulated) rig underneath.
///   `-scene cycle` walks through a whole session on a loop, for recording motion.
/// - `-motion arc|squash|stagger|genie|search|check`: loops that one transition
/// - `-edit dirty|saving|failed|custom|customnew`: the preset editor in that state
/// - `-history sample|empty`: a canned session log drawn instead of the saved one
enum DebugLaunch {
    static var open: String? { value(after: "-open") }
    static var tab: Tab? {
        if open == "settings" || open == "settingshelp" { return .settings }
        return value(after: "-tab").flatMap { Tab(rawValue: $0.capitalized) }
    }
    static var presetToEdit: Int? {
        guard let o = open, o.hasPrefix("preset:") else { return nil }
        return Int(o.dropFirst(7))
    }

    static var connect: String? { value(after: "-connect") }
    static var showsConnect: Bool { open == "connect" || open == "help" || connect != nil }
    static var scene: String? { value(after: "-scene") }
    static var motion: String? { value(after: "-motion") }
    /// `-firmware new|current`: a made-up firmware check.
    static var firmware: String? { value(after: "-firmware") }
    static var edit: String? { value(after: "-edit") }
    static var history: String? { value(after: "-history") }
    /// `-scroll bottom` opens the scrolling screens at their end.
    static var scroll: String? { value(after: "-scroll") }

    /// `-intent start|stop|status|preset:N` runs that App Intent command after launch.
    static var intent: RigCommand? {
        switch value(after: "-intent") {
        case "start": .start(preset: nil)
        case "stop": .stop
        case "status": .status
        case let v? where v.hasPrefix("preset:"): Int(v.dropFirst(7)).map { .preset($0) }
        case let v? where v.hasPrefix("start:"): .start(preset: Int(v.dropFirst(6)))
        default: nil
        }
    }

    /// `-history sample|empty`: a canned log shown instead of the saved one.
    /// Nothing is read from or written to the real history.
    static let sampleEntries: [SessionEntry]? = {
        guard let mode = history else { return nil }
        return mode == "sample" ? sampleHistory : []
    }()

    /// A made-up heat trace: the climb, then the profile's shape across the hold.
    static func trace(target: Int, hold: Int, profile: String, upTo end: Int? = nil) -> [HeatSample] {
        let climb = 18
        let total = climb + hold
        func ease(_ t: Double) -> Double { t * t * (3 - 2 * t) }
        return (0...min(end ?? total, total)).map { t in
            if t <= climb {
                let x = Double(t) / Double(climb)
                return HeatSample(t: t, f: Int(74 + Double(target + 3 - 74) * ease(x)))
            }
            let x = Double(t - climb) / Double(max(1, hold))
            let swing: Double
            switch profile {
            case "Descent": swing = -28 * ease(x)
            case "Ascent": swing = 62 * x
            case "Valley": swing = -24 * (0.5 - 0.5 * cos(x * 2 * .pi))
            case "Hill": swing = 22 * (0.5 - 0.5 * cos(x * 2 * .pi))
            default: swing = 0
            }
            return HeatSample(t: t, f: target + 3 + Int(swing) - (t % 3 == 0 ? 1 : 0))
        }
    }

    private static var sampleHistory: [SessionEntry] {
        typealias E = SessionEntry.Ending
        // (days ago, hour, minute, target, profile, hold, extended, ending, preset)
        // A nil ending with no preset is a session logged by the first version: no trace either.
        let rows: [(Int, Int, Int, Int, String, Int, Bool, E?, Int?)] = [
            (0, 21, 40, 500, "Descent", 30, false, .completed, 3),
            (0, 19, 5, 500, "Descent", 30, true, .completed, 3),
            (0, 13, 12, 450, "Steady", 45, false, .stopped, 2),
            (1, 22, 30, 550, "Hill", 30, false, .completed, 4),
            (1, 18, 2, 500, "Descent", 30, false, .linkLost, 3),
            (2, 20, 48, 500, "Descent", 30, false, .early, 3),
            (4, 23, 10, 600, "Ascent", 20, false, .completed, 5),
            (4, 21, 15, 500, "Descent", 30, true, .completed, 3),
            (4, 17, 33, 450, "Valley", 40, false, .completed, 2),
            (4, 12, 1, 500, "Descent", 30, false, nil, nil),
            (5, 20, 20, 500, "Descent", 30, false, nil, nil),
            (6, 19, 44, 550, "Hill", 30, false, nil, nil),
        ]
        let cal = Calendar.current
        let today = cal.startOfDay(for: .now)
        let minutesAgo = [25.0, 160, 380]
        return rows.enumerated().compactMap { i, r in
            // Today's rows sit a little before now so they never land in the future.
            let start: Date? = r.0 == 0
                ? Date.now.addingTimeInterval(-minutesAgo[i] * 60)
                : cal.date(byAdding: .day, value: -r.0, to: today).flatMap { cal.date(bySettingHour: r.1, minute: r.2, second: 0, of: $0) }
            guard let start else { return nil }
            let hold = r.5 + (r.6 ? 10 : 0)
            // Sessions that did not run to the end have a shorter trace.
            let cut: Int? = switch r.7 {
            case .stopped: 31
            case .early: 26
            case .linkLost: 22
            default: nil
            }
            let legacy = r.7 == nil
            let trace = trace(target: r.3, hold: hold, profile: r.4, upTo: cut)
            let seconds = cut ?? 18 + hold
            return SessionEntry(id: UUID(), start: start, end: start.addingTimeInterval(Double(seconds)),
                                targetF: r.3, profile: r.4, holdSeconds: r.5, peakF: trace.map(\.f).max() ?? r.3, extended: r.6,
                                preset: r.8, ending: r.7, heatUpSeconds: legacy ? nil : 17, joinedLate: i == 3,
                                trace: legacy ? [] : trace)
        }
    }

    private static func value(after flag: String) -> String? {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
        return args[i + 1]
        #else
        return nil
        #endif
    }
}

#if DEBUG
/// Time for `-scene cycle` and the `-motion` loops. Reading `t` in a view
/// body makes that view follow the clock.
@MainActor @Observable
final class DebugClock {
    static let shared = DebugClock()
    private(set) var t = 0.0
    @ObservationIgnored private var task: Task<Void, Never>?

    func start() {
        guard task == nil else { return }
        task = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                t += 0.5
            }
        }
    }
}
#endif
