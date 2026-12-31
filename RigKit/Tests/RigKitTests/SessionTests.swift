import Foundation
import Testing
@testable import RigKit

private typealias Reading = SessionRecorder.Reading

private let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)
private func at(_ s: Double) -> Date { t0.addingTimeInterval(s) }

private func idle(_ f: Int = 72) -> Reading { Reading(heating: false, fahrenheit: f) }
private func heat(_ f: Int, left: Int = 30, preset: Int = 2, target: Int = 500, extended: Bool = false) -> Reading {
    Reading(heating: true, fahrenheit: f, secondsRemaining: left, targetF: target, profile: "Descent",
            holdSeconds: 30, preset: preset, extended: extended)
}

/// Runs a heat-up from `start` and a hold that counts down to `stopAtLeft`.
/// Returns the time of the last heating reading.
private func runHeat(_ r: inout SessionRecorder, from start: Double, stopAtLeft: Int = 0) -> Double {
    var t = start
    for f in stride(from: 100, through: 500, by: 50) {
        do { let got = r.track(heat(f), at: at(t)); #expect(got == nil) }
        t += 1
    }
    for left in stride(from: 30, through: stopAtLeft, by: -1) {
        do { let got = r.track(heat(498, left: left), at: at(t)); #expect(got == nil) }
        t += 1
    }
    return t - 1
}

// MARK: - What gets recorded

@Suite struct SessionRecorderTests {
    @Test func aFullSessionIsLoggedAsCompleted() throws {
        var r = SessionRecorder()
        do { let got = r.track(idle(), at: at(0)); #expect(got == nil) }
        let last = runHeat(&r, from: 1)
        #expect(r.open != nil)
        let eGot = r.track(idle(480), at: at(last + 1))
        let e = try #require(eGot)
        #expect(e.ending == .completed)
        #expect(e.start == at(1) && e.end == at(last + 1))
        #expect(e.duration == last)
        #expect(e.targetF == 500 && e.profile == "Descent" && e.holdSeconds == 30 && e.preset == 2)
        #expect(e.peakF == 500)
        #expect(e.heatUpSeconds == 8, "495 °F is first reached on the ninth reading")
        #expect(!e.joinedLate && !e.extended)
        #expect(e.trace.first == HeatSample(t: 0, f: 100))
        #expect(e.trace.count == Int(last))
        #expect(r.open == nil)
    }

    @Test func aStopFromTheAppIsLoggedAsStopped() throws {
        var r = SessionRecorder()
        _ = r.track(idle(), at: at(0))
        let last = runHeat(&r, from: 1, stopAtLeft: 20)
        r.stopRequested(at: at(last + 0.2))
        // Still heating until the rig says otherwise.
        do { let got = r.track(heat(497, left: 19), at: at(last + 0.5)); #expect(got == nil) }
        let eGot = r.track(idle(470), at: at(last + 1))
        let e = try #require(eGot)
        #expect(e.ending == .stopped)
    }

    @Test func endingOnTheRigIsLoggedAsEarly() throws {
        var r = SessionRecorder()
        _ = r.track(idle(), at: at(0))
        let last = runHeat(&r, from: 1, stopAtLeft: 20)
        let eGot = r.track(idle(470), at: at(last + 1))
        let e = try #require(eGot)
        #expect(e.ending == .early)
    }

    @Test func anOldStopRequestDoesNotClaimALaterEnding() throws {
        var r = SessionRecorder()
        _ = r.track(idle(), at: at(0))
        _ = r.track(heat(300), at: at(1))
        r.stopRequested(at: at(2))          // the write never reached the rig
        let last = runHeat(&r, from: 3)
        let eGot = r.track(idle(), at: at(last + 1))
        let e = try #require(eGot)
        #expect(e.ending == .completed)
    }

    @Test func aTwoSecondAbortIsNotLogged() {
        var r = SessionRecorder()
        _ = r.track(idle(), at: at(0))
        _ = r.track(heat(90), at: at(1))
        do { let got = r.track(idle(95), at: at(3)); #expect(got == nil) }
        #expect(r.open == nil)
    }

    @Test func extendingIsRemembered() throws {
        var r = SessionRecorder()
        _ = r.track(idle(), at: at(0))
        _ = r.track(heat(500, left: 30), at: at(1))
        _ = r.track(heat(500, left: 39, extended: true), at: at(2))
        _ = r.track(heat(500, left: 1), at: at(40))
        let eGot = r.track(idle(), at: at(41))
        let e = try #require(eGot)
        #expect(e.extended && e.ending == .completed)
    }

    @Test func aSessionAlreadyRunningIsMarkedAsJoinedLate() throws {
        var r = SessionRecorder()
        _ = r.track(heat(498, left: 12), at: at(0))
        _ = r.track(heat(498, left: 1), at: at(11))
        let eGot = r.track(idle(), at: at(12))
        let e = try #require(eGot)
        #expect(e.joinedLate)
        #expect(e.heatUpSeconds == nil, "the heat-up was not seen, so it is not guessed")
        #expect(e.ending == .completed)
    }

    @Test func theTraceStaysBoundedAndKeepsItsStart() throws {
        var r = SessionRecorder()
        _ = r.track(idle(), at: at(0))
        for s in 0..<2000 { _ = r.track(heat(300 + s % 200, left: 90), at: at(1 + Double(s))) }
        let trace = try #require(r.open?.trace)
        #expect(trace.count <= SessionRecorder.traceLimit)
        #expect(trace.count > SessionRecorder.traceLimit / 2 - 2)
        #expect(trace.first?.t == 0)
        #expect(zip(trace, trace.dropFirst()).allSatisfy { $0.t < $1.t })
        #expect((trace.last?.t ?? 0) > 1900)
    }
}

// MARK: - Link drops and relaunches

@Suite struct SessionInterruptionTests {
    @Test func aShortDropKeepsOneSession() throws {
        var r = SessionRecorder()
        _ = r.track(idle(), at: at(0))
        _ = r.track(heat(300), at: at(1))
        _ = r.track(heat(498, left: 30), at: at(8))
        let id = r.open?.id
        r.linkLost()
        #expect(r.suspended && r.canResume(at: at(20)))
        // Back 12 s later, still heating the same preset.
        do { let got = r.track(heat(480, left: 18), at: at(20)); #expect(got == nil) }
        #expect(r.open?.id == id && !r.suspended)
        _ = r.track(heat(470, left: 1), at: at(37))
        let eGot = r.track(idle(), at: at(38))
        let e = try #require(eGot)
        #expect(e.id == id && e.ending == .completed && e.start == at(1) && !e.joinedLate)
    }

    @Test func aDropThatOutlivesTheSessionEndsWhenItWasLastSeen() throws {
        var r = SessionRecorder()
        _ = r.track(idle(), at: at(0))
        _ = r.track(heat(300), at: at(1))
        _ = r.track(heat(498, left: 30), at: at(8))
        r.linkLost()
        // Reconnected an hour later; the rig is idle.
        let eGot = r.track(idle(), at: at(3600))
        let e = try #require(eGot)
        #expect(e.ending == .linkLost)
        #expect(e.end == at(8), "not the reconnect time")
        #expect(e.duration == 7)
        #expect(r.open == nil)
    }

    @Test func aRigThatNeverComesBackIsStillLogged() throws {
        var r = SessionRecorder()
        _ = r.track(idle(), at: at(0))
        _ = r.track(heat(300), at: at(1))
        _ = r.track(heat(450), at: at(5))
        do { let got = r.abandon(); #expect(got == nil, "a live session is never abandoned") }
        r.linkLost()
        let eGot = r.abandon()
        let e = try #require(eGot)
        #expect(e.ending == .linkLost && e.end == at(5) && e.peakF == 450)
        do { let got = r.abandon(); #expect(r.open == nil && got == nil) }
    }

    @Test func aLaterHeatAfterADropIsASecondSession() throws {
        var r = SessionRecorder()
        _ = r.track(idle(), at: at(0))
        _ = r.track(heat(300), at: at(1))
        _ = r.track(heat(498), at: at(8))
        let first = r.open?.id
        r.linkLost()
        let closedGot = r.track(heat(400), at: at(600))
        let closed = try #require(closedGot)
        #expect(closed.id == first && closed.ending == .linkLost && closed.end == at(8))
        let second = try #require(r.open)
        #expect(second.id != first && second.start == at(600) && second.joinedLate)
    }

    @Test func aDifferentPresetAfterADropIsASecondSession() throws {
        var r = SessionRecorder()
        _ = r.track(idle(), at: at(0))
        _ = r.track(heat(300, preset: 2, target: 500), at: at(1))
        _ = r.track(heat(498, preset: 2, target: 500), at: at(8))
        r.linkLost()
        let closedGot = r.track(heat(300, preset: 4, target: 600), at: at(30))
        let closed = try #require(closedGot)
        #expect(closed.preset == 2 && closed.ending == .linkLost)
        #expect(r.open?.preset == 4 && r.open?.targetF == 600)
    }

    @Test func aSessionSurvivesTheAppBeingKilled() throws {
        var r = SessionRecorder()
        _ = r.track(idle(), at: at(0))
        _ = r.track(heat(300), at: at(1))
        _ = r.track(heat(498, left: 30), at: at(8))
        let saved = try JSONEncoder().encode(r)

        // Relaunched in time: the same session carries on.
        var quick = try JSONDecoder().decode(SessionRecorder.self, from: saved)
        quick.restored()
        #expect(quick.canResume(at: at(20)))
        do { let got = quick.track(heat(480, left: 18), at: at(20)); #expect(got == nil) }
        #expect(quick.open?.id == r.open?.id && quick.open?.joinedLate == false)

        // Relaunched the next day: it is closed out, not lost and not resumed.
        var late = try JSONDecoder().decode(SessionRecorder.self, from: saved)
        late.restored()
        #expect(!late.canResume(at: at(86_400)))
        let eGot = late.abandon()
        let e = try #require(eGot)
        #expect(e.id == r.open?.id && e.ending == .linkLost && e.end == at(8) && e.peakF == 498)
    }
}

// MARK: - Stored history

/// Exactly what version 1 wrote to UserDefaults: `JSONEncoder` over the
/// original eight-field struct, dates as seconds since 2001.
private let legacyBlob = Data("""
[{"id":"5B7C1E0A-6F1D-4C7B-9A53-0E3B1D2F4A10","start":781234567.125,"end":781234612.5,"targetF":500,\
"profile":"Descent","holdSeconds":30,"peakF":503,"extended":false},\
{"id":"0E3B1D2F-9A53-4C7B-6F1D-5B7C1E0A4A10","start":781230000,"peakF":0,"extended":true}]
""".utf8)

@Suite struct SessionArchiveTests {
    @Test func historyFromTheFirstFormatStillLoads() throws {
        let h = try SessionArchive.decode(legacyBlob)
        #expect(h.count == 2)
        #expect(h[0].id == UUID(uuidString: "5B7C1E0A-6F1D-4C7B-9A53-0E3B1D2F4A10"))
        #expect(h[0].start == Date(timeIntervalSinceReferenceDate: 781234567.125))
        #expect(h[0].end == Date(timeIntervalSinceReferenceDate: 781234612.5))
        #expect(h[0].targetF == 500 && h[0].profile == "Descent" && h[0].holdSeconds == 30)
        #expect(h[0].peakF == 503 && !h[0].extended)
        #expect(h[0].ending == nil && h[0].preset == nil && h[0].trace.isEmpty && !h[0].joinedLate)
        #expect(h[1].end == nil && h[1].targetF == nil && h[1].extended)
    }

    @Test func theNewFormatRoundTrips() throws {
        let full = SessionRecord(start: at(0), end: at(45), targetF: 550, profile: "Hill", holdSeconds: 40, peakF: 552,
                                 extended: true, preset: 3, ending: .stopped, heatUpSeconds: 19, joinedLate: true,
                                 trace: [HeatSample(t: 0, f: 72), HeatSample(t: 1, f: 140), HeatSample(t: 19, f: 545)])
        let bare = SessionRecord(start: at(100), peakF: 0)
        let old = try SessionArchive.decode(legacyBlob)
        let all = [full, bare] + old
        #expect(try SessionArchive.decode(SessionArchive.encode(all)) == all)
    }

    @Test func aTraceIsStoredCompactly() throws {
        let e = SessionRecord(start: at(0), peakF: 1, trace: [HeatSample(t: 3, f: 451)])
        let json = String(decoding: try SessionArchive.encode([e]), as: UTF8.self)
        #expect(json.contains("\"trace\":[[3,451]]"))
        #expect(json.contains("\"version\":2"))
    }

    @Test func aBuildWithTheOldStructCanReadNewEntries() throws {
        struct V1: Codable {
            let id: UUID
            let start: Date
            var end: Date?
            var targetF: Int?
            var profile: String?
            var holdSeconds: Int?
            var peakF: Int
            var extended = false
        }
        struct File: Codable { var entries: [V1] }
        let e = SessionRecord(start: at(0), end: at(45), targetF: 550, peakF: 552, preset: 3, ending: .completed,
                              trace: [HeatSample(t: 0, f: 72)])
        let v1 = try JSONDecoder().decode(File.self, from: SessionArchive.encode([e])).entries
        #expect(v1.count == 1 && v1[0].id == e.id && v1[0].peakF == 552 && v1[0].end == at(45))
    }

    @Test func valuesFromAFutureVersionDoNotDropTheSession() throws {
        let json = Data("""
        {"version":7,"entries":[{"id":"5B7C1E0A-6F1D-4C7B-9A53-0E3B1D2F4A10","start":781234567,"peakF":480,\
        "extended":false,"ending":"vaporized","preset":"three","trace":"none","mood":{"x":1}}]}
        """.utf8)
        let h = try SessionArchive.decode(json)
        #expect(h.count == 1 && h[0].peakF == 480)
        #expect(h[0].ending == nil && h[0].preset == nil && h[0].trace.isEmpty)
    }

    @Test func oneUnreadableEntryDoesNotLoseTheRest() throws {
        let json = Data("""
        [{"id":"5B7C1E0A-6F1D-4C7B-9A53-0E3B1D2F4A10","start":781234567,"peakF":480,"extended":false},\
        {"id":"not a uuid","start":781234567,"peakF":1,"extended":false},\
        42,\
        {"id":"0E3B1D2F-9A53-4C7B-6F1D-5B7C1E0A4A10","start":781230000,"peakF":510,"extended":false}]
        """.utf8)
        #expect(try SessionArchive.decode(json).map(\.peakF) == [480, 510])
    }

    @Test func dataThatIsNotHistoryThrows() {
        #expect(throws: (any Error).self) { try SessionArchive.decode(Data("{\"hello\":1}".utf8)) }
        #expect(throws: (any Error).self) { try SessionArchive.decode(Data([0xFF, 0x00])) }
    }
}

@Suite struct SessionStoreTests {
    private func tempStore() -> SessionStore {
        SessionStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent("rigkit-\(UUID().uuidString)"))
    }

    @Test func legacyHistoryMovesIntoTheFileOnce() throws {
        let store = tempStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        #expect(store.load().isEmpty)
        let first = store.load(legacy: legacyBlob)
        #expect(first.count == 2)
        #expect(FileManager.default.fileExists(atPath: store.historyURL.path))

        // From now on the file is the truth, whatever the old blob says.
        let added = [SessionRecord(start: at(0), end: at(40), peakF: 500, ending: .completed)] + first
        try store.save(added)
        #expect(store.load(legacy: legacyBlob) == added)
        #expect(store.load(legacy: nil) == added)
    }

    @Test func anUnreadableFileIsSetAsideNotOverwritten() throws {
        let store = tempStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        try FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
        let garbage = Data("{\"version\":2,\"entries\":[{\"id\":".utf8)
        try garbage.write(to: store.historyURL)

        #expect(store.load(legacy: legacyBlob).count == 2, "falls back to the old blob")
        let files = try FileManager.default.contentsOfDirectory(atPath: store.directory.path)
        let aside = try #require(files.first { $0.hasPrefix("history.unreadable-") })
        #expect(try Data(contentsOf: store.directory.appendingPathComponent(aside)) == garbage)
    }

    @Test func theSessionInProgressIsSavedAndCleared() throws {
        let store = tempStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        #expect(store.loadRecorder() == nil)
        var r = SessionRecorder()
        _ = r.track(idle(), at: at(0))
        _ = r.track(heat(300), at: at(1))
        store.saveRecorder(r)
        #expect(store.loadRecorder()?.open?.id == r.open?.id)
        _ = r.track(idle(), at: at(30))
        store.saveRecorder(r)
        #expect(store.loadRecorder() == nil)
        #expect(!FileManager.default.fileExists(atPath: store.openURL.path))
    }
}
