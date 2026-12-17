@testable import FilmhortKern
import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_server

private let testmedien = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../pruefen/testmedien").standardized.path

/// Bilduntertitel aus DVD-/Blu-ray-Abbildern und Transportstroemen (Server-Sitzung 27): Zerleger mit
/// selbst gebauten Stroemen in krummen Stuecken, die Ablage mit 503 und Grenze, und Ende zu Ende mit den
/// Testmedien `dvd-pal-untertitel` und `bdmv-untertitel` als UDF-Abbild sowie einem losen M2TS-Clip.
@Suite("Bilduntertitel aus Stroemen", .timeLimit(.minutes(3)))
struct StromuntertitelTests {
    typealias H = HTTPTests

    static func pes(_ id: UInt8, pts: Int64?, _ nutz: [UInt8]) -> [UInt8] {
        let kopf: [UInt8] = pts.map { Untertitel.ptsFeld(UInt64($0)) } ?? []
        let laenge = 3 + kopf.count + nutz.count
        return [0, 0, 1, id, UInt8(laenge >> 8), UInt8(laenge & 0xFF), 0x81, pts == nil ? 0 : 0x80, UInt8(kopf.count)] + kopf + nutz
    }

    /// PES in 192-Byte-M2TS-Pakete; das letzte mit Stopfbytes im Anpassungsfeld.
    static func ts(_ pid: Int, _ pes: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        var rest = pes[...]
        var erstes = true
        while !rest.isEmpty {
            let stueck = rest.prefix(184)
            rest = rest.dropFirst(stueck.count)
            var p: [UInt8] = [0, 0, 0, 0, 0x47, UInt8(pid >> 8) | (erstes ? 0x40 : 0), UInt8(pid & 0xFF)]
            if stueck.count < 184 {
                let af = 183 - stueck.count
                p += [0x30] + [UInt8(af)] + (af > 0 ? [0x00] + [UInt8](repeating: 0xFF, count: af - 1) : [])
            } else {
                p += [0x10]
            }
            out += p + stueck
            erstes = false
        }
        return out
    }

    static func zerlegen(_ z: inout Stromuntertitel.Zerleger, _ b: [UInt8], stueck: Int) -> [Stromuntertitel.Fund] {
        var r: [Stromuntertitel.Fund] = []
        var i = 0
        while i < b.count {
            let n = min(stueck, b.count - i)
            r += z.futter(Array(b[i..<(i + n)]), ab: UInt64(i))
            i += n
        }
        return r + z.ende()
    }

    @Test func programmstromMitNavUndVideo() throws {
        // Abschnitt 1: NAV-Paket mit vobu_s_ptm 36000, Video 45000; Abschnitt 2: nur Video 900000
        // UntertitelTests.spu haengt ein Byte hinter die angegebene Groesse; der Zerleger nimmt nur die Groesse
        let spu = Array(UntertitelTests.spu(1).dropLast())
        var gross = (0..<5000).map { UInt8(truncatingIfNeeded: $0 * 7) }
        gross[0] = UInt8(5000 >> 8); gross[1] = UInt8(5000 & 0xFF)
        func sub(_ start: Int64, _ d: [UInt8]) throws -> [UInt8] {
            try Untertitel.vobsub(.init(codecID: "S_VOBSUB", codecPrivate: nil, sprache: nil, eintraege: [.init(start: start, ende: start, daten: d)])).sub
        }
        // NAV: private stream 2 ohne PES-Kopferweiterung, PCI (Unterstrom 0) mit vobu_s_ptm an Byte 12
        let pci: [UInt8] = [0x00] + [UInt8](repeating: 0, count: 12) + [0, 0, 0x8C, 0xA0] + [UInt8](repeating: 0, count: 40)
        let nav = Untertitel.packKopf(scr: 0) + [0, 0, 1, 0xBF, 0, UInt8(pci.count)] + pci
        var a1 = nav + Untertitel.packKopf(scr: 0) + Self.pes(0xE0, pts: 45_000, [0, 0, 1, 0xB3]) + (try sub(2_000_000_000, spu))
        a1 += [UInt8](repeating: 0, count: (2048 - a1.count % 2048) % 2048)
        let a2 = Untertitel.packKopf(scr: 0) + Self.pes(0xE0, pts: 900_000, [0, 0, 1, 0xB3]) + (try sub(11_000_000_000, gross))
        // Unterstrom 0x21 mit Spur 0x20 im Strom: nichts
        let b = a1 + a2
        let abschnitte = [Stromuntertitel.Abschnitt(von: 0, bis: UInt64(a1.count), startNs: 0),
                          .init(von: UInt64(a1.count), bis: UInt64(b.count), startNs: 6_000_000_000)]
        for stueck in [b.count, 777, 2048, 13] {
            var z = Stromuntertitel.Zerleger(art: .ps, spuren: [0x20], abschnitte: abschnitte)
            let f = Self.zerlegen(&z, b, stueck: stueck)
            #expect(f.map(\.daten) == [spu, gross], "Stueck \(stueck)")
            #expect(f.map(\.pts) == [180_000, 990_000] && f.map(\.abschnitt) == [0, 1])
            #expect(z.anker == [36_000, 900_000], "NAV vor Video, sonst Video")
            let zeiten = f.map { Stromuntertitel.zeit($0, abschnitte, anker: z.anker, ersatz: nil) }
            #expect(zeiten == [1_600_000_000, 7_000_000_000])
        }
        var z = Stromuntertitel.Zerleger(art: .ps, spuren: [0x21], abschnitte: abschnitte)
        #expect(Self.zerlegen(&z, b, stueck: 4096).isEmpty)
    }

