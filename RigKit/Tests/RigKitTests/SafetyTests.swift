import Foundation
import Testing
@testable import RigKit

private final class Box<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T
    init(_ v: T) { value = v }
    func get() -> T { lock.withLock { value } }
    func set(_ v: T) { lock.withLock { value = v } }
    func update(_ f: (inout T) -> Void) { lock.withLock { f(&value) } }
}

private func elapsed(_ body: () async throws -> Void) async rethrows -> Duration {
    let start = ContinuousClock.now
    try await body()
    return ContinuousClock.now - start
}

// MARK: - Timeouts

@Suite struct TimeoutTests {
    /// A continuation waiting on a Bluetooth callback does not notice
    /// cancellation. The timeout has to fire anyway.
    @Test func firesEvenWhenTheBodyIgnoresCancellation() async {
        let took = await elapsed {
            await #expect(throws: RigKitError.timeout) {
                try await withTimeout(.milliseconds(100)) {
                    await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                        // Stands in for a callback that arrives far too late.
                        Thread.detachNewThread {
                            Thread.sleep(forTimeInterval: 2)
                            c.resume()
                        }
                    }
                }
            }
        }
        #expect(took < .seconds(1), "took \(took)")
    }

    @Test func returnsTheValueAndPassesErrorsThrough() async throws {
        #expect(try await withTimeout(.seconds(5)) { 7 } == 7)
        await #expect(throws: RigKitError.malformedPacket) {
            try await withTimeout(.seconds(5)) { throw RigKitError.malformedPacket }
        }
    }

    @Test func cancellingTheCallerEndsTheWait() async {
        let task = Task {
            try await withTimeout(.seconds(30)) { try await Task.sleep(for: .seconds(30)) }
        }
        try? await Task.sleep(for: .milliseconds(50))
        task.cancel()
        let took = await elapsed { _ = await task.result }
        #expect(took < .seconds(1))
    }
}

// MARK: - The connect gate

@Suite struct ConnectGateTests {
    @Test func openResumesTheWaiterOnce() async throws {
        let gate = ConnectGate()
        let t = gate.begin()
        let waiting = Task { try await gate.wait(t) }
        while !gate.isWaiting { await Task.yield() }
        #expect(gate.open())
        try await waiting.value
        // A second callback for the same link has nobody to resume.
        #expect(!gate.open())
        #expect(!gate.fail(RigKitError.notConnected))
        #expect(!gate.isWaiting)
    }

    @Test func failureReachesTheWaiter() async {
        let gate = ConnectGate()
        let t = gate.begin()
        let waiting = Task { try await gate.wait(t) }
        while !gate.isWaiting { await Task.yield() }
        #expect(gate.fail(RigKitError.notConnected))
        await #expect(throws: RigKitError.notConnected) { try await waiting.value }
    }

    @Test func theConnectionStartsOnlyOnceSomeoneIsListening() async throws {
        let gate = ConnectGate()
        let t = gate.begin()
        // The callback arrives the instant the connection is asked for.
        try await gate.wait(t) { #expect(gate.open()) }
    }

    @Test func aTimeoutEndsTheWait() async {
        let gate = ConnectGate()
        let t = gate.begin()
        await #expect(throws: RigKitError.timeout) { try await gate.wait(t, timeout: .milliseconds(80)) }
        #expect(!gate.isWaiting)
    }

    /// The owner's fix: a tap on Connect takes over from a background
    /// reconnect. The superseded waiter must be resumed, not dropped.
    @Test func aNewAttemptResumesTheOldWaiter() async throws {
        let gate = ConnectGate()
        let background = gate.begin()
        let old = Task { try await gate.wait(background) }
        while !gate.isWaiting { await Task.yield() }

        let tapped = gate.begin()
        await #expect(throws: CancellationError.self) { try await old.value }
        #expect(!gate.isCurrent(background) && gate.isCurrent(tapped))

        let new = Task { try await gate.wait(tapped) }
        while !gate.isWaiting { await Task.yield() }
        gate.open()
        try await new.value
    }

    /// A failed attempt used to leave its 20 s timer running, which then
    /// timed out whatever attempt came next.
    @Test func anOldTimeoutCannotEndANewerAttempt() async throws {
        let gate = ConnectGate()
        let first = gate.begin()
        let a = Task { try await gate.wait(first, timeout: .milliseconds(150)) }
        while !gate.isWaiting { await Task.yield() }
        gate.fail(RigKitError.notConnected)
        _ = await a.result

        let second = gate.begin()
        let b = Task { try await gate.wait(second) }
        while !gate.isWaiting { await Task.yield() }
        try await Task.sleep(for: .milliseconds(400))
        #expect(gate.isWaiting, "the first attempt's timer must not fire here")
        gate.open()
        try await b.value
    }

    @Test func aStaleAttemptCannotWait() async {
        let gate = ConnectGate()
        let stale = gate.begin()
        gate.cancel()
        let ran = Box(false)
        await #expect(throws: CancellationError.self) { try await gate.wait(stale) { ran.set(true) } }
        #expect(!ran.get(), "a superseded attempt must not start a connection")
        #expect(!gate.isWaiting)
    }

    @Test func aSecondWaitOnTheSameAttemptIsRefused() async throws {
        let gate = ConnectGate()
        let t = gate.begin()
        let first = Task { try await gate.wait(t) }
        while !gate.isWaiting { await Task.yield() }
        await #expect(throws: CancellationError.self) { try await gate.wait(t) }
        gate.open()
        try await first.value
    }
}

// MARK: - Heat safety in the settings packet

/// Opcode 185 rewrites every setting, including "session on". These tests
/// pin down that only an explicit start ever turns the heat on.
@Suite struct HeatSafetyTests {
    private static let notify = Switch2.Characteristics.control.notify

