#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif
import CineviaProtocol

/// Suggestions for a title's identity from what is available without network: file name
/// (also short names like `akte-x-s01e01-e04`), inventory list (`existing.csv`) and disc hints
/// (bdmt title, volume label, runtimes). Every item becomes an `Evidence`; the trust follows
/// from the evidence (`trust(_:)`). Nothing is ever confirmed here, only via `PUT /titles/{id}/identity`
/// (docs/analyse.md section 11, docs/server.md, section on matching).
enum Match {
    /// From this trust on an identity is `suggestion`, below it `open`.
    static let thresholdSuggestion = 0.5

    // MARK: File name

    struct NamePattern: Sendable, Equatable {
        var title: String
        var year: Int?
        var season: Int?
        /// First and last episode ("S01E01-E04" -> 1...4, "S03E05" -> 5...5).
        var episodes: ClosedRange<Int>?
        /// The name was a short name (lowercase, with hyphens); the title is guessed from it.
        var shortName: Bool = false
        /// The episode part as it appeared in the name ("S01E01-E04").
        var episodesText: String?
        /// From tags as Plex/Jellyfin write them: `{tmdb-38541}`, `[tmdbid-38541]`, `{imdb-tt1234567}`.
        var tmdbId: Int? = nil
        var imdbId: String? = nil
    }

    /// Strip the file extension (only known ones, so that "Mr. Nobody" stays intact).
    static func stem(_ name: String) -> String {
        guard let p = name.lastIndex(of: "."), p != name.startIndex else { return name }
        let e = name[name.index(after: p)...].lowercased()
        return ["mkv", "mk3d", "webm", "iso", "img", "udf", "mp4", "m4v", "mov", "m2ts", "mts", "ts"].contains(e) ? String(name[..<p]) : name
    }

