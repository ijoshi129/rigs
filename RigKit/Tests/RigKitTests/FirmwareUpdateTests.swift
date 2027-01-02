import Foundation
import Testing
@testable import RigKit

/// Cut from the real page, 1 January 2027.
private let page = """
<html><head><meta name="description" content="SW2 Firmware Version: SW2-999999"></head><body><p>Menu</p>
<article id="fullArticle"><h1 class="title">Dr. Dabber App Patch Notes</h1>
<h2 style="text-align: center;">App Updates</h2>
<p><b>App Version: V2.1.27</b></p>
<p><b>SW2 Firmware Version: SW2-261130</b></p>
<p><b>Switch GO Firmware Version: SWG-261130</b></p>
<p><b>Live Date: 12/01/26</b></p>
<br>
<p><b>General Notes</b></p>
<ul>
 <li>Cycle Between Celsius &amp; Fahrenheit Via Settings</li>
</ul>
<p>Please ensure your smartphone and apps are up to date before installing this patch.</p>
<p><b>Quick Adjust Temperature:</b></p>
<p>Press&nbsp;(+) or (-) to adjust by 5 °F. Only the <b>(d)</b> button cancels. &nbsp;</p>
<hr role="separator">
<p><b>Firmware Version SW2-260323 </b></p>
<p><b>Live Date: 03/24/26</b></p>
<p><b>Bug Fix</b></p>
<ul>
 <li>Heating delay bug resolved.</li>
</ul>
<hr role="separator">
<p>Nothing with a version here.</p>
</article><p>SW2-888888 footer</p></body></html>
"""

@Suite struct FirmwareUpdateTests {
    private func note(_ v: String) -> FirmwareUpdate.Notes { .init(version: v, lines: [.text("x")]) }

    @Test func theChipsStockTextIsNotAVersion() {
        #expect(Switch2.Firmware(Data("Software Revision".utf8)) == nil)
        #expect(Switch2.Firmware(Data("SWG-261130".utf8))?.device == "SWG-261130")
        #expect(!Switch2.Firmware.isVersion("SW2-26113"))
    }

    @Test func aVersionInAnotherFieldIsFound() async throws {
        let transport = MockTransport()
        transport.onRead = { id in Data((id == Switch2.UUIDs.hardwareRevision ? "SW2-261202" : "Software Revision").utf8) }
        let dev = Switch2Device(transport: transport)
        try await dev.connect()
        try await withTimeout(.seconds(5)) { while await dev.state.firmware == nil { try await Task.sleep(for: .milliseconds(5)) } }
        #expect(await dev.state.firmware?.device == "SW2-261202")
        await dev.disconnect()
    }

    @Test func theManifestNamesTheLatest() {
        #expect(FirmwareUpdate.latest(inManifest: Data(#"{"url":"https://x/y.bin","version":"SW2-261202","mandatory":true}"#.utf8)) == "SW2-261202")
        #expect(FirmwareUpdate.latest(inManifest: Data(#"{"version":"oops"}"#.utf8)) == nil)
        #expect(FirmwareUpdate.latest(inManifest: Data("<html>".utf8)) == nil)
    }

    @Test func versionsCompareByDate() {
        #expect(FirmwareUpdate.isNewer("SW2-270105", than: "SW2-261202"))
        #expect(!FirmwareUpdate.isNewer("SW2-261202", than: "SW2-261202"))
        #expect(!FirmwareUpdate.isNewer("junk", than: "SW2-261202"))
    }

    @Test func thePageBecomesNotesPerVersion() throws {
        let n = FirmwareUpdate.notes(inPage: page)
        #expect(n.map(\.version) == ["SW2-261130", "SW2-260323"])
        #expect(n[0].date == "12/01/26")
        #expect(n[0].lines == [
            .heading("General Notes"), .bullet("Cycle Between Celsius & Fahrenheit Via Settings"),
            .heading("Quick Adjust Temperature"), .text("Press (+) or (-) to adjust by 5 °F. Only the (d) button cancels."),
        ])
        #expect(n[1].lines == [.heading("Bug Fix"), .bullet("Heating delay bug resolved.")])
        #expect(FirmwareUpdate.notes(inPage: "<p>gone</p>").isEmpty)
    }

    @Test func entitiesAreReadOnce() {
        #expect(FirmwareUpdate.plain("a &#39;b&#x27; &amp;lt; <i>c</i><br/>d") == "a 'b' &lt; c d")
    }

    @Test func theFirstCheckIsNotNewsButTheNextVersionIs() {
        var r = FirmwareUpdate.Record()
        let now = Date(timeIntervalSince1970: 1_000_000)
        #expect(r.isDue(at: now))
        r.checked(latest: "SW2-261202", notes: [note("SW2-261130")], at: now)
        #expect(r.update == nil && !r.latestHasNotes && r.relevantNotes.map(\.version) == ["SW2-261130"])
        #expect(!r.isDue(at: now.addingTimeInterval(3600)) && r.isDue(at: now.addingTimeInterval(90_000)))

        r.checked(latest: "SW2-270110", notes: [note("SW2-270110"), note("SW2-270104"), note("SW2-261130")], at: now)
        #expect(r.announced == "SW2-270110" && r.latestHasNotes)
        #expect(r.relevantNotes.map(\.version) == ["SW2-270110", "SW2-270104"])
        r.dismiss()
        #expect(r.announced == nil && r.update == "SW2-270110", "closing the notice doesn't hide it from Settings")
        // A newer one is announced again.
        r.checked(latest: "SW2-270201", notes: nil, at: now)
        #expect(r.announced == "SW2-270201" && r.notes.count == 3)
        r.markInstalled()
        #expect(r.update == nil)
    }

    @Test func aRigThatSaysItsVersionIsBelieved() {
        var r = FirmwareUpdate.Record()
        r.rigReported("SW2-260929")
        r.checked(latest: "SW2-261202", notes: nil, at: .now)
        #expect(r.update == "SW2-261202")
        r.rigReported("Software R")
        #expect(r.installed == "SW2-260929")
        r.rigReported("SW2-261202")
        #expect(r.update == nil)
    }
}