    private static func status(heating: Bool, left: UInt8 = 27) -> Data {
        Data([169, 20, 0, 3, 0, 0, 12, heating ? 170 : 0, 15, 14, 1, 244, 15, left, 170, 1, 87, 0, 60, 169])
    }

    /// A connected device over a bare transport, with every settings packet it writes.
    private static func rig() async throws -> (Switch2Device, MockTransport, Box<[Data]>) {
        let transport = MockTransport()
        let writes = Box<[Data]>([])
        transport.onWrite = { _, d in if d.first == 185 { writes.update { $0.append(d) } } }
        let dev = Switch2Device(transport: transport)
        try await dev.connect()
        return (dev, transport, writes)
    }

    private static func report(_ heating: Bool, left: UInt8 = 27, _ dev: Switch2Device, _ transport: MockTransport) async throws {
        transport.emit(status(heating: heating, left: left), on: notify)
        try await withTimeout(.seconds(5)) {
            while true {
                let s = await dev.state.status
                if s?.sessionActive == heating, s?.sessionSecondsRemaining == Int(left) { return }
                try await Task.sleep(for: .milliseconds(5))
            }
        }
    }

    private static func waitFor(_ count: Int, _ writes: Box<[Data]>) async throws {
        try await withTimeout(.seconds(5)) {
            while writes.get().count < count { try await Task.sleep(for: .milliseconds(5)) }
        }
    }

    private static func sessionOn(_ d: Data) -> Bool { d.byte(10) == Switch2.flagOn }

    @Test func aSettingChangedRightAfterStopDoesNotRestartTheHeat() async throws {
        let (dev, transport, writes) = try await Self.rig()
        try await Self.report(true, dev, transport)

        try await dev.stopSession()
        #expect(await dev.isStopPending)
        // The rig has not answered yet: the last status still says "heating".
        try await dev.setBrightness(40)
        try await dev.setLightMode(3)
        try await dev.extendSession(steps: 2)
        let sent = writes.get()
        #expect(sent.count == 4)
        #expect(sent.allSatisfy { !Self.sessionOn($0) }, "a stale status put the session back on")
        #expect(sent[1].byte(13) == 40)

        // Once the rig confirms, the stop is no longer pending.
        try await Self.report(false, dev, transport)
        #expect(await !dev.isStopPending)
        await dev.disconnect()
    }

    @Test func aSessionStartedOnTheRigIsNotStoppedByASettingChange() async throws {
        let (dev, transport, writes) = try await Self.rig()
        try await Self.report(false, dev, transport)
        try await Self.report(true, dev, transport)        // the button on the rig
        try await dev.setBrightness(55)
        #expect(writes.get().count == 1 && Self.sessionOn(writes.get()[0]))
        await dev.disconnect()
    }

