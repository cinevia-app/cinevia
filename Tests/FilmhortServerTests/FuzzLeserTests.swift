import FilmhortKern
import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_server

/// Mutations-Tests der Bilduntertitel-Leser im Server (Server-Sitzung 28, Auftrag 22 Punkt 2): SPU/VobSub,
/// PGS, Inflate, PNG, PS- und TS-Zerleger, die Ablage auf der Platte und Untertitel aus Matroska mit
/// ContentEncoding und Cues. Wie `FuzzTests` im Kern: fester Keim, `FILMHORT_FUZZ=1` laeuft lang (20000
/// Faelle je Leser), `FILMHORT_FUZZ_KEIM=<zahl>` waehlt einen anderen Keim, `FILMHORT_FUZZ_FALL=<n>` stellt
/// einen Fall nach. Erwartet: kein Absturz, hoechstens 5 s je Fall (Debug-Build neben anderen Tests; ein
/// groesstes erlaubtes Bild braucht dort gut eine Sekunde), und was der Leser erzeugt (Pixel,
/// entpackte Bytes, gepufferte Bytes) bleibt unter der Grenze, die der Leser verspricht.
@Suite("Mutations-Tests der Bilduntertitel-Leser", .serialized, .timeLimit(.minutes(30)))
struct FuzzLeserTests {
    static let lang = ProcessInfo.processInfo.environment["FILMHORT_FUZZ"] == "1"
    static let faelle = lang ? 20000 : 300
    static let keim = ProcessInfo.processInfo.environment["FILMHORT_FUZZ_KEIM"].flatMap(UInt64.init) ?? 0x5EED_F11E
    static let nurFall = ProcessInfo.processInfo.environment["FILMHORT_FUZZ_FALL"].flatMap(Int.init)

    /// SplitMix64 wie im Kern.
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

    /// Eine Mutation wie im Kern: Bytes, absurde Laengen (0xFF), Nullen, Grenzwerte, abgeschnitten, gemischt.
    static func mutiert(_ z: inout Zufall, _ b: [UInt8]) -> [UInt8] {
        guard !b.isEmpty else { return b }
        var m = b
        func stelle() -> Int { Int.random(in: 0..<b.count, using: &z) }
        switch Int.random(in: 0..<6, using: &z) {
        case 0: for _ in 0..<Int.random(in: 1...8, using: &z) { m[stelle()] = UInt8.random(in: 0...255, using: &z) }
        case 1: let p = stelle(); for i in 0..<Int.random(in: 1...8, using: &z) where p + i < m.count { m[p + i] = 0xFF }
        case 2: let p = stelle(); for i in 0..<Int.random(in: 1...8, using: &z) where p + i < m.count { m[p + i] = 0 }
        case 3: m[stelle()] = [0x7F, 0x80, 0x01, 0xFE].randomElement(using: &z)!
        case 4: m = Array(m.prefix(stelle()))
        default:
            for _ in 0..<Int.random(in: 2...32, using: &z) { m[stelle()] = UInt8.random(in: 0...255, using: &z) }
            if Bool.random(using: &z) { m = Array(m.prefix(stelle())) }
        }
        return m
    }

    /// Laeuft die Mutationen durch. `lesen` gibt zurueck, wie viel der Leser erzeugt hat; mehr als `grenze`
    /// oder mehr als 5 s sind Fundstellen, Fehler (throws) sind erlaubt.
    static func pruefe(_ name: String, _ basis: [UInt8], faelle: Int = faelle, grenze: Int, sekunden: Double = 5,
                       _ lesen: ([UInt8]) async throws -> Int) async throws {
        let sauber = try await lesen(basis)
        #expect(sauber > 0, "\(name): sauberer Lauf erzeugt nichts")
        var z = Zufall(s: keim ^ UInt64(truncatingIfNeeded: name.utf8.reduce(0) { $0 &* 31 &+ Int($1) }))
        var funde: [String] = []
        var arten: [String: Int] = [:]
        for fall in 0..<faelle {
            let m = mutiert(&z, basis)
            if let n = nurFall {
                guard fall == n else { continue }
                print("Fall \(n) \(name): \(m.count) Bytes, \(m.map { String(format: "%02X", $0) }.joined())")
            }
            let start = Date()
            do {
                let n = try await lesen(m)
                if n > grenze { funde.append("\(name) Fall \(fall): \(n) erzeugt (Grenze \(grenze))") }
                arten["ok", default: 0] += 1
            } catch {
                arten[String(describing: type(of: error)), default: 0] += 1
            }
            let dauer = Date().timeIntervalSince(start)
            if dauer > sekunden { funde.append("\(name) Fall \(fall): \(String(format: "%.1f", dauer)) s") }
        }
        print("Fuzz \(name): \(faelle) Faelle, Keim \(keim), \(arten.sorted { $0.key < $1.key })")
        #expect(funde.isEmpty, "\(funde.count) Fundstellen:\n\(funde.prefix(20).joined(separator: "\n"))")
    }

