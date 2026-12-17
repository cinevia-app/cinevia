import Foundation
import NIOConcurrencyHelpers
import Testing
@testable import filmhort_server

/// Pi-Befund Sitzung 10: eine Wikidata-Antwort riss nach 256 KiB ab, kam als 200 an und lag 30 Tage
/// im Zwischenspeicher. Jetzt: Inhalt pruefen, nur Gueltiges merken, Ungueltiges neu holen.
@Suite("Ablage: unvollstaendige Antworten", .timeLimit(.minutes(2)))
struct AblageTests {
    static let ganz = #"{"results":{"bindings":[]}}"#
    static let halb = #"{"results":{"bindi"#

    @Test func abgeschnittenesJSONWirdNeuGeholt() async throws {
        try await mitTempVerzeichnis { v in
            let ablage = try Ablage(verzeichnis: v)
            ablage.pauseOhneAngabe = 1
            let n = NIOLockedValueBox(0)
            ablage.abrufer = { _, _, _ in
                let i = n.withLockedValue { $0 += 1; return $0 }
                return .init(status: 200, typ: "application/sparql-results+json", koerper: Array((i == 1 ? Self.halb : Self.ganz).utf8))
            }
            let r = try await ablage.text("https://query.wikidata.org/sparql?a", abstand: .milliseconds(10), gueltig: Abgleich.istJSON)
            #expect(r.status == 200 && r.text == Self.ganz && n.withLockedValue { $0 } == 2)
            // jetzt aus dem Speicher
            _ = try await ablage.text("https://query.wikidata.org/sparql?a", abstand: .milliseconds(10), gueltig: Abgleich.istJSON)
            #expect(n.withLockedValue { $0 } == 2)
        }
    }

    @Test func immerAbgeschnittenGibtFehlerUndMerktNichts() async throws {
        try await mitTempVerzeichnis { v in
            let ablage = try Ablage(verzeichnis: v)
            ablage.pauseOhneAngabe = 1
            ablage.abrufer = { _, _, _ in .init(status: 200, typ: "text/html", koerper: Array("<html>\n<body>Too many requests".utf8)) }
            do {
                _ = try await ablage.text("https://query.wikidata.org/sparql?b", abstand: .milliseconds(10), gueltig: Abgleich.istJSON)
                Issue.record("kein Fehler")
            } catch let f as Ablage.Ungueltig {
                #expect(f.status == 200 && f.typ == "text/html" && f.anfang == "<html> <body>Too many requests")
                #expect("\(f)".contains("query.wikidata.org: Status 200, text/html"))
            }
            #expect(try ablage.eintrag("https://query.wikidata.org/sparql?b") == nil)
        }
    }

    /// Ein schon gespeicherter kaputter Eintrag (wie am Pi) gilt als nicht vorhanden.
    @Test func kaputterEintragImSpeicher() async throws {
        try await mitTempVerzeichnis { v in
            let ablage = try Ablage(verzeichnis: v)
            let n = NIOLockedValueBox(0)
            ablage.abrufer = { _, _, _ in
                let i = n.withLockedValue { $0 += 1; return $0 }
                return .init(status: 200, koerper: Array((i == 1 ? Self.halb : Self.ganz).utf8))
            }
            _ = try await ablage.text("https://query.wikidata.org/sparql?c", abstand: .milliseconds(10))   // ohne Pruefung gemerkt
            let r = try await ablage.text("https://query.wikidata.org/sparql?c", abstand: .milliseconds(10), gueltig: Abgleich.istJSON)
            #expect(r.text == Self.ganz && n.withLockedValue { $0 } == 2)
        }
    }

    @Test func fehlerstatusMitKoerperanfang() async throws {
        try await mitTempVerzeichnis { v in
            let ablage = try Ablage(verzeichnis: v)
            ablage.pauseOhneAngabe = 1
            ablage.abrufer = { _, _, _ in .init(status: 403, typ: "text/html", koerper: Array("<!DOCTYPE html><title>Forbidden</title>".utf8)) }
            let a = Abgleich(ablage: ablage, tmdbSchluessel: nil)
            do {
                _ = try await a.wikidataText("SELECT 1")
                Issue.record("kein Fehler")
            } catch {
                #expect("\(error)" == "Wikidata antwortet 403: <!DOCTYPE html><title>Forbidden</title>")
            }
        }
    }

    @Test func userAgentNachWikimediaRichtlinie() {
        let alt = Abruf.kontakt
        defer { Abruf.kontakt = alt }
        Abruf.kontakt = "betrieb@example.org"
        #expect(Abruf.kennung == "Cinevia/\(Version.nummer) (Medienserver; betrieb@example.org) swift-nio/2")
    }

    @Test func konfigurationMitKontakt() throws {
        let k = try JSONDecoder().decode(Teilkonfiguration.self, from: Data(#"{"abgleichKontakt": "ich@example.org"}"#.utf8))
        var c = Konfiguration()
        k.anwenden(auf: &c)
        #expect(c.abgleichKontakt == "ich@example.org")
    }
}
