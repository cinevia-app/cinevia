import FilmhortProtokoll
import Foundation
import Logging
import Testing
@testable import filmhort_server

/// Schonung der Karte (Server-Sitzung 42, Auftrag 36 Punkt 3; docs/betrieb.md "Was der Pi schreibt"): Audit-Log
/// in Abschnitten mit Frist und Grenze, Wiedergabestaende gebuendelt, `zuletzt_benutzt` hoechstens stuendlich,
/// Zaehler `filmhort_schreib_*`.
@Suite("Was der Server schreibt", .timeLimit(.minutes(3)))
struct SchreibenTests {
    // MARK: Audit

    static func dateien(_ v: String) -> [String] { Posix.eintraege(v).filter { $0.hasPrefix("audit") }.sorted() }

    @Test func abschnittName() {
        let n = Audit.abschnittName(bis: 1_794_389_400, zeilen: 412)
        #expect(n == "audit-20261111T093000Z-412.jsonl", "\(n)")
        #expect(Audit.abschnitt(n, bytes: 7) == Audit.Abschnitt(name: n, bis: 1_794_389_400, zeilen: 412, bytes: 7))
        for falsch in ["audit.jsonl", "audit-20261111T093000Z.jsonl", "audit-2026-412.jsonl", "audit-20261111T093000Z-x.jsonl", "katalog-20261111T093000Z-1.jsonl"] {
            #expect(Audit.abschnitt(falsch, bytes: 0) == nil, "\(falsch)")
        }
        let g = Audit.Grenzen()
        #expect(g.tage == 90 && g.bytes == 50 << 20, "Vorgabe 90 Tage oder 50 MB")
        #expect(g.abschnittBytes == (50 << 20) / 16 && g.abschnittSekunden == 90 * 86400 / 12)
    }

    /// Nur anhaengen, nie umschreiben; ein voller Abschnitt wird umbenannt; ueber der Grenze faellt der aelteste weg.
    @Test func auditGrenzeNachGroesse() async throws {
        try await mitTempVerzeichnis { v in
            let pfad = v + "/audit.jsonl"
            let g = Audit.Grenzen(tage: 0, bytes: 256 << 10)   // Abschnitte zu 64 KiB, hoechstens 256 KiB
            let a = Audit(pfad: pfad, behalten: 50, grenzen: g)
            let text = String(repeating: "x", count: 900)
            let basis: Int64 = 1_794_000_000
            for i in 1...600 { a.schreiben("anfragegrenze", von: "tok-1", ziel: "n-\(i)", text, jetzt: basis + Int64(i)) }
            let d = Self.dateien(v)
            let b = a.belegung
            #expect(d.count >= 3 && d.first == "audit-" + d.first!.dropFirst(6), "\(d)")
            #expect(b.bytes <= g.bytes && b.bytes > g.bytes / 2, "belegt \(b.bytes) von \(g.bytes)")
            #expect(b.eintraege < 600 && b.eintraege >= 50, "die aeltesten Abschnitte sind weg: \(b.eintraege)")
            let summe = try d.reduce(0) { $0 + (try FileManager.default.attributesOfItem(atPath: v + "/" + $1)[.size] as? Int ?? 0) }
            #expect(Int64(summe) == b.bytes, "gezaehlt \(b.bytes), auf der Platte \(summe)")
            // jeder Abschnitt nennt seine Zeilen im Namen und ist hoechstens einen Eintrag ueber der Abschnittsgroesse
            for n in d where n != "audit.jsonl" {
                let ab = try #require(Audit.abschnitt(n, bytes: 0))
                let zeilen = try String(contentsOfFile: v + "/" + n, encoding: .utf8).split(separator: "\n").count
                #expect(zeilen == ab.zeilen && ab.zeilen > 0 && ab.zeilen < 80, "\(n): \(zeilen)")
                #expect(try FileManager.default.attributesOfItem(atPath: v + "/" + n)[.posixPermissions] as? Int == 0o600)
            }
            // Blaettern: die neuesten aus dem Speicher, aeltere aus den Abschnitten, bis zum aeltesten, den es noch gibt
            var alle: [String] = [], vor: Int?
            repeat {
                let s = a.seite(limit: 40, vor: vor)
                alle += s.eintraege.compactMap(\.ziel)
                vor = s.weiter
            } while vor != nil
            #expect(alle.count == b.eintraege && alle.first == "n-600", "\(alle.count) von \(b.eintraege)")
            #expect(alle == (0..<alle.count).map { "n-\(600 - $0)" }, "lueckenlos absteigend bis \(alle.last ?? "-")")
            // Neustart: derselbe Bestand, dieselben Seiten
            let neu = Audit(pfad: pfad, behalten: 50, grenzen: g)
            #expect(neu.belegung.eintraege == b.eintraege && neu.belegung.bytes == b.bytes)
            #expect(neu.eintraege(limit: 3).map(\.ziel) == ["n-600", "n-599", "n-598"])
            let tief = neu.seite(limit: 5, vor: neu.seite(limit: 60, vor: nil).weiter)
            #expect(tief.eintraege.map(\.ziel) == ["n-540", "n-539", "n-538", "n-537", "n-536"], "\(tief.eintraege.map(\.ziel))")
        }
    }