    @Test func onlyStartTurnsTheHeatOn() async throws {
        let (dev, transport, writes) = try await Self.rig()
        try await Self.report(false, dev, transport)
        try await dev.setBrightness(10)
        try await dev.setActivePreset(4)
        try await dev.setAutoShutOff(minutes: 10)
        try await dev.setHapticFeedback(false)
        try await dev.extendSession(steps: 1)
        try await dev.stopSession()
        #expect(writes.get().count == 6)
        #expect(writes.get().allSatisfy { !Self.sessionOn($0) })

        // A start after a stop that was never confirmed still starts.
        try await dev.startSession()
        #expect(Self.sessionOn(writes.get()[6]))
        #expect(await !dev.isStopPending)
        await dev.disconnect()
    }

    @Test func aStopIsNotConfirmedByTheWriteAlone() async throws {
        let (dev, transport, _) = try await Self.rig()
        try await Self.report(true, dev, transport)
        try await dev.stopSession()
        // The write went out, but only the rig's own status can say it stopped.
        #expect(await dev.state.status?.sessionActive == true)
        #expect(await dev.isStopPending)
        await dev.disconnect()
    }

    /// An old status can't say whether the heat is still on, so the change
    /// waits for a new one.
    @Test func duringASessionASettingGoesOutBehindAFreshStatus() async throws {
        let (dev, transport, writes) = try await Self.rig()
        try await Self.report(true, left: 20, dev, transport)
        try await Task.sleep(for: .milliseconds(400))
        async let a: Void = dev.setBrightness(40)
        async let b: Void = dev.setLightMode(3)
        try await Task.sleep(for: .milliseconds(200))
        #expect(writes.get().isEmpty, "went out on an old status")

        try await Self.report(true, left: 19, dev, transport)
        _ = try await (a, b)
        let sent = writes.get()
        #expect(sent.count == 1 && Self.sessionOn(sent[0]))
        #expect(sent[0].byte(13) == 40 && sent[0].byte(6) == 3, "both changes in one packet")
        await dev.disconnect()
    }

    /// The bug this guards against: the rig finishes while the packet is on
    /// its way, and the packet still says "session on".
    @Test func inTheLastSecondsASettingWaitsForTheEnd() async throws {
        let (dev, transport, writes) = try await Self.rig()
        try await Self.report(true, left: 3, dev, transport)
        try await Self.report(true, left: 2, dev, transport)
        async let a: Void = dev.setBrightness(40)
        async let b: Void = dev.setActivePreset(5)
        try await Task.sleep(for: .milliseconds(150))
        try await Self.report(true, left: 1, dev, transport)
        try await Self.report(true, left: 0, dev, transport)
        try await Task.sleep(for: .milliseconds(150))
        #expect(writes.get().isEmpty)

        try await Self.report(false, left: 0, dev, transport)
        _ = try await (a, b)
        #expect(writes.get().count == 1)
        #expect(writes.get().allSatisfy { !Self.sessionOn($0) })
        #expect(writes.get()[0].byte(13) == 40 && writes.get()[0].byte(3) == 5)
        await dev.disconnect()
    }

    /// The status that comes next may not have the added time in it yet.
    @Test func aSettingRightAfterAddingTimeKeepsTheTime() async throws {
        let (dev, transport, writes) = try await Self.rig()       // reports 1 step throughout
        try await Self.report(true, left: 20, dev, transport)
        try await dev.extendSession(steps: 3)
        try await Self.report(true, left: 19, dev, transport)
        try await dev.setBrightness(40)
        #expect(writes.get().map { $0.byte(12) } == [3, 3])
        #expect(writes.get()[1].byte(13) == 40)
        await dev.disconnect()
    }

    @Test func aStartDoesNotCarryTheLastSessionsAddedTime() async throws {
        let (dev, transport, writes) = try await Self.rig()
        try await Self.report(false, dev, transport)              // still says 1 step
        try await dev.startSession()
        #expect(writes.get()[0].byte(12) == 0 && Self.sessionOn(writes.get()[0]))
        await dev.disconnect()
    }

