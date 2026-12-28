/// Reason for a search hit (`match_reason` in `TitleSummary`, server session 30). The order
/// of the hits follows their quality: whole title, title start, words of the title, partial word, cast,
/// director, typo, content.
public struct MatchReason: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    /// The query is the whole title (ignoring articles, punctuation, case, accents).
    public static let title: Self = "title"
    /// The title starts with the query (the last word may be incomplete).
    public static let titleStart: Self = "title_start"
    /// Every word is in the title, whole or as a word start, in any order.
    public static let titleWords: Self = "title_words"
    /// A word appears only as part of a word in the title (from three characters, "bridge" in "Drawbridge").
    public static let titlePartial: Self = "title_partial"
    public static let originalTitle: Self = "original_title"
    /// Episode of a series via the series name (with episode title).
    public static let series: Self = "series"
    public static let cast: Self = "cast"
    public static let director: Self = "director"
    /// Only with a typo (distance 1 from four characters) in title, original title, series or names.
    public static let typo: Self = "typo"
    /// Only in description or plot (whole or as a word start from three characters).
    public static let content: Self = "content"
    /// The query was only a year (or an episode like `s01e02`): all titles of that year.
    public static let year: Self = "year"

    public static let known: [Self] = [.title, .titleStart, .titleWords, .titlePartial, .originalTitle, .series,
                                         .cast, .director, .typo, .content, .year]
}

/// Tolerant, ranked search over titles (server and example server, server session 30). Without ICU and
/// without Foundation: own folding, words as bytes with a character mask, one prepared normal form per
/// title (`SearchForm`), so a query over 10,000 titles only compares.
///
/// - Case, accents and umlauts: "ä" = "ae" = "a" (also "ö", "ü"), "ß" = "ss". // language-check: german-data
/// - Punctuation separates words; articles (der, die, das, the, a, le, ...) do not count as long as // language-check: german-data
///   something else remains ("Die Hard" = "hard", "Der Herr der Ringe" = "herr ringe"). // language-check: german-data
/// - A word matches whole, as a word start, as a partial word (from three characters) or with a typo
///   (distance 1 from four characters, a transposition counts 1; also against the start of a longer word).
/// - A year (1870 to 2100) in the query filters if it is not in the title ("Running Man 1987");
///   `s01` and `s01e02` filter episodes by season and episode.
/// - Every word must match; the fields may mix ("matrix reeves").
/// - Written together: the whole query without spaces against title, original title and series without
///   spaces ("bladerunner", "bladerunner2049", "spider man" for "Spiderman"); the better of the two
///   comparisons counts, on a tie the word-wise one.
public enum TitleSearch {
    /// A word in normal form: bytes (UTF-8, mostly ASCII after folding) and one bit per character.
    public struct Word: Sendable, Hashable {
        public let bytes: [UInt8]
        let mask: UInt64

        public init(_ bytes: [UInt8]) {
            self.bytes = bytes
            var m: UInt64 = 0
            for b in bytes { m |= TitleSearch.bit(b) }
            mask = m
        }

        public var text: String { String(decoding: bytes, as: UTF8.self) }
    }

    static func bit(_ b: UInt8) -> UInt64 {
        switch b {
        case 97...122: 1 << UInt64(b - 97)
        case 48...57: 1 << UInt64(26 + b - 48)
        default: 1 << UInt64(36 + b % 28)
        }
    }

    // MARK: Folding

    /// Base letters for Latin script; umlauts to the base vowel ("ae" later becomes "a" too).
    static let baseLetters: [Character: String] = {
        let groups = ["a": "àáâãäåāăąª", "c": "çćĉċč", "d": "ďđð", "e": "èéêëēĕėęě", "g": "ĝğġģ", "h": "ĥħ", // language-check: german-data
                       "i": "ìíîïĩīĭįı", "j": "ĵ", "k": "ķ", "l": "ĺļľŀł", "n": "ñńņňŉ", "o": "òóôõöøōŏőº", // language-check: german-data
                       "r": "ŕŗř", "s": "śŝşšș", "t": "ţťŧț", "u": "ùúûüũūŭůűų", "w": "ŵ", "y": "ýÿŷ", "z": "źżž", // language-check: german-data
                       "ss": "ß", "ae": "æ", "oe": "œ", "th": "þ"] // language-check: german-data
        var t: [Character: String] = [:]
        for (reason, variants) in groups { for v in variants { t[v] = reason } }
        return t
    }()

