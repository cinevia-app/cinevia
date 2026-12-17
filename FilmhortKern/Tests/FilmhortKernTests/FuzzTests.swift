import Foundation
import Testing
@testable import FilmhortKern

/// Mutations-Tests fuer die Leser im Kern (Server-Sitzung 13): zufaellige Byte-Fehler, abgeschnittene
/// Dateien, absurde Laengenfelder. Erwartet: kein Absturz (der Testprozess liefe sonst nicht weiter),
/// keine Endlosschleife (Zeit je Fall, Zahl der Lesezugriffe begrenzt) und begrenzter Speicher
/// (Bytes je Lesezugriff und gesamt begrenzt). Fester Zufallskeim; `FILMHORT_FUZZ=1` laeuft lange
/// (20000 Faelle je Leser), `FILMHORT_FUZZ_KEIM=<zahl>` waehlt einen anderen Keim.
@Suite("Mutations-Tests der Leser", .serialized, .timeLimit(.minutes(10)))
struct FuzzTests {
    static let lang = ProcessInfo.processInfo.environment["FILMHORT_FUZZ"] == "1"
    static let faelle = lang ? 20000 : 300
    static let keim = ProcessInfo.processInfo.environment["FILMHORT_FUZZ_KEIM"].flatMap(UInt64.init) ?? 0x5EED_F11E
    /// Nur diesen Fall laufen lassen und seine Mutation ausgeben (Fundstelle nachstellen).
    static let nurFall = ProcessInfo.processInfo.environment["FILMHORT_FUZZ_FALL"].flatMap(Int.init)

