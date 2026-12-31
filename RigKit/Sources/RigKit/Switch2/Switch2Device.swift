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
        continuation.yield(state)
        continuation.finish()
    }

    private func handle(_ packet: Data) {
        guard let message = Switch2.Message.parse(packet) else { return }
        if case let .status(s) = message, !s.sessionActive { stopPending = false }
        state.apply(message)
        continuation.yield(state)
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
        return settings
    }

    private func updateSettings(_ change: (inout Switch2.Settings) -> Void) async throws {
        _ = try currentSettings()
        try await send {
            var s = try currentSettings()
            change(&s)
            return try Switch2.Command.settings(s)
        }
    }

    // MARK: Session

    /// Only this call ever writes "session on" over a status that says off.
    public func startSession() async throws {
        stopPending = false
        try await updateSettings { $0.sessionActive = true }
    }

    /// The write going out is not the rig stopping: wait for a status with
    /// `sessionActive == false` before telling anyone it stopped.
    public func stopSession() async throws {
        stopPending = true
        try await updateSettings { $0.sessionActive = false }
    }

    /// True from a stop being sent until the rig reports the session off.
    public var isStopPending: Bool { stopPending }

    /// Adds `steps` × 10 s to the running hold. 0 to 9.
    public func extendSession(steps: Int) async throws { try await updateSettings { $0.sessionExtend = steps } }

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
    /// The curve is not compared. Fields left nil are not checked.
    public func presetMatches(_ preset: Switch2.Preset) -> Bool {
        guard state.presets.indices.contains(preset.index) else { return false }
        let held = state.presets[preset.index]
        if let f = preset.fahrenheit, held.fahrenheit != f { return false }
        if let h = preset.holdSeconds, held.holdSeconds != h { return false }
        if let p = preset.profile, held.profile != p { return false }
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
