import Foundation

extension Switch2 {
    /// The rules for a Custom curve, read from the official app's editor.
    ///
    /// `seconds` counts from the moment the chamber reaches the first point.
    /// That point sits at 0, and the last one ends the session: with Custom
    /// selected the curve replaces the preset's own temperature and time.
    public enum Curve {
        public static let pointCount = 2...Limits.curvePoints
        public static let lastSecond = 90
        /// The official editor allows 5. Ten keeps the curve within what the
        /// preset's own session time can say.
        public static let shortest = 10
        /// How fast the chamber can follow, in °F a second.
        public static let maxRise = 10
        public static let maxFall = 3
        static let grid = 5

        public static func sorted(_ points: [CurvePoint]) -> [CurvePoint] {
            points.filter { !$0.isEmpty }.sorted { $0.seconds < $1.seconds }
        }

        /// Why these points can't be written, or nil if they can.
        public static func problem(_ points: [CurvePoint]) -> String? {
            let p = sorted(points)
            if p.count < pointCount.lowerBound { return "a Custom curve needs at least two points." }
            if p.count > pointCount.upperBound { return "a Custom curve can have six points at most." }
            if p[0].seconds != 0 { return "a Custom curve has to start at 0 seconds." }
            if p.contains(where: { !Limits.fahrenheit.contains($0.fahrenheit) }) { return "a curve point is outside 250 to 650 °F." }
            if p[p.count - 1].seconds > lastSecond { return "a Custom curve can last 90 seconds at most." }
            if zip(p, p.dropFirst()).contains(where: { $0.seconds == $1.seconds }) { return "two curve points are at the same second." }
            return nil
        }

        /// Same points, give or take a degree of rounding on the rig.
        public static func same(_ a: [CurvePoint], _ b: [CurvePoint]) -> Bool {
            let a = sorted(a), b = sorted(b)
            return a.count == b.count && zip(a, b).allSatisfy { $0.seconds == $1.seconds && abs($0.fahrenheit - $1.fahrenheit) <= 1 }
        }

        /// A flat line to start shaping from.
        public static func flat(at fahrenheit: Int, seconds: Int) -> [CurvePoint] {
            let end = min(lastSecond, max(shortest, seconds))
            return [0, end / 2, end].map { CurvePoint(seconds: $0, fahrenheit: fahrenheit) }
        }

        // MARK: Editing. Points are in order; the first stays at 0.

        /// Where point `i` can sit between its neighbors.
        public static func times(for i: Int, in p: [CurvePoint]) -> ClosedRange<Int> {
            guard i > 0, p.indices.contains(i) else { return 0...0 }
            let isLast = i == p.count - 1
            let low = max(p[i - 1].seconds + 1, isLast ? shortest : 0)
            let high = isLast ? lastSecond : p[i + 1].seconds - 1
            return low <= high ? low...high : p[i].seconds...p[i].seconds
        }

        /// What point `i` can be set to and still be reached from the point
        /// before it, and still reach the one after.
        public static func temperatures(for i: Int, in p: [CurvePoint]) -> ClosedRange<Int> {
            guard p.indices.contains(i) else { return Limits.fahrenheit }
            var low = Limits.fahrenheit.lowerBound, high = Limits.fahrenheit.upperBound
            if i > 0 {
                let d = p[i].seconds - p[i - 1].seconds
                low = max(low, p[i - 1].fahrenheit - maxFall * d)
                high = min(high, p[i - 1].fahrenheit + maxRise * d)
            }
            if i < p.count - 1 {
                let d = p[i + 1].seconds - p[i].seconds
                low = max(low, p[i + 1].fahrenheit - maxRise * d)
                high = min(high, p[i + 1].fahrenheit + maxFall * d)
            }
            if low <= high { return low...high }
            let middle = min(Limits.fahrenheit.upperBound, max(Limits.fahrenheit.lowerBound, (low + high) / 2))
            return middle...middle
        }

