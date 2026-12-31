import RigKit
import SwiftUI

/// Edits one of the rig's five presets, in a panel over the whole screen.
/// Nothing reaches the rig until Save; leaving with changes asks first.
struct PresetEditView: View {
    let index: Int
    /// Closes the panel. The owner animates it away.
    let onClose: () -> Void
    /// Drawn once into a picture for the opening animation: no scroll view, nothing live.
    var flat = false
    @Environment(AppModel.self) private var model
    @Environment(Switch2Controller.self) private var rig
    @Environment(SessionMemory.self) private var memory
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(Prefs.units) private var units: Units = .f
    @State private var editF = 500
    @State private var editHold = 30
    @State private var editProfile: Switch2.HeatingProfile = .descent
    @State private var editCurve: [Switch2.CurvePoint] = []
    @State private var selectedPoint = 1
    @State private var saving = false
    @State private var saveError: String?
    @State private var saved = 0
    /// The rig confirmed the save. Only this plays the checkmark.
    @State private var confirmed = false
    @State private var closed = false
    @State private var loaded = false
    @State private var confirmDiscard = false

    private var preset: Switch2.Preset { rig.state.presets[index] }
    private var original: (f: Int, hold: Int, profile: Switch2.HeatingProfile, curve: [Switch2.CurvePoint]) {
        (preset.fahrenheit ?? 500, preset.holdSeconds ?? 30, preset.profile ?? .descent, Switch2.Curve.sorted(preset.curvePoints))
    }
    // Until the edits are loaded these read the preset itself, so a picture
    // of this view drawn before it ever appears shows the right numbers.
    // A Custom curve sets both: it starts at its first point and ends at its last.
    private var fahrenheit: Int {
        get { loaded ? (profile == .custom ? editCurve.first?.fahrenheit ?? editF : editF) : original.f }
        nonmutating set {
            if profile == .custom { editCurve = Switch2.Curve.starting(at: newValue, editCurve) } else { editF = newValue }
        }
    }
    private var hold: Int {
        get { loaded ? (profile == .custom ? editCurve.last?.seconds ?? editHold : editHold) : original.hold }
        nonmutating set { editHold = newValue }
    }
    private var profile: Switch2.HeatingProfile {
        get { loaded ? editProfile : original.profile }
        nonmutating set {
            // The first time Custom is picked there may be no curve yet: start from a flat line.
            if newValue == .custom, Switch2.Curve.problem(editCurve) != nil {
                editCurve = Switch2.Curve.flat(at: editF, seconds: editHold)
                selectedPoint = 1
            }
            editProfile = newValue
        }
    }
    private var curve: [Switch2.CurvePoint] { loaded ? editCurve : original.curve }
    private var dirty: Bool {
        loaded && (fahrenheit != original.f || hold != original.hold || profile != original.profile
            || (profile == .custom && editCurve != original.curve))
    }

    var body: some View {
        let d = RigDisplay(rig: rig, model: model, memory: memory)
        let canSave = dirty && !saving && !confirmed && d.canCommand && !d.isActive
        VStack(spacing: 0) {
            topBar(canSave: canSave)
            Group {
                if flat {
                    form(d).frame(maxHeight: .infinity, alignment: .top).clipped()
                } else {
                    ScrollView { form(d) }
                        .defaultScrollAnchor(DebugLaunch.scroll == "bottom" ? .bottom : .top)
                }
            }
            .overlay {
                if saving || confirmed {
                    VStack(spacing: 14) {
                        RingCheck(done: confirmed, size: 76)
                        MorphText(confirmed ? "Saved to the rig" : "Saving to the rig").font(.rig(17))
                    }
                    .padding(28)
                    .background(Theme.background.opacity(0.86))
                    .transition(.opacity)
                }
            }
            .animation(Motion.calm, value: saving || confirmed)
            if d.isActive || d.isStale {
                // Keeps the room. The real strip, with Stop, is drawn over this by the main view.
                StatusStrip(display: d, onStop: {}).hidden().accessibilityHidden(true)
            }
        }
        .background(Theme.background)
        .foregroundStyle(Theme.ink)
        .font(.rig(16))
        .onAppear(perform: load)
        .accessibilityAction(.escape) { if !saving { leave() } }
        .confirmationDialog("Discard the changes to preset \(index)?", isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button("Discard changes", role: .destructive) { close() }
            Button("Keep editing", role: .cancel) {}
        }
        .sensoryFeedback(.success, trigger: saved)
        .sensoryFeedback(.error, trigger: saveError) { _, new in new != nil }
    }

    // MARK: Pieces

