import Foundation
import Observation
import RigKit

/// What the rig told us last time, shown while it resends everything on
/// connect (about six seconds on a real Switch 2).
struct RigSnapshot: Codable, Equatable {
    var name: String?
    var presets: [Switch2.Preset]
    var activePreset: Int?
    var serialNumber: String?
    var modelName: String?
    var firmware: Switch2.Firmware?
    var analytics: Switch2.Analytics

    init(_ s: Switch2.State) {
        name = s.name
        presets = s.presets
        activePreset = s.status?.activePreset ?? s.activePreset
        serialNumber = s.serialNumber
        modelName = s.modelName
        firmware = s.firmware
        analytics = s.analytics
    }

    /// Live values win; anything the rig hasn't resent yet comes from here.
    /// Status is never filled in: an old temperature would be wrong.
    func underlay(_ live: Switch2.State) -> Switch2.State {
        var m = live
        m.name = live.name ?? name
        m.activePreset = live.activePreset ?? activePreset
        m.serialNumber = live.serialNumber ?? serialNumber
        m.modelName = live.modelName ?? modelName
        // 0.4.2 could save the chip's stock text here.
        m.firmware = live.firmware ?? firmware.flatMap { Switch2.Firmware.isVersion($0.device) ? $0 : nil }
        if m.analytics == Switch2.Analytics() { m.analytics = analytics }
        for (i, old) in presets.enumerated() where m.presets.indices.contains(i) {
            if m.presets[i].fahrenheit == nil { m.presets[i].fahrenheit = old.fahrenheit; m.presets[i].celsius = old.celsius }
            if m.presets[i].holdSeconds == nil { m.presets[i].holdSeconds = old.holdSeconds }
            if m.presets[i].profile == nil { m.presets[i].profile = old.profile; m.presets[i].curve = old.curve }
        }
        return m
    }
}

/// A command went out but the rig's own status never confirmed it.
enum RigCommandError: Error, Equatable {
    case startNotConfirmed
    case stopNotConfirmed
    case saveNotConfirmed
}

/// Main-actor view of the Switch 2. Survives reconnects: each new link
/// attaches a fresh `Switch2Device`, and the screens keep reading from here.
@MainActor @Observable
final class Switch2Controller {
    private(set) var device: Switch2Device?
    private(set) var state = Switch2.State()
    private(set) var connected = false
    let advertisedName: String
    var lastError: String?
    /// When the newest status arrived over the current link. Nil until the
    /// rig reports after a connect, so a screen can tell live from remembered.
    private(set) var lastStatusAt: Date?
    /// A start was sent and the rig has not yet reported that it is heating.
    private(set) var isStarting = false
    /// A stop was sent and the rig has not yet reported that it stopped.
    private(set) var isStopping = false

    /// The added time asked for last, while the rig has not reported it.
    @ObservationIgnored private var asked: (steps: Int, until: Date)?

    private let log: SessionLog
    private let liveActivity = LiveActivityController()
    private var task: Task<Void, Never>?
    private let remembers: Bool
    private var snapshot: RigSnapshot?
    /// `lastError` is the "start not confirmed" message; cleared if the rig starts after all.
    private var unconfirmedStart = false
    private static let snapshotKey = "rigs.lastState"

    /// `remembers` saves what the rig reports and shows it on the next
    /// connect until the rig resends it. The simulated rig doesn't.
    init(name: String, log: SessionLog, remembers: Bool = false) {
        advertisedName = name
        self.log = log
        self.remembers = remembers
        if remembers, let data = UserDefaults.standard.data(forKey: Self.snapshotKey) {
            snapshot = try? JSONDecoder().decode(RigSnapshot.self, from: data)
            if let snapshot { state = snapshot.underlay(state).followingCurves }
        }
    }

    /// Forgetting the rig drops what we saved about it.
    static func forgetSnapshot() {
        UserDefaults.standard.removeObject(forKey: snapshotKey)
    }

    /// Starts listening to a newly connected device. Call before `device.connect()`.
    func attach(_ device: Switch2Device) {
        task?.cancel()
        self.device = device
        connected = true
        lastError = nil
        // The status from the last link is history. Nothing counts as live,
        // and nothing can be commanded, until this link reports for itself.
        state.status = nil
        lastStatusAt = nil
        isStarting = false
        isStopping = false
        task = Task { [weak self] in
            for await s in device.updates {
                guard let self else { return }
                apply(s, from: device)
            }
        }
    }

    func markDisconnected() {
        connected = false
        isStarting = false
        isStopping = false
        liveActivity.linkLost()
        log.linkLost()
    }

    /// The rig is being forgotten: stop listening and take the Live Activity
    /// down, since nothing will update it again.
    func shutDown() {
        task?.cancel()
        task = nil
        connected = false
        isStarting = false
        isStopping = false
        liveActivity.dismiss()
        log.linkLost()
    }

