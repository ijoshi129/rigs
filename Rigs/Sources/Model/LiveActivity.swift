import ActivityKit
import Foundation
import os
import RigKit
import SwiftUI

/// Starts a Live Activity when a session starts, keeps it current from the
/// rig's status packets, and ends it when heating stops.
///
/// Every live update carries a stale date. If the app stops sending them
/// (killed, or suspended with the link gone) the system marks the activity
/// stale and it draws itself as out of touch, instead of showing a heat or
/// a countdown nobody is checking any more.
@MainActor
final class LiveActivityController {
    private let log = Logger(subsystem: "org.monklabs.rigs", category: "LiveActivity")
    private var activity: Activity<RigActivityAttributes>?
    private var lastSent: RigActivityAttributes.ContentState?
    private var lastSentAt = Date.distantPast
    private var startF: Int?
    /// Lowest and highest readings since the timer started. Nil while warming
    /// up. Descent and Valley go below the preset's temperature on purpose,
    /// so once set it stays set until the session ends.
    private var timed: ClosedRange<Int>?
    private var giveUp: Task<Void, Never>?
    /// Activities left by an earlier launch are dealt with on the first status.
    private var checkedLeftovers = false
    /// A refused request is not repeated on every status packet.
    private var retryAfter = Date.distantPast
    /// How long a dropped link may stay "Reconnecting…" before the activity ends.
    private static let lostGrace: Duration = .seconds(180)

    func update(_ state: Switch2.State, rigName: String) {
        guard let status = state.status else { return }
        let preset = state.runningPreset
        let target = preset?.fahrenheit ?? status.temperatureFahrenheit
        let hold = (preset?.holdSeconds ?? 30) + status.sessionExtend * 10

        giveUp?.cancel()
        giveUp = nil

        if !checkedLeftovers {
            checkedLeftovers = true
            adoptLeftover(keep: status.sessionActive)
        }

        if !status.sessionActive {
            timed = nil
            if activity != nil { end() }
            return
        }

        let f = status.temperatureFahrenheit
        if activity == nil { startF = f }
        if f >= target - 5 || timed != nil || lastSent?.motion != nil {
            timed = min(f, timed?.lowerBound ?? f)...max(f, timed?.upperBound ?? f)
        }
        let holding = timed != nil
        let motion = timed.map {
            TimedHeat.motion(preset?.profile, now: f, low: $0.lowerBound, high: $0.upperBound,
                             elapsed: max(0, hold - status.sessionSecondsRemaining), points: preset?.curvePoints ?? []).word
        }
        let content = RigActivityAttributes.ContentState(
            phase: holding ? .holding : .heating,
            temperatureF: f,
            targetF: target,
            holdEnds: holding && status.sessionSecondsRemaining > 0 ? Date.now.addingTimeInterval(Double(status.sessionSecondsRemaining)) : nil,
            holdSeconds: hold,
            startF: startF,
            extendSteps: status.sessionExtend,
            motion: motion
        )

        if activity == nil {
            guard Date.now >= retryAfter else { return }
            guard ActivityAuthorizationInfo().areActivitiesEnabled else {
                log.notice("Live Activities are turned off for Rigs")
                retryAfter = .now.addingTimeInterval(30)
                return
            }
            let units = UserDefaults.standard.string(forKey: Prefs.units) == Units.c.rawValue
            let attributes = RigActivityAttributes(rigName: rigName, profile: preset?.profile?.name ?? "Session", unitsCelsius: units)
            do {
                activity = try Activity.request(attributes: attributes, content: Self.wrap(content))
                lastSent = content
                lastSentAt = .now
            } catch {
                // Usually: the session began on the rig while the app was in the background.
                log.error("Live Activity request failed: \(error.localizedDescription, privacy: .public)")
                retryAfter = .now.addingTimeInterval(5)
            }
            return
        }

        // The countdown ticks on its own; only send when something visible changes,
        // and the temperature at most once a second.
        guard let last = lastSent else { return }
        let phaseChanged = last.phase != content.phase || last.holdSeconds != content.holdSeconds || last.motion != content.motion || last.targetF != content.targetF
        let drift = abs((last.holdEnds?.timeIntervalSince1970 ?? 0) - (content.holdEnds?.timeIntervalSince1970 ?? 0)) > 2
        let tempChanged = last.temperatureF != content.temperatureF && Date.now.timeIntervalSince(lastSentAt) >= 1
        // Even with nothing new to show, say "still here" before the stale date passes.
        let keepAlive = Date.now.timeIntervalSince(lastSentAt) >= 30
        guard phaseChanged || drift || tempChanged || keepAlive else { return }
        lastSent = content
        lastSentAt = .now
        guard let id = activity?.id else { return }
        Task { await Self.push(id: id, content) }
    }