    /// Splits a file name without extension (or a title from the inventory list).
    static func pattern(_ input: String) -> NamePattern {
        var s = input.withoutBorder(" ")
        let short = !s.isEmpty && !s.contains(" ") && s == s.lowercased() && (s.contains("-") || s.contains("_"))
        if short || (!s.contains(" ") && s.filter({ $0 == "." }).count >= 2) || (!s.contains(" ") && s.contains("_")) {
            s = String(s.map { $0 == "-" || $0 == "_" || $0 == "." ? " " : $0 })
        }
        var w = s.split(separator: " ").map(String.init)
        var tmdbId: Int?, imdbId: String?
        w.removeAll { word in
            guard let a = word.first, let z = word.last, (a == "{" && z == "}") || (a == "[" && z == "]"), word.count > 2 else { return false }
            let inner = word.dropFirst().dropLast().lowercased()
            for p in ["tmdb-", "tmdbid-", "tmdbid=", "tmdb="] where inner.hasPrefix(p) {
                if let n = Int(inner.dropFirst(p.count)) { tmdbId = n; return true }
            }
            for p in ["imdb-", "imdbid-", "imdbid=", "imdb="] where inner.hasPrefix(p) && inner.dropFirst(p.count).hasPrefix("tt") {
                imdbId = String(inner.dropFirst(p.count)); return true
            }
            return false
        }
        var year: Int?
        // "(2001) - disc1", "(2002) - Kinofassung": the year before an addition; the addition is dropped   // language-check: german-data
        if let i = w.indices.last(where: { n in n + 1 < w.count && w[n + 1] == "-" && bracketYear(w[n]) != nil }) {
            w = Array(w[...i])
        } else if let i = w.indices.last(where: { bracketYear(w[$0]) != nil }), i > 0, i + 1 < w.count,
                  !w[(i + 1)...].contains(where: { episode($0) != nil || onlySeason($0) != nil }) {
            // "(2020) SDR", "(1982) Final Cut": the same addition without a hyphen (server session 57; on the Pi a
            // title was named "Sol Levante (2020) SDR" without a year). If an episode word follows ("Show (2004) S01E01"), it stays.
            w = Array(w[...i])
        }
        // "(2021)" or "[2021]" at the end
        if let l = w.last, l.count == 6, let a = l.first, let z = l.last, (a == "(" && z == ")") || (a == "[" && z == "]"),
           let j = Int(l.dropFirst().dropLast()), (1870...2100).contains(j) {
            year = j
            w.removeLast()
        }
        var season: Int?, episodes: ClosedRange<Int>?, episodesText: String?
        if let i = w.firstIndex(where: { episode($0) != nil }), i > 0, let f = episode(w[i]) {
            (season, episodes, episodesText) = (f.0, f.1, w[i].uppercased())
            // an episode range across two words: "S01E01 - E04"
            if i + 2 < w.count, w[i + 1] == "-", let to = end(w[i + 2]), to >= f.1.lowerBound {
                episodes = f.1.lowerBound...to
                episodesText = w[i].uppercased() + "-" + w[i + 2].uppercased()
            } else if short, i + 1 < w.count, w[i + 1].lowercased().hasPrefix("e"), let to = end(w[i + 1]), to >= f.1.lowerBound {
                // Short name: "s01e01-e04" becomes "s01e01 e04" after splitting
                episodes = f.1.lowerBound...to
                episodesText = w[i].uppercased() + "-" + w[i + 1].uppercased()
            }
            w = Array(w[..<i])
        } else if let l = w.last, w.count > 1, let st = onlySeason(l) {
            season = st
            episodesText = l.uppercased()
            w.removeLast()
        }
        while let l = w.last, ["-", "–", "·"].contains(l) { w.removeLast() }
        var title = w.joined(separator: " ")
        if short { title = w.map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ") }
        if title.isEmpty { title = input }
        return NamePattern(title: title, year: year, season: season, episodes: episodes, shortName: short, episodesText: episodesText,
                            tmdbId: tmdbId, imdbId: imdbId)
    }

    static func bracketYear(_ l: String) -> Int? {
        guard l.count == 6, let a = l.first, let z = l.last, (a == "(" && z == ")") || (a == "[" && z == "]"),
              let j = Int(l.dropFirst().dropLast()), (1870...2100).contains(j) else { return nil }
        return j
    }

    /// "S01E01", "s01e01-e04", "S1E2-3", "1x02" -> (season, episodes).
    static func episode(_ word: String) -> (Int, ClosedRange<Int>)? {
        let z = Array(word.lowercased())
        func number(_ i: inout Int) -> Int? {
            var n = 0, k = 0
            while i < z.count, let d = z[i].wholeNumberValue, z[i].isASCII, k < 3 { n = n * 10 + d; i += 1; k += 1 }
            return k == 0 ? nil : n
        }
        var i = 0
        if z.first == "s" {
            i = 1
            guard let st = number(&i), i < z.count, z[i] == "e" else { return nil }
            i += 1
            guard let from = number(&i) else { return nil }
            var to = from
            if i < z.count, z[i] == "-" {
                i += 1
                if i < z.count, z[i] == "e" { i += 1 }
                guard let b = number(&i), b >= from else { return nil }
                to = b
            } else if i < z.count, z[i] == "e" {   // S01E01E02
                i += 1
                guard let b = number(&i), b >= from else { return nil }
                to = b
            }
            return i == z.count ? (st, from...to) : nil
        }
        guard let st = number(&i), i < z.count, z[i] == "x" else { return nil }
        i += 1
        guard let from = number(&i), i == z.count else { return nil }
        return (st, from...from)
    }

    private static func end(_ word: String) -> Int? {
        let w = word.lowercased()
        return Int(w.hasPrefix("e") ? String(w.dropFirst()) : w)
    }

    /// "S03" (whole season) -> 3.
    static func onlySeason(_ word: String) -> Int? {
        let w = word.lowercased()
        guard w.hasPrefix("s"), (2...3).contains(w.count), let n = Int(w.dropFirst()) else { return nil }
        return n
    }

    // MARK: Comparison

    /// Lowercase, umlauts spelled out, punctuation as spaces, single spaces.
    static func normal(_ s: String) -> String {
        var r = ""
        for c in s.lowercased() {
            switch c {
            case "ä": r += "ae"   // language-check: german-data
            case "ö": r += "oe"   // language-check: german-data
            case "ü": r += "ue"   // language-check: german-data
            case "ß": r += "ss"   // language-check: german-data
            case "é", "è", "ê": r += "e"
            case "á", "à", "â": r += "a"
            case "&": r += " und "   // language-check: german-data
            default: r.append(c.isLetter || c.isNumber ? c : " ")
            }
        }
        return r.split(separator: " ").joined(separator: " ")
    }

    /// Equal after `normal`, or one starts with the other as whole words
    /// ("Akte X" ~ "Akte X S01E01-E04", "Mad Max Fury Road" ~ "Mad Max: Fury Road").   // language-check: german-data
    static func similar(_ a: String, _ b: String) -> Bool {
        let x = normal(a), y = normal(b)
        guard !x.isEmpty, !y.isEmpty else { return false }
        if x == y || x.replacing(" ", with: "") == y.replacing(" ", with: "") { return true }
        return x.hasPrefix(y + " ") || y.hasPrefix(x + " ")
    }

    // MARK: Inventory list

    struct InventoryItem: Sendable, Equatable {
        var shortName: String
        var title: String
        var format: String?
        var sha256: String?
    }

    /// `existing.csv` (docs/analyse.md 11): semicolon, first line column names, required `short_name`
    /// and `title`, optionally `format` and `sha256`; other columns do not count.
    struct Inventory: Sendable {
        var items: [InventoryItem]
        private var afterShortName: [String: Int] = [:]
        private var afterTitle: [String: Int] = [:]

        init(_ e: [InventoryItem]) {
            items = e
            for (i, x) in e.enumerated() {
                afterShortName[x.shortName.lowercased()] = afterShortName[x.shortName.lowercased()] ?? i
                afterTitle[Match.normal(x.title)] = afterTitle[Match.normal(x.title)] ?? i
            }
        }

        static func readFile(text: String) throws -> Inventory {
            var lines = text.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.withoutBorder(" ").isEmpty }
            guard !lines.isEmpty else { return Inventory([]) }
            if lines[0].hasPrefix("\u{FEFF}") { lines[0].removeFirst() }
            let header = LegacyV1.inventoryHeader(fields(lines[0]).map { $0.lowercased() })
            guard let k = header.firstIndex(of: "short_name"), let t = header.firstIndex(of: "title") else {
                throw MatchError.existing("columns short_name and title are missing")
            }
            let f = header.firstIndex(of: "format"), h = header.firstIndex(of: "sha256")
            var r: [InventoryItem] = []
            for z in lines.dropFirst() {
                let x = fields(z)
                func field(_ i: Int?) -> String? { i.flatMap { $0 < x.count && !x[$0].isEmpty ? x[$0] : nil } }
                guard let short = field(k), let title = field(t) else { continue }
                r.append(InventoryItem(shortName: short, title: title, format: field(f), sha256: field(h)?.lowercased()))
            }
            return Inventory(r)
        }

        /// Fields of a line; quotes as in CSV ("a;b" stays one field, "" is a ").
        static func fields(_ z: String) -> [String] {
            var r: [String] = [], f = "", inQuote = false
            var it = Array(z)[...]
            while let c = it.popFirst() {
                if inQuote {
                    if c == "\"" { if it.first == "\"" { f.append("\""); it.removeFirst() } else { inQuote = false } } else { f.append(c) }
                } else if c == "\"" && f.isEmpty {
                    inQuote = true
                } else if c == ";" {
                    r.append(f.withoutBorder(" ")); f = ""
                } else {
                    f.append(c)
                }
            }
            r.append(f.withoutBorder(" "))
            return r
        }

        /// Entry for a file: short name = file stem or folder name (`archive/<short_name>/<short_name>.img`),
        /// otherwise the same title ("Akte X S01E01-E04.iso" ~ title "Akte X S01E01-E04").   // language-check: german-data
        func item(stem: String, folder: String?) -> (InventoryItem, over: String)? {
            if let i = afterShortName[stem.lowercased()] { return (items[i], "short_name") }
            if let o = folder, let i = afterShortName[o.lowercased()] { return (items[i], "folder") }
            if let i = afterTitle[Match.normal(stem)] { return (items[i], "title") }
            return nil
        }
    }

