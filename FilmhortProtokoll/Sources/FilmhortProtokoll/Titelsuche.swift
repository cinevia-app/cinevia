/// Grund eines Treffers der Suche (`treffer_grund` in `TitelKurz`, Server-Sitzung 30). Die Reihenfolge
/// der Treffer folgt der Guete: ganzer Titel, Titelanfang, Woerter des Titels, Teilwort, Besetzung,
/// Regie, Tippfehler, Inhalt.
public struct TrefferGrund: OffeneAufzaehlung {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    /// Die Anfrage ist der ganze Titel (ohne Artikel, Satzzeichen, Gross/Klein, Akzente).
    public static let titel: Self = "titel"
    /// Der Titel beginnt mit der Anfrage (das letzte Wort darf unvollstaendig sein).
    public static let titelAnfang: Self = "titel_anfang"
    /// Jedes Wort steht im Titel, ganz oder als Wortanfang, in beliebiger Reihenfolge.
    public static let titelWoerter: Self = "titel_woerter"
    /// Ein Wort steht nur als Teil eines Wortes im Titel (ab drei Zeichen, "bruecke" in "Haengebruecke").
    public static let titelTeilwort: Self = "titel_teilwort"
    public static let originaltitel: Self = "originaltitel"
    /// Folge einer Serie ueber den Seriennamen (mit Folgentitel).
    public static let serie: Self = "serie"
    public static let besetzung: Self = "besetzung"
    public static let regie: Self = "regie"
    /// Erst mit einem Tippfehler (Abstand 1 ab vier Zeichen) in Titel, Originaltitel, Serie oder Namen.
    public static let tippfehler: Self = "tippfehler"
    /// Nur in Beschreibung oder Handlung (ganz oder als Wortanfang ab drei Zeichen).
    public static let inhalt: Self = "inhalt"
    /// Die Anfrage war nur ein Jahr (oder eine Folge wie `s01e02`): alle Titel dieses Jahres.
    public static let jahr: Self = "jahr"

    public static let bekannt: [Self] = [.titel, .titelAnfang, .titelWoerter, .titelTeilwort, .originaltitel, .serie,
                                         .besetzung, .regie, .tippfehler, .inhalt, .jahr]
}

/// Tolerante, geordnete Suche ueber Titel (Server und Beispielserver, Server-Sitzung 30). Ohne ICU und
/// ohne Foundation: eigene Faltung, Woerter als Bytes mit einer Zeichenmaske, je Titel eine vorbereitete
/// Normalform (`Suchform`), damit eine Anfrage ueber 10.000 Titel nur vergleicht.
///
/// - Gross/Klein, Akzente und Umlaute: "ä" = "ae" = "a" (auch "ö", "ü"), "ß" = "ss".
/// - Satzzeichen trennen Woerter; Artikel (der, die, das, the, a, le, ...) zaehlen nicht, solange etwas
///   anderes bleibt ("Die Hard" = "hard", "Der Herr der Ringe" = "herr ringe").
/// - Ein Wort trifft ganz, als Wortanfang, als Teilwort (ab drei Zeichen) oder mit einem Tippfehler
///   (Abstand 1 ab vier Zeichen, Vertauschung zaehlt 1; auch gegen den Anfang eines laengeren Wortes).
/// - Ein Jahr (1870 bis 2100) in der Anfrage filtert, wenn es nicht im Titel steht ("Running Man 1987");
///   `s01` und `s01e02` filtern Folgen nach Staffel und Folge.
/// - Jedes Wort muss treffen; die Felder duerfen sich mischen ("matrix reeves").
/// - Zusammengeschrieben: die ganze Anfrage ohne Leerzeichen gegen Titel, Originaltitel und Serie ohne
///   Leerzeichen ("bladerunner", "bladerunner2049", "spider man" fuer "Spiderman"); der bessere der beiden
///   Vergleiche zaehlt, bei Gleichstand der wortweise.
public enum Titelsuche {
    /// Ein Wort in Normalform: Bytes (UTF-8, nach der Faltung meist ASCII) und je Zeichen ein Bit.
    public struct Wort: Sendable, Hashable {
        public let bytes: [UInt8]
        let maske: UInt64