    /// The link dropped: show "Reconnecting…" and end the activity if the rig
    /// doesn't come back. The next status after a reconnect resumes it.
    func linkLost() {
        guard let id = activity?.id, var content = lastSent, content.phase != .lost else { return }
        content.phase = .lost
        content.holdEnds = nil
        lastSent = content
        lastSentAt = .now
        Task { await Self.push(id: id, content) }
        giveUp?.cancel()
        giveUp = Task { [weak self] in
            try? await Task.sleep(for: Self.lostGrace)
            guard !Task.isCancelled else { return }
            self?.endLost()
        }
    }

    private func endLost() {
        guard let a = activity, let final = lastSent else { return }
        activity = nil
        lastSent = nil
        let id = a.id
        Task { await Self.finish(id: id, final, after: 8) }
    }

    /// The rig reported the session over.
    func end() {
        giveUp?.cancel()
        giveUp = nil
        guard let a = activity, var final = lastSent else { return }
        activity = nil
        lastSent = nil
        final.phase = .done
        final.holdEnds = nil
        let id = a.id
        Task { await Self.finish(id: id, final, after: 8) }
    }

    /// Takes the activity down at once, with no "Done": used when the rig is
    /// forgotten, so nothing is left on the Lock Screen that can't be updated.
    func dismiss() {
        giveUp?.cancel()
        giveUp = nil
        activity = nil
        lastSent = nil
        Task { await Self.endAll() }
    }

    /// An activity from an earlier launch: carry on with it if the rig is
    /// still heating, otherwise close it. Never leaves two on screen.
    private func adoptLeftover(keep: Bool) {
        guard activity == nil else { return }
        let left = Activity<RigActivityAttributes>.activities.filter { $0.activityState != .ended && $0.activityState != .dismissed }
        guard let first = left.first else { return }
        var extra = left.dropFirst().map(\.id)
        if keep {
            activity = first
            lastSent = first.content.state
            lastSentAt = .distantPast
            startF = first.content.state.startF
        } else {
            extra.append(first.id)
        }
        guard !extra.isEmpty else { return }
        Task {
            for id in extra { await Self.finishAsDone(id: id) }
        }
    }

    /// Call once at launch. An activity that outlived the last process shows
    /// "Reconnecting…" until the rig is heard from, and is ended if it never is.
    static func sweepAtLaunch() {
        Task {
            let ids = await markLeftoversLost()
            guard !ids.isEmpty else { return }
            try? await Task.sleep(for: lostGrace)
            await endStillLost(ids)
        }
    }

    // MARK: Off the main actor

    private nonisolated static func wrap(_ content: RigActivityAttributes.ContentState) -> ActivityContent<RigActivityAttributes.ContentState> {
        .init(state: content, staleDate: staleDate(for: content))
    }

    /// When the content can no longer be trusted without a newer update.
    nonisolated static func staleDate(for content: RigActivityAttributes.ContentState, now: Date = .now) -> Date? {
        switch content.phase {
        case .heating: now.addingTimeInterval(90)
        case .holding: max(content.holdEnds ?? now, now).addingTimeInterval(45)
        case .lost, .done: nil
        }
    }

    // Activity isn't Sendable, so look it up by id off the main actor.
    private nonisolated static func find(_ id: String) -> Activity<RigActivityAttributes>? {
        Activity<RigActivityAttributes>.activities.first { $0.id == id }
    }

    private nonisolated static func push(id: String, _ content: RigActivityAttributes.ContentState) async {
        await find(id)?.update(wrap(content))
    }

    private nonisolated static func finish(id: String, _ content: RigActivityAttributes.ContentState, after seconds: Double) async {
        await find(id)?.end(.init(state: content, staleDate: nil), dismissalPolicy: .after(.now.addingTimeInterval(seconds)))
    }

    private nonisolated static func finishAsDone(id: String) async {
        guard let a = find(id) else { return }
        var final = a.content.state
        final.phase = .done
        final.holdEnds = nil
        await a.end(.init(state: final, staleDate: nil), dismissalPolicy: .after(.now.addingTimeInterval(4)))
    }

    private nonisolated static func endAll() async {
        for a in Activity<RigActivityAttributes>.activities {
            await a.end(nil, dismissalPolicy: .immediate)
        }
    }

    private nonisolated static func markLeftoversLost() async -> [String] {
        var ids: [String] = []
        for a in Activity<RigActivityAttributes>.activities where a.content.state.isLive {
            var content = a.content.state
            content.phase = .lost
            content.holdEnds = nil
            await a.update(.init(state: content, staleDate: nil))
            ids.append(a.id)
        }
        return ids
    }

    private nonisolated static func endStillLost(_ ids: [String]) async {
        for id in ids {
            guard let a = find(id), a.content.state.phase == .lost else { continue }
            await a.end(a.content, dismissalPolicy: .after(.now.addingTimeInterval(8)))
        }
    }
}