    /// A shift made on the rig or in the official app survives a change made here.
    @Test func addingTimeLeavesTheTemperatureShiftAndLightsAlone() async throws {
        let (dev, transport, writes) = try await Self.rig()
        transport.emit(Data([169, 20, 246, 3, 0, 0, 36, 170, 15, 14, 1, 244, 15, 20, 170, 0, 87, 0, 60, 169]), on: Self.notify)
        try await withTimeout(.seconds(5)) { while await dev.state.status == nil { try await Task.sleep(for: .milliseconds(5)) } }
        #expect(await dev.state.status?.temperatureShift == -10)
        try await dev.extendSession(steps: 1)
        let d = writes.get()[0]
        #expect(d.byte(12) == 1 && d.byte(14) == 246 && d.byte(6) == 36)
        await dev.disconnect()
    }

    /// The official app stops adding at 90 seconds in all.
    @Test func addedTimeStopsAtNinetySeconds() {
        #expect(Switch2.Limits.extendSteps(hold: 30) == 6)
        #expect(Switch2.Limits.extendSteps(hold: 70) == 2)
        #expect(Switch2.Limits.extendSteps(hold: 85) == 0)
        #expect(Switch2.Limits.extendSteps(hold: 90) == 0)
        #expect(Switch2.Limits.extendSteps(hold: 5) == 8)
    }

    /// Two taps and then one back, against the simulated rig's own timer.
    @Test func addedTimeIsATotalOnTheRig() async throws {
        let sim = Switch2Simulator()
        let dev = Switch2Device(transport: sim.transport)
        try await dev.connect()
        try await dev.startSession()
        @Sendable func left() async -> Int { await dev.state.status?.sessionSecondsRemaining ?? 0 }
        try await withTimeout(.seconds(10)) { while await left() < 30 { try await Task.sleep(for: .milliseconds(5)) } }
        try await dev.extendSession(steps: 1)
        try await dev.extendSession(steps: 2)
        try await dev.setBrightness(40)
        try await Task.sleep(for: .milliseconds(300))
        #expect((44...50).contains(await left()))
        try await dev.extendSession(steps: 1)
        try await Task.sleep(for: .milliseconds(300))
        #expect((32...40).contains(await left()))
        try await dev.stopSession()
        await dev.disconnect()
    }

    /// A tap with one second left. The brightness change beside it still waits.
    @Test func timeCanBeAddedInTheLastSeconds() async throws {
        let (dev, transport, writes) = try await Self.rig()       // reports 1 step throughout
        try await Self.report(true, left: 2, dev, transport)
        try await Self.report(true, left: 1, dev, transport)
        async let light: Void = dev.setBrightness(40)
        // Older than any other change may go by, and still in time.
        try await Task.sleep(for: .milliseconds(400))
        try await dev.extendSession(steps: 2)
        #expect(writes.get().count == 1)
        #expect(writes.get()[0].byte(12) == 2 && Self.sessionOn(writes.get()[0]) && writes.get()[0].byte(13) == 60)
        // The rig took it: everything else may go out again.
        try await Self.report(true, left: 10, dev, transport)
        try await light
        #expect(writes.get().count == 2 && writes.get().allSatisfy(Self.sessionOn))
        await dev.disconnect()
    }

    @Test func timeCanBeAddedJustAsTheTimerReachesZero() async throws {
        let (dev, transport, writes) = try await Self.rig()
        try await Self.report(true, left: 1, dev, transport)
        try await Self.report(true, left: 0, dev, transport)
        try await dev.extendSession(steps: 2)
        #expect(writes.get().count == 1 && writes.get()[0].byte(12) == 2)
        await dev.disconnect()
    }

    /// Once 0 has been up for a moment the packet could start a new session.
    @Test func timeCannotBeAddedOnceTheSessionIsEnding() async throws {
        let (dev, transport, writes) = try await Self.rig()
        try await Self.report(true, left: 1, dev, transport)
        try await Self.report(true, left: 0, dev, transport)
        try await Task.sleep(for: .milliseconds(300))
        await #expect(throws: Switch2Device.tooLate) { try await dev.extendSession(steps: 2) }
        transport.emit(Self.status(heating: true, left: 0), on: Self.notify)
        try await Task.sleep(for: .milliseconds(50))
        await #expect(throws: Switch2Device.tooLate) { try await dev.extendSession(steps: 2) }
        #expect(writes.get().isEmpty)
        await dev.disconnect()
    }

    @Test func timeCannotBeTakenOffInTheLastSeconds() async throws {
        let (dev, transport, writes) = try await Self.rig()
        try await Self.report(true, left: 2, dev, transport)
        await #expect(throws: Switch2Device.tooLate) { try await dev.extendSession(steps: 0) }
        #expect(writes.get().isEmpty)
        await dev.disconnect()
    }

