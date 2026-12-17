import FilmhortKern
import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_server

private let testmedien = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../pruefen/testmedien").standardized.path

/// Titel mit Winkeln aus den Abbildern `dvd-pal-winkel` (verschachtelte Zellen, ILVU-Kette) und
/// `bdmv-winkel` (Multi-Angle-PlayItem): Titelstrom, Kapitel, Untertitel aus dem Strom und HLS liefern
/// den ersten Winkel mit den Zeiten des Titels.
@Suite("Titel mit Winkeln ueber HTTP", .enabled(if: FileManager.default.fileExists(atPath: "/usr/bin/hdiutil")
                                                && FileManager.default.fileExists(atPath: testmedien + "/dvd-pal-winkel")
                                                && FileManager.default.fileExists(atPath: testmedien + "/bdmv-winkel")),
       .timeLimit(.minutes(3)))
struct WinkelTests {
    typealias H = HTTPTests

    struct Soll: Decodable {
        struct Titel: Decodable {
            var titelstrom_bytes: Int, titelstrom_sha256: String
            var titelstrom_winkel2_bytes: Int?, titelstrom_winkel2_sha256: String?
        }
        struct Kapitel: Decodable { var start: Double }
        var titel: [Titel]?
        var kapitel: [Kapitel]
        var dauer: Double
    }

    static func soll(_ name: String) throws -> Soll {
        try JSONDecoder().decode(Soll.self, from: Data(contentsOf: URL(fileURLWithPath: testmedien + "/\(name).soll.json")))
    }

    static func hex(_ b: [UInt8]) -> String { b.map { String(format: "%02x", $0) }.joined() }

    /// Bilder der Anzeigen einer Untertitelspur, mit Warten auf die Ablage.
    static func anzeigen(_ u: H.Umgebung, _ id: String, _ spur: Int, winkel: Int? = nil) async throws -> UntertitelBilder {
        let basis = "/api/v1/dateien/\(id)/untertitel/\(spur)" + (winkel.map { "?winkel=\($0)" } ?? "")
        var plan = try await H.curl(u, basis)
        for _ in 0..<100 where plan.status == 503 {
            try await Task.sleep(for: .milliseconds(100))
            plan = try await H.curl(u, basis)
        }
        #expect(plan.status == 200, "\(id) \(spur): \(String(decoding: plan.koerper, as: UTF8.self))")
        return try Protokoll.decoder.decode(UntertitelBilder.self, from: Data(plan.koerper))
    }

    @Test func dvdUndBluray() async throws {
        try await H.mitServer(quelle: { q in
            try await StromuntertitelTests.iso("dvd-pal-winkel", q + "/dvd.iso")
            try await StromuntertitelTests.iso("bdmv-winkel", q + "/bd.iso")
        }, anpassen: { d, v in d.untertitel = Untertitel.Ablage(ordner: v + "/untertitel") }) { u in
            let dvd = try #require(u.ids["dvd.iso"]), bd = try #require(u.ids["bd.iso"])

            // DVD: Zelle 1 und die ILVU-Kette des ersten Winkels, nichts vom zweiten
            let sd = try Self.soll("dvd-pal-winkel"), t = try #require(sd.titel?.first)
            let strom = try await H.curl(u, "/api/v1/dateien/\(dvd)/titelstrom")
            #expect(strom.status == 200 && strom.kopf["content-type"] == "video/mpeg")
            #expect(strom.koerper.count == t.titelstrom_bytes && Self.hex(SHA256.hash(strom.koerper)) == t.titelstrom_sha256,
                    "\(strom.koerper.count) Bytes statt \(t.titelstrom_bytes)")
            // Bereich ueber eine ILVU-Grenze hinweg
            let mitte = t.titelstrom_bytes / 2
            let teil = try await H.curl(u, "/api/v1/dateien/\(dvd)/titelstrom", ["-H", "Range: bytes=\(mitte)-\(mitte + 99_999)"])
            #expect(teil.status == 206 && teil.koerper == Array(strom.koerper[mitte..<mitte + 100_000]))
            let dk = try await H.curl(u, "/api/v1/dateien/\(dvd)/kapitel")
            let dvdKapitel = try Protokoll.decoder.decode(Liste<Kapitel>.self, from: Data(dk.koerper)).eintraege
            #expect(dvdKapitel.map(\.start) == sd.kapitel.map(\.start), "\(dvdKapitel)")
            let datei = try Protokoll.decoder.decode(Datei.self, from: Data(try await H.curl(u, "/api/v1/dateien/\(dvd)").koerper))
            #expect(abs((datei.technik.dauer ?? 0) - sd.dauer) < 0.1, "\(String(describing: datei.technik.dauer))")

            // Untertitel aus dem Strom: Zeiten und Lage des ersten Winkels
            for (id, spur, soll) in [(dvd, 0x20, [(1.0, 2.5, 100, 460), (7.0, 8.0, 300, 500)]),
                                     (bd, 0x1200, [(1.0, 2.0, 100, 900), (7.0, 8.5, 700, 960)])] {
                let b = try await Self.anzeigen(u, id, spur)
                #expect(b.eintraege.count == soll.count, "\(id): \(b.eintraege)")
                for (e, s) in zip(b.eintraege, soll) {
                    #expect(abs(e.start - s.0) < 0.05 && abs(e.ende - s.1) < 0.05 && abs(e.x - s.2) <= 2 && abs(e.y - s.3) <= 2,
                            "\(id): \(e.start)-\(e.ende) bei \(e.x),\(e.y)")
                }
            }

