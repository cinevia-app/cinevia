import FilmhortKern
import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_server

/// VobSub als PNG-Zeitplan (Server-Sitzung 26, Auftrag 20 Punkt 3): Dekoder, PNG ohne zlib, Inflate.
@Suite("Bilduntertitel")
struct BilduntertitelTests {
    /// 4x2 bei (10, 20): oben 1,1,2,2, unten 3,3,3,3; Palette 0->0, 1->1, 2->2, 3->3; Deckkraft 0,15,15,15;
    /// erzwungen; Stopp nach 176 Einheiten (2,0025 s).
    static let spu: [UInt8] = {
        let pixel: [UInt8] = [0x9A, 0x00, 0x03]
        let d1Start = 4 + pixel.count
        var d1: [UInt8] = [0x00, 0x00, 0, 0,
                           0x03, 0x32, 0x10, 0x04, 0xFF, 0xF0,
                           0x05, 0x00, 0xA0, 0x0D, 0x01, 0x40, 0x15,
                           0x06, 0x00, 0x04, 0x00, 0x05,
                           0x00, 0xFF]
        let d2Start = d1Start + d1.count
        d1[2] = UInt8(d2Start >> 8); d1[3] = UInt8(d2Start & 0xFF)
        let d2: [UInt8] = [0x00, 176, UInt8(d2Start >> 8), UInt8(d2Start & 0xFF), 0x02, 0xFF]
        let gesamt = d2Start + d2.count
        return [UInt8(gesamt >> 8), UInt8(gesamt & 0xFF), UInt8(d1Start >> 8), UInt8(d1Start & 0xFF)] + pixel + d1 + d2
    }()

    static let idx = Array("# VobSub index file, v7\nsize: 720x480\npalette: 000000, ff0000, 00ff00, 0000ff, 111111, 222222, 333333, 444444, 555555, 666666, 777777, 888888, 999999, aaaaaa, bbbbbb, cccccc\n".utf8)

