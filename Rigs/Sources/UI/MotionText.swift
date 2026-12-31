import SwiftUI

// MARK: - 4. Text morph

/// Text that changes by its letters: the ones the old and new strings share
/// slide to their new places, the rest blur out and in.
/// "Heating" to "Holding" keeps its H and its "ing".
struct MorphText: View {
    let text: String
    @State private var glyphs: [Glyph]
    @State private var nextID: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    struct Glyph: Identifiable, Equatable {
        let id: Int
        let character: Character
    }

    init(_ text: String) {
        self.text = text
        let start = text.enumerated().map { Glyph(id: $0.offset, character: $0.element) }
        _glyphs = State(initialValue: start)
        _nextID = State(initialValue: start.count)
    }

    var body: some View {
        Group {
            if reduceMotion || typeSize.isAccessibilitySize {
                // The calm stand-in, and the one that can wrap at the largest text sizes.
                Text(text).contentTransition(.opacity).animation(Motion.calm, value: text)
            } else {
                HStack(spacing: 0) {
                    ForEach(glyphs) { g in
                        Text(String(g.character)).transition(.blurLetter)
                    }
                }
                .lineLimit(1)
                .fixedSize()
            }
        }
        .onChange(of: text) { _, new in
            let aligned = Self.align(glyphs, to: new, nextID: &nextID)
            withAnimation(Motion.spring) { glyphs = aligned }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
    }

    /// Keeps the identity of every letter on a longest common subsequence
    /// of the two strings; everything else is new.
    static func align(_ old: [Glyph], to new: String, nextID: inout Int) -> [Glyph] {
        let b = Array(new)
        let n = old.count, m = b.count
        var table = Array(repeating: Array(repeating: 0, count: m + 1), count: n + 1)
        if n > 0, m > 0 {
            for i in stride(from: n - 1, through: 0, by: -1) {
                for j in stride(from: m - 1, through: 0, by: -1) {
                    table[i][j] = old[i].character == b[j] ? table[i + 1][j + 1] + 1 : max(table[i + 1][j], table[i][j + 1])
                }
            }
        }
        var result: [Glyph] = []
        var i = 0, j = 0
        while j < m {
            if i < n, old[i].character == b[j] {
                result.append(old[i])
                i += 1
                j += 1
            } else if i < n, table[i + 1][j] >= table[i][j + 1] {
                i += 1
            } else {
                result.append(Glyph(id: nextID, character: b[j]))
                nextID += 1
                j += 1
            }
        }
        return result
    }
}

// MARK: - 8. Odometer

/// A number whose digits roll, one place at a time, and blur while they move.
///
/// The blur is for a number that changes now and then. One that keeps
/// changing, as a live temperature or a countdown does, rolls sharp, so it
/// can be read at any moment.
///
/// It is built for a value that never stops changing: a digit that is asked
/// to change again before its roll has finished snaps to the new value
/// instead of blurring for ever, and every digit comes to rest sharp on the
/// true value. Anything that is not a digit is drawn as it is.
struct Odometer: View {
    let text: String
    /// Extra space between characters, in points. Negative tightens.
    var tracking: CGFloat = 0
    @State private var pace = RollPace()

    var body: some View {
        let characters = Array(text)
        HStack(alignment: .firstTextBaseline, spacing: tracking) {
            ForEach(Array(characters.enumerated()), id: \.offset) { i, c in
                // Identity counts from the right, so the units stay the units when a digit is added.
                let place = characters.count - 1 - i
                if let d = c.wholeNumberValue {
                    RollingDigit(digit: d, delay: Double(min(place, 3)) * Motion.rollStagger, pace: pace).id(place)
                } else {
                    Text(String(c)).id(place)
                }
            }
        }
        .monospacedDigit()
        .lineLimit(1)
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
    }
}

/// When one odometer last changed, shared by its digits so they agree on
/// whether the number is in steady motion. Not observed: it never redraws anything.
@MainActor
private final class RollPace {
    private var latest = Date.distantPast
    private var before = Date.distantPast