    /// The late packet missed the session, and the rig was off and on again
    /// between two statuses: a full session where ten seconds were asked for.
    @Test func aHeatRestartedByLateTimeIsStopped() async throws {
        let (dev, transport, writes) = try await Self.rig()
        try await Self.report(true, left: 2, dev, transport)
        try await Self.report(true, left: 1, dev, transport)
        try await dev.extendSession(steps: 2)
        try await Self.report(true, left: 70, dev, transport)
        try await Self.waitFor(2, writes)
        #expect(!Self.sessionOn(writes.get()[1]))
        try await Self.report(false, left: 0, dev, transport)
        await dev.disconnect()
    }

    @Test func lateTimeThatWorkedIsLeftAlone() async throws {
        let (dev, transport, writes) = try await Self.rig()
        try await Self.report(true, left: 2, dev, transport)
        try await Self.report(true, left: 1, dev, transport)
        try await dev.extendSession(steps: 2)
        for left: UInt8 in [11, 21, 20] { try await Self.report(true, left: left, dev, transport) }   // one more from the rig's own buttons
        try await Task.sleep(for: .milliseconds(300))
        #expect(writes.get().count == 1)
        await dev.disconnect()
    }

    /// Some firmware may report 0 until the timer starts. That is not the end.
    @Test func zeroBeforeTheTimerRunsIsNotTheEnd() async throws {
        let (dev, transport, writes) = try await Self.rig()
        try await Self.report(false, left: 0, dev, transport)
        try await Self.report(true, left: 0, dev, transport)
        try await dev.setBrightness(40)
        #expect(writes.get().count == 1 && Self.sessionOn(writes.get()[0]))
        await dev.disconnect()
    }

    @Test func stopDoesNotWaitBehindOtherChanges() async throws {
        let (dev, transport, writes) = try await Self.rig()
        try await Self.report(true, left: 2, dev, transport)
        async let held: Void = dev.setBrightness(40)
        try await Task.sleep(for: .milliseconds(50))
        try await dev.stopSession()
        #expect(writes.get().count == 1 && !Self.sessionOn(writes.get()[0]))
        try await Self.report(false, left: 0, dev, transport)
        try await held
        #expect(writes.get().allSatisfy { !Self.sessionOn($0) })
        await dev.disconnect()
    }

    @Test func aSettingDuringAStartDoesNotCallItOff() async throws {
        let (dev, transport, writes) = try await Self.rig()
        try await Self.report(false, dev, transport)
        try await dev.startSession()
        async let a: Void = dev.setBrightness(40)
        try await Task.sleep(for: .milliseconds(150))
        #expect(writes.get().count == 1, "the rig still reports off, so this would have said off")
        try await Self.report(true, dev, transport)
        try await a
        #expect(writes.get().count == 2 && writes.get().allSatisfy(Self.sessionOn))
        await dev.disconnect()
    }

    /// The rig's own button ends the heat at the worst moment, and the
    /// setting on its way brings it back. The app turns it off again.
    @Test func aHeatBroughtBackByASettingIsStopped() async throws {
        let (dev, transport, writes) = try await Self.rig()
        try await Self.report(true, left: 20, dev, transport)
        try await dev.setBrightness(40)
        #expect(Self.sessionOn(writes.get()[0]))
        try await Self.report(false, left: 0, dev, transport)
        try await Self.report(true, left: 30, dev, transport)
        try await Self.waitFor(2, writes)
        #expect(!Self.sessionOn(writes.get()[1]))
        // Still on: asked again until the rig says it stopped.
        try await Self.waitFor(3, writes)
        try await Self.report(false, left: 0, dev, transport)
        try await Task.sleep(for: .milliseconds(1200))
        #expect(writes.get().count == 3)
        #expect(writes.get().dropFirst().allSatisfy { !Self.sessionOn($0) })
        await dev.disconnect()
    }

    @Test func aStartAfterASettingIsLeftAlone() async throws {
        let (dev, transport, writes) = try await Self.rig()
        try await Self.report(true, left: 20, dev, transport)
        try await dev.setBrightness(40)
        try await Self.report(false, left: 0, dev, transport)
        try await dev.startSession()
        try await Self.report(true, left: 30, dev, transport)
        try await Task.sleep(for: .milliseconds(300))
        #expect(writes.get().count == 2 && Self.sessionOn(writes.get()[1]))
        await dev.disconnect()
    }

