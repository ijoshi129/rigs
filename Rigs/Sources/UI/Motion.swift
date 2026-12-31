import Observation
import SwiftUI

/// One family of motion. Every animation in the app takes its timing from
/// here, so the pieces feel like they belong to each other.
///
/// Rules the components keep:
/// - Motion never gates a control. State changes at once; the picture catches up.
/// - Under Reduce Motion each effect has a calm stand-in (a short fade), never nothing.
/// - VoiceOver hears the final value, not the glyphs that make up the effect.
enum Motion {
    /// The standard move: pills, panels, letters finding their place.
    static let spring = Animation.spring(response: 0.42, dampingFraction: 0.84)
    /// The same move allowed to overshoot: knobs, landings, staggered items.
    static let bouncy = Animation.spring(response: 0.42, dampingFraction: 0.6)
    /// Short swaps: icons, digits.
    static let quick = Animation.easeOut(duration: quickDuration)
    static let quickDuration = 0.26
    /// What leaves gets out of the way faster than what arrives.
    static let exit = Animation.easeOut(duration: 0.11)
    /// The stand-in under Reduce Motion.
    static let calm = Animation.easeInOut(duration: 0.2)

    /// One digit's roll.
    static let rollDuration = 0.24
    static let roll = Animation.easeInOut(duration: rollDuration)
    /// Each place to the left starts this much later, so digits roll one at a time.
    static let rollStagger = 0.04
    /// A number that changed again within this long is in steady motion: its digits roll without the blur.
    static let rollSettle = 2.5
    /// A digit asked to change again within this long snaps instead of rolling.
    static let rollRush = 0.6

    /// Delay between neighbours fanning in, and how many get their own delay.
    static let staggerStep = 0.035
    static let staggerLimit = 12

    /// A flight along an arc, and a panel drawn into its row.
    static let arcDuration = 0.62
    static let genieDuration = 0.5

    /// Blur at the middle of a swap, in points.
    static let blur: CGFloat = 7

    /// The edge glow: degrees a second, and frames a second.
    static let glowSpeed = 80.0
    static let glowFrameRate = 30.0
}

// MARK: - Blur fade

/// What a swapped glyph or letter looks like on its way in or out.
private struct BlurFade: ViewModifier {
    let amount: Double
    var scale = 0.6

    func body(content: Content) -> some View {
        content
            .opacity(1 - amount)
            .blur(radius: Motion.blur * amount)
            .scaleEffect(1 - (1 - scale) * amount)
    }
}

extension AnyTransition {
    /// Blurs in over `Motion.quick`; blurs out faster, so the old picture
    /// never lingers over the new meaning.
    static var blurSwap: AnyTransition {
        .asymmetric(
            insertion: .modifier(active: BlurFade(amount: 1), identity: BlurFade(amount: 0)).animation(Motion.quick),
            removal: .modifier(active: BlurFade(amount: 1), identity: BlurFade(amount: 0)).animation(Motion.exit)
        )
    }

    /// The same for letters: no scaling, they just come into focus.
    static var blurLetter: AnyTransition {
        .modifier(active: BlurFade(amount: 1, scale: 0.9), identity: BlurFade(amount: 0, scale: 0.9))
    }
}

// MARK: - 7. Icon swap

/// Shows one icon per `id`; when the id changes the old icon blurs out and
/// the new one blurs in. The new icon is the only one that takes any time.
struct IconSwap<ID: Hashable, Icon: View>: View {
    let id: ID
    @ViewBuilder var icon: Icon
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            icon.id(id).transition(reduceMotion ? .opacity.animation(Motion.calm) : .blurSwap)
        }
        .animation(reduceMotion ? Motion.calm : Motion.quick, value: id)
    }
}

/// The rig's own glyphs, swapped with a blur.
struct RigGlyph: View {
    enum Kind: Hashable { case power, stop, busy }

    let kind: Kind
    /// Drawn for the first frame, then swapped to `kind`: a control that
    /// replaces another one can pick up the icon the old one had.
    var from: Kind?
    var size: CGFloat = 28
    @State private var shown: Kind?

    var body: some View {
        IconSwap(id: shown ?? from ?? kind) {
            switch shown ?? from ?? kind {
            case .power: Image(systemName: "power").font(.system(size: size, weight: .medium))
            case .stop: Rectangle().frame(width: size * 0.62, height: size * 0.62)
            case .busy: Spinner(size: size * 0.8)
            }
        }
        .frame(width: size, height: size)
        .onAppear { shown = kind }
        .onChange(of: kind) { _, new in shown = new }
        .accessibilityHidden(true)
    }
}

