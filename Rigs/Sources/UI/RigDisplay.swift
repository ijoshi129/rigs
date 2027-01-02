import CoreBluetooth
import Observation
import RigKit
import SwiftUI

/// Formats a Fahrenheit value in the chosen units. Two hyphens when unknown.
func tempText(_ f: Int?, _ units: Units) -> String {
    guard let f else { return "--" }
    return formatTemp(f, units)
}

/// Seconds as `0:18`.
func clockText(_ seconds: Int) -> String {
    let s = max(0, seconds)
    return "\(s / 60):" + String(format: "%02d", s % 60)
}

/// Things the rig's status packets don't say outright, remembered across
/// updates: whether this session has reached its target yet, and how the
/// last one ended. Lives for as long as the main screen does.
@MainActor @Observable
final class SessionMemory {
    enum Ending { case done, stopped }

    private(set) var reachedTarget = false
    private(set) var ending: Ending?
    private var wasActive = false
    /// This app sent a stop during the session that is running.
    private var stopAsked = false

    fileprivate func noteStop(_ asked: Bool) { stopAsked = asked }

    func observe(_ status: Switch2.Status?, targetF: Int?) {
        guard let s = status else { return }
        if s.sessionActive {
            if !wasActive {
                reachedTarget = false
                ending = nil
                stopAsked = false
            }
            // Descent and Valley drop below the target on purpose, so once the
            // hold has begun it stays a hold.
            if let t = targetF, s.temperatureFahrenheit >= t - 5, !reachedTarget { reachedTarget = true }
        } else if wasActive {
            // Only a stop from this app is called a stop. Whether the hold ran
            // out or the rig's own button ended it is not something to guess at.
            ending = stopAsked ? .stopped : reachedTarget ? .done : nil
            reachedTarget = false
            stopAsked = false
        }
        if wasActive != s.sessionActive { wasActive = s.sessionActive }
    }
}

extension SessionMemory {
    /// Follows the controller's `isStopping`. A stop the rig never confirmed
    /// does not count: the session is still running.
    func stopSent(_ sending: Bool, stillHeating: Bool) {
        if sending { noteStop(true) } else if stillHeating { noteStop(false) }
    }
}

/// One value describing what every screen should show about the rig right
/// now. Built from the controller; the views never work the phase out twice.
struct RigDisplay: Equatable {
    enum Link { case live, syncing, reconnecting, offline }
    enum Phase { case idle, heating, holding, cooling }

    /// Below this the glass is safe to call cool.
    static let hotF = 140
    static let lowBattery = 15

    var name = "Switch 2"
    var link = Link.live
    var phase = Phase.idle
    var temperatureF: Int?
    /// Where the session is headed now, with any move made on the rig.
    var targetF: Int?
    /// How far + and − on the rig have moved this session, in °F.
    var shiftF = 0
    var secondsLeft = 0
    var holdTotal = 30
    var extend = 0
    var maxExtend = 6
    var battery: Int?
    var charging = false
    var profile: String?
    var curve: Switch2.HeatingProfile?
    var presetIndex = 1
    var ending: SessionMemory.Ending?
    var error: String?
    /// A start went out and the rig has not confirmed it yet.
    var starting = false
    /// A stop went out and the rig still reports heating.
    var stopping = false
    /// Measured chamber temperature over the running session.
    var trace: [HeatSample] = []
    /// The points of a Custom profile. Empty for the built-in ones.
    var points: [Switch2.CurvePoint] = []

    /// Seconds of the timed part that have run, by the rig's own timer.
    var elapsed: Int { max(0, holdTotal - secondsLeft) }
    /// The timed part of the trace, `t` counted from when the timer started.
    var timed: [HeatSample] { trace.timed(from: shiftF == 0 ? targetF : nil, elapsed: elapsed) }
    /// What the profile is doing: only Steady holds.
    var motion: TimedHeat.Motion {
        let temps = timed.map(\.f)
        let now = temperatureF ?? temps.last ?? targetF ?? 0
        return TimedHeat.motion(curve, now: now, low: min(now, temps.min() ?? now), high: max(now, temps.max() ?? now), elapsed: elapsed, points: points)
    }

    /// A session is running as far as we know.
    var isActive: Bool { phase == .heating || phase == .holding }
    /// The numbers are the last ones heard, not live.
    var isStale: Bool { link == .reconnecting || link == .offline }
    var canCommand: Bool { link == .live }
    var isHot: Bool { (temperatureF ?? 0) >= Self.hotF }
    var batteryIsLow: Bool { (battery ?? 100) <= Self.lowBattery && !charging }

    /// How far from room temperature to the target, 0...1.
    var heatProgress: Double {
        guard let f = temperatureF, let t = targetF, t > 70 else { return 0 }
        return min(1, max(0, Double(f - 70) / Double(t - 70)))
    }

