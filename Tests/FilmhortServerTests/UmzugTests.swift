import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_server

/// Umzug von Abbildern (Auftrag 15 Schritt 1): verschoben, umbenannt oder in eine andere Quelle gelegt,
/// erkennt das Einlesen die Datei an Groesse und Kopfsumme; Titel, Fortschritt, Merkliste und Sidecar
/// ziehen mit. Hardlinks bleiben ein Titel.
@Suite("Umzug von Abbildern", .serialized, .timeLimit(.minutes(3)))
struct UmzugTests {
    static func titel(_ k: Katalog) throws -> [TitelKurz] { try VerwaistTests.titel(k) }

    /// Inhalt, der ueber 2 MiB geht (Kopf und Ende getrennt gelesen), mit Kennbyte vorn.
    static func gross(_ kenn: UInt8, mitte: UInt8 = 0) -> [UInt8] {
        var b = [UInt8](repeating: 7, count: 3 * Katalog.kopfBytes)
        b[0] = kenn
        b[b.count / 2] = mitte
        return b
    }

    static func zeile(_ k: Katalog, _ id: Int64) throws -> (quelle: String, pfad: String, kopf: String?) {
        try k.db.mitSperre {
            let s = try k.db.anweisung("SELECT quelle, pfad, kopf FROM datei WHERE id = ?")
            s.binde(1, id)
            guard try s.zeile() else { throw KatalogFehler.sqlite("datei \(id) fehlt") }
            return (s.text(0), s.text(1), s.textOderNil(2))
        }
    }

    static func ortVon(_ k: Katalog, titel: Int64) throws -> Int64 {
        try #require(Int64(try k.db.texte("SELECT ort FROM fassung WHERE titel = ? ORDER BY id", String(titel)).first ?? ""))
    }

    @Test func kopfsumme() async throws {
        try await mitTempVerzeichnis { v in
            try schreibe(v + "/a", Self.gross(1))
            try schreibe(v + "/b", Self.gross(1, mitte: 9))   // Mitte anders: gleiche Summe (nur Kopf und Ende)
            try schreibe(v + "/c", Self.gross(2))
            try schreibe(v + "/klein", [1, 2, 3])
            let a = try #require(Katalog.kopfsumme(v + "/a"))
            #expect(a.count == 64)
            #expect(Katalog.kopfsumme(v + "/b") == a)
            #expect(Katalog.kopfsumme(v + "/c") != a)
            // kleine Datei: Groesse und Inhalt einmal
            var h = SHA256(); h.update(Array("3\n".utf8)); h.update([1, 2, 3])
            #expect(Katalog.kopfsumme(v + "/klein") == hex(h.finalize()).lowercased())
            #expect(Katalog.kopfsumme(v + "/fehlt") == nil)
        }
    }

