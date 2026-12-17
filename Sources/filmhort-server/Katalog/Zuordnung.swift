#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif
import FilmhortProtokoll

/// Vorschlaege fuer die Identitaet eines Titels aus dem, was ohne Netz da ist: Dateiname
/// (auch Kurznamen wie `akte-x-s01e01-e04`), Bestandsliste (`bestand.csv`) und Disc-Hinweise
/// (bdmt-Titel, Volume-Label, Laufzeiten). Jede Angabe wird ein `Beleg`; das Vertrauen ergibt sich
/// aus den Belegen (`vertrauen(_:)`). Bestaetigt wird nie hier, nur ueber `PUT /titel/{id}/identitaet`
/// (docs/analyse.md Abschnitt 11, docs/server.md "Zuordnung").
enum Zuordnung {
    /// Ab diesem Vertrauen ist eine Identitaet `vorschlag`, darunter `offen`.
    static let schwelleVorschlag = 0.5

    // MARK: Dateiname

    struct Namensmuster: Sendable, Equatable {
        var titel: String
        var jahr: Int?
        var staffel: Int?
        /// Erste und letzte Folge ("S01E01-E04" -> 1...4, "S03E05" -> 5...5).
        var folgen: ClosedRange<Int>?
        /// Der Name war ein Kurzname (klein, mit Bindestrichen); der Titel ist daraus geraten.
        var kurzname: Bool = false
        /// Der Folgenteil, wie er im Namen stand ("S01E01-E04").
        var folgenText: String?
        /// Aus Kennzeichen wie Plex/Jellyfin sie schreiben: `{tmdb-38541}`, `[tmdbid-38541]`, `{imdb-tt1234567}`.
        var tmdbId: Int? = nil
        var imdbId: String? = nil
    }

    /// Dateiendung weg (nur bekannte, damit "Mr. Nobody" heil bleibt).
    static func stamm(_ name: String) -> String {
        guard let p = name.lastIndex(of: "."), p != name.startIndex else { return name }
        let e = name[name.index(after: p)...].lowercased()
        return ["mkv", "mk3d", "webm", "iso", "img", "udf", "mp4", "m4v", "mov", "m2ts", "mts", "ts"].contains(e) ? String(name[..<p]) : name
    }