    /// Frist: Abschnitte, deren letzter Eintrag aelter ist als `tage`, fallen weg, auch ohne neuen Eintrag.
    @Test func auditFristNachTagen() async throws {
        try await mitTempVerzeichnis { v in
            let pfad = v + "/audit.jsonl"
            let g = Audit.Grenzen(tage: 90, bytes: 0)   // Abschnitt nach 7,5 Tagen
            let tag: Int64 = 86400, start: Int64 = 1_794_000_000
            let a = Audit(pfad: pfad, grenzen: g, jetzt: start)
            for t in 0..<120 { a.schreiben("sicherung", von: "server", "Tag \(t)", jetzt: start + Int64(t) * tag) }
            let abschnitte = Audit.abschnitte(in: v)
            #expect(abschnitte.count >= 10, "\(abschnitte.map(\.name))")
            // nichts ist aelter als 90 Tage plus ein Abschnitt, nichts Juengeres fehlt
            let texte = a.seite(limit: 500, vor: nil).eintraege.map(\.text)
            let aeltester = try #require(texte.last.flatMap { Int($0.dropFirst(4)) })
            #expect(texte.first == "Tag 119" && aeltester <= 119 - 90 && aeltester >= 119 - 90 - 8, "aeltester Eintrag: Tag \(aeltester)")
            #expect(texte.count == 119 - aeltester + 1, "lueckenlos")
            // ein Jahr spaeter, ohne neuen Eintrag: aufraeumen entfernt alle abgeschlossenen Abschnitte
            a.aufraeumen(jetzt: start + 500 * tag)
            #expect(Audit.abschnitte(in: v).isEmpty, "\(Self.dateien(v))")
            // eine Uhr, die nicht gestellt ist (1970), loescht nichts
            let b = Audit(pfad: v + "/zwei/audit.jsonl", grenzen: g, jetzt: 100)
            try FileManager.default.createDirectory(atPath: v + "/zwei", withIntermediateDirectories: true)
            for t in 0..<20 { b.schreiben("x", von: "server", "\(t)", jetzt: 100 + Int64(t) * 10 * tag) }
            #expect(b.belegung.eintraege == 20)
        }
    }

