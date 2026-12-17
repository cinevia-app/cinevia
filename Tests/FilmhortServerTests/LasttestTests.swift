import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_server

/// Lasttest mit synthetischem Katalog (offen.md 56): 10.000 Titel (9.000 Filme, 50 Serien mit je 20
/// Folgen) als leere Dateien, Metadaten mit Genres und FSK direkt in die Tabelle. Misst Einlesen,
/// /titel (Seite, Suche, Filter, Sortierung), /serien, /serien/{id}/folgen, /genres ueber HTTP (curl
/// mit einer Verbindung, `time_total` je Anfrage) und schreibt die Werte nach
/// `<tmp>/filmhort-lasttest.txt`. Nur mit `FILMHORT_LAST=1` (dauert etwa eine Minute).
@Suite("Lasttest (FILMHORT_LAST=1)", .serialized, .timeLimit(.minutes(15)),
       .enabled(if: ProcessInfo.processInfo.environment["FILMHORT_LAST"] == "1"))
struct LasttestTests {
    static let filme = Int(ProcessInfo.processInfo.environment["FILMHORT_LAST_FILME"] ?? "") ?? 9000
    static let serien = 50, folgen = 20
    static let genres = [("Q130232", "Filmdrama", "drama film"), ("Q471839", "Science-Fiction-Film", "science fiction film"),
                         ("Q157443", "Filmkomoedie", "comedy film"), ("Q2484376", "Thriller", "thriller film"),
                         ("Q200092", "Horrorfilm", "horror film"), ("Q188473", "Actionfilm", "action film"),
                         ("Q959790", "Kriminalfilm", "crime film"), ("Q93204", "Dokumentarfilm", "documentary film")]
    static let woerter = ["Schatten", "Nacht", "Stadt", "Reise", "Meer", "Licht", "Winter", "Feuer", "Spiegel", "Garten",
                          "Zeit", "Traum", "Wolf", "Stern", "Brücke", "Insel"]

    /// Dateien anlegen (leer; der Inhalt spielt fuer Katalog und Listen keine Rolle).
    static func quelle(_ q: String) throws {
        let fm = FileManager.default
        for i in 0..<filme {
            let name = "\(woerter[i % woerter.count]) \(woerter[(i / 7) % woerter.count]) \(i) (\(1950 + i % 75)).mkv"
            let ordner = q + "/filme/\(i / 500)"
            if i % 500 == 0 { try fm.createDirectory(atPath: ordner, withIntermediateDirectories: true) }
            fm.createFile(atPath: ordner + "/" + name, contents: nil)
            // je Datei eine eigene Groesse (duenn): die Umzugserkennung sucht Kandidaten je Groesse
            _ = truncate(ordner + "/" + name, off_t(1000 + i))
        }
        // Eine Datei mit Inhalt fuer die Mediensperre (Range-Anfragen)
        fm.createFile(atPath: q + "/filme/Messfilm (2001).mkv", contents: Data(repeating: 7, count: 1 << 20))
        for s in 0..<serien {
            let ordner = q + "/serien/Serie \(s)"
            try fm.createDirectory(atPath: ordner, withIntermediateDirectories: true)
            for f in 0..<folgen {
                let pfad = ordner + "/Serie \(s) - S\(f / 10 + 1 < 10 ? "0" : "")\(f / 10 + 1)E\(f % 10 + 1 < 10 ? "0" : "")\(f % 10 + 1) - Folge \(f + 1).mkv"
                fm.createFile(atPath: pfad, contents: nil)
                _ = truncate(pfad, off_t(100_000 + s * 100 + f))
            }
        }
    }

