import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_server

#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Long Polling `POST /auftraege/abholen` (Server-Sitzung 51): ein Auftrag geht nie an eine Verbindung, die der
/// Umwandler schon geschlossen hat. Vorher hing er nach dem Ende eines Umwandlers bis zum Ablauf der Frist als `laeuft`
/// (Testserver: zweimal je 600 s).
@Suite("Abholen ohne Abholer", .serialized, .timeLimit(.minutes(3)))
struct AbholenTests {
    /// Schickt die Anfrage ganz und gibt die offene Verbindung zurueck, ohne die Antwort zu lesen.
    static func schicken(port: Int, _ anfrage: String) -> Int32 {
        let fd = socket(AF_INET, tcpSocketTyp, 0)
        var a = sockaddr_in()
        a.sin_family = sa_family_t(AF_INET)
        a.sin_port = in_port_t(UInt16(port).bigEndian)
        a.sin_addr.s_addr = inet_addr("127.0.0.1")
        let r = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        if r == 0 {
            let b = Array(anfrage.utf8)
            _ = b.withUnsafeBytes { send(fd, $0.baseAddress, $0.count, FuzzAnfragenTests.ohneSignal) }
        }
        return fd
    }

    @Test func geschlosseneVerbindungBekommtKeinenAuftrag() async throws {
        try await HTTPTests.mitServer(tls: false, anpassen: { d, _ in d.abholenWarten = 5 }) { u in
            let k = u.dienste.katalog
            let dat = try #require(u.ids["klein.mkv"])
            let n = try #require(Zugang.nummer(dat, praefix: "dat-"))
            let technik = #"{"container":"mkv","video":{"codec":"h264","breite":720,"hoehe":576,"bildrate":25,"hdr":["sdr"]},"audio":[],"untertitel":[{"spur":3,"format":"vobsub","sprache":"ger"}],"dauer":100}"#
            try k.db.ausfuehren("UPDATE fassung SET technik = '\(technik)' WHERE id = \(n)")
            k.vergessen()
            let port = u.kanal.localAddress!.port!
            func anfrage(_ pfad: String, _ text: String) -> String {
                "POST \(pfad) HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer \(u.token)\r\nContent-Type: application/json\r\n"
                    + "Content-Length: \(text.utf8.count)\r\n\r\n\(text)"
            }
            let abholen = anfrage("/api/v1/auftraege/abholen", #"{"kann": {"arten": ["untertitel_erkennen"]}, "frist": 600}"#)
            // Wie nach dem Ende eines Umwandlers: drei Abholer warten (noch nichts da) ueber eine Runde hinaus und
            // schliessen dann; der Server hat das Schliessen laengst gesehen, als der Auftrag erscheint, ihre Schleifen
            // laufen aber noch (abholenWarten 5 s). Wer sofort schliesst, endet schon in der ersten Runde.
            let offen = (0..<3).map { _ in Self.schicken(port: port, abholen) }
            try await Task.sleep(for: .milliseconds(1500))
            for fd in offen { close(fd) }
            try await Task.sleep(for: .milliseconds(300))
            let anlage = try Protokoll.decoder.decode(AuftragAnlage.self, from: Data(#"{"art": "untertitel_erkennen", "datei_id": "\#(dat)", "parameter": {"spur": 3}}"#.utf8))
            let auftrag = try k.auftragAnlegen(try await k.auftragVorbereiten(anlage), jetzt: Posix.jetzt).0
            let nummer = try #require(Zugang.nummer(auftrag.id, praefix: "auf-"))
            // Die naechste Runde jeder Schleife kommt nach hoechstens 1 s; abwarten, auch unter Last
            try await Task.sleep(for: .milliseconds(2500))
            let a = try #require(try k.auftrag(nummer))
            #expect(a.status == .wartet, "\(a.status) \(a.meldung ?? "") \(u.mitschrift.alle.suffix(3))")
            // Ein verbundener Abholer bekommt ihn danach wie sonst. Nicht nach 1,5 s Stille halb schliessen (Vorgabe von
            // `roh`): fuer den Server ist das ein gegangener Abholer, der keinen Auftrag bekommt (CI 30311 unter
            // Last: `status` nil). Darum hier bis 20 s warten.
            let r = FuzzAnfragenTests.roh(port: port, Array(abholen.utf8), warten: 20)
            #expect(r.status == 200)
            #expect(try k.auftrag(nummer)?.status == .laeuft)
        }
    }

    /// Empfang bestaetigen (Server-Sitzung 52, Auftrag 46 Punkt 2): ein Umwandler mit `empfang_bestaetigen`, der nach dem
    /// Abholen nichts meldet (stirbt, waehrend die Antwort unterwegs ist), verliert den Auftrag nach der Bestaetigungsfrist,
    /// nicht erst nach der Frist von 600 s; spaetere Meldungen von ihm ergeben `409 auftrag_neu_vergeben`. Bestaetigt
    /// er, oder schickt er das Feld nicht (aeltere Umwandler), bleibt der Auftrag bei ihm.
    @Test func ohneBestaetigungNeuVergeben() async throws {
        try await HTTPTests.mitServer(anpassen: { d, _ in d.abholenWarten = 2 }) { u in
            let k = u.dienste.katalog
            k.empfang.frist = 0.5
            let dat = try #require(u.ids["klein.mkv"])
            let n = try #require(Zugang.nummer(dat, praefix: "dat-"))
            let technik = #"{"container":"mkv","video":{"codec":"h264","breite":720,"hoehe":576,"bildrate":25,"hdr":["sdr"]},"audio":[],"untertitel":[{"spur":3,"format":"vobsub","sprache":"ger"}],"dauer":100}"#
            try k.db.ausfuehren("UPDATE fassung SET technik = '\(technik)' WHERE id = \(n)")
            k.vergessen()
            let anlage = try Protokoll.decoder.decode(AuftragAnlage.self, from: Data(#"{"art": "untertitel_erkennen", "datei_id": "\#(dat)", "parameter": {"spur": 3}}"#.utf8))
            let auftrag = try k.auftragAnlegen(try await k.auftragVorbereiten(anlage), jetzt: Posix.jetzt).0
            let nummer = try #require(Zugang.nummer(auftrag.id, praefix: "auf-"))
            func json(_ methode: String, _ pfad: String, _ text: String) async throws -> HTTPTests.Antwort {
                try await HTTPTests.curl(u, pfad, ["-X", methode, "-H", "content-type: application/json", "--data-binary", text])
            }
            let mit = #"{"kann": {"arten": ["untertitel_erkennen"]}, "frist": 600, "empfang_bestaetigen": true}"#
            let fortschritt = "/api/v1/auftraege/\(auftrag.id)/fortschritt"
            /// Bis zu 10 s auf einen Zustand warten (unter CI-Last kommt der Zeitgeber spaeter, nie frueher).
            func warte(_ bis: @escaping () throws -> Bool) async throws {
                let beginn = Date()
                while try !bis(), Date().timeIntervalSince(beginn) < 10 { try await Task.sleep(for: .milliseconds(50)) }
            }

            // 1. Abgeholt, nichts gemeldet: nach 0,5 s wieder wartend, gezaehlt, im Log
            let a = try await json("POST", "/api/v1/auftraege/abholen", mit)
            #expect(a.status == 200 && String(decoding: a.koerper, as: UTF8.self).contains(auftrag.id))
            try await warte { try k.auftrag(nummer)?.status == .wartet }
            let w = try #require(try k.auftrag(nummer))
            #expect(w.status == .wartet && w.meldung == "Umwandler hat den Empfang nicht bestaetigt, wartet wieder", "\(w)")
            #expect(k.empfang.neuVergebenStand[.nichtBestaetigt] == 1 && k.empfang.ausstehend == 0)
            #expect(u.mitschrift.alle.contains { $0.contains("\(auftrag.id): ") && $0.contains("Empfang nicht in 0.5 s bestaetigt, wartet wieder und wird neu vergeben") })
            // 2. Der alte Umwandler meldet sich doch noch: 409 auftrag_neu_vergeben, er arbeitet nicht weiter
            let spaet = try await json("PUT", fortschritt, #"{"status": "laeuft", "fortschritt": 0}"#)
            #expect(spaet.status == 409 && String(decoding: spaet.koerper, as: UTF8.self).contains(#""code":"auftrag_neu_vergeben""#),
                    "\(spaet.status) \(String(decoding: spaet.koerper, as: UTF8.self))")
            #expect(try k.auftrag(nummer)?.status == .wartet)
            // 3. Neu abgeholt und sofort bestaetigt: bleibt beim Umwandler. Ab hier 4 s Bestaetigungsfrist: zwischen Abholen
            // und Bestaetigen liegen zwei curl-Aufrufe, unter Last mehr als 0,5 s (lokal mit begrenzter Parallelitaet 2 statt
            // 1 neu vergeben); geprueft wird danach ueber die Frist hinaus wie vorher
            let frist = 4.0
            k.empfang.frist = frist
            #expect(try await json("POST", "/api/v1/auftraege/abholen", mit).status == 200)
            #expect(try await json("PUT", fortschritt, #"{"status": "laeuft", "fortschritt": 0, "meldung": "Angenommen"}"#).status == 200)
            try await Task.sleep(for: .seconds(frist + 0.7))
            #expect(try k.auftrag(nummer)?.status == .laeuft && k.empfang.ausstehend == 0)
            // 4. Aelterer Umwandler ohne das Feld: wie bisher, der Auftrag bleibt bis zur Frist bei ihm
            #expect(try await json("PUT", fortschritt, #"{"status": "wartet"}"#).status == 200)
            #expect(try await json("POST", "/api/v1/auftraege/abholen", #"{"kann": {"arten": ["untertitel_erkennen"]}, "frist": 600}"#).status == 200)
            try await Task.sleep(for: .seconds(frist + 0.7))
            #expect(try k.auftrag(nummer)?.status == .laeuft && k.empfang.ausstehend == 0)
            #expect(k.empfang.neuVergebenStand[.nichtBestaetigt] == 1)
        }
    }

    /// Nachlese ohne Zeitgeber (etwa wenn die Event-Loop endete): das naechste Abholen oder Auflisten stellt eine faellige
    /// Bestaetigung zurueck; eine Bestaetigung von einem fremden Token zaehlt nicht.
    @Test func nachleseOhneZeitgeber() async throws {
        try await HTTPTests.mitServer(tls: false) { u in
            let k = u.dienste.katalog
            let dat = try #require(u.ids["klein.mkv"])
            let n = try #require(Zugang.nummer(dat, praefix: "dat-"))
            let technik = #"{"container":"mkv","video":{"codec":"h264","breite":720,"hoehe":576,"bildrate":25,"hdr":["sdr"]},"audio":[],"untertitel":[{"spur":3,"format":"vobsub","sprache":"ger"}],"dauer":100}"#
            try k.db.ausfuehren("UPDATE fassung SET technik = '\(technik)' WHERE id = \(n)")
            k.vergessen()
            let anlage = try Protokoll.decoder.decode(AuftragAnlage.self, from: Data(#"{"art": "untertitel_erkennen", "datei_id": "\#(dat)", "parameter": {"spur": 3}}"#.utf8))
            let auftrag = try k.auftragAnlegen(try await k.auftragVorbereiten(anlage), jetzt: Posix.jetzt).0
            let nummer = try #require(Zugang.nummer(auftrag.id, praefix: "auf-"))
            _ = try #require(try k.auftragAbholen(kann: .init(arten: [.untertitelErkennen]), frist: 600, bearbeiter: "u", token: 7, jetzt: Posix.jetzt))
            let jetzt = Double(Posix.jetzt)
            k.empfang.erwarten(nummer, token: 7, jetzt: jetzt - 10)
            k.empfang.bestaetigen(nummer, token: 8)                             // fremdes Token: zaehlt nicht
            #expect(k.empfang.ausstehend == 1)
            _ = try k.auftraege(status: [], art: nil, limit: 10, ab: 0, jetzt: Posix.jetzt)
            #expect(try k.auftrag(nummer)?.status == .wartet && k.empfang.ausstehend == 0)
            #expect(k.empfang.warEntzogen(nummer, token: 7) && !k.empfang.warEntzogen(nummer, token: 8))
            #expect(throws: AuftragsFehler.nichtZugeteilt(Meldung("auftrag_neu_vergeben", ["auftrag_id": .text(auftrag.id), "status": .text("wartet")]))) {
                try k.auftragMelden(nummer, AuftragMeldung(status: .laeuft, fortschritt: 0), token: 7, jetzt: Posix.jetzt)
            }
            #expect(throws: AuftragsFehler.nichtZugeteilt(Meldung("auftrag_nicht_zugeteilt", ["auftrag_id": .text(auftrag.id), "status": .text("wartet")]))) {
                try k.auftragMelden(nummer, AuftragMeldung(status: .laeuft, fortschritt: 0), token: 8, jetzt: Posix.jetzt)
            }
        }
    }

    /// Zurueckgeben nur, solange der Auftrag noch diesem Token zugeteilt ist und kein Ergebnis hat.
    @Test func zurueckgebenNurFuerDenEigenen() async throws {
        try await HTTPTests.mitServer(tls: false) { u in
            let k = u.dienste.katalog
            let dat = try #require(u.ids["klein.mkv"])
            let n = try #require(Zugang.nummer(dat, praefix: "dat-"))
            let technik = #"{"container":"mkv","video":{"codec":"h264","breite":720,"hoehe":576,"bildrate":25,"hdr":["sdr"]},"audio":[],"untertitel":[{"spur":3,"format":"vobsub","sprache":"ger"}],"dauer":100}"#
            try k.db.ausfuehren("UPDATE fassung SET technik = '\(technik)' WHERE id = \(n)")
            k.vergessen()
            let anlage = try Protokoll.decoder.decode(AuftragAnlage.self, from: Data(#"{"art": "untertitel_erkennen", "datei_id": "\#(dat)", "parameter": {"spur": 3}}"#.utf8))
            let auftrag = try k.auftragAnlegen(try await k.auftragVorbereiten(anlage), jetzt: Posix.jetzt).0
            let nummer = try #require(Zugang.nummer(auftrag.id, praefix: "auf-"))
            #expect(try k.auftragZurueckgeben(nummer, token: 7) == nil)          // wartet ohnehin
            let geholt = try #require(try k.auftragAbholen(kann: .init(arten: [.untertitelErkennen]), frist: 600, bearbeiter: "u", token: 7, jetzt: Posix.jetzt))
            #expect(geholt.id == auftrag.id && geholt.status == .laeuft)
            #expect(try k.auftragZurueckgeben(nummer, token: 8) == nil)          // fremdes Token
            #expect(try k.auftrag(nummer)?.status == .laeuft)
            let zurueck = try #require(try k.auftragZurueckgeben(nummer, token: 7))
            #expect(zurueck.status == .wartet && zurueck.meldung == "Umwandler war nicht mehr verbunden, wartet wieder")
            #expect(try k.auftragZurueckgeben(nummer, token: 7) == nil)          // nur einmal
        }
    }
}