    /// Call from each digit that changes. Digits changing in the same update
    /// count as one change. True when the change before this one was recent.
    func isSteady(at now: Date) -> Bool {
        if now.timeIntervalSince(latest) > 0.05 {
            before = latest
            latest = now
        }
        return latest.timeIntervalSince(before) < Motion.rollSettle
    }
}

private struct RollingDigit: View {
    let digit: Int
    let delay: Double
    let pace: RollPace
    /// What is resting in the column, and what rolled out of it last.
    @State private var showing: Int
    @State private var previous: Int
    @State private var upward = true
    /// Counts rolls. Animating it from one whole number to the next is one roll.
    @State private var turn = 0.0
    /// Where `turn` rested before the roll in hand. Kept apart from `turn` so the
    /// old digit stays up until the roll really starts.
    @State private var base = -1.0
    @State private var lastChange = Date.distantPast
    /// False while the number keeps changing: it rolls, but stays sharp.
    @State private var blurs = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(digit: Int, delay: Double, pace: RollPace) {
        self.digit = digit
        self.delay = delay
        self.pace = pace
        _showing = State(initialValue: digit)
        _previous = State(initialValue: digit)
    }

    var body: some View {
        // A hidden zero gives the column its size and baseline.
        Text("0").hidden()
            .overlay { DigitRoll(position: turn, base: base, from: previous, to: showing, upward: upward, rolls: !reduceMotion, blurs: blurs) }
            .onChange(of: digit) { _, new in
                // However far the number jumped, the column makes one roll: old digit out, new digit in.
                var step = (new - showing + 10) % 10
                if step > 5 { step -= 10 }
                let now = Date.now
                // Changes that come faster than a roll can be read just land.
                let rushed = now.timeIntervalSince(lastChange) < max(Motion.rollDuration + delay, Motion.rollRush)
                lastChange = now
                let steady = pace.isSteady(at: now)
                let rest = turn.rounded()
                var still = Transaction()
                still.disablesAnimations = true
                withTransaction(still) {
                    previous = showing
                    showing = new
                    upward = step >= 0
                    base = rest
                    blurs = !steady
                    if rushed { turn = rest + 1 }
                }
                if !rushed {
                    withAnimation(reduceMotion ? Motion.calm : Motion.roll.delay(delay)) { turn = rest + 1 }
                }
            }
    }
}

/// One column part way through a roll from one digit to the next.
private struct DigitRoll: View, @preconcurrency Animatable {
    var position: Double
    let base: Double
    let from: Int
    let to: Int
    let upward: Bool
    let rolls: Bool
    let blurs: Bool

    var animatableData: Double {
        get { position }
        set { position = newValue }
    }

    var body: some View {
        // 0 while the old digit rests, 1 once the new one has landed.
        let part = min(1, max(0, position - base))
        GeometryReader { geo in
            let travel = (rolls ? geo.size.height * 0.4 : 0) * (upward ? 1 : -1)
            ZStack {
                if part < 0.999 {
                    Text("\(from)").offset(y: -part * travel).opacity(1 - part)
                }
                Text("\(to)").offset(y: (1 - part) * travel).opacity(part)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .blur(radius: rolls && blurs ? sin(part * .pi) * min(Motion.blur, geo.size.height * 0.04) : 0)
        }
    }
}

// MARK: - 10. Ring to checkbox

/// A loading ring that, once the work is confirmed, closes, fills and
/// draws its own checkmark. Call `done` only when the result is known good.
struct RingCheck: View {
    let done: Bool
    var size: CGFloat = 64
    var color = Theme.accent
    var mark = Theme.onAccent
    @State private var turning = false
    @State private var closed = false
    @State private var fill = 0.0
    @State private var check = 0.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let line = max(2, size * 0.055)
        ZStack {
            Circle().stroke(color.opacity(0.22), lineWidth: line).padding(line / 2)
            Circle()
                .trim(from: 0, to: closed ? 1 : 0.28)
                .stroke(color, style: StrokeStyle(lineWidth: line, lineCap: .round))
                .padding(line / 2)
                .rotationEffect(.degrees(turning ? 360 : 0))
                .rotationEffect(.degrees(-90))
            Donut(thickness: fill).fill(color, style: FillStyle(eoFill: true))
            CheckMark()
                .trim(from: 0, to: check)
                .stroke(mark, style: StrokeStyle(lineWidth: line * 1.25, lineCap: .round, lineJoin: .round))
                .padding(size * 0.29)
        }
        .frame(width: size, height: size)
        .onAppear {
            // Under Reduce Motion the open ring stays where it is.
            if !reduceMotion {
                withAnimation(.linear(duration: 0.9).repeatForever(autoreverses: false)) { turning = true }
            }
            if done { finish(animated: false) }
        }
        .onChange(of: done) { _, now in
            if now { finish(animated: true) } else { closed = false; fill = 0; check = 0 }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(done ? "Saved" : "Saving")
    }