    /// Zerlegt einen Dateinamen ohne Endung (oder einen Titel aus der Bestandsliste).
    static func muster(_ eingabe: String) -> Namensmuster {
        var s = eingabe.ohneRand(" ")
        let kurz = !s.isEmpty && !s.contains(" ") && s == s.lowercased() && (s.contains("-") || s.contains("_"))
        if kurz || (!s.contains(" ") && s.filter({ $0 == "." }).count >= 2) || (!s.contains(" ") && s.contains("_")) {
            s = String(s.map { $0 == "-" || $0 == "_" || $0 == "." ? " " : $0 })
        }
        var w = s.split(separator: " ").map(String.init)
        var tmdbId: Int?, imdbId: String?
        w.removeAll { wort in
            guard let a = wort.first, let z = wort.last, (a == "{" && z == "}") || (a == "[" && z == "]"), wort.count > 2 else { return false }
            let innen = wort.dropFirst().dropLast().lowercased()
            for p in ["tmdb-", "tmdbid-", "tmdbid=", "tmdb="] where innen.hasPrefix(p) {
                if let n = Int(innen.dropFirst(p.count)) { tmdbId = n; return true }
            }
            for p in ["imdb-", "imdbid-", "imdbid=", "imdb="] where innen.hasPrefix(p) && innen.dropFirst(p.count).hasPrefix("tt") {
                imdbId = String(innen.dropFirst(p.count)); return true
            }
            return false
        }
        var jahr: Int?
        // "(2001) - disc1", "(2002) - Kinofassung": das Jahr vor einem Zusatz, der Zusatz faellt weg
        if let i = w.indices.last(where: { n in n + 1 < w.count && w[n + 1] == "-" && klammerjahr(w[n]) != nil }) {
            w = Array(w[...i])
        } else if let i = w.indices.last(where: { klammerjahr(w[$0]) != nil }), i > 0, i + 1 < w.count,
                  !w[(i + 1)...].contains(where: { folge($0) != nil || nurStaffel($0) != nil }) {
            // "(2020) SDR", "(1982) Final Cut": derselbe Zusatz ohne Bindestrich (Server-Sitzung 57; am Pi hiess ein
            // Titel so "Sol Levante (2020) SDR" ohne Jahr). Folgt ein Folgenwort ("Show (2004) S01E01"), bleibt es dabei.
            w = Array(w[...i])
        }
        // "(2021)" bzw. "[2021]" am Ende
        if let l = w.last, l.count == 6, let a = l.first, let z = l.last, (a == "(" && z == ")") || (a == "[" && z == "]"),
           let j = Int(l.dropFirst().dropLast()), (1870...2100).contains(j) {
            jahr = j
            w.removeLast()
        }
        var staffel: Int?, folgen: ClosedRange<Int>?, folgenText: String?
        if let i = w.firstIndex(where: { folge($0) != nil }), i > 0, let f = folge(w[i]) {
            (staffel, folgen, folgenText) = (f.0, f.1, w[i].uppercased())
            // ein Folgenbereich ueber zwei Woerter: "S01E01 - E04"
            if i + 2 < w.count, w[i + 1] == "-", let bis = ende(w[i + 2]), bis >= f.1.lowerBound {
                folgen = f.1.lowerBound...bis
                folgenText = w[i].uppercased() + "-" + w[i + 2].uppercased()
            } else if kurz, i + 1 < w.count, w[i + 1].lowercased().hasPrefix("e"), let bis = ende(w[i + 1]), bis >= f.1.lowerBound {
                // Kurzname: "s01e01-e04" ist nach dem Zerlegen "s01e01 e04"
                folgen = f.1.lowerBound...bis
                folgenText = w[i].uppercased() + "-" + w[i + 1].uppercased()
            }
            w = Array(w[..<i])
        } else if let l = w.last, w.count > 1, let st = nurStaffel(l) {
            staffel = st
            folgenText = l.uppercased()
            w.removeLast()
        }
        while let l = w.last, ["-", "–", "·"].contains(l) { w.removeLast() }
        var titel = w.joined(separator: " ")
        if kurz { titel = w.map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ") }
        if titel.isEmpty { titel = eingabe }
        return Namensmuster(titel: titel, jahr: jahr, staffel: staffel, folgen: folgen, kurzname: kurz, folgenText: folgenText,
                            tmdbId: tmdbId, imdbId: imdbId)
    }

    static func klammerjahr(_ l: String) -> Int? {
        guard l.count == 6, let a = l.first, let z = l.last, (a == "(" && z == ")") || (a == "[" && z == "]"),
              let j = Int(l.dropFirst().dropLast()), (1870...2100).contains(j) else { return nil }
        return j
    }

    /// "S01E01", "s01e01-e04", "S1E2-3", "1x02" -> (Staffel, Folgen).
    static func folge(_ wort: String) -> (Int, ClosedRange<Int>)? {
        let z = Array(wort.lowercased())
        func zahl(_ i: inout Int) -> Int? {
            var n = 0, k = 0
            while i < z.count, let d = z[i].wholeNumberValue, z[i].isASCII, k < 3 { n = n * 10 + d; i += 1; k += 1 }
            return k == 0 ? nil : n
        }
        var i = 0
        if z.first == "s" {
            i = 1
            guard let st = zahl(&i), i < z.count, z[i] == "e" else { return nil }
            i += 1
            guard let von = zahl(&i) else { return nil }
            var bis = von
            if i < z.count, z[i] == "-" {
                i += 1
                if i < z.count, z[i] == "e" { i += 1 }
                guard let b = zahl(&i), b >= von else { return nil }
                bis = b
            } else if i < z.count, z[i] == "e" {   // S01E01E02
                i += 1
                guard let b = zahl(&i), b >= von else { return nil }
                bis = b
            }
            return i == z.count ? (st, von...bis) : nil
        }
        guard let st = zahl(&i), i < z.count, z[i] == "x" else { return nil }
        i += 1
        guard let von = zahl(&i), i == z.count else { return nil }
        return (st, von...von)
    }

    private static func ende(_ wort: String) -> Int? {
        let w = wort.lowercased()
        return Int(w.hasPrefix("e") ? String(w.dropFirst()) : w)
    }

    /// "S03" (ganze Staffel) -> 3.
    static func nurStaffel(_ wort: String) -> Int? {
        let w = wort.lowercased()
        guard w.hasPrefix("s"), (2...3).contains(w.count), let n = Int(w.dropFirst()) else { return nil }
        return n
    }

    // MARK: Vergleich

    /// Klein, Umlaute ausgeschrieben, Satzzeichen als Leerzeichen, einfache Leerzeichen.
    static func normal(_ s: String) -> String {
        var r = ""
        for c in s.lowercased() {
            switch c {
            case "ä": r += "ae"
            case "ö": r += "oe"
            case "ü": r += "ue"
            case "ß": r += "ss"
            case "é", "è", "ê": r += "e"
            case "á", "à", "â": r += "a"
            case "&": r += " und "
            default: r.append(c.isLetter || c.isNumber ? c : " ")
            }
        }
        return r.split(separator: " ").joined(separator: " ")
    }

    /// Gleich nach `normal`, oder der eine beginnt mit dem anderen als ganzen Woertern
    /// ("Akte X" ~ "Akte X S01E01-E04", "Mad Max Fury Road" ~ "Mad Max: Fury Road").
    static func aehnlich(_ a: String, _ b: String) -> Bool {
        let x = normal(a), y = normal(b)
        guard !x.isEmpty, !y.isEmpty else { return false }
        if x == y || x.replacing(" ", with: "") == y.replacing(" ", with: "") { return true }
        return x.hasPrefix(y + " ") || y.hasPrefix(x + " ")
    }

    // MARK: Bestandsliste

    struct Bestandseintrag: Sendable, Equatable {
        var kurzname: String
        var titel: String
        var format: String?
        var sha256: String?
    }

    /// `bestand.csv` (docs/analyse.md 11): Semikolon, erste Zeile Spaltennamen, Pflicht `kurzname`
    /// und `titel`, sonst `format` und `sha256`; weitere Spalten zaehlen nicht.
    struct Bestand: Sendable {
        var eintraege: [Bestandseintrag]
        private var nachKurzname: [String: Int] = [:]
        private var nachTitel: [String: Int] = [:]

        init(_ e: [Bestandseintrag]) {
            eintraege = e
            for (i, x) in e.enumerated() {
                nachKurzname[x.kurzname.lowercased()] = nachKurzname[x.kurzname.lowercased()] ?? i
                nachTitel[Zuordnung.normal(x.titel)] = nachTitel[Zuordnung.normal(x.titel)] ?? i
            }
        }

        static func lesen(text: String) throws -> Bestand {
            var zeilen = text.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.ohneRand(" ").isEmpty }
            guard !zeilen.isEmpty else { return Bestand([]) }
            if zeilen[0].hasPrefix("\u{FEFF}") { zeilen[0].removeFirst() }
            let kopf = felder(zeilen[0]).map { $0.lowercased() }
            guard let k = kopf.firstIndex(of: "kurzname"), let t = kopf.firstIndex(of: "titel") else {
                throw ZuordnungsFehler.bestand("Spalten kurzname und titel fehlen")
            }
            let f = kopf.firstIndex(of: "format"), h = kopf.firstIndex(of: "sha256")
            var r: [Bestandseintrag] = []
            for z in zeilen.dropFirst() {
                let x = felder(z)
                func feld(_ i: Int?) -> String? { i.flatMap { $0 < x.count && !x[$0].isEmpty ? x[$0] : nil } }
                guard let kurz = feld(k), let titel = feld(t) else { continue }
                r.append(Bestandseintrag(kurzname: kurz, titel: titel, format: feld(f), sha256: feld(h)?.lowercased()))
            }
            return Bestand(r)
        }

        /// Felder einer Zeile; Anfuehrungszeichen wie in CSV ("a;b" bleibt ein Feld, "" ist ein ").
        static func felder(_ z: String) -> [String] {
            var r: [String] = [], f = "", inZitat = false
            var it = Array(z)[...]
            while let c = it.popFirst() {
                if inZitat {
                    if c == "\"" { if it.first == "\"" { f.append("\""); it.removeFirst() } else { inZitat = false } } else { f.append(c) }
                } else if c == "\"" && f.isEmpty {
                    inZitat = true
                } else if c == ";" {
                    r.append(f.ohneRand(" ")); f = ""
                } else {
                    f.append(c)
                }
            }
            r.append(f.ohneRand(" "))
            return r
        }

        /// Eintrag zu einer Datei: Kurzname = Dateistamm oder Ordnername (`archiv/<kurzname>/<kurzname>.img`),
        /// sonst gleicher Titel ("Akte X S01E01-E04.iso" ~ Titel "Akte X S01E01-E04").
        func eintrag(stamm: String, ordner: String?) -> (Bestandseintrag, ueber: String)? {
            if let i = nachKurzname[stamm.lowercased()] { return (eintraege[i], "kurzname") }
            if let o = ordner, let i = nachKurzname[o.lowercased()] { return (eintraege[i], "ordner") }
            if let i = nachTitel[Zuordnung.normal(stamm)] { return (eintraege[i], "titel") }
            return nil
        }
    }

