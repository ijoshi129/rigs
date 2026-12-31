import Foundation
import Testing
@testable import RigKit

private typealias P = Switch2.CurvePoint
private typealias Curve = Switch2.Curve

@Suite struct CurveTests {
    private let hill = [P(seconds: 0, fahrenheit: 450), P(seconds: 20, fahrenheit: 520), P(seconds: 40, fahrenheit: 480)]

    @Test func problems() {
        #expect(Curve.problem(hill) == nil)
        #expect(Curve.problem([hill[0]]) != nil)
        #expect(Curve.problem([]) != nil)
        #expect(Curve.problem(Array(hill.dropFirst())) != nil, "nothing at 0")
        #expect(Curve.problem([hill[0], P(seconds: 91, fahrenheit: 450)]) != nil)
        #expect(Curve.problem([hill[0], P(seconds: 20, fahrenheit: 700)]) != nil)
        #expect(Curve.problem([hill[0], hill[1], hill[1]]) != nil)
        #expect(Curve.problem((0...6).map { P(seconds: $0 * 5, fahrenheit: 450) }) != nil)
        #expect(Curve.problem(Curve.flat(at: 500, seconds: 5)) == nil)
    }

    @Test func aPointStaysWithinReachOfItsNeighbors() {
        // 20 s up from 450 at 10 a second allows 650; 20 s down to 480 at 3 a second allows only 540.
        #expect(Curve.temperatures(for: 1, in: hill) == 390...540)
        #expect(Curve.moving(1, fahrenheit: 640, in: hill)[1].fahrenheit == 540)
        #expect(Curve.moving(1, fahrenheit: 300, in: hill)[1].fahrenheit == 390)
        #expect(Curve.moving(1, fahrenheit: 503, in: hill)[1] == P(seconds: 20, fahrenheit: 505))
        #expect(Curve.times(for: 0, in: hill) == 0...0)
        #expect(Curve.times(for: 1, in: hill) == 1...39)
        #expect(Curve.times(for: 2, in: hill) == 21...90)
        // Closer in time, so the temperature has to follow.
        let near = Curve.moving(1, seconds: 38, in: hill)
        #expect(near[1].seconds == 38 && near[1].fahrenheit == 486)
    }

    @Test func movingTheStartMovesEverythingWithinTheLimits() {
        #expect(Curve.starting(at: 500, hill).map(\.fahrenheit) == [500, 570, 530])
        #expect(Curve.starting(at: 650, hill).map(\.fahrenheit) == [580, 650, 610])
        #expect(Curve.starting(at: 250, hill).map(\.fahrenheit) == [250, 320, 280])
    }

    @Test func addingFillsUpToSixPoints() throws {
        var p = hill
        for _ in 0..<3 {
            let added = try #require(Curve.adding(to: p))
            #expect(Curve.problem(added.points) == nil)
            p = added.points
        }
        #expect(p.count == 6 && Curve.adding(to: p) == nil)
        // At 90 seconds the widest gap is split.
        let full = [P(seconds: 0, fahrenheit: 450), P(seconds: 90, fahrenheit: 500)]
        let split = try #require(Curve.adding(to: full))
        #expect(split.index == 1 && split.points[1] == P(seconds: 45, fahrenheit: 475))
    }

    @Test func removingKeepsTheRestReachable() {
        #expect(Curve.removing(0, from: hill) == hill)
        #expect(Curve.removing(1, from: hill).map(\.seconds) == [0, 40])
        #expect(Curve.removing(1, from: [hill[0], hill[1]]).count == 2)
        let steep = [P(seconds: 0, fahrenheit: 300), P(seconds: 30, fahrenheit: 600), P(seconds: 31, fahrenheit: 610)]
        #expect(Curve.removing(1, from: steep)[1].fahrenheit == 610)
        let short = [P(seconds: 0, fahrenheit: 500), P(seconds: 2, fahrenheit: 520), P(seconds: 12, fahrenheit: 620)]
        #expect(Curve.removing(2, from: short).last?.seconds == Curve.shortest)
    }

    /// The official app switches the preset's own numbers off for Custom.
    @Test func aCustomPresetReadsItsNumbersOffTheCurve() {
        var p = Switch2.Preset(index: 2)
        p.fahrenheit = 600; p.holdSeconds = 90; p.profile = .custom
        for (i, x) in hill.enumerated() { p.curve[i] = x }
        #expect(p.followingCurve.fahrenheit == 450 && p.followingCurve.holdSeconds == 40)
        p.profile = .descent
        #expect(p.followingCurve.fahrenheit == 600 && p.followingCurve.holdSeconds == 90)
    }

    @Test func savingACurveIsConfirmedByWhatTheRigReports() async throws {
        let sim = Switch2Simulator()
        let dev = Switch2Device(transport: sim.transport)
        try await dev.connect()
        var p = Switch2.Preset(index: 3)
        p.fahrenheit = 450; p.holdSeconds = 40; p.profile = .custom
        for (i, x) in hill.enumerated() { p.curve[i] = x }
        try await dev.savePreset(p)
        #expect(await dev.confirmPreset(p, within: .seconds(2)))
        var other = p
        other.curve[1] = P(seconds: 20, fahrenheit: 530)
        #expect(await !dev.presetMatches(other))
        await dev.disconnect()
    }

    @Test func aBadCurveWritesNothing() async throws {
        let transport = MockTransport()
        nonisolated(unsafe) var presetWrites = 0
        transport.onWrite = { _, d in if [179, 181, 183, 186, 187].contains(d.first ?? 0) { presetWrites += 1 } }
        let dev = Switch2Device(transport: transport)
        try await dev.connect()
        var p = Switch2.Preset(index: 3)
        p.fahrenheit = 450; p.holdSeconds = 40; p.profile = .custom
        await #expect(throws: RigKitError.self) { try await dev.savePreset(p) }
        #expect(presetWrites == 0)
        await dev.disconnect()
    }
}