    /// Eine Datei der vorigen Fassung (bis 2000 Zeilen, ein Ringpuffer) laeuft als erster Abschnitt weiter.
    @Test func auditAlteDatei() async throws {
        try await mitTempVerzeichnis { v in
            let pfad = v + "/audit.jsonl"
            // Zeiten relativ zur Uhr: ein fester Zeitpunkt (frueher 06.11.2026) wird nach 7,5 Tagen (90 Tage / 12) selbst
            // ein Abschnitt, und der Test fiel ab dem 14.11.2026 (Server-Sitzung 60)
            let basis = Posix.jetzt - 3600
            let zeilen = (1...30).map { String(decoding: JSON.kodieren(AuditEintrag(zeit: Zeitformat.iso(basis + Int64($0)), art: "token_angelegt", von: "tok-1", ziel: "alt-\($0)", text: "x")), as: UTF8.self) }
            try (zeilen.joined(separator: "\n") + "\n").write(toFile: pfad, atomically: true, encoding: .utf8)
            let a = Audit(pfad: pfad, behalten: 10)
            #expect(a.belegung.eintraege == 30 && a.eintraege(limit: 2).map(\.ziel) == ["alt-30", "alt-29"])
            a.schreiben("token_angelegt", von: "tok-1", ziel: "neu-1", "x")
            let s = a.seite(limit: 100, vor: nil)
            #expect(s.eintraege.count == 31 && s.eintraege.first?.ziel == "neu-1" && s.eintraege.last?.ziel == "alt-1" && s.weiter == nil)
            #expect(Self.dateien(v) == ["audit.jsonl"], "klein und jung: kein Abschnitt")
        }
    }

    // MARK: Zaehler

    @Test func zieleUndProzess() {
        let z = Schreibzaehler()
        #expect(z.ziel(fuer: "/var/lib/filmhort/katalog.sqlite") == .quelle, "ohne Datenverzeichnis ist alles Quelle")
        z.datenverzeichnis("/var/lib/filmhort")
        #expect(z.ziel(fuer: "/var/lib/filmhort/aktualisierung/stand.json") == .stand)
        #expect(z.ziel(fuer: "/var/lib/filmhort/einstellungen.json") == .stand)
        #expect(z.ziel(fuer: "/var/lib/filmhort/bilder/tit-1-poster.jpg") == .ablage)
        #expect(z.ziel(fuer: "/var/lib/filmhort/untertitel/ab/x.index") == .ablage)
        #expect(z.ziel(fuer: "/var/lib/filmhort/sicherungen/2026-11-11/stand.json") == .sicherung)
        #expect(z.ziel(fuer: "/var/lib/filmhort/audit.jsonl") == .audit)
        #expect(z.ziel(fuer: "/srv/filmhort/Filme/Heat (1995).filmhort.json") == .quelle)
        #expect(z.ziel(fuer: "/var/lib/filmhort-anders/x") == .quelle)
        z.zaehlen(.stand, bytes: 100)
        z.datei("/var/lib/filmhort/aktualisierung/stand.json", bytes: 50)
        #expect(z.momentaufnahme()[.stand] == .init(bytes: 150, vorgaenge: 2))
        let io = "rchar: 323934931\nwchar: 323929600\nsyscr: 632687\nsyscw: 632675\nread_bytes: 0\nwrite_bytes: 323932160\ncancelled_write_bytes: 4096\n"
        #expect(Schreibzaehler.prozessBytes(io: io) == 323_928_064)
        #expect(Schreibzaehler.prozessBytes(io: "write_bytes: 5\ncancelled_write_bytes: 9\n") == 0)
        #expect(Schreibzaehler.prozessBytes(io: "kein Linux") == nil)
    }

    @Test func metrikenText() {
        var a = Messwerte.Abruf(version: "0.3.0", laufzeit: 10)
        a.schreiben = [.katalog: .init(bytes: 8192, vorgaenge: 2), .audit: .init(bytes: 300, vorgaenge: 2), .log: .init(bytes: 1000, vorgaenge: 12)]
        a.schreibenProzess = 123_456
        a.audit = (eintraege: 42, bytes: 6000, abschnitte: 2, grenzeBytes: 50 << 20, grenzeTage: 90)
        a.fortschritt = (ausstehend: 1, gemeldet: 360, laeufe: 60)
        let t = Messwerte.text(Messwerte.Stand(), a)
        for zeile in ["filmhort_schreib_bytes_total{ziel=\"katalog\"} 8192", "filmhort_schreib_bytes_total{ziel=\"audit\"} 300",
                      "filmhort_schreib_bytes_total{ziel=\"quelle\"} 0", "filmhort_schreib_vorgaenge_total{ziel=\"log\"} 12",
                      "filmhort_schreib_prozess_bytes_total 123456", "filmhort_schreib_fortschritt_gemeldet_total 360",
                      "filmhort_schreib_fortschritt_laeufe_total 60", "filmhort_schreib_fortschritt_ausstehend 1",
                      "filmhort_audit_eintraege 42", "filmhort_audit_bytes 6000", "filmhort_audit_abschnitte 2",
                      "filmhort_audit_grenze_bytes 52428800", "filmhort_audit_grenze_tage 90"] {
            #expect(t.contains(zeile + "\n"), "\(zeile) fehlt")
        }
        #expect(Schreibzaehler.Ziel.allCases.allSatisfy { t.contains("filmhort_schreib_bytes_total{ziel=\"\($0.rawValue)\"}") })
    }