    // MARK: Ausgangsdaten

    static let palette: [[UInt8]] = [[0, 16, 128, 128, 0], [1, 235, 128, 128, 255], [2, 81, 240, 90, 200]]
    static let o0: [UInt8] = [0x01, 0x01, 0x00, 0x02, 0x00, 0x00, 0x00, 0x84, 0x01, 0x00, 0x00]
    static let o1: [UInt8] = [0x00, 0x83, 0x02, 0x00, 0x00, 0x00, 0x83, 0x02, 0x00, 0x00, 0x00, 0x83, 0x02, 0x00, 0x00]

    /// Drei Display Sets: zwei Objekte (eins mit Ausschnitt), leeren, Objekt 0 noch einmal ohne PDS/ODS.
    static let pgsSaetze: [[UInt8]] = {
        let satz = BilduntertitelTests.pgsSatz(objekte: [(0, 100, 900, false, nil), (1, 110, 905, true, [1, 1, 2, 1])],
                                               ods: [(0, 4, 2, o0), (1, 3, 3, o1)], palette: palette)
        let leeren: [UInt8] = [0x16, 0, 11, 0x07, 0x80, 0x04, 0x38, 0x10, 0x00, 0x02, 0x00, 0x00, 0x00, 0x00, 0x80, 0, 0]
        var wieder = BilduntertitelTests.pgsSatz(objekte: [(0, 300, 950, false, nil)], ods: [], palette: [])
        wieder[10] = 0x00
        wieder.removeSubrange(wieder.firstIndex(of: 0x14)!..<wieder.firstIndex(of: 0x14)! + 5)
        return [satz, leeren, wieder]
    }()

    /// Eintraege einer Spur aus einem mutierten Block: an den alten Grenzen geteilt.
    static func geteilt(_ b: [UInt8], _ laengen: [Int]) -> [[UInt8]] {
        var r: [[UInt8]] = []
        var i = 0
        for l in laengen {
            let e = min(b.count, i + l)
            r.append(i < e ? Array(b[i..<e]) : [])
            i = e
        }
        return r
    }

