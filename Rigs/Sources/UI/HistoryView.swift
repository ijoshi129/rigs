import RigKit
import SwiftUI

/// Sessions logged on this phone, plus the counters the rig keeps itself,
/// so the screen has something true to say before the first logged session.
struct HistoryView: View, Equatable {
    @Environment(AppModel.self) private var model
    // Not the rig: reading it here would redo the whole list on every status, several times a second.
    @Environment(Navigator.self) private var nav
    @Environment(\.dynamicTypeSize) private var typeSize
    @AppStorage(Prefs.units) private var units: Units = .f
    @State private var confirmClear = false

    /// It takes nothing from its parent, which is rebuilt on every status.
    /// Used with `.equatable()`, so only its own data redraws it.
    nonisolated static func == (_: HistoryView, _: HistoryView) -> Bool { true }

    var body: some View {
        let entries = DebugLaunch.sampleEntries ?? model.log.entries
        let cal = Calendar.current
        let today = entries.filter { cal.isDateInToday($0.start) }
        let targets = entries.compactMap(\.targetF).sorted()
        let usual = targets.isEmpty ? nil : targets[targets.count / 2]
        let days = (0..<7).map { cal.date(byAdding: .day, value: $0 - 6, to: .now)! }
        let counts = days.map { d in entries.filter { cal.isDate($0.start, inSameDayAs: d) }.count }
        let groups = Dictionary(grouping: entries) { cal.startOfDay(for: $0.start) }.sorted { $0.key > $1.key }

        Screen {
            ScreenHeader(title: "History", subtitle: "Kept on this phone only")

            if entries.isEmpty {
                empty
            } else {
                Tiles([("\(today.count)", "today"), ("\(counts.reduce(0, +))", "last 7 days"), (usual.map { "\(tempText($0, units))°" } ?? "--", "usual")])
                week(days: days, counts: counts)
            }

            if entries.isEmpty { LifetimeCounters() }

            if !entries.isEmpty {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(groups, id: \.key) { day, items in
                        SectionLabel(cal.isDateInToday(day) ? "Today" : cal.isDateInYesterday(day) ? "Yesterday" : day.formatted(.dateTime.weekday(.wide).month(.abbreviated).day()))
                        Surface {
                            ForEach(Array(items.enumerated()), id: \.element.id) { i, e in
                                entryRow(e, last: i == items.count - 1)
                            }
                        }
                    }
                }
                Button { confirmClear = true } label: {
                    Text("Clear history").font(.rig(15)).foregroundStyle(Theme.ink2).underline()
                        .frame(minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.pressable)
                .padding(.top, 14).padding(.horizontal, 4)
                LifetimeCounters()
            }
        }
        .confirmationDialog("Clear the whole history on this phone?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear history", role: .destructive) { model.log.clear() }
        } message: {
            Text("The rig's own counters stay as they are.")
        }
    }

    // MARK: Pieces

    private var empty: some View {
        VStack(alignment: .leading, spacing: 0) {
            Image(systemName: "flame").font(.system(size: 26, weight: .light)).foregroundStyle(Theme.accent)
                .accessibilityHidden(true)
            Text("No sessions logged yet").font(.rig(22, .light)).tracking(-0.3).padding(.top, 16)
            Text("Run a heat from the Session tab and it shows up here with its temperature trace, peak and length.")
                .font(.rig(15)).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true).padding(.top, 6)
            SmallButton(title: "Go to Session") { nav.tab = .session }.padding(.top, 18)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
        .background(Theme.surface)
        .overlay(alignment: .leading) { Theme.accent.frame(width: 2) }
        .overlay(Rectangle().strokeBorder(Theme.line, lineWidth: 1))
    }

    private func week(days: [Date], counts: [Int]) -> some View {
        let maxCount = max(1, counts.max() ?? 1)
        return HStack(alignment: .bottom, spacing: 8) {
            ForEach(Array(counts.enumerated()), id: \.offset) { i, c in
                VStack(spacing: 6) {
                    Text(c > 0 ? "\(c)" : " ").font(.geist(13)).monospacedDigit().foregroundStyle(i == 6 ? Theme.ink : Theme.ink2)
                    Rectangle()
                        .fill(c == 0 ? Theme.faint.opacity(0.6) : i == 6 ? Theme.accent : Theme.ink2)
                        .frame(height: c == 0 ? 2 : max(8, CGFloat(c) / CGFloat(maxCount) * 64))
                    Text(days[i].formatted(.dateTime.weekday(.narrow))).font(.geist(12, i == 6 ? .medium : .regular))
                        .foregroundStyle(i == 6 ? Theme.ink : Theme.ink2)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .frame(height: 112, alignment: .bottom)
        .padding(.horizontal, 14).padding(.vertical, 14)
        .background(Theme.surface)
        .overlay(Rectangle().strokeBorder(Theme.line, lineWidth: 1))
        .padding(.top, 8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Sessions per day, last 7 days")
        .accessibilityValue(zip(days, counts).map { "\($0.formatted(.dateTime.weekday(.wide))) \($1)" }.joined(separator: ", "))
    }

    private func entryRow(_ e: SessionEntry, last: Bool) -> some View {
        // Only what is certain gets a label. A session that simply ran is left unmarked.
        let how: (text: String, color: Color)? = switch e.ending {
        case .stopped: ("Stopped", Theme.ink2)
        case .early: ("Ended early", Theme.ink2)
        case .linkLost: ("Link lost", Theme.warning)
        case .completed, nil: nil
        }
        let facts = [
            e.duration.map { clockText(Int($0.rounded())) },
            e.holdSeconds.map { "\($0) s session" + (e.extended ? ", extended" : "") },
            e.shiftF != nil ? "adjusted on the rig" : nil,
            e.peakF > 0 ? "peak \(tempText(e.peakF, units))°" : nil,
            // One or the other: both make the row three lines long.
            finish(e) ?? e.heatUpSeconds.map { "\($0) s to heat" },
            e.joinedLate ? "joined part way" : nil,
        ].compactMap { $0 }.joined(separator: " · ")
        let time = e.start.formatted(date: .omitted, time: .shortened)
        return HStack(spacing: 12) {
            Theme.heat(Double(e.targetF ?? 100)).frame(width: 3).frame(minHeight: 34)
            Text(e.targetF.map { "\(tempText($0, units))°" } ?? "--").font(.geist(26, .light)).monospacedDigit().frame(minWidth: 62, alignment: .leading)
            VStack(alignment: .leading, spacing: 4) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { title(e); if let how { tag(how.text, how.color) } }
                    VStack(alignment: .leading, spacing: 4) { title(e); if let how { tag(how.text, how.color) } }
                }
                if !facts.isEmpty {
                    Text(facts).font(.rig(13)).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 6) {
                if e.trace.count > 1, !typeSize.isAccessibilitySize { TraceSparkline(entry: e) }
                Text(time).font(.rig(13)).foregroundStyle(Theme.ink2).monospacedDigit().lineLimit(1).fixedSize()
            }
        }
        .padding(.vertical, 12)
        .overlay(alignment: .bottom) { if !last { Theme.line.frame(height: 1) } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(time), \(tempText(e.targetF, units)) degrees, \(e.profile ?? "session")")
        .accessibilityValue([how?.text, facts].compactMap { $0 }.joined(separator: ", "))
    }

    /// Where a profile ended up, for the ones that move away from their start.
    private func finish(_ e: SessionEntry) -> String? {
        guard let p = e.profile, p != "Steady", e.ending == .completed, let last = e.timedTrace.last else { return nil }
        return "ended at \(tempText(last.f, units))°"
    }

    private func title(_ e: SessionEntry) -> some View {
        Text(e.profile ?? "Session").font(.rig(16)).lineLimit(1).fixedSize()
    }

    private func tag(_ text: String, _ color: Color) -> some View {
        Text(text).font(.rig(12, .medium)).foregroundStyle(color).lineLimit(1).fixedSize()
            .padding(.horizontal, 6).padding(.vertical, 2)
            .overlay(Rectangle().strokeBorder(color.opacity(0.5), lineWidth: 1))
    }
}

/// Counters read from the rig. They cover every session, not just the ones run from this phone.
/// A view of its own, so a new status redraws this and not the list above it.
private struct LifetimeCounters: View {
    @Environment(Switch2Controller.self) private var rig
    @AppStorage(Prefs.units) private var units: Units = .f

    var body: some View {
        let a = Self.analytics(rig)
        let favorite = [a.favoriteHeatingProfile?.name, a.favoriteHoldTime.map { "\($0) s session" }].compactMap { $0 }.joined(separator: " · ")
        let items: [(String, String)] = [
            a.totalHeatingCycles.map { ($0.formatted(), "heats, all time") },
            a.mostCyclesInADay.map { ("\($0)", "most in a day") },
            a.favoriteTempF.map { ("\(tempText($0, units))°", "favorite") },
            a.totalChargeCycles.map { ($0.formatted(), "charges") },
        ].compactMap { $0 }
        if !items.isEmpty {
            SectionLabel("On the rig")
            VStack(spacing: 8) {
                Tiles(Array(items.prefix(2)))
                if items.count > 2 { Tiles(Array(items.dropFirst(2))) }
            }
            if !favorite.isEmpty {
                Surface {
                    Row(title: "Favorite profile", last: true, stacks: false) {
                        Text(favorite).font(.rig(15)).foregroundStyle(Theme.ink2)
                    }
                    .accessibilityElement(children: .combine)
                }
                .padding(.top, 8)
            }
            Footnote("Counted by the rig itself, across every phone and its own buttons.")
        }
    }

    private static func analytics(_ rig: Switch2Controller) -> Switch2.Analytics {
        var a = rig.state.analytics
        #if DEBUG
        // The simulated rig's lifetime packet doesn't parse, so `-history` fills these in for screenshots.
        if DebugLaunch.history != nil, a.totalHeatingCycles == nil {
            a.totalHeatingCycles = 1284; a.mostCyclesInADay = 9; a.favoriteTempF = 500
            a.totalChargeCycles = 48; a.favoriteHeatingProfile = .descent; a.favoriteHoldTime = 30
        }
        #endif
        return a
    }
}

private struct Tiles: View {
    let items: [(String, String)]
    init(_ items: [(String, String)]) { self.items = items }
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            ForEach(items, id: \.1) { n, label in
                VStack(alignment: .leading, spacing: 2) {
                    Text(n).font(.geist(40, .light)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
                    Text(label).font(.rig(13)).foregroundStyle(Theme.ink2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(Theme.surface)
                .overlay(Rectangle().strokeBorder(Theme.line, lineWidth: 1))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(label): \(n)")
            }
        }
    }
}