    // MARK: Vorschlag

    struct Hinweise: Sendable {
        /// Dateiname mit Endung.
        var name: String
        /// Ordner, in dem die Datei liegt (nur der letzte Teil), wenn nicht die Quelle selbst.
        var ordner: String?
        var bestand: Bestand?
        var disc: Technikleser.Dischinweis?
        /// Laufzeit der Hauptfassung in Sekunden.
        var dauer: Double?
        /// Aus `<datei>.sha256` daneben (Sicherung), klein geschrieben.
        var pruefsumme: String?
    }

    struct Folge: Sendable, Equatable {
        var playlist: String
        var folge: Int
        var dauer: Double
    }

    struct Vorschlag: Sendable, Equatable {
        var art: TitelArt
        var identitaet: Identitaet
        /// Bei Serien-Abbildern: eine Folge je Stueck, in Disc-Reihenfolge. Leer: ein Titel fuer die Datei.
        var folgen: [Folge] = []
        var vertrauen: Double { Zuordnung.vertrauen(identitaet) }
    }

    static func vorschlag(_ h: Hinweise) -> Vorschlag {
        let st = stamm(h.name)
        let m = muster(st)
        var belege: [Beleg] = []
        var titel = m.titel, jahr = m.jahr
        var serie: (name: String, staffel: Int, folgen: ClosedRange<Int>?, text: String?)? =
            m.staffel.map { (m.titel, $0, m.folgen, m.folgenText) }
        var herkunft: Herkunft = .dateiname
        belege.append(Beleg(feld: .titel, quelle: .dateiname, wert: .text(m.titel), passt: nil))
        if let j = m.jahr { belege.append(Beleg(feld: .jahr, quelle: .dateiname, wert: .ganz(j), passt: nil)) }
        if let t = m.tmdbId { belege.append(Beleg(feld: .notiz, quelle: .dateiname, wert: .text("tmdb-\(t)"), passt: nil)) }
        if let t = m.imdbId { belege.append(Beleg(feld: .notiz, quelle: .dateiname, wert: .text("imdb-\(t)"), passt: nil)) }

        // Bestandsliste
        if let (b, ueber) = h.bestand?.eintrag(stamm: st, ordner: h.ordner) {
            let bm = muster(b.titel)
            titel = bm.titel
            if let j = bm.jahr { jahr = j }
            if let s = bm.staffel { serie = (bm.titel, s, bm.folgen, bm.folgenText) }
            herkunft = .bestand
            belege.append(Beleg(feld: .titel, quelle: .bestand, wert: .text(bm.titel), vergleichQuelle: .dateiname,
                                vergleichWert: .text(ueber == "titel" ? m.titel : st), passt: true))
            if let j = bm.jahr {
                belege.append(Beleg(feld: .jahr, quelle: .bestand, wert: .ganz(j), vergleichQuelle: m.jahr == nil ? nil : .dateiname,
                                    vergleichWert: m.jahr.map { .ganz($0) }, passt: m.jahr.map { $0 == j }))
            }
            if let soll = b.sha256, let ist = h.pruefsumme {
                belege.append(Beleg(feld: .discId, quelle: .bestand, wert: .text(soll), vergleichQuelle: .disc, vergleichWert: .text(ist),
                                    passt: soll == ist))
            }
        }

        // Disc
        if let d = h.disc {
            if let meta = d.metaTitel["ger"] ?? d.metaTitel["deu"] ?? d.metaTitel["eng"] ?? d.metaTitel.values.sorted().first,
               !generisch(meta) {
                let mm = muster(meta)
                // Der Disc-Titel ist sorgfaeltiger als ein Kurzname; gegen einen echten Dateinamen oder die
                // Bestandsliste ist er nur ein Vergleich.
                if herkunft == .dateiname && m.kurzname {
                    titel = mm.titel
                    jahr = jahr ?? mm.jahr
                    herkunft = .disc
                    belege.append(Beleg(feld: .titel, quelle: .disc, wert: .text(mm.titel), passt: nil))
                }
                // Passt der Disc-Titel einer anderen Sprache ("eng" gegen eine englische Bestandsliste), passt die Disc
                // (Server-Sitzung 55); ebenso ohne Traeger-Zusatz oder Reihen-Vorsatz (Abgleich.gleichesWerk).
                let passt = aehnlich(mm.titel, titel) || d.metaTitel.values.contains { Abgleich.gleichesWerk(muster($0).titel, titel) }
                belege.append(Beleg(feld: .discTitel, quelle: .disc, wert: .text(meta), vergleichQuelle: herkunft == .disc ? nil : herkunft,
                                    vergleichWert: herkunft == .disc ? nil : .text(titel), passt: herkunft == .disc ? nil : passt))
            }
            let label = d.bezeichnung.ohneRand(" ")
            if !label.isEmpty, !generisch(label) {
                let lesbar = String(label.map { $0 == "_" ? " " : $0 })
                // Labels sind oft Kuerzel ("DUNE_D1"): passt nur, wenn aehnlich; sonst kein Gegenbeleg.
                belege.append(Beleg(feld: .discTitel, quelle: .disc, wert: .text(label), vergleichQuelle: herkunft, vergleichWert: .text(titel),
                                    passt: aehnlich(lesbar, titel) || aehnlich(muster(lesbar).titel, titel) || Abgleich.gleicheBezeichnung(lesbar, titel) ? true : nil))
            }
        }
        if let s = h.dauer ?? h.disc.flatMap({ d in d.stuecke.first { $0.name == d.haupt }?.dauer }), s > 0 {
            belege.append(Beleg(feld: .laufzeit, quelle: .disc, wert: .zahl((s * 10).rounded() / 10), passt: nil))
        }

        var art: TitelArt = .film
        var folgen: [Folge] = []
        var bezug: SerienBezug?
        if let s = serie {
            art = .folge
            let erste = s.folgen?.lowerBound ?? 1
            bezug = SerienBezug(titel: s.name, staffel: s.staffel, folge: erste)
            titel = s.name
            if let f = s.folgen, let d = h.disc, let z = folgenZuordnen(d, anzahl: f.count) {
                folgen = zip(z, f).map { Folge(playlist: $0.0.name, folge: $0.1, dauer: $0.0.dauer) }
            }
            let text = s.text ?? "S\(zwei(s.staffel))"
            if folgen.isEmpty {
                titel = "\(s.name) \(text)"
                let anzahl = s.folgen?.count ?? 0
                belege.append(Beleg(feld: .folge, quelle: herkunft == .bestand ? .bestand : .dateiname, wert: .text(text), passt: nil))
                if anzahl != 1 {
                    belege.append(Beleg(feld: .notiz, quelle: .dateiname,
                                        anzahl > 1 ? Meldung("folgen_nicht_eindeutig", ["anzahl": .ganz(anzahl)]) : Meldung("ganze_staffel"),
                                        passt: nil))
                }
            }
        }
        // Eine TMDB-Kennung im Namen gilt fuer den Film; bei Serien fuer die Serie.
        if let t = m.tmdbId, bezug != nil { bezug?.tmdbId = t }
        var i = Identitaet(tmdbId: bezug == nil ? m.tmdbId : nil, titel: titel, jahr: jahr, serie: bezug, status: .offen, belege: belege,
                           herkunft: herkunft)
        i.status = vertrauen(i) >= schwelleVorschlag ? .vorschlag : .offen
        return Vorschlag(art: art, identitaet: i, folgen: folgen)
    }