/// An open ring that turns. Under Reduce Motion it stays still and breathes instead.
struct Spinner: View {
    var size: CGFloat = 20
    var lineWidth: CGFloat = 2.2
    @State private var turning = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Circle()
            .trim(from: 0, to: 0.72)
            .stroke(style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
            .rotationEffect(.degrees(turning && !reduceMotion ? 360 : 0))
            .opacity(turning && reduceMotion ? 0.35 : 1)
            .frame(width: size, height: size)
            .onAppear {
                withAnimation(reduceMotion ? .easeInOut(duration: 0.9).repeatForever(autoreverses: true)
                                           : .linear(duration: 0.9).repeatForever(autoreverses: false)) { turning = true }
            }
    }
}

// MARK: - 3. Squash and stretch

/// Moves a knob along its track. It stretches while it travels and squashes
/// against the end when the spring overshoots.
struct KnobTravel: ViewModifier, @preconcurrency Animatable {
    /// 0 at the leading end, 1 at the trailing end; a bouncy spring takes it past both.
    var progress: Double
    let distance: CGFloat
    var stretches = true

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let inside = min(1, max(0, progress))
        let over = progress > 1 ? progress - 1 : progress < 0 ? -progress : 0
        let stretch = stretches ? sin(inside * .pi) * 0.42 : 0
        let squash = stretches ? min(0.3, over * 2.6) : 0
        content
            .scaleEffect(x: 1 + stretch - squash, y: 1 - stretch * 0.22 + squash * 0.5,
                         anchor: progress > 1 ? .trailing : progress < 0 ? .leading : .center)
            .offset(x: inside * distance)
    }
}

/// A quick squash and recover, for something that has just been landed on.
struct LandingBounce: ViewModifier {
    let trigger: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.phaseAnimator([0, 1, 2], trigger: trigger) { view, phase in
            view
                .scaleEffect(x: reduceMotion ? 1 : phase == 1 ? 1.28 : 1, y: reduceMotion ? 1 : phase == 1 ? 0.74 : 1, anchor: .bottom)
                .foregroundStyle(phase == 1 ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.foreground))
        } animation: { phase in
            phase == 1 ? .easeOut(duration: 0.1) : Motion.bouncy
        }
    }
}

// MARK: - 5. Stagger

/// Items fan in one after another when `shown` turns true, and reset at
/// once when it turns false, ready for the next time.
private struct Stagger: ViewModifier {
    let index: Int
    let shown: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let delay = Double(min(index, Motion.staggerLimit)) * Motion.staggerStep
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown || reduceMotion ? 0 : 18)
            .scaleEffect(shown || reduceMotion ? 1 : 0.92)
            .animation(shown ? (reduceMotion ? Motion.calm : Motion.bouncy.delay(delay)) : nil, value: shown)
    }
}

extension View {
    func staggered(_ index: Int, shown: Bool) -> some View {
        modifier(Stagger(index: index, shown: shown))
    }
}

// MARK: - 2. Arc paths

/// Where things are on screen, and what is flying between them.
@MainActor @Observable
final class MotionStage {
    struct Flight: Identifiable {
        let id = UUID()
        let text: String
        let from: CGPoint
        let to: CGPoint
        let target: String
    }

    @ObservationIgnored private var frames: [String: CGRect] = [:]
    private(set) var flights: [Flight] = []
    /// Counts landings per anchor, so the target can react.
    private(set) var landings: [String: Int] = [:]

    func place(_ name: String, _ frame: CGRect) { frames[name] = frame }
    func frame(_ name: String) -> CGRect? { frames[name].flatMap { $0.isEmpty ? nil : $0 } }

    /// Sends a label from one anchor to another along an arc. With
    /// `animated` false nothing flies and the target just reacts.
    func fly(_ text: String, from: String, to: String, animated: Bool = true) {
        guard animated, let a = frame(from), let b = frame(to) else {
            landings[to, default: 0] += 1
            return
        }
        let flight = Flight(text: text, from: CGPoint(x: a.midX, y: a.midY), to: CGPoint(x: b.midX, y: b.midY), target: to)
        flights.append(flight)
        Task {
            try? await Task.sleep(for: .seconds(Motion.arcDuration * 0.92))
            landings[to, default: 0] += 1
            try? await Task.sleep(for: .seconds(Motion.arcDuration * 0.2))
            flights.removeAll { $0.id == flight.id }
        }
    }
}

