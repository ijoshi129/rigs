import SwiftUI

/// The round button with a glowing cyan ring, after the rig's power button.
struct RingButton<Icon: View>: View {
    var size: CGFloat = 78
    var enabled = true
    @ViewBuilder var icon: Icon

    var body: some View {
        ZStack {
            Circle().fill(Theme.control)
            Circle()
                .strokeBorder(enabled ? Theme.accent : Theme.controlBorder, lineWidth: 2.5)
                .shadow(color: enabled ? Theme.accent.opacity(0.55) : .clear, radius: 11)
            icon.foregroundStyle(enabled ? Theme.accent : Theme.ink3)
        }
        .frame(width: size, height: size)
    }
}

struct PowerGlyph: View {
    var body: some View {
        Image(systemName: "power").font(.system(size: 28, weight: .medium))
    }
}

struct StopGlyph: View {
    var size: CGFloat = 16
    var body: some View {
        Rectangle().frame(width: size, height: size)
    }
}

/// The +/− rocker, after the one on the rig.
struct Rocker: View {
    var plusLabel: String
    var minusLabel: String
    var canPlus: Bool
    var canMinus: Bool
    var onPlus: () -> Void
    var onMinus: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            half("+", plusLabel, canPlus, onPlus)
            half("−", minusLabel, canMinus, onMinus)
        }
        .frame(width: 56, height: 104)
        .background(Capsule().fill(Theme.control))
        .overlay(Capsule().strokeBorder(Theme.controlBorder, lineWidth: 1.5))
    }

    private func half(_ glyph: String, _ label: String, _ enabled: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(glyph)
                .font(.geist(26, .light))
                .foregroundStyle(Theme.ink)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.3)
        .accessibilityLabel(label)
    }
}

/// Shrinks a little while pressed, like the web app's buttons.
struct PressableStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1)
            .opacity(configuration.isPressed ? 0.75 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == PressableStyle {
    static var pressable: PressableStyle { PressableStyle() }
}

/// A flat, square-cornered surface with a hairline border.
struct Surface<Content: View>: View {
    var padding: CGFloat = 18
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) { content }
            .padding(.horizontal, padding)
            .background(Theme.surface)
            .overlay(Rectangle().strokeBorder(Theme.line, lineWidth: 1))
    }
}

/// One row inside a `Surface`: title, optional detail, trailing control.
/// At accessibility text sizes the control drops below the text.
struct Row<Trailing: View>: View {
    let title: String
    var detail: String?
    var last = false
    /// False keeps a small trailing mark (a chevron) beside the text at every size.
    var stacks = true
    @ViewBuilder var trailing: Trailing
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize && stacks
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            : AnyLayout(HStackLayout(spacing: 16))
        layout {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.rig(16))
                if let detail { Text(detail).font(.rig(13)).foregroundStyle(Theme.ink2) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }
        .frame(minHeight: 48)
        .padding(.vertical, 10)
        .overlay(alignment: .bottom) { if !last { Theme.line.frame(height: 1) } }
    }
}

/// A square on/off switch.
struct SquareToggle: View {
    @Binding var isOn: Bool
    let label: String
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if DEBUG
    @State private var demo = false
    #endif

    var body: some View {
        #if DEBUG
        let on = DebugLaunch.motion == "squash" ? demo : isOn
        #else
        let on = isOn
        #endif
        Button { isOn.toggle() } label: {
            ZStack(alignment: .leading) {
                Rectangle().fill(on ? Theme.accent : Theme.surfaceStrong)
                // The knob stretches as it crosses and squashes against the far end.
                Rectangle().fill(.white).frame(width: 28, height: 28)
                    .modifier(KnobTravel(progress: on ? 1 : 0, distance: 24, stretches: !reduceMotion))
                    .padding(2)
            }
            .frame(width: 56, height: 32)
            .animation(reduceMotion ? Motion.calm : Motion.bouncy, value: on)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.4)
        .accessibilityLabel(label)
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityAddTraits(.isToggle)
        .sensoryFeedback(.selection, trigger: isOn)
        #if DEBUG
        .task {
            // `-motion squash`: flips the picture only; nothing is sent to the rig.
            guard DebugLaunch.motion == "squash" else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1.2))
                demo.toggle()
            }
        }
        #endif
    }
}