    /// Identitaet der Folge `f` eines Serien-Vorschlags.
    static func folgenIdentitaet(_ v: Vorschlag, _ f: Folge, index: Int) -> Identitaet {
        var i = v.identitaet
        guard var s = i.serie else { return i }
        s.folge = f.folge
        i.serie = s
        i.titel = "\(s.titel) S\(zwei(s.staffel))E\(zwei(f.folge))"
        i.belege.removeAll { $0.feld == .laufzeit || $0.feld == .notiz }
        i.belege.append(Beleg(feld: .folge, quelle: .disc, Meldung("disc_stueck", ["nummer": .ganz(index + 1), "playlist": .text(f.playlist)]), vergleichQuelle: i.herkunft,
                              vergleichWert: .text("S\(zwei(s.staffel))E\(zwei(f.folge))"), passt: true))
        i.belege.append(Beleg(feld: .laufzeit, quelle: .disc, wert: .zahl((f.dauer * 10).rounded() / 10), passt: nil))
        i.status = vertrauen(i) >= schwelleVorschlag ? .vorschlag : .offen
        return i
    }

    static func zwei(_ n: Int) -> String { n < 10 ? "0\(n)" : "\(n)" }

    /// Labels und Disc-Titel, die nichts ueber den Film sagen.
    static func generisch(_ s: String) -> Bool {
        let n = normal(s)
        if n.count < 2 { return true }
        let leer: Set<String> = ["bd rom", "bdrom", "blu ray", "bluray", "disc", "disc 1", "dvd", "dvd video", "video", "volume", "untitled",
                                 "new volume", "cdrom", "logical volume", "blu ray disc"]
        return leer.contains(n) || n.allSatisfy { $0.isNumber || $0 == " " }
    }

