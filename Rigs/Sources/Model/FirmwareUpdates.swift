import Foundation
import Observation
import RigKit

/// Asks Dr. Dabber once a day whether there is new firmware for the Switch 2,
/// and what it changes. These two requests are the only ones Rigs makes to
/// the internet; they carry nothing about the owner or the rig.
@MainActor @Observable
final class FirmwareUpdates {
    private(set) var record = FirmwareUpdate.Record()
    private(set) var isChecking = false
    /// Why the last check the owner asked for didn't work.
    private(set) var problem: String?

    private static let key = "rigs.firmware"
    private let saves: Bool
    private let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 15
        c.timeoutIntervalForResource = 30
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.httpShouldSetCookies = false
        return URLSession(configuration: c)
    }()

    init() {
        #if DEBUG
        if let scene = DebugLaunch.firmware {
            saves = false
            record = Self.sample(scene)
            return
        }
        #endif
        saves = true
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode(FirmwareUpdate.Record.self, from: data) { record = saved }
    }

    static var isOn: Bool { UserDefaults.standard.object(forKey: Prefs.firmwareCheck) as? Bool ?? true }

    func checkIfDue() {
        guard saves, Self.isOn, record.isDue(at: .now) else { return }
        Task { await check(asked: false) }
    }

    func check(asked: Bool = true) async {
        guard saves, !isChecking else { return }
        isChecking = true
        defer { isChecking = false }
        do {
            guard let latest = FirmwareUpdate.latest(inManifest: try await load(FirmwareUpdate.manifestURL, limit: 20_000)) else {
                throw RigKitError.unsupported("no version in the answer")
            }
            // The notes are a bonus: without them the version still counts.
            let page = try? await load(FirmwareUpdate.notesURL, limit: 2_000_000)
            let notes = page.map { FirmwareUpdate.notes(inPage: String(decoding: $0, as: UTF8.self)) }
            update { $0.checked(latest: latest, notes: notes, at: .now) }
            problem = nil
            Diagnostics.shared.record(.app, "firmware check: latest \(latest), notes for \(notes?.first?.version ?? "none")")
        } catch {
            if asked { problem = "Couldn't reach Dr. Dabber. Check your connection and try again." }
            Diagnostics.shared.record(.app, "firmware check failed: \(error.localizedDescription)")
        }
    }

    private func load(_ url: URL, limit: Int) async throws -> Data {
        let (data, response) = try await session.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200, data.count <= limit else {
            throw RigKitError.unsupported("answer \((response as? HTTPURLResponse)?.statusCode ?? 0), \(data.count) bytes")
        }
        return data
    }

    func rigReported(_ version: String?) { if let version { update { $0.rigReported(version) } } }
    func dismiss() { update { $0.dismiss() } }
    func markInstalled() { update { $0.markInstalled() } }

    private func update(_ change: (inout FirmwareUpdate.Record) -> Void) {
        var next = record
        change(&next)
        guard next != record else { return }
        record = next
        if saves { UserDefaults.standard.set(try? JSONEncoder().encode(next), forKey: Self.key) }
    }

    #if DEBUG
    /// `-firmware new|current`: a made-up answer, nothing fetched or saved.
    private static func sample(_ scene: String) -> FirmwareUpdate.Record {
        var r = FirmwareUpdate.Record()
        r.installed = "SW2-261202"
        let old = FirmwareUpdate.Notes(version: "SW2-261130", date: "12/01/26", lines: [
            .heading("General Notes"), .bullet("Holiday Light Modes"), .bullet("Quick Adjust Temperature"),
            .heading("Quick Adjust Temperature"), .text("Press + or − during a heating cycle to move the temperature by 5 °F per click, up to 50 °F."),
        ])
        let new = FirmwareUpdate.Notes(version: "SW2-270115", date: "01/16/27", lines: [
            .heading("General Notes"), .bullet("Sample release"), .bullet("Bug fixes"),
            .heading("Sample release"), .text("This is made-up text for checking the layout. It is not a real update."),
        ])
        r.checked(latest: scene == "new" ? "SW2-270115" : "SW2-261202", notes: scene == "new" ? [new, old] : [old], at: .now)
        return r
    }
    #endif
}