    // MARK: Suggestion

    struct Hints: Sendable {
        /// File name with extension.
        var name: String
        /// Folder the file is in (last component only), if not the source itself.
        var folder: String?
        var existing: Inventory?
        var disc: TechnicalReader.DiscHint?
        /// Runtime of the main variant in seconds.
        var duration: Double?
        /// From `<file>.sha256` next to it (backup), lowercase.
        var checksum: String?
    }

    struct Episode: Sendable, Equatable {
        var playlist: String
        var episode: Int
        var duration: Double
    }

    struct Suggestion: Sendable, Equatable {
        var kind: TitleKind
        var identity: Identity
        /// For series disc images: one episode per piece, in disc order. Empty: one title for the file.
        var episodes: [Episode] = []
        var trust: Double { Match.trust(identity) }
    }

    static func suggestion(_ h: Hints) -> Suggestion {
        let st = stem(h.name)
        let m = pattern(st)
        var evidence: [Evidence] = []
        var title = m.title, year = m.year
        var series: (name: String, season: Int, episodes: ClosedRange<Int>?, text: String?)? =
            m.season.map { (m.title, $0, m.episodes, m.episodesText) }
        var origin: Origin = .filename
        evidence.append(Evidence(field: .title, source: .filename, value: .text(m.title), matches: nil))
        if let j = m.year { evidence.append(Evidence(field: .year, source: .filename, value: .whole(j), matches: nil)) }
        if let t = m.tmdbId { evidence.append(Evidence(field: .note, source: .filename, value: .text("tmdb-\(t)"), matches: nil)) }
        if let t = m.imdbId { evidence.append(Evidence(field: .note, source: .filename, value: .text("imdb-\(t)"), matches: nil)) }

        // Inventory list
        if let (b, over) = h.existing?.item(stem: st, folder: h.folder) {
            let bm = pattern(b.title)
            title = bm.title
            if let j = bm.year { year = j }
            if let s = bm.season { series = (bm.title, s, bm.episodes, bm.episodesText) }
            origin = .existing
            evidence.append(Evidence(field: .title, source: .existing, value: .text(bm.title), comparisonSource: .filename,
                                comparisonValue: .text(over == "title" ? m.title : st), matches: true))
            if let j = bm.year {
                evidence.append(Evidence(field: .year, source: .existing, value: .whole(j), comparisonSource: m.year == nil ? nil : .filename,
                                    comparisonValue: m.year.map { .whole($0) }, matches: m.year.map { $0 == j }))
            }
            if let expected = b.sha256, let actual = h.checksum {
                evidence.append(Evidence(field: .discId, source: .existing, value: .text(expected), comparisonSource: .disc, comparisonValue: .text(actual),
                                    matches: expected == actual))
            }
        }

        // Disc
        if let d = h.disc {
            if let meta = d.metaTitle["ger"] ?? d.metaTitle["deu"] ?? d.metaTitle["eng"] ?? d.metaTitle.values.sorted().first,
               !generic(meta) {
                let mm = pattern(meta)
                // The disc title is more careful than a short name; against a real file name or the
                // inventory list it is only a comparison.
                if origin == .filename && m.shortName {
                    title = mm.title
                    year = year ?? mm.year
                    origin = .disc
                    evidence.append(Evidence(field: .title, source: .disc, value: .text(mm.title), matches: nil))
                }
                // If the disc title in another language matches ("eng" against an English inventory list), the disc matches
                // (server session 55); likewise without a carrier suffix or series prefix (Lookup.sameWork).
                let matches = similar(mm.title, title) || d.metaTitle.values.contains { Lookup.sameWork(pattern($0).title, title) }
                evidence.append(Evidence(field: .discTitle, source: .disc, value: .text(meta), comparisonSource: origin == .disc ? nil : origin,
                                    comparisonValue: origin == .disc ? nil : .text(title), matches: origin == .disc ? nil : matches))
            }
            let label = d.label.withoutBorder(" ")
            if !label.isEmpty, !generic(label) {
                let readable = String(label.map { $0 == "_" ? " " : $0 })
                // Labels are often abbreviations ("DUNE_D1"): matches only if similar; otherwise no counter-evidence.
                evidence.append(Evidence(field: .discTitle, source: .disc, value: .text(label), comparisonSource: origin, comparisonValue: .text(title),
                                    matches: similar(readable, title) || similar(pattern(readable).title, title) || Lookup.sameLabel(readable, title) ? true : nil))
            }
        }
        if let s = h.duration ?? h.disc.flatMap({ d in d.pieces.first { $0.name == d.main }?.duration }), s > 0 {
            evidence.append(Evidence(field: .runtime, source: .disc, value: .number((s * 10).rounded() / 10), matches: nil))
        }

        var kind: TitleKind = .movie
        var episodes: [Episode] = []
        var reference: SeriesReference?
        if let s = series {
            kind = .episode
            let first = s.episodes?.lowerBound ?? 1
            reference = SeriesReference(title: s.name, season: s.season, episode: first)
            title = s.name
            if let f = s.episodes, let d = h.disc, let z = episodesMatch(d, count: f.count) {
                episodes = zip(z, f).map { Episode(playlist: $0.0.name, episode: $0.1, duration: $0.0.duration) }
            }
            let text = s.text ?? "S\(two(s.season))"
            if episodes.isEmpty {
                title = "\(s.name) \(text)"
                let count = s.episodes?.count ?? 0
                evidence.append(Evidence(field: .episode, source: origin == .existing ? .existing : .filename, value: .text(text), matches: nil))
                if count != 1 {
                    evidence.append(Evidence(field: .note, source: .filename,
                                        count > 1 ? Message("episodes_ambiguous", ["count": .whole(count)]) : Message("whole_season"),
                                        matches: nil))
                }
            }
        }
        // A TMDB ID in the name applies to the movie; for series to the series.
        if let t = m.tmdbId, reference != nil { reference?.tmdbId = t }
        var i = Identity(tmdbId: reference == nil ? m.tmdbId : nil, title: title, year: year, series: reference, status: .open, evidence: evidence,
                           origin: origin)
        i.status = trust(i) >= thresholdSuggestion ? .suggestion : .open
        return Suggestion(kind: kind, identity: i, episodes: episodes)
    }

