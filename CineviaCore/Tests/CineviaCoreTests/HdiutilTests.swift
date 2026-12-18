import Foundation
import Testing
@testable import CineviaCore

/// Images from `hdiutil makehybrid` (macOS only). hdiutil writes UDF 1.02/1.50 without a
/// metadata partition; UDF250Tests checks the 2.50 structures.
@Suite("hdiutil images", .enabled(if: FileManager.default.fileExists(atPath: "/usr/bin/hdiutil")))
struct HdiutilTests {
    static let files: [String: [UInt8]] = {
        var d: [String: [UInt8]] = [:]
        d["BDMV/index.bdmv"] = Array("INDX0200".utf8) + [UInt8](repeating: 1, count: 300)
        d["BDMV/PLAYLIST/00800.mpls"] = Array("MPLS0200".utf8) + episode(5000, offset: 0, factor: 1)
        for i in 0..<300 { d["BDMV/STREAM/\(String(format: "%05d", i)).m2ts"] = episode(i * 37 % 9000, offset: i, factor: 1) }
        d["Movie with umlauts äöü.mkv"] = episode(3 * 1024 * 1024 + 17, offset: 0, factor: 13) // language-check: german-data
        return d
    }()

    static func episode(_ n: Int, offset: Int, factor: Int) -> [UInt8] {
        var r = [UInt8](repeating: 0, count: n)
        for k in 0..<n { r[k] = UInt8(truncatingIfNeeded: k &* factor &+ offset) }
        return r
    }

    static func generate(_ options: [String]) throws -> String {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("core-\(UUID().uuidString)")
        let source = base.appendingPathComponent("source")
        for (path, content) in files {
            let url = source.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(content).write(to: url)
        }
        let target = base.appendingPathComponent("image.iso").path
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        p.arguments = ["makehybrid", "-quiet", "-o", target] + options + ["-default-volume-name", "TESTDISC", source.path]
        try p.run(); p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw DiscImageError.broken("hdiutil \(p.terminationStatus)") }
        return target
    }

    /// Removes the image's directory (from `generate`) again.
    static func cleanup(_ discImage: String) {
        try? FileManager.default.removeItem(atPath: (discImage as NSString).deletingLastPathComponent)
    }

    func check(_ fs: any Filesystem) async throws {
        let all = try await fs.all()
        let filesInDiscImage = all.filter { !$0.1.isDirectory }
        #expect(filesInDiscImage.count == Self.files.count)
        for (path, e) in filesInDiscImage {
            let expected = Self.files[String(path.dropFirst())]
            #expect(expected != nil, "unexpected: \(path)")
            let actual = try await fs.file(e).readInto(0..<e.size)
            #expect(actual == expected, "content \(path)")
        }
    }

    @Test(arguments: ["1.02", "1.50"])
    func udf(version: String) async throws {
        let path = try Self.generate(["-udf", "-udf-version", version])
        defer { Self.cleanup(path) }
        let fs = try await UDF.openFile(LocalFile(path: path), strict: true)
        #expect(fs.label == "TESTDISC")
        try await check(fs)
    }

    @Test func isoJoliet() async throws {
        let path = try Self.generate(["-iso", "-joliet"])
        defer { Self.cleanup(path) }
        let fs = try await DiscImage.openFile(LocalFile(path: path))
        #expect(fs.kind == .iso9660)
        #expect((fs as? ISO9660)?.joliet == true)
        try await check(fs)
    }

    @Test func bridge() async throws {
        // UDF + ISO in the same image (as on DVDs): UDF is preferred, ISO stays readable.
        let path = try Self.generate(["-udf", "-iso", "-joliet"])
        defer { Self.cleanup(path) }
        let reader = try LocalFile(path: path)
        #expect(try await DiscImage.openFile(reader).kind == .udf)
        try await check(try await ISO9660.openFile(reader))
    }
}
