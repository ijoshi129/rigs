import Foundation

/// One point on a session's heat trace.
public struct HeatSample: Codable, Equatable, Sendable {
    /// Seconds since the session started.
    public var t: Int
    /// Chamber temperature in °F.
    public var f: Int

    public init(t: Int, f: Int) {
        self.t = t
        self.f = f
    }

    /// Stored as `[t, f]` to keep a few hundred sessions small.
    public init(from decoder: any Decoder) throws {
        var c = try decoder.unkeyedContainer()
        t = try c.decode(Int.self)
        f = try c.decode(Int.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.unkeyedContainer()
        try c.encode(t)
        try c.encode(f)
    }
}

/// One logged heat cycle.
///
/// The first eight fields are the original format. Everything after them was
/// added later and is optional on disk, so history written by any earlier
/// version still loads, and an earlier version can still read what this writes.
public struct SessionRecord: Codable, Identifiable, Equatable, Sendable {
    /// How a session ended, as far as the phone could tell.
    public enum Ending: String, Codable, Sendable, CaseIterable {
        /// The hold ran out on its own.
        case completed
        /// Stopped from this app, and the rig confirmed it.
        case stopped
        /// Ended before the hold ran out with no stop from this app:
        /// most likely the button on the rig.
        case early
        /// The Bluetooth link dropped and the session was over, or the rig
        /// still gone, by the time anyone looked again. `end` is the last
        /// moment it was seen heating.
        case linkLost
    }

    public let id: UUID
    public let start: Date
    public var end: Date?
    public var targetF: Int?
    public var profile: String?
    public var holdSeconds: Int?
    public var peakF: Int
    public var extended: Bool

    /// The preset slot, 1 to 5.
    public var preset: Int?
    /// Nil for sessions logged before endings were recorded.
    public var ending: Ending?
    /// Seconds from the start until the chamber came within 5 °F of the target.
    public var heatUpSeconds: Int?
    /// The rig was already heating when the app first saw this session, so
    /// `start` is when the app joined, not when the heat began.
    public var joinedLate: Bool
    /// How far + and − on the rig had moved the session from `targetF`, in °F. Nil if they never did.
    public var shiftF: Int?
    /// Temperature over the session, at most one sample a second.
    public var trace: [HeatSample]

    public init(id: UUID = UUID(), start: Date, end: Date? = nil, targetF: Int? = nil, profile: String? = nil,
                holdSeconds: Int? = nil, peakF: Int, extended: Bool = false, preset: Int? = nil,
                ending: Ending? = nil, heatUpSeconds: Int? = nil, joinedLate: Bool = false,
                shiftF: Int? = nil, trace: [HeatSample] = []) {
        self.id = id
        self.start = start
        self.end = end
        self.targetF = targetF
        self.profile = profile
        self.holdSeconds = holdSeconds
        self.peakF = peakF
        self.extended = extended
        self.preset = preset
        self.ending = ending
        self.heatUpSeconds = heatUpSeconds
        self.joinedLate = joinedLate
        self.shiftF = shiftF
        self.trace = trace
    }

    /// Seconds from `start` to `end`; nil while the session is running.
    public var duration: TimeInterval? { end.map { max(0, $0.timeIntervalSince(start)) } }

    private enum CodingKeys: String, CodingKey {
        case id, start, end, targetF, profile, holdSeconds, peakF, extended
        case preset, ending, heatUpSeconds, joinedLate, shiftF, trace
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        start = try c.decode(Date.self, forKey: .start)
        end = try c.decodeIfPresent(Date.self, forKey: .end)
        targetF = try c.decodeIfPresent(Int.self, forKey: .targetF)
        profile = try c.decodeIfPresent(String.self, forKey: .profile)
        holdSeconds = try c.decodeIfPresent(Int.self, forKey: .holdSeconds)
        peakF = try c.decodeIfPresent(Int.self, forKey: .peakF) ?? 0
        extended = try c.decodeIfPresent(Bool.self, forKey: .extended) ?? false
        // The added fields never make an entry unreadable: a value this
        // version does not understand is dropped, not the session.
        preset = (try? c.decodeIfPresent(Int.self, forKey: .preset)) ?? nil
        ending = ((try? c.decodeIfPresent(String.self, forKey: .ending)) ?? nil).flatMap(Ending.init(rawValue:))
        heatUpSeconds = (try? c.decodeIfPresent(Int.self, forKey: .heatUpSeconds)) ?? nil
        joinedLate = ((try? c.decodeIfPresent(Bool.self, forKey: .joinedLate)) ?? nil) ?? false
        shiftF = (try? c.decodeIfPresent(Int.self, forKey: .shiftF)) ?? nil
        trace = ((try? c.decodeIfPresent([HeatSample].self, forKey: .trace)) ?? nil) ?? []
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(start, forKey: .start)
        try c.encodeIfPresent(end, forKey: .end)
        try c.encodeIfPresent(targetF, forKey: .targetF)
        try c.encodeIfPresent(profile, forKey: .profile)
        try c.encodeIfPresent(holdSeconds, forKey: .holdSeconds)
        try c.encode(peakF, forKey: .peakF)
        try c.encode(extended, forKey: .extended)
        try c.encodeIfPresent(preset, forKey: .preset)
        try c.encodeIfPresent(ending, forKey: .ending)
        try c.encodeIfPresent(heatUpSeconds, forKey: .heatUpSeconds)
        if joinedLate { try c.encode(true, forKey: .joinedLate) }
        try c.encodeIfPresent(shiftF, forKey: .shiftF)
        if !trace.isEmpty { try c.encode(trace, forKey: .trace) }
    }
}

// MARK: - Recording

/// Turns the rig's status packets into session records.
///
/// Pure and clock-free: every call is given the time, so the whole life of a
/// session (start, link drop, resume, stop, app relaunch) can be tested.
/// It is `Codable` so a session in progress survives the app being killed.
public struct SessionRecorder: Codable, Equatable, Sendable {
    /// What one status packet says, already resolved against the presets.
    public struct Reading: Equatable, Sendable {
        public var heating: Bool
        public var fahrenheit: Int?
        public var secondsRemaining: Int
        public var targetF: Int?
        public var profile: String?
        public var holdSeconds: Int?
        public var preset: Int?
        public var extended: Bool
        /// Degrees the session was moved by on the rig. `targetF` stays the preset's own.
        public var shiftF: Int