    /// Identity of episode `f` of a series suggestion.
    static func episodesIdentity(_ v: Suggestion, _ f: Episode, index: Int) -> Identity {
        var i = v.identity
        guard var s = i.series else { return i }
        s.episode = f.episode
        i.series = s
        i.title = "\(s.title) S\(two(s.season))E\(two(f.episode))"
        i.evidence.removeAll { $0.field == .runtime || $0.field == .note }
        i.evidence.append(Evidence(field: .episode, source: .disc, Message("disc_part", ["number": .whole(index + 1), "playlist": .text(f.playlist)]), comparisonSource: i.origin,
                              comparisonValue: .text("S\(two(s.season))E\(two(f.episode))"), matches: true))
        i.evidence.append(Evidence(field: .runtime, source: .disc, value: .number((f.duration * 10).rounded() / 10), matches: nil))
        i.status = trust(i) >= thresholdSuggestion ? .suggestion : .open
        return i
    }

    static func two(_ n: Int) -> String { n < 10 ? "0\(n)" : "\(n)" }

    /// Labels and disc titles that say nothing about the movie.
    static func generic(_ s: String) -> Bool {
        let n = normal(s)
        if n.count < 2 { return true }
        let empty: Set<String> = ["bd rom", "bdrom", "blu ray", "bluray", "disc", "disc 1", "hd dvd", "hddvd", "dvd", "dvd video", "video", "volume", "untitled",
                                 "new volume", "cdrom", "logical volume", "blu ray disc"]
        return empty.contains(n) || n.allSatisfy { $0.isNumber || $0 == " " }
    }

