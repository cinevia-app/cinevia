import Foundation
import Testing
@testable import FilmhortKern

/// Laeuft nur, wenn unter ~/Testdaten echte Abbilder (.iso, .img) liegen. Vergleicht den eigenen
/// Leser mit dem UDF-Treiber von macOS (Abbild per hdiutil schreibgeschuetzt eingehaengt).
@Suite("echte Abbilder in ~/Testdaten", .serialized)
struct EchteAbbilderTests {
    static let ordner = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Testdaten").path
    static let abbilder: [String] = {
        let namen = (try? FileManager.default.contentsOfDirectory(atPath: ordner)) ?? []
        return namen.filter { $0.lowercased().hasSuffix(".iso") || $0.lowercased().hasSuffix(".img") }
            .sorted().map { ordner + "/" + $0 }
    }()
    static let bluray = ordner + "/the-loved-ones.img"
    static let dvd = ordner + "/gattaca.img"

    @Test(.enabled(if: !abbilder.isEmpty), arguments: abbilder)
    func liestStrukturStrikt(pfad: String) async throws {
        let fs = try await Abbild.oeffnen(LokaleDatei(pfad: pfad), strikt: true)
        let alle = try await fs.alle()
        #expect(!alle.isEmpty)
        for (p, e) in alle where !e.istVerzeichnis {
            #expect(e.abschnitte.reduce(0) { $0 + $1.laenge } == e.groesse, "\(p)")
            #expect(e.abschnitte.allSatisfy { $0.position.map { $0 + 0 < fs.leser.groesse } ?? true }, "\(p)")
        }
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: bluray)))
    func blurayGegenMacOS() async throws {
        let fs = try await Abbild.oeffnen(LokaleDatei(pfad: Self.bluray), strikt: true)
        let udf = try #require(fs as? UDF)
        #expect(udf.revision == 0x0250)
        #expect(udf.abbildungen.contains { if case .metadaten = $0 { true } else { false } })

        let index = try await fs.eintrag(pfad: "/BDMV/index.bdmv")
        #expect(String(decoding: try await fs.datei(index).lies(0..<4), as: UTF8.self) == "INDX")
        let playlists = try await fs.inhalt(von: fs.eintrag(pfad: "/BDMV/PLAYLIST")).filter { $0.name.hasSuffix(".mpls") }
        #expect(!playlists.isEmpty)
        for m in playlists {
            #expect(String(decoding: try await fs.datei(m).lies(0..<4), as: UTF8.self) == "MPLS", "\(m.name)")
        }
        let streams = try await fs.inhalt(von: fs.eintrag(pfad: "/BDMV/STREAM")).filter { $0.name.hasSuffix(".m2ts") }
        #expect(!streams.isEmpty)
        let groesster = try #require(streams.max { $0.groesse < $1.groesse })
        #expect(groesster.extents > 1, "\(groesster.name) hat nur \(groesster.extents) Extent")

        try await Self.eingehaengt(Self.bluray) { mount in
            // Alle kleinen Dateien vollstaendig vergleichen
            for (p, e) in try await fs.alle() where !e.istVerzeichnis && e.groesse < 16 << 20 {
                let soll = try Data(contentsOf: URL(fileURLWithPath: mount + p))
                #expect(try await fs.datei(e).lies(0..<e.groesse) == Array(soll), "\(p)")
            }
            // Groesster Stream: Stuecke ueber jede moegliche Extent-Grenze, Anfang, Ende, Zufall
            try await Self.vergleicheStuecke(fs.datei(groesster), mount + "/BDMV/STREAM/" + groesster.name)
        }
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: dvd)))
    func dvdUDFundISOBrueckeGegenMacOS() async throws {
        let leser = try LokaleDatei(pfad: Self.dvd)
        let udf = try await UDF.oeffnen(leser, strikt: true)
        let iso = try await ISO9660.oeffnen(leser)
        let u = try await udf.alle().filter { !$0.1.istVerzeichnis }
        let i = try await iso.alle().filter { !$0.1.istVerzeichnis }
        // Beide Sichten zeigen dieselben Dateien an denselben Stellen.
        #expect(u.map { $0.0.uppercased() }.sorted() == i.map { $0.0.uppercased() }.sorted())
        for (p, e) in u {
            let gegen = try #require(i.first { $0.0.uppercased() == p.uppercased() }?.1)
            #expect(gegen.groesse == e.groesse && gegen.abschnitte == e.abschnitte, "\(p)")
        }
        try await Self.eingehaengt(Self.dvd) { mount in
            for (p, e) in u where e.groesse < 16 << 20 {
                let soll = try Data(contentsOf: URL(fileURLWithPath: mount + p))
                #expect(try await udf.datei(e).lies(0..<e.groesse) == Array(soll), "\(p)")
            }
            let vob = try #require(u.max { $0.1.groesse < $1.1.groesse })
            try await Self.vergleicheStuecke(udf.datei(vob.1), mount + vob.0)
        }
    }

    /// Vergleicht 256-KiB-Stuecke an Anfang, Ende, um jedes Vielfache der groessten Extent-Laenge
    /// (0x3FFFF800) und an zufaelligen Stellen.
    static func vergleicheStuecke(_ datei: DateiImAbbild, _ referenz: String) async throws {
        let h = try #require(FileHandle(forReadingAtPath: referenz))
        defer { try? h.close() }
        let g = datei.groesse, n: UInt64 = 256 * 1024
        var starts: [UInt64] = [0, g - min(g, n)]
        var k: UInt64 = 0x3FFF_F800
        while k < g { starts.append(k - min(k, n / 2)); k += 0x3FFF_F800 }
        var zufall = SystemRandomNumberGenerator()
        for _ in 0..<16 { starts.append(UInt64.random(in: 0..<(g - n), using: &zufall)) }
        for s in starts {
            let b = s..<min(g, s + n)
            try h.seek(toOffset: b.lowerBound)
            let soll = try h.read(upToCount: Int(b.count)) ?? Data()
            #expect(try await datei.lies(b) == Array(soll), "Bereich \(b)")
        }
    }

    /// Mountpunkt, falls das Abbild schon eingehaengt ist (dann wird es mitbenutzt, nicht ausgehaengt).
    static func vorhandenerMount(_ abbild: String) throws -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        p.arguments = ["info", "-plist"]
        let aus = Pipe(); p.standardOutput = aus; p.standardError = Pipe()
        try p.run()
        let daten = aus.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let plist = try PropertyListSerialization.propertyList(from: daten, format: nil) as? [String: Any]
        let ziel = URL(fileURLWithPath: abbild).resolvingSymlinksInPath().path
        for bild in plist?["images"] as? [[String: Any]] ?? [] {
            guard let pfad = bild["image-path"] as? String,
                  URL(fileURLWithPath: pfad).resolvingSymlinksInPath().path == ziel else { continue }
            let teile = bild["system-entities"] as? [[String: Any]] ?? []
            if let m = teile.compactMap({ $0["mount-point"] as? String }).first { return m }
        }
        return nil
    }

    static func eingehaengt(_ abbild: String, _ arbeit: (String) async throws -> Void) async throws {
        if let m = try vorhandenerMount(abbild) {
            try await arbeit(m)
            return
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        p.arguments = ["attach", "-readonly", "-nobrowse", "-noverify", "-noautoopen", "-plist",
                       "-mountrandom", FileManager.default.temporaryDirectory.path, abbild]
        let aus = Pipe(); p.standardOutput = aus; p.standardError = Pipe()
        try p.run()
        let daten = aus.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let plist = try PropertyListSerialization.propertyList(from: daten, format: nil) as? [String: Any]
        let teile = plist?["system-entities"] as? [[String: Any]] ?? []
        let mount = try #require(teile.compactMap { $0["mount-point"] as? String }.first)
        let geraet = try #require(teile.compactMap { $0["dev-entry"] as? String }.first)
        defer {
            let d = Process()
            d.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
            d.arguments = ["detach", geraet, "-force"]
            d.standardOutput = Pipe()
            try? d.run(); d.waitUntilExit()
        }
        try await arbeit(mount)
    }
}