    /// Articles (de, en, fr, es, it), after folding.
    static let article: Set<[UInt8]> = Set(["der", "die", "das", "den", "dem", "des", "ein", "eine", "einen", "einem", "einer", "eines", // language-check: german-data
                                             "the", "a", "an", "le", "la", "les", "l", "un", "une", "el", "los", "las", "il", "lo", "gli", "i"]
        .map { Array($0.utf8) })

    /// Words in normal form, articles still included. "Amélie (2001)" -> amelie, 2001; "Müller" = "Mueller" = "muller". // language-check: german-data
    /// Fast path over the bytes: a word of ASCII characters only needs no character decomposition; words
    /// with other characters take the slow path (the cold build of the title list reads all texts).
    public static func words(_ s: String) -> [Word] {
        var r: [Word] = []
        var w: [UInt8] = [], raw: [UInt8] = []
        var foreign = false
        func end() {
            if foreign {
                r += slow(String(decoding: raw, as: UTF8.self))
            } else if !w.isEmpty {
                r.append(Word(withoutDoubleVowel(w)))
            }
            w = []; raw = []; foreign = false
        }
        for b in s.utf8 {
            if b >= 0x80 { foreign = true; raw.append(b); continue }
            switch b {
            case 65...90: w.append(b + 32); raw.append(b)
            case 97...122, 48...57: w.append(b); raw.append(b)
            default: end()
            }
        }
        end()
        return r
    }

    static func slow(_ s: String) -> [Word] {
        var r: [Word] = [], w: [UInt8] = []
        func end() {
            guard !w.isEmpty else { return }
            r.append(Word(withoutDoubleVowel(w)))
            w = []
        }
        for z in s.lowercased() {
            if let g = baseLetters[z] { w += g.utf8; continue }
            if z.isLetter || z.isNumber {
                // decomposed form: combining characters U+0300...U+036F are dropped
                for u in z.unicodeScalars where !(0x300...0x36F).contains(u.value) { w += String(u).utf8 }
            } else if z.unicodeScalars.allSatisfy({ (0x300...0x36F).contains($0.value) }) {
                continue
            } else {
                end()
            }
        }
        end()
        return r
    }

    /// "ae", "oe", "ue" -> "a", "o", "u": so "Mueller", "Müller" and "Muller" match each other. // language-check: german-data
    static func withoutDoubleVowel(_ w: [UInt8]) -> [UInt8] {
        guard w.count > 1 else { return w }
        var r: [UInt8] = []
        r.reserveCapacity(w.count)
        var i = 0
        while i < w.count {
            let b = w[i]
            r.append(b)
            if (b == 97 || b == 111 || b == 117), i + 1 < w.count, w[i + 1] == 101 { i += 2 } else { i += 1 }
        }
        return r
    }

    /// Without articles, as long as something remains.
    static func withoutArticle(_ w: [Word]) -> [Word] {
        let r = w.filter { !article.contains($0.bytes) }
        return r.isEmpty ? w : r
    }

    /// Key for the catalog order: without a leading article, folded.
    public static func sortKey(_ title: String) -> String {
        var w = words(title)
        if w.count > 1, article.contains(w[0].bytes) { w.removeFirst() }
        return w.map(\.text).joined(separator: " ")
    }

    // MARK: Normal form of a title

    public struct SearchForm: Sendable {
        var title: [Word]
        var original: [Word]
        var series: [Word]
        var episodeTitle: [Word]
        /// Sorted, without duplicates (binary search for whole and start).
        var cast: [Word]
        var director: [Word]
        var content: [Word]
        /// Title, original title and series without spaces, with the word boundaries (search without spaces):
        /// with all articles and, if one is at the front, without it ("thedarkknight", "darkknight").
        var zTitle: [Together]
        var zOriginal: [Together]
        var zSeries: [Together]
        /// A field has several words (otherwise written-together would only match what already matches word-wise).
        var zMultiWord: Bool
        /// Names in other languages that are neither the title nor the original title ("Krieg der Sterne"): the title of // language-check: german-data
        /// a movie, the series name of an episode.
        var otherNames: [[Word]] = []
        public var year: Int?
        public var season: Int?
        public var episode: Int?