    /// Metadaten fuer jeden Titel: zwei Genres, FSK, Laufzeit, Beschreibung, Besetzung.
    static func metadaten(_ k: Katalog) throws -> Int {
        let ids = try k.db.mitSperre { () throws -> [Int64] in
            let s = try k.db.anweisung("SELECT id FROM titel ORDER BY id")
            var r: [Int64] = []
            while try s.zeile() { r.append(s.zahl(0)) }
            return r
        }
        let fsk = [0, 6, 12, 16, 18]
        try k.db.mitSperre {
            try k.db.transaktion {
                let s = try k.db.anweisung("INSERT OR REPLACE INTO metadaten (titel, stand, daten, geholt) VALUES (?, ?, ?, ?)")
                for (n, id) in ids.enumerated() {
                    var m = Metadatensatz()
                    for g in [genres[n % genres.count], genres[(n / 3) % genres.count]] where !m.genres.contains(where: { $0.id == g.0 }) {
                        m.genres.append(.init(id: g.0, name: ["de": g.1, "en": g.2]))
                    }
                    m.fsk = fsk[n % fsk.count]
                    m.laufzeit = Double(4800 + (n * 37) % 4000)
                    // Texte und Besetzung in realistischer Laenge (Suche, Server-Sitzung 30): gut 30 Woerter je
                    // Sprache, zehn Namen, viele verschiedene Woerter im Katalog
                    let satz = (0..<12).map { i in woerter[(n + i * 5) % woerter.count] + "\((n * 31 + i * 17) % 997)" }.joined(separator: " ")
                    m.beschreibung = ["de": "Ein Film ueber \(woerter[n % woerter.count]) und \(woerter[(n + 3) % woerter.count]): \(satz).",
                                      "en": "A film about things and \(satz)."]
                    m.inhalt = ["de": "Handlung mit \(satz) und Wendung \(n % 211)."]
                    m.besetzung = ["Darsteller \(n % 300)", "Darstellerin \((n * 7) % 300)"]
                        + (0..<8).map { i in "Vorname\((n + i) % 50) Nachname\((n * 13 + i * 101) % 4999)" }
                    m.regie = ["Regie \(n % 120)"]
                    s.zuruecksetzen()
                    s.binde(1, id); s.binde(2, "last"); s.binde(3, try Katalog.json(m)); s.binde(4, Posix.jetzt)
                    try s.fertig()
                }
            }
        }
        k.vergessen()
        return ids.count
    }

    struct Messung { var name: String; var pfad: String; var zeiten: [Double] }

    /// Mehrere Anfragen ueber eine Verbindung; `time_total` je Anfrage in ms.
    static func miss(_ u: HTTPTests.Umgebung, _ pfad: String, mal: Int = 15, token: String? = nil, extra: [String] = [],
                     status: String = "200") async throws -> [Double] {
        let token = token ?? u.token
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        let ausgabe = Pipe()
        p.standardOutput = ausgabe
        var arg = ["-s", "--http1.1", "-k", "--pinnedpubkey", "sha256//\(u.pin)", "-H", "Authorization: Bearer \(token)"]
        for i in 0..<mal {
            if i > 0 { arg.append("--next") ; arg += ["-s", "--http1.1", "-k", "-H", "Authorization: Bearer \(token)"] }
            arg += extra + ["-o", "/dev/null", "-w", "%{http_code} %{time_total}\\n", u.url(pfad)]
        }
        p.arguments = arg
        try p.run()
        let daten = ausgabe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let zeilen = String(decoding: daten, as: UTF8.self).split(separator: "\n")
        #expect(zeilen.count == mal, "\(pfad)")
        return zeilen.compactMap { z in
            let t = z.split(separator: " ")
            #expect(t.first.map(String.init) == status, "\(pfad): \(z)")
            return t.count == 2 ? Double(t[1]).map { $0 * 1000 } : nil
        }
    }

    static func zeile(_ m: Messung) -> String {
        let s = m.zeiten.sorted()
        func q(_ p: Double) -> Double { s.isEmpty ? 0 : s[min(s.count - 1, Int(Double(s.count - 1) * p))] }
        let rund = { (x: Double) in String(Int(x.rounded())) }
        return "\(m.name.padding(toLength: 34, withPad: " ", startingAt: 0)) erste \(rund(m.zeiten.first ?? 0)) ms, median \(rund(q(0.5))) ms, p90 \(rund(q(0.9))) ms, max \(rund(s.last ?? 0)) ms   \(m.pfad)"
    }