    /// Stuecke, die Folgen sein koennen: 15 bis 90 Minuten, nicht die Summe der anderen ("alle
    /// abspielen"), keine Kopie eines anderen Stuecks (gleicher Inhalt; ohne Angabe gleiche
    /// Laufzeit auf die Sekunde). Passt die Zahl genau, gilt die Disc-Reihenfolge.
    ///
    /// Sind es dann noch zu viele (Blu-ray-Serien mit Boni, Stand 09.11.2026, docs/offen.md 35),
    /// fallen nacheinander weg, bis die Zahl stimmt: Sammlungen aus kurzen Teilen (kein Teil traegt
    /// die Haelfte), weitere Playlists auf denselben Hauptclip, Stuecke unter 60 % des Medians. Zuletzt
    /// gilt ein Block fortlaufend nummerierter Playlists (HBO: `00808`, `00809`), bei mehreren der
    /// laengste.
    static func folgenZuordnen(_ d: Technikleser.Dischinweis, anzahl: Int) -> [Technikleser.Dischinweis.Stueck]? {
        guard anzahl > 1 else { return nil }
        var kandidaten = d.stuecke.filter { (15 * 60...90 * 60).contains($0.dauer) }
        var gesehen = Set<String>()
        kandidaten = kandidaten.filter { gesehen.insert($0.inhalt ?? "\(Int($0.dauer.rounded()))").inserted }
        let summe = kandidaten.reduce(0) { $0 + $1.dauer }
        if kandidaten.count > anzahl { kandidaten.removeAll { abs($0.dauer * 2 - summe) < 60 } }
        if kandidaten.count > anzahl {
            kandidaten.removeAll { s in teile(s).map { t in (t.map(\.dauer).max() ?? 0) < s.dauer / 2 } ?? false }
        }
        if kandidaten.count > anzahl {
            var clips = Set<String>()
            kandidaten = kandidaten.filter { s in
                guard let h = teile(s)?.max(by: { $0.dauer < $1.dauer })?.clip else { return true }
                return clips.insert(h).inserted
            }
        }
        if kandidaten.count > anzahl {
            let median = kandidaten.map(\.dauer).sorted()[kandidaten.count / 2]
            kandidaten.removeAll { $0.dauer < median * 0.6 }
        }
        if kandidaten.count > anzahl {
            let nummern = kandidaten.map { Int($0.name.filter(\.isNumber)) }
            var bester: (start: Int, dauer: Double)?
            for i in 0...(kandidaten.count - anzahl) {
                guard let n = nummern[i], (1..<anzahl).allSatisfy({ nummern[i + $0] == n + $0 }) else { continue }
                let dauer = kandidaten[i..<(i + anzahl)].reduce(0) { $0 + $1.dauer }
                if dauer > bester?.dauer ?? 0 { bester = (i, dauer) }
            }
            if let b = bester { kandidaten = Array(kandidaten[b.start..<(b.start + anzahl)]) }
        }
        guard kandidaten.count == anzahl else { return nil }
        return kandidaten
    }