    /// Innerhalb der Quelle verschoben (Sidecar bleibt liegen), dann umbenannt, dann in eine zweite Quelle
    /// kopiert und am alten Ort geloescht (neuer Knoten wie auf einer anderen Platte).
    @Test func verschiebenUmbenennenAndereQuelle() async throws {
        try await mitTempVerzeichnis { v in
            let q = v + "/mediathek", z = v + "/archiv"
            try schreibe(q + "/Alpha (2001).iso", Self.gross(1))
            try schreibe(q + "/Beta (2002).iso", Self.gross(2))
            try FileManager.default.createDirectory(atPath: z, withIntermediateDirectories: true)
            let k = try Katalog(pfad: v + "/katalog.sqlite")
            k.audit = Audit()
            let quellen = Katalog.quellen(aus: [q, z])
            try await k.einlesen(quellen)
            let alpha = try ExportTests.nummer(k, "alpha")
            let ort = try Self.ortVon(k, titel: alpha)
            #expect(try Self.zeile(k, ort).kopf == Katalog.kopfsumme(q + "/Alpha (2001).iso"))
            #expect(k.sidecarsSchreiben(titel: alpha) == 1)
            try k.db.ausfuehren("""
                INSERT INTO fortschritt (titel, profil, fassung, position, dauer, gesehen, geaendert) VALUES (\(alpha), 1, NULL, 600, 5400, 0, 1);
                INSERT INTO liste_eintrag (liste, konto, titel, hinzugefuegt) VALUES ('merkliste', 'tok-1', \(alpha), 1)
                """)
            k.vergessen()

            // 1. In einen Unterordner verschoben, die Sidecar bleibt liegen
            try FileManager.default.createDirectory(atPath: q + "/Filme", withIntermediateDirectories: true)
            try FileManager.default.moveItem(atPath: q + "/Alpha (2001).iso", toPath: q + "/Filme/Alpha (2001).iso")
            var e = try await k.einlesen(quellen)
            #expect(e.umgezogen == 1 && e.neu == 0 && e.fehlt == 0 && e.titelNeu == 0 && e.titelEntfernt == 0, "\(e)")
            #expect(try Self.zeile(k, ort).pfad == "Filme/Alpha (2001).iso")
            #expect(!FileManager.default.fileExists(atPath: q + "/Alpha (2001).iso" + Protokoll.sidecarEndung))
            let sc = try #require(try SidecarJeDatei.lesen(zu: q + "/Filme/Alpha (2001).iso"))
            #expect(sc.titel.first?.titelId == Katalog.titelKennung(alpha) && sc.datei.pfade.contains("Filme/Alpha (2001).iso"), "\(sc.datei.pfade)")
            var t = try Self.titel(k)
            #expect(t.count == 2)
            let a = try #require(t.first { $0.id == Katalog.titelKennung(alpha) })
            #expect(a.verfuegbar && a.verfuegbarGrund == nil)
            #expect(try k.verwaisteAuskunft(try #require(k.quelle("qu-mediathek"))).isEmpty)
            #expect(k.audit?.eintraege(limit: 5).first.map { ($0.art, $0.ziel ?? "") } ?? ("", "") == ("datei_umgezogen", Katalog.titelKennung(alpha)))
            #expect(k.audit?.eintraege(limit: 5).first?.text.contains("mediathek/Alpha (2001).iso -> mediathek/Filme/Alpha (2001).iso") == true)

            // 2. Umbenannt (Sidecar zieht mit)
            try FileManager.default.moveItem(atPath: q + "/Filme/Alpha (2001).iso", toPath: q + "/Filme/Alpha.iso")
            try FileManager.default.moveItem(atPath: q + "/Filme/Alpha (2001).iso" + Protokoll.sidecarEndung,
                                             toPath: q + "/Filme/Alpha.iso" + Protokoll.sidecarEndung)
            e = try await k.einlesen(quellen)
            #expect(e.umgezogen == 1 && e.neu == 0 && e.titelNeu == 0, "\(e)")
            #expect(try Self.zeile(k, ort).pfad == "Filme/Alpha.iso")

            // 3. In die zweite Quelle kopiert, am alten Ort geloescht (Sidecar bleibt dort)
            try FileManager.default.copyItem(atPath: q + "/Filme/Alpha.iso", toPath: z + "/Alpha.iso")
            try FileManager.default.removeItem(atPath: q + "/Filme/Alpha.iso")
            e = try await k.einlesen(quellen)
            #expect(e.umgezogen == 1 && e.neu == 0 && e.titelNeu == 0 && e.fehlt == 0, "\(e)")
            let neu = try Self.zeile(k, ort)
            #expect(neu.quelle == z && neu.pfad == "Alpha.iso")
            #expect(FileManager.default.fileExists(atPath: z + "/Alpha.iso" + Protokoll.sidecarEndung))
            #expect(!FileManager.default.fileExists(atPath: q + "/Filme/Alpha.iso" + Protokoll.sidecarEndung))
            t = try Self.titel(k)
            #expect(t.count == 2 && t.allSatisfy(\.verfuegbar), "\(t.map(\.titel))")
            #expect(try k.db.texte("SELECT COUNT(*) FROM fortschritt WHERE titel = ?", String(alpha)).first == "1")
            #expect(try k.db.texte("SELECT COUNT(*) FROM liste_eintrag WHERE titel = ?", String(alpha)).first == "1")
            // ein weiteres Einlesen aendert nichts
            e = try await k.einlesen(quellen)
            #expect(e.umgezogen == 0 && e.neu == 0 && e.entfernt == 0, "\(e)")
        }
    }