    private func finish(animated: Bool) {
        guard animated else { closed = true; fill = 1; check = 1; return }
        if reduceMotion {
            withAnimation(Motion.calm) { closed = true; fill = 1; check = 1 }
            return
        }
        withAnimation(.easeOut(duration: 0.22)) { closed = true }
        withAnimation(.easeIn(duration: 0.24).delay(0.2)) { fill = 1 }
        withAnimation(.easeOut(duration: 0.3).delay(0.46)) { check = 1 }
    }

    /// How long the whole change takes, for whoever waits on it.
    static let finishDuration = 0.8

    /// A disc filling in from its rim: 0 is nothing, 1 is solid.
    private struct Donut: Shape {
        var thickness: Double
        var animatableData: Double {
            get { thickness }
            set { thickness = newValue }
        }

        func path(in rect: CGRect) -> Path {
            var p = Path()
            guard thickness > 0.001 else { return p }
            p.addEllipse(in: rect)
            let inset = rect.width / 2 * min(1, thickness)
            if thickness < 0.999 { p.addEllipse(in: rect.insetBy(dx: inset, dy: inset)) }
            return p
        }
    }

    private struct CheckMark: Shape {
        func path(in rect: CGRect) -> Path {
            var p = Path()
            p.move(to: CGPoint(x: rect.minX, y: rect.minY + rect.height * 0.55))
            p.addLine(to: CGPoint(x: rect.minX + rect.width * 0.38, y: rect.maxY - rect.height * 0.08))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + rect.height * 0.12))
            return p
        }
    }
}

// MARK: - 9. Icon to search bar

/// A magnifying glass that opens into a search field and closes back.
struct SearchPill: View {
    @Binding var text: String
    @Binding var isOpen: Bool
    let prompt: String
    let label: String
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(isOpen ? Theme.ink2 : Theme.ink)
                .frame(width: 20)
                .accessibilityHidden(true)
            if isOpen {
                TextField(prompt, text: $text)
                    .font(.rig(16))
                    .focused($focused)
                    .submitLabel(.search)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .accessibilityLabel(label)
                    .transition(.opacity)
                Button { close() } label: {
                    Image(systemName: "xmark").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.ink2)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.pressable)
                .accessibilityLabel("Close search")
                .padding(.trailing, -12)
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: isOpen ? .infinity : 44, minHeight: 44, alignment: .leading)
        .background(Theme.surface)
        .overlay(Rectangle().strokeBorder(isOpen ? Theme.accent.opacity(0.6) : Theme.controlBorder, lineWidth: 1))
        .clipped()
        .contentShape(Rectangle())
        .onTapGesture { if !isOpen { open() } }
        .accessibilityElement(children: isOpen ? .contain : .ignore)
        .accessibilityLabel(isOpen ? "" : label)
        .accessibilityAddTraits(isOpen ? [] : .isButton)
        .accessibilityAction { if !isOpen { open() } }
        .onChange(of: isOpen) { _, open in focused = open && DebugLaunch.motion == nil }
    }

    private func open() {
        withAnimation(reduceMotion ? Motion.calm : Motion.spring) { isOpen = true }
    }

    private func close() {
        text = ""
        withAnimation(reduceMotion ? Motion.calm : Motion.spring) { isOpen = false }
    }
}