        public init(title: String, originalTitle: String? = nil, series: String? = nil, episodeTitle: String? = nil,
                    season: Int? = nil, episode: Int? = nil, year: Int? = nil,
                    cast: [String] = [], director: [String] = [], content: [String] = [], otherNames: [String] = []) {
            self.title = withoutArticle(words(title))
            original = originalTitle.map { withoutArticle(words($0)) } ?? []
            if original.map(\.bytes) == self.title.map(\.bytes) { original = [] }
            self.series = series.map { withoutArticle(words($0)) } ?? []
            self.episodeTitle = episodeTitle.map { withoutArticle(words($0)) } ?? []
            zTitle = Together.variants(words(title))
            zOriginal = original.isEmpty ? [] : Together.variants(originalTitle.map(words) ?? [])
            zSeries = Together.variants(series.map(words) ?? [])
            zMultiWord = (zTitle + zOriginal + zSeries).contains { !$0.limits.isEmpty }
            func sorted(_ t: [String]) -> [Word] {
                var all = t.flatMap(words)
                all.sort { $0.bytes.lexicographicallyPrecedes($1.bytes) }
                var r: [Word] = []
                r.reserveCapacity(all.count)
                for w in all where r.last?.bytes != w.bytes { r.append(w) }
                return r
            }
            self.cast = sorted(cast)
            self.director = sorted(director)
            self.content = sorted(content)
            self.year = year
            self.season = series == nil ? nil : season
            self.episode = series == nil ? nil : episode
            for n in otherNames {
                let w = words(n), short = withoutArticle(w).map(\.bytes)
                if short.isEmpty || [self.title, original, self.series].contains(where: { $0.map(\.bytes) == short }) { continue }
                if !self.otherNames.contains(where: { withoutArticle($0).map(\.bytes) == short }) { self.otherNames.append(w) }
            }
        }

        /// The same title under another name.
        func named(_ name: [Word]) -> SearchForm {
            var f = self
            f.otherNames = []
            if series.isEmpty {
                f.title = withoutArticle(name)
                f.original = []
                f.zTitle = Together.variants(name)
                f.zOriginal = []
            } else {
                f.series = withoutArticle(name)
                f.zSeries = Together.variants(name)
            }
            f.zMultiWord = (f.zTitle + f.zOriginal + f.zSeries).contains { !$0.limits.isEmpty }
            return f
        }

        /// All fields as text (tests: stored vs. rebuilt).
        public var key: String {
            ([title, original, series, episodeTitle, cast, director, content] + otherNames).map { $0.map(\.text).joined(separator: " ") }.joined(separator: "|")
                + "|\(year ?? 0)|\(season ?? 0)|\(episode ?? 0)"
        }
    }

    /// A field without spaces: "Blade Runner 2049" -> "bladerunner2049", boundaries 5 and 11.
    struct Together: Sendable {
        let bytes: [UInt8]
        /// Start of every word except the first.
        let limits: [Int]
        let mask: UInt64

        init(_ w: [Word]) {
            var b: [UInt8] = [], g: [Int] = [], m: UInt64 = 0
            for x in w {
                if !b.isEmpty { g.append(b.count) }
                b += x.bytes
                m |= x.mask
            }
            bytes = b; limits = g; mask = m
        }

        /// With all words and, if an article is at the front, without it.
        static func variants(_ w: [Word]) -> [Together] {
            guard !w.isEmpty else { return [] }
            if w.count > 1, article.contains(w[0].bytes) { return [Together(w), Together(Array(w.dropFirst()))] }
            return [Together(w)]
        }
    }

    // MARK: Query

    public struct Request: Sendable {
        struct Part: Sendable {
            var word: Word
            /// Four digits 1870...2100: filters by year if it is not in the title.
            var year: Int?
            /// `s01` or `s01e02`: filters episodes.
            var season: Int?
            var episode: Int?
        }