    private func form(_ d: RigDisplay) -> some View {
        VStack(spacing: 0) {
            status(d).padding(.horizontal, 20)
            VStack(alignment: .leading, spacing: 0) {
                    temperature
                    Surface {
                        Row(title: "Session time", detail: profile == .custom ? "Set by the curve's last point" : "10 to 90 seconds", last: true) {
                            if profile == .custom {
                                Text("\(hold) s").font(.rig(16, .medium)).monospacedDigit()
                            } else {
                                SquareStepper(value: hold, range: 10...90, step: 5, label: "Session time", format: { "\($0) s" }) { hold = $0 }
                            }
                        }
                    }
                    .padding(.top, 24)

                    SectionLabel("Heating profile")
                    profiles
                    Text(profile.summary).font(.rig(15)).foregroundStyle(Theme.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 12).padding(.horizontal, 4)
                    if profile == .custom {
                        SectionLabel("Your curve")
                        CurveEditor(points: Binding(get: { curve }, set: { editCurve = $0 }), selected: $selectedPoint)
                        Footnote("The chamber gains about \(units == .f ? "10" : "5.5")° a second and loses about \(units == .f ? "3" : "1.7")°, so a point can only be as far from its neighbors as the rig can follow.")
                    }
                    Footnote("Saving takes about \(profile == .custom ? "four" : "three") seconds and changes button \(index) on the rig.")
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 32)
                .disabled(saving || confirmed)
                .opacity(saving || confirmed ? 0.35 : 1)
        }
    }

    private func topBar(canSave: Bool) -> some View {
        HStack(spacing: 12) {
            Button { leave() } label: {
                Text(dirty ? "Cancel" : "Close").font(.rig(16)).foregroundStyle(Theme.ink2)
                    .frame(minWidth: 44, minHeight: 44, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.pressable)
            .disabled(saving)
            Spacer(minLength: 0)
            SmallButton(title: confirmed ? "Saved" : saving ? "Saving…" : "Save", prominent: true, busy: saving) { Task { await save() } }
                .disabled(!canSave)
                .accessibilityHint(dirty ? "" : "Nothing has changed yet")
        }
        .overlay {
            VStack(spacing: 1) {
                Text("Preset \(index)").font(.rig(17, .medium)).accessibilityAddTraits(.isHeader)
                if !typeSize.isAccessibilitySize {
                    Text(dirty ? "Unsaved changes" : "Button \(index) on the rig")
                        .font(.rig(12)).foregroundStyle(dirty ? Theme.warning : Theme.ink3)
                }
            }
            .allowsHitTesting(false)
            // At the largest text sizes the wider Save button needs the middle of the bar.
            .opacity(typeSize.isAccessibilitySize && (saving || confirmed) ? 0 : 1)
        }
        .padding(.horizontal, 20)
        .padding(.top, 14).padding(.bottom, 10)
        .overlay(alignment: .bottom) { Theme.line.frame(height: 1) }
    }

    @ViewBuilder private func status(_ d: RigDisplay) -> some View {
        VStack(spacing: 10) {
            if let saveError {
                Notice(tone: .error, text: "Couldn't save. \(saveError) Your changes are still here.",
                       actionTitle: d.canCommand && !d.isActive ? "Try again" : nil, action: { Task { await save() } })
            }
            if d.isActive {
                Notice(text: "A session is running. Save when it ends.")
            } else if !d.canCommand {
                Notice(tone: .warning, text: "The rig isn't connected, so changes can't be saved right now.")
            }
            if saving {
                Notice(text: "Writing to the rig. Keep it close for a few seconds.")
            }
        }
        .padding(.top, 12)
    }

    private var temperature: some View {
        VStack(spacing: 0) {
            HStack {
                stepButton("minus", "Lower by 5 degrees", enabled: fahrenheit > 250) { fahrenheit = max(250, (fahrenheit - 1) / 5 * 5) }
                Spacer(minLength: 0)
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Odometer(text: tempText(fahrenheit, units), tracking: -4).font(.geist(96, .extraLight))
                        .foregroundStyle(Theme.heatInk(Double(fahrenheit)))
                    Text("°\(units.rawValue)").font(.geist(26, .light)).foregroundStyle(Theme.ink2)
                }
                .accessibilityHidden(true)
                Spacer(minLength: 0)
                stepButton("plus", "Raise by 5 degrees", enabled: fahrenheit < 650) { fahrenheit = min(650, fahrenheit / 5 * 5 + 5) }
            }

            SquareSlider(value: Binding(get: { Double(fahrenheit) }, set: { fahrenheit = Int($0.rounded()) }), range: 250...650,
                         tint: Theme.heatInk(Double(fahrenheit)))
                .padding(.top, 2)
                .sensoryFeedback(.selection, trigger: fahrenheit / 25)
                .accessibilityLabel("Temperature")
                .accessibilityValue("\(tempText(fahrenheit, units)) degrees \(units == .f ? "Fahrenheit" : "Celsius")")
            HStack {
                Text("\(tempText(250, units))°")
                Spacer()
                Text(units == .f ? "\(tempText(fahrenheit, .c)) °C" : "\(fahrenheit) °F").foregroundStyle(Theme.ink2)
                Spacer()
                Text("\(tempText(650, units))°")
            }
            .font(.rig(13)).monospacedDigit().foregroundStyle(Theme.ink3)
            .padding(.top, 6)
            .accessibilityHidden(true)
            if profile == .custom {
                Text("Where the curve starts. Moving it moves the whole curve.")
                    .font(.rig(14)).foregroundStyle(Theme.ink2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 10)
            }

            if dirty {
                HStack(spacing: 8) {
                    Text("Was \(tempText(original.f, units))° · \(original.profile.name) · \(original.hold) s").font(.rig(14)).foregroundStyle(Theme.ink2)
                    Spacer(minLength: 0)
                    Button(action: revert) {
                        Text("Reset").font(.rig(14, .medium)).foregroundStyle(Theme.accent)
                            .frame(minWidth: 44, minHeight: 44, alignment: .trailing).contentShape(Rectangle())
                    }
                    .buttonStyle(.pressable)
                }
                .padding(.top, 6)
                .transition(.opacity)
            }
        }
        .padding(.top, 14)
    }

