import Foundation

/// What Dr. Dabber publishes about Switch 2 firmware: a small file naming the
/// newest version, and a page of patch notes. Only read here. Rigs never
/// downloads or installs firmware; the official app does that.
public enum FirmwareUpdate {
    /// The file the official app checks.
    public static let manifestURL = URL(string: "https://drdabber.app/ota/switch2/production-v2.1.0.json")!
    /// The page the official app links to as "Patch Notes".
    public static let notesURL = URL(string: "https://drdabber.helpscoutdocs.com/article/141-dr-dabber-app-patch-notes")!

    /// The version named in the manifest, or nil if it names none.
    public static func latest(inManifest data: Data) -> String? {
        struct Manifest: Decodable { let version: String }
        guard let v = try? JSONDecoder().decode(Manifest.self, from: data).version, v.hasPrefix("SW2-"),
              Switch2.Firmware.isVersion(v) else { return nil }
        return v
    }

    /// Versions end in a date written yymmdd, so the larger one is newer.
    public static func isNewer(_ a: String, than b: String) -> Bool {
        guard Switch2.Firmware.isVersion(a), Switch2.Firmware.isVersion(b) else { return false }
        return a.suffix(6) > b.suffix(6)
    }

    // MARK: Patch notes

    public struct Notes: Codable, Equatable, Sendable, Identifiable {
        public enum Line: Codable, Equatable, Sendable {
            case heading(String), text(String), bullet(String)
        }
        public var version: String
        /// As the page writes it: `12/01/26`.
        public var date: String?
        public var lines: [Line]
        public var id: String { version }

        public init(version: String, date: String? = nil, lines: [Line]) {
            self.version = version
            self.date = date
            self.lines = lines
        }
    }

    /// Every Switch 2 version on the patch notes page, newest first. The page
    /// has no structure but rules between releases, so this reads plain
    /// paragraphs, bold lines and bullets, and skips what it can't place.
    public static func notes(inPage html: String) -> [Notes] {
        var body = html[...]
        if let start = body.range(of: "id=\"fullArticle\"") { body = body[start.upperBound...] }
        if let end = body.range(of: "</article>") { body = body[..<end.lowerBound] }
        let found = body.split(separator: /<hr\b[^>]*>/).compactMap { release(String($0)) }
        return found.sorted { isNewer($0.version, than: $1.version) }
    }

    private static func release(_ html: String) -> Notes? {
        guard let version = html.firstMatch(of: /SW2-[0-9]{6}/).map({ String($0.output) }) else { return nil }
        var date: String?
        var lines: [Notes.Line] = []
        for m in html.matches(of: /<(p|li|h[1-6])\b[^>]*>(.*?)<\/\1>/.dotMatchesNewlines()) {
            let tag = m.output.1, inner = String(m.output.2)
            let text = plain(inner)
            guard !text.isEmpty else { continue }
            if text.contains(/^(App Version|Firmware Version|SW2 Firmware|Switch ?(²|2|GO) Firmware)/.ignoresCase()) { continue }
            if let d = text.firstMatch(of: /^Live Date:?\s*(.+)$/.ignoresCase()) { date = String(d.output.1); continue }
            if tag == "h1" || text == "App Updates" { continue }
            // The same sentence under every release.
            if text.hasPrefix("Please ensure your smartphone") { continue }
            if tag == "li" {
                lines.append(.bullet(text))
            } else if tag.hasPrefix("h") || inner.wholeMatch(of: /\s*<(b|strong)>((?!<\/?(b|strong)>).)*<\/(b|strong)>\s*/.dotMatchesNewlines()) != nil {
                lines.append(.heading(text.hasSuffix(":") ? String(text.dropLast()) : text))
            } else {
                lines.append(.text(text))
            }
        }
        return lines.isEmpty ? nil : Notes(version: version, date: date, lines: lines)
    }

    /// Tags out, entities in, runs of spaces to one.
    static func plain(_ html: String) -> String {
        var s = html.replacing(/<br\b[^>]*>/, with: " ").replacing(/<[^>]*>/, with: "")
        s = s.replacing(/&#(x?)([0-9a-fA-F]{1,6});/) { m in
            UInt32(m.output.2, radix: m.output.1.isEmpty ? 10 : 16).flatMap(Unicode.Scalar.init).map { String(Character($0)) } ?? ""
        }
        // `&amp;` last, so "&amp;lt;" stays the text it stands for.
        for (name, char) in [("nbsp", " "), ("quot", "\""), ("apos", "'"), ("rsquo", "’"), ("lsquo", "‘"), ("rdquo", "”"), ("ldquo", "“"),
                             ("ndash", "–"), ("mdash", ":"), ("hellip", "…"), ("deg", "°"), ("sup2", "²"), ("lt", "<"), ("gt", ">"), ("amp", "&")] {
            s = s.replacing("&\(name);", with: char)
        }
        return s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    // MARK: What is new

    /// What the phone knows, kept between launches.
    public struct Record: Codable, Equatable, Sendable {
        /// The newest version Dr. Dabber has published, as of `checkedAt`.
        public var latest: String?
        public var notes: [Notes] = []
        public var checkedAt: Date?
        /// The version the rig is taken to have. Read from the rig when it
        /// says; otherwise what was newest at the first check, or what the
        /// owner last said they installed.
        public var installed: String?
        /// An update whose notice was closed.
        public var dismissed: String?

        public init() {}

        /// A published version newer than what the rig has.
        public var update: String? {
            guard let latest, let installed, isNewer(latest, than: installed) else { return nil }
            return latest
        }

        /// The update to announce, unless its notice was closed.
        public var announced: String? { update == dismissed ? nil : update }

        /// The notes worth showing: everything since the rig's version, or the newest there are.
        public var relevantNotes: [Notes] {
            let missed = installed.map { i in notes.filter { isNewer($0.version, than: i) } } ?? []
            return missed.isEmpty ? Array(notes.prefix(1)) : missed
        }

        /// True if the newest version has notes of its own.
        public var latestHasNotes: Bool { notes.contains { $0.version == latest } }

        public mutating func rigReported(_ version: String) {
            if Switch2.Firmware.isVersion(version) { installed = version }
        }

        public mutating func checked(latest new: String, notes page: [Notes]?, at now: Date) {
            latest = new
            if let page, !page.isEmpty { notes = Array(page.prefix(6)) }
            checkedAt = now
            // Nothing to compare with yet: from here on, anything newer is news.
            if installed == nil { installed = new }
        }

        /// The owner says they have the newest one. Only needed for a rig that doesn't report its version.
        public mutating func markInstalled() { if let latest { installed = latest } }

        public mutating func dismiss() { dismissed = update }

        /// Once a day is plenty.
        public func isDue(at now: Date) -> Bool {
            guard let checkedAt else { return true }
            return now.timeIntervalSince(checkedAt) >= 20 * 3600 || checkedAt > now
        }
    }
}
