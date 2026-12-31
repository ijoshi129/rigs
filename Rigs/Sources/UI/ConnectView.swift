import SwiftUI

/// Before any rig is connected: the device, one line, one button. Every way
/// connecting can stall has its own wording and its own way forward.
struct ConnectView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL
    @State private var showHelp = DebugLaunch.open == "help"
    @State private var breathe = false

    private var title: String {
        switch model.connectPhase {
        case .bluetoothOff: "Bluetooth is off"
        case .bluetoothDenied: "Bluetooth isn't allowed"
        case .unsupported: "No Bluetooth here"
        case .failed: "Couldn't connect"
        default: "Switch 2"
        }
    }

    private var line: String {
        switch model.connectPhase {
        case .idle: "Turn the rig on, then tap Connect."
        case .searching: "Looking for your rig. Keep it on and close by."
        case .connecting(let name): "Found \(name). Setting it up…"
        case .waiting(let name): "Waiting for \(name). It connects by itself when it's on and nearby."
        case .failed(let message): message
        case .bluetoothOff: "Turn Bluetooth on in Control Center or Settings. Rigs picks up from there."
        case .bluetoothDenied: "Rigs needs Bluetooth to talk to the rig. Allow it in Settings."
        case .unsupported: "This device can't use Bluetooth LE, so it can't reach a rig."
        }
    }

    private var buttonTitle: String {
        switch model.connectPhase {
        case .searching: "Searching…"
        case .connecting: "Connecting…"
        case .waiting: "Search again"
        case .failed: "Try again"
        default: "Connect"
        }
    }

    var body: some View {
        let phase = model.connectPhase
        let blocked = phase.blocksConnect
        let trouble = phase == .bluetoothOff || phase == .bluetoothDenied || phase == .unsupported
        GeometryReader { geo in
            ZStack(alignment: .top) {
                // The rig, large, with the LED glow behind it.
                ZStack {
                    // A zero-size anchor, so the glow can be wider than the screen without widening the layout.
                    Color.clear.frame(width: 0, height: 0)
                        .overlay {
                            RadialGradient(colors: [(trouble ? Theme.ink3 : Theme.accent).opacity(0.28), .clear], center: .center, startRadius: 0, endRadius: 200)
                                .frame(width: 420, height: 300)
                                .blur(radius: 10)
                                .scaleEffect(breathe ? 1.15 : 0.9)
                                .opacity(breathe ? 1 : 0.7)
                        }
                        .offset(y: -40)
                    Image("Switch2")
                        .resizable()
                        .scaledToFit()
                        .frame(height: min(640, geo.size.height * 0.78))
                        .saturation(trouble ? 0 : 1)
                        .opacity(trouble ? 0.55 : 1)
                }
                .padding(.top, geo.size.height * 0.08)
                .frame(maxWidth: .infinity)
                .accessibilityHidden(true)

                LinearGradient(colors: [.clear, Theme.background], startPoint: .init(x: 0.5, y: 0.42), endPoint: .init(x: 0.5, y: 0.68))
                    .ignoresSafeArea()
                    .allowsHitTesting(false)

                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Text("Rigs").font(.rig(16, .medium))
                        Spacer()
                        Button { showHelp = true } label: {
                            Text("Help").font(.rig(16)).foregroundStyle(Theme.ink2)
                                .frame(minWidth: 44, minHeight: 44, alignment: .trailing).contentShape(Rectangle())
                        }
                        .buttonStyle(.pressable)
                    }

                    Spacer(minLength: 12)

                    VStack(alignment: .leading, spacing: 0) {
                    Text(title).font(.rig(40, .light)).tracking(-0.8)
                        .accessibilityAddTraits(.isHeader)
                    Text(line)
                        .font(.rig(17))
                        .foregroundStyle(phase.isFailure ? Theme.error : Theme.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 10)
                        .frame(maxWidth: 340, alignment: .leading)
                        .animation(reduceMotion ? nil : .default, value: line)

                    HStack(spacing: 12) {
                        if phase == .bluetoothDenied {
                            Button {
                                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                            } label: {
                                actionLabel(enabled: true, title: "Open Settings", icon: Image(systemName: "gearshape").font(.system(size: 26, weight: .medium)))
                            }
                            .buttonStyle(.pressable)
                        } else {
                            Button { model.connect() } label: {
                                actionLabel(enabled: !blocked, title: buttonTitle, icon: PowerGlyph())
                            }
                            .buttonStyle(.pressable)
                            .disabled(blocked)
                            .sensoryFeedback(.impact(weight: .medium), trigger: model.isSearching) { _, new in new }
                        }
                        Spacer(minLength: 0)
                        if phase == .searching, model.bluetooth != nil {
                            textButton("Cancel") { model.bluetooth?.stopSearch() }
                        } else if phase.isFailure {
                            textButton("Get help") { showHelp = true }
                        }
                    }
                    .padding(.top, 28)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background {
                        // Solid behind the words however tall they get, fading out above them.
                        LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: Theme.background.opacity(0.94), location: 0.22), .init(color: Theme.background, location: 1)],
                                       startPoint: .top, endPoint: .bottom)
                            .padding(.top, -90).padding(.horizontal, -28).padding(.bottom, -80)
                            .allowsHitTesting(false)
                    }
                }
                .padding(.horizontal, 28)
                .padding(.bottom, 20)
                .frame(width: geo.size.width)
            }
        }
        .background(Theme.background)
        // Looking for the rig, or talking to it: the edges of the screen glow.
        .overlay { EdgeGlow(color: Theme.accent, active: phase.isBusy) }
        .onChange(of: phase.isBusy, initial: true) { _, searching in
            guard !reduceMotion else { breathe = false; return }
            withAnimation(searching ? .easeInOut(duration: 1.6).repeatForever() : .easeOut(duration: 0.4)) { breathe = searching }
        }
        .onChange(of: title) { _, new in AccessibilityNotification.Announcement(new).post() }
        .sheet(isPresented: $showHelp) { HelpSheet() }
    }

    private func actionLabel(enabled: Bool, title: String, icon: some View) -> some View {
        HStack(spacing: 16) {
            RingButton(enabled: enabled) { icon }
            MorphText(title).font(.rig(20)).foregroundStyle(enabled || model.connectPhase.isBusy ? Theme.ink : Theme.ink3)
        }
        .contentShape(Rectangle())
    }

    private func textButton(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.rig(16)).foregroundStyle(Theme.ink2).underline()
                .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
    }
}

