@testable import Beispielkatalog
import FilmhortProtokoll
import Foundation
import Testing

/// Regeln in `Faehigkeiten` beim Aushandeln, und die Plattform-Beispiele in openapi.yaml stimmen mit
/// den Profilen des Beispielkatalogs ueberein.
@Suite("Aushandeln mit Regeln")
struct RegelnTests {
    /// Beispiele aus openapi.yaml, wie sie FilmhortProtokoll fuer seine Tests auszieht.
    static func beispiel(_ ort: String) throws -> JSONWert {
        let pfad = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../FilmhortProtokoll/Tests/FilmhortProtokollTests/Beispiele.json").standardized
        let alle = try JSONWert.lies(Data(contentsOf: pfad))["beispiele"]?.liste ?? []
        return try #require(alle.first { $0["ort"]?.text == ort }?["wert"], "\(ort) fehlt")
    }

    @Test(arguments: [("apple_tv", "ger-wohnzimmer"), ("webos", "ger-schlafzimmer"), ("tizen", "ger-kueche"), ("android_tv", "ger-shield")])
    func profilGleichBeispiel(_ name: String, _ geraet: String) throws {
        let anfrage = try Self.beispiel("POST /wiedergabe/aushandeln anfrage \(name)").als(AushandelnAnfrage.self)
        let g = try #require(Beispieldaten.geraete.first { $0.id == geraet })
        #expect(anfrage.geraetId == geraet)
        #expect(anfrage.faehigkeiten == g.faehigkeiten, "\(name): Profil in openapi.yaml und Beispieldaten weichen ab")
    }

    @Test func antwortbeispielWebOSIstAusgabeDesKatalogs() async throws {
        let soll = try Self.beispiel("POST /wiedergabe/aushandeln antwort 200 regeln_webos")
        let ist = try JSONWert.aus(await Katalog().handleAus(titelID: "tit-0006", geraetID: "ger-schlafzimmer"))
        #expect(soll.abweichung(zu: ist) == nil, "\(soll.abweichung(zu: ist) ?? "")")
    }

    func erstes(_ titel: String, _ geraet: String) async throws -> Angebot {
        try #require(try await Katalog().handleAus(titelID: titel, geraetID: geraet).angebote.first)
    }

    @Test func webOSUHDOhneDTSundOhneDV() async throws {
        let a = try await erstes("tit-0006", "ger-schlafzimmer")
        #expect(a.eignung == .eingeschraenkt)
        #expect(a.hdrEffektiv == .hdr10)
        #expect(a.audio?.map(\.codec) == [.eac3], "DTS-HD und DTS-Kern faellt die UHD-Regel")
        #expect(a.einschraenkungen?.compactMap(\.regel).sorted() == [0, 1])
        #expect(a.untertitel?.first?.weg == .bilder)
    }

    @Test func webOSFHDBehaeltDTS() async throws {
        // The Divide (1080p) auf webOS: UHD-Regel greift nicht, DTS-HD bleibt
        let a = try await erstes("tit-0001", "ger-schlafzimmer")
        #expect(a.audio?.contains { $0.codec == .dtshd } == true)
        #expect(a.einschraenkungen?.contains { $0.regel != nil } != true)
    }

    @Test func androidTVReichtDurchAberKeinDVausMKV() async throws {
        let a = try await erstes("tit-0006", "ger-shield")
        #expect(a.audio?.first?.codec == .dtshd)
        #expect(a.hdrEffektiv == .hdr10)
        #expect(a.einschraenkungen?.first?.code == .hdrRueckfall)
        #expect(a.einschraenkungen?.first?.regel == 0)
        #expect(a.untertitel?.first?.weg == .eingebettet)
    }

    @Test func appleTVZeigtDVausMKV() async throws {
        let a = try await erstes("tit-0006", "ger-wohnzimmer")
        #expect(a.hdrEffektiv == .dv8)
        #expect(a.einschraenkungen?.allSatisfy { $0.regel == nil } == true)
    }

    @Test func tizenOhneDVohneRegelgrund() async throws {
        // Tizen kann gar kein DV: Rueckfall ohne Regel, weil nie gemeldet
        let a = try await erstes("tit-0006", "ger-kueche")
        #expect(a.hdrEffektiv == .hdr10)
        #expect(a.einschraenkungen?.first { $0.code == .hdrRueckfall }?.regel == nil)
    }

    @Test func untertitelRegelJeContainer() async throws {
        // Apple TV: in MKV PGS eingebettet, ueber HLS (Regel) nur als Bild-Zeitplan
        let k = Katalog()
        var f = Beispieldaten.appleTV
        f.container = [.hls]
        let a = try #require(try await k.handleAus(titelID: "tit-0006", faehigkeiten: f, sprachen: ["de"]).angebote.first)
        #expect(a.art == .remux)
        #expect(a.untertitel?.first?.weg == .bilder)
        let grund = try #require(a.einschraenkungen?.first { $0.code == .untertitel })
        #expect(grund.regel == 0)
    }
}