    /// Umbenennen liest das Namensmuster neu (Server-Sitzung 57; am Pi blieb "Sol Levante (2020) SDR" nach dem
    /// Umbenennen ohne Jahr): ein unberuehrter Titel bekommt den Vorschlag aus dem neuen Namen, Notizen bleiben; ein
    /// bestaetigter bleibt, wie er ist; Verschieben bei gleichem Namen aendert nichts.
    @Test func umbenennenSchlaegtNeuVor() async throws {
        try await mitTempVerzeichnis { v in
            let q = v + "/q"
            try schreibe(q + "/Sol Levante SDR.mkv", Self.gross(6))
            try schreibe(q + "/Fest (1999).mkv", Self.gross(7))
            try schreibe(q + "/Hand SDR.mkv", Self.gross(8))
            let k = try Katalog(pfad: v + "/katalog.sqlite")
            let quellen = Katalog.quellen(aus: [q])
            try await k.einlesen(quellen)
            let sol = try ExportTests.nummer(k, "sol levante"), fest = try ExportTests.nummer(k, "fest"), hand = try ExportTests.nummer(k, "hand")
            func aendern(_ n: Int64, _ f: (inout Identitaet) -> Void) throws {
                var i = try #require(try k.identitaet(n)).0
                f(&i)
                try k.db.mitSperre {
                    let s = try k.db.anweisung("UPDATE titel SET identitaet = ? WHERE id = ?")
                    s.binde(1, try Katalog.json(i)); s.binde(2, n)
                    try s.fertig()
                }
                k.vergessen()
            }
            let notiz = Beleg(feld: .notiz, quelle: .nutzer, wert: .text("vom Festival"), passt: nil)
            try aendern(sol) { $0.belege.append(notiz) }
            try aendern(hand) { $0.status = .bestaetigt; $0.herkunft = .nutzer }
            #expect(try #require(try k.identitaet(sol)).0.titel == "Sol Levante SDR")
            func version(_ n: Int64) throws -> String? { try k.db.texte("SELECT version FROM titel WHERE id = ?", String(n)).first }
            let festVorher = try version(fest)

            let fm = FileManager.default
            try fm.moveItem(atPath: q + "/Sol Levante SDR.mkv", toPath: q + "/Sol Levante (2020) - SDR.mkv")
            try fm.moveItem(atPath: q + "/Hand SDR.mkv", toPath: q + "/Hand (2001) SDR.mkv")
            try fm.createDirectory(atPath: q + "/Filme", withIntermediateDirectories: true)
            try fm.moveItem(atPath: q + "/Fest (1999).mkv", toPath: q + "/Filme/Fest (1999).mkv")
            let e = try await k.einlesen(quellen)
            #expect(e.umgezogen == 3 && e.neu == 0 && e.titelNeu == 0 && e.titelEntfernt == 0, "\(e)")
            let s = try #require(try k.identitaet(sol)).0
            #expect(s.titel == "Sol Levante" && s.jahr == 2020 && s.herkunft == .dateiname, "\(s)")
            #expect(s.belege.contains(notiz) && s.belege.contains { $0.feld == .titel && $0.wert == .text("Sol Levante") })
            #expect(!s.belege.contains { $0.wert == .text("Sol Levante SDR") })
            let h = try #require(try k.identitaet(hand)).0
            #expect(h.titel == "Hand SDR" && h.status == .bestaetigt && h.jahr == nil, "\(h)")
            #expect(try version(fest) == festVorher)
            #expect(try Self.titel(k).count == 3)
            // ein weiteres Einlesen aendert nichts
            let version2 = try version(sol)
            #expect(try await k.einlesen(quellen).umgezogen == 0)
            #expect(try version(sol) == version2)
        }
    }