    /// Zeitplan und alle PNGs einer Spur; gibt die groesste Bildflaeche zurueck (mindestens 1 fuer den Zeitplan).
    static func alleBilder(_ s: Untertitel.Spur) -> Int {
        let plan = Bilduntertitel.zeitplan(s, spur: 1, basis: "/b")
        var groesste = 1
        for e in plan.eintraege {
            groesste = max(groesste, e.breite * e.hoehe)
            if let png = Bilduntertitel.png(s, nummer: e.nummer) { #expect(png.count > 8) }
        }
        return groesste
    }

    /// Programmstrom wie auf einer DVD: NAV, Video, zwei SPUs (eine ueber mehrere Packs).
    static let programmstrom: [UInt8] = {
        let spu = Array(UntertitelTests.spu(1).dropLast())
        var gross = (0..<5000).map { UInt8(truncatingIfNeeded: $0 * 7) }
        gross[0] = UInt8(5000 >> 8); gross[1] = UInt8(5000 & 0xFF)
        let sub = { (start: Int64, d: [UInt8]) in
            (try? Untertitel.vobsub(.init(codecID: "S_VOBSUB", codecPrivate: nil, sprache: nil, eintraege: [.init(start: start, ende: start, daten: d)])).sub) ?? []
        }
        let pci: [UInt8] = [0x00] + [UInt8](repeating: 0, count: 12) + [0, 0, 0x8C, 0xA0] + [UInt8](repeating: 0, count: 40)
        let nav = Untertitel.packKopf(scr: 0) + [0, 0, 1, 0xBF, 0, UInt8(pci.count)] + pci
        return nav + Untertitel.packKopf(scr: 0) + StromuntertitelTests.pes(0xE0, pts: 45_000, [0, 0, 1, 0xB3])
            + sub(2_000_000_000, spu) + Untertitel.packKopf(scr: 0) + StromuntertitelTests.pes(0xE0, pts: 90_000, [0, 0, 1, 0xB3])
            + sub(3_000_000_000, BilduntertitelTests.spu) + sub(5_000_000_000, gross)
    }()

    /// M2TS mit Video und den drei Display Sets in je einem PES.
    static let transportstrom: [UInt8] = {
        var b = StromuntertitelTests.ts(0x1011, StromuntertitelTests.pes(0xE0, pts: 900_000, [0, 0, 1, 9]))
        for (i, s) in pgsSaetze.enumerated() {
            b += StromuntertitelTests.ts(0x1200, StromuntertitelTests.pes(0xBD, pts: 990_000 + Int64(i) * 90_000, s))
        }
        return b
    }()

    static func zerlegt(_ art: Stromuntertitel.Art, _ spuren: Set<Int>, _ b: [UInt8], stueck: Int) -> (funde: [Stromuntertitel.Fund], gepuffert: Int, zeiten: Int) {
        let abschnitte = [Stromuntertitel.Abschnitt(von: 0, bis: UInt64(b.count / 2), startNs: 0),
                          Stromuntertitel.Abschnitt(von: UInt64(b.count / 2), bis: UInt64(b.count), startNs: 60_000_000_000)]
        var z = Stromuntertitel.Zerleger(art: art, spuren: spuren, abschnitte: abschnitte)
        var r: [Stromuntertitel.Fund] = []
        var i = 0, gepuffert = 0
        while i < b.count {
            let n = min(stueck, b.count - i)
            r += z.futter(Array(b[i..<(i + n)]), ab: UInt64(i))
            gepuffert = max(gepuffert, z.gepuffert)
            i += n
        }
        r += z.ende()
        let zeiten = r.compactMap { Stromuntertitel.zeit($0, abschnitte, anker: z.anker, ersatz: 0) }.count
        return (r, gepuffert, zeiten)
    }

    // MARK: Leser

    @Test func inflate() async throws {
        let text = Array(String(repeating: "Untertitel aus dem Strom, Bild fuer Bild. ", count: 40).utf8)
        try await Self.pruefe("Inflate fest", PNG.zlib(text + BilduntertitelTests.spu), grenze: 1 << 16) { b in
            try Inflate.zlib(b, grenze: 1 << 16).count + 1
        }
        #if canImport(Darwin)
        // Dynamische Huffman-Codes (Compression-Framework, roher Deflate-Strom ohne zlib-Kopf)
        let dynamisch = [UInt8](try (Data(text + (0..<2000).map { UInt8(truncatingIfNeeded: $0 * $0 >> 3) }) as NSData).compressed(using: .zlib) as Data)
        #expect(try Inflate.zlib(dynamisch).count == text.count + 2000)
        try await Self.pruefe("Inflate dynamisch", dynamisch, grenze: 1 << 16) { b in try Inflate.zlib(b, grenze: 1 << 16).count + 1 }
        #endif
    }

    @Test func spuUndVobSub() async throws {
        let k = Bilduntertitel.kopf(BilduntertitelTests.idx)
        try await Self.pruefe("SPU", BilduntertitelTests.spu, grenze: Bilduntertitel.hoechstensFlaecheSPU) { b in
            let e = Untertitel.Eintrag(start: 0, ende: 1_000_000_000, daten: b)
            guard let a = Bilduntertitel.anzeige(e, nummer: 0, kopf: k) else { return 1 }
            #expect(Bilduntertitel.png(a, e).count > 8)
            return a.breite * a.hoehe
        }
        let laengen = [BilduntertitelTests.spu.count, UntertitelTests.spu(1).count, BilduntertitelTests.idx.count]
        try await Self.pruefe("VobSub-Spur", BilduntertitelTests.spu + UntertitelTests.spu(1) + BilduntertitelTests.idx,
                              grenze: Bilduntertitel.hoechstensFlaecheSPU) { b in
            let t = Self.geteilt(b, laengen)
            return Self.alleBilder(.init(codecID: "S_VOBSUB", codecPrivate: t[2], sprache: nil, eintraege: [
                .init(start: 0, ende: 4_000_000_000, daten: t[0]), .init(start: 5_000_000_000, ende: 0, daten: t[1])]))
        }
    }

    @Test func pgs() async throws {
        let laengen = Self.pgsSaetze.map(\.count)
        try await Self.pruefe("PGS", Self.pgsSaetze.flatMap { $0 }, grenze: Bilduntertitel.hoechstensFlaeche) { b in
            let t = Self.geteilt(b, laengen)
            return Self.alleBilder(.init(codecID: "S_HDMV/PGS", codecPrivate: nil, sprache: nil, eintraege: t.enumerated().map {
                .init(start: Int64($0.offset) * 2_000_000_000, ende: Int64($0.offset) * 2_000_000_000 + 1, daten: $0.element)
            }))
        }
    }

    @Test func zerlegerProgrammUndTransportstrom() async throws {
        let ps = Self.zerlegt(.ps, [0x20], Self.programmstrom, stueck: 1000)
        #expect(ps.funde.count == 3 && ps.zeiten == 3)
        try await Self.pruefe("PS-Zerleger", Self.programmstrom, grenze: Self.programmstrom.count + (1 << 16)) { b in
            let r = Self.zerlegt(.ps, [0x20], b, stueck: 1 + b.count % 997)
            let k = Bilduntertitel.kopf(nil)
            for (n, f) in r.funde.enumerated() {
                let e = Untertitel.Eintrag(start: 0, ende: 1, daten: f.daten)
                if let a = Bilduntertitel.anzeige(e, nummer: n, kopf: k) { _ = Bilduntertitel.png(a, e) }
            }
            return 1 + r.funde.reduce(0) { $0 + $1.daten.count } + r.gepuffert
        }
        let ts = Self.zerlegt(.ts(paket: 192, start: 0), [0x1200], Self.transportstrom, stueck: 1000)
        #expect(ts.funde.map(\.daten) == Self.pgsSaetze && ts.zeiten == 3)
        try await Self.pruefe("TS-Zerleger", Self.transportstrom, grenze: Self.transportstrom.count + (1 << 16)) { b in
            let r = Self.zerlegt(.ts(paket: 192, start: 0), [0x1200], b, stueck: 1 + b.count % 1013)
            _ = Self.alleBilder(.init(codecID: "S_HDMV/PGS", codecPrivate: nil, sprache: nil,
                                      eintraege: r.funde.map { .init(start: $0.pts, ende: $0.pts + 1, daten: $0.daten) }))
            return 1 + r.funde.reduce(0) { $0 + $1.daten.count } + r.gepuffert
        }
    }

    /// Ablage: ein echter Durchlauf schreibt Index und Daten; der mutierte Index darf nie mehr Bytes liefern,
    /// als die Datei hat, und nie abstuerzen (ueberlaufende Lage).
    @Test func ablageIndex() async throws {
        try await mitTempVerzeichnis { v in
            let a = Stromuntertitel.Auftrag(leser: Speicherleser(Self.programmstrom), art: .ps,
                                            abschnitte: [.init(von: 0, bis: UInt64(Self.programmstrom.count), startNs: 0)],
                                            spuren: [.init(kennung: 0x20, codecID: "S_VOBSUB", codecPrivate: nil, sprache: "ger")])
            try await Stromuntertitel.ausziehen(a, nach: v, stueck: 4096)
            let index = [UInt8](try Data(contentsOf: URL(fileURLWithPath: v + "/32.index")))
            let daten = try Data(contentsOf: URL(fileURLWithPath: v + "/32.daten")).count
            #expect(Stromuntertitel.laden(v, kennung: 0x20)?.eintraege.count == 3)
            try await Self.pruefe("Ablage-Index", index, faelle: max(50, Self.faelle / 4), grenze: daten + 1) { b in
                try Data(b).write(to: URL(fileURLWithPath: v + "/32.index"))
                guard let s = Stromuntertitel.laden(v, kennung: 0x20) else { return 1 }
                return 1 + s.eintraege.reduce(0) { $0 + $1.daten.count }
            }
        }
    }

    /// Untertitel aus Matroska: VobSub mit zlib (mkvmerge) bzw. abgestreiftem Kopf, Cues mit
    /// CueRelativePosition, CRC-32 vor dem Timestamp (ffmpeg).
    @Test func matroskaMitKompressionUndCues() async throws {
        for (name, algo) in [("zlib", 0), ("Kopf", 3)] {
            let mkv = Self.untertitelMKV(algo: UInt64(algo))
            let sauber = try await Untertitel.lies(Speicherleser(mkv), spur: 3)
            #expect(sauber.eintraege.map(\.daten) == [BilduntertitelTests.spu, algo == 3 ? BilduntertitelTests.spu : UntertitelTests.spu(1)], "\(name)")
            // Fundeingabe des langen Laufs: TimestampScale 2^64-1 (Int64(...) stuerzte ab)
            var scale = mkv
            let i = try #require((0..<(mkv.count - 3)).first { mkv[$0..<($0 + 3)].elementsEqual([0x2A, 0xD7, 0xB1]) })
            for k in (i + 5)..<(i + 13) { scale[k] = 0xFF }
            #expect(try await Matroska.kopf(Speicherleser(scale)).timestampScale == 1_000_000_000_000)
            #expect(try await Untertitel.lies(Speicherleser(scale), spur: 3).eintraege.count == 2)
            try await Self.pruefe("Matroska-Untertitel \(name)", mkv, grenze: Untertitel.hoechstensSpur) { b in
                let s = try await Untertitel.lies(Speicherleser(b), spur: 3)
                return 1 + s.eintraege.reduce(0) { $0 + $1.daten.count } + Self.alleBilder(s)
            }
        }
    }

    static func untertitelMKV(algo: UInt64) -> [UInt8] {
        func el(_ id: [UInt8], _ inhalt: [UInt8]) -> [UInt8] { id + [0x40 | UInt8(inhalt.count >> 8), UInt8(inhalt.count & 0xFF)] + inhalt }
        func u(_ id: [UInt8], _ v: UInt64) -> [UInt8] { el(id, (0..<8).map { UInt8(v >> (56 - 8 * UInt64($0)) & 0xFF) }) }
        let ebml = el([0x1A, 0x45, 0xDF, 0xA3], el([0x42, 0x82], Array("matroska".utf8)))
        let info = el([0x15, 0x49, 0xA9, 0x66], u([0x2A, 0xD7, 0xB1], 1_000_000))
        let kopf: [UInt8] = Array(BilduntertitelTests.spu.prefix(2))
        let einstellung = algo == 3 ? el([0x42, 0x55], kopf) : []
        let kodierung = el([0x6D, 0x80], el([0x62, 0x40], u([0x50, 0x32], 1) + u([0x50, 0x33], 0)
            + el([0x50, 0x34], u([0x42, 0x54], algo) + einstellung)))
        let video = el([0xAE], u([0xD7], 1) + u([0x83], 1) + el([0x86], Array("V_MPEG2".utf8)))
        let text = el([0xAE], u([0xD7], 3) + u([0x83], 0x11) + el([0x86], Array("S_VOBSUB".utf8))
            + el([0x63, 0xA2], BilduntertitelTests.idx) + kodierung)
        let tracks = el([0x16, 0x54, 0xAE, 0x6B], video + text)
        func packen(_ d: [UInt8]) -> [UInt8] {
            algo == 3 ? (d.prefix(2).elementsEqual(kopf) ? Array(d.dropFirst(2)) : d) : PNG.zlib(d)
        }
        // Kopfabstreifen: jeder Block beginnt mit denselben Bytes (der Groesse), also zweimal dieselbe SPU
        let zweite = algo == 3 ? BilduntertitelTests.spu : UntertitelTests.spu(1)
        func block(_ spur: UInt8, _ zeit: UInt16, _ d: [UInt8]) -> [UInt8] {
            el([0xA3], [0x80 | spur, UInt8(zeit >> 8), UInt8(zeit & 0xFF), 0x80] + d)
        }
        let vorText = el([0xBF], [1, 2, 3, 4]) + u([0xE7], 0) + block(1, 0, [UInt8](repeating: 0xAB, count: 100))
        let b1 = block(3, 10, packen(BilduntertitelTests.spu)), zwischen = block(1, 40, [UInt8](repeating: 0xAB, count: 80))
        let b2 = block(3, 900, packen(zweite))
        let cluster = el([0x1F, 0x43, 0xB6, 0x75], vorText + b1 + zwischen + b2)
        func seekHead(_ an: UInt64) -> [UInt8] {
            el([0x11, 0x4D, 0x9B, 0x74], el([0x4D, 0xBB], el([0x53, 0xAB], [0x1C, 0x53, 0xBB, 0x6B]) + u([0x53, 0xAC], an)))
        }
        let clusterAn = UInt64(seekHead(0).count + info.count + tracks.count)
        func cue(_ zeit: UInt64, _ rel: Int) -> [UInt8] {
            el([0xBB], u([0xB3], zeit) + el([0xB7], u([0xF7], 3) + u([0xF1], clusterAn) + u([0xF0], UInt64(rel))))
        }
        let cues = el([0x1C, 0x53, 0xBB, 0x6B], cue(10, vorText.count) + cue(900, vorText.count + b1.count + zwischen.count))
        let inhalt = seekHead(clusterAn + UInt64(cluster.count)) + info + tracks + cluster + cues
        return ebml + [0x18, 0x53, 0x80, 0x67, 0x01, 0, 0, 0, 0, 0, UInt8(inhalt.count >> 8), UInt8(inhalt.count & 0xFF)] + inhalt
    }

    // MARK: Fundeingaben der Sicherheitsdurchsicht (Server-Sitzung 28)

    /// PGS-Objekt 65535x65535 mit einem Ausschnitt von 1x1: vorher hielt `pixel` dafuer 4 GB.
    @Test func pgsRiesenobjektWirdVerworfen() throws {
        let satz = BilduntertitelTests.pgsSatz(objekte: [(0, 10, 10, false, [0, 0, 1, 1])], ods: [(0, 65535, 65535, [0x01, 0x00, 0x00])],
                                               palette: Self.palette)
        let s = Untertitel.Spur(codecID: "S_HDMV/PGS", codecPrivate: nil, sprache: nil, eintraege: [.init(start: 0, ende: 1, daten: satz)])
        #expect(PGS.anzeigen(s).anzeigen.isEmpty && Bilduntertitel.png(s, nummer: 0) == nil)
        #expect(Bilduntertitel.passt(3840, 2160) && !Bilduntertitel.passt(4097, 1) && !Bilduntertitel.passt(4096, 4096))
    }

    /// Fortsetzungen (ODS ohne "erstes Stueck") gelten nur im selben Display Set; vorher wuchs ein Objekt
    /// ueber viele Bloecke, und jede Anzeige davor hielt eine eigene Kopie.
    @Test func pgsFortsetzungNurImSelbenSatz() throws {
        let erster = Self.pgsSaetze[0]
        var fortsetzung = BilduntertitelTests.pgsSatz(objekte: [(0, 300, 950, false, nil)], ods: [], palette: [])
        fortsetzung[10] = 0x00
        let ods: [UInt8] = [0x15, 0, 4 + 50, 0, 0, 0, 0x40] + [UInt8](repeating: 0x01, count: 50)
        fortsetzung.insert(contentsOf: ods, at: fortsetzung.count - 3)
        let s = Untertitel.Spur(codecID: "S_HDMV/PGS", codecPrivate: nil, sprache: nil, eintraege: (0..<200).map {
            .init(start: Int64($0) * 1_000_000_000, ende: 0, daten: $0 == 0 ? erster : fortsetzung)
        })
        let a = PGS.anzeigen(s).anzeigen
        #expect(a.count == 200 && a.allSatisfy { $0.teile.first?.objekt.daten == Self.o0 })
        // Zeitplan haelt keine Paletten und Objekte
        #expect(PGS.anzeigen(s, bild: -1).anzeigen.allSatisfy { $0.palette.isEmpty && $0.teile.isEmpty })
    }

    /// SPU mit 40 verketteten Befehlsfolgen: gelesen werden 16 (vorher alle, bis zu 16000 je Paket, jede
    /// bis zum Paketende). Die Lage steht erst in der letzten Folge, das Paket zeigt also nichts.
    @Test func spuMitVielenFolgen() throws {
        let pixel: [UInt8] = [0x44, 0x40, 0x44, 0x40]
        var folgen: [UInt8] = []
        let start = 4 + pixel.count
        for i in 0..<40 {
            let an = start + folgen.count, naechste = i == 39 ? an : an + 5
            folgen += [0, 0, UInt8(naechste >> 8), UInt8(naechste & 0xFF)] + (i == 39 ? [] : [0xFF])
        }
        // letzte Folge: Farben, Deckkraft, Lage, Bild, Start
        folgen += [0x03, 0x01, 0x23, 0x04, 0xFF, 0xF0, 0x05, 0, 0, 1, 0, 0, 1, 0x06, 0, 4, 0, 6, 0x01, 0xFF]
        let gesamt = start + folgen.count
        let spu = [UInt8(gesamt >> 8), UInt8(gesamt & 0xFF), UInt8(start >> 8), UInt8(start & 0xFF)] + pixel + folgen
        let e = Untertitel.Eintrag(start: 0, ende: 1, daten: spu)
        #expect(Bilduntertitel.anzeige(e, nummer: 0, kopf: .init()) == nil)
        // mit 16 Folgen (15 leere davor) zeigt dasselbe Muster ein Bild
        var kurz: [UInt8] = []
        for i in 0..<16 {
            let an = start + kurz.count, naechste = i == 15 ? an : an + 5
            kurz += [0, 0, UInt8(naechste >> 8), UInt8(naechste & 0xFF)] + (i == 15 ? [] : [0xFF])
        }
        kurz += [0x03, 0x01, 0x23, 0x04, 0xFF, 0xF0, 0x05, 0, 0, 1, 0, 0, 1, 0x06, 0, 4, 0, 6, 0x01, 0xFF]
        let g2 = start + kurz.count
        let gut = [UInt8(g2 >> 8), UInt8(g2 & 0xFF), UInt8(start >> 8), UInt8(start & 0xFF)] + pixel + kurz
        #expect(Bilduntertitel.anzeige(.init(start: 0, ende: 1, daten: gut), nummer: 0, kopf: .init())?.breite == 2)
    }

    /// Programmstrom: eine SPU mit Groesse unter 4 wurde nie fertig und sammelte jedes folgende Paket
    /// des Unterstroms bis zum Ende des Titels.
    @Test func zerlegerKleineSPUSammeltNicht() {
        var b = Untertitel.packKopf(scr: 0) + StromuntertitelTests.pes(0xBD, pts: 9000, [0x20, 0x00, 0x02, 0xAA])
        for _ in 0..<500 { b += Untertitel.packKopf(scr: 0) + StromuntertitelTests.pes(0xBD, pts: nil, [0x20] + [UInt8](repeating: 0x55, count: 2000)) }
        let r = Self.zerlegt(.ps, [0x20], b, stueck: 1 << 16)
        #expect(r.funde.isEmpty && r.gepuffert < 1 << 17)
    }

    /// Transportstrom: ein PES ohne Laengenangabe wuchs ueber alle folgenden Pakete der PID; ein Display Set
    /// ohne END ueber alle folgenden PES. Beides hat jetzt eine Grenze (1 MB bzw. 8 MB).
    @Test func zerlegerPESUndDisplaySetBegrenzt() {
        let pid = 0x1200
        var ohneLaenge = StromuntertitelTests.pes(0xBD, pts: 9000, [0x16, 0, 0])
        ohneLaenge[4] = 0; ohneLaenge[5] = 0
        var b = StromuntertitelTests.ts(pid, ohneLaenge)
        let weiter: [UInt8] = [0, 0, 0, 0, 0x47, UInt8(pid >> 8), UInt8(pid & 0xFF), 0x10] + [UInt8](repeating: 0x15, count: 184)
        for _ in 0..<8000 { b += weiter }
        let r = Self.zerlegt(.ts(paket: 192, start: 0), [pid], b, stueck: 1 << 20)
        #expect(r.gepuffert <= Stromuntertitel.hoechstensPES + (2 << 20))
        // PCS, dann 600 PES mit je einem ODS-Segment von 16 KB, nie END
        let seg: [UInt8] = [0x15, 0x40, 0x00] + [UInt8](repeating: 0x01, count: 0x4000)
        var c = StromuntertitelTests.ts(pid, StromuntertitelTests.pes(0xBD, pts: 9000, [0x16, 0, 11] + [UInt8](repeating: 0, count: 11)))
        for _ in 0..<600 { c += StromuntertitelTests.ts(pid, StromuntertitelTests.pes(0xBD, pts: nil, seg)) }
        let s = Self.zerlegt(.ts(paket: 192, start: 0), [pid], c, stueck: 1 << 20)
        #expect(s.funde.isEmpty && s.gepuffert <= Stromuntertitel.hoechstensSatz + (2 << 20))
    }

    /// Ablage: ein Durchlauf schreibt hoechstens `hoechstens` Bytes (vorher bis die Platte voll war), und ein
    /// Index mit ueberlaufender Lage (ab + n > 2^64) fuehrte zum Absturz.
    @Test func ablageGrenzeUndUeberlauf() async throws {
        try await mitTempVerzeichnis { v in
            let a = Stromuntertitel.Auftrag(leser: Speicherleser(Self.programmstrom), art: .ps,
                                            abschnitte: [.init(von: 0, bis: UInt64(Self.programmstrom.count), startNs: 0)],
                                            spuren: [.init(kennung: 0x20, codecID: "S_VOBSUB", codecPrivate: nil, sprache: nil)])
            await #expect(throws: Stromuntertitel.Fehler.fehlgeschlagen("Bilduntertitel groesser als 0 MB")) {
                try await Stromuntertitel.ausziehen(a, nach: v, hoechstens: 100)
            }
            try await Stromuntertitel.ausziehen(a, nach: v)
            var index = [UInt8](try Data(contentsOf: URL(fileURLWithPath: v + "/32.index")))
            // erster Eintrag: hinter Kopf und drei Texten; Lage (8 Bytes) nach Start und Ende
            var i = 4
            for _ in 0..<3 { let n = Int(index[i]) << 24 | Int(index[i + 1]) << 16 | Int(index[i + 2]) << 8 | Int(index[i + 3]); i += 4 + n }
            i += 4 + 16
            for k in 0..<8 { index[i + k] = 0xFF }
            try Data(index).write(to: URL(fileURLWithPath: v + "/32.index"))
            #expect(Stromuntertitel.laden(v, kennung: 0x20) == nil)
        }
    }