    /// Wohin die Zeit beim kalten Aufbau der Titelliste geht (im Prozess, ohne HTTP).
    static func aufbau(_ k: Katalog) throws -> [String] {
        func ms(_ t0: Date) -> Int { Int(Date().timeIntervalSince(t0) * 1000) }
        var r: [String] = ["Kalter Aufbau der Titelliste im Prozess:"]
        var t0 = Date()
        k.vergessen()
        _ = try k.db.mitSperre { try k.zeilen() }
        r.append("  zeilen() gesamt: \(ms(t0)) ms")
        t0 = Date()
        let n = try k.db.mitSperre { () throws -> Int in
            let s = try k.db.anweisung("SELECT identitaet FROM titel")
            var n = 0
            while try s.zeile() { _ = try Katalog.ausJSON(Identitaet.self, s.text(0)); n += 1 }
            return n
        }
        r.append("  davon Identitaeten lesen (\(n) JSON): \(ms(t0)) ms")
        t0 = Date()
        let m = try k.db.mitSperre { try k.alleMetadaten() }
        r.append("  davon Metadaten lesen (\(m.count) JSON): \(ms(t0)) ms")
        t0 = Date()
        var w = 0
        for x in m.values { w += Set(x.suchtexte.flatMap(Suche.woerter)).count }
        r.append("  davon Suchwoerter aus Metadaten (\(w)): \(ms(t0)) ms")
        t0 = Date()
        let formen = m.values.map { x in
            Titelsuche.Suchform(titel: "Ein Titel", folgentitel: x.folgentitel.values.first, besetzung: x.besetzung, regie: x.regie,
                                inhalt: Array(x.beschreibung.values) + Array(x.inhalt.values))
        }
        r.append("  davon Normalform der Suche (\(formen.count)): \(ms(t0)) ms")
        t0 = Date()
        _ = try k.db.mitSperre { try k.filmzeilen() }
        r.append("filmzeilen() aus der Tabelle (Einlesen): \(ms(t0)) ms")
        t0 = Date()
        _ = try k.db.mitSperre { try k.filmzeilen(ausSpeicher: true) }
        r.append("filmzeilen() aus der Titelliste (/pruefen): \(ms(t0)) ms")
        t0 = Date()
        _ = try k.gleicheFilmeListe()
        r.append("gleicheFilmeListe(): \(ms(t0)) ms")
        return r
    }

    /// Suche im Prozess ohne HTTP (Server-Sitzung 30): je Fall 15 Laeufe ueber den warmen Titelspeicher,
    /// Median unter 50 ms bei 10.000 Titeln. Auch Faelle ohne Treffer (jeder Titel wird ganz verglichen)
    /// und mit Tippfehlern (teuerster Vergleich).
    static func suchzeiten(_ k: Katalog) throws -> [String] {
        let faelle: [(String, String)] = [
            ("ein Wort", "spiegel"), ("Anfang beim Tippen", "spi"), ("Umlaut", "brücke"), ("Umlaut als ae", "bruecke"),
            ("Tippfehler", "spigel"), ("zwei Woerter + Jahr", "winter stern 1980"), ("Besetzung", "darstellerin 42"),
            ("Besetzung mit Tippfehler", "nachnme4711"), ("Inhalt", "wendung"), ("ohne Treffer", "qqqqxyz"),
            ("vier Woerter ohne Treffer", "nacht stadt reise zzzz"), ("Folge", "serie 7 s02e03"),
            ("zusammengeschrieben", "nachtschatten"), ("zusammen mit Tippfehler", "nachtschaten"),
        ]
        _ = try k.titelSuchen(suche: "warm", status: [], art: nil, serie: nil, limit: 50, ab: 0, erreichbar: [:])
        var r = ["Suche im Prozess (warm, 15 Laeufe je Fall, limit 50):"]
        for (name, anfrage) in faelle {
            var zeiten: [Double] = []
            var gesamt = 0, grund = "-"
            for _ in 0..<15 {
                let t0 = Date()
                let e = try k.titelSuchen(suche: anfrage, status: [], art: nil, serie: nil, limit: 50, ab: 0, erreichbar: [:])
                zeiten.append(Date().timeIntervalSince(t0) * 1000)
                gesamt = e.gesamt ?? 0
                grund = e.eintraege.first?.trefferGrund?.rawValue ?? "-"
            }
            let median = zeiten.sorted()[zeiten.count / 2]
            r.append("  \(name.padding(toLength: 28, withPad: " ", startingAt: 0)) median \(String(format: "%.1f", median)) ms, max \(String(format: "%.1f", zeiten.max() ?? 0)) ms, \(gesamt) Treffer, erster \(grund)   \(anfrage)")
            // Ziel 50 ms gilt fuer den Release-Bau (wie am Pi); im Debug-Bau wie die anderen Wege 500 ms
            #if DEBUG
            #expect(median < 500, "Suche \(name): \(median) ms")
            #else
            #expect(median < 50, "Suche \(name): \(median) ms")
            #endif
        }
        return r
    }

