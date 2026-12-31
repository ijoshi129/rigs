import RigKit
import SwiftUI

/// The rig's LEDs: a preview of the current mode with the brightness under
/// it, then every mode by name.
struct LightsView: View {
    @Environment(Switch2Controller.self) private var rig
    @Environment(Navigator.self) private var nav
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var query = ""
    @State private var searching = false
    /// False for a moment in the `-motion stagger` loop, to replay the fan-in.
    @State private var replay = true
    @State private var brightness: Double = 100
    @State private var dragging = false
    @State private var writeTask: Task<Void, Never>?

    private static let solid = Switch2.LightMode.all.filter { $0.code <= 9 }
    private static let blends = Switch2.LightMode.all.filter { $0.code > 9 }

    var body: some View {
        let st = rig.status
        let ready = rig.isReady
        let mode = st?.lightMode ?? 1
        // The swatches fan in each time the tab is opened.
        let shown = nav.tab == .lights && replay
        let wanted = query.trimmingCharacters(in: .whitespaces)
        Screen {
            ScreenHeader(title: "Lights", subtitle: "Changes show on the rig right away")

            if !ready {
                Notice(tone: .warning, text: st == nil && rig.connected ? "Reading the rig's settings…" : "Not connected. Lights can be changed when the rig is back.")
                    .padding(.bottom, 14)
            }

            current(mode: mode, ready: ready)

            ZStack(alignment: .trailing) {
                HStack {
                    Text("\(Switch2.LightMode.all.count) modes").font(.rig(15)).foregroundStyle(Theme.ink2)
                        .opacity(searching ? 0 : 1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 4)
                SearchPill(text: $query, isOpen: $searching, prompt: "Search lights", label: "Search lights by name")
            }
            .padding(.top, 24)

            if wanted.isEmpty {
                SectionLabel("Solid colors")
                grid(Self.solid, mode: mode, ready: ready, shown: shown, first: 0)
                SectionLabel("Blends")
                grid(Self.blends, mode: mode, ready: ready, shown: shown, first: Self.solid.count)
            } else {
                let found = Switch2.LightMode.all.filter { $0.name.localizedCaseInsensitiveContains(wanted) }
                SectionLabel(found.isEmpty ? "No mode called \(wanted)" : found.count == 1 ? "1 match" : "\(found.count) matches")
                grid(found, mode: mode, ready: ready, shown: true, first: 0)
            }
            Footnote("These are the rig's own modes. The swatches are close to what the LEDs show, not exact.")

            if let e = rig.lastError {
                Notice(tone: .error, text: e, onDismiss: { rig.lastError = nil }).padding(.top, 16)
            }
        }
        .onChange(of: st?.brightness, initial: true) { _, b in
            if let b, !dragging { brightness = Double(b) }
        }
        .animation(reduceMotion ? Motion.calm : Motion.spring, value: wanted)
        #if DEBUG
        .task { await runMotionLoop() }
        #endif
    }

    #if DEBUG
    private func runMotionLoop() async {
        func pause(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }
        switch DebugLaunch.motion {
        case "stagger":
            while !Task.isCancelled {
                await pause(2.2)
                replay = false
                await pause(0.4)
                replay = true
            }
        case "search":
            while !Task.isCancelled {
                await pause(1.2)
                withAnimation(reduceMotion ? Motion.calm : Motion.spring) { searching = true }
                await pause(0.9)
                for typed in ["b", "bl", "blu"] {
                    query = typed
                    await pause(0.3)
                }
                await pause(1.2)
                query = ""
                withAnimation(reduceMotion ? Motion.calm : Motion.spring) { searching = false }
            }
        default: break
        }
    }
    #endif

    private func fill(_ code: UInt8) -> AnyShapeStyle {
        let (a, b) = Theme.lightModeColors[code] ?? (0x888888, 0x444444)
        return code <= 9
            ? AnyShapeStyle(Color(hex: a))
            : AnyShapeStyle(LinearGradient(colors: [Color(hex: a), Color(hex: b)], startPoint: .topLeading, endPoint: .bottomTrailing))
    }

    /// The mode that's on now, as a wide swatch dimmed to the brightness, with the slider.
    private func current(mode: UInt8, ready: Bool) -> some View {
        let stealth = Int(brightness) == 0
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Now showing").font(.rig(13)).foregroundStyle(Theme.ink2)
                Text(Switch2.LightMode.named(mode).name).font(.rig(28, .light)).tracking(-0.4)
            }
            .padding(.top, 18)
            .accessibilityElement(children: .combine)

            HStack {
                Text("Brightness").font(.rig(16))
                Spacer()
                if stealth {
                    Text("Stealth").font(.rig(16, .medium))
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 0) {
                        Odometer(text: "\(Int(brightness))")
                        Text("%")
                    }
                    .font(.rig(16, .medium))
                }
            }
            .padding(.top, 20)
            .accessibilityHidden(true)
            SquareSlider(value: $brightness, range: 0...100, onEditing: { dragging = $0 })
                .disabled(!ready)
                .accessibilityLabel("Brightness")
                .accessibilityValue(stealth ? "Stealth, lights off" : "\(Int(brightness)) percent")
                .onChange(of: brightness) { _, v in
                    // Write after 300 ms of quiet so dragging doesn't flood the rig.
                    writeTask?.cancel()
                    writeTask = Task {
                        try? await Task.sleep(for: .milliseconds(300))
                        guard !Task.isCancelled, Int(v) != rig.status?.brightness else { return }
                        rig.setBrightness(Int(v))
                    }
                }
            Text("All the way down is stealth: only the power button stays lit.")
                .font(.rig(13)).foregroundStyle(Theme.ink2).padding(.top, 2)
        }
        .padding(.horizontal, 18).padding(.bottom, 18)
        .background(Theme.surface)
        .overlay(Rectangle().strokeBorder(Theme.line, lineWidth: 1))
        .overlay(alignment: .top) {
            // The mode's colors across the top edge, dimmed to the brightness.
            Rectangle().fill(fill(mode))
                .frame(height: 6)
                .opacity(0.2 + 0.8 * brightness / 100)
                .shadow(color: Color(hex: Theme.lightModeColors[mode]?.0 ?? 0x888888).opacity(0.55 * brightness / 100), radius: 14, y: 5)
                .accessibilityHidden(true)
        }
    }

    private func grid(_ modes: [Switch2.LightMode], mode: UInt8, ready: Bool, shown: Bool, first: Int) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: typeSize.isAccessibilitySize ? 1 : 2), spacing: 8) {
            ForEach(Array(modes.enumerated()), id: \.element.id) { i, m in
                let active = m.code == mode
                Button { rig.setLightMode(m.code) } label: {
                    HStack(spacing: 10) {
                        Rectangle().fill(fill(m.code))
                            .frame(width: 28, height: 28)
                            .overlay(Rectangle().strokeBorder(.white.opacity(0.14), lineWidth: 1))
                        Text(m.name).font(.rig(14, active ? .medium : .regular))
                            .foregroundStyle(active ? Theme.ink : Theme.ink2)
                            .lineLimit(2).multilineTextAlignment(.leading).minimumScaleFactor(0.85)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10)
                    .frame(minHeight: 54)
                    .background(active ? Theme.surfaceStrong.opacity(0.7) : Theme.surface)
                    .overlay(Rectangle().strokeBorder(active ? Theme.accent : Theme.line, lineWidth: active ? 1.5 : 1))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.pressable)
                .disabled(!ready)
                .accessibilityLabel(m.name)
                .accessibilityAddTraits(active ? .isSelected : [])
                // One step per row of two, so the grid fans down the screen.
                .staggered((first + i) / 2, shown: shown)
            }
        }
        .opacity(ready ? 1 : 0.5)
        .sensoryFeedback(.selection, trigger: mode)
    }
}
