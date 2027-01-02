import RigKit
import SwiftUI

/// The main screen: the rig half off the right edge and a thin temperature.
/// Idle, it shows the presets as a ladder with the power button and rocker.
/// While a session runs the ladder gives way to the target or the countdown,
/// the glow takes the heat's color, and Stop spans the bottom of the screen.
struct SessionView: View {
    @Environment(AppModel.self) private var model
    @Environment(Switch2Controller.self) private var rig
    @Environment(SessionMemory.self) private var memory
    @Environment(Navigator.self) private var nav
    @Environment(MotionStage.self) private var stage
    @AppStorage(Prefs.units) private var units: Units = .f
    @AppStorage(Prefs.heatColorsNumber) private var heatColors = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var pulse = false
    /// Stop turns back into the power button when a session ends. This keeps
    /// a late tap on Stop from starting a new heat.
    @State private var startLocked = false
    /// A session has run since this screen appeared, so the power icon comes back from Stop.
    @State private var hasRun = false
    /// The last thing the power button showed before Stop took its place.
    @State private var wasStarting = false

    @State private var showFirmware = false

    /// Where the active preset is expected to go. Worked out when a session starts, not on every reading.
    @State private var forecast: TimedHeat.Forecast?

    private func plan(_ d: RigDisplay) -> TimedHeat.Forecast? {
        #if DEBUG
        if let scene = DebugLaunch.scene, d.phase == .holding, let kind = d.curve, let t = d.targetF {
            var p = Switch2.State().presets[1]
            p.fahrenheit = t; p.holdSeconds = d.holdTotal; p.profile = kind
            let last = SessionEntry(start: .now, targetF: t, profile: kind.name, holdSeconds: d.holdTotal, peakF: t,
                                    trace: DebugLaunch.trace(target: t, hold: d.holdTotal, profile: kind.name))
            return TimedHeat.forecast(p, history: scene.hasPrefix("ascent") && scene != "ascent" ? [] : [last])
        }
        #endif
        return rig.activePreset.flatMap { TimedHeat.forecast($0, history: model.log.entries) }?.shifted(by: d.shiftF)
    }

