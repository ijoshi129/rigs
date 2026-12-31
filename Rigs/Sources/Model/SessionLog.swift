import Foundation
import Observation
import RigKit

/// One logged heat cycle. The type, its file format and the rules for
/// recording it live in RigKit, where `swift test` covers them.
typealias SessionEntry = SessionRecord

/// The session history, kept on this phone only.
///
/// Finished sessions are in `history.json` in Application Support. The
/// session in progress is saved beside it every two seconds, so a heat that
/// is cut short by the app being killed or the link dropping is still logged.
@MainActor @Observable
final class SessionLog {
    private(set) var entries: [SessionEntry] = []
    /// The session running now, with its heat trace so far. Nil when idle.
    private(set) var current: SessionEntry?
    /// True while `current` is waiting for a dropped link to come back.
    private(set) var currentIsSuspended = false

    private var recorder = SessionRecorder()
    private let store: SessionStore
    private var lastSaved = Date.distantPast
    private var giveUp: Task<Void, Never>?
    /// Where version 1 kept the history. Read once, to move it into the file.
    private static let legacyKey = "rigs.history"
    private static let limit = 500

    init(store: SessionStore? = nil) {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        self.store = store ?? SessionStore(directory: dir)
        entries = self.store.load(legacy: UserDefaults.standard.data(forKey: Self.legacyKey))
        guard var saved = self.store.loadRecorder() else { return }
        // A session was running when the app last quit.
        saved.restored()
        recorder = saved
        if recorder.canResume(at: .now) {
            publish()
            waitForTheRig()
        } else {
            finish(recorder.abandon())
            self.store.saveRecorder(recorder)
        }
    }

    /// Feed every status that arrives over a live link.
    func track(_ reading: SessionRecorder.Reading, at now: Date = .now) {
        giveUp?.cancel()
        giveUp = nil
        let wasOpen = recorder.open != nil
        finish(recorder.track(reading, at: now))
        publish()
        let isOpen = recorder.open != nil
        if wasOpen != isOpen || (isOpen && now.timeIntervalSince(lastSaved) >= 2) {
            store.saveRecorder(recorder)
            lastSaved = now
        }
    }

    /// The app sent a stop; a session that ends right after is logged as stopped.
    func stopRequested() {
        recorder.stopRequested(at: .now)
    }

    /// The link dropped. A running session waits a while for it to come back,
    /// then is logged as cut short at the moment it was last seen.
    func linkLost() {
        recorder.linkLost()
        guard recorder.open != nil else { return }
        publish()
        store.saveRecorder(recorder)
        waitForTheRig()
    }

    func clear() {
        entries = []
        UserDefaults.standard.removeObject(forKey: Self.legacyKey)
        save()
    }

    private func waitForTheRig() {
        giveUp?.cancel()
        giveUp = Task { [weak self] in
            try? await Task.sleep(for: .seconds(SessionRecorder.resumeWindow + 5))
            guard !Task.isCancelled, let self else { return }
            finish(recorder.abandon())
            publish()
            store.saveRecorder(recorder)
        }
    }

    private func publish() {
        if current != recorder.open { current = recorder.open }
        if currentIsSuspended != recorder.suspended { currentIsSuspended = recorder.suspended }
    }

    private func finish(_ entry: SessionEntry?) {
        guard let entry else { return }
        entries = Array(([entry] + entries).prefix(Self.limit))
        save()
    }

    private func save() {
        do {
            try store.save(entries)
        } catch {
            Diagnostics.shared.record(.error, "saving the session history failed: \(error.localizedDescription)")
        }
    }
}