    /// How much of the hold has run, 0...1.
    var holdProgress: Double {
        guard holdTotal > 0 else { return 0 }
        return min(1, max(0, 1 - Double(secondsLeft) / Double(holdTotal)))
    }

    var phaseTitle: String {
        switch link {
        case .syncing: return "Reading the rig"
        case .reconnecting: return isActive ? "Link lost" : "Reconnecting"
        case .offline: return isActive ? "Link lost" : "Disconnected"
        case .live: break
        }
        if stopping, isActive { return "Stopping" }
        if starting, !isActive { return "Starting" }
        switch phase {
        case .idle: return "Ready"
        case .heating: return "Heating"
        case .holding: return motion.word
        case .cooling: return ending == .done ? "Done" : ending == .stopped ? "Stopped" : "Cooling"
        }
    }

    /// The glow, the numeral and the progress line share one color per state.
    func tint(heatColors: Bool = true) -> Color {
        if isStale || link == .syncing { return Theme.ink3 }
        switch phase {
        case .idle: return Theme.accent
        case .heating, .cooling: return heatColors ? Theme.heatInk(Double(temperatureF ?? 300)) : Theme.warning
        case .holding: return heatColors ? Theme.heatInk(Double(temperatureF ?? 500)) : Theme.accent
        }
    }

    /// One spoken sentence for VoiceOver and the status strip.
    func summary(_ units: Units) -> String {
        let temp = temperatureF.map { "\(tempText($0, units)) degrees" }
        switch phase {
        case .heating where !isStale:
            return ["Heating to \(tempText(targetF, units)) degrees", temp.map { "now \($0)" }].compactMap { $0 }.joined(separator: ", ")
        case .holding where !isStale:
            return [motion.word, temp, "\(secondsLeft) seconds left"].compactMap { $0 }.joined(separator: ", ")
        case .cooling where !isStale:
            return [phaseTitle, temp, "still hot"].compactMap { $0 }.joined(separator: ", ")
        default:
            return [phaseTitle, isStale ? temp.map { "last reading \($0)" } : temp].compactMap { $0 }.joined(separator: ", ")
        }
    }
}

extension RigDisplay {
    @MainActor
    init(rig: Switch2Controller, model: AppModel, memory: SessionMemory) {
        name = rig.name
        let s = rig.status
        if !rig.connected {
            link = model.isReconnecting ? .reconnecting : .offline
        } else if s == nil {
            link = .syncing
        }
        let preset = rig.runningPreset
        shiftF = rig.state.sessionShift
        temperatureF = rig.temperatureF
        targetF = preset?.fahrenheit
        profile = preset?.profile?.name
        curve = preset?.profile
        points = curve == .custom ? preset?.curvePoints ?? [] : []
        presetIndex = rig.activeIndex
        extend = rig.extend
        maxExtend = rig.maxExtend
        holdTotal = (preset?.holdSeconds ?? 30) + rig.extend * 10
        secondsLeft = s?.sessionSecondsRemaining ?? 0
        battery = s?.batteryPercent
        charging = s?.charging ?? false
        error = rig.lastError
        ending = memory.ending
        starting = rig.isStarting
        stopping = rig.isStopping
        trace = model.log.current?.trace ?? []
        if let s, s.sessionActive {
            let atTarget = targetF.map { s.temperatureFahrenheit >= $0 - 5 } ?? false
            // The trace remembers it too, for an app relaunched while a profile is below its start.
            let wasAtTarget = targetF.map { t in trace.contains { $0.f >= t - 5 } } ?? false
            // A moved target may never have been met, but a timer that runs says the same.
            let timerRuns = shiftF != 0 && secondsLeft > 0 && secondsLeft < holdTotal - 1
            phase = memory.reachedTarget || atTarget || wasAtTarget || timerRuns ? .holding : .heating
        } else if isHot {
            phase = .cooling
        }
        // The timer can run past the nominal hold on some firmware; never show more than 100%.
        if secondsLeft > holdTotal { holdTotal = secondsLeft }
        #if DEBUG
        applyDebugScene()
        #endif
    }

