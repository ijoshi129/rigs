import SwiftUI

/// Its own tab: the rig (name, battery, firmware, forget), the settings that
/// live on the rig, how the app displays things, and help.
struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(Switch2Controller.self) private var rig
    @Environment(SessionMemory.self) private var memory
    @AppStorage(Prefs.units) private var units: Units = .f
    @AppStorage(Prefs.heatColorsNumber) private var heatColors = true
    @AppStorage(Prefs.firmwareCheck) private var firmwareCheck = true
    @State private var showFirmware = DebugLaunch.open == "firmware"
    @State private var confirmForget = false
    @State private var confirmCleaning = false
    @State private var renaming = false
    @State private var newName = ""
    @State private var showHelp = DebugLaunch.open == "settingshelp"

    var body: some View {
        let d = RigDisplay(rig: rig, model: model, memory: memory)
        let st = rig.status
        let ready = rig.isReady
        Screen {
            ScreenHeader(title: "Settings")

            rigCard(d)
            Footnote(model.isMock
                     ? "This is a simulated rig. Nothing here reaches real hardware."
                     : "Rigs remembers this rig and reconnects by itself whenever it's on and nearby.")

            SectionLabel("On the rig")
            Surface {
                Row(title: "Haptic feedback") {
                    SquareToggle(isOn: Binding(get: { st?.hapticFeedback ?? false }, set: { rig.setHaptics($0) }), label: "Haptic feedback")
                }
                Row(title: "Auto shut-off", detail: (st?.autoShutOffMinutes ?? 0) > 0 ? "\(st?.autoShutOffRemainingMinutes ?? 0) min left" : "Never") {
                    SquareStepper(value: st?.autoShutOffMinutes ?? 0, range: 0...60, step: 5, label: "Auto shut-off", format: { $0 == 0 ? "Off" : "\($0) min" }) { rig.setAutoShutOff($0) }
                }
                Row(title: "Cleaning assist", detail: rig.state.cleaningActive ? "Warming the insert now. It gets hot." : "Warms the insert for 30 s to loosen it", last: true) {
                    SmallButton(title: rig.state.cleaningActive ? "Stop" : "Start") {
                        if rig.state.cleaningActive { rig.cleaningAssist(false) } else { confirmCleaning = true }
                    }
                    .disabled(d.isActive && !rig.state.cleaningActive)
                }
            }
            .disabled(!ready)
            .opacity(ready ? 1 : 0.5)
            if !ready {
                Footnote("These unlock when the rig is connected.")
            }
            if let e = rig.lastError {
                Notice(tone: .error, text: e, onDismiss: { rig.lastError = nil }).padding(.top, 14)
            }

            SectionLabel("Rig firmware")
            Surface {
                Button { showFirmware = true } label: {
                    Row(title: firmwareTitle, detail: firmwareDetail, stacks: false) { chevron }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Row(title: "Check for updates", detail: "Asks Dr. Dabber once a day", last: true) {
                    SquareToggle(isOn: $firmwareCheck, label: "Check for rig updates")
                }
            }

            SectionLabel("In the app")
            Surface {
                Row(title: "Units") {
                    SquareSegmented(options: Units.allCases, selection: units, label: { "°\($0.rawValue)" }) { units = $0 }
                        .frame(width: 128)
                        .accessibilityElement(children: .contain)
                        .accessibilityLabel("Units")
                }
                Row(title: "Heat colors the number", detail: "White when cold, amber when hot", last: true) {
                    SquareToggle(isOn: $heatColors, label: "Heat colors the number")
                }
            }

            SectionLabel("Help")
            Surface {
                Button { showHelp = true } label: {
                    Row(title: "Connection help", detail: "Pairing steps and nearby devices", stacks: false) { chevron }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                NavigationLink { DiagnosticsView() } label: {
                    Row(title: "Diagnostics", detail: "Bluetooth log, to share when something breaks", last: true, stacks: false) { chevron }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            Footnote("Rigs \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "") · No account, no cloud. Your sessions and settings stay on this phone.")
        }
        .sheet(isPresented: $showHelp) { HelpSheet() }
        .sheet(isPresented: $showFirmware) { FirmwareSheet(rigVersion: rig.state.firmware?.device) }
        .onChange(of: firmwareCheck) { model.firmware.checkIfDue() }
        .confirmationDialog("Forget this rig?", isPresented: $confirmForget, titleVisibility: .visible) {
            Button("Forget", role: .destructive) { Task { await model.forget() } }
        } message: {
            Text(d.isActive
                 ? "A session is running. Forgetting disconnects the app, and the rig finishes on its own."
                 : "Rigs stops reconnecting to it. You can connect again from the start screen.")
        }
        .confirmationDialog("Start cleaning assist?", isPresented: $confirmCleaning, titleVisibility: .visible) {
            Button("Warm the insert") { rig.cleaningAssist(true) }
        } message: {
            Text("The insert heats for 30 seconds and will be hot to the touch.")
        }
        .alert("Name this rig", isPresented: $renaming) {
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Rename") {
                let name = String(newName.trimmingCharacters(in: .whitespaces).prefix(29))
                if !name.isEmpty { rig.rename(name) }
            }
        } message: {
            Text("Up to 29 letters, numbers, and symbols.")
        }
    }

    private var firmwareTitle: String {
        let r = model.firmware.record
        return r.update.map { "\($0) is out" } ?? r.latest.map { "Latest is \($0)" } ?? "Not checked yet"
    }

    private var firmwareDetail: String {
        let r = model.firmware.record
        if r.update != nil { return "See what's new and how to get it" }
        // Only a rig that says its version can be called up to date.
        if rig.state.firmware != nil, r.latest != nil { return "Your rig is up to date" }
        return "See what's in it"
    }

    private var chevron: some View {
        Image(systemName: "chevron.right").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.ink3)
            .accessibilityHidden(true)
    }

    private func rigCard(_ d: RigDisplay) -> some View {
        let linkText = d.link == .live ? "Connected" : d.link == .syncing ? "Reading settings…" : d.link == .reconnecting ? "Reconnecting…" : "Disconnected"
        let facts = [rig.state.firmware.map { "Firmware \($0.device)" }, rig.state.serialNumber.map { "Serial \($0)" }].compactMap { $0 }
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 16) {
                Image("Switch2").resizable().scaledToFit().frame(height: 104)
                    .saturation(d.isStale ? 0 : 1).opacity(d.isStale ? 0.6 : 1)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    Text(d.name).font(.rig(24, .light)).tracking(-0.3).lineLimit(2)
                    HStack(spacing: 7) {
                        Circle().fill(d.link == .live ? Theme.accent : d.isStale ? Theme.warning : Theme.ink3).frame(width: 7, height: 7)
                        Text(linkText).font(.rig(14)).foregroundStyle(d.link == .live ? Theme.accent : Theme.ink2)
                    }
                    if let b = d.battery, !d.isStale {
                        BatteryBadge(percent: b, charging: d.charging)
                    }
                    ForEach(facts, id: \.self) { Text($0).font(.rig(13)).foregroundStyle(Theme.ink3) }
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 16)
            .accessibilityElement(children: .combine)
            Theme.line.frame(height: 1)
            HStack(spacing: 8) {
                SmallButton(title: "Rename") { newName = rig.state.name ?? ""; renaming = true }
                    .disabled(!d.canCommand)
                Spacer(minLength: 0)
                SmallButton(title: "Forget rig") { confirmForget = true }
            }
            .padding(.vertical, 12)
        }
        .padding(.horizontal, 18)
        .background(Theme.surface)
        .overlay(Rectangle().strokeBorder(Theme.line, lineWidth: 1))
    }
}