    private var profiles: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: typeSize.isAccessibilitySize ? 2 : 3), spacing: 8) {
            ForEach(Switch2.HeatingProfile.allCases, id: \.self) { p in
                let active = p == profile
                Button { profile = p } label: {
                    VStack(spacing: 10) {
                        ProfileGlyph(profile: p, width: 38).foregroundStyle(active ? Theme.accent : Theme.ink2)
                        Text(p.name).font(.rig(15, active ? .medium : .regular)).lineLimit(1).minimumScaleFactor(0.8)
                    }
                    .frame(maxWidth: .infinity).frame(minHeight: 76)
                    .background(active ? Theme.surfaceStrong.opacity(0.7) : Theme.surface)
                    .overlay(Rectangle().strokeBorder(active ? Theme.accent : Theme.line, lineWidth: active ? 1.5 : 1))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.pressable)
                .accessibilityLabel(p.name)
                .accessibilityHint(p.summary)
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
        .sensoryFeedback(.selection, trigger: profile)
    }

    private func stepButton(_ icon: String, _ label: String, enabled: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 20, weight: .light))
                .frame(width: 52, height: 52)
                .background(Theme.surface)
                .overlay(Rectangle().strokeBorder(Theme.controlBorder, lineWidth: 1))
                .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .buttonRepeatBehavior(.enabled)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.35)
        .accessibilityLabel(label)
    }

    // MARK: Actions

    private func revert() {
        let o = original
        editF = o.f
        editHold = o.hold
        editCurve = o.curve
        editProfile = o.profile
        selectedPoint = min(1, max(0, o.curve.count - 1))
        // A Custom preset whose points the rig never sent still needs something to edit.
        if o.profile == .custom { profile = .custom }
    }

    private func load() {
        guard !loaded else { return }
        revert()
        loaded = true
        #if DEBUG
        switch DebugLaunch.edit {
        case "dirty": fahrenheit += 35; profile = .hill
        case "saving": fahrenheit += 35; profile = .hill; saving = true
        case "failed": fahrenheit += 35; profile = .hill; saveError = "The Switch 2 didn't answer in time."
        case "saved": confirmed = true
        case "custom", "customnew":
            profile = .custom
            if DebugLaunch.edit == "custom" {
                editCurve = [(0, 480), (12, 540), (30, 520), (45, 560)].map { Switch2.CurvePoint(seconds: $0.0, fahrenheit: $0.1) }
                selectedPoint = 2
            }
        default: break
        }
        if DebugLaunch.motion == "check" {
            // Loops the picture of a save. Nothing is written to the rig.
            Task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1.0))
                    saving = true
                    try? await Task.sleep(for: .seconds(1.3))
                    saving = false; confirmed = true
                    try? await Task.sleep(for: .seconds(1.8))
                    confirmed = false
                }
            }
        }
        #endif
    }

    private func leave() {
        if dirty, !confirmed { confirmDiscard = true } else { close() }
    }

    private func close() {
        guard !closed else { return }
        closed = true
        onClose()
    }

    private func save() async {
        saving = true
        saveError = nil
        var p = preset
        p.fahrenheit = fahrenheit
        p.celsius = Temperature.fahrenheitToCelsius(fahrenheit)
        p.holdSeconds = max(Switch2.Curve.shortest, hold)
        p.profile = profile
        if profile == .custom {
            p.curve = (0..<Switch2.Limits.curvePoints).map { editCurve.indices.contains($0) ? editCurve[$0] : Switch2.CurvePoint(seconds: 0, fahrenheit: 0, celsius: 0) }
        }
        let ok = await rig.savePreset(p)
        saving = false
        if ok {
            // Confirmed by the rig: only now does the ring close into a checkmark.
            confirmed = true
            saved += 1
            try? await Task.sleep(for: .seconds(RingCheck.finishDuration + 0.35))
            close()
        } else {
            // Shown here, next to the edits, instead of on the session screen.
            saveError = (rig.lastError ?? "The rig did not take the change.").replacingOccurrences(of: "Save preset: ", with: "").capitalizedFirst
            rig.lastError = nil
        }
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
