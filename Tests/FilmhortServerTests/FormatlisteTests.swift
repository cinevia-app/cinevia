import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_server

private typealias H = HTTPTests
private let testmedien = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../pruefen/testmedien").standardized.path

/// Auftrag 68 Punkt 1 (Server-Sitzung 73): `TitelKurz.formate`, `aufloesung`, `hdr` und die Filter `format`, `hdr`.
@Suite("Formate in der Titelliste", .serialized, .timeLimit(.minutes(5)))
struct FormatlisteTests {
    @Test func einstufung() {
        #expect(FormatMerkmal.stufe(breite: 3840, hoehe: 2160) == 3)
        #expect(FormatMerkmal.stufe(breite: 3840, hoehe: 1600) == 3)   // 4K ohne Balken
        #expect(FormatMerkmal.stufe(breite: 1920, hoehe: 800) == 2)    // 1080p ohne Balken
        #expect(FormatMerkmal.stufe(breite: 1280, hoehe: 720) == 2)
        #expect(FormatMerkmal.stufe(breite: 720, hoehe: 576) == 1)
        #expect(FormatMerkmal.stufe(breite: 0, hoehe: 0) == nil)

        var m = FormatMerkmal()
        #expect(m.formate == nil && m.aufloesung == nil && m.hdrListe == nil)
        m.nimm(breite: 720, hoehe: 576, hdrJSON: #"["sdr"]"#)
        #expect(m.formate == ["dvd"] && m.aufloesung == "576p" && m.hdrListe == nil)
        m.nimm(breite: 1920, hoehe: 800, hdrJSON: nil)
        #expect(m.formate == ["bluray", "dvd"] && m.aufloesung == "1080p")
        m.nimm(breite: 3840, hoehe: 2160, hdrJSON: #"["dv8", "hdr10"]"#)
        #expect(m.formate == ["uhd", "bluray", "dvd"] && m.aufloesung == "2160p")
        #expect(m.hdrListe == [.hdr10, .dv8])
        // eine schlechtere Fassung danach aendert die beste Aufloesung nicht
        m.nimm(breite: 1280, hoehe: 720, hdrJSON: nil)
        #expect(m.aufloesung == "2160p")
        var n = FormatMerkmal()
        n.nimm(breite: 1280, hoehe: 720, hdrJSON: nil)
        n.nimm(breite: 640, hoehe: 480, hdrJSON: #"[]"#)
        #expect(n.aufloesung == "720p" && n.formate == ["bluray", "dvd"])
        n.nimm(breite: nil, hoehe: nil, hdrJSON: #"["hdr10"]"#)   // ohne Video zaehlt nichts
        #expect(n.hdrListe == nil)
    }

    /// Braucht drei Testmedien (`pruefen/testmedien.sh`); fehlt eins (etwa das HDR10-Medium im oeffentlichen
    /// Export), wird der Test uebersprungen.
    @Test(.enabled(if: ["hevc10-2160p23976-hdr10.mkv", "h264-1080p23976-sdr.mkv", "h264-576p25-pal.mkv"]
        .allSatisfy { FileManager.default.fileExists(atPath: testmedien + "/" + $0) }))
    func ueberHTTP() async throws {
        try await H.mitServer(quelle: { q in
            let fm = FileManager.default
            try fm.copyItem(atPath: testmedien + "/hevc10-2160p23976-hdr10.mkv", toPath: q + "/Hochformat Eins (2001).mkv")
            try fm.copyItem(atPath: testmedien + "/h264-1080p23976-sdr.mkv", toPath: q + "/Mittelformat Zwei (2002).mkv")
            try fm.copyItem(atPath: testmedien + "/h264-576p25-pal.mkv", toPath: q + "/Kleinformat Drei (2003).mkv")
        }) { u in
            func liste(_ abfrage: String) async throws -> (status: Int, titel: [TitelKurz]) {
                let a = try await H.curl(u, "/api/v1/titel?" + abfrage)
                guard a.status == 200 else { return (a.status, []) }
                return (a.status, try Protokoll.decoder.decode(Suchergebnis.self, from: Data(a.koerper)).eintraege)
            }
            let alle = try await liste("limit=100").titel
            func eintrag(_ name: String) -> TitelKurz? { alle.first { $0.titel.contains(name) } }
            let eins = try #require(eintrag("Eins")), zwei = try #require(eintrag("Zwei")), drei = try #require(eintrag("Drei"))
            #expect(eins.formate == ["uhd"] && eins.aufloesung == "2160p" && eins.hdr == [.hdr10])
            #expect(zwei.formate == ["bluray"] && zwei.aufloesung == "1080p" && zwei.hdr == nil)
            #expect(drei.formate == ["dvd"] && drei.aufloesung == "576p" && drei.hdr == nil)

            #expect(try await liste("format=uhd").titel.map(\.id) == [eins.id])
            #expect(Set(try await liste("format=uhd&format=dvd").titel.map(\.id)) == [eins.id, drei.id])
            #expect(try await liste("hdr=true").titel.map(\.id) == [eins.id])
            let ohneHDR = try await liste("hdr=false")
            // der Testserver hat eigene Dateien daneben (gross, klein, leer)
            let ohne = Set(ohneHDR.titel.map(\.id))
            #expect(ohne.isSuperset(of: [zwei.id, drei.id]) && !ohne.contains(eins.id), "\(ohneHDR.status) \(ohneHDR.titel.map(\.titel))")
            #expect(try await liste("format=4k").status == 400)
            #expect(try await liste("hdr=ja").status == 400)

            // Rohes JSON: die Felder heissen so, wie openapi.yaml sie nennt
            let roh = String(decoding: try await H.curl(u, "/api/v1/titel?format=uhd").koerper, as: UTF8.self)
            #expect(roh.contains(#""formate":["uhd"]"#) && roh.contains(#""aufloesung":"2160p""#) && roh.contains(#""hdr":["hdr10"]"#), "\(roh)")
        }
    }
}
