import Foundation
import Testing
@testable import RigKit

private func ascent(hold: Int = 70) -> Switch2.Preset {
    var p = Switch2.State().presets[1]
    p.fahrenheit = 415; p.holdSeconds = hold; p.profile = .ascent
    return p
}

/// 20 s of warm-up to 415, then a degree a second for `seconds`.
private func run(_ seconds: Int, extended: Bool = false, joinedLate: Bool = false, target: Int = 415) -> SessionRecord {
    let climb = (0..<20).map { HeatSample(t: $0, f: 75 + $0 * 17) }
    let rise = (0...seconds).map { HeatSample(t: 20 + $0, f: target + $0) }
    return SessionRecord(start: .now, targetF: target, profile: "Ascent", holdSeconds: 70, peakF: target + seconds,
                         extended: extended, joinedLate: joinedLate, trace: climb + rise)
}

@Suite struct TimedHeatTests {
    @Test func wordsFollowTheProfile() {
        #expect(TimedHeat.motion(.steady, now: 415, low: 410, high: 416).word == "Holding")
        #expect(TimedHeat.motion(.ascent, now: 442, low: 413, high: 442).word == "Rising")
        #expect(TimedHeat.motion(.descent, now: 470, low: 470, high: 500).word == "Easing down")
        #expect(TimedHeat.motion(nil, now: 470, low: 470, high: 500) == .holding)
    }

    @Test func valleyAndHillTurnOnceAndIgnoreNoise() {
        #expect(TimedHeat.motion(.valley, now: 482, low: 480, high: 500) == .falling)
        #expect(TimedHeat.motion(.valley, now: 486, low: 480, high: 500) == .rising)
        #expect(TimedHeat.motion(.hill, now: 518, low: 500, high: 520) == .rising)
        #expect(TimedHeat.motion(.hill, now: 514, low: 500, high: 520) == .falling)
    }

    @Test func customFollowsItsPoints() {
        let pts = [Switch2.CurvePoint(seconds: 0, fahrenheit: 450), .init(seconds: 20, fahrenheit: 500), .init(seconds: 40, fahrenheit: 500), .init(seconds: 60, fahrenheit: 460)]
        func m(_ s: Int) -> TimedHeat.Motion { TimedHeat.motion(.custom, now: 480, low: 450, high: 500, elapsed: s, points: pts) }
        #expect(m(5) == .rising)
        #expect(m(28) == .holding)
        #expect(m(50) == .falling)
    }

    @Test func timedTraceDropsTheWarmUp() {
        let t = run(70).timedTrace
        #expect(t.first == HeatSample(t: 0, f: 415))
        #expect(t.last == HeatSample(t: 70, f: 485))
        #expect(run(70, joinedLate: true).timedTrace.isEmpty)
    }

    @Test func forecastUsesOnlyAFullMatchingRun() {
        #expect(TimedHeat.forecast(ascent(), history: []) == .rough(.ascent))
        #expect(TimedHeat.forecast(ascent(), history: [run(30)]) == .rough(.ascent))
        #expect(TimedHeat.forecast(ascent(), history: [run(70, extended: true)]) == .rough(.ascent))
        #expect(TimedHeat.forecast(ascent(), history: [run(70, target: 430)]) == .rough(.ascent))
        #expect(TimedHeat.forecast(ascent(hold: 40), history: [run(70)]) == .rough(.ascent))
        #expect(TimedHeat.forecast(ascent(), history: [run(30), run(70)]) == .recorded(run(70).timedTrace))
    }

    @Test func aheadStartsAtTheReadingAndEndsWhereItEndedLastTime() {
        let line = TimedHeat.ahead(.recorded(run(70).timedTrace), now: 440, start: 415, elapsed: 30, total: 70)
        #expect(line.first == HeatSample(t: 30, f: 440))
        #expect(line.last == HeatSample(t: 70, f: 485))
        #expect(TimedHeat.ahead(.rough(.ascent), now: 440, start: 415, elapsed: 70, total: 70).isEmpty)
    }

    @Test func aRoughForecastPicksUpThisSessionsPace() throws {
        let line = TimedHeat.ahead(.rough(.ascent), now: 445, start: 415, elapsed: 35, total: 70)
        #expect(line.last?.f == 475)
        let early = try #require(TimedHeat.ahead(.rough(.ascent), now: 416, start: 415, elapsed: 1, total: 70).last)
        #expect((440...470).contains(early.f))
    }

    @Test func aRunningTraceLinesUpWithTheCountdown() {
        let t = run(29).trace.timed(from: 415, elapsed: 29)
        #expect(t.first == HeatSample(t: 0, f: 415))
        #expect(t.last == HeatSample(t: 29, f: 444))
        // Joined part way: everything seen so far is already inside the timed part.
        let late = [HeatSample(t: 0, f: 430), HeatSample(t: 5, f: 435)].timed(from: 415, elapsed: 20)
        #expect(late.map(\.t) == [15, 20])
    }
}