    /// Blu-ray-Inhalt `clip@ein-aus,...` (45 kHz) als Teile; nil bei DVD (`titelsatz:bytes`).
    static func teile(_ s: Technikleser.Dischinweis.Stueck) -> [(clip: String, dauer: Double)]? {
        guard let i = s.inhalt, i.contains("@") else { return nil }
        return i.split(separator: ",").compactMap { t in
            let a = t.split(separator: "@"), z = a.count == 2 ? a[1].split(separator: "-") : []
            guard z.count == 2, let e = Double(z[0]), let o = Double(z[1]) else { return nil }
            return (String(a[0]), (o - e) / 45_000)
        }
    }

    // MARK: Vertrauen

    /// 0...1 aus den Belegen: die beste Quelle fuer den Titel als Grundwert, je passendem Beleg
    /// plus 0,1 (hoechstens 0,3), je unpassendem minus 0,25, ein Jahr plus 0,05; ohne Bestaetigung
    /// hoechstens 0,95, bestaetigt 1.
    /// Steht nicht im Protokoll (Beleg hat kein Feld dafuer, docs/offen.md 29); `GET /pruefen`
    /// meldet es als `kandidaten[].punkte`.
    static func vertrauen(_ i: Identitaet) -> Double {
        if i.status == .bestaetigt { return 1 }
        let gewicht: [String: Double] = ["nutzer": 0.8, "bestand": 0.7, "tmdb": 0.6, "wikidata": 0.6, "disc": 0.55, "sidecar": 0.5,
                                         "nfo": 0.5, "dateiname": 0.3]
        var basis = 0.2
        for b in i.belege where b.feld == .titel { basis = max(basis, gewicht[b.quelle.rawValue] ?? 0.2) }
        let passend = i.belege.filter { $0.passt == true && $0.feld != .notiz }.count
        let unpassend = i.belege.filter { $0.passt == false }.count
        var v = basis + min(0.3, Double(passend) * 0.1) - Double(unpassend) * 0.25
        if i.jahr != nil { v += 0.05 }
        // 1 heisst bestaetigt; ohne Bestaetigung hoechstens 0,95
        return (min(0.95, max(0, v)) * 100).rounded() / 100
    }
}

enum ZuordnungsFehler: Error, CustomStringConvertible {
    case bestand(String)
    var description: String {
        switch self {
        case let .bestand(g): "Bestandsliste: \(g)"
        }
    }
}