    @Test func logZaehlt() {
        let vorher = Schreibzaehler.gemeinsam.momentaufnahme()[.log] ?? .init()
        var h = StreamLogHandler.standardError(label: "x")
        h.logLevel = .critical
        var z = ZaehlenderLogHandler(h, label: "test.schreiben")
        #expect(z.logLevel == .critical)
        z.logLevel = .info
        #expect(z.logLevel == .info && z.innen.logLevel == .info)
        let nachher = Schreibzaehler.gemeinsam.momentaufnahme()[.log] ?? .init()
        #expect(nachher.bytes >= vorher.bytes)
        let text = JournalLogHandler.zeilen(.info, "Hallo", [:])
        #expect(text == "<6>Hallo\n")
    }

    // MARK: Wiedergabestaende gebuendelt

    /// Titelnummern des Testservers.
    static func titel(_ u: HTTPTests.Umgebung) async throws -> [Int64] {
        let l = try JSON.dekodieren(Liste<TitelKurz>.self, try await HTTPTests.curl(u, "/api/v1/titel?limit=10").koerper)
        return l.eintraege.compactMap { Zugang.nummer($0.id, praefix: "tit-") }
    }

    /// Eine halbe Stunde Wiedergabe, alle zehn Sekunden ein Stand: mit Buendeln 26 Schreiblaeufe statt 180, und
    /// deutlich weniger Seiten in der Datenbank. Lesen sieht trotzdem immer den neuesten.
    @Test func fortschrittGebuendelt() async throws {
        try await HTTPTests.mitServer { u in
            let k = u.dienste.katalog
            let t = try #require(try await Self.titel(u).first)
            let profil = try k.wirksamesProfil(nil).nummer
            func lauf(sekunden: Double, ab: Int64) throws -> (laeufe: UInt64, seiten: UInt64) {
                k.fortschrittSichernSekunden = sekunden
                try k.fortschrittSichern()
                let (l0, s0) = (k.fortschrittStand.laeufe, k.db.geschrieben().seiten)
                for i in 0..<180 {
                    let zeit = ab + Int64(i) * 10
                    let e = try k.fortschrittSetzen(titel: t, profil: profil, FortschrittMeldung(position: Double(i) * 10, dauer: 7200, geaendertAm: Zeitformat.iso(zeit)),
                                                    geaendert: zeit, fassung: nil, geraet: nil, uhr: Double(zeit))
                    guard case let .gespeichert(f) = e else { Issue.record("\(e)"); break }
                    #expect(f.position == Double(i) * 10)
                    // der neueste Stand gilt sofort, auch wenn er noch nicht in der Datenbank steht
                    if i % 37 == 0 { #expect(try k.fortschritt(titel: t, profil: profil)?.position == Double(i) * 10) }
                }
                try k.fortschrittSichern()
                return (k.fortschrittStand.laeufe - l0, k.db.geschrieben().seiten - s0)
            }
            let sofort = try lauf(sekunden: 0, ab: 1_794_000_000)
            let gebuendelt = try lauf(sekunden: 60, ab: 1_794_010_000)
            #expect(sofort.laeufe == 180, "\(sofort)")
            // der Lauf faellt auf die Meldung, mit der der aelteste 60 s wartet: je sieben Meldungen einer
            #expect(gebuendelt.laeufe >= 25 && gebuendelt.laeufe <= 27, "etwa alle 70 s einer und der letzte: \(gebuendelt)")
            #expect(gebuendelt.seiten * 4 <= sofort.seiten, "Seiten sofort \(sofort.seiten), gebuendelt \(gebuendelt.seiten)")
            #expect(k.fortschrittStand.ausstehend == 0)
            #expect(try k.fortschritt(titel: t, profil: profil)?.position == 1790)
        }
    }

    @Test func fortschrittRegeln() async throws {
        try await HTTPTests.mitServer { u in
            let k = u.dienste.katalog
            k.fortschrittSichernSekunden = 60
            let titel = try await Self.titel(u)
            let a = try #require(titel.first), b = try #require(titel.dropFirst().first)
            let p = try k.wirksamesProfil(nil).nummer
            func setze(_ t: Int64, _ position: Double, _ zeit: Int64, gesehen: Bool? = nil, uhr: Double) throws -> Katalog.FortschrittSetzen {
                try k.fortschrittSetzen(titel: t, profil: p, FortschrittMeldung(position: position, dauer: 1000, gesehen: gesehen, geaendertAm: Zeitformat.iso(zeit)),
                                        geaendert: zeit, fassung: nil, geraet: nil, uhr: uhr)
            }
            let l0 = k.fortschrittStand.laeufe
            _ = try setze(a, 10, 100, uhr: 0)
            _ = try setze(b, 20, 100, uhr: 5)
            _ = try setze(a, 30, 110, uhr: 10)
            #expect(k.fortschrittStand.ausstehend == 2 && k.fortschrittStand.laeufe == l0, "zwei Titel warten, nichts geschrieben")
            // ein aelterer Stand verliert gegen den ausstehenden
            guard case let .veraltet(x) = try setze(a, 5, 105, uhr: 11) else { Issue.record("aelterer Stand angenommen"); return }
            #expect(x.position == 30)
            // der Takt schreibt erst, wenn der aelteste 60 s wartet
            #expect(try k.fortschrittSichern(wennFaellig: true, uhr: 59) == 0)
            #expect(try k.fortschrittSichern(wennFaellig: true, uhr: 60) == 2)
            #expect(k.fortschrittStand.ausstehend == 0 && k.fortschrittStand.laeufe == l0 + 1)
            // gesehen wechselt: sofort in die Datenbank
            _ = try setze(a, 40, 120, uhr: 70)
            #expect(k.fortschrittStand.ausstehend == 1)
            _ = try setze(a, 990, 130, gesehen: true, uhr: 75)
            #expect(k.fortschrittStand.ausstehend == 0 && k.fortschrittStand.laeufe == l0 + 2)
            // die Liste liest die Tabelle: was aussteht, steht vorher darin (Vorarbeit der Datenbank)
            _ = try setze(b, 500, 140, uhr: 80)
            #expect(k.fortschrittStand.ausstehend == 1)
            let liste = try k.fortschritte(gesehen: nil, profil: p, limit: 10, ab: 0)
            #expect(liste.eintraege.first { $0.titelId == "tit-\(b)" }?.position == 500 && k.fortschrittStand.ausstehend == 0)
            _ = try setze(b, 510, 150, uhr: 90)
            #expect(k.fortschrittStand.ausstehend == 1)
            // Loeschen nimmt auch den ausstehenden weg
            #expect(try k.fortschrittLoeschen(titel: b, profil: p))
            #expect(try k.fortschritt(titel: b, profil: p) == nil && k.fortschrittStand.ausstehend == 0)
            // vor dem Ende (SIGTERM) und vor einer Sicherung: alles Ausstehende in die Datenbank
            _ = try setze(a, 995, 160, gesehen: true, uhr: 100)
            #expect(k.fortschrittStand.ausstehend == 1)
            #expect(try k.fortschrittSichern() == 1 && k.fortschrittStand.ausstehend == 0)
        }
    }

    /// Ueber HTTP: gemeldete Staende sind sofort lesbar; die Metriken zeigen Meldungen, Laeufe und Schreibziele.
    @Test func fortschrittUndMetrikenUeberHTTP() async throws {
        try await HTTPTests.mitServer(anpassen: { d, v in
            d.katalog.fortschrittSichernSekunden = 60
            d.audit = Audit(pfad: v + "/audit.jsonl")
        }) { u in
            let titel = try #require(try JSON.dekodieren(Liste<TitelKurz>.self, try await HTTPTests.curl(u, "/api/v1/titel?limit=1").koerper).eintraege.first)
            for i in 1...5 {
                let koerper = #"{"position":\#(i * 10),"dauer":3000,"geaendert_am":"\#(Zeitformat.iso(Posix.jetzt + Int64(i)))"}"#
                let r = try await HTTPTests.curl(u, "/api/v1/fortschritt/\(titel.id)", ["-X", "PUT", "-H", "content-type: application/json", "-d", koerper])
                #expect(r.status == 200, "\(String(decoding: r.koerper, as: UTF8.self))")
            }
            let f = try JSON.dekodieren(Fortschritt.self, try await HTTPTests.curl(u, "/api/v1/fortschritt/\(titel.id)").koerper)
            #expect(f.position == 50)
            u.dienste.audit.schreiben("token_angelegt", von: "test", "fuer die Metriken")
            let m = String(decoding: try await HTTPTests.curl(u, "/api/v1/metrics").koerper, as: UTF8.self)
            func wert(_ name: String) -> Int? { m.split(separator: "\n").first { $0.hasPrefix(name + " ") }.flatMap { Int($0.dropFirst(name.count + 1)) } }
            #expect(wert("filmhort_schreib_fortschritt_gemeldet_total") == 5 && wert("filmhort_schreib_fortschritt_laeufe_total") == 0
                && wert("filmhort_schreib_fortschritt_ausstehend") == 1, "\(m.split(separator: "\n").filter { $0.contains("fortschritt") })")
            #expect((wert("filmhort_schreib_bytes_total{ziel=\"katalog\"}") ?? 0) > 0 && (wert("filmhort_schreib_bytes_total{ziel=\"zugang\"}") ?? 0) > 0)
            #expect(wert("filmhort_audit_eintraege") == 1 && (wert("filmhort_audit_bytes") ?? 0) > 50 && wert("filmhort_audit_grenze_tage") == 90)
            // die Liste "Weiterschauen" zeigt den Stand und schreibt ihn dabei
            let l = try JSON.dekodieren(Liste<Fortschritt>.self, try await HTTPTests.curl(u, "/api/v1/fortschritt").koerper)
            #expect(l.eintraege.first?.position == 50 && u.dienste.katalog.fortschrittStand.ausstehend == 0)
        }
    }