/// A square slider drawn in SwiftUI alone, so it can sit inside a panel that a shader bends.
struct SquareSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step = 1.0
    var tint = Theme.accent
    /// True while a finger is on it.
    var onEditing: (Bool) -> Void = { _ in }
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        GeometryReader { geo in
            let knob: CGFloat = 28
            let travel = max(1, geo.size.width - knob)
            let fraction = (value - range.lowerBound) / (range.upperBound - range.lowerBound)
            ZStack(alignment: .leading) {
                Rectangle().fill(Theme.surfaceStrong).frame(height: 4)
                Rectangle().fill(tint).frame(width: knob / 2 + fraction * travel, height: 4)
                Rectangle().fill(.white).frame(width: knob, height: knob).offset(x: fraction * travel)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 1).onChanged { g in
                let f = min(1, max(0, (g.location.x - knob / 2) / travel))
                let raw = range.lowerBound + f * (range.upperBound - range.lowerBound)
                onEditing(true)
                value = (raw / step).rounded() * step
            }.onEnded { _ in onEditing(false) })
        }
        .frame(height: 44)
        .opacity(isEnabled ? 1 : 0.4)
        .accessibilityElement()
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: value = min(range.upperBound, value + step * 5)
            case .decrement: value = max(range.lowerBound, value - step * 5)
            @unknown default: break
            }
        }
    }
}

/// A square −/value/+ stepper. VoiceOver sees one adjustable control.
struct SquareStepper: View {
    let value: Int
    let range: ClosedRange<Int>
    var step = 1
    let label: String
    var format: (Int) -> String = { "\($0)" }
    let onChange: (Int) -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        HStack(spacing: 0) {
            button("−", enabled: value > range.lowerBound) { onChange(max(range.lowerBound, value - step)) }
            Text(format(value)).font(.rig(16, .medium)).monospacedDigit().frame(minWidth: 64)
            button("+", enabled: value < range.upperBound) { onChange(min(range.upperBound, value + step)) }
        }
        .background(Theme.surfaceStrong.opacity(0.7))
        .opacity(isEnabled ? 1 : 0.4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(format(value))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: onChange(min(range.upperBound, value + step))
            case .decrement: onChange(max(range.lowerBound, value - step))
            @unknown default: break
            }
        }
    }

    private func button(_ glyph: String, enabled: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(glyph).font(.geist(20)).frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.35)
    }
}

/// Square segmented control, e.g. °F / °C.
struct SquareSegmented<T: Hashable>: View {
    let options: [T]
    let selection: T
    let label: (T) -> String
    let onSelect: (T) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { o in
                Button { onSelect(o) } label: {
                    Text(label(o))
                        .font(.rig(15, o == selection ? .medium : .regular))
                        .foregroundStyle(o == selection ? Theme.ink : Theme.ink2)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(o == selection ? Theme.surfaceStrong : .clear)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(o == selection ? .isSelected : [])
            }
        }
        .padding(4)
        .frame(minHeight: 48)
        .fixedSize(horizontal: false, vertical: true)
        .background(Theme.surface)
        .overlay(Rectangle().strokeBorder(Theme.line, lineWidth: 1))
        .sensoryFeedback(.selection, trigger: selection)
    }
}

/// A small square button on a graphite fill (Forget, Rename…).
struct SmallButton: View {
    let title: String
    var prominent = false
    var busy = false
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if busy { Spinner(size: 15, lineWidth: 2).transition(.blurSwap) }
                MorphText(title).font(.rig(15, .medium))
            }
            .foregroundStyle(!isEnabled ? Theme.ink3 : prominent ? Theme.onAccent : Theme.ink)
            .padding(.horizontal, 18)
            .frame(minHeight: 44)
            .background(prominent && (isEnabled || busy) ? Theme.accent.opacity(busy ? 0.35 : 1) : Theme.surfaceStrong.opacity(isEnabled ? 1 : 0.6))
            .contentShape(Rectangle())
            .animation(Motion.spring, value: busy)
        }
        .buttonStyle(.pressable)
        .accessibilityLabel(title)
    }
}