            // Blu-ray: die Clips des ersten Winkels (00000, 00001), nicht 00002
            let sb = try Self.soll("bdmv-winkel")
            let clips = try ["00000", "00001"].map { Array(try Data(contentsOf: URL(fileURLWithPath: testmedien + "/bdmv-winkel/BDMV/STREAM/\($0).m2ts"))) }
            let bs = try await H.curl(u, "/api/v1/dateien/\(bd)/titelstrom")
            #expect(bs.status == 200 && bs.koerper == clips[0] + clips[1], "\(bs.status) \(bs.koerper.count)")
            let bk = try await H.curl(u, "/api/v1/dateien/\(bd)/kapitel")
            let bdKapitel = try Protokoll.decoder.decode(Liste<Kapitel>.self, from: Data(bk.koerper)).eintraege
            #expect(bdKapitel.map(\.start) == sb.kapitel.map(\.start), "\(bdKapitel)")
            let master = try await H.curl(u, "/api/v1/dateien/\(bd)/hls/master.m3u8")
            #expect(master.status == 200, "\(String(decoding: master.koerper, as: UTF8.self))")
            let v = String(decoding: try await H.curl(u, "/api/v1/dateien/\(bd)/hls/v.m3u8").koerper, as: UTF8.self)
            let dauer = v.split(separator: "\n").compactMap { $0.hasPrefix("#EXTINF:") ? Double($0.dropFirst(8).prefix { $0 != "," }) : nil }.reduce(0, +)
            #expect(abs(dauer - sb.dauer) < 0.05, "\(v)")
            let letztes = try #require(v.split(separator: "\n").last { $0.hasPrefix("v-") })
            #expect(try await H.curl(u, "/api/v1/dateien/\(bd)/hls/\(letztes)").status == 200)
        }
    }

    /// `?winkel=` (Server-Sitzung 29): Winkel 2 an Titelstrom, Kapiteln, Untertiteln und HLS, die Zahl
    /// der Winkel in der Technik, `400` fuer Winkel, die es nicht gibt.
    @Test func zweiterWinkel() async throws {
        try await H.mitServer(quelle: { q in
            try await StromuntertitelTests.iso("dvd-pal-winkel", q + "/dvd.iso")
            try await StromuntertitelTests.iso("bdmv-winkel", q + "/bd.iso")
        }, anpassen: { d, v in d.untertitel = Untertitel.Ablage(ordner: v + "/untertitel") }) { u in
            let dvd = try #require(u.ids["dvd.iso"]), bd = try #require(u.ids["bd.iso"])
            for id in [dvd, bd] {
                let datei = try Protokoll.decoder.decode(Datei.self, from: Data(try await H.curl(u, "/api/v1/dateien/\(id)").koerper))
                #expect(datei.technik.playlist?.winkel == 2, "\(id): \(String(describing: datei.technik.playlist))")
                // MCP: titel_pruefen nennt die Winkel
                let p = MCPTests.struktur(try await MCPTests.rufe(u, "titel_pruefen", ["titel_id": datei.titelId]))
                let hinweise = ((p["bewertung"] as? [String: Any])?["hinweise"] as? [String]) ?? []
                #expect(hinweise.contains("\(id): 2 Winkel; ohne Wahl spielt der erste (winkel an Titelstrom, Kapiteln, Untertiteln und HLS)."), "\(hinweise)")
            }

            // DVD: Zelle 1, dann die ILVU-Kette des zweiten Winkels (Pruefsumme aus pruefen/werkzeuge/dvd_winkel.py)
            let t = try #require(try Self.soll("dvd-pal-winkel").titel?.first)
            let strom = try await H.curl(u, "/api/v1/dateien/\(dvd)/titelstrom?winkel=2")
            #expect(strom.status == 200 && strom.koerper.count == t.titelstrom_winkel2_bytes
                    && Self.hex(SHA256.hash(strom.koerper)) == t.titelstrom_winkel2_sha256, "\(strom.status) \(strom.koerper.count) Bytes")
            let eins = try await H.curl(u, "/api/v1/dateien/\(dvd)/titelstrom?winkel=1", ["-I"])
            #expect(eins.kopf["content-length"] == "\(t.titelstrom_bytes)" && eins.kopf["etag"] != strom.kopf["etag"])

            // Blu-ray: 00000, dann der Winkelclip 00002 statt 00001
            let clips = try ["00000", "00002"].map { Array(try Data(contentsOf: URL(fileURLWithPath: testmedien + "/bdmv-winkel/BDMV/STREAM/\($0).m2ts"))) }
            let bs = try await H.curl(u, "/api/v1/dateien/\(bd)/titelstrom?winkel=2")
            #expect(bs.status == 200 && bs.koerper == clips[0] + clips[1], "\(bs.status) \(bs.koerper.count)")

            // Kapitel: dieselben wie im ersten Winkel
            for id in [dvd, bd] {
                let k1 = try await H.curl(u, "/api/v1/dateien/\(id)/kapitel"), k2 = try await H.curl(u, "/api/v1/dateien/\(id)/kapitel?winkel=2")
                #expect(k2.status == 200 && k2.koerper == k1.koerper)
            }

            // Untertitel aus dem Strom des zweiten Winkels: dieselben Zeiten, Bild-URLs mit dem Winkel
            for (id, spur) in [(dvd, 0x20), (bd, 0x1200)] {
                let w1 = try await Self.anzeigen(u, id, spur), w2 = try await Self.anzeigen(u, id, spur, winkel: 2)
                #expect(w2.eintraege.map(\.start) == w1.eintraege.map(\.start) && w2.eintraege.map(\.ende) == w1.eintraege.map(\.ende))
                let bild = try #require(w2.eintraege.first?.bild)
                #expect(bild.hasSuffix("?winkel=2"), "\(bild)")
                let png = try await H.curl(u, bild)
                #expect(png.status == 200 && png.kopf["content-type"] == "image/png")
            }

            // HLS: jede URI traegt den Winkel weiter, die Segmente kommen aus 00002
            let master = String(decoding: try await H.curl(u, "/api/v1/dateien/\(bd)/hls/master.m3u8?winkel=2").koerper, as: UTF8.self)
            let uris = master.split(separator: "\n").filter { $0.hasPrefix("v.m3u8") || $0.contains("URI=") }
            #expect(!uris.isEmpty && uris.allSatisfy { $0.contains("winkel=2") }, "\(master)")
            let v = String(decoding: try await H.curl(u, "/api/v1/dateien/\(bd)/hls/v.m3u8?winkel=2").koerper, as: UTF8.self)
            let letztes = try #require(v.split(separator: "\n").last { $0.hasPrefix("v-") })
            #expect(letztes.hasSuffix("?winkel=2"))
            let s2 = try await H.curl(u, "/api/v1/dateien/\(bd)/hls/\(letztes)")
            let s1 = try await H.curl(u, "/api/v1/dateien/\(bd)/hls/\(letztes.prefix { $0 != "?" })")
            #expect(s2.status == 200 && s1.status == 200 && s2.koerper != s1.koerper)

            // 400: Winkel, die es nicht gibt
            for pfad in ["titelstrom?winkel=3", "titelstrom?winkel=0", "titelstrom?winkel=zwei", "kapitel?winkel=3",
                         "untertitel/\(0x1200)?winkel=3", "hls/master.m3u8?winkel=3"] {
                let r = try await H.curl(u, "/api/v1/dateien/\(bd)/\(pfad)")
                let text = String(decoding: r.koerper, as: UTF8.self)
                #expect(r.status == 400 && text.contains("\"feld\":\"winkel\"") && text.contains("\"bis\":2"), "\(pfad): \(r.status) \(text)")
            }
            #expect(try await H.curl(u, "/api/v1/dateien/\(dvd)/titelstrom?winkel=3").status == 400)
        }
    }
}