    @Test func kopfUndAnzeige() throws {
        let k = Bilduntertitel.kopf(Self.idx)
        #expect(k.breite == 720 && k.hoehe == 480 && k.palette[1] == (255, 0, 0) && k.palette[15] == (0xCC, 0xCC, 0xCC))
        #expect(Bilduntertitel.kopf(nil).breite == 720 && Bilduntertitel.kopf(Array("size: 0x0".utf8)).hoehe == 576)
        let e = Untertitel.Eintrag(start: 5_000_000_000, ende: 9_000_000_000, daten: Self.spu)
        let a = try #require(Bilduntertitel.anzeige(e, nummer: 3, kopf: k))
        #expect(a.x == 10 && a.y == 20 && a.breite == 4 && a.hoehe == 2 && a.erzwungen && a.nummer == 3)
        #expect(a.start == 5_000_000_000 && a.ende == 5_000_000_000 + 176 * 1024 * 100_000 / 9)
        #expect(a.farben.map(\.a) == [0, 255, 255, 255] && a.farben[1] == .init(r: 255, g: 0, b: 0, a: 255) && a.farben[3] == .init(r: 0, g: 0, b: 255, a: 255))
        #expect(Bilduntertitel.pixel(a, e.daten) == [1, 1, 2, 2, 3, 3, 3, 3])
        // Ohne Stopp-Befehl gilt das Blockende; kaputte und leere Pakete zeigen nichts
        var ohneStopp = Self.spu
        ohneStopp[ohneStopp.count - 2] = 0xFF
        #expect(Bilduntertitel.anzeige(.init(start: 0, ende: 7_000, daten: ohneStopp), nummer: 0, kopf: k)?.ende == 7_000)
        // Stopp 0xFFFF (ffmpeg ohne Ende) gilt als unbekannt; das naechste Paket beendet die Anzeige
        var offen = Self.spu
        offen[offen.count - 6] = 0xFF; offen[offen.count - 5] = 0xFF
        #expect(Bilduntertitel.anzeige(.init(start: 0, ende: 7_000, daten: offen), nummer: 0, kopf: k)?.ende == 7_000)
        #expect(Bilduntertitel.anzeige(e, nummer: 0, kopf: k, naechster: 6_000_000_000)?.ende == 6_000_000_000)
        #expect(Bilduntertitel.anzeige(.init(start: 0, ende: 1, daten: [0, 4, 0, 9]), nummer: 0, kopf: k) == nil)
        #expect(Bilduntertitel.anzeige(.init(start: 0, ende: 1, daten: Array(Self.spu.prefix(12))), nummer: 0, kopf: k) == nil)
        // Zeitplan: Sekunden, Pfad mit Nummer, erzwungen nur wenn wahr
        let s = Untertitel.Spur(codecID: "S_VOBSUB", codecPrivate: Self.idx, sprache: "ger",
                                eintraege: [.init(start: 0, ende: 1, daten: [0, 4, 0, 4]), e])
        let plan = Bilduntertitel.zeitplan(s, spur: 5, basis: "/api/v1/dateien/dat-1/untertitel/5/bilder")
        #expect(plan.aufloesung == Aufloesung(breite: 720, hoehe: 480) && plan.eintraege.count == 1)
        #expect(plan.eintraege.first == .init(nummer: 1, start: 5, ende: 7.002, bild: "/api/v1/dateien/dat-1/untertitel/5/bilder/1",
                                              x: 10, y: 20, breite: 4, hoehe: 2, erzwungen: true))
    }

    /// PNG: Signatur, IHDR (Farbtyp 3), PLTE, tRNS, IDAT mit Filterbyte 0 je Zeile, CRCs stimmen.
    @Test func pngPalette() throws {
        let k = Bilduntertitel.kopf(Self.idx)
        let e = Untertitel.Eintrag(start: 0, ende: 1, daten: Self.spu)
        let a = try #require(Bilduntertitel.anzeige(e, nummer: 0, kopf: k))
        let png = Bilduntertitel.png(a, e)
        #expect(Array(png.prefix(8)) == [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        var chunks: [String: [UInt8]] = [:]
        var i = 8
        while i + 12 <= png.count {
            let n = Int(png[i]) << 24 | Int(png[i + 1]) << 16 | Int(png[i + 2]) << 8 | Int(png[i + 3])
            let typ = String(decoding: png[i + 4..<i + 8], as: UTF8.self)
            let daten = Array(png[i + 8..<i + 8 + n])
            let crc = UInt32(png[i + 8 + n]) << 24 | UInt32(png[i + 9 + n]) << 16 | UInt32(png[i + 10 + n]) << 8 | UInt32(png[i + 11 + n])
            #expect(crc == PNG.crc32(Array(png[i + 4..<i + 8 + n])), "CRC \(typ)")
            chunks[typ] = daten
            i += 12 + n
        }
        #expect(i == png.count && chunks["IEND"] == [])
        #expect(chunks["IHDR"] == [0, 0, 0, 4, 0, 0, 0, 2, 8, 3, 0, 0, 0])
        #expect(chunks["PLTE"] == [0, 0, 0, 255, 0, 0, 0, 255, 0, 0, 0, 255] && chunks["tRNS"] == [0, 255, 255, 255])
        #expect(try Inflate.zlib(try #require(chunks["IDAT"])) == [0, 1, 1, 2, 2, 0, 3, 3, 3, 3])
        // Bekannte CRC-32 ("123456789" -> CBF43926) und Adler-32 ("Wikipedia" -> 11E60398)
        #expect(PNG.crc32(Array("123456789".utf8)) == 0xCBF4_3926 && PNG.adler32(Array("Wikipedia".utf8)) == 0x11E6_0398)
    }

    /// Deflate und Inflate gegeneinander (Laeufe, Zufall, leer) und Inflate gegen einen zlib-Strom mit
    /// dynamischen Codes (Python `zlib.compress(..., 9)`).
    @Test func deflateUndInflate() throws {
        var zufall = SystemRandomNumberGenerator()
        let proben: [[UInt8]] = [[], [7], [UInt8](repeating: 0, count: 100_000),
                                 (0..<50_000).map { _ in UInt8.random(in: 0...3, using: &zufall) },
                                 (0..<3000).map { UInt8($0 % 251) }, Array(String(repeating: "abcabcabd", count: 400).utf8)]
        for p in proben {
            let z = PNG.zlib(p)
            #expect(try Inflate.zlib(z) == p, "\(p.count) Bytes")
            #expect(Array(z.suffix(4)) == PNG.be32(PNG.adler32(p)))
        }
        #expect(PNG.zlib([UInt8](repeating: 0, count: 721 * 576)).count < 3000)   // 258 Bytes je 13 Bit
        let dynamisch = try #require(Data(base64Encoded: Self.dynamisch))
        #expect(dynamisch[2] >> 1 & 3 == 2)
        let soll = (0..<120).map { "\($0 * $0 % 97) aaaabbbc Zeile \($0)\n" }.joined()
        #expect(String(decoding: try Inflate.zlib(Array(dynamisch)), as: UTF8.self) == soll)
        // Kaputt und zu gross
        #expect(throws: Inflate.Fehler.self) { try Inflate.zlib(Array(dynamisch.prefix(40))) }
        #expect(throws: Inflate.Fehler.self) { try Inflate.zlib(PNG.zlib([UInt8](repeating: 1, count: 5000)), grenze: 1000) }
        // ContentEncoding: zlib entpacken, abgestreiften Kopf davor
        #expect(try Untertitel.entpackt(PNG.zlib(Self.spu), .zlib) == Self.spu)
        #expect(try Untertitel.entpackt(Array(Self.spu.dropFirst(2)), .kopf(Array(Self.spu.prefix(2)))) == Self.spu)
        #expect(try Untertitel.entpackt([1, 2], .zlib) == [])
    }

    /// Ein PGS-Display-Set: PCS (1920x1080, Epochenbeginn, Palette 0, Objekte), PDS, ODS je Objekt, END.
    static func pgsSatz(objekte: [(id: Int, x: Int, y: Int, erzwungen: Bool, ausschnitt: [Int]?)], ods: [(id: Int, w: Int, h: Int, rle: [UInt8])],
                        palette: [[UInt8]]) -> [UInt8] {
        func seg(_ t: UInt8, _ d: [UInt8]) -> [UInt8] { [t, UInt8(d.count >> 8), UInt8(d.count & 0xFF)] + d }
        func b16(_ v: Int) -> [UInt8] { [UInt8(v >> 8), UInt8(v & 0xFF)] }
        var pcs = b16(1920) + b16(1080) + [0x10] + b16(1) + [0x80, 0, 0, UInt8(objekte.count)]
        for o in objekte {
            pcs += b16(o.id) + [0, (o.ausschnitt != nil ? 0x80 : 0) | (o.erzwungen ? 0x40 : 0)] + b16(o.x) + b16(o.y)
            pcs += (o.ausschnitt ?? []).flatMap(b16)
        }
        var r = seg(0x16, pcs) + seg(0x17, [1, 0] + b16(0) + b16(0) + b16(1920) + b16(1080))
        r += seg(0x14, [0, 0] + palette.flatMap { $0 })
        for o in ods {
            let n = o.rle.count + 4
            r += seg(0x15, b16(o.id) + [0, 0xC0, UInt8(n >> 16), UInt8(n >> 8 & 0xFF), UInt8(n & 0xFF)] + b16(o.w) + b16(o.h) + o.rle)
        }
        return r + seg(0x80, [])
    }

    @Test func pgsAlsBilder() throws {
        // Objekt 0 (4x2): 1,1,0,0 / 1,1,1,1; Objekt 1 (3x3, nur 2x1 ab (1,1) gezeigt): Farbe 2
        let o0: [UInt8] = [0x01, 0x01, 0x00, 0x02, 0x00, 0x00, 0x00, 0x84, 0x01, 0x00, 0x00]
        let o1: [UInt8] = [0x00, 0x83, 0x02, 0x00, 0x00, 0x00, 0x83, 0x02, 0x00, 0x00, 0x00, 0x83, 0x02, 0x00, 0x00]
        let palette: [[UInt8]] = [[0, 16, 128, 128, 0], [1, 235, 128, 128, 255], [2, 81, 240, 90, 200]]
        let satz = Self.pgsSatz(objekte: [(0, 100, 900, false, nil), (1, 110, 905, true, [1, 1, 2, 1])],
                                ods: [(0, 4, 2, o0), (1, 3, 3, o1)], palette: palette)
        let leeren: [UInt8] = [0x16, 0, 11, 0x07, 0x80, 0x04, 0x38, 0x10, 0x00, 0x02, 0x00, 0x00, 0x00, 0x00, 0x80, 0, 0]
        // Ein zweiter Satz ohne PDS und ODS zeigt Objekt 0 noch einmal (Epoche geht weiter)
        var wieder = Self.pgsSatz(objekte: [(0, 300, 950, false, nil)], ods: [], palette: [])
        wieder[10] = 0x00   // composition_state normal
        wieder.removeSubrange(wieder.firstIndex(of: 0x14)!..<wieder.firstIndex(of: 0x14)! + 5)
        let s = Untertitel.Spur(codecID: "S_HDMV/PGS", codecPrivate: nil, sprache: nil, eintraege: [
            .init(start: 1_000_000_000, ende: 5_000_000_000, daten: satz),
            .init(start: 3_500_000_000, ende: 7_500_000_000, daten: leeren),
            .init(start: 8_000_000_000, ende: 9_000_000_000, daten: wieder)])
        let (aufloesung, anzeigen) = PGS.anzeigen(s)
        #expect(aufloesung == Aufloesung(breite: 1920, hoehe: 1080) && anzeigen.map(\.nummer) == [0, 2])
        let a = try #require(anzeigen.first)
        #expect(a.x == 100 && a.y == 900 && a.breite == 12 && a.hoehe == 6 && a.erzwungen && a.start == 1_000_000_000 && a.ende == 3_500_000_000)
        #expect(a.palette[1] == .init(r: 255, g: 255, b: 255, a: 255) && a.palette[0].a == 0 && a.palette[2].a == 200)
        #expect(PGS.pixel(a.teile[0].objekt) == [1, 1, 0, 0, 1, 1, 1, 1])
        #expect(PGS.pixel(a.teile[1].objekt) == [UInt8](repeating: 2, count: 9))
        #expect(anzeigen[1].x == 300 && anzeigen[1].ende == 9_000_000_000 && !anzeigen[1].erzwungen)
        // PNG: 12x6, Objekt 0 links oben, der Ausschnitt von Objekt 1 bei (10, 5)
        let png = try #require(Bilduntertitel.png(s, nummer: 0))
        let idat = try #require(Self.chunk(png, "IDAT"))
        let zeilen = try Inflate.zlib(idat)
        #expect(zeilen.count == 6 * 13)
        func px(_ x: Int, _ y: Int) -> UInt8 { zeilen[y * 13 + 1 + x] }
        #expect([px(0, 0), px(1, 0), px(2, 0), px(0, 1), px(3, 1), px(10, 5), px(11, 5), px(9, 5), px(5, 3)] == [1, 1, 0, 1, 1, 2, 2, 0, 0])
        #expect(Self.chunk(png, "tRNS") == [0, 255, 200] && Bilduntertitel.png(s, nummer: 1) == nil)
        #expect(Bilduntertitel.png(s, nummer: 2) != nil && Bilduntertitel.png(s, nummer: 3) == nil)
        let plan = Bilduntertitel.zeitplan(s, spur: 3, basis: "/b")
        #expect(plan.eintraege.map(\.bild) == ["/b/0", "/b/2"] && plan.eintraege.map(\.ende) == [3.5, 9] && plan.eintraege[0].erzwungen == true)
        // YCbCr: Schwarz und Weiss in beiden Matrizen
        #expect(PGS.rgb(y: 16, cr: 128, cb: 128, a: 1, hd: true) == .init(r: 0, g: 0, b: 0, a: 1))
        #expect(PGS.rgb(y: 235, cr: 128, cb: 128, a: 1, hd: false) == .init(r: 255, g: 255, b: 255, a: 1))
    }

    static func chunk(_ png: [UInt8], _ typ: String) -> [UInt8]? {
        var i = 8
        while i + 12 <= png.count {
            let n = Int(png[i]) << 24 | Int(png[i + 1]) << 16 | Int(png[i + 2]) << 8 | Int(png[i + 3])
            if String(decoding: png[i + 4..<i + 8], as: UTF8.self) == typ { return Array(png[i + 8..<i + 8 + n]) }
            i += 12 + n
        }
        return nil
    }

    static let dynamisch = """
        eNptVjmSHDEMy/GKeYJIitdXnHlcG7hq/x9vbzpAhyhJDV4Az+vv873f73+vP1//v79eB/YJGe4n5NhPKGD1iV14fmKJoHOFS+81in47GGK3CCJ84HTXnjCaQEc7gQHGLoITkyg+WVgK2hrB\
        NAd9CFwYvekHSdfdsJRJd1yuVmCJvF9cfjOxfL2QxNMbQ9igKHRfOOU9DoauhyHp5+FwykcEhhvwoijKeNqNKEXB+OQTEKUznogYXFwifw+CeF6D8UkHD8pTISrGvRjifhNNod9C88lG85ujwBXX84gfpQlK6YJ8BkeZV6Qj\
        UyQuS6Q4WxQjR5QtVxS4jmiFMtE05aK9KkQj1hUtWymau0qMQbUYmBqerFoxgn3EsLaJsW4XAtAhpKKvEJVOIT9dQqi6haT1CPHrFTI5RwjqmJDecdboCSHmc4XsTwqDmGInmRaOM6OsaYWH7RFmtyZccV3Y5wbb7F5240027S1Q\
        IbbFuRHvLf/XzhEM7ahg7LiI206IFNm5Ipt2UiTeTimzb+X2Z5Tdn1V+/7svMKjazp6FQVj+szEIz//dGZjuszQI1zc1TfasDSleGDGj9iwOP+dS7Hg=
        """
}
