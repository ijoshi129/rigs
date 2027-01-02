import Foundation
import Testing
@testable import RigKit

@Suite struct FirmwareTests {
    @Test func bothVersionsAreReadOutOfOneString() {
        let f = Switch2.Firmware(Data("SW2-261202 001".utf8))
        #expect(f?.device == "SW2-261202" && f?.battery == "001")
        #expect(Switch2.Firmware(Data("// SW2-260929\0".utf8))?.device == "SW2-260929")
        #expect(Switch2.Firmware(Data("SW2-260929".utf8))?.battery == nil)
        #expect(Switch2.Firmware(Data()) == nil)
    }

    @Test func theDeviceReportsItAfterConnecting() async throws {
        let sim = Switch2Simulator()
        defer { withExtendedLifetime(sim) {} }
        let dev = Switch2Device(transport: sim.transport)
        try await dev.connect()
        try await withTimeout(.seconds(5)) { while await dev.state.firmware == nil { try await Task.sleep(for: .milliseconds(5)) } }
        #expect(await dev.state.firmware?.device == "SW2-261202")
        #expect(await dev.state.serialNumber == "SIM00001")
        await dev.disconnect()
    }

    @Test func aRigThatDoesNotAnswerStillConnects() async throws {
        let transport = MockTransport()
        let dev = Switch2Device(transport: transport)
        try await dev.connect()
        try await Task.sleep(for: .milliseconds(50))
        #expect(await dev.state.firmware == nil)
        #expect(await dev.isConnected)
        await dev.disconnect()
    }
}

@Suite struct ShiftTests {
    @Test func theTargetFollowsTheRigsButtons() async throws {
        let sim = Switch2Simulator()
        let dev = Switch2Device(transport: sim.transport)
        try await dev.connect()
        try await withTimeout(.seconds(5)) { while await dev.state.status == nil { try await Task.sleep(for: .milliseconds(5)) } }
        sim.pressRocker(1)
        #expect(await dev.state.sessionShift == 0, "only during a session")
        try await dev.startSession()
        try await withTimeout(.seconds(5)) { while await dev.state.status?.sessionActive != true { try await Task.sleep(for: .milliseconds(5)) } }
        #expect(await dev.state.runningPreset?.fahrenheit == 500)
        sim.pressRocker(3)
        try await withTimeout(.seconds(5)) { while await dev.state.sessionShift != 15 { try await Task.sleep(for: .milliseconds(5)) } }
        #expect(await dev.state.runningPreset?.fahrenheit == 515)
        #expect(await dev.state.activePresetSettings?.fahrenheit == 500, "the preset itself is unchanged")
        // Time added here hands the move back.
        try await dev.extendSession(steps: 1)
        try await withTimeout(.seconds(5)) { while await dev.state.status?.sessionExtend != 1 { try await Task.sleep(for: .milliseconds(5)) } }
        #expect(await dev.state.sessionShift == 15)
        try await dev.stopSession()
        await dev.disconnect()
    }

    @Test func aMoveStaysInsideWhatTheRigCanDoAndTakesTheCurveAlong() {
        var p = Switch2.State().presets[1]
        p.fahrenheit = 640
        p.curve[0] = .init(seconds: 0, fahrenheit: 420)
        p.curve[1] = .init(seconds: 30, fahrenheit: 490)
        let up = p.shifted(by: 20)
        #expect(up.fahrenheit == 650)
        #expect(up.curvePoints.map(\.fahrenheit) == [440, 510])
        #expect(up.curvePoints.count == 2, "empty points stay empty")
        p.fahrenheit = 260
        #expect(p.shifted(by: -50).fahrenheit == 250)
    }

    @Test func aMovedSessionIsMarkedAndNotUsedAsAForecast() throws {
        var r = SessionRecorder()
        func reading(_ on: Bool, _ f: Int, _ shift: Int) -> SessionRecorder.Reading {
            .init(heating: on, fahrenheit: f, secondsRemaining: 0, targetF: 415, profile: "Ascent", holdSeconds: 70, preset: 1, shiftF: shift)
        }
        let start = Date(timeIntervalSince1970: 1_000_000)
        _ = r.track(reading(false, 70, 0), at: start)
        _ = r.track(reading(true, 200, 0), at: start)
        _ = r.track(reading(true, 390, -25), at: start.addingTimeInterval(20))
        for t in 21...110 { _ = r.track(reading(true, 390 + t - 20, 0), at: start.addingTimeInterval(Double(t))) }
        let ended = r.track(reading(false, 480, 0), at: start.addingTimeInterval(111))
        let e = try #require(ended)
        #expect(e.targetF == 415 && e.shiftF == 0 && e.heatUpSeconds == 20 && e.ending == .completed)
        #expect(try JSONDecoder().decode(SessionRecord.self, from: JSONEncoder().encode(e)) == e)
        var p = Switch2.State().presets[1]
        p.fahrenheit = 415; p.holdSeconds = 70; p.profile = .ascent
        #expect(TimedHeat.forecast(p, history: [e]) == .rough(.ascent))
        var plain = e; plain.shiftF = nil
        #expect(TimedHeat.forecast(p, history: [plain]) != .rough(.ascent))
    }

    @Test func aForecastMovesWithTheSession() {
        #expect(TimedHeat.Forecast.known([HeatSample(t: 0, f: 489)]).shifted(by: -10) == .known([HeatSample(t: 0, f: 479)]))
    }

    /// With the target moved, the rig's timer says where the timed part began.
    @Test func aTraceWithoutATargetStartsByTheTimer() {
        let trace = (0...40).map { HeatSample(t: $0, f: 300 + $0) }
        let t = trace.timed(from: nil, elapsed: 15)
        #expect(t.first == HeatSample(t: 0, f: 325) && t.last == HeatSample(t: 15, f: 340))
    }

    @Test func everyLightTheOfficialAppNamesHasAName() {
        #expect(Switch2.LightMode.named(18).name == "Candy Cane")
        #expect(Switch2.LightMode.named(37).name == "Wintergreen")
        #expect(Set(Switch2.LightMode.all.map(\.code)).count == Switch2.LightMode.all.count)
    }
}