    private func apply(_ s: Switch2.State, from source: Switch2Device) {
        guard source === device else { return }
        // What the rig sent is kept as it is; screens, log and Live Activity get the curves' own numbers.
        let raw = s
        let s = (raw.initialDumpComplete ? raw : snapshot?.underlay(raw) ?? raw).followingCurves
        state = s
        if raw.initialDumpComplete, remembers { save(raw) }
        // After a drop the device reports its last state once more; that's
        // stale, so keep the Live Activity on "Reconnecting…".
        guard let status = s.status, connected else { return }
        lastStatusAt = .now
        if !status.sessionActive || status.sessionExtend == asked?.steps { asked = nil }
        if status.sessionActive {
            isStarting = false
            if unconfirmedStart { lastError = nil; unconfirmedStart = false }
        } else {
            isStopping = false
        }
        liveActivity.update(s, rigName: name)
        let p = s.activePresetSettings
        log.track(.init(
            heating: status.sessionActive,
            fahrenheit: status.temperatureFahrenheit,
            secondsRemaining: status.sessionSecondsRemaining,
            targetF: p?.fahrenheit,
            profile: p?.profile?.name,
            holdSeconds: p?.holdSeconds,
            preset: Switch2.Limits.userPresets.contains(status.activePreset) ? status.activePreset : nil,
            extended: status.sessionExtend > 0,
            shiftF: s.sessionShift
        ))
    }

    private func save(_ s: Switch2.State) {
        let fresh = RigSnapshot(s)
        guard fresh != snapshot else { return }
        snapshot = fresh
        UserDefaults.standard.set(try? JSONEncoder().encode(fresh), forKey: Self.snapshotKey)
    }

    // MARK: Derived

    var name: String { state.name ?? advertisedName }
    var status: Switch2.Status? { state.status }
    var isReady: Bool { connected && status != nil }
    var isHeating: Bool { status?.sessionActive ?? false }
    var temperatureF: Int? { status?.temperatureFahrenheit }
    var activeIndex: Int { status?.activePreset ?? state.activePreset ?? 1 }
    var activePreset: Switch2.Preset? { state.activePresetSettings }
    /// The active preset with what + and − on the rig have done to this session.
    var runningPreset: Switch2.Preset? { state.runningPreset }
    var userPresets: [Switch2.Preset] { Array(state.presets[1...5]) }
    var extend: Int { status?.sessionExtend ?? 0 }

    /// Preset indexes from coolest to hottest.
    var presetsByTemperature: [Int] {
        (1...5).sorted { a, b in
            let fa = state.presets[a].fahrenheit ?? 0, fb = state.presets[b].fahrenheit ?? 0
            return fa != fb ? fa < fb : a < b
        }
    }

    // MARK: Commands

    private func run(_ label: String, _ op: @escaping @Sendable (Switch2Device) async throws -> Void) {
        guard let device else { return }
        Task {
            do {
                try await op(device)
                lastError = nil
            } catch {
                lastError = "\(label): \(Self.describe(error))"
                Diagnostics.shared.record(.error, "\(label) failed: \(error)")
            }
        }
    }

    private func note(_ action: String) { Diagnostics.shared.record(.app, action) }

    func startSession() {
        note("tap: start session")
        Task { try? await startAndConfirm() }
    }

    func stopSession() {
        note("tap: stop session")
        Task { try? await stopAndConfirm() }
    }

    /// Sends one start and returns once the rig reports that it is heating.
    /// Never sent twice: a start the rig did not confirm is an error to show,
    /// not something to retry behind the user's back.
    func startAndConfirm() async throws {
        do {
            guard let device, connected else { throw RigKitError.notConnected }
            isStarting = true
            defer { isStarting = false }
            try await device.startSession()
            guard try await wait(seconds: 6, on: device, until: { self.isHeating }) else {
                throw RigCommandError.startNotConfirmed
            }
            lastError = nil
        } catch {
            unconfirmedStart = error as? RigCommandError == .startNotConfirmed
            lastError = "Start: \(Self.describe(error))"
            Diagnostics.shared.record(.error, "Start failed: \(error)")
            throw error
        }
    }

    /// Sends a stop and returns only once the rig itself reports the heat
    /// off. If it has not after 3 s the stop is sent once more; if it still
    /// has not, this throws and the screens keep showing it as heating.
    func stopAndConfirm() async throws {
        do {
            guard let device, connected else { throw RigKitError.notConnected }
            log.stopRequested()
            isStopping = true
            defer { isStopping = false }
            for attempt in 1...2 {
                try await device.stopSession()
                // Only a status that says "off" counts. No status at all is not a stop.
                if try await wait(seconds: 3, on: device, until: { self.status?.sessionActive == false }) {
                    lastError = nil
                    return
                }
                if attempt == 1 { Diagnostics.shared.record(.error, "stop not confirmed after 3 s; sending it again") }
            }
            throw RigCommandError.stopNotConfirmed
        } catch {
            lastError = "Stop: \(Self.describe(error))"
            Diagnostics.shared.record(.error, "Stop failed: \(error)")
            throw error
        }
    }

