import Foundation
import Testing
@testable import FilmhortKern

/// Titelstrom: Clips einer Playlist bzw. Zellen eines DVD-Titels als eine fortlaufende Datei.
@Suite("Titelstrom", .enabled(if: FileManager.default.fileExists(atPath: "/usr/bin/hdiutil")))
struct TitelstromTests {
    static let testmedien = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("../../../pruefen/testmedien").standardized.path

    /// Ordner als UDF-Abbild (hdiutil makehybrid).
    static func abbild(_ ordner: String) throws -> String {
        let ziel = FileManager.default.temporaryDirectory.appendingPathComponent("titelstrom-\(UUID().uuidString).iso").path
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        p.arguments = ["makehybrid", "-quiet", "-udf", "-o", ziel, "-default-volume-name", "TEST", ordner]
        try p.run(); p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw AbbildFehler.defekt("hdiutil \(p.terminationStatus)") }
        return ziel
    }

    static func lies(_ pfad: String, _ b: Range<UInt64>) throws -> [UInt8] {
        let h = try FileHandle(forReadingFrom: URL(fileURLWithPath: pfad))
        defer { try? h.close() }
        try h.seek(toOffset: b.lowerBound)
        return Array(try h.read(upToCount: Int(b.count)) ?? Data())
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: testmedien + "/bdmv-zwei-clips")))
    func zweiClips() async throws {
        let ordner = Self.testmedien + "/bdmv-zwei-clips"
        let pfad = try Self.abbild(ordner)
        defer { try? FileManager.default.removeItem(atPath: pfad) }
        let datei = try LokaleDatei(pfad: pfad)
        let dateien = try await AbbildDateien.oeffnen(try await Abbild.oeffnen(datei))
        let disc = try await BlurayDisc.open(dateien)
        let p = try #require(disc.mainPlaylist)
        let t = try await Titelstrom.bluray(dateien, disc, playlist: p)
        #expect(t.art == .m2ts && t.teile.map(\.clip) == ["00000", "00001"])
        // Soll: beide Clips ganz (IN am ersten Einstieg, OUT hinter dem letzten Bild)
        let clips = ["00000", "00001"].map { ordner + "/BDMV/STREAM/\($0).m2ts" }
        var soll: [UInt8] = []
        for (c, teil) in zip(clips, t.teile) {
            let g = UInt64(try FileManager.default.attributesOfItem(atPath: c)[.size] as! Int)
            #expect(teil.imClip == 0 && teil.laenge == g, "\(c): \(teil)")
            soll += try Self.lies(c, 0..<g)
        }
        let ist = try await t.leser(datei).lies(0..<t.groesse)
        #expect(ist == soll)
    }

    /// IN und OUT mitten im Clip: ab dem Einstieg vor IN bis vor den ersten ab OUT.
    @Test func bereichAusDerEPMap() {
        let eps = (0..<10).map { BlurayClipInfo.EntryPoint(pts: Int64(90000 + $0 * 90000), spn: Int64($0 * 1000)) }
        let c = BlurayClipInfo(streams: [BlurayStream(kind: .video, pid: 0x1011, codingType: 0x1B, language: nil)],
                               entryPoints: [0x1011: eps], sourcePacketCount: 10000, presentationStart: nil, presentationEnd: nil)
        var i = BlurayPlayItem(clip: "00000", codec: "M2TS", inTime: 45000 * 3 + 100, outTime: 45000 * 6, connectionCondition: 1, angles: 1, streams: [])
        #expect(Titelstrom.bereich(i, c, clipGroesse: 1_920_000) == 192_000 * 2..<192_000 * 5)
        i.inTime = 45000
        #expect(Titelstrom.bereich(i, c, clipGroesse: 1_920_000) == 0..<192_000 * 5)
        i.inTime = 45000 * 3 + 100
        i.outTime = 45000 * 20
        #expect(Titelstrom.bereich(i, c, clipGroesse: 1_920_000) == 192_000 * 2..<1_920_000)
        #expect(Titelstrom.bereich(i, nil, clipGroesse: 1234) == 0..<1234)
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: testmedien + "/dvd-pal-zwei-kapitel")))
    func dvdAusEinemVOB() async throws {
        let ordner = Self.testmedien + "/dvd-pal-zwei-kapitel"
        let pfad = try Self.abbild(ordner)
        defer { try? FileManager.default.removeItem(atPath: pfad) }
        let datei = try LokaleDatei(pfad: pfad)
        let dateien = try await AbbildDateien.oeffnen(try await Abbild.oeffnen(datei))
        let dvd = try await DVDDisc.open(dateien)
        let titel = try #require(dvd.hauptTitel)
        let t = try await Titelstrom.dvd(dateien, dvd, titel: titel)
        #expect(t.art == .mpegPs)
        let vob = ordner + "/VIDEO_TS/VTS_01_1.VOB"
        var soll: [UInt8] = []
        for teil in t.teile { soll += try Self.lies(vob, teil.imClip..<teil.imClip + teil.laenge) }
        #expect(t.groesse == titel.bytes)
        #expect(try await t.leser(datei).lies(0..<t.groesse) == soll)
    }

    /// Gattaca: ein Titel ueber VTS_01_1 bis _4.VOB, der Strom ist genau die vier VOBs.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: EchteAbbilderTests.dvd)))
    func gattacaUeberVierVOBs() async throws {
        let datei = try LokaleDatei(pfad: EchteAbbilderTests.dvd)
        let fs = try await Abbild.oeffnen(datei)
        let dateien = try await AbbildDateien.oeffnen(fs)
        let dvd = try await DVDDisc.open(dateien)
        let t = try await Titelstrom.dvd(dateien, dvd, titel: try #require(dvd.hauptTitel))
        #expect(t.groesse == 3 * 1_073_739_776 + 194_586_624 && t.teile.count == 28)
        let l = t.leser(datei)
        for k in 1...4 {
            let e = try #require(dateien.eintrag("VIDEO_TS/VTS_01_\(k).VOB"))
            let vob = fs.datei(e)
            let ab = UInt64(k - 1) * 1_073_739_776
            // Anfang und Ende jedes VOB an seiner Stelle im Strom
            #expect(try await l.lies(ab..<ab + 4096) == (try await vob.lies(0..<4096)))
            #expect(try await l.lies(ab + e.groesse - 4096..<ab + e.groesse) == (try await vob.lies(e.groesse - 4096..<e.groesse)))
        }
    }

    // MARK: Winkel (Server-Sitzung 28)

    /// NAV-Sektor wie auf einer DVD: Pack-Kopf, System-Kopf, PCI ab 0x26, DSI ab 0x400 (Unterstrom 1).
    static func nav(vobuEnde: UInt32, kategorie: UInt16, ilvuEnde: UInt32, naechste: UInt32) -> [UInt8] {
        var d = [UInt8](repeating: 0, count: 2048)
        d.replaceSubrange(0..<14, with: [0, 0, 1, 0xBA, 0x44, 0, 4, 0, 4, 1, 0x01, 0x89, 0xC3, 0xF8])
        d.replaceSubrange(14..<20, with: [0, 0, 1, 0xBB, 0, 18])
        d.replaceSubrange(0x26..<0x2D, with: [0, 0, 1, 0xBF, 0x03, 0xD4, 0x00])
        d.replaceSubrange(0x400..<0x407, with: [0, 0, 1, 0xBF, 0x03, 0xFA, 0x01])
        func be32(_ o: Int, _ v: UInt32) { d.replaceSubrange(o..<o + 4, with: [UInt8(v >> 24), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)]) }
        be32(0x407 + 8, vobuEnde)
        d[0x407 + 32] = UInt8(kategorie >> 8); d[0x407 + 33] = UInt8(kategorie & 0xFF)
        be32(0x407 + 34, ilvuEnde)
        be32(0x407 + 38, naechste)
        return d
    }

    /// Winkelblock in 12 Sektoren: Winkel 1 in 0-1, 4-6, 9-10, Winkel 2 dazwischen. Die erste ILVU hat zwei
    /// VOBUs, NXT_ILVU_SA steht nur in der zweiten (wie bei manchen Authoring-Programmen).
    @Test func ilvuKetteDesErstenWinkels() async throws {
        var sektoren = (0..<12).map { i in [UInt8](repeating: UInt8(i), count: 2048) }
        sektoren[0] = Self.nav(vobuEnde: 0, kategorie: 0x6000, ilvuEnde: 1, naechste: 0)
        sektoren[1] = Self.nav(vobuEnde: 0, kategorie: 0x5000, ilvuEnde: 0, naechste: 3)
        sektoren[4] = Self.nav(vobuEnde: 2, kategorie: 0x7000, ilvuEnde: 2, naechste: 5)
        sektoren[9] = Self.nav(vobuEnde: 1, kategorie: 0x7000, ilvuEnde: 1, naechste: 0x7FFF_FFFF)
        let l = Speicherleser(sektoren.flatMap { $0 })
        let r = try await Titelstrom.ilvus(l, von: 0, bis: 11 * 2048)
        let k: UInt64 = 2048
        let soll: [Range<UInt64>] = [0..<2 * k, 4 * k..<7 * k, 9 * k..<11 * k]
        #expect(r == soll)
        // Lage im Strom: die ILVUs hintereinander
        let teil = Titelstrom.Teil(von: 100, laenge: 7 * 2048, clip: "", inZeit: 0, outZeit: 0, imClip: 0, bereiche: r)
        #expect(teil.lage(0) == 100)
        #expect(teil.lage(4 * k) == 100 + 2 * k)
        #expect(teil.lage(10 * k + 5) == 100 + 6 * k + 5)
        #expect(teil.lage(2 * k) == nil && teil.lage(11 * k) == nil)
        // Ohne NAV am Anfang oder ohne ILVU-Kennung: kein Titelstrom (501 wie bisher)
        await #expect(throws: Titelstrom.Fehler.nichtMoeglich(.verschachtelt)) { try await Titelstrom.ilvus(l, von: 2 * 2048, bis: 11 * 2048) }
        sektoren[0] = Self.nav(vobuEnde: 0, kategorie: 0x0000, ilvuEnde: 1, naechste: 4)
        await #expect(throws: Titelstrom.Fehler.nichtMoeglich(.verschachtelt)) {
            try await Titelstrom.ilvus(Speicherleser(sektoren.flatMap { $0 }), von: 0, bis: 11 * 2048)
        }
        // Verweis zurueck oder ueber das Zellende: die Kette endet dort
        sektoren[0] = Self.nav(vobuEnde: 1, kategorie: 0x7000, ilvuEnde: 1, naechste: 1)
        let kurz = try await Titelstrom.ilvus(Speicherleser(sektoren.flatMap { $0 }), von: 0, bis: 11 * 2048)
        #expect(kurz == [0..<2 * k])
    }

    /// Zellen eines Winkels: ausserhalb der Bloecke alle, aus jedem Block die k-te (Server-Sitzung 29).
    @Test func zellenEinesWinkels() {
        func z(_ id: Int, _ block: DVDZelle.Block, _ winkel: Bool) -> DVDZelle {
            DVDZelle(block: block, winkelblock: winkel, nahtlos: false, verschachtelt: winkel, dauer: 1, ersterSektor: UInt32(id),
                     ersteILVUEnde: 0, letzteVOBU: 0, letzterSektor: UInt32(id), vobID: 1, zellID: id)
        }
        let kette = [z(1, .keiner, false), z(2, .erste, true), z(3, .mitte, true), z(4, .letzte, true), z(5, .keiner, false),
                     z(6, .erste, true), z(7, .letzte, true)]
        #expect(Titelstrom.zellen(kette, winkel: 1).map(\.zellID) == [1, 2, 5, 6])
        #expect(Titelstrom.zellen(kette, winkel: 2).map(\.zellID) == [1, 3, 5, 7])
        // Block mit weniger Winkeln: dort keine Zelle
        #expect(Titelstrom.zellen(kette, winkel: 3).map(\.zellID) == [1, 4, 5])
    }

    /// Blu-ray-PlayItem mit Winkeln: Clipnamen der weiteren Winkel (je 10 Bytes nach Zahl und Flags).
    @Test func winkelClipsDerPlaylist() {
        var i = BlurayPlayItem(clip: "00001", codec: "M2TS", inTime: 0, outTime: 1, connectionCondition: 1, angles: 3, streams: [],
                               winkelClips: ["00002", "00003"])
        #expect(i.clip(winkel: 1) == "00001" && i.clip(winkel: 2) == "00002" && i.clip(winkel: 3) == "00003")
        #expect(i.clip(winkel: 4) == "00001" && i.clip(winkel: 0) == "00001")
        i.winkelClips = []
        #expect(i.clip(winkel: 2) == "00001")
        let p = BlurayPlaylist(name: "x", version: "0200", items: [i, BlurayPlayItem(clip: "00000", codec: "M2TS", inTime: 0, outTime: 1,
                                                                                    connectionCondition: 1, angles: 1, streams: [])], marks: [])
        #expect(p.winkel == 3)
    }
}
