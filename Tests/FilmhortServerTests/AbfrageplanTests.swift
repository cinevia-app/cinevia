import Foundation
import Testing
@testable import filmhort_server

/// Jede SQL-Abfrage des Katalogs mit `WHERE` gegen einen leeren Katalog durch `EXPLAIN QUERY PLAN`:
/// Abfragen, die nur eine Zeile oder wenige suchen, duerfen keine Tabelle ganz lesen (Lasttest,
/// offen.md 56). Die Abfragen kommen aus dem Quelltext (`anweisung("...")`, `texte("...")`).
@Suite("Abfrageplaene: Indizes", .timeLimit(.minutes(2)))
struct AbfrageplanTests {
    static var quelltext: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/filmhort-server")
    }

    /// SQL-Texte ohne Interpolation mit WHERE.
    static func abfragen() throws -> [(datei: String, sql: String)] {
        let basis = quelltext.path
        let dateien = try #require(FileManager.default.enumerator(atPath: basis)).compactMap { $0 as? String }.filter { $0.hasSuffix(".swift") }
        var r: [(String, String)] = []
        // einzeilige Texte und """-Bloecke, die mit SELECT, UPDATE oder DELETE anfangen
        let muster = try NSRegularExpression(pattern: #"\"\"\"\s*\n((?:.|\n)*?)\"\"\"|\"((?:SELECT|UPDATE|DELETE)(?:[^"\\\n]|\\.)*)\""#)
        for d in dateien.sorted() {
            let text = try String(contentsOfFile: basis + "/" + d, encoding: .utf8)
            for m in muster.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                let bereich = m.range(at: 1).location != NSNotFound ? m.range(at: 1) : m.range(at: 2)
                guard let b = Range(bereich, in: text) else { continue }
                let sql = text[b].split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
                let gross = sql.uppercased()
                guard gross.hasPrefix("SELECT") || gross.hasPrefix("UPDATE") || gross.hasPrefix("DELETE"),
                      gross.contains(" WHERE "), !sql.contains("\\(") else { continue }
                r.append((d, sql))
            }
        }
        return r
    }

    /// Ganze Tabelle lesen ist hier gewollt (Abfrage betrifft alle Zeilen oder die Tabelle ist klein).
    static let erlaubt: [String] = [
        "SELECT id, identitaet FROM titel WHERE art = 'film'",
        "FROM auftrag WHERE",
        // Start: offene Scans beenden (einmal, Auftraege sind wenige Hundert)
        "UPDATE auftrag SET status = 'fehler'",
        // Uebersicht: Quellen der offenen Auftraege (Auftraege sind wenige Hundert)
        "FROM auftrag a JOIN fassung f ON f.id = a.fassung",
        "FROM abgleich WHERE poster IS NOT NULL",
        "NOT IN (SELECT",
        "pragma_table_info",
        "FROM meta WHERE",
        "FROM geraet WHERE",
        "FROM token WHERE hash",
        // Profile: eine Handvoll Zeilen
        "FROM profil WHERE",
        "sqlite_master",
        // alle Originale bzw. alle Metadaten/Plakate: liest ohnehin (fast) alles
        "FROM fassung WHERE rolle = 'original' ORDER BY id",
        // Export: alle Ableitungen (liest ohnehin alle Fassungen)
        "FROM fassung WHERE rolle <> ? ORDER BY id",
        // Nachzug verschwundener Kennungen (einmalig, Kommandozeile): alle Originalfassungen
        "FROM fassung f JOIN datei d ON d.id = f.ort WHERE f.rolle = ? ORDER BY f.id",
        // Nachzug der Doppel-Reparatur (einmal je Katalog, Start): Fassungen an fehlenden Dateien der Reparatur
        "FROM fassung f JOIN datei d ON d.id = f.ort WHERE d.fehlt IS NOT NULL AND d.geaendert = ?",
        "FROM metadaten WHERE daten <> '{}'",
        "FROM serienabgleich WHERE poster IS NOT NULL",
        "FROM serienabgleich WHERE hintergrund IS NOT NULL",
        // Einlesen ohne Aenderung (Server-Sitzung 42): vergleicht einmal je Lauf den ganzen Bestand mit den Funden,
        // damit ein Lauf, der nichts aendert, nichts schreibt (vorher je Datei ein UPDATE)
        "doppel_von IS NULL AND EXISTS (SELECT 1 FROM fassung f WHERE f.ort = datei.id) FROM datei",
        // Einlesen: alle Dateien mit veraltetem Stand bzw. alle Speicherorte
        "WHERE coalesce(technik_stand, '')",
        "lower(pfad) LIKE",
        "lower(playlist) LIKE",
        "DELETE FROM datei WHERE gesehen <> ?",
        // Doppel einmal je Einlesen (OR ueber zwei Teilindizes; die innere Abfrage nutzt datei_knoten)
        "WHERE d.knoten IN (SELECT knoten FROM datei",
        // Zuordnung nachziehen: alle Titel mit genau einer Fassung
        "WHERE (SELECT count(*) FROM fassung x WHERE x.titel = t.id) = 1",
        // Untertitel nachts (Server-Sitzung 59): Bildspuren stehen nur im JSON der Technik, also alle Fassungen einmal
        // durchsehen; nur im Nachtfenster, mit Umwandler, hoechstens alle 5 Minuten (am Pi rund 1.500 Fassungen)
        "(f.technik LIKE '%\"pgs\"%' OR f.technik LIKE '%\"vobsub\"%')",
        // Standbilder und Logos (Server-Sitzung 73): Titelliste und Planer lesen alle Hintergruende bzw. Logos einmal,
        // der Planer alle Fassungen (nur im Nachtfenster, hoechstens alle 5 Minuten, wie die Untertitel)
        "FROM abgleich WHERE hintergrund IS NOT NULL",
        "FROM logo WHERE adresse IS NOT NULL",
        // Freigabe der Standbilder (Auftrag 68): Titelliste und /standbilder lesen die kleine Tabelle der Standbilder ganz
        "FROM hintergrundbild WHERE freigabe =",
        "FROM fassung f JOIN datei d ON d.id = f.ort WHERE d.fehlt IS NULL AND d.doppel_von IS NULL",
    ]

    @Test func keineVollenTabellenlaeufe() async throws {
        try await mitTempVerzeichnis { v in
            let k = try Katalog(pfad: v + "/k.sqlite")
            let abfragen = try Self.abfragen()
            #expect(abfragen.count > 30, "nur \(abfragen.count) Abfragen gefunden")
            var funde: [String] = []
            for (datei, sql) in abfragen where !Self.erlaubt.contains(where: { sql.contains($0) }) {
                let plan: [String]
                do {
                    plan = try k.db.mitSperre { () throws -> [String] in
                        let s = try k.db.anweisung("EXPLAIN QUERY PLAN " + sql)
                        var z: [String] = []
                        while try s.zeile() { z.append(s.text(3)) }
                        return z
                    }
                } catch { continue }   // Tabelle aus einer anderen Datenbank (zugang, abgleich)
                for z in plan where z.hasPrefix("SCAN ") && !z.contains("USING") {
                    funde.append("\(datei): \(z) <- \(sql)")
                }
            }
            #expect(funde.isEmpty, "Volle Tabellenlaeufe:\n\(funde.joined(separator: "\n"))")
        }
    }
}