private extension ConnectPhase {
    var isFailure: Bool {
        if case .failed = self { return true }
        return false
    }
}

struct HelpSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var listing = false
    @State private var showDiagnostics = false

    private let steps = [
        ("Turn pairing on", "Hold + and − together for 3 seconds. The rig flashes and buzzes."),
        ("Close the Dr. Dabber app", "On every phone and tablet nearby. Only one app can connect at a time."),
        ("Allow Bluetooth", "Check that Rigs has Bluetooth permission in Settings."),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(listing ? "Nearby devices" : "Having trouble?").font(.rig(26, .light)).tracking(-0.5)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Button { dismiss() } label: {
                    Text("Done").font(.rig(16, .medium)).foregroundStyle(Theme.accent)
                        .frame(minWidth: 44, minHeight: 44, alignment: .trailing).contentShape(Rectangle())
                }
                .buttonStyle(.pressable)
            }
            ScrollView {
                if listing { nearbyList } else { stepList }
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .padding(.horizontal, 24).padding(.top, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .foregroundStyle(Theme.ink)
        .font(.rig(16))
        .background(Theme.sheet)
        .keepsStopInReach()
        .presentationDetents(listing ? [.large] : [.fraction(0.68), .large])
        .presentationCornerRadius(0)
        .presentationBackground(Theme.sheet)
        .onDisappear { if listing { model.bluetooth?.stopSearch() } }
        .sheet(isPresented: $showDiagnostics) { DiagnosticsSheet() }
    }

    private var stepList: some View {
        VStack(alignment: .leading, spacing: 20) {
            ForEach(Array(steps.enumerated()), id: \.offset) { i, s in
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    Text("\(i + 1)").font(.rig(17, .medium)).foregroundStyle(Theme.accent).frame(width: 20, alignment: .leading)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(s.0).font(.rig(17, .medium))
                        Text(s.1).font(.rig(15)).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .accessibilityElement(children: .combine)
            }
            VStack(spacing: 8) {
                if model.bluetooth != nil {
                    wideButton("Show every nearby device") {
                        listing = true
                        model.bluetooth?.search(everything: true)
                    }
                }
                wideButton("Diagnostics") { showDiagnostics = true }
            }
            .padding(.top, 4)
        }
        .padding(.top, 20).padding(.bottom, 24)
    }

    private func wideButton(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.rig(16))
                .frame(maxWidth: .infinity).frame(minHeight: 52)
                .background(Theme.surface)
                .overlay(Rectangle().strokeBorder(Theme.controlBorder, lineWidth: 1))
                .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
    }

    private var nearbyList: some View {
        let devices = model.bluetooth?.nearby ?? []
        return VStack(spacing: 0) {
            if devices.isEmpty {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small).tint(Theme.ink2)
                    Text("Listening for devices…").font(.rig(15)).foregroundStyle(Theme.ink2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 20)
            }
            ForEach(devices) { d in
                Button {
                    model.bluetooth?.connect(to: d.id)
                    dismiss()
                } label: {
                    HStack {
                        Text(d.name).font(.rig(16))
                        if d.looksLikeSwitch2 { Text("Switch 2").font(.rig(13, .medium)).foregroundStyle(Theme.accent) }
                        Spacer()
                        Text("\(d.rssi) dBm").font(.rig(13)).foregroundStyle(Theme.ink3).monospacedDigit()
                    }
                    .frame(minHeight: 52)
                    .overlay(alignment: .bottom) { Theme.line.frame(height: 1) }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(d.name)\(d.looksLikeSwitch2 ? ", looks like a Switch 2" : ""), signal \(d.rssi)")
            }
        }
        .padding(.top, 12)
    }
}