/// Large title with an optional subtitle and back button.
struct ScreenHeader: View {
    let title: String
    var subtitle: String?
    var showsBack = false
    var trailing: AnyView?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            if showsBack {
                Button { dismiss() } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 16, weight: .medium))
                        .frame(width: 44, height: 44)
                        .background(Theme.surface)
                        .overlay(Rectangle().strokeBorder(Theme.line, lineWidth: 1))
                }
                .buttonStyle(.pressable)
                .foregroundStyle(Theme.ink)
                .accessibilityLabel("Back")
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.rig(34, .light)).tracking(-1).accessibilityAddTraits(.isHeader)
                if let subtitle { Text(subtitle).font(.rig(15)).foregroundStyle(Theme.ink2) }
            }
            Spacer(minLength: 0)
            trailing
        }
        .padding(.bottom, 20)
    }
}

/// The scrolling body every secondary screen shares. The tab bar sits
/// outside it, and the status bar gets a solid backing, so content never
/// shows through either.
struct Screen<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) { content }
                .padding(.horizontal, 20)
                .padding(.top, 16)
                .padding(.bottom, 32)
        }
        .defaultScrollAnchor(DebugLaunch.scroll == "bottom" ? .bottom : .top)
        .overlay(alignment: .top) {
            Theme.background.ignoresSafeArea(edges: .top).frame(height: 0)
        }
        .background(Theme.background)
        .toolbar(.hidden, for: .navigationBar)
    }
}

/// Small print under a group of controls.
struct Footnote: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(.rig(13)).foregroundStyle(Theme.ink3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 12).padding(.horizontal, 4)
    }
}

/// An inline message: what went wrong or what to watch for, with an optional action.
struct Notice: View {
    enum Tone { case info, warning, error }

    var tone = Tone.info
    let text: String
    var actionTitle: String?
    var action: (() -> Void)?
    var onDismiss: (() -> Void)?

    private var color: Color {
        switch tone {
        case .info: Theme.accent
        case .warning: Theme.warning
        case .error: Theme.error
        }
    }

    private var icon: String {
        switch tone {
        case .info: "info.circle"
        case .warning: "exclamationmark.triangle"
        case .error: "exclamationmark.octagon"
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).font(.system(size: 16, weight: .medium)).foregroundStyle(color)
                .padding(.top, 2).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 8) {
                Text(text).font(.rig(15)).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
                if let actionTitle, let action {
                    Button(action: action) {
                        Text(actionTitle).font(.rig(15, .medium)).foregroundStyle(color)
                            .frame(minHeight: 44, alignment: .leading).contentShape(Rectangle())
                    }
                    .buttonStyle(.pressable)
                    .padding(.vertical, -10)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let onDismiss {
                Button(action: onDismiss) {
                    Image(systemName: "xmark").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.ink2)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.pressable)
                .padding(.vertical, -11).padding(.trailing, -12)
                .accessibilityLabel("Dismiss")
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(Theme.surface)
        .overlay(alignment: .leading) { color.frame(width: 2) }
        .overlay(Rectangle().strokeBorder(Theme.line, lineWidth: 1))
        .accessibilityElement(children: .contain)
    }
}

/// Battery level with the system glyph. Amber when low, red when nearly empty.
struct BatteryBadge: View {
    let percent: Int
    var charging = false

    private var symbol: String {
        if charging { return "battery.100percent.bolt" }
        switch percent {
        case ..<13: return "battery.0percent"
        case ..<38: return "battery.25percent"
        case ..<63: return "battery.50percent"
        case ..<88: return "battery.75percent"
        default: return "battery.100percent"
        }
    }

    private var color: Color {
        if charging { return Theme.ink2 }
        return percent <= 5 ? Theme.error : percent <= RigDisplay.lowBattery ? Theme.warning : Theme.ink2
    }

    var body: some View {
        HStack(spacing: 6) {
            Text("\(percent)%").font(.rig(15, percent <= RigDisplay.lowBattery ? .medium : .regular)).monospacedDigit()
            Image(systemName: symbol).font(.system(size: 17))
        }
        .foregroundStyle(color)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Battery")
        .accessibilityValue("\(percent) percent\(charging ? ", charging" : percent <= RigDisplay.lowBattery ? ", low" : "")")
    }
}

/// A thin progress rule with a soft glow at the leading edge of the fill.
struct ProgressLine: View {
    let fraction: Double
    var color = Theme.accent
    var height: CGFloat = 3