        /// Moves point `i`, as far as its neighbors allow.
        public static func moving(_ i: Int, seconds: Int? = nil, fahrenheit: Int? = nil, in points: [CurvePoint]) -> [CurvePoint] {
            var p = points
            guard p.indices.contains(i) else { return p }
            if let seconds { p[i].seconds = clamp(seconds, times(for: i, in: p)) }
            let wanted = fahrenheit.map { Int((Double($0) / Double(grid)).rounded()) * grid } ?? p[i].fahrenheit
            p[i] = CurvePoint(seconds: p[i].seconds, fahrenheit: clamp(wanted, temperatures(for: i, in: p)))
            return p
        }

        /// Raises or lowers the whole curve so that it starts at `fahrenheit`,
        /// as far as every point stays within the rig's limits.
        public static func starting(at fahrenheit: Int, _ points: [CurvePoint]) -> [CurvePoint] {
            guard let first = points.first else { return points }
            let temps = points.map(\.fahrenheit)
            let low = min(0, Limits.fahrenheit.lowerBound - temps.min()!), high = max(0, Limits.fahrenheit.upperBound - temps.max()!)
            let by = clamp(fahrenheit - first.fahrenheit, low...high)
            return points.map { CurvePoint(seconds: $0.seconds, fahrenheit: $0.fahrenheit + by) }
        }

        /// Adds a point after the last one, or in the widest gap once the
        /// curve is as long as it can be. Nil when there is no room.
        public static func adding(to points: [CurvePoint]) -> (points: [CurvePoint], index: Int)? {
            guard points.count < pointCount.upperBound, let last = points.last else { return nil }
            var p = points
            if last.seconds < lastSecond {
                p.append(CurvePoint(seconds: min(lastSecond, last.seconds + 10), fahrenheit: last.fahrenheit))
                return (p, p.count - 1)
            }
            guard let i = p.indices.dropFirst().max(by: { p[$0].seconds - p[$0 - 1].seconds < p[$1].seconds - p[$1 - 1].seconds }),
                  p[i].seconds - p[i - 1].seconds > 1 else { return nil }
            let new = CurvePoint(seconds: (p[i].seconds + p[i - 1].seconds) / 2, fahrenheit: (p[i].fahrenheit + p[i - 1].fahrenheit) / 2)
            p.insert(new, at: i)
            return (moving(i, in: p), i)
        }

        /// Takes a point out and pulls the later ones to where they can be
        /// reached. The first point can't go, and two always stay.
        public static func removing(_ i: Int, from points: [CurvePoint]) -> [CurvePoint] {
            guard i > 0, points.indices.contains(i), points.count > pointCount.lowerBound else { return points }
            var p = points
            p.remove(at: i)
            if p[p.count - 1].seconds < shortest { p[p.count - 1].seconds = shortest }
            for k in 1..<p.count {
                let d = p[k].seconds - p[k - 1].seconds
                let reach = (p[k - 1].fahrenheit - maxFall * d)...(p[k - 1].fahrenheit + maxRise * d)
                p[k] = CurvePoint(seconds: p[k].seconds, fahrenheit: clamp(p[k].fahrenheit, reach))
            }
            return p
        }

        private static func clamp(_ v: Int, _ r: ClosedRange<Int>) -> Int { min(r.upperBound, max(r.lowerBound, v)) }
    }
}

extension Switch2.Preset {
    /// With Custom selected the rig goes by the curve and ignores the
    /// preset's own temperature and session time. This is the preset with
    /// both read off the curve, so every screen shows what will happen.
    public var followingCurve: Switch2.Preset {
        let points = Switch2.Curve.sorted(curvePoints)
        guard profile == .custom, points.count > 1, let first = points.first, let last = points.last else { return self }
        var p = self
        p.fahrenheit = first.fahrenheit
        p.celsius = first.celsius
        p.holdSeconds = last.seconds
        return p
    }
}

extension Switch2.State {
    /// Every preset with what its curve says about it.
    public var followingCurves: Switch2.State {
        var s = self
        s.presets = presets.map(\.followingCurve)
        return s
    }
}
