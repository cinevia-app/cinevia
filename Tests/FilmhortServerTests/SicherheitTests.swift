import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_server

private typealias H = HTTPTests
private typealias Z = KopplungHTTPTests

/// Kopplung und Token (Server-Sitzung 13): Versuchsgrenze je Quelle, Rotation ueber `/ich/erneuern`,
/// Token-Laufzeit, Audit-Log als Ringpuffer und `GET /audit`.
@Suite("Sicherheit", .serialized, .timeLimit(.minutes(3)))
struct SicherheitTests {
    /// Die Bezeichnung im Namen eines Ergebnisses bleibt ein Teil des Dateinamens (Art des Tons aus einem Import).
    @Test func dateinamenteilOhneSchraegstrich() {
        #expect(Katalog.dateinamenteil("Ton E-AC-3") == "Ton E-AC-3")
        #expect(Katalog.dateinamenteil("Ton x/../../etc/y") == "Ton x_.._.._etc_y")
        #expect(!Katalog.dateinamenteil("a\0b/c").contains("/") && !Katalog.dateinamenteil("a\0b").contains("\0"))
    }

    /// Mutationen eines JPEG-Kopfs (Vorschaubild vom Umwandler): `jpegMasse` stuerzt nicht ab und liefert
    /// nur positive Masse. fuzz:lang deckt FilmhortKern ab, nicht diesen Leser im Server.
    @Test func jpegMasseMutationen() {
        var bild: [UInt8] = [0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10] + Array("JFIF\0".utf8) + [1, 1, 0, 0, 1, 0, 1, 0, 0]
        bild += [0xFF, 0xDB, 0x00, 0x04, 0x00, 0x01]
        bild += [0xFF, 0xC0, 0x00, 0x11, 0x08, 0x04, 0x38, 0x07, 0x80, 0x03, 1, 0x22, 0, 2, 0x11, 1, 3, 0x11, 1]
        bild += [0xFF, 0xDA, 0x00, 0x08, 1, 1, 0, 0, 0x3F, 0, 0xFF, 0xD9]
        #expect(Katalog.jpegMasse(bild).map { [$0.breite, $0.hoehe] } == [1920, 1080])
        var z: UInt64 = 0x9E37_79B9_7F4A_7C15
        func zufall(_ n: Int) -> Int { z ^= z << 13; z ^= z >> 7; z ^= z << 17; return Int(z % UInt64(n)) }
        var ok = 0
        for _ in 0..<20_000 {
            var m = bild
            for _ in 0...zufall(4) {
                switch zufall(3) {
                case 0: m[zufall(m.count)] = UInt8(zufall(256))
                case 1: m = Array(m.prefix(zufall(m.count + 1)))
                default: m.insert(UInt8(zufall(256)), at: zufall(m.count + 1))
                }
                if m.isEmpty { break }
            }
            if let r = Katalog.jpegMasse(m) { #expect(r.breite > 0 && r.hoehe > 0); ok += 1 }
        }
        #expect(ok > 0)
    }

    @Test func versuchsgrenze() {
        let g = Versuchsgrenze(fenster: 100, hoechstensFehler: 3, hoechstensAnfragen: 4, sperre: 50)
        #expect(!g.fehler("a", jetzt: 0) && !g.fehler("a", jetzt: 10))
        #expect(g.gesperrt("a", jetzt: 10) == nil)
        #expect(g.fehler("a", jetzt: 20))                 // dritter Fehler: Sperre
        #expect(g.gesperrt("a", jetzt: 30) == 40)
        #expect(g.gesperrt("b", jetzt: 30) == nil)        // andere Quelle bleibt frei
        #expect(g.gesperrt("a", jetzt: 70) == nil)        // Sperre vorbei, Zaehler zurueckgesetzt
        #expect(!g.fehler("a", jetzt: 71))
        // Fehler ausserhalb des Fensters zaehlen nicht
        #expect(!g.fehler("c", jetzt: 0) && !g.fehler("c", jetzt: 1) && !g.fehler("c", jetzt: 200))
        // Anfragen: die fuenfte im Fenster sperrt
        for t in 0..<4 { #expect(!g.anfrage("d", jetzt: Int64(t))) }
        #expect(g.anfrage("d", jetzt: 5))
    }

    /// Im Speicher die neuesten `behalten`; die Datei wird nur verlaengert, nie neu geschrieben (Server-Sitzung 42,
    /// Grenzen in SchreibenTests). Aelteres liest `seite` aus der Datei.
    @Test func auditRingpuffer() async throws {
        try await mitTempVerzeichnis { v in
            let pfad = v + "/audit.jsonl"
            let a = Audit(pfad: pfad, behalten: 3)
            let basis = Posix.jetzt - 100   // heutige Zeiten: Eintraege von 1970 fielen beim naechsten Start unter die Frist
            for i in 1...7 { a.schreiben("token_angelegt", von: "tok-1", ziel: "tok-\(i)", "Nummer \(i)", jetzt: basis + Int64(i)) }
            let zeilen = try String(contentsOfFile: pfad, encoding: .utf8).split(separator: "\n")
            #expect(zeilen.count == 7)
            #expect(a.eintraege(limit: 10).map(\.ziel) == ["tok-7", "tok-6", "tok-5", "tok-4", "tok-3", "tok-2", "tok-1"])
            let b = Audit(pfad: pfad, behalten: 3)
            #expect(b.eintraege(limit: 2).map(\.ziel) == ["tok-7", "tok-6"])
            #expect(b.eintraege(limit: 1).first?.zeit == Zeitformat.iso(basis + 7))
            let rechte = try FileManager.default.attributesOfItem(atPath: pfad)[.posixPermissions] as? Int
            #expect(rechte == 0o600)
        }
    }

    /// `GET /audit` blaettert mit `nach` (Protokoll 1.0.0-rc.1): neue Eintraege verschieben die Seiten nicht.
    @Test func auditSeiten() async throws {
        let a = Audit(behalten: 5)
        for i in 1...8 { a.schreiben("token_angelegt", von: "tok-1", ziel: "tok-\(i)", "Nummer \(i)", jetzt: Int64(i)) }
        let s1 = a.seite(limit: 2, vor: nil)
        #expect(s1.eintraege.map(\.ziel) == ["tok-8", "tok-7"] && s1.weiter == 6)
        a.schreiben("token_angelegt", von: "tok-1", ziel: "tok-9", "Nummer 9", jetzt: 9)
        let s2 = a.seite(limit: 2, vor: s1.weiter)
        // tok-4 ist schon aus dem Ringpuffer (5 behalten: tok-5 bis tok-9), also keine weitere Seite
        #expect(s2.eintraege.map(\.ziel) == ["tok-6", "tok-5"] && s2.weiter == nil)
        #expect(a.seite(limit: 2, vor: 2).eintraege.isEmpty)
        try await H.mitServer { u in
            for i in 1...3 { u.dienste.audit.schreiben("token_angelegt", von: "tok-1", ziel: "tok-x\(i)", "x", jetzt: Int64(i)) }
            let r1 = try await H.curl(u, "/api/v1/audit?limit=2")
            let l1 = try H.decoder.decode(Liste<AuditEintrag>.self, from: Data(r1.koerper))
            #expect(r1.status == 200 && l1.eintraege.count == 2 && l1.weiter != nil)
            let r2 = try await H.curl(u, "/api/v1/audit?limit=2&nach=\(l1.weiter ?? "")")
            let l2 = try H.decoder.decode(Liste<AuditEintrag>.self, from: Data(r2.koerper))
            #expect(r2.status == 200 && !l2.eintraege.isEmpty && Set(l2.eintraege.map(\.ziel)).isDisjoint(with: l1.eintraege.map(\.ziel)))
            #expect(try await H.curl(u, "/api/v1/audit?nach=x1").status == 400)
            #expect(try await H.curl(u, "/api/v1/audit?weiter=a1").status == 400)
        }
    }

    /// Falsche Codes ueber mehrere Kopplungen hinweg: nach 10 sperrt der Server die Quelle mit 429,
    /// auch fuer neue Kopplungsanfragen; Logzeile und Audit-Eintrag.
    @Test func sperreNachFehlversuchen() async throws {
        try await H.mitServer { u in
            var gesehen: [Int] = []
            for _ in 0..<3 {
                let r = try await Z.post(u, "/api/v1/pairing", #"{"geraet_name": "Rater", "geraet_art": "tv", "plattform": "tvos"}"#)
                guard r.status == 201 else { gesehen.append(r.status); break }
                let v = try H.decoder.decode(PairingVorgang.self, from: Data(r.koerper))
                let code = try Z.code(u, v.id)
                for i in 0..<5 {
                    let falsch = String(format: "%06d", (Int(code)! + 1 + i) % 1_000_000)
                    gesehen.append(try await Z.post(u, "/api/v1/pairing/\(v.id)/bestaetigen", #"{"code": "\#(falsch)"}"#).status)
                }
            }
            // 4 x 400 und 410 (fuenfter verwirft), 4 x 400, dann der zehnte Fehler: 429
            #expect(gesehen.prefix(10) == [400, 400, 400, 400, 410, 400, 400, 400, 400, 429], "\(gesehen)")
            let neu = try await Z.post(u, "/api/v1/pairing", #"{"geraet_name": "Rater", "geraet_art": "tv", "plattform": "tvos"}"#)
            #expect(neu.status == 429)
            #expect(Int(neu.kopf["retry-after"] ?? "") ?? 0 > 800)
            #expect(u.mitschrift.alle.contains { $0.hasPrefix("warning:") && $0.contains("127.0.0.1 fuer 900 s gesperrt") })
            let audit = try await H.curl(u, "/api/v1/audit?limit=50")
            #expect(audit.status == 200)
            let e = try H.decoder.decode(Liste<AuditEintrag>.self, from: Data(audit.koerper)).eintraege
            #expect(e.first?.art == "kopplung_gesperrt" && e.first?.von == "adresse:127.0.0.1")
            #expect(e.filter { $0.art == "kopplung_code_falsch" }.count == 10)
            #expect(try await H.curl(u, "/api/v1/audit?limit=0").status == 400)
        }
    }

    /// Rotation: neues Token mit denselben Rechten, das alte laeuft nach 10 Minuten ab; mit
    /// `tokenLaufzeit` bekommen Kopplung und Erneuern einen Ablauf.
    @Test func erneuern() async throws {
        try await H.mitServer(anpassen: { d, _ in d.tokenLaufzeit = 30 * 86400 }) { u in
            let z = u.dienste.zugang
            let (alt, geheim) = try z.anlegen(name: "Wohnzimmer", rechte: [.lesen, .abspielen], jetzt: Posix.jetzt)
            let r = try await Z.post(u, "/api/v1/ich/erneuern", "{}", token: geheim)
            #expect(r.status == 201)
            let neu = try H.decoder.decode(TokenNeu.self, from: Data(r.koerper))
            #expect(neu.name == "Wohnzimmer" && neu.rechte == [.lesen, .abspielen] && neu.id != alt.id)
            let bis = try #require(neu.gueltigBis.flatMap(Zeitformat.ausISO))
            #expect(abs(bis - (Posix.jetzt + 30 * 86400)) < 60)
            // neues Token gilt, altes noch hoechstens 10 Minuten
            let ich = try await H.curl(u, "/api/v1/ich", ["-H", "Authorization: Bearer \(neu.token)"], anmelden: false)
            #expect(ich.status == 200)
            let altJetzt = try #require(try z.tokens().first { $0.nummer == alt.nummer })
            #expect((altJetzt.gueltigBis ?? .max) <= Posix.jetzt + 600)
            #expect(try z.pruefen(geheim, jetzt: Posix.jetzt + 601) == nil)
            #expect(try z.pruefen(neu.token, jetzt: Posix.jetzt + 601) != nil)
            // ohne Token nicht
            #expect(try await Z.post(u, "/api/v1/ich/erneuern", "{}", token: "mh1_falsch").status == 401)
            let e = u.dienste.audit.eintraege(limit: 5)
            #expect(e.first?.art == "token_erneuert" && e.first?.von == alt.id && e.first?.ziel == neu.id)
            // das alte im Nachlauf erneuert kein zweites Mal (Pi-Befund Sitzung 14: sonst neue Tokens ohne Ende)
            let zweit = try await Z.post(u, "/api/v1/ich/erneuern", "{}", token: geheim)
            #expect(zweit.status == 409 && String(decoding: zweit.koerper, as: UTF8.self).contains("token_erneuert"))
            #expect(u.dienste.audit.eintraege(limit: 1).first?.art == "token_erneuert_abgelehnt")
            #expect(try z.tokens().filter { $0.name == "Wohnzimmer" }.count == 2)
            // das neue erneuert weiter; wer das juengste widerruft, sperrt die ganze Kette sofort aus
            let dritt = try await Z.post(u, "/api/v1/ich/erneuern", "{}", token: neu.token)
            #expect(dritt.status == 201)
            let neu2 = try H.decoder.decode(TokenNeu.self, from: Data(dritt.koerper))
            let nummer = try #require(Zugang.nummer(neu2.id, praefix: "tok-"))
            #expect(try z.widerrufen(nummer: nummer))
            #expect(try z.pruefen(geheim, jetzt: Posix.jetzt) == nil)
            #expect(try z.pruefen(neu.token, jetzt: Posix.jetzt) == nil)
            #expect(try z.tokens().filter { $0.name == "Wohnzimmer" }.isEmpty)
            #expect(try z.widerrufen(nummer: nummer) == false)
        }
    }
}
