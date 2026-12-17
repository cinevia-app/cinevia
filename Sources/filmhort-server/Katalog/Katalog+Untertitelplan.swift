import FilmhortProtokoll

/// Untertitel nachts von selbst erkennen (Server-Sitzung 59, Owner 13.11.2026): im Nachtfenster legt der Server
/// `untertitel_erkennen` fuer Bildspuren (PGS, VobSub) selbst an, ohne Zutun des Nutzers; der Umwandler erkennt sie mit
/// tesseract (nie der Server). Abschaltbar mit `untertitel_automatisch` in den Einstellungen (Standard an), je Nacht
/// hoechstens `untertitel_je_tag` (Standard 30, bis Server-Sitzung 64 10).
///
/// - Fenster: `umwandlung_nachtfenster`, ohne eines 01:00 bis 06:00. Nur darin legt der Server an, und nur darin
///   vergibt er die selbst angelegten (`parameter.automatisch: true`); von Hand angelegte gehen wie bisher jederzeit.
/// - Nur, wenn sich in den letzten 15 Minuten ein Umwandler gemeldet hat, der `untertitel_erkennen` kann (sonst
///   blieben die Auftraege liegen und zaehlten trotzdem gegen die Grenze).
/// - Welche Spuren: je Fassung, die selbst eine Datei ist (nicht in einem Abbild), und je Sprache aus
///   `untertitelSprachen` (Konfiguration, Standard ger, eng) die erste Bildspur, die weder erzwungen ist noch eine
///   Spur fuer Hoergeschaedigte; nicht, wenn es in dieser Sprache schon eine Textspur gibt (eingebettet oder als Datei
///   daneben, auch eine erkannte; erzwungene zaehlen nicht), und nie zweimal (irgendein Auftrag fuer diese Fassung und
///   Spur, gleich mit welchem Ausgang: ein abgebrochener oder gescheiterter kommt nicht von selbst wieder).
/// - Zwangsuntertitel (Server-Sitzung 71, Owner 26.11.2026): hat der Server das Ergebnis der ersten Spur als erzwungen
///   abgelegt (`ergebnis.erzwungen`, weniger als 4 Eintraege je zwei Minuten), ist die Sprache nicht versorgt und die
///   zweite Bildspur der Sprache ist dran; hoechstens diese eine weitere je Sprache und Fassung.
/// - Reihenfolge: zuerst der Sehverlauf (Titel mit Fortschritt in irgendeinem Profil, zuletzt geschaut zuerst; Folgen
///   einer angefangenen Serie in Spielreihenfolge), dann die Merkliste (zuletzt gemerkt zuerst), dann alles (neuere
///   Titel zuerst, dann nach Anlage).
extension Katalog {
    static let untertitelFensterStandard = "01:00-06:00"
    static let untertitelJeTagStandard = 30
    static let untertitelSprachenStandard = ["ger", "eng"]

    /// Fenster, in dem der Server anlegt und vergibt. Ohne Sperre.
    var untertitelFenster: Nachtfenster { umwandlungNachtfenster ?? Nachtfenster(Self.untertitelFensterStandard)! }

    struct UntertitelVorschlag: Sendable, Equatable {
        var titel: Int64
        var fassung: Int64
        var spur: Int
        var sprache: String
        var pfad: String
    }

    /// Ist `a` vom Server selbst angelegt (nur im Fenster vergeben)?
    static func automatisch(_ parameter: [String: JSONWert]?) -> Bool { parameter?["automatisch"] == .bool(true) }

    /// Die Bildspur einer Fassung, die in Frage kommt, je Sprache. `vergeben`: Spuren dieser Fassung mit einem Auftrag,
    /// `erzwungen`: davon die fertigen, deren Ergebnis als erzwungen abgelegt wurde. Eingebettete Textspuren versorgen
    /// eine Sprache, erzwungene nicht.
    static func erkennbareSpuren(_ technik: Technik, sprachen: [String], vergeben: Set<Int>, erzwungen: Set<Int> = []) -> [(spur: Int, sprache: String)] {
        guard ![.iso, .img].contains(technik.container) else { return [] }
        let bild: Set<UntertitelFormat> = [.pgs, .vobsub]
        let text = Set(technik.untertitel.filter { !bild.contains($0.format) && $0.erzwungen != true }.compactMap(\.sprache))
        var r: [(Int, String)] = []
        for sprache in sprachen where !text.contains(sprache) {
            let kandidaten = technik.untertitel.filter { bild.contains($0.format) && $0.sprache == sprache && $0.erzwungen != true && $0.sdh != true }
            guard let erste = kandidaten.first else { continue }
            if !vergeben.contains(erste.spur) {
                r.append((erste.spur, sprache))
            } else if erzwungen.contains(erste.spur), kandidaten.count > 1, !vergeben.contains(kandidaten[1].spur) {
                // die erste war nur Einblendungen: die zweite (meist die volle Spur); nie eine dritte
                r.append((kandidaten[1].spur, sprache))
            }
            // sonst keine weitere dieser Sprache (die zweite ist meist Kommentar oder SDH)
        }
        return r
    }