        var parts: [Part]
        public var empty: Bool { parts.isEmpty }

        public init(_ text: String) {
            parts = withoutArticle(words(text)).map { w in
                var t = Part(word: w)
                if w.bytes.count == 4, w.bytes.allSatisfy({ (48...57).contains($0) }), let j = Int(w.text), (1870...2100).contains(j) { t.year = j }
                if let (s, f) = Self.episodeSpec(w.bytes) { t.season = s; t.episode = f }
                return t
            }
        }

        /// `s1`, `s01`, `s01e02`.
        static func episodeSpec(_ b: [UInt8]) -> (Int, Int?)? {
            guard b.count >= 2, b[0] == 115 else { return nil }
            var i = 1, s = 0, n = 0
            while i < b.count, (48...57).contains(b[i]), n < 3 { s = s * 10 + Int(b[i] - 48); i += 1; n += 1 }
            guard n > 0 else { return nil }
            if i == b.count { return (s, nil) }
            guard b[i] == 101, i + 1 < b.count else { return nil }
            i += 1
            var f = 0
            n = 0
            while i < b.count, (48...57).contains(b[i]), n < 4 { f = f * 10 + Int(b[i] - 48); i += 1; n += 1 }
            return n > 0 && i == b.count ? (s, f) : nil
        }
    }

    // MARK: Hits

    public struct Hit: Sendable, Equatable {
        public var reason: MatchReason
        /// Smaller is better (0: whole title).
        public var rank: Int
        /// Share of the query in the words of the matched field (short titles before long ones).
        public var coverage: Double
        /// 0...1, falls with `rank` and rises with `coverage`.
        public var relevance: Double {
            ((1 - Double(rank) * 0.0475 - (1 - coverage) * 0.04) * 1000).rounded() / 1000
        }

        /// Orders two hits; on a tie the caller decides (catalog order).
        public static func before(_ a: Hit, _ b: Hit) -> Bool? {
            if a.rank != b.rank { return a.rank < b.rank }
            if a.coverage != b.coverage { return a.coverage > b.coverage }
            return nil
        }
    }

    /// How well a word of the query matches a word of the field.
    enum Kind: Int, Comparable {
        case none = 0, tip, part, start, equal
        static func < (a: Kind, b: Kind) -> Bool { a.rawValue < b.rawValue }
    }

    static func kind(_ q: Word, _ w: Word) -> Kind {
        let a = q.bytes, b = w.bytes
        if a.count <= b.count, a.first == b.first {
            var i = 1
            while i < a.count, a[i] == b[i] { i += 1 }
            if i == a.count { return a.count == b.count ? .equal : .start }
        }
        if a.count >= 3, b.count > a.count, q.mask & ~w.mask == 0, contains(b, a) { return .part }
        return .none
    }

    /// Typo (distance 1): against the whole word and against its start (while typing).
    static func tip(_ q: Word, _ w: Word) -> Bool {
        let a = q.bytes, b = w.bytes
        guard a.count >= 4, (q.mask & ~w.mask).nonzeroBitCount <= 1 else { return false }
        if abs(a.count - b.count) <= 1, near(a[...], b[...]) { return true }
        for n in [a.count - 1, a.count, a.count + 1] where n < b.count && n >= 3 {
            if near(a[...], b[..<n]) { return true }
        }
        return false
    }

    static func contains(_ h: [UInt8], _ n: [UInt8]) -> Bool {
        guard n.count <= h.count else { return false }
        let first = n[0]
        var i = 0
        while i + n.count <= h.count {
            if h[i] == first {
                var j = 1
                while j < n.count, h[i + j] == n[j] { j += 1 }
                if j == n.count { return true }
            }
            i += 1
        }
        return false
    }

    /// Distance at most 1 (insertion, deletion, substitution, transposition of two neighbors), linear.
    static func near(_ a: ArraySlice<UInt8>, _ b: ArraySlice<UInt8>) -> Bool {
        let n = a.count, m = b.count
        guard abs(n - m) <= 1 else { return false }
        let x = a.startIndex, y = b.startIndex
        var i = 0
        while i < n, i < m, a[x + i] == b[y + i] { i += 1 }
        if i == n, i == m { return true }
        if n == m {
            if a[(x + i + 1)...] == b[(y + i + 1)...] { return true }
            return i + 1 < n && a[x + i] == b[y + i + 1] && a[x + i + 1] == b[y + i] && a[(x + i + 2)...] == b[(y + i + 2)...]
        }
        return n > m ? a[(x + i + 1)...] == b[(y + i)...] : a[(x + i)...] == b[(y + i + 1)...]
    }