extension View {
    /// Reports this view's place on screen to the stage under `name`.
    func motionAnchor(_ name: String, in stage: MotionStage?) -> some View {
        onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { stage?.place(name, $0) }
    }
}

/// A point on the curve between two places: not the straight line, but a
/// throw that rises first and drops in.
private struct ArcPosition: ViewModifier, @preconcurrency Animatable {
    var progress: Double
    let from: CGPoint
    let to: CGPoint

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    private var point: CGPoint {
        let dx = to.x - from.x, dy = to.y - from.y
        let length = max(1, (dx * dx + dy * dy).squareRoot())
        // The control point sits off the midpoint, on the side that makes the throw rise.
        var nx = -dy / length, ny = dx / length
        if ny > 0 { nx = -nx; ny = -ny }
        if abs(dx) < 40 { nx = 1; ny = 0 }
        let lift = min(190, max(70, length * 0.42))
        let c = CGPoint(x: (from.x + to.x) / 2 + nx * lift, y: (from.y + to.y) / 2 + ny * lift)
        let t = progress, u = 1 - progress
        return CGPoint(x: u * u * from.x + 2 * u * t * c.x + t * t * to.x,
                       y: u * u * from.y + 2 * u * t * c.y + t * t * to.y)
    }

    func body(content: Content) -> some View {
        let t = progress
        content
            .scaleEffect(1 - 0.5 * t)
            .opacity(t > 0.86 ? (1 - t) / 0.14 : min(1, t * 8))
            .position(point)
    }
}

/// Draws the flights. Sits over everything and takes no touches.
struct FlightLayer: View {
    let stage: MotionStage

    var body: some View {
        GeometryReader { geo in
            let origin = geo.frame(in: .global).origin
            ForEach(stage.flights) { f in
                FlyingLabel(flight: f, origin: origin)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private struct FlyingLabel: View {
        let flight: MotionStage.Flight
        let origin: CGPoint
        @State private var progress = 0.0

        var body: some View {
            Text(flight.text)
                .font(.geist(26, .light)).monospacedDigit()
                .foregroundStyle(Theme.ink)
                .shadow(color: Theme.accent.opacity(0.8), radius: 10)
                .fixedSize()
                .modifier(ArcPosition(progress: progress,
                                      from: CGPoint(x: flight.from.x - origin.x, y: flight.from.y - origin.y),
                                      to: CGPoint(x: flight.to.x - origin.x, y: flight.to.y - origin.y)))
                .onAppear {
                    withAnimation(.easeInOut(duration: Motion.arcDuration)) { progress = 1 }
                }
        }
    }
}

// MARK: - 1. Edge glow

/// The screen's edges glow while something is under way, the way they do
/// for Siri: a soft band of light whose bright patches travel round.
struct EdgeGlow: View {
    let color: Color
    let active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack {
            if active {
                // Only the gradient turns. The blurred band is a mask drawn once.
                TimelineView(.animation(minimumInterval: 1 / Motion.glowFrameRate, paused: reduceMotion || scenePhase != .active)) { context in
                    let t = context.date.timeIntervalSinceReferenceDate
                    let angle = reduceMotion ? 40 : (t * Motion.glowSpeed).truncatingRemainder(dividingBy: 360)
                    Rectangle()
                        .fill(AngularGradient(stops: [
                            .init(color: color, location: 0),
                            .init(color: color.opacity(0.3), location: 0.2),
                            .init(color: color.opacity(0.95), location: 0.45),
                            .init(color: color.opacity(0.25), location: 0.7),
                            .init(color: color, location: 1),
                        ], center: .center, angle: .degrees(angle)))
                        .opacity(reduceMotion ? 0.75 : 0.82 + 0.18 * sin(t * 2.2))
                }
                .mask { GlowBand() }
                .opacity(reduceTransparency ? 0.6 : 1)
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.5), value: active)
        .animation(.easeInOut(duration: 0.6), value: color)
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// The shape of the glow: tight and bright at the very edge, wide and faint further in.
    private struct GlowBand: View, Equatable {
        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 58, style: .continuous)
            ZStack {
                shape.strokeBorder(.white.opacity(0.7), lineWidth: 26).blur(radius: 22)
                shape.strokeBorder(.white, lineWidth: 7).blur(radius: 6)
            }
            .padding(-4)
            .drawingGroup()
        }
    }
}
