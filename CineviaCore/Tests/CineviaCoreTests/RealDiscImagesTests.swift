import Foundation
import Testing
@testable import CineviaCore

/// Runs only if real images (.iso, .img) exist under ~/Testdaten. Compares our own reader
/// with the macOS UDF driver (image mounted read-only with hdiutil).
@Suite("real images in ~/Testdaten", .serialized)
struct RealDiscImagesTests {
    static let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Testdaten").path // language-check: german-data
    static let discImages: [String] = {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
        return names.filter { $0.lowercased().hasSuffix(".iso") || $0.lowercased().hasSuffix(".img") }
            .sorted().map { folder + "/" + $0 }
    }()
    static let bluray = folder + "/the-loved-ones.img"
    static let dvd = folder + "/gattaca.img"

    @Test(.enabled(if: !discImages.isEmpty), arguments: discImages)
    func readsStructureStrict(path: String) async throws {
        let fs = try await DiscImage.openFile(LocalFile(path: path), strict: true)
        let all = try await fs.all()
        #expect(!all.isEmpty)
        for (p, e) in all where !e.isDirectory {
            #expect(e.sections.reduce(0) { $0 + $1.length } == e.size, "\(p)")
            #expect(e.sections.allSatisfy { $0.position.map { $0 + 0 < fs.reader.size } ?? true }, "\(p)")
        }
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: bluray)))
    func blurayAgainstMacOS() async throws {
        let fs = try await DiscImage.openFile(LocalFile(path: Self.bluray), strict: true)
        let udf = try #require(fs as? UDF)
        #expect(udf.revision == 0x0250)
        #expect(udf.mappings.contains { if case .metadata = $0 { true } else { false } })

        let index = try await fs.item(path: "/BDMV/index.bdmv")
        #expect(String(decoding: try await fs.file(index).readInto(0..<4), as: UTF8.self) == "INDX")
        let playlists = try await fs.content(from: fs.item(path: "/BDMV/PLAYLIST")).filter { $0.name.hasSuffix(".mpls") }
        #expect(!playlists.isEmpty)
        for m in playlists {
            #expect(String(decoding: try await fs.file(m).readInto(0..<4), as: UTF8.self) == "MPLS", "\(m.name)")
        }
        let streams = try await fs.content(from: fs.item(path: "/BDMV/STREAM")).filter { $0.name.hasSuffix(".m2ts") }
        #expect(!streams.isEmpty)
        let largest = try #require(streams.max { $0.size < $1.size })
        #expect(largest.extents > 1, "\(largest.name) has only \(largest.extents) extent(s)")

        try await Self.mounted(Self.bluray) { mount in
            // Compare all small files completely
            for (p, e) in try await fs.all() where !e.isDirectory && e.size < 16 << 20 {
                let expected = try Data(contentsOf: URL(fileURLWithPath: mount + p))
                #expect(try await fs.file(e).readInto(0..<e.size) == Array(expected), "\(p)")
            }
            // Largest stream: pieces across every possible extent boundary, start, end, random
            try await Self.comparePieces(fs.file(largest), mount + "/BDMV/STREAM/" + largest.name)
        }
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: dvd)))
    func dvdUDDiscoveryISOBridgeAgainstMacOS() async throws {
        let reader = try LocalFile(path: Self.dvd)
        let udf = try await UDF.openFile(reader, strict: true)
        let iso = try await ISO9660.openFile(reader)
        let u = try await udf.all().filter { !$0.1.isDirectory }
        let i = try await iso.all().filter { !$0.1.isDirectory }
        // Both views show the same files at the same positions.
        #expect(u.map { $0.0.uppercased() }.sorted() == i.map { $0.0.uppercased() }.sorted())
        for (p, e) in u {
            let against = try #require(i.first { $0.0.uppercased() == p.uppercased() }?.1)
            #expect(against.size == e.size && against.sections == e.sections, "\(p)")
        }
        try await Self.mounted(Self.dvd) { mount in
            for (p, e) in u where e.size < 16 << 20 {
                let expected = try Data(contentsOf: URL(fileURLWithPath: mount + p))
                #expect(try await udf.file(e).readInto(0..<e.size) == Array(expected), "\(p)")
            }
            let vob = try #require(u.max { $0.1.size < $1.1.size })
            try await Self.comparePieces(udf.file(vob.1), mount + vob.0)
        }
    }

    /// Compares 256 KiB pieces at the start, the end, around every multiple of the largest extent length
    /// (0x3FFFF800) and at random positions.
    static func comparePieces(_ file: FileInDiscImage, _ reference: String) async throws {
        let h = try #require(FileHandle(forReadingAtPath: reference))
        defer { try? h.close() }
        let g = file.size, n: UInt64 = 256 * 1024
        var starts: [UInt64] = [0, g - min(g, n)]
        var k: UInt64 = 0x3FFF_F800
        while k < g { starts.append(k - min(k, n / 2)); k += 0x3FFF_F800 }
        var random = SystemRandomNumberGenerator()
        for _ in 0..<16 { starts.append(UInt64.random(in: 0..<(g - n), using: &random)) }
        for s in starts {
            let b = s..<min(g, s + n)
            try h.seek(toOffset: b.lowerBound)
            let expected = try h.read(upToCount: Int(b.count)) ?? Data()
            #expect(try await file.readInto(b) == Array(expected), "range \(b)")
        }
    }

    /// Mount point, if the image is already mounted (then it is shared, not unmounted).
    static func existingMount(_ discImage: String) throws -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        p.arguments = ["info", "-plist"]
        let off = Pipe(); p.standardOutput = off; p.standardError = Pipe()
        try p.run()
        let data = off.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        let target = URL(fileURLWithPath: discImage).resolvingSymlinksInPath().path
        for image in plist?["images"] as? [[String: Any]] ?? [] {
            guard let path = image["image-path"] as? String,
                  URL(fileURLWithPath: path).resolvingSymlinksInPath().path == target else { continue }
            let parts = image["system-entities"] as? [[String: Any]] ?? []
            if let m = parts.compactMap({ $0["mount-point"] as? String }).first { return m }
        }
        return nil
    }

    static func mounted(_ discImage: String, _ work: (String) async throws -> Void) async throws {
        if let m = try existingMount(discImage) {
            try await work(m)
            return
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        p.arguments = ["attach", "-readonly", "-nobrowse", "-noverify", "-noautoopen", "-plist",
                       "-mountrandom", FileManager.default.temporaryDirectory.path, discImage]
        let off = Pipe(); p.standardOutput = off; p.standardError = Pipe()
        try p.run()
        let data = off.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        let parts = plist?["system-entities"] as? [[String: Any]] ?? []
        let mount = try #require(parts.compactMap { $0["mount-point"] as? String }.first)
        let device = try #require(parts.compactMap { $0["dev-entry"] as? String }.first)
        defer {
            let d = Process()
            d.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
            d.arguments = ["detach", device, "-force"]
            d.standardOutput = Pipe()
            try? d.run(); d.waitUntilExit()
        }
        try await work(mount)
    }
}