        public init(_ bytes: [UInt8]) {
            self.bytes = bytes
            var m: UInt64 = 0
            for b in bytes { m |= Titelsuche.bit(b) }
            maske = m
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

    // MARK: Faltung

    /// Grundbuchstaben fuer lateinische Schrift; Umlaute auf den Grundvokal ("ae" wird spaeter auch "a").
    static let grundbuchstaben: [Character: String] = {
        let gruppen = ["a": "àáâãäåāăąª", "c": "çćĉċč", "d": "ďđð", "e": "èéêëēĕėęě", "g": "ĝğġģ", "h": "ĥħ",
                       "i": "ìíîïĩīĭįı", "j": "ĵ", "k": "ķ", "l": "ĺļľŀł", "n": "ñńņňŉ", "o": "òóôõöøōŏőº",
                       "r": "ŕŗř", "s": "śŝşšș", "t": "ţťŧț", "u": "ùúûüũūŭůűų", "w": "ŵ", "y": "ýÿŷ", "z": "źżž",
                       "ss": "ß", "ae": "æ", "oe": "œ", "th": "þ"]
        var t: [Character: String] = [:]
        for (grund, varianten) in gruppen { for v in varianten { t[v] = grund } }
        return t
    }()

    /// Artikel (de, en, fr, es, it), nach der Faltung.
    static let artikel: Set<[UInt8]> = Set(["der", "die", "das", "den", "dem", "des", "ein", "eine", "einen", "einem", "einer", "eines",
                                             "the", "a", "an", "le", "la", "les", "l", "un", "une", "el", "los", "las", "il", "lo", "gli", "i"]
        .map { Array($0.utf8) })

    /// Woerter in Normalform, Artikel noch dabei. "Amélie (2001)" -> amelie, 2001; "Müller" = "Mueller" = "muller".
    /// Schnellweg ueber die Bytes: ein Wort nur aus ASCII-Zeichen braucht keine Zeichen-Zerlegung; Woerter
    /// mit anderen Zeichen gehen den langsamen Weg (der kalte Aufbau der Titelliste liest alle Texte).
    public static func woerter(_ s: String) -> [Wort] {
        var r: [Wort] = []
        var w: [UInt8] = [], roh: [UInt8] = []
        var fremd = false
        func ende() {
            if fremd {
                r += langsam(String(decoding: roh, as: UTF8.self))
            } else if !w.isEmpty {
                r.append(Wort(ohneDoppelvokal(w)))
            }
            w = []; roh = []; fremd = false
        }
        for b in s.utf8 {
            if b >= 0x80 { fremd = true; roh.append(b); continue }
            switch b {
            case 65...90: w.append(b + 32); roh.append(b)
            case 97...122, 48...57: w.append(b); roh.append(b)
            default: ende()
            }
        }
        ende()
        return r
    }

    static func langsam(_ s: String) -> [Wort] {
        var r: [Wort] = [], w: [UInt8] = []
        func ende() {
            guard !w.isEmpty else { return }
            r.append(Wort(ohneDoppelvokal(w)))
            w = []
        }
        for z in s.lowercased() {
            if let g = grundbuchstaben[z] { w += g.utf8; continue }
            if z.isLetter || z.isNumber {
                // zerlegte Form: kombinierende Zeichen U+0300...U+036F fallen weg
                for u in z.unicodeScalars where !(0x300...0x36F).contains(u.value) { w += String(u).utf8 }
            } else if z.unicodeScalars.allSatisfy({ (0x300...0x36F).contains($0.value) }) {
                continue
            } else {
                ende()
            }
        }
        ende()
        return r
    }

    /// "ae", "oe", "ue" -> "a", "o", "u": so treffen sich "Mueller", "Müller" und "Muller".
    static func ohneDoppelvokal(_ w: [UInt8]) -> [UInt8] {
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

    /// Ohne Artikel, solange etwas bleibt.
    static func ohneArtikel(_ w: [Wort]) -> [Wort] {
        let r = w.filter { !artikel.contains($0.bytes) }
        return r.isEmpty ? w : r
    }

    /// Schluessel fuer die Katalogreihenfolge: ohne fuehrenden Artikel, gefaltet.
    public static func sortierschluessel(_ titel: String) -> String {
        var w = woerter(titel)
        if w.count > 1, artikel.contains(w[0].bytes) { w.removeFirst() }
        return w.map(\.text).joined(separator: " ")
    }

    // MARK: Normalform eines Titels

    public struct Suchform: Sendable {
        var titel: [Wort]
        var original: [Wort]
        var serie: [Wort]
        var folgentitel: [Wort]
        /// Sortiert, ohne Doppelte (Binaersuche fuer ganz und Anfang).
        var besetzung: [Wort]
        var regie: [Wort]
        var inhalt: [Wort]
        /// Titel, Originaltitel und Serie ohne Leerzeichen, mit den Wortgrenzen (Suche ohne Leerzeichen):
        /// mit allen Artikeln und, wenn einer vorn steht, ohne ihn ("thedarkknight", "darkknight").
        var zTitel: [Zusammen]
        var zOriginal: [Zusammen]
        var zSerie: [Zusammen]
        /// Ein Feld hat mehrere Woerter (sonst traefe zusammengeschrieben nur, was wortweise schon trifft).
        var zMehrwortig: Bool
        public var jahr: Int?
        public var staffel: Int?
        public var folge: Int?

        public init(titel: String, originaltitel: String? = nil, serie: String? = nil, folgentitel: String? = nil,
                    staffel: Int? = nil, folge: Int? = nil, jahr: Int? = nil,
                    besetzung: [String] = [], regie: [String] = [], inhalt: [String] = []) {
            self.titel = ohneArtikel(woerter(titel))
            original = originaltitel.map { ohneArtikel(woerter($0)) } ?? []
            if original.map(\.bytes) == self.titel.map(\.bytes) { original = [] }
            self.serie = serie.map { ohneArtikel(woerter($0)) } ?? []
            self.folgentitel = folgentitel.map { ohneArtikel(woerter($0)) } ?? []
            zTitel = Zusammen.varianten(woerter(titel))
            zOriginal = original.isEmpty ? [] : Zusammen.varianten(originaltitel.map(woerter) ?? [])
            zSerie = Zusammen.varianten(serie.map(woerter) ?? [])
            zMehrwortig = (zTitel + zOriginal + zSerie).contains { !$0.grenzen.isEmpty }
            func sortiert(_ t: [String]) -> [Wort] {
                var alle = t.flatMap(woerter)
                alle.sort { $0.bytes.lexicographicallyPrecedes($1.bytes) }
                var r: [Wort] = []
                r.reserveCapacity(alle.count)
                for w in alle where r.last?.bytes != w.bytes { r.append(w) }
                return r
            }
            self.besetzung = sortiert(besetzung)
            self.regie = sortiert(regie)
            self.inhalt = sortiert(inhalt)
            self.jahr = jahr
            self.staffel = serie == nil ? nil : staffel
            self.folge = serie == nil ? nil : folge
        }

        /// Alle Felder als Text (Tests: Speicher gegen Neuaufbau).
        public var schluessel: String {
            [titel, original, serie, folgentitel, besetzung, regie, inhalt].map { $0.map(\.text).joined(separator: " ") }.joined(separator: "|")
                + "|\(jahr ?? 0)|\(staffel ?? 0)|\(folge ?? 0)"
        }
    }

    /// Ein Feld ohne Leerzeichen: "Blade Runner 2049" -> "bladerunner2049", Grenzen 5 und 11.
    struct Zusammen: Sendable {
        let bytes: [UInt8]
        /// Anfang jedes Wortes ausser des ersten.
        let grenzen: [Int]
        let maske: UInt64

        init(_ w: [Wort]) {
            var b: [UInt8] = [], g: [Int] = [], m: UInt64 = 0
            for x in w {
                if !b.isEmpty { g.append(b.count) }
                b += x.bytes
                m |= x.maske
            }
            bytes = b; grenzen = g; maske = m
        }

        /// Mit allen Woertern und, wenn ein Artikel vorn steht, ohne ihn.
        static func varianten(_ w: [Wort]) -> [Zusammen] {
            guard !w.isEmpty else { return [] }
            if w.count > 1, artikel.contains(w[0].bytes) { return [Zusammen(w), Zusammen(Array(w.dropFirst()))] }
            return [Zusammen(w)]
        }
    }

    // MARK: Anfrage

    public struct Anfrage: Sendable {
        struct Teil: Sendable {
            var wort: Wort
            /// Vierstellig 1870...2100: filtert nach dem Jahr, wenn es nicht im Titel steht.
            var jahr: Int?
            /// `s01` oder `s01e02`: filtert Folgen.
            var staffel: Int?
            var folge: Int?
        }

        var teile: [Teil]
        public var leer: Bool { teile.isEmpty }

        public init(_ text: String) {
            teile = ohneArtikel(woerter(text)).map { w in
                var t = Teil(wort: w)
                if w.bytes.count == 4, w.bytes.allSatisfy({ (48...57).contains($0) }), let j = Int(w.text), (1870...2100).contains(j) { t.jahr = j }
                if let (s, f) = Self.folgenangabe(w.bytes) { t.staffel = s; t.folge = f }
                return t
            }
        }

        /// `s1`, `s01`, `s01e02`.
        static func folgenangabe(_ b: [UInt8]) -> (Int, Int?)? {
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

    // MARK: Treffer

    public struct Treffer: Sendable, Equatable {
        public var grund: TrefferGrund
        /// Kleiner ist besser (0: ganzer Titel).
        public var rang: Int
        /// Anteil der Anfrage an den Woertern des getroffenen Feldes (kurze Titel vor langen).
        public var abdeckung: Double
        /// 0...1, faellt mit `rang` und steigt mit `abdeckung`.
        public var relevanz: Double {
            ((1 - Double(rang) * 0.0475 - (1 - abdeckung) * 0.04) * 1000).rounded() / 1000
        }

        /// Ordnet zwei Treffer; bei Gleichstand entscheidet der Aufrufer (Katalogreihenfolge).
        public static func vor(_ a: Treffer, _ b: Treffer) -> Bool? {
            if a.rang != b.rang { return a.rang < b.rang }
            if a.abdeckung != b.abdeckung { return a.abdeckung > b.abdeckung }
            return nil
        }
    }

    /// Wie gut ein Wort der Anfrage ein Wort des Feldes trifft.
    enum Art: Int, Comparable {
        case keine = 0, tipp, teil, anfang, gleich
        static func < (a: Art, b: Art) -> Bool { a.rawValue < b.rawValue }
    }

    static func art(_ q: Wort, _ w: Wort) -> Art {
        let a = q.bytes, b = w.bytes
        if a.count <= b.count, a.first == b.first {
            var i = 1
            while i < a.count, a[i] == b[i] { i += 1 }
            if i == a.count { return a.count == b.count ? .gleich : .anfang }
        }
        if a.count >= 3, b.count > a.count, q.maske & ~w.maske == 0, enthaelt(b, a) { return .teil }
        return .keine
    }

    /// Tippfehler (Abstand 1): gegen das ganze Wort und gegen seinen Anfang (waehrend des Tippens).
    static func tipp(_ q: Wort, _ w: Wort) -> Bool {
        let a = q.bytes, b = w.bytes
        guard a.count >= 4, (q.maske & ~w.maske).nonzeroBitCount <= 1 else { return false }
        if abs(a.count - b.count) <= 1, nahe(a[...], b[...]) { return true }
        for n in [a.count - 1, a.count, a.count + 1] where n < b.count && n >= 3 {
            if nahe(a[...], b[..<n]) { return true }
        }
        return false
    }

    static func enthaelt(_ h: [UInt8], _ n: [UInt8]) -> Bool {
        guard n.count <= h.count else { return false }
        let erstes = n[0]
        var i = 0
        while i + n.count <= h.count {
            if h[i] == erstes {
                var j = 1
                while j < n.count, h[i + j] == n[j] { j += 1 }
                if j == n.count { return true }
            }
            i += 1
        }
        return false
    }

    /// Abstand hoechstens 1 (Einfuegen, Loeschen, Ersetzen, Vertauschen zweier Nachbarn), linear.
    static func nahe(_ a: ArraySlice<UInt8>, _ b: ArraySlice<UInt8>) -> Bool {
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

    /// Bestes Treffen von `q` in `feld` (ohne Tippfehler).
    static func beste(_ q: Wort, _ feld: [Wort]) -> Art {
        var r = Art.keine
        for w in feld {
            let x = art(q, w)
            if x > r { r = x; if r == .gleich { break } }
        }
        return r
    }

    /// Ganz oder als Anfang (ab drei Zeichen) in einer sortierten Liste, per Binaersuche.
    static func inSortiert(_ q: Wort, _ liste: [Wort]) -> Art {
        var lo = 0, hi = liste.count
        while lo < hi {
            let mitte = (lo + hi) / 2
            if liste[mitte].bytes.lexicographicallyPrecedes(q.bytes) { lo = mitte + 1 } else { hi = mitte }
        }
        guard lo < liste.count else { return .keine }
        let w = liste[lo].bytes
        if w == q.bytes { return .gleich }
        return q.bytes.count >= 3 && w.starts(with: q.bytes) ? .anfang : .keine
    }

    /// Felder in der Reihenfolge ihrer Guete; je Stufe ein Rang.
    enum Feld: Int { case titel = 0, original, serie }

    /// Treffer oder nil. `a` darf nicht leer sein.
    public static func treffer(_ a: Anfrage, _ f: Suchform) -> Treffer? {
        guard let (rest, w) = wortweise(a, f) else { return nil }
        // Zusammengeschrieben nur, wenn die Anfrage oder ein Feld mehrere Woerter hat (sonst gleich dem wortweisen)
        guard let rest, rest.count > 1 || f.zMehrwortig,
              let z = zusammen(rest, f) else { return w }
        guard let w else { return z }
        return z.rang < w.rang ? z : w
    }

    /// Wie gut die Anfrage ohne Leerzeichen ein Feld ohne Leerzeichen trifft.
    enum ZArt { case gleich, anfang, woerter, tipp }

    static func zArt(_ q: [UInt8], _ qMaske: UInt64, _ z: Zusammen) -> ZArt? {
        let b = z.bytes
        guard !b.isEmpty, !q.isEmpty else { return nil }
        if q.count <= b.count, b[0] == q[0], b.starts(with: q) { return q.count == b.count ? .gleich : .anfang }
        // ab einer Wortgrenze und ueber mindestens eine weitere hinweg ("runner2049")
        if q.count >= 4, qMaske & ~z.maske == 0 {
            for (k, g) in z.grenzen.enumerated() where g + q.count <= b.count && b[g] == q[0] {
                guard k + 1 < z.grenzen.count ? g + q.count > z.grenzen[k + 1] : false else { continue }
                if b[g..<(g + q.count)].elementsEqual(q) { return .woerter }
            }
        }
        // ein Tippfehler im Ganzen oder im Anfang, erst ab sechs Zeichen
        if q.count >= 6, (qMaske & ~z.maske).nonzeroBitCount <= 1 {
            if nahe(q[...], b[...]) { return .tipp }
            for n in [q.count - 1, q.count, q.count + 1] where n < b.count && nahe(q[...], b[..<n]) { return .tipp }
        }
        return nil
    }

    /// Die ganze Anfrage zusammengeschrieben gegen Titel, Originaltitel und Serie.
    static func zusammen(_ rest: [Wort], _ f: Suchform) -> Treffer? {
        var q: [UInt8] = []
        var m: UInt64 = 0
        for w in rest { q += w.bytes; m |= w.maske }
        func abdeckung(_ z: Zusammen) -> Double { Double(min(q.count, z.bytes.count)) / Double(max(q.count, z.bytes.count)) }
        var bester: Treffer?
        func nimm(_ t: Treffer) { if bester == nil || t.rang < bester!.rang { bester = t } }
        func feld(_ varianten: [Zusammen], _ feld: Int) {
            for z in varianten {
                guard let a = zArt(q, m, z) else { continue }
                switch (a, feld) {
                case (.gleich, 0): nimm(Treffer(grund: .titel, rang: 0, abdeckung: 1))
                case (.gleich, 1): nimm(Treffer(grund: .originaltitel, rang: 1, abdeckung: 1))
                case (.gleich, _): nimm(Treffer(grund: .serie, rang: 2, abdeckung: 1))
                case (.anfang, 0): nimm(Treffer(grund: .titelAnfang, rang: 3, abdeckung: abdeckung(z)))
                case (.anfang, 1): nimm(Treffer(grund: .originaltitel, rang: 4, abdeckung: abdeckung(z)))
                case (.anfang, _): nimm(Treffer(grund: .serie, rang: 5, abdeckung: abdeckung(z)))
                case (.woerter, 0): nimm(Treffer(grund: .titelWoerter, rang: 6, abdeckung: abdeckung(z)))
                case (.woerter, 1): nimm(Treffer(grund: .originaltitel, rang: 7, abdeckung: abdeckung(z)))
                case (.woerter, _): nimm(Treffer(grund: .serie, rang: 8, abdeckung: abdeckung(z)))
                case (.tipp, _): nimm(Treffer(grund: .tippfehler, rang: 14, abdeckung: abdeckung(z)))
                }
            }
        }
        feld(f.zTitel, 0)
        feld(f.zOriginal, 1)
        feld(f.zSerie, 2)
        return bester
    }

    /// Wortweiser Vergleich. nil: die Anfrage scheidet aus (Jahr oder Folge passt nicht); sonst die Woerter
    /// ohne Filter (nil, wenn nur gefiltert wurde) und der Treffer (nil: kein Wort trifft).
    static func wortweise(_ a: Anfrage, _ f: Suchform) -> ([Wort]?, Treffer?)? {
        // Jahr und Folge: im Titel ein Wort wie jedes andere, sonst Filter
        var rest: [Wort] = []
        rest.reserveCapacity(a.teile.count)
        var gefiltert = false
        for t in a.teile {
            if t.jahr != nil || t.staffel != nil {
                let imTitel = f.titel.contains(t.wort) || f.original.contains(t.wort) || f.serie.contains(t.wort) || f.folgentitel.contains(t.wort)
                if !imTitel {
                    if let j = t.jahr { guard f.jahr == j else { return nil } }
                    if let s = t.staffel {
                        guard f.staffel == s, t.folge == nil || f.folge == t.folge else { return nil }
                    }
                    gefiltert = true
                    continue
                }
            }
            rest.append(t.wort)
        }
        if rest.isEmpty { return (nil, gefiltert ? Treffer(grund: .jahr, rang: 0, abdeckung: 1) : nil) }
        return (rest, woerterTreffer(rest, f))
    }

    /// Jedes Wort der Anfrage gegen die Felder; nil, wenn ein Wort nirgends trifft.
    static func woerterTreffer(_ rest: [Wort], _ f: Suchform) -> Treffer? {

        // Je Wort und Feld das beste Treffen; ein Wort, das nirgends trifft, beendet die Suche frueh
        var kT: [Art] = [], kO: [Art] = [], kS: [Art] = [], kP: [Art] = []
        kT.reserveCapacity(rest.count); kO.reserveCapacity(rest.count); kS.reserveCapacity(rest.count); kP.reserveCapacity(rest.count)
        var kB: [Art] = [], kR: [Art] = [], kI: [Bool] = []
        for q in rest {
            let t = beste(q, f.titel), o = f.original.isEmpty ? .keine : beste(q, f.original)
            let s = f.serie.isEmpty ? Art.keine : max(beste(q, f.serie), beste(q, f.folgentitel))
            let titelartig = max(t, o, s)
            var b = Art.keine, r = Art.keine, i = false
            if titelartig < .anfang {
                b = inSortiert(q, f.besetzung)
                r = inSortiert(q, f.regie)
            }
            var p = Art.keine   // Tippfehler irgendwo im Titel, Originaltitel oder der Serie
            if titelartig == .keine, b == .keine, r == .keine {
                if f.titel.contains(where: { tipp(q, $0) }) || f.original.contains(where: { tipp(q, $0) })
                    || f.serie.contains(where: { tipp(q, $0) }) || f.folgentitel.contains(where: { tipp(q, $0) }) { p = .tipp }
                if p == .keine {
                    if f.besetzung.contains(where: { tipp(q, $0) }) { b = .tipp } else if f.regie.contains(where: { tipp(q, $0) }) { r = .tipp }
                }
                if p == .keine, b == .keine, r == .keine {
                    i = inSortiert(q, f.inhalt) != .keine
                    if !i { return nil }
                }
            }
            kT.append(t); kO.append(o); kS.append(s); kP.append(p)
            kB.append(b); kR.append(r); kI.append(i)
        }

        // Ganzer Titel und Titelanfang je Feld
        func ganz(_ feld: [Wort]) -> Bool { feld.count == rest.count && zip(feld, rest).allSatisfy { $0.bytes == $1.bytes } }
        func anfang(_ feld: [Wort]) -> Bool {
            guard rest.count <= feld.count else { return false }
            for k in 0..<rest.count - 1 where feld[k].bytes != rest[k].bytes { return false }
            return feld[rest.count - 1].bytes.starts(with: rest[rest.count - 1].bytes)
        }
        func abdeckung(_ feld: [Wort]) -> Double { Double(rest.count) / Double(max(rest.count, feld.count)) }
        if ganz(f.titel) { return Treffer(grund: .titel, rang: 0, abdeckung: 1) }
        if !f.original.isEmpty, ganz(f.original) { return Treffer(grund: .originaltitel, rang: 1, abdeckung: 1) }
        if !f.serie.isEmpty, ganz(f.serie) { return Treffer(grund: .serie, rang: 2, abdeckung: 1) }
        if anfang(f.titel) { return Treffer(grund: .titelAnfang, rang: 3, abdeckung: abdeckung(f.titel)) }
        if !f.original.isEmpty, anfang(f.original) { return Treffer(grund: .originaltitel, rang: 4, abdeckung: abdeckung(f.original)) }
        if !f.serie.isEmpty, anfang(f.serie) { return Treffer(grund: .serie, rang: 5, abdeckung: abdeckung(f.serie)) }

        // Woerter, Teilwoerter: je Feld das schwaechste Wort
        let mT = kT.min()!, mO = kO.min()!
        let mSG = zip(kS, kT).map { max($0, $1) }.min()!
        let serieUndTitel = f.serie + f.folgentitel + f.titel
        if mT >= .anfang { return Treffer(grund: .titelWoerter, rang: 6, abdeckung: abdeckung(f.titel)) }
        if mO >= .anfang { return Treffer(grund: .originaltitel, rang: 7, abdeckung: abdeckung(f.original)) }
        if !f.serie.isEmpty, mSG >= .anfang { return Treffer(grund: .serie, rang: 8, abdeckung: abdeckung(serieUndTitel)) }
        // gemischt ueber Titel, Originaltitel und Serie
        let mAlle = (0..<rest.count).map { max(kT[$0], kO[$0], kS[$0]) }.min()!
        if mAlle >= .anfang { return Treffer(grund: .titelWoerter, rang: 8, abdeckung: abdeckung(f.titel + f.original)) }
        if mT == .teil { return Treffer(grund: .titelTeilwort, rang: 9, abdeckung: abdeckung(f.titel)) }
        if mO == .teil { return Treffer(grund: .originaltitel, rang: 10, abdeckung: abdeckung(f.original)) }
        if mAlle == .teil { return Treffer(grund: f.serie.isEmpty ? .titelTeilwort : .serie, rang: 11, abdeckung: abdeckung(serieUndTitel)) }

        // Jedes Wort irgendwo: der schwaechste Ort gibt Rang und Grund
        var schlechtester = 0   // 0 titelartig, 1 Teilwort, 2 Besetzung, 3 Regie, 4 Tippfehler, 5 Name mit Tippfehler, 6 Inhalt
        var grundName: TrefferGrund = .besetzung
        for k in 0..<rest.count {
            let titelartig = max(kT[k], kO[k], kS[k])
            let stufe: Int
            if titelartig >= .anfang { stufe = 0 }
            else if titelartig == .teil { stufe = 1 }
            else if kB[k] >= .anfang { stufe = 2 }
            else if kR[k] >= .anfang { stufe = 3 }
            else if kP[k] == .tipp { stufe = 4 }
            else if kB[k] == .tipp || kR[k] == .tipp { stufe = 5 }
            else { stufe = 6 }
            if stufe >= schlechtester {
                if stufe == 5 { grundName = kB[k] == .tipp ? .besetzung : .regie }
                schlechtester = stufe
            }
        }
        switch schlechtester {
        case 0, 1: return Treffer(grund: .titelTeilwort, rang: 11, abdeckung: abdeckung(f.titel))
        // Namen und Inhalt: die Laenge des Titels sagt nichts, die Reihenfolge bleibt die des Katalogs
        case 2: return Treffer(grund: .besetzung, rang: 12, abdeckung: 1)
        case 3: return Treffer(grund: .regie, rang: 13, abdeckung: 1)
        case 4: return Treffer(grund: .tippfehler, rang: 14, abdeckung: abdeckung(f.titel))
        case 5: return Treffer(grund: grundName, rang: 17, abdeckung: 1)
        default: return Treffer(grund: .inhalt, rang: 18, abdeckung: 1)
        }
    }
}