        public init(heating: Bool, fahrenheit: Int? = nil, secondsRemaining: Int = 0, targetF: Int? = nil,
                    profile: String? = nil, holdSeconds: Int? = nil, preset: Int? = nil, extended: Bool = false, shiftF: Int = 0) {
            self.heating = heating
            self.fahrenheit = fahrenheit
            self.secondsRemaining = secondsRemaining
            self.targetF = targetF
            self.profile = profile
            self.holdSeconds = holdSeconds
            self.preset = preset
            self.extended = extended
            self.shiftF = shiftF
        }
    }

    /// A session whose link dropped is picked up again if the rig is still
    /// heating the same preset this soon after it was last seen.
    public static let resumeWindow: TimeInterval = 90
    /// A session that ends this soon after a stop from the app was stopped by it.
    public static let stopWindow: TimeInterval = 15
    public static let traceLimit = 240

    /// The session in progress, with its trace so far.
    public private(set) var open: SessionRecord?
    /// True while the link is down, or after a relaunch, with a session open.
    public private(set) var suspended = false
    public private(set) var lastSeen: Date?
    private var lastRemaining = 0
    private var stopRequestedAt: Date?
    private var reachedTarget = false
    private var traceStride = 1
    /// Whether the rig has been seen idle on this link. Not saved.
    private var sawIdle = false

    private enum CodingKeys: String, CodingKey {
        case open, suspended, lastSeen, lastRemaining, stopRequestedAt, reachedTarget, traceStride
    }

    public init() {}

    /// Feed every status that arrives over a live link. Returns a session
    /// when one has just finished and is worth keeping.
    public mutating func track(_ r: Reading, at now: Date) -> SessionRecord? {
        guard r.heating else {
            sawIdle = true
            return close(at: now)
        }

        var finished: SessionRecord?
        if let e = open, suspended {
            let gap = now.timeIntervalSince(lastSeen ?? e.start)
            let samePreset = e.preset == nil || r.preset == nil || e.preset == r.preset
            let sameTarget = e.targetF == nil || r.targetF == nil || e.targetF == r.targetF
            if gap > Self.resumeWindow || !samePreset || !sameTarget {
                // A different heat: the old one ended while nobody was watching.
                finished = close(at: now)
            }
            suspended = false
        }

        var e = open ?? SessionRecord(start: now, targetF: r.targetF, profile: r.profile, holdSeconds: r.holdSeconds,
                                      peakF: r.fahrenheit ?? 0, preset: r.preset, joinedLate: !sawIdle)
        if open == nil {
            traceStride = 1
            stopRequestedAt = nil
            reachedTarget = false
        }
        let t = max(0, Int(now.timeIntervalSince(e.start).rounded()))
        if let f = r.fahrenheit {
            if f > e.peakF { e.peakF = f }
            if let target = e.targetF, f >= target + r.shiftF - 5 {
                reachedTarget = true
                if e.heatUpSeconds == nil, !e.joinedLate { e.heatUpSeconds = t }
            }
            if e.trace.last.map({ t - $0.t >= traceStride }) ?? true {
                e.trace.append(HeatSample(t: t, f: f))
                if e.trace.count > Self.traceLimit {
                    // Halve the resolution instead of losing the start.
                    e.trace = e.trace.enumerated().filter { $0.offset % 2 == 0 }.map(\.element)
                    traceStride *= 2
                }
            }
        }
        if r.extended { e.extended = true }
        // Back at 0 after a move still counts as moved: the trace has the bump in it.
        if r.shiftF != 0 || e.shiftF != nil { e.shiftF = r.shiftF }
        lastSeen = now
        lastRemaining = r.secondsRemaining
        open = e
        return finished
    }

