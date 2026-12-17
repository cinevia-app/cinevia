import Foundation
import Testing
@testable import FilmhortKern

/// Abbilder von `hdiutil makehybrid` (nur macOS). hdiutil schreibt UDF 1.02/1.50 ohne
/// Metadata Partition; die 2.50-Strukturen prueft UDF250Tests.
@Suite("hdiutil-Abbilder", .enabled(if: FileManager.default.fileExists(atPath: "/usr/bin/hdiutil")))
struct HdiutilTests {
    static let dateien: [String: [UInt8]] = {
        var d: [String: [UInt8]] = [:]
        d["BDMV/index.bdmv"] = Array("INDX0200".utf8) + [UInt8](repeating: 1, count: 300)
        d["BDMV/PLAYLIST/00800.mpls"] = Array("MPLS0200".utf8) + folge(5000, versatz: 0, faktor: 1)
        for i in 0..<300 { d["BDMV/STREAM/\(String(format: "%05d", i)).m2ts"] = folge(i * 37 % 9000, versatz: i, faktor: 1) }
        d["Film mit Umlauten äöü.mkv"] = folge(3 * 1024 * 1024 + 17, versatz: 0, faktor: 13)
        return d
    }()

    static func folge(_ n: Int, versatz: Int, faktor: Int) -> [UInt8] {
        var r = [UInt8](repeating: 0, count: n)
        for k in 0..<n { r[k] = UInt8(truncatingIfNeeded: k &* faktor &+ versatz) }
        return r
    }

    static func erzeuge(_ optionen: [String]) throws -> String {
        let fm = FileManager.default
        let basis = fm.temporaryDirectory.appendingPathComponent("kern-\(UUID().uuidString)")
        let quelle = basis.appendingPathComponent("quelle")
        for (pfad, inhalt) in dateien {
            let url = quelle.appendingPathComponent(pfad)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(inhalt).write(to: url)
        }
        let ziel = basis.appendingPathComponent("abbild.iso").path
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        p.arguments = ["makehybrid", "-quiet", "-o", ziel] + optionen + ["-default-volume-name", "TESTDISC", quelle.path]
        try p.run(); p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw AbbildFehler.defekt("hdiutil \(p.terminationStatus)") }
        return ziel
    }

    /// Verzeichnis des Abbilds (von `erzeuge`) wieder entfernen.
    static func aufraeumen(_ abbild: String) {
        try? FileManager.default.removeItem(atPath: (abbild as NSString).deletingLastPathComponent)
    }

    func pruefe(_ fs: any Dateisystem) async throws {
        let alle = try await fs.alle()
        let dateienImAbbild = alle.filter { !$0.1.istVerzeichnis }
        #expect(dateienImAbbild.count == Self.dateien.count)
        for (pfad, e) in dateienImAbbild {
            let erwartet = Self.dateien[String(pfad.dropFirst())]
            #expect(erwartet != nil, "unerwartet: \(pfad)")
            let ist = try await fs.datei(e).lies(0..<e.groesse)
            #expect(ist == erwartet, "Inhalt \(pfad)")
        }
    }

    @Test(arguments: ["1.02", "1.50"])
    func udf(version: String) async throws {
        let pfad = try Self.erzeuge(["-udf", "-udf-version", version])
        defer { Self.aufraeumen(pfad) }
        let fs = try await UDF.oeffnen(LokaleDatei(pfad: pfad), strikt: true)
        #expect(fs.bezeichnung == "TESTDISC")
        try await pruefe(fs)
    }

    @Test func isoJoliet() async throws {
        let pfad = try Self.erzeuge(["-iso", "-joliet"])
        defer { Self.aufraeumen(pfad) }
        let fs = try await Abbild.oeffnen(LokaleDatei(pfad: pfad))
        #expect(fs.art == .iso9660)
        #expect((fs as? ISO9660)?.joliet == true)
        try await pruefe(fs)
    }

    @Test func bruecke() async throws {
        // UDF + ISO im selben Abbild (wie bei DVDs): UDF wird bevorzugt, ISO bleibt lesbar.
        let pfad = try Self.erzeuge(["-udf", "-iso", "-joliet"])
        defer { Self.aufraeumen(pfad) }
        let leser = try LokaleDatei(pfad: pfad)
        #expect(try await Abbild.oeffnen(leser).art == .udf)
        try await pruefe(try await ISO9660.oeffnen(leser))
    }
}