    /// Polls a condition fed by the rig's status. False on timeout; throws
    /// if the link drops, because then nothing can confirm anything.
    private func wait(seconds: Double, on device: Switch2Device, until done: () -> Bool) async throws -> Bool {
        let deadline = Date.now.addingTimeInterval(seconds)
        while true {
            // The link is checked first: after a drop, what `done` reads is history.
            guard connected, self.device === device else { throw RigKitError.notConnected }
            if done() { return true }
            guard Date.now < deadline else { return false }
            try await Task.sleep(for: .milliseconds(100))
        }
    }
    /// Adds or takes off 10 s. The rig wants the total, so a second tap
    /// counts from the first one even before the rig has reported it.
    func addTime(_ change: Int) { Task { try? await changeTime(change) } }

    /// Returns the total it asked for, in steps of 10 s. Used by the buttons
    /// here and by the Lock Screen and Siri.
    @discardableResult
    func changeTime(_ change: Int) async throws -> Int {
        // Never below what is already on the rig: a cap must not take time off.
        let steps = max(0, min(max(maxExtend, extendBase), extendBase + change))
        guard steps != extendBase else { return steps }
        note("tap: extend to \(steps)")
        asked = (steps, Date.now.addingTimeInterval(3))
        do {
            guard let device, connected else { throw RigKitError.notConnected }
            try await device.extendSession(steps: steps)
            lastError = nil
        } catch {
            if asked?.steps == steps { asked = nil }
            lastError = "\(change > 0 ? "Add" : "Remove") time: \(Self.describe(error))"
            Diagnostics.shared.record(.error, "Extend failed: \(error)")
            throw error
        }
        return steps
    }

    /// The most this session can have added.
    var maxExtend: Int { Switch2.Limits.extendSteps(hold: activePreset?.holdSeconds ?? 30) }

    private var extendBase: Int {
        if let asked, Date.now < asked.until, isHeating { return asked.steps }
        return extend
    }
    func selectPreset(_ i: Int) { note("tap: preset \(i)"); run("Preset") { try await $0.setActivePreset(i) } }
    func setLightMode(_ code: UInt8) { run("Light mode") { try await $0.setLightMode(code) } }
    func setBrightness(_ p: Int) { run("Brightness") { try await $0.setBrightness(p) } }
    func setAutoShutOff(_ m: Int) { run("Auto shut-off") { try await $0.setAutoShutOff(minutes: m) } }
    func setHaptics(_ on: Bool) { run("Haptics") { try await $0.setHapticFeedback(on) } }
    func cleaningAssist(_ on: Bool) { run("Cleaning") { try await $0.setCleaningAssist(on) } }
    func rename(_ n: String) { run("Rename") { try await $0.setDeviceName(n) } }

    /// Runs a command and waits for the write, for Siri and Shortcuts.
    func perform(_ label: String, _ op: @Sendable (Switch2Device) async throws -> Void) async throws {
        guard let device, connected else { throw RigKitError.notConnected }
        do {
            try await op(device)
        } catch {
            Diagnostics.shared.record(.error, "\(label) failed: \(error)")
            throw error
        }
    }

    /// Writes a preset and waits for it, so the editor can show "Saving…".
    /// Returns true only once the rig has reported the preset back with the
    /// new values; on false, `lastError` says why.
    /// The preset is written in several packets a second apart, so a
    /// failure part way can leave it half changed on the rig.
    @discardableResult
    func savePreset(_ p: Switch2.Preset) async -> Bool {
        do {
            guard let device, connected else { throw RigKitError.notConnected }
            try await device.savePreset(p)
            guard await device.confirmPreset(p) else {
                guard connected, self.device === device else { throw RigKitError.notConnected }
                throw RigCommandError.saveNotConfirmed
            }
            lastError = nil
            return true
        } catch {
            lastError = "Save preset: \(Self.describe(error))"
            Diagnostics.shared.record(.error, "Save preset \(p.index) failed: \(error)")
            return false
        }
    }

    static func describe(_ error: any Error) -> String {
        switch error {
        case RigKitError.timeout: "the Switch 2 didn't answer in time."
        case RigKitError.notConnected: "the Switch 2 isn't connected."
        case RigKitError.invalidValue(let v): v
        case RigCommandError.startNotConfirmed: "the Switch 2 hasn't confirmed that it is heating."
        case RigCommandError.saveNotConfirmed: "the Switch 2 hasn't confirmed the change. Check the preset on the rig."
        case RigCommandError.stopNotConfirmed: "the Switch 2 still reports heating. Use the button on the rig."
        default: error.localizedDescription
        }
    }
}