    /// Ohne Sperre. Titel in der Reihenfolge der Erkennung: Sehverlauf, Merkliste, Rest.
    func untertitelReihenfolge() throws -> [Int64] {
        let zeilen = try zeilen()
        func serie(_ z: TitelZeile) -> String? { z.identitaet.serie.map(Self.serienKennung) }
        var geschaut: [Int64: Int64] = [:], serieGeschaut: [String: Int64] = [:], gemerkt: [Int64: Int64] = [:]
        let nachId = Dictionary(zeilen.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let f = try db.anweisung("SELECT titel, max(geaendert) FROM fortschritt GROUP BY titel", ohneVorarbeit: true)
        while try f.zeile() {
            geschaut[f.zahl(0)] = f.zahl(1)
            if let z = nachId[f.zahl(0)], let k = serie(z) { serieGeschaut[k] = max(serieGeschaut[k] ?? 0, f.zahl(1)) }
        }
        let m = try db.anweisung("SELECT titel, max(hinzugefuegt) FROM liste_eintrag WHERE liste = ? GROUP BY titel")
        m.binde(1, Listen.merkliste)
        while try m.zeile() { gemerkt[m.zahl(0)] = m.zahl(1) }
        typealias Schluessel = (gruppe: Int, zeit: Int64, serie: String, staffel: Int, folge: Int, jahr: Int, id: Int64)
        func schluessel(_ z: TitelZeile) -> Schluessel {
            let s = z.identitaet.serie, k = serie(z)
            if let k, let g = serieGeschaut[k] { return (0, g, k, s?.staffel ?? 0, s?.folge ?? 0, 0, z.id) }
            if let g = geschaut[z.id] { return (0, g, "", 0, 0, 0, z.id) }
            if let g = gemerkt[z.id] { return (1, g, k ?? "", s?.staffel ?? 0, s?.folge ?? 0, 0, z.id) }
            return (2, 0, k ?? "", s?.staffel ?? 0, s?.folge ?? 0, z.identitaet.jahr ?? Int.min, z.id)
        }
        let schl = Dictionary(zeilen.map { ($0.id, schluessel($0)) }, uniquingKeysWith: { a, _ in a })
        return zeilen.map(\.id).sorted { x, y in
            let a = schl[x]!, b = schl[y]!
            if a.gruppe != b.gruppe { return a.gruppe < b.gruppe }
            if a.zeit != b.zeit { return a.zeit > b.zeit }
            if a.jahr != b.jahr { return a.jahr > b.jahr }
            return (a.serie, a.staffel, a.folge, a.id) < (b.serie, b.staffel, b.folge, b.id)
        }
    }

    /// Bis zu `hoechstens` Spuren, die der Server jetzt erkennen lassen wuerde, in dieser Reihenfolge. Liest die Ordner
    /// der Kandidaten (Untertiteldateien daneben) ausserhalb der Sperre.
    func untertitelVorschlaege(hoechstens: Int) throws -> [UntertitelVorschlag] {
        guard hoechstens > 0 else { return [] }
        let (reihe, fassungen, vergeben, erzwungen, sprachen) = try db.mitSperre { () throws -> ([Int64], [Int64: [(Int64, Technik, String)]], [Int64: Set<Int>], [Int64: Set<Int>], [String]) in
            var fassungen: [Int64: [(Int64, Technik, String)]] = [:]
            let s = try db.anweisung("""
                SELECT f.id, f.titel, f.technik, d.quelle, d.pfad FROM fassung f JOIN datei d ON d.id = f.ort
                WHERE d.fehlt IS NULL AND d.doppel_von IS NULL AND (f.technik LIKE '%"pgs"%' OR f.technik LIKE '%"vobsub"%') ORDER BY f.id
                """)
            while try s.zeile() {
                guard let t = try? Self.ausJSON(Technik.self, s.text(2)) else { continue }
                fassungen[s.zahl(1), default: []].append((s.zahl(0), t, s.text(3) + "/" + s.text(4)))
            }
            var vergeben: [Int64: Set<Int>] = [:], erzwungen: [Int64: Set<Int>] = [:]
            let a = try db.anweisung("""
                SELECT fassung, json_extract(anlage, '$.parameter.spur'), status = 'fertig' AND json_extract(ergebnis_info, '$.erzwungen') = 1
                FROM auftrag WHERE art = 'untertitel_erkennen'
                """)
            while try a.zeile() {
                guard let n = a.zahlOderNil(1) else { continue }
                vergeben[a.zahl(0), default: []].insert(Int(n))
                if a.zahlOderNil(2) == 1 { erzwungen[a.zahl(0), default: []].insert(Int(n)) }
            }
            return (fassungen.isEmpty ? [] : try untertitelReihenfolge(), fassungen, vergeben, erzwungen, untertitelSprachen)
        }
        var r: [UntertitelVorschlag] = [], ordner: [String: [String]] = [:]
        for t in reihe {
            for (f, technik, pfad) in fassungen[t] ?? [] {
                let spuren = Self.erkennbareSpuren(technik, sprachen: sprachen, vergeben: vergeben[f] ?? [], erzwungen: erzwungen[f] ?? [])
                guard !spuren.isEmpty else { continue }
                // Textdateien daneben (auch schon erkannte): diese Sprache ist versorgt; erzwungene nicht
                let o = Posix.elternordner(pfad)
                if ordner[o] == nil { ordner[o] = Posix.eintraege(o) }
                let daneben = Set(Untertiteldateien.finden(video: pfad, eintraege: ordner[o]).filter { !$0.erzwungen }.compactMap(\.sprache))
                for s in spuren where !daneben.contains(s.sprache) {
                    r.append(UntertitelVorschlag(titel: t, fassung: f, spur: s.spur, sprache: s.sprache, pfad: pfad))
                    if r.count >= hoechstens { return r }
                }
            }
        }
        return r
    }

    /// Selbst angelegte `untertitel_erkennen` seit `seit`.
    func untertitelAutomatischAngelegt(seit: Int64) throws -> Int {
        let s = try db.anweisung("SELECT count(*) FROM auftrag WHERE art = 'untertitel_erkennen' AND angelegt >= ? AND json_extract(anlage, '$.parameter.automatisch') = 1")
        s.binde(1, seit)
        _ = try s.zeile()
        return Int(s.zahl(0))
    }

    /// Ein Schritt des Planers (alle paar Minuten): im Fenster, mit Umwandler, bis zur Grenze der Nacht anlegen. Liefert
    /// die neuen Auftraege und je abgelehnter Spur einen Satz fuers Log; ausserhalb, ausgeschaltet oder ohne Umwandler nichts.
    func untertitelPlanen(jetzt: Int64) throws -> (neu: [Auftrag], fehler: [String]) {
        let (an, fenster, grenze) = db.mitSperre { (untertitelAutomatisch, untertitelFenster, untertitelJeTag) }
        guard an, fenster.enthaelt(Nachtfenster.minute(jetzt)) else { return ([], []) }
        guard umwandlermeldungen.aktuelle(jetzt: jetzt).contains(where: { $0.arten.contains(.untertitelErkennen) }) else { return ([], []) }
        let schon = try db.mitSperre { try untertitelAutomatischAngelegt(seit: Nachtfenster.tagesbeginn(jetzt, fenster)) }
        let rest = grenze.map { $0 - schon } ?? Self.untertitelJeLaufHoechstens
        guard rest > 0 else { return ([], []) }
        var neu: [Auftrag] = [], fehler: [String] = []
        for v in try untertitelVorschlaege(hoechstens: min(rest, Self.untertitelJeLaufHoechstens)) {
            let anlage = AuftragAnlage(art: .untertitelErkennen, dateiId: Self.dateiKennung(v.fassung), parameter: ["spur": .ganz(v.spur)])
            do {
                let (a, istNeu) = try auftragAnlegen(anlage, jetzt: jetzt, automatisch: true)
                if istNeu { neu.append(a) }
            } catch {
                // eine Spur, die nicht geht, haelt die anderen nicht auf (sie kommt im naechsten Schritt wieder, also nur ins Log)
                fehler.append("\(Self.dateiKennung(v.fassung)) Spur \(v.spur): \(error)")
            }
        }
        return (neu, fehler)
    }

    /// Hoechstens so viele je Schritt, auch ohne Grenze je Nacht (der naechste Schritt nimmt die naechsten).
    static let untertitelJeLaufHoechstens = 50

    /// `GET/PATCH /einstellungen` (Einstellungsablage) setzt die Werte zur Laufzeit.
    func untertitelEinstellen(automatisch: Bool, jeTag: Int?) {
        db.mitSperre {
            untertitelAutomatisch = automatisch
            untertitelJeTag = jeTag
        }
    }
}
