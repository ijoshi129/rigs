import RigKit
import SwiftUI

/// The five buttons on the rig, in the rig's order. Each row carries its
/// button number and a bar in its temperature's color, so five presets with
/// the same profile still read apart at a glance.
struct PresetsView: View {
    @Environment(AppModel.self) private var model
    @Environment(Switch2Controller.self) private var rig
    @Environment(SessionMemory.self) private var memory
    @Environment(Navigator.self) private var nav
    @Environment(MotionStage.self) private var stage
    @AppStorage(Prefs.units) private var units: Units = .f

    var body: some View {
        let d = RigDisplay(rig: rig, model: model, memory: memory)
        let uses = rig.state.analytics.presetCycles
        Screen {
            ScreenHeader(title: "Presets", subtitle: "The five buttons on the rig")

            if !d.canCommand {
                Notice(tone: .warning, text: d.link == .syncing ? "Reading presets from the rig…" : "Not connected. These are the presets from last time.").padding(.bottom, 14)
            } else if d.isActive {
                Notice(text: "A session is running. Presets can be edited when it ends.").padding(.bottom, 14)
            }

            VStack(spacing: 8) {
                ForEach(rig.userPresets) { p in
                    row(p, active: p.index == rig.activeIndex, uses: uses.flatMap { $0.indices.contains(p.index - 1) ? $0[p.index - 1] : nil }, d: d)
                        .motionAnchor("presetRow.\(p.index)", in: stage)
                        .staggered(p.index - 1, shown: nav.tab == .presets)
                }
            }

            Footnote("Tap a preset to change it. Saving writes it to the rig, so its buttons match the app.")
        }
    }

    private func row(_ p: Switch2.Preset, active: Bool, uses: Int?, d: RigDisplay) -> some View {
        let heat = Theme.heat(Double(p.fahrenheit ?? 100))
        let facts = [p.holdSeconds.map { "\($0) s session" }, uses.map { "\($0.formatted()) \($0 == 1 ? "heat" : "heats")" }].compactMap { $0 }.joined(separator: " · ")
        return Button { nav.edit(p.index) } label: {
            HStack(spacing: 14) {
                Text("\(p.index)")
                    .font(.geist(15, .medium)).monospacedDigit()
                    .foregroundStyle(active ? Theme.onAccent : Theme.ink)
                    .frame(width: 30, height: 30)
                    .background(active ? Theme.accent : Color.clear)
                    .overlay(Rectangle().strokeBorder(active ? Theme.accent : Theme.controlBorder, lineWidth: 1))
                Text("\(tempText(p.fahrenheit, units))°")
                    .font(.geist(34, .light)).monospacedDigit()
                    .frame(minWidth: 84, alignment: .leading)
                VStack(alignment: .leading, spacing: 4) {
                    let name = Text(p.profile?.name ?? "Profile").font(.rig(16, .medium)).lineLimit(1).fixedSize()
                    let tag = Text("In use").font(.rig(12, .medium)).foregroundStyle(Theme.accent).lineLimit(1).fixedSize()
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .overlay(Rectangle().strokeBorder(Theme.accent.opacity(0.6), lineWidth: 1))
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) {
                            ProfileGlyph(profile: p.profile, width: 22).foregroundStyle(Theme.ink2)
                            name
                            if active { tag }
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            name
                            if active { tag }
                        }
                    }
                    if !facts.isEmpty { Text(facts).font(.rig(13)).foregroundStyle(Theme.ink2) }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.ink3)
            }
            .padding(.leading, 18).padding(.trailing, 14)
            .padding(.vertical, 16)
            .frame(minHeight: 76)
            .background(Theme.surface)
            .overlay(alignment: .leading) { heat.frame(width: 3) }
            .overlay(Rectangle().strokeBorder(active ? Theme.accent.opacity(0.55) : Theme.line, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .disabled(d.isActive && !d.isStale)
        .opacity(d.isActive && !d.isStale ? 0.55 : 1)
        .contextMenu {
            if !active, d.canCommand, !d.isActive {
                Button("Use this preset", systemImage: "checkmark") { rig.selectPreset(p.index) }
            }
            Button("Edit", systemImage: "pencil") { nav.edit(p.index) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Preset \(p.index), \(tempText(p.fahrenheit, units)) degrees\(active ? ", in use" : "")")
        .accessibilityValue([p.profile?.name, p.holdSeconds.map { "\($0) second session" }, uses.map { "used \($0) times" }].compactMap { $0 }.joined(separator: ", "))
        .accessibilityHint("Opens the editor")
        .accessibilityAddTraits(.isButton)
    }
}

/// A small line drawing of a heating profile's shape.
struct ProfileGlyph: View {
    let profile: Switch2.HeatingProfile?
    var width: CGFloat = 26

    var body: some View {
        Canvas { ctx, size in
            guard let profile else { return }
            let sx = size.width / 26, sy = size.height / 12
            func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * sx, y: y * sy) }
            var p = Path()
            switch profile {
            case .steady: p.move(to: pt(1, 6)); p.addLine(to: pt(25, 6))
            case .ascent: p.move(to: pt(1, 10)); p.addCurve(to: pt(25, 2), control1: pt(10, 10), control2: pt(14, 2))
            case .descent: p.move(to: pt(1, 2)); p.addCurve(to: pt(25, 10), control1: pt(10, 2), control2: pt(14, 10))
            case .valley: p.move(to: pt(1, 2)); p.addCurve(to: pt(13, 10), control1: pt(7, 2), control2: pt(9, 10)); p.addCurve(to: pt(25, 2), control1: pt(17, 10), control2: pt(19, 2))
            case .hill: p.move(to: pt(1, 10)); p.addCurve(to: pt(13, 2), control1: pt(7, 10), control2: pt(9, 2)); p.addCurve(to: pt(25, 10), control1: pt(17, 2), control2: pt(19, 10))
            case .custom: p.move(to: pt(1, 8)); p.addLine(to: pt(7, 3)); p.addLine(to: pt(13, 7)); p.addLine(to: pt(19, 2)); p.addLine(to: pt(25, 6))
            }
            ctx.stroke(p, with: .foreground, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
        }
        .frame(width: width, height: width * 12 / 26)
        .accessibilityHidden(true)
    }
}