    @Test func aDroppedLinkFailsWhatIsWaiting() async throws {
        let (dev, transport, writes) = try await Self.rig()
        try await Self.report(true, left: 1, dev, transport)
        let waiting = Task { try await dev.setBrightness(40) }
        try await Task.sleep(for: .milliseconds(100))
        await dev.disconnect()
        await #expect(throws: RigKitError.notConnected) { try await waiting.value }
        #expect(writes.get().isEmpty)
    }

    @Test func aChangeThatNeverGetsItsMomentTimesOut() async throws {
        let (dev, transport, writes) = try await Self.rig()
        try await Self.report(true, left: 1, dev, transport)
        await #expect(throws: RigKitError.timeout) { try await dev.setBrightness(40) }
        #expect(writes.get().isEmpty)
        await dev.disconnect()
    }

    @Test func oneBadValueDoesNotTakeTheOthersDown() async throws {
        let (dev, transport, writes) = try await Self.rig()
        try await Self.report(true, left: 20, dev, transport)
        try await Task.sleep(for: .milliseconds(400))
        let bad = Task { try await dev.setBrightness(400) }
        let good = Task { try await dev.setLightMode(3) }
        try await Task.sleep(for: .milliseconds(100))
        try await Self.report(true, left: 19, dev, transport)
        try await good.value
        await #expect(throws: RigKitError.self) { try await bad.value }
        #expect(writes.get().count == 1 && writes.get()[0].byte(6) == 3 && writes.get()[0].byte(13) == 60)
        await dev.disconnect()
    }

    @Test func commandsIssuedTogetherKeepTheWriteGap() async throws {
        let transport = MockTransport()
        let times = Box<[ContinuousClock.Instant]>([])
        transport.onWrite = { _, d in if d.first == 185 { times.update { $0.append(.now) } } }
        let dev = Switch2Device(transport: transport)
        try await dev.connect()
        try await Self.report(false, dev, transport)

        async let a: Void = dev.setBrightness(10)
        async let b: Void = dev.setBrightness(20)
        async let c: Void = dev.setBrightness(30)
        _ = try await (a, b, c)
        let t = times.get()
        #expect(t.count == 3)
        for (x, y) in zip(t, t.dropFirst()) {
            #expect(y - x >= .milliseconds(90), "writes \(y - x) apart")
        }
        await dev.disconnect()
    }
}

// MARK: - Saving a preset

@Suite struct PresetConfirmTests {
    private static func edited() -> Switch2.Preset {
        var p = Switch2.Preset(index: 2)
        p.fahrenheit = 535
        p.celsius = Temperature.fahrenheitToCelsius(535)
        p.holdSeconds = 45
        p.profile = .hill
        return p
    }

    @Test func aSaveTheRigReportsBackIsConfirmed() async throws {
        let sim = Switch2Simulator()
        let dev = Switch2Device(transport: sim.transport)
        try await dev.connect()
        let p = Self.edited()
        #expect(await dev.presetMatches(p) == false)
        try await dev.savePreset(p)
        #expect(await dev.confirmPreset(p, within: .seconds(2)))
        await dev.disconnect()
    }

    /// Writes without response can vanish. The write going out is not a save.
    @Test func aSaveTheRigNeverReportsBackIsNotConfirmed() async throws {
        let transport = MockTransport()
        transport.onWrite = { _, _ in }
        let dev = Switch2Device(transport: transport)
        try await dev.connect()
        let p = Self.edited()
        try await dev.savePreset(p)
        #expect(await dev.confirmPreset(p, within: .milliseconds(300)) == false)
        await dev.disconnect()
    }

    @Test func aDroppedLinkEndsTheWaitAtOnce() async throws {
        let transport = MockTransport()
        transport.onWrite = { _, _ in }
        let dev = Switch2Device(transport: transport)
        try await dev.connect()
        let p = Self.edited()
        let waiting = Task { await dev.confirmPreset(p, within: .seconds(20)) }
        try await Task.sleep(for: .milliseconds(100))
        await dev.disconnect()
        let result = Box(true)
        let took = await elapsed { result.set(await waiting.value) }
        #expect(result.get() == false)
        #expect(took < .seconds(2))
    }
}
