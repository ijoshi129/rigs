import Observation
import SwiftUI

@main
struct RigsApp: App {
    @State private var model: AppModel

    init() {
        let model = AppModel()
        _model = State(initialValue: model)
        // Siri, Shortcuts and controls may launch the app in the background; this is all they need.
        RigIntentBridge.handler = { [weak model] command in
            guard let model else { throw RigIntentError("Rigs isn't ready. Try again.") }
            return try await model.perform(command)
        }
        if let command = DebugLaunch.intent {
            Task {
                do { Diagnostics.shared.record(.app, "intent reply: \(try await RigIntentBridge.run(command))") }
                catch { Diagnostics.shared.record(.error, "intent failed: \(error)") }
            }
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
                .foregroundStyle(Theme.ink)
                .font(.rig(16))
                // The layouts hold up to here; past it the hero numerals leave no room.
                .dynamicTypeSize(...DynamicTypeSize.accessibility3)
        }
    }
}

enum Tab: String, CaseIterable {
    case session = "Session", presets = "Presets", lights = "Lights", history = "History", settings = "Settings"

    var icon: String {
        switch self {
        case .session: "flame.fill"
        case .presets: "slider.horizontal.3"
        case .lights: "lightbulb"
        case .history: "clock"
        case .settings: "gearshape"
        }
    }
}

/// Which tab is showing and which preset is open in the editor. Shared so
/// any screen can open the editor or jump to the session.
@MainActor @Observable
final class Navigator {
    struct PresetID: Identifiable, Hashable { let id: Int }

    var tab: Tab = DebugLaunch.tab ?? .session
    var editing: PresetID? = DebugLaunch.presetToEdit.map(PresetID.init)

    func edit(_ index: Int) { editing = PresetID(id: index) }
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @State private var showDiagnostics = DebugLaunch.open == "diagnostics"
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            #if DEBUG
            if DebugLaunch.open?.hasPrefix("activity") == true { ActivityGallery() } else { content }
            #else
            content
            #endif
        }
        .sheet(isPresented: $showDiagnostics) { DiagnosticsSheet() }
        .onChange(of: scenePhase) { _, phase in
            Diagnostics.shared.record(.app, "app \(phase == .active ? "active" : phase == .background ? "in background" : "inactive")")
            if phase == .active { model.firmware.checkIfDue() }
        }
    }

    @ViewBuilder private var content: some View {
        if let rig = model.rig, !DebugLaunch.showsConnect {
            MainView(rig: rig)
        } else {
            ConnectView()
        }
    }
}

/// The five tabs, the status strip above the tab bar, and the preset editor over them.
/// The editor covers the whole screen and opens out of, and closes into, the preset's row.
struct MainView: View {
    let rig: Switch2Controller
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(Prefs.units) private var units: Units = .f
    @AppStorage(Prefs.heatColorsNumber) private var heatColors = true
    @State private var nav = Navigator()
    @State private var memory = SessionMemory()
    @State private var stage = MotionStage()
    /// The editor that is on screen and live. `nav.editing` is the one asked for.
    @State private var shownEditor: Navigator.PresetID?
    /// A picture of the editor on its way out of its row, or back into it.
    @State private var ghost: Ghost?
    @Environment(\.dynamicTypeSize) private var typeSize

    private struct Ghost: Identifiable {
        let id = UUID()
        let image: UIImage
        let target: CGRect
        let opening: Bool
    }