    /// Gleiche Groesse, anderer Inhalt: kein Umzug (neuer Titel, der alte bleibt `abbild_fehlt`).
    /// Alte Zeilen ohne Kopfsumme (vor Server-Sitzung 21) ziehen ueber Groesse und Dateinamen um.
    @Test func andererInhaltUndAlteZeilen() async throws {
        try await mitTempVerzeichnis { v in
            let q = v + "/q"
            try schreibe(q + "/Gamma (2003).iso", Self.gross(3))
            try schreibe(q + "/Delta (2004).iso", Self.gross(4))
            let k = try Katalog(pfad: v + "/katalog.sqlite")
            let quellen = Katalog.quellen(aus: [q])
            try await k.einlesen(quellen)
            let gamma = try ExportTests.nummer(k, "gamma"), delta = try ExportTests.nummer(k, "delta")
            #expect(k.sidecarsSchreiben(titel: gamma) == 1 && k.sidecarsSchreiben(titel: delta) == 1)
            // Gamma weg, gleich grosse andere Datei gleichen Namens anderswo
            try FileManager.default.removeItem(atPath: q + "/Gamma (2003).iso")
            try schreibe(q + "/neu/Gamma (2003).iso", Self.gross(30))
            var e = try await k.einlesen(quellen)
            #expect(e.umgezogen == 0 && e.neu == 1 && e.fehlt == 1, "\(e)")
            // der alte Ort bleibt festgehalten (der neue Titel gleichen Namens geht im alten auf, gleiche Filme)
            #expect(try k.db.texte("SELECT COUNT(*) FROM datei WHERE pfad = ? AND fehlt IS NOT NULL", "Gamma (2003).iso").first == "1")
            _ = gamma

            // Delta aus der Zeit vor der Kopfsumme: Groesse und Name reichen
            try k.db.ausfuehren("UPDATE datei SET kopf = NULL WHERE pfad = 'Delta (2004).iso'")
            try FileManager.default.createDirectory(atPath: q + "/alt", withIntermediateDirectories: true)
            try FileManager.default.moveItem(atPath: q + "/Delta (2004).iso", toPath: q + "/alt/Delta (2004).iso")
            e = try await k.einlesen(quellen)
            #expect(e.umgezogen == 1 && e.neu == 0, "\(e)")
            #expect(try Self.zeile(k, try Self.ortVon(k, titel: delta)).pfad == "alt/Delta (2004).iso")
            // ohne Kopfsumme und mit anderem Namen: kein Umzug
            try k.db.ausfuehren("UPDATE datei SET kopf = NULL WHERE pfad = 'alt/Delta (2004).iso'")
            try FileManager.default.moveItem(atPath: q + "/alt/Delta (2004).iso", toPath: q + "/alt/Anders.iso")
            e = try await k.einlesen(quellen)
            #expect(e.umgezogen == 0 && e.neu == 1, "\(e)")
        }
    }

    /// Hardlinks bleiben ein Titel: ein neuer Link ist kein Umzug; zieht die Hauptdatei um, bleibt der
    /// Link ihr Speicherort. Wird der Link auf eine andere Platte kopiert, zieht seine Sidecar mit und die
    /// Kopie haengt am selben Titel.
    @Test func hardlinks() async throws {
        try await mitTempVerzeichnis { v in
            let q = v + "/mediathek", z = v + "/archiv", w = v + "/ferienhaus"
            try schreibe(q + "/Epsilon (2005).iso", Self.gross(5))
            try FileManager.default.createDirectory(atPath: z, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(atPath: w, withIntermediateDirectories: true)
            try FileManager.default.linkItem(atPath: q + "/Epsilon (2005).iso", toPath: z + "/Epsilon (2005).iso")
            let k = try Katalog(pfad: v + "/katalog.sqlite")
            let quellen = Katalog.quellen(aus: [q, z, w])
            var e = try await k.einlesen(quellen)
            #expect(e.umgezogen == 0 && e.doppel == 1, "\(e)")
            let eps = try ExportTests.nummer(k, "epsilon")
            #expect(k.sidecarsSchreiben(titel: eps) == 2)
            #expect(try Self.titel(k).count == 1)

            // Hauptdatei in der Mediathek umbenannt: der Link im Archiv bleibt ihr Doppel
            try FileManager.default.moveItem(atPath: q + "/Epsilon (2005).iso", toPath: q + "/Epsilon.iso")
            e = try await k.einlesen(quellen)
            #expect(e.umgezogen == 1 && e.titelNeu == 0, "\(e)")
            #expect(try Self.titel(k).count == 1)
            #expect(try k.db.texte("SELECT COUNT(*) FROM datei WHERE doppel_von IS NOT NULL AND quelle = ?", z).first == "1")

            // Der Link im Archiv wird auf eine andere Platte kopiert und geloescht, die Sidecar bleibt liegen
            try FileManager.default.copyItem(atPath: z + "/Epsilon (2005).iso", toPath: w + "/Epsilon (2005).iso")
            try FileManager.default.removeItem(atPath: z + "/Epsilon (2005).iso")
            e = try await k.einlesen(quellen)
            #expect(e.titelNeu == 0, "\(e)")
            #expect(!FileManager.default.fileExists(atPath: z + "/Epsilon (2005).iso" + Protokoll.sidecarEndung))
            let t = try Self.titel(k)
            #expect(t.count == 1 && t.first?.id == Katalog.titelKennung(eps), "\(t.map(\.titel))")
            #expect(try k.db.texte("SELECT COUNT(DISTINCT ort) FROM fassung WHERE titel = ?", String(eps)).first == "2")
        }
    }
}