    // MARK: Einlesen ohne Aenderung

    /// Ein Einlesen, das nichts zu aendern findet, schreibt nichts in die Datenbank (frueher: jede Zeile der Tabelle
    /// `datei` bei jedem Lauf, alle zehn Minuten). Jede Aenderung laeuft wie immer.
    @Test func einlesenOhneAenderungSchreibtNichts() async throws {
        try await HTTPTests.mitServer { u in
            let k = u.dienste.katalog
            let quelle = u.basis + "/quelle"
            let quellen = Katalog.quellen(aus: [quelle])
            func titel() async throws -> Titel {
                let erster = try #require(try JSON.dekodieren(Liste<TitelKurz>.self, try await HTTPTests.curl(u, "/api/v1/titel?limit=1").koerper).eintraege.first)
                return try JSON.dekodieren(Titel.self, try await HTTPTests.curl(u, "/api/v1/titel/\(erster.id)").koerper)
            }
            _ = try await k.einlesen(quellen)   // was der erste Lauf nach dem Start noch nachzieht
            let vorher = try await titel()
            let seiten = k.db.geschrieben().seiten, ohne = k.db.mitSperre { k.einlesenOhneSchreiben }
            try await Task.sleep(for: .milliseconds(1100))
            var e = try await k.einlesen(quellen)
            #expect(e.gesamt == 3 && e.neu == 0 && e.geaendert == 0 && e.entfernt == 0, "\(e)")
            e = try await k.einlesen(quellen)
            #expect(k.db.geschrieben().seiten == seiten, "zwei Laeufe ohne Aenderung: \(k.db.geschrieben().seiten - seiten) Seiten geschrieben")
            #expect(k.db.mitSperre { k.einlesenOhneSchreiben } == ohne + 2)
            // `zuletzt_gesehen` nennt trotzdem den letzten Lauf
            let nachher = try await titel()
            let alt = try #require(vorher.fassungen.first?.speicherorte.first?.zuletztGesehen.flatMap(Zeitformat.ausISO))
            let neu = try #require(nachher.fassungen.first?.speicherorte.first?.zuletztGesehen.flatMap(Zeitformat.ausISO))
            #expect(neu > alt, "zuletzt_gesehen \(alt) -> \(neu)")
            #expect(nachher.id == vorher.id && nachher.fassungen.map(\.id) == vorher.fassungen.map(\.id))
            // geaendert: wie immer
            try schreibe(quelle + "/klein.mkv", (0..<1200).map { UInt8($0 % 251) })
            e = try await k.einlesen(quellen)
            #expect(e.geaendert == 1 && k.db.geschrieben().seiten > seiten, "\(e)")
            // neu und entfernt: wie immer
            try schreibe(quelle + "/dazu.mkv", [1, 2, 3])
            e = try await k.einlesen(quellen)
            #expect(e.neu == 1 && e.gesamt == 4, "\(e)")
            try FileManager.default.removeItem(atPath: quelle + "/dazu.mkv")
            e = try await k.einlesen(quellen)
            #expect(e.entfernt == 1 && e.gesamt == 3, "\(e)")
            // und danach wieder ohne Schreiben
            let s2 = k.db.geschrieben().seiten
            _ = try await k.einlesen(quellen)
            e = try await k.einlesen(quellen)
            #expect(e.gesamt == 3 && k.db.geschrieben().seiten == s2, "nach den Aenderungen: \(k.db.geschrieben().seiten - s2) Seiten")
            // nur ein Unterordner, in dem nichts liegt: nichts geaendert, nichts geschrieben
            try FileManager.default.createDirectory(atPath: quelle + "/leer", withIntermediateDirectories: true)
            let s3 = k.db.geschrieben().seiten
            _ = try await k.einlesen(quellen, nur: try #require(quellen.first), unterordner: "leer")
            #expect(k.db.geschrieben().seiten == s3)
        }
    }

    // MARK: Token zuletzt benutzt

    /// Im Speicher auf die Minute genau, in der Datenbank hoechstens einmal je Stunde.
    @Test func tokenZuletztBenutztStuendlich() async throws {
        try await mitTempVerzeichnis { v in
            let z = try Zugang(pfad: v + "/zugang.sqlite")
            let (t, geheimnis) = try z.anlegen(name: "Umwandler", rechte: [.lesen], jetzt: 1000)
            func aufPlatte() throws -> Int64? { try Zugang(pfad: v + "/zugang.sqlite").tokens().first { $0.nummer == t.nummer }?.zuletztBenutzt }
            #expect(try z.pruefen(geheimnis, jetzt: 2000)?.zuletztBenutzt == 2000)
            #expect(try aufPlatte() == 2000, "die erste Benutzung steht gleich da")
            let seiten = z.db.geschrieben().seiten
            // eine Stunde lang jede Minute eine Anfrage (ein Umwandler fragt staendig)
            for m in 1..<60 { #expect(try z.pruefen(geheimnis, jetzt: 2000 + Int64(m) * 61)?.zuletztBenutzt == 2000 + Int64(m) * 61) }
            #expect(z.db.geschrieben().seiten == seiten, "keine Seite geschrieben in der Stunde")
            #expect(try aufPlatte() == 2000)
            #expect(try z.tokens().first { $0.nummer == t.nummer }?.zuletztBenutzt == 2000 + 59 * 61, "die Liste zeigt den genauen Wert")
            // nach einer Stunde wieder einmal
            #expect(try z.pruefen(geheimnis, jetzt: 2000 + 3600 + 61)?.zuletztBenutzt == 5661)
            #expect(try aufPlatte() == 5661 && z.db.geschrieben().seiten > seiten)
        }
    }
}