    /// Best match of `q` in `field` (without typos).
    static func best(_ q: Word, _ field: [Word]) -> Kind {
        var r = Kind.none
        for w in field {
            let x = kind(q, w)
            if x > r { r = x; if r == .equal { break } }
        }
        return r
    }

    /// Whole or as a start (from three characters) in a sorted list, by binary search.
    static func inSorted(_ q: Word, _ list: [Word]) -> Kind {
        var lo = 0, hi = list.count
        while lo < hi {
            let middle = (lo + hi) / 2
            if list[middle].bytes.lexicographicallyPrecedes(q.bytes) { lo = middle + 1 } else { hi = middle }
        }
        guard lo < list.count else { return .none }
        let w = list[lo].bytes
        if w == q.bytes { return .equal }
        return q.bytes.count >= 3 && w.starts(with: q.bytes) ? .start : .none
    }

    /// Fields in order of their quality; one rank per stage.
    enum Field: Int { case title = 0, original, series }

    /// Hit or nil. `a` must not be empty.
    public static func hit(_ a: Request, _ f: SearchForm) -> Hit? {
        var r = ownHit(a, f)
        for name in f.otherNames where (r?.rank ?? .max) > 1 {
            guard var h = ownHit(a, f.named(name)) else { continue }
            // Behind the same match in the title that is shown; the reason says that it is another name
            if [.title, .titleStart, .titleWords, .titlePartial].contains(h.reason) { h.reason = .originalTitle; h.rank += 1 }
            if r.map({ h.rank < $0.rank }) ?? true { r = h }
        }
        return r
    }

    /// Hit in the title's own fields, without `otherNames`.
    static func ownHit(_ a: Request, _ f: SearchForm) -> Hit? {
        guard let (rest, w) = wordByWord(a, f) else { return nil }
        // Written together only if the query or a field has several words (otherwise the same as word-wise)
        guard let rest, rest.count > 1 || f.zMultiWord,
              let z = together(rest, f) else { return w }
        guard let w else { return z }
        return z.rank < w.rank ? z : w
    }

    /// How well the query without spaces matches a field without spaces.
    enum ZKind { case equal, start, words, tip }

    static func zKind(_ q: [UInt8], _ qMask: UInt64, _ z: Together) -> ZKind? {
        let b = z.bytes
        guard !b.isEmpty, !q.isEmpty else { return nil }
        if q.count <= b.count, b[0] == q[0], b.starts(with: q) { return q.count == b.count ? .equal : .start }
        // from a word boundary and across at least one more ("runner2049")
        if q.count >= 4, qMask & ~z.mask == 0 {
            for (k, g) in z.limits.enumerated() where g + q.count <= b.count && b[g] == q[0] {
                guard k + 1 < z.limits.count ? g + q.count > z.limits[k + 1] : false else { continue }
                if b[g..<(g + q.count)].elementsEqual(q) { return .words }
            }
        }
        // a typo in the whole or in the start, only from six characters
        if q.count >= 6, (qMask & ~z.mask).nonzeroBitCount <= 1 {
            if near(q[...], b[...]) { return .tip }
            for n in [q.count - 1, q.count, q.count + 1] where n < b.count && near(q[...], b[..<n]) { return .tip }
        }
        return nil
    }

