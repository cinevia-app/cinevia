import Foundation
import Testing
@testable import FilmhortKern

/// IFO-Dateien von Hand gebaut (Feldlagen wie in libdvdread), dazu ein echtes Abbild in ~/Testdaten.
@Suite("DVD (IFO)")
struct DVDTests {
    static func setze(_ b: inout [UInt8], _ o: Int, _ werte: [UInt8]) { for (i, w) in werte.enumerated() { b[o + i] = w } }
    static func u16(_ v: Int) -> [UInt8] { [UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }
    static func u32(_ v: Int) -> [UInt8] { [UInt8(v >> 24 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }

    static var vmg: [UInt8] {
        var b = [UInt8](repeating: 0, count: 2 * 2048)
        setze(&b, 0, Array("DVDVIDEO-VMG".utf8))
        setze(&b, 0xC4, u32(1))
        // TT_SRPT: zwei Titel im Titelsatz 1
        setze(&b, 2048, u16(2) + u16(0) + u32(8 + 24 - 1))
        setze(&b, 2048 + 8, [0, 1] + u16(3) + u16(0) + [1, 1] + u32(0))
        setze(&b, 2048 + 20, [0, 1] + u16(1) + u16(0) + [1, 2] + u32(0))
        return b
    }

    static func pgc(zeit: [UInt8], audio: [Int], untertitel: [Int], zellen: [(Int, Int)]) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: 0xEC + 24 * zellen.count)
        b[3] = UInt8(zellen.count)
        setze(&b, 4, zeit)
        for (i, a) in audio.enumerated() { setze(&b, 0x0C + 2 * i, u16(a)) }
        for (i, u) in untertitel.enumerated() { setze(&b, 0x1C + 4 * i, u32(u)) }
        setze(&b, 0xE8, u16(0xEC))
        for (i, (von, bis)) in zellen.enumerated() { setze(&b, 0xEC + 24 * i + 8, u32(von)); setze(&b, 0xEC + 24 * i + 20, u32(bis)) }
        return b
    }

    static var vts: [UInt8] {
        var b = [UInt8](repeating: 0, count: 3 * 2048)
        setze(&b, 0, Array("DVDVIDEO-VTS".utf8))
        setze(&b, 0xC8, u32(1))
        setze(&b, 0xCC, u32(2))
        setze(&b, 0x200, [0x5C, 0x00])                                  // MPEG-2, PAL, 16:9, 720
        setze(&b, 0x202, u16(2))
        setze(&b, 0x204, [0x04, 0x05] + Array("de".utf8) + [0, 1, 0, 0])     // AC-3 6 Kanaele de
        setze(&b, 0x20C, [0xC4, 0x05] + Array("EN".utf8) + [0, 3, 0, 0])     // DTS 6 Kanaele en, Kommentar
        setze(&b, 0x254, u16(2))
        setze(&b, 0x256, [0x01, 0] + Array("de".utf8) + [0, 1])
        setze(&b, 0x25C, [0x01, 0] + Array("en".utf8) + [0, 9])              // erzwungen
        // PTT_SRPT: Titel 1 mit drei Kapiteln in PGC 1, Titel 2 mit einem in PGC 2
        let ptt = 2048
        setze(&b, ptt, u16(2) + u16(0) + u32(31))
        setze(&b, ptt + 8, u32(16) + u32(28))
        setze(&b, ptt + 16, u16(1) + u16(1) + u16(1) + u16(2) + u16(1) + u16(3))
        setze(&b, ptt + 28, u16(2) + u16(1))
        // PGCI mit zwei Ketten
        let p1 = pgc(zeit: [0x01, 0x30, 0x00, 0x40 | 0x12], audio: [0x8000, 0x8100], untertitel: [0x8000_0000],
                     zellen: [(100, 199), (200, 299)])
        let p2 = pgc(zeit: [0x00, 0x05, 0x00, 0x40], audio: [0x8000], untertitel: [0, Int(0x8000_0000) | 0 << 24 | 1 << 16],
                     zellen: [(0, 9)])
        let pgci = 2 * 2048
        setze(&b, pgci, u16(2) + u16(0) + u32(0))
        setze(&b, pgci + 8, [0x81, 0, 0, 0] + u32(24))
        setze(&b, pgci + 16, [0x82, 0, 0, 0] + u32(24 + p1.count))
        setze(&b, pgci + 24, p1)
        setze(&b, pgci + 24 + p1.count, p2)
        return b
    }

    @Test func titelSpurenUndKapitel() async throws {
        var kaputt = Self.vts
        kaputt[0] = 0   // IFO defekt, die BUP gilt
        let files = ["VIDEO_TS/VIDEO_TS.IFO": Self.vmg, "VIDEO_TS/VTS_01_0.IFO": kaputt, "VIDEO_TS/VTS_01_0.BUP": Self.vts]
        let d = try await DVDDisc.open(MemoryFileProvider(files: files))
        #expect(d.titel.count == 2)
        let t = d.titel[0]
        #expect(t.name == "titel-1" && t.titelsatz == 1 && t.nummerImTitelsatz == 1 && t.kapitel == 3 && t.winkel == 1)
        #expect(abs(t.dauer - (5400 + 12.0 / 25)) < 0.001 && t.bytes == 200 * 2048)
        #expect(t.video == DVDVideo(mpeg: 2, norm: .pal, breite: 720, hoehe: 576, seitenverhaeltnis: "16:9") && t.video.bildrate == 25)
        #expect(t.audio.map(\.kennung) == [0x80, 0x89] && t.audio.map(\.format) == [.ac3, .dts])
        #expect(t.audio.map(\.sprache) == ["de", "en"] && t.audio.map(\.kanaele) == [6, 6] && t.audio[1].zusatz == 3)
        #expect(t.untertitel.map(\.kennung) == [0x20] && t.untertitel[0].sprache == "de")
        let z = d.titel[1]
        #expect(z.dauer == 300 && z.kapitel == 1 && z.audio.map(\.kennung) == [0x80])
        #expect(z.untertitel.map(\.kennung) == [0x21] && z.untertitel[0].zusatz == 9)   // Breitbild-Nummer
        #expect(d.hauptTitel?.nummer == 1)

        await #expect(throws: DVDFehler.keinVideoTS) { try await DVDDisc.open(MemoryFileProvider(files: [:])) }
        await #expect(throws: DVDFehler.self) {
            try await DVDDisc.open(MemoryFileProvider(files: ["VIDEO_TS/VIDEO_TS.IFO": [UInt8](repeating: 0, count: 4096)]))
        }
    }