    var body: some View {
        Rectangle().fill(Theme.faint.opacity(0.7)).frame(height: height)
            .overlay(alignment: .leading) {
                GeometryReader { g in
                    Rectangle().fill(color)
                        .frame(width: g.size.width * min(1, max(0, fraction)))
                        .shadow(color: color.opacity(0.7), radius: 5)
                }
            }
            .accessibilityHidden(true)
    }
}

/// A slim bar above the tab bar while a session runs or the link is down,
/// so Stop is one tap away from every tab and every sheet.
struct StatusStrip: View {
    let display: RigDisplay
    var onOpen: (() -> Void)?
    let onStop: () -> Void
    @AppStorage(Prefs.units) private var units: Units = .f
    @AppStorage(Prefs.heatColorsNumber) private var heatColors = true

    private var detail: String {
        if display.isStale { return display.isActive ? "The rig may still be heating" : "Waiting for \(display.name)" }
        switch display.phase {
        case .heating: return "to \(tempText(display.targetF, units))°"
        case .holding: return "\(clockText(display.secondsLeft)) left"
        default: return ""
        }
    }

    var body: some View {
        let tint = display.tint(heatColors: heatColors)
        HStack(spacing: 12) {
            Button { onOpen?() } label: {
                HStack(spacing: 12) {
                    if display.isStale {
                        Image(systemName: "antenna.radiowaves.left.and.right.slash")
                            .font(.system(size: 18)).foregroundStyle(Theme.warning).frame(width: 30)
                    } else {
                        Odometer(text: "\(tempText(display.temperatureF, units))°")
                            .font(.geist(26, .light)).foregroundStyle(tint)
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(display.phaseTitle).font(.rig(16, .medium))
                        if !detail.isEmpty { Text(detail).font(.rig(13)).foregroundStyle(Theme.ink2).monospacedDigit() }
                    }
                    Spacer(minLength: 0)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // Not `disabled`: that would dim the reading.
            .allowsHitTesting(onOpen != nil)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(display.summary(units))
            .accessibilityHint(onOpen == nil ? "" : "Opens the session")

            if display.isActive, display.canCommand {
                Button(action: onStop) {
                    HStack(spacing: 8) {
                        RigGlyph(kind: display.stopping ? .busy : .stop, size: 18)
                        MorphText(display.stopping ? "Stopping…" : "Stop").font(.rig(16, .medium))
                    }
                    .foregroundStyle(.black)
                    .padding(.horizontal, 20)
                    .frame(minHeight: 44)
                    .background(Theme.ink)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.pressable)
                .accessibilityLabel("Stop heating")
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .background(Theme.surface)
        .overlay(alignment: .top) {
            if display.isActive, !display.isStale {
                ProgressLine(fraction: display.phase == .holding ? 1 - display.holdProgress : display.heatProgress, color: tint, height: 2)
            } else {
                Theme.warning.opacity(0.8).frame(height: 2)
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }
}

extension View {
    /// Keeps the session and its Stop button within reach on a sheet, which
    /// covers the strip the main view draws. Shows nothing when no heat is running.
    func keepsStopInReach() -> some View { modifier(SheetSession()) }
}

private struct SheetSession: ViewModifier {
    @Environment(AppModel.self) private var model
    /// The connect screen has none.
    @Environment(SessionMemory.self) private var shared: SessionMemory?
    @State private var own = SessionMemory()

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom, spacing: 0) {
            if let rig = model.rig { SheetStrip(rig: rig, model: model, memory: shared ?? own) }
        }
    }

    /// Apart from the sheet, so a new status redraws only the strip.
    private struct SheetStrip: View {
        let rig: Switch2Controller
        let model: AppModel
        let memory: SessionMemory

        var body: some View {
            let d = RigDisplay(rig: rig, model: model, memory: memory)
            if d.isActive {
                StatusStrip(display: d, onStop: { if !rig.isStopping { rig.stopSession() } })
                    .foregroundStyle(Theme.ink)
                    .background(Theme.surface)
            }
        }
    }
}