    /// The whole query written together against title, original title and series.
    static func together(_ rest: [Word], _ f: SearchForm) -> Hit? {
        var q: [UInt8] = []
        var m: UInt64 = 0
        for w in rest { q += w.bytes; m |= w.mask }
        func coverage(_ z: Together) -> Double { Double(min(q.count, z.bytes.count)) / Double(max(q.count, z.bytes.count)) }
        var best: Hit?
        func take(_ t: Hit) { if best == nil || t.rank < best!.rank { best = t } }
        func field(_ variants: [Together], _ field: Int) {
            for z in variants {
                guard let a = zKind(q, m, z) else { continue }
                switch (a, field) {
                case (.equal, 0): take(Hit(reason: .title, rank: 0, coverage: 1))
                case (.equal, 1): take(Hit(reason: .originalTitle, rank: 1, coverage: 1))
                case (.equal, _): take(Hit(reason: .series, rank: 2, coverage: 1))
                case (.start, 0): take(Hit(reason: .titleStart, rank: 3, coverage: coverage(z)))
                case (.start, 1): take(Hit(reason: .originalTitle, rank: 4, coverage: coverage(z)))
                case (.start, _): take(Hit(reason: .series, rank: 5, coverage: coverage(z)))
                case (.words, 0): take(Hit(reason: .titleWords, rank: 6, coverage: coverage(z)))
                case (.words, 1): take(Hit(reason: .originalTitle, rank: 7, coverage: coverage(z)))
                case (.words, _): take(Hit(reason: .series, rank: 8, coverage: coverage(z)))
                case (.tip, _): take(Hit(reason: .typo, rank: 14, coverage: coverage(z)))
                }
            }
        }
        field(f.zTitle, 0)
        field(f.zOriginal, 1)
        field(f.zSeries, 2)
        return best
    }

    /// Word-wise comparison. nil: the query is ruled out (year or episode does not fit); otherwise the words
    /// without filters (nil if only filtered) and the hit (nil: no word matches).
    static func wordByWord(_ a: Request, _ f: SearchForm) -> ([Word]?, Hit?)? {
        // Year and episode: in the title a word like any other, otherwise a filter
        var rest: [Word] = []
        rest.reserveCapacity(a.parts.count)
        var filtered = false
        for t in a.parts {
            if t.year != nil || t.season != nil {
                let inTitle = f.title.contains(t.word) || f.original.contains(t.word) || f.series.contains(t.word) || f.episodeTitle.contains(t.word)
                if !inTitle {
                    if let j = t.year { guard f.year == j else { return nil } }
                    if let s = t.season {
                        guard f.season == s, t.episode == nil || f.episode == t.episode else { return nil }
                    }
                    filtered = true
                    continue
                }
            }
            rest.append(t.word)
        }
        if rest.isEmpty { return (nil, filtered ? Hit(reason: .year, rank: 0, coverage: 1) : nil) }
        return (rest, wordsHit(rest, f))
    }

