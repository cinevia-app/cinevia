@testable import Beispielkatalog
import FilmhortMCP
import FilmhortProtokoll
import Foundation
import Testing

/// `untertitel_erkennen` im Beispielserver (Server-Sitzung 48, Auftrag 42 Punkt 3): Auftrag anlegen wie am Server,
/// simulierter Umwandler mit Fortschritt, Ergebnis als Spur ab 10001 (WebVTT), `fehlt: tesseract` abschaltbar.
@Suite("Untertitel erkennen")
struct ErkennenTests {
    /// (`code`, `detail_code`, Grund in `detail_werte.meldung_code`) wie am Server bei `feld_ungueltig`.
    static func fehler(_ f: () async throws -> Void) async -> (code: String?, detail: String?, grund: String?) {
        do { try await f(); return (nil, nil, nil) } catch let e as WerkzeugFehler {
            return (e.daten?["code"]?.text, e.daten?["detail_code"]?.text, e.daten?["detail_werte"]?["meldung_code"]?.text)
        } catch { return ("\(error)", nil, nil) }
    }

    static func eingabe(_ datei: String, spur: Int) -> W.AuftragAnlegenEingabe {
        .init(art: .untertitelErkennen, dateiId: datei, parameter: ["spur": .ganz(spur)])
    }

    @Test func anlegenPruefenWieAmServer() async throws {
        let k = Katalog()
        let (a, neu) = try await k.legeAuftragAnOderVorhanden(Self.eingabe("dat-0001", spur: 3))
        #expect(neu)
        #expect(a.status == .wartet)
        #expect(a.parameter?["format"]?.text == "pgs")
        #expect(a.parameter?["tesseract_sprache"]?.text == "deu")
        #expect(a.meldungCode == "wartet_auf_umwandler")
        let (b, neu2) = try await k.legeAuftragAnOderVorhanden(Self.eingabe("dat-0001", spur: 3))
        #expect(!neu2)
        #expect(b.id == a.id)

        let unbekannt = await Self.fehler { _ = try await k.legeAuftragAn(Self.eingabe("dat-0001", spur: 99)) }
        #expect(unbekannt.code == "ungueltige_anfrage")
        #expect(unbekannt.detail == "feld_ungueltig")
        #expect(unbekannt.grund == "spur_unbekannt")
        let abbild = await Self.fehler { _ = try await k.legeAuftragAn(Self.eingabe("dat-0002", spur: 3)) }
        #expect(abbild.grund == "untertitel_erkennen_nur_datei")
        let text = await Self.fehler { _ = try await k.legeAuftragAn(Self.eingabe("dat-0001", spur: 2)) }
        #expect(text.grund == "spur_kein_bild" || text.grund == "spur_unbekannt")
    }

    @Test func simulierterUmwandlerLegtWebVTTAb() async throws {
        let k = Katalog()
        await k.umwandlerDemoSetzen(UmwandlerDemo(schritt: .milliseconds(10)))
        let vorher = await k.untertitel("dat-0001") ?? []
        let a = try await k.legeAuftragAn(Self.eingabe("dat-0001", spur: 3))
        var stand = a
        for _ in 0..<300 where stand.status != .fertig {
            try await Task.sleep(for: .milliseconds(10))
            stand = await k.auftrag(a.id) ?? stand
        }
        #expect(stand.status == .fertig)
        #expect(stand.fortschritt == 1)
        #expect(stand.meldungCode == "untertitel_erkannt")
        #expect(stand.meldungWerte?["datei"]?.text == "The Divide (2011).de.ocr.vtt")

        let nachher = await k.untertitel("dat-0001") ?? []
        #expect(nachher.count == vorher.count + 1)
        let neu = try #require(nachher.last)
        #expect(neu.spur > 10_000)
        #expect(neu.spur == max(10_000, vorher.map(\.spur).max() ?? 0) + 1)
        #expect(neu.datei == "The Divide (2011).de.ocr.vtt" && neu.erkannt == true)
        let t = try #require(await k.untertitelText("dat-0001", spur: neu.spur, format: "webvtt"))
        #expect(t.text.hasPrefix("WEBVTT"))
        #expect(t.name == "The Divide (2011).de.ocr.vtt")

        let u = await k.auftragsuebersicht().umwandler?.first
        #expect(u?.arten.contains(.untertitelErkennen) == true)
        #expect(u?.fehlt == nil)
    }

    @Test func ohneTesseractWartetDerAuftrag() async throws {
        let k = Katalog()
        await k.umwandlerDemoSetzen(UmwandlerDemo(tesseract: false, schritt: .milliseconds(5)))
        let a = try await k.legeAuftragAn(Self.eingabe("dat-0001", spur: 3))
        try await Task.sleep(for: .milliseconds(100))
        #expect(await k.auftrag(a.id)?.status == .wartet)
        let u = await k.auftragsuebersicht().umwandler?.first
        #expect(u?.fehlt == ["tesseract"])
        #expect(u?.arten.contains(.untertitelErkennen) == false)
    }

    @Test func ohneUmwandlerDemoKeinUmwandlerstand() async {
        #expect(await Katalog().auftragsuebersicht().umwandler == nil)
    }
}
