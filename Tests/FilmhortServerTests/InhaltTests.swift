import Foundation
import Testing
import FilmhortKern
import FilmhortProtokoll
import NIOCore
@testable import filmhort_server

/// `/dateien/{id}/inhalt/...`, `/kapitel`, `/untertitel` an einem Abbild von `hdiutil makehybrid` (nur macOS).
@Suite(.timeLimit(.minutes(3))) struct InhaltTests {
    typealias H = HTTPTests
    static let strom = (0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ $0 >> 9) }

    static func mitAbbild(_ arbeit: (H.Umgebung) async throws -> Void) async throws {
        try await H.mitServer(quelle: { q in
            let ordner = q + "/../disc"
            try schreibe(ordner + "/BDMV/STREAM/00001.m2ts", strom)
            try schreibe(ordner + "/BDMV/index.bdmv", Array("INDX0200".utf8))
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
            p.arguments = ["makehybrid", "-quiet", "-udf", "-udf-version", "2.50", "-o", q + "/disc.iso",
                           "-default-volume-name", "TESTDISC", ordner]
            try await p.laufenLassen()
            #expect(p.terminationStatus == 0)
        }, arbeit)
    }

    @Test func pfadFormen() {
        #expect(Ziel(uri: "/api/v1/dateien/dat-1/inhalt/BDMV%2FSTREAM%2F00001.m2ts") == .inhalt("dat-1", "BDMV/STREAM/00001.m2ts"))
        #expect(Ziel(uri: "/api/v1/dateien/dat-1/inhalt/BDMV/STREAM/00001.m2ts?zugang=x") == .inhalt("dat-1", "BDMV/STREAM/00001.m2ts"))
        #expect(Ziel(uri: "/api/v1/dateien/dat-1/inhalt/") == .inhalt("dat-1", ""))
        // T4: Stuecke prozent-kodiert (`-` als `%2D`) sind dieselben
        #expect(Ziel(uri: "/api/v1/dateien/dat%2D1/inhalt/BDMV%2F") == .inhalt("dat-1", "BDMV/"))
        #expect(Ziel(uri: "/api/v1/titel/tit%2D7") == Ziel(uri: "/api/v1/titel/tit-7"))
        #expect(Ziel(uri: "/api/v1/dateien/dat%2D3/stream") == Ziel(uri: "/api/v1/dateien/dat-3/stream"))
        #expect(Ziel(uri: "/api/v1/dateien/dat-1/inhalt") == .inhalt("dat-1", ""))
        #expect(Ziel(uri: "/api/v1/dateien/dat-1/inhalt/BDMV/") == .inhalt("dat-1", "BDMV/"))
        #expect(Ziel(uri: "/api/v1/dateien/dat-1/inhalt/a+b%20c") == .inhalt("dat-1", "a+b c"))
        #expect(Ziel(uri: "/api/v1/dateien/dat-1/inhaltx") == nil)
        #expect(Ziel(uri: "/api/v1/dateien/dat-1/inhalt/x")?.medienDatei == 1)
    }

    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: "/usr/bin/hdiutil")))
    func dateienUndOrdner() async throws {
        try await Self.mitAbbild { u in
            let id = try #require(u.ids["disc.iso"])
            let basis = "/api/v1/dateien/\(id)/inhalt/"
            let wurzel = try await H.curl(u, basis)
            #expect(wurzel.status == 200)
            let w = try JSONDecoder().decode(AbbildOrdner.self, from: Data(wurzel.koerper))
            #expect(w.pfad == "" && w.eintraege.contains(.init(name: "BDMV", verzeichnis: true, groesse: nil)))
            let bdmv = try JSONDecoder().decode(AbbildOrdner.self, from: Data(try await H.curl(u, basis + "BDMV%2F").koerper))
            #expect(bdmv.pfad == "BDMV/")
            #expect(bdmv.eintraege == [.init(name: "STREAM", verzeichnis: true, groesse: nil), .init(name: "index.bdmv", verzeichnis: false, groesse: 8)])

            let ganz = try await H.curl(u, basis + "BDMV%2FSTREAM%2F00001.m2ts")
            #expect(ganz.status == 200 && ganz.koerper == Self.strom)
            #expect(ganz.kopf["content-type"] == "video/mp2t" && ganz.kopf["accept-ranges"] == "bytes")
            let teil = try await H.curl(u, basis + "BDMV/STREAM/00001.m2ts", ["-H", "Range: bytes=200000-200999"])
            #expect(teil.status == 206 && teil.koerper == Array(Self.strom[200_000..<201_000]))
            #expect(teil.kopf["content-range"] == "bytes 200000-200999/300000")
            #expect(try await H.curl(u, basis + "BDMV%2Fstream%2F00001.M2TS").status == 200)   // ISO-Namen ohne Gross/klein
            #expect(try await H.curl(u, basis + "BDMV%2FSTREAM%2F00001.m2ts", ["-H", "Range: bytes=400000-"]).status == 416)
            #expect(try await H.curl(u, basis + "BDMV%2Ffehlt.m2ts").status == 404)
            #expect(try await H.curl(u, basis + "BDMV%2Findex.bdmv%2F").status == 404)
            #expect(try await H.curl(u, basis + "..%2F..%2Fetc%2Fpasswd").status == 404)
            #expect(try await H.curl(u, "/api/v1/dateien/\(u.ids["klein.mkv"]!)/inhalt/").status == 404)
            // Ohne Token, mit Zugang wie bei /stream
            #expect(try await H.curl(u, basis + "BDMV%2Findex.bdmv", anmelden: false).status == 401)

            let kapitel = try await H.curl(u, "/api/v1/dateien/\(id)/kapitel")
            #expect(kapitel.status == 200 && String(decoding: kapitel.koerper, as: UTF8.self).contains("\"eintraege\":[]"))
            let ut = try await H.curl(u, "/api/v1/dateien/\(id)/untertitel")
            #expect(ut.status == 200 && String(decoding: ut.koerper, as: UTF8.self).contains("\"eintraege\":[]"))
            #expect(try await H.curl(u, "/api/v1/dateien/dat-999/untertitel").status == 404)

            let server = try await H.curl(u, "/api/v1/server", anmelden: false)
            #expect(String(decoding: server.koerper, as: UTF8.self).contains("abbild_inhalt"))
        }
    }

    @Test func lesenUeberAbschnitte() async throws {
        try await mitTempVerzeichnis { v in
            let bytes = (0..<100).map { UInt8($0) }
            try schreibe(v + "/a", bytes)
            let fd = open(v + "/a", O_RDONLY)
            defer { close(fd) }
            // Datei: 10 Bytes ab 50, 5 Bytes Luecke, 10 Bytes ab 20
            let karte = [Abschnitt(position: 50, laenge: 10), Abschnitt(position: nil, laenge: 5), Abschnitt(position: 20, laenge: 10)]
            let b = try Auslieferung.lies(fd: fd, ab: 8, anzahl: 12, karte: karte, in: ByteBufferAllocator().buffer(capacity: 12))
            #expect(Array(b.readableBytesView) == [58, 59, 0, 0, 0, 0, 0, 20, 21, 22, 23, 24])
            #expect(throws: AuslieferungsFehler.self) {
                try Auslieferung.lies(fd: fd, ab: 20, anzahl: 10, karte: karte, in: ByteBufferAllocator().buffer(capacity: 10))
            }
        }
    }

    /// Echtes Blu-ray-Abbild: Kapitel der Hauptplaylist mit Zeiten.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: NSHomeDirectory() + "/Testdaten/the-loved-ones.img")))
    func kapitelEinerBluray() async throws {
        let p = NSHomeDirectory() + "/Testdaten/the-loved-ones.img"
        let k = try await AnfrageHandler.kapitelLesen(p, technik: Technik(container: .img), playlist: nil)
        #expect(k.count > 5)
        #expect(k.first?.start == 0 && k.first?.nummer == 1)
        #expect(zip(k, k.dropFirst()).allSatisfy { $0.start < $1.start })
    }
}