    /// Every word of the query against the fields; nil if a word matches nowhere.
    static func wordsHit(_ rest: [Word], _ f: SearchForm) -> Hit? {

        // Per word and field the best match; a word that matches nowhere ends the search early
        var kT: [Kind] = [], kO: [Kind] = [], kS: [Kind] = [], kP: [Kind] = []
        kT.reserveCapacity(rest.count); kO.reserveCapacity(rest.count); kS.reserveCapacity(rest.count); kP.reserveCapacity(rest.count)
        var kB: [Kind] = [], kR: [Kind] = [], kI: [Bool] = []
        for q in rest {
            let t = best(q, f.title), o = f.original.isEmpty ? .none : best(q, f.original)
            let s = f.series.isEmpty ? Kind.none : max(best(q, f.series), best(q, f.episodeTitle))
            let titleLike = max(t, o, s)
            var b = Kind.none, r = Kind.none, i = false
            if titleLike < .start {
                b = inSorted(q, f.cast)
                r = inSorted(q, f.director)
            }
            var p = Kind.none   // typo anywhere in the title, original title or series
            if titleLike == .none, b == .none, r == .none {
                if f.title.contains(where: { tip(q, $0) }) || f.original.contains(where: { tip(q, $0) })
                    || f.series.contains(where: { tip(q, $0) }) || f.episodeTitle.contains(where: { tip(q, $0) }) { p = .tip }
                if p == .none {
                    if f.cast.contains(where: { tip(q, $0) }) { b = .tip } else if f.director.contains(where: { tip(q, $0) }) { r = .tip }
                }
                if p == .none, b == .none, r == .none {
                    i = inSorted(q, f.content) != .none
                    if !i { return nil }
                }
            }
            kT.append(t); kO.append(o); kS.append(s); kP.append(p)
            kB.append(b); kR.append(r); kI.append(i)
        }

        // Whole title and title start per field
        func whole(_ field: [Word]) -> Bool { field.count == rest.count && zip(field, rest).allSatisfy { $0.bytes == $1.bytes } }
        func start(_ field: [Word]) -> Bool {
            guard rest.count <= field.count else { return false }
            for k in 0..<rest.count - 1 where field[k].bytes != rest[k].bytes { return false }
            return field[rest.count - 1].bytes.starts(with: rest[rest.count - 1].bytes)
        }
        func coverage(_ field: [Word]) -> Double { Double(rest.count) / Double(max(rest.count, field.count)) }
        if whole(f.title) { return Hit(reason: .title, rank: 0, coverage: 1) }
        if !f.original.isEmpty, whole(f.original) { return Hit(reason: .originalTitle, rank: 1, coverage: 1) }
        if !f.series.isEmpty, whole(f.series) { return Hit(reason: .series, rank: 2, coverage: 1) }
        if start(f.title) { return Hit(reason: .titleStart, rank: 3, coverage: coverage(f.title)) }
        if !f.original.isEmpty, start(f.original) { return Hit(reason: .originalTitle, rank: 4, coverage: coverage(f.original)) }
        if !f.series.isEmpty, start(f.series) { return Hit(reason: .series, rank: 5, coverage: coverage(f.series)) }

        // Words, partial words: per field the weakest word
        let mT = kT.min()!, mO = kO.min()!
        let mSG = zip(kS, kT).map { max($0, $1) }.min()!
        let seriesAndTitle = f.series + f.episodeTitle + f.title
        if mT >= .start { return Hit(reason: .titleWords, rank: 6, coverage: coverage(f.title)) }
        if mO >= .start { return Hit(reason: .originalTitle, rank: 7, coverage: coverage(f.original)) }
        if !f.series.isEmpty, mSG >= .start { return Hit(reason: .series, rank: 8, coverage: coverage(seriesAndTitle)) }
        // mixed across title, original title and series
        let mAll = (0..<rest.count).map { max(kT[$0], kO[$0], kS[$0]) }.min()!
        if mAll >= .start { return Hit(reason: .titleWords, rank: 8, coverage: coverage(f.title + f.original)) }
        if mT == .part { return Hit(reason: .titlePartial, rank: 9, coverage: coverage(f.title)) }
        if mO == .part { return Hit(reason: .originalTitle, rank: 10, coverage: coverage(f.original)) }
        if mAll == .part { return Hit(reason: f.series.isEmpty ? .titlePartial : .series, rank: 11, coverage: coverage(seriesAndTitle)) }

        // Every word somewhere: the weakest place gives rank and reason
        var worst = 0   // 0 title-like, 1 partial word, 2 cast, 3 director, 4 typo, 5 name with typo, 6 content
        var reasonName: MatchReason = .cast
        for k in 0..<rest.count {
            let titleLike = max(kT[k], kO[k], kS[k])
            let level: Int
            if titleLike >= .start { level = 0 }
            else if titleLike == .part { level = 1 }
            else if kB[k] >= .start { level = 2 }
            else if kR[k] >= .start { level = 3 }
            else if kP[k] == .tip { level = 4 }
            else if kB[k] == .tip || kR[k] == .tip { level = 5 }
            else { level = 6 }
            if level >= worst {
                if level == 5 { reasonName = kB[k] == .tip ? .cast : .director }
                worst = level
            }
        }
        switch worst {
        case 0, 1: return Hit(reason: .titlePartial, rank: 11, coverage: coverage(f.title))
        // Names and content: the length of the title says nothing, the order stays that of the catalog
        case 2: return Hit(reason: .cast, rank: 12, coverage: 1)
        case 3: return Hit(reason: .director, rank: 13, coverage: 1)
        case 4: return Hit(reason: .typo, rank: 14, coverage: coverage(f.title))
        case 5: return Hit(reason: reasonName, rank: 17, coverage: 1)
        default: return Hit(reason: .content, rank: 18, coverage: 1)
        }
    }
}