    /// SplitMix64: klein, schnell, reproduzierbar.
    struct Zufall: RandomNumberGenerator {
        var s: UInt64
        mutating func next() -> UInt64 {
            s &+= 0x9E37_79B9_7F4A_7C15
            var z = s
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    enum Grenze: Error { case zuVieleZugriffe, zuGross(UInt64), zuVielGesamt }

    /// Wacht ueber einen Leser und verfaelscht ihn: ueberschriebene Bytes, kuerzere Groesse.
    final class Waechter: Bereichsleser, @unchecked Sendable {
        let basis: any Bereichsleser
        let groesse: UInt64
        let ueberschrieben: [UInt64: UInt8]
        let lock = NSLock()
        var zugriffe = 0, gelesen: UInt64 = 0, groessterZugriff: UInt64 = 0
        var bereiche: [Range<UInt64>] = []
        static let hoechstensZugriffe = 200_000
        static let hoechstensJeZugriff: UInt64 = 64 << 20
        static let hoechstensGesamt: UInt64 = 512 << 20

        init(_ basis: any Bereichsleser, groesse: UInt64? = nil, ueberschrieben: [UInt64: UInt8] = [:]) {
            self.basis = basis
            self.groesse = min(groesse ?? basis.groesse, basis.groesse)
            self.ueberschrieben = ueberschrieben
        }

        func lies(_ bereich: Range<UInt64>) async throws -> [UInt8] {
            guard bereich.upperBound <= groesse else { throw LeseFehler.ausserhalb(bereich, groesse: groesse) }
            try lock.withLock {
                zugriffe += 1
                gelesen += UInt64(bereich.count)
                groessterZugriff = max(groessterZugriff, UInt64(bereich.count))
                if bereiche.count < 10_000 { bereiche.append(bereich) }
                if zugriffe > Self.hoechstensZugriffe { throw Grenze.zuVieleZugriffe }
                if UInt64(bereich.count) > Self.hoechstensJeZugriff { throw Grenze.zuGross(UInt64(bereich.count)) }
                if gelesen > Self.hoechstensGesamt { throw Grenze.zuVielGesamt }
            }
            var b = try await basis.lies(bereich)
            for (p, w) in ueberschrieben where bereich.contains(p) { b[Int(p - bereich.lowerBound)] = w }
            return b
        }
    }

    /// Eine Mutation: Stellen und neue Werte, dazu vielleicht eine kuerzere Groesse.
    static func mutation(_ z: inout Zufall, stellen: [Range<UInt64>], groesse: UInt64) -> (ueber: [UInt64: UInt8], groesse: UInt64?) {
        func stelle() -> UInt64 {
            let r = stellen.randomElement(using: &z) ?? 0..<max(groesse, 1)
            return r.isEmpty ? r.lowerBound : UInt64.random(in: r, using: &z)
        }
        var u: [UInt64: UInt8] = [:]
        var kuerzer: UInt64?
        switch Int.random(in: 0..<6, using: &z) {
        case 0:   // einzelne Bits und Bytes
            for _ in 0..<Int.random(in: 1...8, using: &z) { u[stelle()] = UInt8.random(in: 0...255, using: &z) }
        case 1:   // absurde Laengenfelder: 0xFF
            let p = stelle(); for i in 0..<UInt64.random(in: 1...8, using: &z) { u[p + i] = 0xFF }
        case 2:   // Nullen (Laenge 0, Zeiger 0)
            let p = stelle(); for i in 0..<UInt64.random(in: 1...8, using: &z) { u[p + i] = 0 }
        case 3:   // Grenzwerte
            let p = stelle(); u[p] = [0x7F, 0x80, 0x01, 0xFE].randomElement(using: &z)!
        case 4:   // abgeschnitten
            kuerzer = stelle()
        default:  // mehrere Fehler und abgeschnitten
            for _ in 0..<Int.random(in: 2...32, using: &z) { u[stelle()] = UInt8.random(in: 0...255, using: &z) }
            if Bool.random(using: &z) { kuerzer = stelle() }
        }
        return (u.filter { $0.key < groesse }, kuerzer)
    }

    /// Laeuft `faelle` Mutationen eines Lesers durch; Fehler (throws) sind erlaubt, Grenzen und
    /// lange Laufzeiten sind Fundstellen.
    static func pruefe(_ name: String, _ basis: any Bereichsleser, faelle: Int = faelle,
                       _ lesen: @escaping (any Bereichsleser) async throws -> Void) async throws {
        // sauberer Lauf: muss gehen, liefert die Stellen, die der Leser ueberhaupt ansieht
        let sauber = Waechter(basis)
        try await lesen(sauber)
        // Bloecke zu 4 KB ueber jeden gelesenen Bereich verteilt (hoechstens 64 je Bereich): Leser, die
        // die ganze Datei auf einmal holen (Strom.kopf), werden so nicht nur am Anfang verfaelscht
        let stellen = sauber.bereiche.flatMap { b -> [Range<UInt64>] in
            let n = max(1, min(64, Int((b.upperBound - b.lowerBound + 4095) / 4096)))
            let schritt = (b.upperBound - b.lowerBound) / UInt64(n)
            return (0..<UInt64(n)).map { i in
                let a = b.lowerBound + i * schritt
                return a..<min(b.upperBound, a + 4096)
            }
        }
        var z = Zufall(s: keim ^ UInt64(truncatingIfNeeded: name.hashValue & 0) ^ UInt64(truncatingIfNeeded: name.utf8.reduce(0) { $0 &* 31 &+ Int($1) }))
        var funde: [String] = []
        var fehlerarten: [String: Int] = [:]
        for fall in 0..<faelle {
            let (u, kuerzer) = mutation(&z, stellen: stellen, groesse: basis.groesse)
            if let n = Self.nurFall {
                guard fall == n else { continue }
                print("Fall \(n) \(name): Groesse \(kuerzer.map(String.init) ?? "gleich"), \(u.sorted { $0.key < $1.key }.map { String(format: "%llu=%02X", $0.key, $0.value) }.joined(separator: " "))")
            }
            let w = Waechter(basis, groesse: kuerzer, ueberschrieben: u)
            let start = Date()
            do {
                try await lesen(w)
                fehlerarten["ok", default: 0] += 1
            } catch let g as Grenze {
                funde.append("\(name) Fall \(fall): \(g), \(w.zugriffe) Zugriffe, \(w.gelesen) Bytes")
            } catch {
                fehlerarten[String(describing: type(of: error)), default: 0] += 1
            }
            let dauer = Date().timeIntervalSince(start)
            if dauer > 2 { funde.append("\(name) Fall \(fall): \(String(format: "%.1f", dauer)) s") }
            if w.groessterZugriff > max(16 << 20, 4 * sauber.groessterZugriff) {
                funde.append("\(name) Fall \(fall): Zugriff mit \(w.groessterZugriff) Bytes (sauber \(sauber.groessterZugriff))")
            }
        }
        print("Fuzz \(name): \(faelle) Faelle, Keim \(keim), \(fehlerarten.sorted { $0.key < $1.key })")
        #expect(funde.isEmpty, "\(funde.count) Fundstellen:\n\(funde.prefix(20).joined(separator: "\n"))")
    }

    /// Der Leser liefert kein Ergebnis (Strom.kopf: nil). Im sauberen Lauf ein Fehler der Ausgangsdaten,
    /// unter Mutation erlaubt und getrennt gezaehlt.
    struct NichtErkannt: Error {}

    // MARK: Ausgangsdaten

    /// Kleine echte Dateien in `Fuzzdaten/` (Server-Sitzung 14): Anfang von `bdmv-zwei-clips` 00001.m2ts
    /// (192 KB, H.264 und zwei AC-3) und `dvd-pal-zwei-kapitel` VTS_01_1.VOB (128 KB) aus
    /// pruefen/testmedien.sh, dazu mit ffmpeg aus testsrc2 und sine erzeugt: `klein.ts` (MPEG-TS, H.264,
    /// AC-3 deu), `klein.mp4` und `klein.mov` (H.264, AAC deu, zwei Kapitel). Alles ohne fremde Rechte.
    static func datei(_ name: String) throws -> [UInt8] {
        let pfad = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fuzzdaten/" + name)
        return [UInt8](try Data(contentsOf: pfad))
    }

    static func crc32(_ b: [UInt8]) -> [UInt8] {
        var c: UInt32 = 0xFFFF_FFFF
        for x in b {
            c ^= UInt32(x) << 24
            for _ in 0..<8 { c = c & 0x8000_0000 != 0 ? (c << 1) ^ 0x04C1_1DB7 : c << 1 }
        }
        return [UInt8(c >> 24), UInt8(c >> 16 & 0xFF), UInt8(c >> 8 & 0xFF), UInt8(c & 0xFF)]
    }

    /// Kleiner Transportstrom: PAT, PMT (H.264 und AC-3), PES mit PTS; `m2ts` mit 4 Bytes Zeitstempel.
    static func transportstrom(m2ts: Bool) -> [UInt8] {
        func paket(_ pid: Int, start: Bool, _ nutz: [UInt8], zaehler: Int) -> [UInt8] {
            var p: [UInt8] = [0x47, UInt8((start ? 0x40 : 0) | pid >> 8), UInt8(pid & 0xFF)]
            let rest = 184 - nutz.count
            if rest > 0 {
                p += [UInt8(0x30 | zaehler & 0xF), UInt8(rest - 1)] + (rest > 1 ? [0x00] + [UInt8](repeating: 0xFF, count: rest - 2) : [])
            } else { p += [UInt8(0x10 | zaehler & 0xF)] }
            p += nutz.prefix(184)
            return (m2ts ? [0, 0, 0, 0] : []) + p
        }
        func tabelle(_ id: UInt8, _ ext: Int, _ inhalt: [UInt8]) -> [UInt8] {
            let n = inhalt.count + 5 + 4
            let t = [id, UInt8(0xB0 | n >> 8), UInt8(n & 0xFF), UInt8(ext >> 8), UInt8(ext & 0xFF), 0xC1, 0, 0] + inhalt
            return [0] + t + crc32(t)
        }
        func pes(_ sid: UInt8, pts: Int64, _ daten: [UInt8]) -> [UInt8] {
            let p = [UInt8(0x21 | (pts >> 29) & 0x0E), UInt8(pts >> 22 & 0xFF), UInt8(0x01 | (pts >> 14) & 0xFE),
                     UInt8(pts >> 7 & 0xFF), UInt8(0x01 | (pts << 1) & 0xFE)]
            let laenge = sid == 0xE0 ? 0 : daten.count + 8
            return [0, 0, 1, sid, UInt8(laenge >> 8), UInt8(laenge & 0xFF), 0x80, 0x80, 5] + p + daten
        }
        let pat = tabelle(0x00, 1, [0, 1, 0xF0, 0x00])
        let pmt = tabelle(0x02, 1, [0xF0, 0x11, 0xF0, 0x00, 0x1B, 0xF0, 0x11, 0xF0, 0x00, 0x81, 0xF1, 0x00, 0xF0, 0x00])
        let sps: [UInt8] = [0, 0, 0, 1, 0x09, 0xF0, 0, 0, 0, 1, 0x67, 0x64, 0x00, 0x28, 0xAC, 0xD9, 0x40, 0x78, 0x02, 0x27, 0xE5, 0x84, 0, 0, 3, 0, 4, 0, 0, 3, 0, 0xCA, 0x3C, 0x60, 0xC6, 0x58,
                            0, 0, 0, 1, 0x68, 0xEB, 0xE3, 0xCB, 0x22, 0xC0, 0, 0, 0, 1, 0x65, 0x88, 0x84]
        let ac3: [UInt8] = [0x0B, 0x77, 0x12, 0x34, 0x14, 0x40, 0x43, 0xFF] + [UInt8](repeating: 0x55, count: 60)
        var b = paket(0, start: true, pat, zaehler: 0) + paket(0x1000, start: true, pmt, zaehler: 0)
        for i in 0..<40 {
            b += paket(0x1011, start: true, pes(0xE0, pts: 90_000 + Int64(i) * 3754, sps + [UInt8](repeating: UInt8(i), count: 100)), zaehler: i)
            b += paket(0x1100, start: true, pes(0xBD, pts: 90_000 + Int64(i) * 2880, ac3), zaehler: i)
        }
        return b
    }

    /// Programmstrom: Pack-Kopf, System-Kopf, Video- und AC-3-PES.
    static func programmstrom() -> [UInt8] {
        let pack: [UInt8] = [0, 0, 1, 0xBA, 0x44, 0, 4, 0, 4, 1, 0x01, 0x89, 0xC3, 0xF8]
        let system: [UInt8] = [0, 0, 1, 0xBB, 0, 12, 0x80, 0xC4, 0xE1, 0x04, 0xE1, 0xFF, 0xE0, 0xE0, 0xE8, 0xBD, 0xE0, 0x3A]
        var b = pack + system
        for i in 0..<60 {
            let v = Array(transportstrom(m2ts: false)[(2 * 188 + 4 + 9 + 5)..<(2 * 188 + 4 + 9 + 5 + 60)])
            b += pack + [0, 0, 1, 0xE0, 0, UInt8(v.count + 8), 0x81, 0x80, 5, 0x21, 0, UInt8(1 + i * 2), 0x00, 0x01] + v
            b += [0, 0, 1, 0xBD, 0, 72, 0x81, 0x80, 5, 0x21, 0, UInt8(1 + i * 2), 0x00, 0x01, 0x80, 1, 0, 1, 0x0B, 0x77] + [UInt8](repeating: 0x33, count: 52)
        }
        return b + [0, 0, 1, 0xB9]
    }

    static func mpls() -> [UInt8] {
        let stn = BD.stn(video: [BD.video(0x1011)], audio: [BD.audio(0x1100, 0x81, "deu"), BD.audio(0x1101, 0x83, "eng")], pg: [BD.pg(0x1200, "deu")])
        return BD.mpls(items: [BD.playItem(clip: "00001", inTime: 0, outTime: 45_000 * 600, stn: stn),
                               BD.playItem(clip: "00002", inTime: 0, outTime: 45_000 * 300, stn: stn, angles: ["00003"])],
                       marks: [(1, 0, 0), (1, 0, 45_000 * 300), (1, 1, 0)])
    }

    static func clpi() -> [UInt8] {
        BD.clpi(packets: 500_000, start: 27_000_000, end: 27_000_000 + 45_000 * 600,
                streams: [(0x1011, 0x1B, [0x61]), (0x1100, 0x81, [0x61] + BD.ascii("deu")), (0x1200, 0x90, BD.ascii("eng"))],
                videoPID: 0x1011, entries: (0..<50).map { (pts: Int64(27_000_000 + $0 * 45_000), spn: Int64($0 * 1000)) })
    }

    // MARK: Leser

    @Test func blurayPlaylistUndClipinfo() async throws {
        let m = Self.mpls()
        try await Self.pruefe("MPLS", Speicherleser(m)) { l in _ = try BlurayPlaylist.parse(try await l.lies(0..<l.groesse)) }
        try await Self.pruefe("CLPI", Speicherleser(Self.clpi())) { l in _ = try BlurayClipInfo.parse(try await l.lies(0..<l.groesse)) }
    }

    @Test func dvdIFO() async throws {
        let vmg = DVDTests.vmg, vts = DVDTests.vts
        // VMG und VTS hintereinander, jede Mutation trifft eine der beiden
        try await Self.pruefe("IFO", Speicherleser(vmg + vts)) { l in
            let b = try await l.lies(0..<l.groesse)
            let teilA = Array(b.prefix(vmg.count)), teilB = Array(b.dropFirst(vmg.count))
            _ = try await DVDDisc.open(MemoryFileProvider(files: ["VIDEO_TS/VIDEO_TS.IFO": teilA, "VIDEO_TS/VTS_01_0.IFO": teilB]))
        }
    }

    @Test func matroska() async throws {
        func el(_ id: [UInt8], _ inhalt: [UInt8]) -> [UInt8] { id + [0x40 | UInt8(inhalt.count >> 8), UInt8(inhalt.count & 0xFF)] + inhalt }
        func u(_ id: [UInt8], _ v: UInt64) -> [UInt8] { el(id, (0..<8).map { UInt8(v >> (56 - 8 * UInt64($0)) & 0xFF) }) }
        let ebml = el([0x1A, 0x45, 0xDF, 0xA3], el([0x42, 0x82], Array("matroska".utf8)))
        let info = el([0x15, 0x49, 0xA9, 0x66], u([0x2A, 0xD7, 0xB1], 1_000_000) + el([0x44, 0x89], [0x40, 0xC3, 0x88, 0, 0, 0, 0, 0]))
        let video = el([0xAE], u([0xD7], 1) + u([0x83], 1) + el([0x86], Array("V_MPEG4/ISO/AVC".utf8))
            + el([0xE0], u([0xB0], 1920) + u([0xBA], 1080) + el([0x55, 0xB0], u([0x55, 0xB1], 1) + u([0x55, 0xBA], 1))))
        let ton = el([0xAE], u([0xD7], 2) + u([0x83], 2) + el([0x86], Array("A_AC3".utf8)) + el([0x22, 0xB5, 0x9C], Array("ger".utf8))
            + el([0xE1], u([0x9F], 6)))
        // Untertitelspur mit ContentEncoding (Kopfabstreifen, Server-Sitzung 28) wie mkvmerge
        let kodierung = el([0x6D, 0x80], el([0x62, 0x40], u([0x50, 0x32], 1) + u([0x50, 0x33], 0)
            + el([0x50, 0x34], u([0x42, 0x54], 3) + el([0x42, 0x55], [0x00, 0x2A]))))
        let text = el([0xAE], u([0xD7], 3) + u([0x83], 0x11) + el([0x86], Array("S_VOBSUB".utf8)) + kodierung)
        let tracks = el([0x16, 0x54, 0xAE, 0x6B], video + ton + text)
        let kapitel = el([0x10, 0x43, 0xA7, 0x70], el([0x45, 0xB9], el([0xB6], u([0x73, 0xC4], 1) + u([0x91], 0)
            + el([0x80], el([0x85], Array("Anfang".utf8)) + el([0x43, 0x7C], Array("ger".utf8))))))
        func block(_ spur: UInt8, _ zeit: UInt16, _ n: Int) -> [UInt8] { el([0xA3], [0x80 | spur, UInt8(zeit >> 8), UInt8(zeit & 0xFF), 0x80] + [UInt8](repeating: 0xAB, count: n)) }
        // ffmpeg: CRC-32 vor dem Timestamp; Untertitelbloecke mit Cue und CueRelativePosition
        let crc = el([0xBF], [1, 2, 3, 4])
        let zeitstempel = u([0xE7], 0)
        let vorText = crc + zeitstempel + block(1, 0, 200) + block(2, 0, 100)
        let textBloecke = [block(3, 10, 40), block(3, 900, 60)]
        let rel1 = UInt64(vorText.count), rel2 = UInt64(vorText.count + textBloecke[0].count + block(1, 40, 150).count)
        let clusterInhalt = vorText + textBloecke[0] + block(1, 40, 150) + textBloecke[1] + block(2, 32, 100)
        let cluster = el([0x1F, 0x43, 0xB6, 0x75], clusterInhalt)
        func cue(_ zeit: UInt64, _ spur: UInt64, _ c: UInt64, _ rel: UInt64?) -> [UInt8] {
            el([0xBB], u([0xB3], zeit) + el([0xB7], u([0xF7], spur) + u([0xF1], c) + (rel.map { u([0xF0], $0) } ?? [])))
        }
        // SeekHead zeigt auf die Cues hinter dem Cluster; Lagen relativ zum Segmentinhalt
        func seekHead(_ cuesAn: UInt64) -> [UInt8] {
            el([0x11, 0x4D, 0x9B, 0x74], el([0x4D, 0xBB], el([0x53, 0xAB], [0x1C, 0x53, 0xBB, 0x6B]) + u([0x53, 0xAC], cuesAn)))
        }
        let vorn = seekHead(0).count + info.count + tracks.count + kapitel.count
        let clusterAn = UInt64(vorn)
        let cues = el([0x1C, 0x53, 0xBB, 0x6B], cue(0, 1, clusterAn, nil) + cue(10, 3, clusterAn, rel1) + cue(900, 3, clusterAn, rel2))
        let inhalt = seekHead(UInt64(vorn + cluster.count)) + info + tracks + kapitel + cluster + cues
        let segment = [0x18, 0x53, 0x80, 0x67, 0x01, 0, 0, 0, 0, 0, UInt8(inhalt.count >> 8), UInt8(inhalt.count & 0xFF)] + inhalt
        let datei = ebml + segment
        // sauber: die Untertitel kommen ueber die Cues, mit Kopfabstreifen in der Spur
        let k = try await Matroska.kopf(Speicherleser(datei))
        #expect(k.spuren.first { $0.nummer == 3 }?.kompression == .kopf([0x00, 0x2A]))
        let orte = try await Matroska.cueOrte(Speicherleser(datei), spur: 3)
        #expect(try await Matroska.ueberCues(Speicherleser(datei), orte, spur: 3)?.map(\.zeit) == [10, 900])
        // Fundeingaben des langen Laufs (Server-Sitzung 28): 64-Bit-Felder aus der Datei liefen ueber
        func ersetzt(_ muster: [UInt8]) -> [UInt8] {
            var d = datei
            let i = try! #require((0...(d.count - muster.count)).first { d[$0..<($0 + muster.count)].elementsEqual(muster) })
            for k in (i + muster.count - 8)..<(i + muster.count) { d[k] = 0xFF }
            return d
        }
        func u8(_ v: UInt64) -> [UInt8] { (0..<8).map { UInt8(v >> (56 - 8 * UInt64($0)) & 0xFF) } }
        let relRiesig = ersetzt([0xF0, 0x40, 0x08] + u8(rel2))
        let orteRiesig = try await Matroska.cueOrte(Speicherleser(relRiesig), spur: 3)
        #expect(try await Matroska.ueberCues(Speicherleser(relRiesig), orteRiesig, spur: 3) == nil)
        #expect(try await Matroska.spurBloecke(Speicherleser(relRiesig), spur: 3).map(\.zeit) == [10, 900])
        let typRiesig = ersetzt([0x50, 0x33, 0x40, 0x08] + u8(0))
        #expect(try await Matroska.kopf(Speicherleser(typRiesig)).spuren.first { $0.nummer == 3 }?.kompression == .andere(100 + (1 << 32)))
        try await Self.pruefe("Matroska", Speicherleser(datei)) { l in
            let k = try await Matroska.kopf(l)
            _ = try? await Matroska.spurBloecke(l, spur: k.spuren.first?.nummer ?? 1)
        }
        try await Self.pruefe("Matroska Untertitel ueber Cues", Speicherleser(datei)) { l in
            _ = try await Matroska.kopf(l)
            _ = try await Matroska.spurBloecke(l, spur: 3)
        }
    }

    @Test func transportUndProgrammstrom() async throws {
        // nil zaehlt als NichtErkannt: so zeigt die Zeile, wie oft der Leser den Strom noch erkennt
        let kopf: (any Bereichsleser) async throws -> Void = { l in
            guard let k = try await Strom.kopf(l), !k.spuren.isEmpty else { throw NichtErkannt() }
        }
        try await Self.pruefe("TS", Speicherleser(Self.transportstrom(m2ts: false)), kopf)
        try await Self.pruefe("M2TS", Speicherleser(Self.transportstrom(m2ts: true)), kopf)
        try await Self.pruefe("PS", Speicherleser(Self.programmstrom()), kopf)
        try await Self.pruefe("TS echt", Speicherleser(try Self.datei("klein.ts")), kopf)
        try await Self.pruefe("M2TS echt", Speicherleser(try Self.datei("bd-clip.m2ts")), kopf)
        try await Self.pruefe("PS echt", Speicherleser(try Self.datei("dvd.vob")), kopf)
    }

    @Test func echteStroemeWerdenErkannt() async throws {
        let ts = try #require(try await Strom.kopf(Speicherleser(try Self.datei("klein.ts"))))
        #expect(ts.format == .transportstrom(paket: 188) && Set(ts.spuren.map(\.format)) == ["h264", "ac3"])
        let m2ts = try #require(try await Strom.kopf(Speicherleser(try Self.datei("bd-clip.m2ts"))))
        #expect(m2ts.format == .transportstrom(paket: 192) && m2ts.spuren.count == 3)
        #expect(m2ts.spuren.first?.video?.breite == 1920 && m2ts.spuren.first?.video?.bildrate == 23.976)
        let ps = try #require(try await Strom.kopf(Speicherleser(try Self.datei("dvd.vob"))))
        #expect(ps.format == .programmstrom && ps.spuren.first?.video?.hoehe == 576 && ps.spuren.count == 3)
    }

    @Test func mp4KopfUndKapitel() async throws {
        for name in ["klein.mp4", "klein.mov"] {
            let b = try Self.datei(name)
            let sauber = try await MP4.kopf(Speicherleser(b))
            #expect(sauber.kapitel == 2, "\(name)")
            #expect(try await MP4.kapitel(Speicherleser(b)).count == 2, "\(name)")
            try await Self.pruefe("MP4 Kopf \(name)", Speicherleser(b)) { l in _ = try await MP4.kopf(l) }
            try await Self.pruefe("MP4 Kapitel \(name)", Speicherleser(b)) { l in _ = try await MP4.kapitel(l) }
        }
    }

    /// ILVU-Kette einer verschachtelten DVD-Zelle (Winkel, Server-Sitzung 28): NAV-Pakete mit DSI.
    @Test func ilvuKette() async throws {
        var sektoren = (0..<12).map { i in [UInt8](repeating: UInt8(i), count: 2048) }
        sektoren[0] = TitelstromTests.nav(vobuEnde: 0, kategorie: 0x6000, ilvuEnde: 1, naechste: 0)
        sektoren[1] = TitelstromTests.nav(vobuEnde: 0, kategorie: 0x5000, ilvuEnde: 0, naechste: 3)
        sektoren[4] = TitelstromTests.nav(vobuEnde: 2, kategorie: 0x7000, ilvuEnde: 2, naechste: 5)
        sektoren[9] = TitelstromTests.nav(vobuEnde: 1, kategorie: 0x7000, ilvuEnde: 1, naechste: 0x7FFF_FFFF)
        try await Self.pruefe("ILVU", Speicherleser(sektoren.flatMap { $0 })) { l in
            let r = try await Titelstrom.ilvus(l, von: 0, bis: min(l.groesse, 11 * 2048) / 2048 * 2048)
            // nie mehr Bytes als die Zelle hat, nie rueckwaerts
            guard r.reduce(0, { $0 + $1.count }) <= 11 * 2048, zip(r, r.dropFirst()).allSatisfy({ $0.upperBound <= $1.lowerBound }) else {
                throw Grenze.zuGross(UInt64(r.count))
            }
        }
    }

    @Test func udfUndISO() async throws {
        let udf = UDF250Testabbild()
        try await Self.pruefe("UDF", udf.abbild, faelle: Self.faelle / 3) { l in
            let fs = try await UDF.oeffnen(l)
            _ = try await AbbildDateien.oeffnen(fs)
        }
        let (iso, _) = ISO9660Tests.abbild()
        try await Self.pruefe("ISO 9660", iso) { l in
            let fs = try await ISO9660.oeffnen(l)
            _ = try await AbbildDateien.oeffnen(fs)
        }
        try await Self.pruefe("Abbild", iso) { l in _ = try await Abbild.oeffnen(l) }
    }
}