    @Test func transportstromMitDisplaySets() throws {
        let pid = 0x1200
        func seg(_ t: UInt8, _ d: [UInt8]) -> [UInt8] { [t, UInt8(d.count >> 8), UInt8(d.count & 0xFF)] + d }
        let pcs = seg(0x16, [0x07, 0x80, 0x04, 0x38, 0x10, 0, 1, 0x80, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0])
        let leer = seg(0x16, [0x07, 0x80, 0x04, 0x38, 0x10, 0, 2, 0x00, 0, 0, 0])
        let ods = seg(0x15, [UInt8](repeating: 9, count: 600))
        let ende = seg(0x80, [])
        // Satz 1 ueber drei PES (ffmpeg: ein Segment je PES), Satz 2 in einem PES, dazwischen Video
        var b = Self.ts(0x1011, Self.pes(0xE0, pts: 900_000, [0, 0, 1, 9]))
        b += Self.ts(pid, Self.pes(0xBD, pts: 990_000, pcs)) + Self.ts(pid, Self.pes(0xBD, pts: 990_001, ods)) + Self.ts(pid, Self.pes(0xBD, pts: 990_002, ende))
        b += Self.ts(0x1100, Self.pes(0xC0, pts: 1_000_000, [UInt8](repeating: 1, count: 300)))
        b += Self.ts(pid, Self.pes(0xBD, pts: 1_080_000, leer + ende))
        let abschnitte = [Stromuntertitel.Abschnitt(von: 0, bis: UInt64(b.count), startNs: 0)]
        for stueck in [b.count, 1000, 192, 77] {
            var z = Stromuntertitel.Zerleger(art: .ts(paket: 192, start: 0), spuren: [pid], abschnitte: abschnitte)
            let f = Self.zerlegen(&z, b, stueck: stueck)
            #expect(f.map(\.daten) == [pcs + ods + ende, leer + ende], "Stueck \(stueck)")
            #expect(f.map(\.pts) == [990_000, 1_080_000] && z.anker == [900_000])
            #expect(f.map { Stromuntertitel.zeit($0, abschnitte, anker: z.anker, ersatz: nil) } == [1_000_000_000, 2_000_000_000])
        }
        // Blu-ray: nur zwischen IN und OUT; ein leerender Satz nach OUT endet am Abschnittsende
        let bd = [Stromuntertitel.Abschnitt(von: 0, bis: UInt64(b.count), startNs: 5_000_000_000, ursprung: 900_000, ein: 900_000, aus: 1_035_000)]
        var z = Stromuntertitel.Zerleger(art: .ts(paket: 192, start: 0), spuren: [pid], abschnitte: bd)
        let f = Self.zerlegen(&z, b, stueck: 4096)
        #expect(f.map { Stromuntertitel.zeit($0, bd, anker: z.anker, ersatz: nil) } == [6_000_000_000, 6_500_000_000])
        var spaet = bd
        spaet[0].aus = 950_000
        #expect(Stromuntertitel.zeit(f[0], spaet, anker: z.anker, ersatz: nil) == nil)
        #expect(Stromuntertitel.abstand(Stromuntertitel.ptsMaske - 10, 20) == 31)
    }