    /// Deflate mit Ring: Wiederholungen ueber das Fenster hinaus und lange Bilder bleiben richtig.
    @Test func deflateRingUndInflateGrenze() throws {
        var z = Zufall(s: 7)
        let block = (0..<40_000).map { _ in UInt8.random(in: 0...3, using: &z) }
        let d = block + [UInt8](repeating: 0, count: 100_000) + block + Array(block.prefix(20_000))
        #expect(try Inflate.zlib(PNG.zlib(d), grenze: d.count) == d)
        #expect(throws: Inflate.Fehler.zuGross) { try Inflate.zlib(PNG.zlib(d), grenze: 1000) }
        // zlib-Bombe in einem MKV-Block: entpackt hoechstens 1 MB, sonst leer
        #expect(try Untertitel.entpackt(PNG.zlib([UInt8](repeating: 0, count: 2 << 20)), .zlib) == [])
    }

    /// WebVTT: das Maskieren lief quadratisch (je Zeichen der ganze Rest klein geschrieben). Gemessen wird die
    /// Rechenzeit des Threads, nicht die Uhr: CI 31783 (Server-Sitzung 67) brauchte unter fremder Last 7,7 s Uhrzeit.
    @Test(.timeLimit(.minutes(1))) func webvttLinear() {
        let text = [UInt8](repeating: UInt8(ascii: "<"), count: 400_000)
        let start = FuzzAnfragenTests.threadZeit()
        let s = Untertitel.Spur(codecID: "S_TEXT/UTF8", codecPrivate: nil, sprache: nil, eintraege: [.init(start: 0, ende: 1_000_000_000, daten: text)])
        #expect(Untertitel.webvtt(s).utf8.count > 1_600_000)
        #expect(FuzzAnfragenTests.threadZeit() - start < 5)
    }
}