    /// Kosten der Mediensperre (Liste 15 Punkt 3): je Medienanfrage Profil des Tokens lesen und bei
    /// Altersfreigabe pruefen, ob die Datei sichtbar ist. HLS-Segmente laufen ueber denselben Weg.
    /// Range 0-1023 einer 1-MiB-Datei, je 200 Anfragen ueber eine Verbindung; dazu die Pruefung allein
    /// im Prozess (ohne HTTP).
    static func mediensperre(_ u: HTTPTests.Umgebung) async throws -> [String] {
        let k = u.dienste.katalog, z = u.dienste.zugang
        let datei = try #require(try k.db.mitSperre { () throws -> Int64? in
            let s = try k.db.anweisung("SELECT id FROM datei WHERE pfad LIKE '%Messfilm%'")
            return try s.zeile() ? s.zahl(0) : nil
        })
        let tv = try z.geraetAnlegen(name: "Last-TV", art: "tv", plattform: "tvos", client: "", jetzt: Posix.jetzt)
        let (tvToken, tvGeheimnis, _) = try z.anlegenNachKopplung(name: "Last-TV", geraet: tv.nummer, jetzt: Posix.jetzt)
        guard case let .ok(fsk) = try k.profilAnlegen(ProfilAnlage(name: "Last FSK 18", fsk: 18, ohneFskZeigen: true), jetzt: Posix.jetzt) else {
            Issue.record("Profil"); return []
        }
        let pfad = "/api/v1/dateien/\(Katalog.dateiKennung(datei))/stream"
        var r: [String] = ["Mediensperre (Range 0-1023, 200 Anfragen je Fall, eine Verbindung):"]
        let ohne = try await Self.miss(u, pfad, mal: 200, token: tvGeheimnis, extra: ["-r", "0-1023"], status: "206")
        r.append(Self.zeile(Messung(name: "  Standardprofil ohne FSK", pfad: pfad, zeiten: ohne)))
        try z.profilWaehlen(tvToken, fsk.nummer)
        let mit = try await Self.miss(u, pfad, mal: 200, token: tvGeheimnis, extra: ["-r", "0-1023"], status: "206")
        r.append(Self.zeile(Messung(name: "  Profil mit FSK 18", pfad: pfad, zeiten: mit)))
        // Im Prozess: dieselbe Pruefung wie `Anfragen.freigegeben`
        func pruefung(_ n: Int) throws -> Double {
            let t0 = Date()
            for _ in 0..<n {
                let p = try k.wirksamesProfil(try z.profilNummer(tvToken))
                if !p.siehtAlles { _ = try k.sieht(p, fassung: datei) }
            }
            return Date().timeIntervalSince(t0) * 1_000_000 / Double(n)
        }
        let mitUs = try pruefung(2000)
        try z.profilWaehlen(tvToken, nil)
        let ohneUs = try pruefung(2000)
        r.append("  Pruefung im Prozess je Anfrage: ohne FSK \(Int(ohneUs.rounded())) us, mit FSK \(Int(mitUs.rounded())) us (\(try k.db.mitSperre { try k.zeilen().count }) Titel)")
        _ = try k.profilLoeschen(fsk.nummer)
        return r
    }

    /// Wege seit 0.1.0 (Server-Sitzung 24, Auftrag 18 Punkt 3): jeder zehnte Titel als DVD-Original
    /// (ISO, MPEG-2), jede 25. Datei fehlt (nur Sidecar); Titelliste nach Umwandlung und Verfuegbarkeit,
    /// Vorschau von `einreihen`, Uebersicht, Metriken, Export v4, dann Einlesen mit 500 umgezogenen Dateien.
    static func neueWege(_ u: HTTPTests.Umgebung, quelle q: String) async throws -> [String] {
        let k = u.dienste.katalog
        let (dvd, fehlt) = try k.db.mitSperre { () throws -> (Int, Int) in
            try k.db.ausfuehren("""
                UPDATE fassung SET art = 'iso', technik = json_set(coalesce(technik, '{}'), '$.video', json('{"codec":"mpeg2","breite":720,"hoehe":576,"hdr":[]}'), '$.dauer', 2700)
                WHERE rolle = 'original' AND titel % 10 = 0
                """)
            let d = k.db.geaenderteZeilen
            try k.db.ausfuehren("UPDATE datei SET fehlt = \(Posix.jetzt) WHERE id % 25 = 0")
            return (d, k.db.geaenderteZeilen)
        }
        k.vergessen()
        var r = ["Neue Wege (\(dvd) DVD-Originale, \(fehlt) fehlende Dateien):"]
        let faelle: [(String, String, [String])] = [
            ("titel umwandlung=moeglich (kalt)", "/api/v1/titel?umwandlung=moeglich&limit=50", []),
            ("titel umwandlung=moeglich", "/api/v1/titel?umwandlung=moeglich&limit=50", []),
            ("titel verfuegbar=false", "/api/v1/titel?verfuegbar=false&limit=50", []),
            ("titel verfuegbar=true, Seite 50", "/api/v1/titel?verfuegbar=true&limit=50&nach=s2500", []),
            ("einreihen?probe=1", "/api/v1/auftraege/einreihen?probe=1", ["-X", "POST"]),
            ("auftraege/uebersicht", "/api/v1/auftraege/uebersicht", []),
            ("metrics", "/api/v1/metrics", []),
            ("gesundheit", "/api/v1/gesundheit", []),
            ("export (v4)", "/api/v1/export", []),
        ]
        for (i, f) in faelle.enumerated() {
            let mal = i == 0 ? 1 : f.1.contains("export") || f.1.contains("einreihen") ? 5 : 15
            r.append(Self.zeile(Messung(name: "  " + f.0, pfad: f.1, zeiten: try await Self.miss(u, f.1, mal: mal, extra: f.2))))
        }
        let einr = try await HTTPTests.curl(u, "/api/v1/auftraege/einreihen?probe=1", ["-X", "POST"])
        let e = try HTTPTests.decoder.decode(Einreihung.self, from: Data(einr.koerper))
        r.append("  einreihen?probe=1: \(e.meldung)")
        #expect(e.probe && e.moeglich > 0 && e.neu > 0)
        // Vorschau legt nichts an
        #expect(try k.db.mitSperre { () throws -> Int64 in
            let s = try k.db.anweisung("SELECT count(*) FROM auftrag")
            return try s.zeile() ? s.zahl(0) : -1
        } == 0)
        do { _ = try k.exportieren(zugang: nil, quelle: nil, jetzt: Posix.jetzt).text() } catch {
            Issue.record("Export: \(error)")
        }
        let ex = try await HTTPTests.curl(u, "/api/v1/export")
        let exo = try JSONSerialization.jsonObject(with: Data(ex.koerper)) as? [String: Any]
        r.append("  export: \(ex.koerper.count / 1024) KiB, Version \(exo?["version"] ?? "?")")
        let m = try await HTTPTests.curl(u, "/api/v1/metrics")
        r.append("  metrics: \(m.koerper.count) Bytes, \(String(decoding: m.koerper, as: UTF8.self).split(separator: "\n").filter { !$0.hasPrefix("#") }.count) Werte")

        // Einlesen: ohne Aenderung, dann 500 Dateien in einen neuen Ordner verschoben (Kopfsumme je Groesse)
        var t0 = Date()
        let ruhig = try await k.einlesen(Katalog.quellen(aus: [q]))
        r.append("  Einlesen ohne Aenderung (\(ruhig.gesamt) Dateien, \(ruhig.wiederDa) wieder da): \(Int(Date().timeIntervalSince(t0) * 1000)) ms")
        try FileManager.default.moveItem(atPath: q + "/filme/3", toPath: q + "/filme/3-umgezogen")
        t0 = Date()
        let umzug = try await k.einlesen(Katalog.quellen(aus: [q]))
        r.append("  Einlesen mit 500 umgezogenen Dateien: \(Int(Date().timeIntervalSince(t0) * 1000)) ms, \(umzug.umgezogen) umgezogen, \(umzug.titelNeu) Titel neu, \(umzug.titelEntfernt) entfernt")
        #expect(umzug.umgezogen == 500 && umzug.titelNeu == 0 && umzug.titelEntfernt == 0)
        return r
    }

    @Test func zehntausendTitel() async throws {
        var bericht: [String] = []
        let start = Date()
        var quellordner = ""
        try await HTTPTests.mitServer(quelle: { q in
            quellordner = q
            try Self.quelle(q)
            bericht.append("Dateien angelegt: \(Self.filme + Self.serien * Self.folgen) in \(Int(Date().timeIntervalSince(start) * 1000)) ms")
        }, anpassen: { d, _ in
            let t0 = Date()
            let n = try Self.metadaten(d.katalog)
            bericht.append("Metadaten fuer \(n) Titel geschrieben in \(Int(Date().timeIntervalSince(t0) * 1000)) ms")
        }) { u in
            bericht.insert("Einlesen bis Serverstart (alles): \(Int(Date().timeIntervalSince(start) * 1000)) ms", at: 0)
            let k = u.dienste.katalog
            let gesamt = try k.titelSuchen(suche: nil, status: [], art: nil, serie: nil, limit: 1, ab: 0, erreichbar: [:]).gesamt ?? 0
            #expect(gesamt >= Self.filme + Self.serien * Self.folgen)
            let serie = try #require(try k.serien(limit: 1, ab: 0, erreichbar: [:]).eintraege.first?.id)
            // Kalte Liste (Speicher leer) einzeln messen
            k.vergessen()
            var faelle: [(String, String)] = [
                ("titel, erste Seite (kalt)", "/api/v1/titel?limit=50"),
                ("titel, erste Seite", "/api/v1/titel?limit=50"),
                ("titel, Seite 100", "/api/v1/titel?limit=50&nach=s5000"),
                ("titel, limit 500", "/api/v1/titel?limit=500"),
                ("suche ein Wort", "/api/v1/titel?suche=spiegel&limit=50"),
                ("suche zwei Woerter + Jahr", "/api/v1/titel?suche=winter%20stern%201980&limit=50"),
                ("suche Tippfehler", "/api/v1/titel?suche=spigel&limit=50"),
                ("suche Besetzung", "/api/v1/titel?suche=darstellerin%2042&limit=50"),
                ("filter genre", "/api/v1/titel?genre=Q471839&limit=50"),
                ("filter genre+jahr+fsk", "/api/v1/titel?genre=Thriller&jahr_von=1980&jahr_bis=1999&fsk=12&limit=50"),
                ("sortierung jahr absteigend", "/api/v1/titel?sortierung=jahr&absteigend=true&limit=50"),
                ("sortierung laufzeit", "/api/v1/titel?sortierung=laufzeit&limit=50"),
                ("suche + genre + sortierung", "/api/v1/titel?suche=nacht&genre=Q130232&sortierung=jahr&limit=50"),
                ("art folge", "/api/v1/titel?art=folge&limit=50"),
                ("serien", "/api/v1/serien?limit=50"),
                ("serie folgen", "/api/v1/serien/\(serie)/folgen"),
                ("genres", "/api/v1/genres"),
                ("pruefen", "/api/v1/pruefen?limit=50"),
            ]
            var messungen: [Messung] = []
            let erste = try await Self.miss(u, faelle[0].1, mal: 1)
            messungen.append(Messung(name: faelle[0].0, pfad: faelle[0].1, zeiten: erste))
            faelle.removeFirst()
            for (name, pfad) in faelle {
                messungen.append(Messung(name: name, pfad: pfad, zeiten: try await Self.miss(u, pfad)))
            }
            // Nach einer Aenderung (Speicher verworfen): erste Anfrage wieder kalt
            k.vergessen()
            messungen.append(Messung(name: "titel nach Aenderung (kalt)", pfad: "/api/v1/titel?limit=50", zeiten: try await Self.miss(u, "/api/v1/titel?limit=50", mal: 1)))
            // Seit Server-Sitzung 12: eine Identitaetsaenderung bzw. ein Metadaten-Stapel ersetzt nur die
            // betroffenen Zeilen (zeilenErneuern), die naechste Liste bleibt warm.
            let zeilen = try k.db.mitSperre { try k.zeilen() }
            let einer = zeilen[zeilen.count / 2].id
            var t0 = Date()
            _ = try k.identitaetAendern(einer, IdentitaetAenderung(titel: "Lasttest umbenannt"), wennGleich: nil, von: "last", jetzt: 1)
            bericht.append("Identitaet aendern mit Erneuern der Zeile: \(Int(Date().timeIntervalSince(t0) * 1000)) ms")
            messungen.append(Messung(name: "titel nach Identitaetsaenderung", pfad: "/api/v1/titel?limit=50", zeiten: try await Self.miss(u, "/api/v1/titel?limit=50", mal: 1)))
            t0 = Date()
            k.vergessen(titel: zeilen.prefix(50).map(\.id))
            bericht.append("50 Zeilen erneuern (Metadaten-Stapel): \(Int(Date().timeIntervalSince(t0) * 1000)) ms")
            messungen.append(Messung(name: "titel nach Metadaten-Stapel", pfad: "/api/v1/titel?limit=50", zeiten: try await Self.miss(u, "/api/v1/titel?limit=50", mal: 1)))
            #expect(try k.titelSuchen(suche: "lasttest umbenannt", status: [], art: nil, serie: nil, limit: 1, ab: 0, erreichbar: [:]).eintraege.first?.id == Katalog.titelKennung(einer))
            bericht += try await Self.mediensperre(u)
            bericht += try await Self.neueWege(u, quelle: quellordner)
            bericht += messungen.map(Self.zeile)
            bericht += try Self.aufbau(k)
            bericht += try Self.suchzeiten(k)
            let datei = NSTemporaryDirectory() + "filmhort-lasttest.txt"
            try (bericht.joined(separator: "\n") + "\n").write(toFile: datei, atomically: true, encoding: .utf8)
            print("LASTTEST\n" + bericht.joined(separator: "\n"))
            // Grenzen fuer den Debug-Build auf dem Mac: jede warme Anfrage unter 500 ms im Median
            for m in messungen.dropFirst() where m.zeiten.count > 1 {
                #expect(m.zeiten.sorted()[m.zeiten.count / 2] < 500, "\(m.name)")
            }
        }
    }
}