    /// Pieces that can be episodes: 15 to 90 minutes, not the sum of the others ("play
    /// all"), not a copy of another piece (same content; if not given, the same
    /// runtime to the second). If the count matches exactly, the disc order applies.
    ///
    /// If there are still too many (Blu-ray series with extras, as of 2026-11-09, docs/offen.md 35),
    /// they are dropped one after another until the count matches: collections of short parts (no part carries
    /// half), further playlists on the same main clip, pieces under 60 % of the median. Finally
    /// a block of consecutively numbered playlists applies (HBO: `00808`, `00809`), with several, the
    /// longest.
    static func episodesMatch(_ d: TechnicalReader.DiscHint, count: Int) -> [TechnicalReader.DiscHint.Piece]? {
        guard count > 1 else { return nil }
        var candidates = d.pieces.filter { (15 * 60...90 * 60).contains($0.duration) }
        var watched = Set<String>()
        candidates = candidates.filter { watched.insert($0.content ?? "\(Int(saturating: $0.duration.rounded()))").inserted }
        let sum = candidates.reduce(0) { $0 + $1.duration }
        if candidates.count > count { candidates.removeAll { abs($0.duration * 2 - sum) < 60 } }
        if candidates.count > count {
            candidates.removeAll { s in parts(s).map { t in (t.map(\.duration).max() ?? 0) < s.duration / 2 } ?? false }
        }
        if candidates.count > count {
            var clips = Set<String>()
            candidates = candidates.filter { s in
                guard let h = parts(s)?.max(by: { $0.duration < $1.duration })?.clip else { return true }
                return clips.insert(h).inserted
            }
        }
        if candidates.count > count {
            let median = candidates.map(\.duration).sorted()[candidates.count / 2]
            candidates.removeAll { $0.duration < median * 0.6 }
        }
        if candidates.count > count {
            let numbers = candidates.map { Int($0.name.filter(\.isNumber)) }
            var best: (start: Int, duration: Double)?
            for i in 0...(candidates.count - count) {
                guard let n = numbers[i], (1..<count).allSatisfy({ numbers[i + $0] == n + $0 }) else { continue }
                let duration = candidates[i..<(i + count)].reduce(0) { $0 + $1.duration }
                if duration > best?.duration ?? 0 { best = (i, duration) }
            }
            if let b = best { candidates = Array(candidates[b.start..<(b.start + count)]) }
        }
        guard candidates.count == count else { return nil }
        return candidates
    }