    #if DEBUG
    /// `-scene <name>`: draw a state the simulator can't be held in.
    @MainActor private mutating func applyDebugScene() {
        switch DebugLaunch.scene {
        case "heating": phase = .heating; temperatureF = 318; link = .live
            trace = DebugLaunch.trace(target: 500, hold: 30, profile: "Descent", upTo: 9)
        case "starting": phase = .idle; link = .live; starting = true
        case "holding", "stopping", "stopfailed":
            phase = .holding; temperatureF = 496; secondsLeft = 18; extend = 1; holdTotal = 40; link = .live
            trace = DebugLaunch.trace(target: 500, hold: 40, profile: "Descent", upTo: 40)
            if let last = trace.last { temperatureF = last.f }
            stopping = DebugLaunch.scene == "stopping"
            if DebugLaunch.scene == "stopfailed" { error = "Stop: the Switch 2 still reports heating. Use the button on the rig." }
        case "ascent", "ascentnew", "ascentearly", "valley", "steady":
            let kind: Switch2.HeatingProfile = DebugLaunch.scene == "valley" ? .valley : DebugLaunch.scene == "steady" ? .steady : .ascent
            let into = DebugLaunch.scene == "ascentearly" ? 3 : 29
            phase = .holding; link = .live; targetF = 415; holdTotal = 70; extend = 0; secondsLeft = 70 - into
            curve = kind; profile = kind.name
            trace = DebugLaunch.trace(target: 415, hold: 70, profile: kind.name, upTo: 18 + into)
            temperatureF = trace.last?.f
        case "shifted":
            phase = .holding; link = .live; targetF = 425; shiftF = 10; holdTotal = 70; extend = 0; secondsLeft = 41
            curve = .ascent; profile = "Ascent"
            trace = DebugLaunch.trace(target: 415, hold: 70, profile: "Ascent", upTo: 47).map { $0.t > 34 ? HeatSample(t: $0.t, f: $0.f + 10) : $0 }
            temperatureF = trace.last?.f
        case "shiftedheating": phase = .heating; temperatureF = 318; link = .live; targetF = 485; shiftF = -15
            trace = DebugLaunch.trace(target: 500, hold: 30, profile: "Descent", upTo: 9)
        case "cycle": applyCycle(DebugClock.shared.t.truncatingRemainder(dividingBy: 22))
        case "done": phase = .cooling; temperatureF = 412; ending = .done; link = .live
        case "stopped": phase = .cooling; temperatureF = 286; ending = .stopped; link = .live
        case "lost": phase = .holding; temperatureF = 488; secondsLeft = 21; link = .reconnecting
        case "lostidle": phase = .idle; link = .reconnecting
        case "offline": phase = .idle; link = .offline
        case "syncing": phase = .idle; temperatureF = nil; battery = nil; link = .syncing
        case "lowbattery": battery = 9; charging = false
        case "charging": battery = 34; charging = true
        case "error": error = "Start: the Switch 2 didn't answer in time."
        default: break
        }
    }

    /// One whole session in 22 seconds: ready, starting, heating, holding, stopping, cooling.
    private mutating func applyCycle(_ t: Double) {
        link = .live; error = nil; ending = nil; extend = 0; holdTotal = 30; targetF = 500; starting = false; stopping = false
        let full = DebugLaunch.trace(target: 500, hold: 30, profile: "Descent")
        switch t {
        case ..<2: phase = .idle; temperatureF = 74; trace = []
        case ..<3.5: phase = .idle; temperatureF = 74; starting = true; trace = []
        case ..<12.5:
            phase = .heating
            trace = Array(full.prefix(1 + Int((t - 3.5) * 2)))
            temperatureF = trace.last?.f
        case ..<18.5:
            phase = .holding
            let into = min(Int(t - 12.5), 5)
            trace = Array(full.prefix(19 + into))
            temperatureF = trace.last?.f
            secondsLeft = 30 - into
            stopping = t >= 17.5
        default:
            phase = .cooling; ending = .stopped; trace = []
            temperatureF = 470 - Int((t - 18.5) * 24)
        }
    }
    #endif
}

// MARK: - Connecting

/// Everything the connect screen can be showing.
enum ConnectPhase: Equatable {
    case idle
    case searching
    case connecting(String)
    /// A remembered rig that is off or out of range.
    case waiting(String)
    case failed(String)
    case bluetoothOff
    case bluetoothDenied
    case unsupported

    var isBusy: Bool {
        switch self {
        case .searching, .connecting: true
        default: false
        }
    }

    var blocksConnect: Bool {
        switch self {
        case .bluetoothOff, .bluetoothDenied, .unsupported: true
        default: isBusy
        }
    }
}

extension AppModel {
    var connectPhase: ConnectPhase {
        #if DEBUG
        switch DebugLaunch.connect {
        case "searching": return .searching
        case "connecting": return .connecting("Switch 2")
        case "waiting": return .waiting("Switch 2")
        case "failed": return .failed("The Switch 2 timed out. Is it on, nearby, and closed in the Dr. Dabber app?")
        case "off": return .bluetoothOff
        case "denied": return .bluetoothDenied
        case "unsupported": return .unsupported
        default: break
        }
        #endif
        switch bluetooth?.bluetoothState {
        case .poweredOff: return .bluetoothOff
        case .unauthorized: return .bluetoothDenied
        case .unsupported: return .unsupported
        default: break
        }
        if let name = connectingTo { return .connecting(name) }
        if isSearching { return .searching }
        if let error { return .failed(error) }
        if let name = reconnectingTo { return .waiting(name) }
        return .idle
    }
}