    var body: some View {
        let d = RigDisplay(rig: rig, model: model, memory: memory)
        GeometryReader { geo in
            // Large text needs the room the big numeral would take.
            let compact = geo.size.height < 620 || typeSize.isAccessibilitySize
            VStack(alignment: .leading, spacing: 0) {
                header(d)
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        readout(d, compact: compact).padding(.top, compact ? 12 : geo.size.height * 0.035)
                        if d.isActive, !d.isStale {
                            Group {
                                if d.phase == .holding {
                                    TimedGraph(display: d, tint: d.tint(heatColors: heatColors), forecast: forecast)
                                } else {
                                    HeatTrace(display: d, tint: d.tint(heatColors: heatColors))
                                }
                            }
                                .transition(.opacity)
                                // The big numbers above say the same; past this size the captions would push the graph off screen.
                                .dynamicTypeSize(...DynamicTypeSize.xLarge)
                                .padding(.top, compact ? 16 : 30)
                        }
                        // Capped like the notice under the scroll view, so the warning fits without scrolling.
                        notices(d).padding(.top, 20).dynamicTypeSize(...DynamicTypeSize.accessibility1)
                        if !d.isActive {
                            ladder(d, compact: compact).padding(.top, compact ? 8 : 16)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, 12)
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollIndicators(.hidden)
                if d.isActive, let e = d.error {
                    // A stop or an extend that failed mid-session is never left below the fold.
                    // It sits outside the scroll view, so it stops growing before it crowds the readout out.
                    Notice(tone: .error, text: e, onDismiss: { rig.lastError = nil }).padding(.bottom, 12)
                        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                }
                // Fixed-geometry controls: they grow a little with the text size, then stop.
                controls(d).dynamicTypeSize(...DynamicTypeSize.xxLarge)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 18)
        }
        .background { backdrop(d) }
        .background(Theme.background)
        .toolbar(.hidden, for: .navigationBar)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.35), value: d.phase)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.35), value: d.link)
        .onChange(of: d.phase == .heating && !d.isStale, initial: true) { _, heating in
            guard !reduceMotion else { return }
            withAnimation(heating ? .easeInOut(duration: 1.4).repeatForever(autoreverses: true) : .easeOut(duration: 0.5)) { pulse = heating }
        }
        .onChange(of: PlanKey(phase: d.phase, preset: d.presetIndex, target: d.targetF, curve: d.curve), initial: true) { forecast = plan(d) }
        .onChange(of: d.isActive) { _, active in
            guard !active else { hasRun = true; return }
            startLocked = true
            Task {
                try? await Task.sleep(for: .milliseconds(1500))
                startLocked = false
            }
        }
        .onChange(of: d.phaseTitle) { _, title in
            AccessibilityNotification.Announcement(title).post()
        }
        .onChange(of: d.starting) { _, starting in
            if starting || !d.isActive { wasStarting = starting }
        }
        .onChange(of: rig.activeIndex) { _, i in
            // The chosen preset's temperature travels to the button that will heat to it.
            guard nav.tab == .session, nav.editing == nil, !d.isActive, d.canCommand else { return }
            stage.fly("\(tempText(rig.state.presets[i].fahrenheit, units))°", from: "ladder.\(i)", to: "heatLabel", animated: !reduceMotion)
        }
        .sensoryFeedback(.impact(weight: .heavy), trigger: d.isActive)
        .sheet(isPresented: $showFirmware) { firmwareSheet }
    }

    // MARK: Backdrop

    private func backdrop(_ d: RigDisplay) -> some View {
        let tint = d.tint(heatColors: heatColors)
        let lit = d.isActive && !d.isStale
        let strength: Double = d.isStale || d.link == .syncing ? 0.08 : d.phase == .holding ? 0.34 : d.phase == .heating ? 0.18 + 0.2 * d.heatProgress : d.phase == .cooling ? 0.16 : 0.2
        return ZStack(alignment: .topTrailing) {
            if !reduceTransparency {
                // A zero-size anchor, so the glow's size never moves the photo.
                Color.clear.frame(width: 0, height: 0)
                    .overlay {
                        RadialGradient(stops: [.init(color: tint.opacity(strength), location: 0), .init(color: tint.opacity(strength * 0.45), location: 0.45), .init(color: .clear, location: 1)],
                                       center: .center, startRadius: 0, endRadius: lit ? 260 : 200)
                            .frame(width: 520, height: 560)
                            .blur(radius: 36)
                            .scaleEffect(pulse ? 1.12 : 1)
                    }
                    .offset(x: -70, y: 320)
            }
            Image("Switch2")
                .resizable()
                .scaledToFit()
                .frame(height: 860)
                .offset(x: 150, y: 10)
                .opacity(d.isStale ? 0.22 : lit ? 0.72 : 0.5)
                .saturation(d.isStale ? 0 : 1)
            LinearGradient(stops: [.init(color: Theme.background, location: 0.25), .init(color: Theme.background.opacity(reduceTransparency ? 0.9 : 0.6), location: 0.58), .init(color: Theme.background.opacity(reduceTransparency ? 0.6 : 0.1), location: 1)],
                           startPoint: .leading, endPoint: .trailing)
            LinearGradient(stops: [.init(color: .clear, location: 0.45), .init(color: Theme.background, location: 0.7)], startPoint: .top, endPoint: .bottom)
            // Keeps the name and battery readable where they cross the glass.
            LinearGradient(stops: [.init(color: Theme.background.opacity(0.9), location: 0), .init(color: Theme.background.opacity(0.75), location: 0.13), .init(color: .clear, location: 0.24)], startPoint: .top, endPoint: .bottom)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        .clipped()
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    // MARK: Header

    private func header(_ d: RigDisplay) -> some View {
        HStack(spacing: 10) {
            Circle()
                .fill(d.link == .live ? Theme.accent : d.link == .syncing ? Theme.ink3 : Theme.warning)
                .frame(width: 7, height: 7)
                .shadow(color: d.link == .live ? Theme.accent : .clear, radius: 4)
                .accessibilityHidden(true)
            Text(d.name).font(.rig(16, .medium)).lineLimit(1)
                .accessibilityLabel("\(d.name), \(d.link == .live ? "connected" : d.link == .syncing ? "reading settings" : d.link == .reconnecting ? "reconnecting" : "disconnected")")
            Spacer()
            if let b = d.battery { BatteryBadge(percent: b, charging: d.charging) }
        }
        .frame(minHeight: 44)
    }

    // MARK: Readout

    private func readout(_ d: RigDisplay, compact: Bool) -> some View {
        let warm = heatColors && (d.temperatureF ?? 0) > 150
        let color: Color = d.isStale || d.temperatureF == nil ? Theme.ink3 : warm ? Theme.heatInk(Double(d.temperatureF ?? 0)) : Theme.ink
        let size: CGFloat = typeSize.isAccessibilitySize ? 76 : compact ? 96 : 130
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 4) {
                Odometer(text: tempText(d.temperatureF, units), tracking: -size * 0.05)
                    .font(.geist(size, .extraLight))
                    .foregroundStyle(color)
                    .motionAnchor("readout", in: stage)
                    // Geist's line box is ~1.3× the size; trim it to the digits.
                    .padding(.top, -size * 0.27)
                    .padding(.bottom, -size * 0.26)
                Text("°\(units.rawValue)").font(.geist(size * 0.26, .light)).padding(.top, -size * 0.04)
                    .foregroundStyle(d.isStale ? Theme.ink3 : Theme.ink)
            }
            .padding(.top, size * 0.08)

            HStack(alignment: .center, spacing: 10) {
                MorphText(d.phaseTitle).font(.rig(28, .light))
                if d.link == .syncing || d.link == .reconnecting {
                    ProgressView().controlSize(.small).tint(Theme.ink2)
                }
            }
            .padding(.top, compact ? 16 : 22)

            hero(d)
            Text(detail(d))
                .font(.rig(16)).foregroundStyle(Theme.ink2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 300, alignment: .leading)
                .padding(.top, d.isActive && !d.isStale ? 10 : 6)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(d.summary(units))
        .accessibilityAddTraits(.updatesFrequently)
    }

    /// The second big line while a session runs: where it's going, or how long is left.
    @ViewBuilder private func hero(_ d: RigDisplay) -> some View {
        if d.isActive, !d.isStale {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                if d.phase == .heating {
                    Text("to").font(.rig(22)).foregroundStyle(Theme.ink2)
                    Text("\(tempText(d.targetF, units))°").font(.geist(72, .light)).tracking(-2).monospacedDigit()
                } else {
                    Odometer(text: clockText(d.secondsLeft), tracking: -2).font(.geist(72, .light))
                    Text("left").font(.rig(22)).foregroundStyle(Theme.ink2)
                }
            }
            .lineLimit(1)
            .padding(.vertical, -12)
            .padding(.top, 14)
        }
    }

    private func detail(_ d: RigDisplay) -> String {
        let preset = [d.profile, "\(d.holdTotal - d.extend * 10) s session" + (d.extend > 0 ? " + \(d.extend * 10) s" : ""), moved(d)].compactMap { $0 }.joined(separator: " · ")
        switch d.link {
        case .syncing: return "Getting its presets and settings."
        case .reconnecting, .offline:
            let last = d.temperatureF != nil ? "Last reading, not live. " : ""
            // Mid-session the warning under this says what to do; at large text there is room for one of them.
            if d.isActive, typeSize.isAccessibilitySize { return last.trimmingCharacters(in: .whitespaces) }
            return last + (d.link == .reconnecting ? "It reconnects by itself when the rig is on and nearby." : "Turn the rig on to reconnect.")
        case .live: break
        }
        if d.starting, !d.isActive { return "Sent. Waiting for the rig to confirm it is heating." }
        if d.stopping, d.isActive { return "Sent. Waiting for the rig to confirm it has stopped." }
        switch d.phase {
        case .idle: return "Preset \(d.presetIndex) · \(preset)"
        case .heating: return preset
        case .holding: return progress(d) ?? "\(tempText(d.targetF, units))° · \(preset)"
        case .cooling: return "Cooling down. The glass is still hot."
        }
    }

    /// "Ascent from 415° · +27° so far". Steady has a target to stay on, so it keeps the plain line.
    private func progress(_ d: RigDisplay) -> String? {
        guard let curve = d.curve, curve != .steady, let from = d.targetF, let now = d.temperatureF else { return nil }
        // Difference of the shown numbers, so it adds up in Celsius too.
        let delta = (Int(tempText(now, units)) ?? 0) - (Int(tempText(from, units)) ?? 0)
        let sign = delta > 0 ? "+" : delta < 0 ? "\u{2212}" : ""
        // After a move on the rig, "so far" would mix the move with the profile's own change.
        if let moved = moved(d) { return "\(curve.name) from \(tempText(from, units))° · \(moved)" }
        return "\(curve.name) from \(tempText(from, units))° · \(sign)\(abs(delta))° so far"
    }

    /// "moved +10°" once + or − on the rig has changed this session.
    private func moved(_ d: RigDisplay) -> String? {
        guard d.shiftF != 0, let now = d.targetF else { return nil }
        // Difference of the shown numbers, so it adds up in Celsius too.
        let by = (Int(tempText(now, units)) ?? 0) - (Int(tempText(now - d.shiftF, units)) ?? 0)
        return "moved \(by < 0 ? "\u{2212}" : "+")\(abs(by))°"
    }

    private var firmwareSheet: some View { FirmwareSheet(rigVersion: rig.state.firmware?.device) }

    private struct PlanKey: Equatable {
        let phase: RigDisplay.Phase, preset: Int, target: Int?, curve: Switch2.HeatingProfile?
    }

    // MARK: Notices

    @ViewBuilder private func notices(_ d: RigDisplay) -> some View {
        VStack(spacing: 10) {
            if d.isStale, d.isActive {
                Notice(tone: .warning, text: "The link dropped mid-session. The rig may still be heating, and the app can't stop it. Use the rig itself.")
            }
            if let e = d.error, !d.isActive {
                Notice(tone: .error, text: e, onDismiss: { rig.lastError = nil })
            }
            // Never during a session, and last in line behind anything that needs doing now.
            if let v = model.firmware.record.announced, !d.isActive, !d.starting, d.error == nil {
                Notice(text: "New rig firmware: \(v)", actionTitle: "See what's new", action: { showFirmware = true }, onDismiss: { model.firmware.dismiss() })
            }
            if d.batteryIsLow, !d.isActive, d.link == .live {
                Notice(tone: .warning, text: "Battery at \(d.battery ?? 0)%. Charge the rig soon.")
            }
        }
    }

    // MARK: Ladder

    /// The presets, hottest at the top. Tap to select; hold or use the pencil to edit.
    private func ladder(_ d: RigDisplay, compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(rig.presetsByTemperature.reversed(), id: \.self) { i in
                let p = rig.state.presets[i]
                let active = i == rig.activeIndex
                HStack(spacing: 12) {
                    Rectangle()
                        .fill(active ? Theme.accent : Theme.faint)
                        .frame(width: active ? 34 : 14, height: active ? 2 : 1)
                        .shadow(color: active ? Theme.accent : .clear, radius: 4)
                    Text(tempText(p.fahrenheit, units))
                        .font(.geist(active ? 28 : 21, .light))
                        .monospacedDigit()
                        .foregroundStyle(active ? Theme.ink : Theme.ink2)
                    if active {
                        Button { nav.edit(i) } label: {
                            Image(systemName: "pencil").font(.system(size: 17, weight: .medium)).foregroundStyle(Theme.ink2)
                                .frame(width: 44, height: 44).contentShape(Rectangle())
                        }
                        .buttonStyle(.pressable)
                        .accessibilityLabel("Edit preset \(i)")
                    }
                    Spacer(minLength: 0)
                }
                .frame(minHeight: compact ? 40 : 46)
                .frame(maxWidth: 240, alignment: .leading)
                .motionAnchor("ladder.\(i)", in: stage)
                .contentShape(Rectangle())
                .onTapGesture { if d.canCommand, !active { rig.selectPreset(i) } }
                .onLongPressGesture(minimumDuration: 0.45) { nav.edit(i) }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Preset \(i), \(tempText(p.fahrenheit, units)) degrees")
                .accessibilityValue([p.profile?.name, p.holdSeconds.map { "\($0) second session" }].compactMap { $0 }.joined(separator: ", "))
                .accessibilityAddTraits(active ? [.isButton, .isSelected] : .isButton)
                .accessibilityAction { if d.canCommand, !active { rig.selectPreset(i) } }
                .accessibilityAction(named: "Edit") { nav.edit(i) }
            }
        }
        .opacity(d.canCommand ? 1 : 0.5)
        .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: rig.activeIndex)
        .sensoryFeedback(.selection, trigger: rig.activeIndex)
    }

    // MARK: Controls

    @ViewBuilder private func controls(_ d: RigDisplay) -> some View {
        if d.isActive, d.canCommand {
            VStack(spacing: 14) {
                holdRow(d)
                // Always takes the tap. While a stop is already on its way and being
                // retried by the controller, another one would add nothing.
                Button { if !rig.isStopping { rig.stopSession() } } label: {
                    // The icon sits where the power button's icon was and blurs out of it.
                    // The word is there from the first frame.
                    MorphText(d.stopping ? "Stopping…" : "Stop").font(.rig(24, .medium))
                        .frame(maxWidth: .infinity)
                        .overlay(alignment: .leading) {
                            RigGlyph(kind: d.stopping ? .busy : .stop, from: wasStarting ? .busy : .power, size: 28)
                                .frame(width: 78)
                        }
                    .foregroundStyle(.black)
                    .frame(minHeight: 76)
                    .background(Theme.ink)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.pressable)
                .accessibilityLabel(d.stopping ? "Stopping" : "Stop heating")
                .accessibilitySortPriority(1)
            }
            // No fade between the two sets of controls: Stop is whole the moment a session exists.
            .transition(.identity)
        } else {
            idleControls(d).transition(.identity)
        }
    }

    private func holdRow(_ d: RigDisplay) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Session time").font(.rig(14)).foregroundStyle(Theme.ink2)
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Odometer(text: "\(d.holdTotal)")
                    Text("s")
                }
                .font(.rig(18, .medium))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(d.holdTotal) seconds")
            }
            Spacer(minLength: 0)
            holdButton("− 10 s", "Remove 10 seconds", enabled: d.extend > 0 && d.secondsLeft > 12) { rig.addTime(-1) }
            holdButton("+ 10 s", "Add 10 seconds", enabled: d.extend < d.maxExtend) { rig.addTime(1) }
        }
        .sensoryFeedback(.increase, trigger: d.extend)
    }

    private func holdButton(_ title: String, _ label: String, enabled: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.rig(17)).monospacedDigit().lineLimit(1).fixedSize()
                .padding(.horizontal, 18)
                .frame(minHeight: 52)
                .background(Theme.control)
                .overlay(Rectangle().strokeBorder(Theme.controlBorder, lineWidth: 1))
                .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.35)
        .accessibilityLabel(label)
    }

    private func idleControls(_ d: RigDisplay) -> some View {
        let order = rig.presetsByTemperature
        let pos = order.firstIndex(of: rig.activeIndex) ?? 0
        let canStart = d.canCommand && !d.isActive && !startLocked && !d.starting
        return HStack {
            if d.canCommand {
                Button { rig.startSession() } label: {
                    HStack(spacing: 16) {
                        RingButton(enabled: canStart || d.starting) { RigGlyph(kind: d.starting ? .busy : .power, from: hasRun ? .stop : nil) }
                        VStack(alignment: .leading, spacing: 2) {
                            MorphText(d.starting ? "Starting…" : "Heat to \(tempText(d.targetF, units))°").font(.rig(20))
                                .modifier(LandingBounce(trigger: stage.landings["heatLabel"] ?? 0))
                                .motionAnchor("heatLabel", in: stage)
                            if d.starting {
                                Text("Waiting for the rig").font(.rig(13)).foregroundStyle(Theme.ink2)
                            } else if d.phase == .cooling { Text("Heats again from \(tempText(d.temperatureF, units))°").font(.rig(13)).foregroundStyle(Theme.ink2) }
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.pressable)
                .disabled(!canStart)
                .accessibilityLabel(d.starting ? "Starting" : "Start heating to \(tempText(d.targetF, units)) degrees")
            } else {
                HStack(spacing: 16) {
                    RingButton(enabled: false) { PowerGlyph() }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(d.link == .syncing ? "Reading the rig…" : d.link == .reconnecting ? "Reconnecting…" : "Disconnected")
                            .font(.rig(20)).foregroundStyle(Theme.ink2).lineLimit(1).minimumScaleFactor(0.7)
                        if d.isStale, d.isActive {
                            Text("Stop it from the rig").font(.rig(14)).foregroundStyle(Theme.warning)
                        }
                    }
                }
                .accessibilityElement(children: .combine)
            }
            Spacer(minLength: 12)
            Rocker(
                plusLabel: "Hotter preset",
                minusLabel: "Cooler preset",
                canPlus: d.canCommand && pos < order.count - 1,
                canMinus: d.canCommand && pos > 0,
                onPlus: { rig.selectPreset(order[pos + 1]) },
                onMinus: { rig.selectPreset(order[pos - 1]) }
            )
        }
    }
}