    /// Blu-ray content `clip@in-out,...` (45 kHz) as parts; nil for DVD (`titleset:bytes`).
    static func parts(_ s: TechnicalReader.DiscHint.Piece) -> [(clip: String, duration: Double)]? {
        guard let i = s.content, i.contains("@") else { return nil }
        return i.split(separator: ",").compactMap { t in
            let a = t.split(separator: "@"), z = a.count == 2 ? a[1].split(separator: "-") : []
            guard z.count == 2, let e = Double(z[0]), let o = Double(z[1]) else { return nil }
            return (String(a[0]), (o - e) / 45_000)
        }
    }

    // MARK: Trust

    /// 0...1 from the evidence: the best source for the title as base value, plus 0.1 per matching
    /// evidence (at most 0.3), minus 0.25 per mismatching one, plus 0.05 for a year; without confirmation
    /// at most 0.95, confirmed 1.
    /// Not in the protocol (evidence has no field for it, docs/offen.md 29); `GET /review`
    /// reports it as `candidates[].points`.
    static func trust(_ i: Identity) -> Double {
        if i.status == .confirmed { return 1 }
        let weight: [String: Double] = ["user": 0.8, "existing": 0.7, "tmdb": 0.6, "wikidata": 0.6, "disc": 0.55, "sidecar": 0.5,
                                         "nfo": 0.5, "filename": 0.3]
        var base = 0.2
        for b in i.evidence where b.field == .title { base = max(base, weight[b.source.rawValue] ?? 0.2) }
        let matching = i.evidence.filter { $0.matches == true && $0.field != .note }.count
        let mismatched = i.evidence.filter { $0.matches == false }.count
        var v = base + min(0.3, Double(matching) * 0.1) - Double(mismatched) * 0.25
        if i.year != nil { v += 0.05 }
        // 1 means confirmed; without confirmation at most 0.95
        return (min(0.95, max(0, v)) * 100).rounded() / 100
    }
}

enum MatchError: Error, CustomStringConvertible {
    case existing(String)
    var description: String {
        switch self {
        case let .existing(g): "Inventory list: \(g)"
        }
    }
}