    @Test func spielzeit() {
        #expect(Programmkette.zeit([0x01, 0x42, 0x10, 0x40]) == 6130)
        #expect(abs(Programmkette.zeit([0x00, 0x00, 0x01, 0xC0 | 0x15]) - (1 + 15 / 29.97)) < 1e-9)
        #expect(Programmkette.zeit([0, 0]) == 0)
    }

    static let gattaca = EchteAbbilderTests.dvd

    /// Gegenprobe mit ffprobe auf der eingehaengten Disc (08.11.2026): VTS_01_1.VOB hat MPEG-2
    /// 720x576 16:9 25 fps, AC-3 0x80 (2 Kanaele), 0x81 und 0x82 (6), Untertitel 0x21 bis 0x2d.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: gattaca)))
    func gattacaAusDemAbbild() async throws {
        let fs = try await Abbild.oeffnen(LokaleDatei(pfad: Self.gattaca))
        let d = try await DVDDisc.open(try await AbbildDateien.oeffnen(fs))
        let t = try #require(d.hauptTitel)
        #expect(d.titel.count == 1 && t.nummer == 1 && t.kapitel == 28)
        #expect(Int(t.dauer) == 1 * 3600 + 42 * 60 + 10)       // 106 min mit PAL-Beschleunigung
        #expect(t.bytes == 3 * 1_073_739_776 + 194_586_624)   // VTS_01_1 bis _4.VOB
        #expect(t.video == DVDVideo(mpeg: 2, norm: .pal, breite: 720, hoehe: 576, seitenverhaeltnis: "16:9"))
        #expect(t.audio.map(\.kennung) == [0x80, 0x81, 0x82] && t.audio.map(\.kanaele) == [2, 6, 6])
        #expect(t.audio.map(\.sprache) == ["en", "en", "de"] && t.audio.allSatisfy { $0.format == .ac3 })
        #expect(t.untertitel.map(\.kennung) == Array(0x20...0x2D))
        #expect(t.untertitel.prefix(2).map(\.sprache) == ["en", "de"])
        // Kapitelzeiten: Gegenprobe mit einem eigenen Python-Leser der IFO (PTT_SRPT, Programmkarte,
        // Zellzeiten) auf der eingehaengten Disc, 09.11.2026
        let soll = [0, 236.64, 484.52, 634.32, 962.88, 1122.6, 1263.8, 1385.24, 1823.76, 1978.68, 2132.08, 2477.88, 2563.08, 2802.44,
                    2924.52, 3423.28, 3752.4, 3969.64, 4126.92, 4251.16, 4434.48, 4735.08, 5002.0, 5098.6, 5227.08, 5521.12, 5621.88, 5761.64]
        #expect(t.kapitelStarts.count == 28)
        for (a, b) in zip(t.kapitelStarts, soll) { #expect(abs(a - b) < 0.001, "\(a) statt \(b)") }
    }

    /// Aufbau fuer Abspieler: Gegenprobe mit einem eigenen Python-Leser von VTS_01_0.IFO (C_PBKT,
    /// C_POSIT, Farbtabelle, VTS_TMAPTI, VTS_VOBU_ADMAP) auf der eingehaengten Disc, 09.11.2026.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: gattaca)))
    func gattacaAufbau() async throws {
        let fs = try await Abbild.oeffnen(LokaleDatei(pfad: Self.gattaca))
        let d = try await DVDDisc.open(try await AbbildDateien.oeffnen(fs))
        let t = try #require(d.hauptTitel)
        #expect(t.ketten == [1])
        let s = try #require(d.titelsaetze[t.titelsatz])
        let k = try #require(s.ketten[1])
        #expect(k.zellen.count == 28 && k.programmkarte == Array(1...28))
        #expect(k.zellen[0] == DVDZelle(block: .keiner, winkelblock: false, nahtlos: false, verschachtelt: false, dauer: k.zellen[0].dauer,
                                       ersterSektor: 0, ersteILVUEnde: 0, letzteVOBU: 63859, letzterSektor: 64004, vobID: 1, zellID: 1))
        #expect(k.zellen[1].ersterSektor == 64005 && k.zellen[1].letzterSektor == 132_929 && k.zellen[1].zellID == 2)
        #expect(k.zellen[27].ersterSektor == 1_577_419 && k.zellen[27].letzteVOBU == 1_667_832 && k.zellen[27].letzterSektor == 1_667_873)
        #expect(k.zellen.allSatisfy { !$0.winkelblock && $0.vobID == 1 })
        #expect(abs(k.zellen.map(\.dauer).reduce(0, +) - k.dauer) < 1)
        #expect(Array(k.farbtabelle.prefix(4)) == [0xB48080, 0x248080, 0x7D8080, 0xD78080] && k.farbtabelle.count == 16)
        let z = try #require(s.zeitkarten[1])
        #expect(z.einheit == 3 && z.eintraege.count == 2043)
        #expect(z.eintraege.prefix(3).map(\.sektor) == [0x1C5, 0x332, 0x6EA])
        #expect(z.eintraege.last == .init(sektor: 0x19_72D2, unstetig: true) && z.eintraege.filter(\.unstetig).count == 28)
        #expect(s.vobuAdressen.count == 12730 && Array(s.vobuAdressen.prefix(4)) == [0, 136, 176, 212] && s.vobuAdressen.last == 1_667_832)
        #expect(zip(s.vobuAdressen, s.vobuAdressen.dropFirst()).allSatisfy { $0 < $1 })
    }
}
