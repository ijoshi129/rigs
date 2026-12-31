import Foundation

/// One connected Switch 2. Owns the transport, keeps `state` current, and
/// paces writes the way the official app does.
///
/// `updates` is a single-consumer stream: read it from one place (the view model).
/// It yields the last known state once more when the link drops, then ends.
/// A device is good for one link; make a new one to reconnect.
public actor Switch2Device {
    public let characteristics: Switch2.Characteristics
    private let transport: any BLETransport

    public private(set) var state = Switch2.State()
    public nonisolated let updates: AsyncStream<Switch2.State>
    private let continuation: AsyncStream<Switch2.State>.Continuation

    private var listener: Task<Void, Never>?
    /// The earliest moment the next write may go out.
    private var nextWrite: ContinuousClock.Instant?
    private var connected = false
    /// A stop was sent and the rig has not yet reported the session off.
    /// The settings packet rewrites every field, so until then no other
    /// change may carry "session on" from an older status and restart the heat.
    private var stopPending = false
    /// A start was sent and the rig has not yet reported that it is heating.
    private var startSentAt: ContinuousClock.Instant?
    private var lastStatusAt: ContinuousClock.Instant?
    /// The timer has been seen going down in this session. Until then a
    /// remaining time of 0 may only mean that it has not started.
    private var countingDown = false
    /// When a setting last went out with "session on" in it.
    private var carriedOnAt: ContinuousClock.Instant?

    /// Added time that went out and that the rig has not reported yet. Until
    /// it does, a packet built from the last status would take it off again.
    private var addedTime: (steps: Int, until: ContinuousClock.Instant)?

    /// A setting waiting for a moment when it can go out without touching the heat.
    private struct Change {
        let id: Int
        let addsTime: Bool
        let deadline: ContinuousClock.Instant
        let apply: @Sendable (inout Switch2.Settings) -> Void
        let done: CheckedContinuation<Void, any Error>
    }
    private var queued: [Change] = []
    private var changeCount = 0

    /// A status older than this says too little about whether the heat is still on.
    static let freshStatus: Duration = .milliseconds(250)
    /// With this many seconds left or fewer, nothing with "session on" goes out.
    static let endingSeconds = 2
    /// How long a change waits for its moment before it fails.
    static let changePatience: Duration = .seconds(6)
    /// A heat that comes back this soon after a setting went out was not asked for.
    static let addedTimePatience: Duration = .seconds(2)
    static let restartWindow: Duration = .seconds(3)

    public init(transport: any BLETransport, characteristics: Switch2.Characteristics = .control) {
        self.transport = transport
        self.characteristics = characteristics
        (updates, continuation) = AsyncStream.makeStream(of: Switch2.State.self, bufferingPolicy: .bufferingNewest(1))
    }

    public var isConnected: Bool { connected }

    // MARK: Connection

    /// Subscribes, syncs the clock, and asks for analytics. The device then
    /// streams its full state; watch `state.initialDumpComplete`.
    public func connect() async throws {
        let stream = try await transport.subscribe(to: characteristics.notify)
        connected = true
        listener = Task { [weak self] in
            for await packet in stream {
                await self?.handle(packet)
            }
            await self?.linkDropped()
        }
        try await send(Switch2.Command.syncClock())
        try await Task.sleep(for: Switch2.Limits.presetGap)
        try await send(Switch2.Command.requestAnalytics())
    }

    public func disconnect() async {
        listener?.cancel()
        listener = nil
        await transport.disconnect()
        linkDropped()
    }

    private func linkDropped() {
        guard connected else { return }
        connected = false
        let waiting = queued
        queued = []
        for c in waiting { c.done.resume(throwing: RigKitError.notConnected) }
        continuation.yield(state)
        continuation.finish()
    }

    private func handle(_ packet: Data) {
        guard let message = Switch2.Message.parse(packet) else { return }
        if case let .status(s) = message { follow(s) }
        state.apply(message)
        continuation.yield(state)
        if case .status = message { flush() }
    }

    /// Keeps track of where the session is. Runs before the status is applied,
    /// so `state.status` is still the one before it.
    private func follow(_ s: Switch2.Status) {
        let now = ContinuousClock.now
        let before = state.status
        lastStatusAt = now
        guard s.sessionActive else {
            stopPending = false
            countingDown = false
            addedTime = nil
            return
        }
        if let before, before.sessionActive {
            if s.sessionSecondsRemaining < before.sessionSecondsRemaining { countingDown = true }
        } else {
            countingDown = false
            // The session was over and is on again, right after a setting that
            // said "on", and nobody pressed Start: that setting did it.
            if before != nil, startSentAt == nil, let sent = carriedOnAt, now - sent < Self.restartWindow {
                undoRestart()
            }
        }
        startSentAt = nil
        if s.sessionExtend == addedTime?.steps { addedTime = nil }
    }

    /// Turns off a heat that a late setting brought back.
    private func undoRestart() {
        carriedOnAt = nil
        stopPending = true
        Task { [weak self] in
            for _ in 1...5 {
                guard let self, await self.sendPendingStop() else { return }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    /// False once there is nothing left to stop.
    private func sendPendingStop() async -> Bool {
        guard connected, stopPending, state.status?.sessionActive == true else { return false }
        try? await send {
            // A start may have been asked for while this waited its turn.
            guard stopPending else { throw NotNow() }
            return try Switch2.Command.settings(currentSettings())
        }
        return true
    }

    // MARK: Writing

    private func send(_ data: Data) async throws {
        try await send { data }
    }

    /// Waits for this write's turn, then builds the packet, so it reflects
    /// the newest status. Each caller reserves its own slot: two commands
    /// issued together still leave the gap between them.
    private func send(_ build: () throws -> Data) async throws {
        guard connected else { throw RigKitError.notConnected }
        let now = ContinuousClock.now
        let slot = max(now, nextWrite ?? now)
        nextWrite = slot + Switch2.Limits.writeGap
        if slot > now { try await Task.sleep(until: slot, clock: .continuous) }
        guard connected else { throw RigKitError.notConnected }
        try await transport.write(try build(), to: characteristics.write, withResponse: false)
    }

    /// Current settings block, from the last status packet.
    private func currentSettings() throws -> Switch2.Settings {
        guard let s = state.status else { throw RigKitError.notConnected }
        var settings = Switch2.Settings(status: s)
        if stopPending { settings.sessionActive = false }
        if let added = addedTime, .now < added.until { settings.sessionExtend = added.steps }
        return settings
    }

    /// The packet's turn came at a moment when it could touch the heat.
    private struct NotNow: Error {}

    /// The rig is about to end the session by itself.
    private var isEnding: Bool {
        guard let s = state.status, s.sessionActive else { return false }
        let left = s.sessionSecondsRemaining
        return left <= Self.endingSeconds && (left > 0 || countingDown)
    }

    /// A packet built now could restart a heat that is ending, or call off one that is starting.
    private var couldTouchHeat: Bool {
        if stopPending { return false }
        if let sent = startSentAt, ContinuousClock.now - sent < Self.changePatience { return true }
        return isEnding
    }

    private var statusIsFresh: Bool {
        lastStatusAt.map { ContinuousClock.now - $0 < Self.freshStatus } ?? false
    }

    /// Changes one or more settings and leaves the heat as it is.
    ///
    /// The packet always says whether the session is on, and the app only
    /// knows that from the last status. During a session a change therefore
    /// goes out right behind a fresh status, and in the last seconds it waits
    /// until the rig has ended the session.
    private func updateSettings(addsTime: Bool = false, _ change: @escaping @Sendable (inout Switch2.Settings) -> Void) async throws {
        guard connected else { throw RigKitError.notConnected }
        _ = try currentSettings()
        if addsTime, isEnding, !stopPending { throw Self.tooLate }
        changeCount += 1
        let id = changeCount
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            queued.append(Change(id: id, addsTime: addsTime, deadline: .now + Self.changePatience, apply: change, done: done))
            Task { [weak self] in
                try? await Task.sleep(for: Self.changePatience)
                await self?.expire(id)
            }
            flush()
        }
    }

    static let tooLate = RigKitError.invalidValue("the session is about to end, so no time was added.")

    private func expire(_ id: Int) {
        guard let i = queued.firstIndex(where: { $0.id == id }) else { return }
        queued.remove(at: i).done.resume(throwing: RigKitError.timeout)
    }

    /// Sends what is waiting, if this is a safe moment for it.
    private func flush() {
        guard !queued.isEmpty, let s = state.status else { return }
        if isEnding, !stopPending {
            let late = queued.filter(\.addsTime)
            queued.removeAll(where: \.addsTime)
            for c in late { c.done.resume(throwing: Self.tooLate) }
        }
        guard !couldTouchHeat, !queued.isEmpty, stopPending || !s.sessionActive || statusIsFresh else { return }
        let batch = queued
        queued = []
        Task { await self.write(batch) }
    }

    /// Writes a batch as one packet, in the order the changes were made.
    private func write(_ batch: [Change]) async {
        var refused: [Int: any Error] = [:]
        do {
            try await send {
                if couldTouchHeat { throw NotNow() }
                var settings = try currentSettings()
                var packet = try Switch2.Command.settings(settings)
                for c in batch {
                    var next = settings
                    c.apply(&next)
                    do { packet = try Switch2.Command.settings(next); settings = next } catch { refused[c.id] = error }
                }
                if refused.count == batch.count { throw refused[batch[0].id]! }
                if settings.sessionActive { carriedOnAt = .now }
                if batch.contains(where: { $0.addsTime && refused[$0.id] == nil }) {
                    addedTime = (settings.sessionExtend, .now + Self.addedTimePatience)
                }
                return packet
            }
            for c in batch {
                if let error = refused[c.id] { c.done.resume(throwing: error) } else { c.done.resume() }
            }
        } catch is NotNow {
            let now = ContinuousClock.now
            for c in batch where c.deadline <= now { c.done.resume(throwing: RigKitError.timeout) }
            queued = batch.filter { $0.deadline > now } + queued
            flush()
        } catch {
            for c in batch { c.done.resume(throwing: refused[c.id] ?? error) }
        }
    }

    // MARK: Session

    /// Only this call ever writes "session on" over a status that says off.
    public func startSession() async throws {
        _ = try currentSettings()
        stopPending = false
        addedTime = nil
        startSentAt = .now
        do {
            try await send {
                var s = try currentSettings()
                // A stop asked for while this waited its turn wins.
                s.sessionActive = !stopPending
                // Like the official app: time added to the last session, and
                // its temperature shift, are not for this one.
                s.sessionExtend = 0
                s.temperatureShift = 0
                return try Switch2.Command.settings(s)
            }
        } catch {
            startSentAt = nil
            throw error
        }
    }

    /// The write going out is not the rig stopping: wait for a status with
    /// `sessionActive == false` before telling anyone it stopped.
    /// Never waits behind other changes.
    public func stopSession() async throws {
        _ = try currentSettings()
        stopPending = true
        startSentAt = nil
        try await send {
            var s = try currentSettings()
            s.sessionActive = false
            return try Switch2.Command.settings(s)
        }
    }

    /// True from a stop being sent until the rig reports the session off.
    public var isStopPending: Bool { stopPending }

    /// Sets the time added to the running hold to `steps` × 10 s in all. 0 to 9. Refused in the last
    /// two seconds, when it could start a new session instead.
    public func extendSession(steps: Int) async throws { try await updateSettings(addsTime: true) { $0.sessionExtend = steps } }

    public func setActivePreset(_ preset: Int) async throws {
        guard Switch2.Limits.userPresets.contains(preset) else { throw RigKitError.invalidValue("preset \(preset)") }
        try await updateSettings { $0.activePreset = preset }
    }

    // MARK: Device settings

    public func setLightMode(_ code: UInt8) async throws { try await updateSettings { $0.lightMode = code } }
    public func setBrightness(_ percent: Int) async throws { try await updateSettings { $0.brightness = percent } }
    public func setAutoShutOff(minutes: Int) async throws { try await updateSettings { $0.autoShutOffMinutes = minutes } }
    public func setUnit(_ unit: Switch2.TemperatureUnit) async throws { try await updateSettings { $0.unit = unit } }
    public func setHapticFeedback(_ on: Bool) async throws { try await updateSettings { $0.hapticFeedback = on } }

    public func setCleaningAssist(_ on: Bool) async throws { try await send(Switch2.Command.cleaningAssist(on)) }

    public func setDeviceName(_ name: String) async throws {
        let (a, b) = try Switch2.Command.setDeviceName(name)
        try await send(a)
        try await send(b)
    }

    public func requestAnalytics() async throws { try await send(Switch2.Command.requestAnalytics()) }

    // MARK: Presets

    public func setPresetTemperature(preset: Int, fahrenheit: Int) async throws {
        try await send(Switch2.Command.setPresetTemperature(preset: preset, fahrenheit: fahrenheit))
    }

    public func setHoldTime(preset: Int, seconds: Int) async throws {
        try await send(Switch2.Command.setHoldTime(preset: preset, seconds: seconds))
    }

    public func setHeatingProfile(preset: Int, _ profile: Switch2.HeatingProfile) async throws {
        try await send(Switch2.Command.setHeatingProfile(preset: preset, profile))
    }

    /// Switches the preset to Custom and writes the curve, paced at 250 ms.
    public func setCustomCurve(preset: Int, points: [Switch2.CurvePoint]) async throws {
        let (a, b) = try Switch2.Command.setCustomCurve(preset: preset, points: points)
        try await setHeatingProfile(preset: preset, .custom)
        try await Task.sleep(for: Switch2.Limits.presetGap)
        try await send(a)
        try await Task.sleep(for: Switch2.Limits.presetGap)
        try await send(b)
    }

    /// Writes temperature, hold time, and profile for one preset with the
    /// 1 s spacing the official app uses. Curve is written only for Custom.
    public func savePreset(_ preset: Switch2.Preset) async throws {
        let gap: Duration = .seconds(1)
        // Checked before anything goes out, so a bad curve can't leave the preset half written.
        if preset.profile == .custom {
            if let problem = Switch2.Curve.problem(preset.curvePoints) { throw RigKitError.invalidValue(problem) }
        }
        if let f = preset.fahrenheit {
            try await setPresetTemperature(preset: preset.index, fahrenheit: f)
            try await Task.sleep(for: gap)
        }
        if let h = preset.holdSeconds {
            try await setHoldTime(preset: preset.index, seconds: h)
            try await Task.sleep(for: gap)
        }
        if let p = preset.profile {
            if p == .custom {
                try await setCustomCurve(preset: preset.index, points: preset.curvePoints)
            } else {
                try await setHeatingProfile(preset: preset.index, p)
            }
        }
    }

    /// Whether the rig's own report of this preset carries the values given.
    /// Fields left nil are not checked, and the curve only counts for Custom.
    public func presetMatches(_ preset: Switch2.Preset) -> Bool {
        guard state.presets.indices.contains(preset.index) else { return false }
        let held = state.presets[preset.index]
        if let f = preset.fahrenheit, held.fahrenheit != f { return false }
        if let h = preset.holdSeconds, held.holdSeconds != h { return false }
        if let p = preset.profile, held.profile != p { return false }
        if preset.profile == .custom, !Switch2.Curve.same(preset.curvePoints, held.curvePoints) { return false }
        return true
    }

    /// Preset writes go out without a response, so a write that left the
    /// phone is not a preset that changed. The rig reports a preset back
    /// after it takes one: this waits for that report. False if it has not
    /// come in time or the link dropped.
    public func confirmPreset(_ preset: Switch2.Preset, within limit: Duration = .seconds(3)) async -> Bool {
        let deadline = ContinuousClock.now + limit
        while !presetMatches(preset) {
            guard connected, ContinuousClock.now < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return true
    }
}