    /// Ablage: erster Aufruf 503 (`wirdGelesen`), dann von der Platte; Fehler bleiben 10 Minuten stehen;
    /// die Grenze wirft den aeltesten Titel hinaus.
    @Test func ablageMit503UndGrenze() async throws {
        try await mitTempVerzeichnis { v in
            let spu = Array(UntertitelTests.spu(1).dropLast())
            let strom = try Untertitel.vobsub(.init(codecID: "S_VOBSUB", codecPrivate: nil, sprache: nil,
                                                eintraege: [.init(start: 1_000_000_000, ende: 0, daten: spu)])).sub
            let auftrag: @Sendable () async throws -> Stromuntertitel.Auftrag = {
                try await Task.sleep(for: .milliseconds(300))
                return .init(leser: Speicherleser(strom), art: .ps, abschnitte: [.init(von: 0, bis: UInt64(strom.count), startNs: 0, ursprung: 0)],
                             spuren: [.init(kennung: 0x20, codecID: "S_VOBSUB", codecPrivate: Array("size: 720x576\n".utf8), sprache: "ger")])
            }
            let ablage = Stromuntertitel.Ablage(ordner: v + "/ut", grenze: 1, warten: .zero)
            await #expect(throws: Stromuntertitel.Fehler.wirdGelesen(anteil: 0, vor: 0)) { try await ablage.spur("a", kennung: 0x20, auftrag: auftrag) }
            // bis 60 s (frueher 5 s): unter Last braucht das Lesen im Hintergrund laenger, geprueft wird der Weg, nicht die Zeit
            var s: Untertitel.Spur?
            let bis = ContinuousClock.now + .seconds(60)
            while s == nil, ContinuousClock.now < bis {
                try await Task.sleep(for: .milliseconds(50))
                s = try? await ablage.spur("a", kennung: 0x20, auftrag: auftrag)
            }
            let spur = try #require(s)
            #expect(spur.codecID == "S_VOBSUB" && spur.sprache == "ger" && spur.eintraege.map(\.daten) == [spu])
            #expect(spur.eintraege.map(\.start) == [1_000_000_000] && spur.codecPrivate == Array("size: 720x576\n".utf8))
            // Unbekannte Spur des fertigen Titels: leer
            #expect(try await ablage.spur("a", kennung: 0x21, auftrag: auftrag).eintraege.isEmpty)
            // Zweiter Titel: der erste fliegt wegen der Grenze hinaus
            // `warten` ist eine Obergrenze: fertig ist der Titel nach gut 0,3 s; unter Last (CI 31706) reichten 10 s nicht
            let geduldig = Stromuntertitel.Ablage(ordner: v + "/ut", grenze: 1, warten: .seconds(60))
            _ = try await geduldig.spur("b", kennung: 0x20, auftrag: auftrag)
            #expect(Posix.info(geduldig.verzeichnis("a")) == nil && Posix.info(geduldig.verzeichnis("b") + "/fertig") != nil)
            // Fehler im Auftrag: fehlgeschlagen, auch beim naechsten Mal
            struct Kaputt: Error {}
            await #expect(throws: Stromuntertitel.Fehler.fehlgeschlagen("Kaputt()")) {
                try await geduldig.spur("c", kennung: 0x20) { throw Kaputt() }
            }
            await #expect(throws: Stromuntertitel.Fehler.fehlgeschlagen("Kaputt()")) {
                try await geduldig.spur("c", kennung: 0x20, auftrag: auftrag)
            }
        }
    }

    static func iso(_ ordner: String, _ ziel: String) async throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        p.arguments = ["makehybrid", "-quiet", "-udf", "-o", ziel, "-default-volume-name", "T", testmedien + "/" + ordner]
        try await p.laufenLassen()
        #expect(p.terminationStatus == 0)
    }

    struct Soll: Decodable {
        struct Spur: Decodable {
            var sprache: String
            var aufloesung: [Int]
            var anzeigen: [Anzeige]
        }
        struct Anzeige: Decodable { var start: Double; var ende: Double; var x: Int; var y: Int; var breite: Int; var hoehe: Int }
        var untertitel: [Spur]
    }

    /// RGBA eines Bildpunkts im Paletten-PNG des Servers.
    static func farbe(_ png: [UInt8], _ x: Int, _ y: Int) throws -> [UInt8] {
        let kopf = try #require(BilduntertitelTests.chunk(png, "IHDR"))
        let b = Int(kopf[0]) << 24 | Int(kopf[1]) << 16 | Int(kopf[2]) << 8 | Int(kopf[3])
        let zeilen = try Inflate.zlib(try #require(BilduntertitelTests.chunk(png, "IDAT")))
        let i = Int(zeilen[y * (b + 1) + 1 + x])
        let plte = try #require(BilduntertitelTests.chunk(png, "PLTE")), trns = try #require(BilduntertitelTests.chunk(png, "tRNS"))
        return [plte[3 * i], plte[3 * i + 1], plte[3 * i + 2], trns[i]]
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: "/usr/bin/hdiutil")
                   && FileManager.default.fileExists(atPath: testmedien + "/dvd-pal-untertitel")
                   && FileManager.default.fileExists(atPath: testmedien + "/bdmv-untertitel")))
    func ausAbbildernUndM2TS() async throws {
        try await H.mitServer(quelle: { q in
            try await Self.iso("dvd-pal-untertitel", q + "/dvd.iso")
            try await Self.iso("bdmv-untertitel", q + "/bd.iso")
            try FileManager.default.copyItem(atPath: testmedien + "/bdmv-untertitel/BDMV/STREAM/00000.m2ts", toPath: q + "/lose.m2ts")
        }, anpassen: { d, v in d.untertitel = Untertitel.Ablage(ordner: v + "/untertitel") }) { u in
            for (datei, medium, kennungen, format) in [("dvd.iso", "dvd-pal-untertitel", [0x20, 0x21], UntertitelFormat.vobsub),
                                                        ("bd.iso", "bdmv-untertitel", [0x1200, 0x1201], .pgs),
                                                        ("lose.m2ts", "bdmv-untertitel", [0x1200, 0x1201], .pgs)] {
                let soll = try JSONDecoder().decode(Soll.self, from: Data(contentsOf: URL(fileURLWithPath: testmedien + "/\(medium).soll.json")))
                let id = try #require(u.ids[datei], "\(u.ids)")
                let liste = try await H.curl(u, "/api/v1/dateien/\(id)/untertitel")
                let spuren = try Protokoll.decoder.decode(Liste<UntertitelSpur>.self, from: Data(liste.koerper)).eintraege
                #expect(spuren.map(\.spur) == kennungen && spuren.allSatisfy { $0.format == format && $0.angeboten == [.bilder, .roh] }, "\(datei)")
                for (n, k) in kennungen.enumerated() {
                    let basis = "/api/v1/dateien/\(id)/untertitel/\(k)"
                    var plan = try await H.curl(u, basis)
                    for _ in 0..<50 where plan.status == 503 {
                        #expect(plan.kopf["retry-after"] != nil)
                        try await Task.sleep(for: .milliseconds(100))
                        plan = try await H.curl(u, basis)
                    }
                    #expect(plan.status == 200, "\(datei) \(k): \(String(decoding: plan.koerper, as: UTF8.self))")
                    let b = try Protokoll.decoder.decode(UntertitelBilder.self, from: Data(plan.koerper))
                    // Der lose Clip hat nur die Anzeigen des ersten Clips der Playlist
                    var erwartet = soll.untertitel[n].anzeigen
                    if datei == "lose.m2ts" { erwartet = erwartet.filter { $0.start < 6 } }
                    #expect(b.aufloesung == Aufloesung(breite: soll.untertitel[n].aufloesung[0], hoehe: soll.untertitel[n].aufloesung[1]))
                    #expect(b.eintraege.count == erwartet.count, "\(datei) \(k): \(b.eintraege)")
                    for (e, s) in zip(b.eintraege, erwartet) {
                        #expect(abs(e.start - s.start) < 0.05 && abs(e.ende - s.ende) < 0.05, "\(datei) \(k): \(e.start)-\(e.ende) statt \(s.start)-\(s.ende)")
                        #expect(abs(e.x - s.x) <= 2 && abs(e.y - s.y) <= 2 && abs(e.breite - s.breite) <= 4 && abs(e.hoehe - s.hoehe) <= 4,
                                "\(datei) \(k): \(e.x),\(e.y) \(e.breite)x\(e.hoehe) statt \(s.x),\(s.y) \(s.breite)x\(s.hoehe)")
                        let png = try await H.curl(u, e.bild)
                        #expect(png.status == 200 && png.kopf["content-type"] == "image/png")
                        // Weiss innen, schwarzer Rand, beides deckend
                        #expect(try Self.farbe(png.koerper, e.breite / 2, e.hoehe / 2) == [255, 255, 255, 255], "\(datei) \(k)")
                        #expect(try Self.farbe(png.koerper, 0, e.hoehe / 2) == [0, 0, 0, 255], "\(datei) \(k)")
                    }
                    let roh = try await H.curl(u, basis + "?format=roh")
                    #expect(roh.status == 200 && roh.koerper.count > 100)
                    if format == .pgs { #expect(roh.koerper.prefix(2) == [0x50, 0x47]) } else {
                        let idx = String(decoding: try await H.curl(u, basis + "?format=roh&teil=idx").koerper, as: UTF8.self)
                        #expect(idx.contains("size: 720x576") && idx.contains("palette: 000000, ffffff, "), "\(idx)")
                    }
                }
            }
            // Auf der Platte: je Titel ein Ordner mit `fertig`
            let ordner = Posix.eintraege(u.basis + "/untertitel")
            #expect(ordner.count == 3 && ordner.allSatisfy { Posix.info(u.basis + "/untertitel/\($0)/fertig") != nil }, "\(ordner)")
        }
    }
}
