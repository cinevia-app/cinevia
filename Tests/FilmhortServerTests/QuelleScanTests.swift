import FilmhortKern
import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_server

private typealias H = HTTPTests

private final class Gesammelt: @unchecked Sendable {
    private let sperre = NSLock()
    private var liste: [String] = []
    func dazu(_ s: String) { sperre.lock(); liste.append(s); sperre.unlock() }
    var alle: [String] { sperre.lock(); defer { sperre.unlock() }; return liste }
}

/// `POST /quellen/{id}/scannen` und `GET /quellen/{id}/inhalt` (Server-Sitzung 26, Auftrag 20 Punkt 2).
@Suite("Quellen scannen und Inhalt", .serialized, .timeLimit(.minutes(3)))
struct QuelleScanTests {
    fileprivate static func warteFertig(_ u: H.Umgebung, _ id: String) async throws -> Auftrag {
        // bis 60 s: mit Pruefsummen und unter der Last des vollen Laufs (Debug-Build) dauert es
        for _ in 0..<1200 {
            let a = try Protokoll.decoder.decode(Auftrag.self, from: Data(try await H.curl(u, "/api/v1/auftraege/\(id)").koerper))
            if a.status == .fertig || a.status == .fehler { return a }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw CancellationError()
    }

    fileprivate static func post(_ u: H.Umgebung, _ pfad: String, _ json: String? = nil, token: String? = nil) async throws -> H.Antwort {
        var a = ["-X", "POST"]
        if let json { a += ["-H", "Content-Type: application/json", "--data", json] }
        if let token { a += ["-H", "Authorization: Bearer \(token)"] }
        return try await H.curl(u, pfad, a, anmelden: token == nil)
    }

    @Test func scannenLegtAuftragAnUndLiestEin() async throws {
        try await H.mitServer { u in
            let k = u.dienste.katalog
            let q = try #require(k.quellen.first)
            try schreibe(q.pfad + "/neu/Film (2020).mkv", Array(repeating: 7, count: 2048))
            let typen = Gesammelt()
            u.dienste.katalog.ereignisse!.beobachten { typ, _ in typen.dazu(typ) }
            let r = try await Self.post(u, "/api/v1/quellen/\(q.id)/scannen")
            #expect(r.status == 202, "\(String(decoding: r.koerper, as: UTF8.self))")
            let a = try Protokoll.decoder.decode(Auftrag.self, from: Data(r.koerper))
            #expect(a.art == .scan && a.quelleId == q.id && [.wartet, .laeuft, .fertig].contains(a.status))
            #expect(r.kopf["location"] == "/api/v1/auftraege/\(a.id)")
            let fertig = try await Self.warteFertig(u, a.id)
            #expect(fertig.status == .fertig && fertig.meldungCode == "scan_fertig" && fertig.fortschritt == 1, "\(fertig)")
            #expect(fertig.meldungWerte?["neu"] == .ganz(1) && fertig.begonnenAm != nil && fertig.beendetAm != nil)
            #expect(try k.fassungKennungen()["neu/Film (2020).mkv"] != nil)
            // Ereignisse scan.begonnen und scan.beendet mit der Kennung
            let t = typen.alle
            #expect(t.contains("scan.begonnen") && t.contains("scan.beendet"), "\(t)")
            // Scans fehlen in der Warteschlange des Umwandlers
            let ue = try Protokoll.decoder.decode(Auftragsuebersicht.self, from: Data(try await H.curl(u, "/api/v1/auftraege/uebersicht").koerper))
            #expect(ue.anzahl["fertig"] == nil)
        }
    }

    /// Auftrag 21 Punkt 3: SHA-256 der ganzen Dateien, in `inhalt`, `Datei`, Sidecar; faellt bei Aenderung weg.
    @Test func scannenMitPruefsummen() async throws {
        try await H.mitServer { u in
            let k = u.dienste.katalog
            let q = try #require(k.quellen.first)
            // ueber mehrere Stuecke (1 MiB) und mit Rest
            let inhalt = (0..<(3 << 20) + 17).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 9) }
            try schreibe(q.pfad + "/serie/a.mkv", inhalt)
            // die duenne Datei mit 5 GB laesst der Test aus (im Debug-Build zu langsam)
            try FileManager.default.removeItem(atPath: q.pfad + "/gross.m2ts")
            let r = try await Self.post(u, "/api/v1/quellen/\(q.id)/scannen", #"{"pruefsummen":true}"#)
            #expect(r.status == 202)
            let a = try await Self.warteFertig(u, try Protokoll.decoder.decode(Auftrag.self, from: Data(r.koerper)).id)
            #expect(a.status == .fertig && a.meldungCode == "scan_fertig_mit_pruefsummen" && a.fortschritt == 1, "\(a)")
            let medien = try FileManager.default.subpathsOfDirectory(atPath: q.pfad)
                .filter { !$0.hasPrefix(".") && ["video", "abbild"].contains(Medienart.art($0)) && !$0.hasSuffix(".teil") }
            #expect(a.meldungWerte?["pruefsummen"] == .ganz(medien.count) && a.meldungWerte?["uebersprungen"] == .ganz(0), "\(a) \(medien)")
            func liste() async throws -> [String: Quelleneintrag] {
                let l = try Protokoll.decoder.decode(Quelleninhalt.self, from: Data(try await H.curl(u, "/api/v1/quellen/\(q.id)/inhalt").koerper))
                return Dictionary(uniqueKeysWithValues: l.eintraege.map { ($0.pfad, $0) })
            }
            var l = try await liste()
            let soll = hex(SHA256.hash(inhalt)).lowercased()
            #expect(l["serie/a.mkv"]?.sha256 == soll)
            let klein = try Array(Data(contentsOf: URL(fileURLWithPath: q.pfad + "/klein.mkv")))
            #expect(l["klein.mkv"]?.sha256 == hex(SHA256.hash(klein)).lowercased())
            // Datei und Speicherort der Fassung, Sidecar
            let id = try #require(u.ids["klein.mkv"])
            let d = try Protokoll.decoder.decode(Datei.self, from: Data(try await H.curl(u, "/api/v1/dateien/\(id)").koerper))
            #expect(d.sha256 == l["klein.mkv"]?.sha256 && d.speicherorte.first?.sha256 == d.sha256)
            if k.sidecarsAn {
                let sc = try #require(try SidecarJeDatei.lesen(zu: q.pfad + "/klein.mkv"))
                #expect(sc.datei.sha256 == d.sha256)
            }
            // Ein zweiter Scan rechnet nichts mehr
            let r2 = try await Self.post(u, "/api/v1/quellen/\(q.id)/scannen", #"{"pruefsummen":true,"pfad":"serie"}"#)
            let a2 = try await Self.warteFertig(u, try Protokoll.decoder.decode(Auftrag.self, from: Data(r2.koerper)).id)
            #expect(a2.meldungWerte?["pruefsummen"] == .ganz(0), "\(a2)")
            // Geaendert: die Summe faellt weg
            try schreibe(q.pfad + "/serie/a.mkv", inhalt + [1, 2, 3])
            try await k.einlesen(k.quellen)
            l = try await liste()
            #expect(l["serie/a.mkv"]?.sha256 == nil && l["klein.mkv"]?.sha256 != nil)
        }
    }

    /// Ausserhalb des Nachtfensters wartet der Scan; abbrechen beendet ihn als `abgebrochen`.
    @Test func pruefsummenWartenAufsNachtfensterUndAbbrechen() async throws {
        try await H.mitServer { u in
            let k = u.dienste.katalog
            let q = try #require(k.quellen.first)
            let m = Nachtfenster.minute(Posix.jetzt)
            let fenster = Katalog.uhrzeit((m + 120) % 1440) + "-" + Katalog.uhrzeit((m + 180) % 1440)
            k.umwandlungEinstellen(nachtfenster: Nachtfenster(fenster), reihenfolge: "weiterschauen", gleichzeitig: nil, jeTag: nil)
            k.pruefWarteTakt = 0.05
            let r = try await Self.post(u, "/api/v1/quellen/\(q.id)/scannen", #"{"pruefsummen":true}"#)
            let id = try Protokoll.decoder.decode(Auftrag.self, from: Data(r.koerper)).id
            var a: Auftrag?
            for _ in 0..<200 {
                a = try Protokoll.decoder.decode(Auftrag.self, from: Data(try await H.curl(u, "/api/v1/auftraege/\(id)").koerper))
                if a?.meldungCode == "scan_pruefsummen_wartet" { break }
                try await Task.sleep(for: .milliseconds(50))
            }
            #expect(a?.status == .laeuft && a?.meldungCode == "scan_pruefsummen_wartet" && a?.meldungWerte?["nachtfenster"] == .text(fenster), "\(String(describing: a))")
            #expect(try await Self.post(u, "/api/v1/quellen/\(q.id)/scannen").status == 409)
            #expect(try await H.curl(u, "/api/v1/auftraege/\(id)", ["-X", "DELETE"]).status == 200)
            try await Task.sleep(for: .milliseconds(300))
            let b = try Protokoll.decoder.decode(Auftrag.self, from: Data(try await H.curl(u, "/api/v1/auftraege/\(id)").koerper))
            #expect(b.status == .abgebrochen, "\(b)")
            let l = try Protokoll.decoder.decode(Quelleninhalt.self, from: Data(try await H.curl(u, "/api/v1/quellen/\(q.id)/inhalt").koerper))
            #expect(l.eintraege.allSatisfy { $0.sha256 == nil })
            #expect(try await Self.post(u, "/api/v1/quellen/\(q.id)/scannen").status == 202)
        }
    }

    @Test func zweiterScanIst409() async throws {
        try await H.mitServer { u in
            let k = u.dienste.katalog
            let q = try #require(k.quellen.first)
            // ein offener Scan, der (noch) nicht laeuft
            let offen = try k.scanAnlegen(q, unterordner: nil, pruefsummen: false, jetzt: Posix.jetzt)
            #expect(throws: ScanFehler.self) { try k.scanAnlegen(q, unterordner: nil, pruefsummen: false, jetzt: Posix.jetzt) }
            let r = try await Self.post(u, "/api/v1/quellen/\(q.id)/scannen")
            let f = try Protokoll.decoder.decode(Fehler.self, from: Data(r.koerper))
            #expect(r.status == 409 && f.code == .scanLaeuft && f.auftragId == offen.id && f.detailCode == "scan_laeuft_schon", "\(f)")
            // nach einem Neustart ist er verloren
            try k.offeneScansBeenden(jetzt: Posix.jetzt)
            let nummer = try #require(Zugang.nummer(offen.id, praefix: "auf-"))
            let a = try #require(try k.auftrag(nummer))
            #expect(a.status == .fehler && a.meldungCode == "scan_neustart")
            #expect(try await Self.post(u, "/api/v1/quellen/\(q.id)/scannen").status == 202)
        }
    }

    @Test func pfadNurUnterordnerUndRechte() async throws {
        try await H.mitServer { u in
            let k = u.dienste.katalog
            let q = try #require(k.quellen.first)
            try schreibe(q.pfad + "/serie/a.mkv", Array(repeating: 1, count: 100))
            try await k.einlesen(k.quellen)
            #expect(try k.fassungKennungen()["serie/a.mkv"] != nil)
            // ausserhalb geloescht, innerhalb neu: nur der Unterordner zaehlt
            try FileManager.default.removeItem(atPath: q.pfad + "/klein.mkv")
            try schreibe(q.pfad + "/serie/b.mkv", Array(repeating: 2, count: 100))
            let r = try await Self.post(u, "/api/v1/quellen/\(q.id)/scannen", #"{"pfad":"serie/"}"#)
            let a = try await Self.warteFertig(u, try Protokoll.decoder.decode(Auftrag.self, from: Data(r.koerper)).id)
            #expect(a.status == .fertig && a.parameter?["pfad"] == .text("serie") && a.meldungWerte?["gesamt"] == .ganz(2), "\(a)")
            let ids = try k.fassungKennungen()
            #expect(ids["serie/b.mkv"] != nil && ids["klein.mkv"] != nil)
            for (pfad, status, code) in [("../x", 400, "unterordner"), ("/etc", 400, "unterordner"), (".verwaist", 400, "unterordner"),
                                         ("gibtesnicht", 404, "ordner_unbekannt")] {
                let f = try await Self.post(u, "/api/v1/quellen/\(q.id)/scannen", #"{"pfad":"\#(pfad)"}"#)
                #expect(f.status == status && String(decoding: f.koerper, as: UTF8.self).contains(code), "\(pfad)")
            }
            #expect(try await Self.post(u, "/api/v1/quellen/qu-gibtesnicht/scannen").status == 404)
            #expect(try await Self.post(u, "/api/v1/quellen/\(q.id)/scannen", "kein json").status == 400)
            let (_, lesen) = try u.dienste.zugang.anlegen(name: "lesen", rechte: [.lesen, .verwalten], jetzt: Posix.jetzt)
            #expect(try await Self.post(u, "/api/v1/quellen/\(q.id)/scannen", token: lesen).status == 403)
            #expect(try await H.curl(u, "/api/v1/quellen/\(q.id)/scannen").status == 405)
        }
    }

    @Test func inhaltMitSidecarZustand() async throws {
        try await H.mitServer { u in
            let k = u.dienste.katalog
            let q = try #require(k.quellen.first)
            try schreibe(q.pfad + "/klein.mkv" + Protokoll.sidecarEndung, Array("{}".utf8))
            try schreibe(q.pfad + "/weg.iso" + Protokoll.sidecarEndung, Array("{}".utf8))
            try schreibe(q.pfad + "/info.txt", Array("x".utf8))
            try schreibe(q.pfad + "/.verwaist/alt.mkv", Array("x".utf8))
            let r = try await H.curl(u, "/api/v1/quellen/\(q.id)/inhalt")
            #expect(r.status == 200)
            let l = try Protokoll.decoder.decode(Quelleninhalt.self, from: Data(r.koerper))
            let nach = Dictionary(uniqueKeysWithValues: l.eintraege.map { ($0.pfad, $0) })
            #expect(l.eintraege.map(\.pfad) == l.eintraege.map(\.pfad).sorted() && nach[".verwaist/alt.mkv"] == nil)
            #expect(nach["klein.mkv"]?.sidecar == "vorhanden" && nach["klein.mkv"]?.dateiIds == [u.ids["klein.mkv"]!] && nach["klein.mkv"]?.medienart == .video)
            #expect(nach["gross.m2ts"]?.sidecar == "fehlt" && nach["info.txt"]?.medienart == .sonstige && nach["info.txt"]?.sidecar == nil)
            #expect(nach["weg.iso.mediathek.json"]?.sidecar == "verwaist" && nach["klein.mkv.mediathek.json"]?.sidecar == nil)
            // Filter und Seiten
            let v = try Protokoll.decoder.decode(Quelleninhalt.self, from: Data(try await H.curl(u, "/api/v1/quellen/\(q.id)/inhalt?sidecar=verwaist").koerper))
            #expect(v.eintraege.map(\.pfad) == ["weg.iso.mediathek.json"])
            let m = try Protokoll.decoder.decode(Quelleninhalt.self, from: Data(try await H.curl(u, "/api/v1/quellen/\(q.id)/inhalt?medienart=video").koerper))
            #expect(!m.eintraege.isEmpty && m.eintraege.allSatisfy { $0.medienart == .video })
            let s1 = try Protokoll.decoder.decode(Quelleninhalt.self, from: Data(try await H.curl(u, "/api/v1/quellen/\(q.id)/inhalt?limit=2").koerper))
            let weiter = try #require(s1.weiter)
            let s2 = try Protokoll.decoder.decode(Quelleninhalt.self, from: Data(try await H.curl(u, "/api/v1/quellen/\(q.id)/inhalt?limit=2&nach=\(weiter)").koerper))
            #expect(s1.eintraege.count == 2 && s2.eintraege.first?.pfad == l.eintraege[2].pfad)
            #expect(try await H.curl(u, "/api/v1/quellen/\(q.id)/inhalt?medienart=film").status == 400)
            #expect(try await H.curl(u, "/api/v1/quellen/\(q.id)/inhalt?sidecar=ja").status == 400)
            #expect(try await H.curl(u, "/api/v1/quellen/\(q.id)/inhalt?pfad=..").status == 400)
            #expect(try await H.curl(u, "/api/v1/quellen/\(q.id)/inhalt?pfad=nichtda").status == 404)
            // Recht verwalten, nicht pflegen
            let (_, pflegen) = try u.dienste.zugang.anlegen(name: "pflegen", rechte: [.lesen, .pflegen], jetzt: Posix.jetzt)
            #expect(try await H.curl(u, "/api/v1/quellen/\(q.id)/inhalt", ["-H", "Authorization: Bearer \(pflegen)"], anmelden: false).status == 403)
        }
    }
}
