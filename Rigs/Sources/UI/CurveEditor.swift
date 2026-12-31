import RigKit
import SwiftUI

/// Shapes a Custom curve: a graph whose points can be dragged, and exact
/// controls for the one that is selected. A point stops where the rig could
/// no longer follow, so what is drawn is what the rig can do.
struct CurveEditor: View {
    @Binding var points: [Switch2.CurvePoint]
    @Binding var selected: Int
    @AppStorage(Prefs.units) private var units: Units = .f
    /// The graph's scale stands still while a point is dragged.
    @State private var heldScale: ClosedRange<Double>?
    /// Goes back to false by itself, also when the system cancels the drag.
    @GestureState private var dragging = false
    @ScaledMetric(relativeTo: .caption) private var labelHeight = 18.0

    private typealias Curve = Switch2.Curve
    private static let space = "curve"

    private var scale: ClosedRange<Double> {
        if let heldScale { return heldScale }
        let temps = points.map(\.fahrenheit)
        let low = max(250, ((temps.min() ?? 450) - 40) / 50 * 50), high = min(650, ((temps.max() ?? 550) + 89) / 50 * 50)
        return Double(low)...Double(max(high, low + 100))
    }

    var body: some View {
        let i = min(selected, points.count - 1)
        VStack(alignment: .leading, spacing: 0) {
            graph
            HStack(spacing: 8) {
                action("Add point", "plus", enabled: Curve.adding(to: points) != nil) {
                    if let new = Curve.adding(to: points) { points = new.points; selected = new.index }
                }
                action("Remove", "minus", enabled: i > 0 && points.count > Curve.pointCount.lowerBound) {
                    points = Curve.removing(i, from: points)
                    selected = min(i, points.count - 1)
                }
            }
            .padding(.top, 10)
            if points.indices.contains(i) {
                let times = Curve.times(for: i, in: points), temps = Curve.temperatures(for: i, in: points)
                Surface {
                    Row(title: "Point \(i + 1) of \(points.count)", detail: i == 0 ? "When the chamber is ready" : i == points.count - 1 ? "Ends the session" : "Seconds into the session") {
                        if i == 0 {
                            Text("Start").font(.rig(16)).foregroundStyle(Theme.ink2)
                        } else {
                            SquareStepper(value: points[i].seconds, range: times, label: "Point \(i + 1) time", format: { "\($0) s" }) {
                                points = Curve.moving(i, seconds: $0, in: points)
                            }
                        }
                    }
                    Row(title: "Temperature", detail: "\(tempText(temps.lowerBound, units)) to \(tempText(temps.upperBound, units))° from here", last: true) {
                        SquareStepper(value: points[i].fahrenheit, range: temps, step: 5, label: "Point \(i + 1) temperature", format: { "\(tempText($0, units))°" }) {
                            points = Curve.moving(i, fahrenheit: $0, in: points)
                        }
                    }
                }
                .padding(.top, 10)
            }
        }
        .sensoryFeedback(.selection, trigger: selected)
    }

    private var graph: some View {
        let scale = scale
        return GeometryReader { geo in
            let area = CGRect(x: 26, y: 26, width: geo.size.width - 52, height: geo.size.height - 34 - labelHeight - 14)
            let at = points.map { place($0, in: area, scale) }
            ZStack(alignment: .topLeading) {
                ForEach([0, 30, 60, 90], id: \.self) { s in
                    let x = area.minX + area.width * CGFloat(s) / 90
                    Rectangle().fill(Theme.line).frame(width: 1, height: area.height).position(x: x, y: area.midY)
                    Text(s == 0 ? "Start" : "\(s) s").font(.rig(12)).monospacedDigit().foregroundStyle(Theme.ink3).fixedSize()
                        .position(x: x, y: geo.size.height - labelHeight / 2 - 4)
                }
                line(at).stroke(Theme.accent.opacity(0.25), style: StrokeStyle(lineWidth: 8, lineCap: .round, lineJoin: .round))
                line(at).stroke(Theme.accent, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                ForEach(Array(points.enumerated()), id: \.offset) { i, p in
                    let on = i == selected
                    Circle()
                        .fill(on ? Theme.ink : Theme.surface)
                        .overlay(Circle().strokeBorder(on ? Theme.ink : Theme.accent, lineWidth: 2))
                        .frame(width: on ? 18 : 14, height: on ? 18 : 14)
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                        .position(at[i])
                        .gesture(drag(i, in: area))
                        .zIndex(on ? 1 : 0)
                    if on {
                        Text("\(tempText(p.fahrenheit, units))°").font(.rig(14, .medium)).monospacedDigit().foregroundStyle(Theme.ink).fixedSize()
                            .position(x: at[i].x, y: at[i].y - 20)
                            .allowsHitTesting(false)
                    }
                }
            }
            .coordinateSpace(.named(Self.space))
        }
        .onChange(of: dragging) { _, on in if !on { heldScale = nil } }
        .frame(height: 210)
        .background(Theme.surface)
        .overlay(Rectangle().strokeBorder(Theme.line, lineWidth: 1))
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Curve, point \(selected + 1) selected")
        .accessibilityValue(points.enumerated().map { "Point \($0.offset + 1), \($0.element.seconds) seconds, \(tempText($0.element.fahrenheit, units)) degrees" }.joined(separator: ". "))
        .accessibilityHint("Swipe up or down to select a point, then use the controls below")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: selected = min(points.count - 1, selected + 1)
            case .decrement: selected = max(0, selected - 1)
            @unknown default: break
            }
        }
    }

    private func drag(_ i: Int, in area: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
            .updating($dragging) { _, on, _ in on = true }
            .onChanged { g in
                if heldScale == nil { heldScale = scale; selected = i }
                // A tap selects. It only moves once the finger clearly does.
                guard abs(g.translation.width) + abs(g.translation.height) > 6 else { return }
                let s = scale
                let seconds = Int(((g.location.x - area.minX) / area.width * 90).rounded())
                let f = s.lowerBound + Double((area.maxY - g.location.y) / area.height) * (s.upperBound - s.lowerBound)
                points = Curve.moving(i, seconds: seconds, fahrenheit: Int(f.rounded()), in: points)
            }
    }

    private func place(_ p: Switch2.CurvePoint, in area: CGRect, _ s: ClosedRange<Double>) -> CGPoint {
        CGPoint(x: area.minX + area.width * CGFloat(p.seconds) / 90,
                y: area.maxY - area.height * CGFloat((Double(p.fahrenheit) - s.lowerBound) / (s.upperBound - s.lowerBound)))
    }

    private func line(_ at: [CGPoint]) -> Path {
        Path { path in
            guard let first = at.first else { return }
            path.move(to: first)
            for p in at.dropFirst() { path.addLine(to: p) }
        }
    }

    private func action(_ title: String, _ icon: String, enabled: Bool, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            HStack(spacing: 8) {
                Image(systemName: icon).font(.system(size: 14, weight: .medium))
                Text(title).font(.rig(15))
            }
            .frame(maxWidth: .infinity).frame(minHeight: 44)
            .background(Theme.surface)
            .overlay(Rectangle().strokeBorder(Theme.controlBorder, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.35)
    }
}