    /// The app sent a stop. If the session ends soon after, it is logged as stopped.
    public mutating func stopRequested(at now: Date) {
        if open != nil { stopRequestedAt = now }
    }

    /// The link dropped. The open session waits for the rig to come back.
    public mutating func linkLost() {
        sawIdle = false
        if open != nil { suspended = true }
    }

    /// Call after loading a saved recorder at launch: whatever was open was
    /// last seen by a process that no longer exists.
    public mutating func restored() {
        linkLost()
    }

    /// True while a suspended session could still be picked up at `now`.
    public func canResume(at now: Date) -> Bool {
        guard let e = open, suspended else { return false }
        return now.timeIntervalSince(lastSeen ?? e.start) <= Self.resumeWindow
    }

    /// Closes a suspended session for good: the rig did not come back.
    public mutating func abandon() -> SessionRecord? {
        guard open != nil, suspended else { return nil }
        return close(at: lastSeen ?? .distantPast)
    }

    private mutating func close(at now: Date) -> SessionRecord? {
        guard var e = open else { return nil }
        if suspended {
            e.end = lastSeen ?? e.start
            e.ending = .linkLost
        } else {
            e.end = now
            if let s = stopRequestedAt, now.timeIntervalSince(s) <= Self.stopWindow {
                e.ending = .stopped
            } else if reachedTarget, lastRemaining <= 3 {
                e.ending = .completed
            } else {
                e.ending = .early
            }
        }
        open = nil
        suspended = false
        lastSeen = nil
        lastRemaining = 0
        stopRequestedAt = nil
        reachedTarget = false
        traceStride = 1
        // A two-second abort is noise; keep sessions that got warm or ran a while.
        return e.peakF >= 200 || (e.duration ?? 0) > 10 ? e : nil
    }
}

// MARK: - Storage

/// The history file's format: `{"version": 2, "entries": [...]}`.
/// Version 1 was a bare array in UserDefaults; both decode here.
public enum SessionArchive {
    public static let version = 2

    private struct File: Codable {
        var version: Int
        var entries: [Lossy]
    }

    /// One entry that could not be read does not take the rest with it.
    private struct Lossy: Codable {
        var record: SessionRecord?
        init(_ r: SessionRecord) { record = r }
        init(from decoder: any Decoder) throws { record = try? SessionRecord(from: decoder) }
        func encode(to encoder: any Encoder) throws { try record?.encode(to: encoder) }
    }

    public static func encode(_ records: [SessionRecord]) throws -> Data {
        try JSONEncoder().encode(File(version: version, entries: records.map(Lossy.init)))
    }

    /// Reads the current format or the original bare array. Throws only
    /// when the data is neither.
    public static func decode(_ data: Data) throws -> [SessionRecord] {
        let decoder = JSONDecoder()
        if let file = try? decoder.decode(File.self, from: data) {
            return file.entries.compactMap(\.record)
        }
        return try decoder.decode([Lossy].self, from: data).compactMap(\.record)
    }
}

/// Keeps the history and the session in progress as files in one directory.
public struct SessionStore: Sendable {
    public let directory: URL
    public var historyURL: URL { directory.appendingPathComponent("history.json") }
    public var openURL: URL { directory.appendingPathComponent("session-open.json") }

    public init(directory: URL) {
        self.directory = directory
    }

    /// Loads the history. `legacy` is the version 1 blob, if there is one:
    /// it is used, and written to the file, only when no readable file exists.
    /// A file that cannot be read is moved aside, never overwritten.
    public func load(legacy: Data? = nil) -> [SessionRecord] {
        let fm = FileManager.default
        if fm.fileExists(atPath: historyURL.path) {
            if let data = try? Data(contentsOf: historyURL), let records = try? SessionArchive.decode(data) {
                return records
            }
            let aside = directory.appendingPathComponent("history.unreadable-\(Int(Date().timeIntervalSince1970)).json")
            try? fm.moveItem(at: historyURL, to: aside)
        }
        guard let legacy, let records = try? SessionArchive.decode(legacy) else { return [] }
        try? save(records)
        return records
    }

    public func save(_ records: [SessionRecord]) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try SessionArchive.encode(records).write(to: historyURL, options: .atomic)
    }

    /// The recorder saved by an earlier launch, if a session was in progress.
    public func loadRecorder() -> SessionRecorder? {
        guard let data = try? Data(contentsOf: openURL) else { return nil }
        return try? JSONDecoder().decode(SessionRecorder.self, from: data)
    }

    /// Saves the recorder while a session is open; removes the file otherwise.
    public func saveRecorder(_ recorder: SessionRecorder) {
        guard recorder.open != nil, let data = try? JSONEncoder().encode(recorder) else {
            try? FileManager.default.removeItem(at: openURL)
            return
        }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: openURL, options: .atomic)
    }
}