    var body: some View {
        @Bindable var nav = nav
        let display = RigDisplay(rig: rig, model: model, memory: memory)
        ZStack {
            VStack(spacing: 0) {
                ZStack {
                    // Each tab keeps its own navigation stack alive.
                    ForEach(Tab.allCases, id: \.self) { t in
                        NavigationStack { screen(t) }
                            .opacity(nav.tab == t ? 1 : 0)
                            .allowsHitTesting(nav.tab == t)
                            .accessibilityHidden(nav.tab != t)
                    }
                }
                if nav.tab != .session, display.isActive || display.isStale {
                    StatusStrip(display: display, onOpen: { nav.tab = .session }, onStop: { if !rig.isStopping { rig.stopSession() } })
                        .transition(.opacity)
                }
                TabBar(selection: $nav.tab, stage: stage)
            }
            .ignoresSafeArea(.keyboard)
            .accessibilityHidden(nav.editing != nil)

            if let target = shownEditor {
                PresetEditView(index: target.id, onClose: closeEditor)
                    .background(Theme.background.ignoresSafeArea())
                    .accessibilityAddTraits(.isModal)
                    .id(target.id)
                    .transition(reduceMotion ? .opacity.animation(Motion.calm) : .identity)
                    .zIndex(1)
            }
            if let ghost {
                GenieGhost(image: ghost.image, target: ghost.target, opening: ghost.opening) { finish(ghost) }
                    .id(ghost.id)
                    .zIndex(2)
            }
            if nav.editing != nil, display.isActive || display.isStale {
                // Stop stays a real, separate control over the editor: never part of a picture, never bent.
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    StatusStrip(display: display, onStop: { if !rig.isStopping { rig.stopSession() } })
                }
                .zIndex(3)
            }
            // Something is under way: cyan while the rig is asked, then the heat's own color.
            EdgeGlow(color: display.phase == .heating ? display.tint(heatColors: heatColors) : Theme.accent,
                     active: !display.isStale && (display.starting || display.phase == .heating || display.link == .syncing))
                .zIndex(4)
            FlightLayer(stage: stage).zIndex(5)
        }
        .environment(rig)
        .environment(nav)
        .environment(memory)
        .environment(stage)
        .onChange(of: rig.state.firmware, initial: true) { _, f in model.firmware.rigReported(f?.device) }
        .onChange(of: rig.status, initial: true) {
            memory.observe(rig.status, targetF: rig.runningPreset?.fahrenheit)
        }
        .onChange(of: nav.editing, initial: true) { _, target in openEditor(target) }
        .onChange(of: rig.isStopping) { _, sending in
            memory.stopSent(sending, stillHeating: rig.status?.sessionActive ?? false)
        }
        .onChange(of: model.log.entries.first?.id) { old, new in
            // A session was just logged: send it to the History tab.
            guard old != new, let entry = model.log.entries.first, nav.tab == .session, nav.editing == nil else { return }
            stage.fly("\(tempText(entry.targetF ?? entry.peakF, units))°", from: "readout", to: "tab.History", animated: !reduceMotion)
        }
        .sensoryFeedback(.success, trigger: memory.ending) { _, new in new == .done }
        #if DEBUG
        .task { await runMotionLoop() }
        #endif
    }

    @ViewBuilder private func screen(_ t: Tab) -> some View {
        switch t {
        case .session: SessionView()
        case .presets: PresetsView()
        case .lights: LightsView()
        case .history: HistoryView().equatable()
        case .settings: SettingsView()
        }
    }

    /// Where a preset lives on the screen that is showing: its row, or failing that the Presets tab.
    private func rowFrame(_ index: Int) -> CGRect? {
        switch nav.tab {
        case .session: stage.frame("ladder.\(index)") ?? stage.frame("tab.Presets")
        case .presets: stage.frame("presetRow.\(index)") ?? stage.frame("tab.Presets")
        default: stage.frame("tab.Presets")
        }
    }

    /// Opens the editor out of the preset's row: a picture of it is drawn out
    /// through the genie shader, then the real editor takes its place.
    private func openEditor(_ target: Navigator.PresetID?) {
        guard let target, shownEditor != target else { return }
        if !reduceMotion, ghost == nil, let rect = rowFrame(target.id), let image = editorPicture(target.id) {
            ghost = Ghost(image: image, target: rect, opening: true)
        } else {
            shownEditor = target
        }
    }

    private func editorPicture(_ index: Int) -> UIImage? {
        WindowSnapshot.render(
            PresetEditView(index: index, onClose: {}, flat: true)
                .foregroundStyle(Theme.ink)
                .font(.rig(16))
                .tint(Theme.accent)
                .dynamicTypeSize(typeSize)
                .environment(rig)
                .environment(model)
                .environment(memory)
        )
    }

    private func finish(_ done: Ghost) {
        guard ghost?.id == done.id else { return }
        var now = Transaction()
        now.disablesAnimations = true
        withTransaction(now) {
            if done.opening { shownEditor = nav.editing }
            ghost = nil
        }
    }

    /// Closes the editor at once. What animates is a picture of it, drawn
    /// into the preset's row, so the screen underneath is live from the first frame.
    private func closeEditor() {
        guard let target = nav.editing else { return }
        var now = Transaction()
        now.disablesAnimations = true
        if !reduceMotion, shownEditor != nil, let rect = rowFrame(target.id), let image = WindowSnapshot.take() {
            withTransaction(now) {
                ghost = Ghost(image: image, target: rect, opening: false)
                shownEditor = nil
                nav.editing = nil
            }
        } else {
            shownEditor = nil
            nav.editing = nil
        }
    }

    #if DEBUG
    private func runMotionLoop() async {
        if DebugLaunch.scene == "cycle" { DebugClock.shared.start() }
        func pause(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }
        switch DebugLaunch.motion {
        case "arc":
            while !Task.isCancelled {
                await pause(1.4)
                let i = rig.presetsByTemperature.last ?? 5
                stage.fly("\(tempText(rig.state.presets[i].fahrenheit, units))°", from: "ladder.\(i)", to: "heatLabel", animated: !reduceMotion)
                await pause(1.6)
                stage.fly("\(tempText(500, units))°", from: "readout", to: "tab.History", animated: !reduceMotion)
            }
        case "genie":
            while !Task.isCancelled {
                await pause(1.4)
                nav.edit(2)
                await pause(1.8)
                closeEditor()
            }
        default: break
        }
    }
    #endif
}

struct TabBar: View {
    @Binding var selection: Tab
    var stage: MotionStage?

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Tab.allCases, id: \.self) { t in
                let active = t == selection
                Button { selection = t } label: {
                    VStack(spacing: 4) {
                        Image(systemName: t.icon).font(.system(size: 18, weight: active ? .medium : .regular)).frame(height: 22)
                            .modifier(LandingBounce(trigger: stage?.landings["tab.\(t.rawValue)"] ?? 0))
                            .motionAnchor("tab.\(t.rawValue)", in: stage)
                        Text(t.rawValue).font(.geist(11, active ? .medium : .regular))
                    }
                    .foregroundStyle(active ? Theme.ink : Theme.ink2)
                    .frame(maxWidth: .infinity)
                    .frame(height: 56)
                    .overlay(alignment: .top) {
                        if active {
                            Theme.accent.frame(width: 32, height: 2).shadow(color: Theme.accent, radius: 4)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(t.rawValue)
                .accessibilityAddTraits(active ? .isSelected : [])
                .accessibilityShowsLargeContentViewer {
                    Image(systemName: t.icon)
                    Text(t.rawValue)
                }
            }
        }
        .background(Theme.background.ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) { Theme.line.frame(height: 1) }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isTabBar)
        .sensoryFeedback(.selection, trigger: selection)
    }
}

/// Hidden navigation bars still allow swipe-to-go-back.
extension UINavigationController: @retroactive UIGestureRecognizerDelegate {
    override open func viewDidLoad() {
        super.viewDidLoad()
        interactivePopGestureRecognizer?.delegate = self
    }

    public func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        viewControllers.count > 1
    }
}
