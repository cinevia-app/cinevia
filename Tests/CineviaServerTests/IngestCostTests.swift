import Foundation
import Testing
import CineviaCore
import NIOConcurrencyHelpers
@testable import cinevia_server

/// Measures what a full pass costs (server session 36, brief 30 item 3, docs/server.md section on gentle scanning).
/// Runs only with `CINEVIA_MEASURE=1` and reads the test media (`check/test-media.sh`) and, if present,
/// disc images from `~/Testdaten` (as an APFS clone in a separate source, nothing is changed). // language-check: german-data
///
///     CINEVIA_MEASURE=1 scripts/time-limit 1800 swift test -c release -Xswiftc -enable-testing --filter IngestCostTests
@Suite("Scan: measure costs", .serialized, .timeLimit(.minutes(10)),
       .enabled(if: ProcessInfo.processInfo.environment["CINEVIA_MEASURE"] != nil))
struct IngestCostTests {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().path
    static let discImages = ["gattaca.img", "the-loved-ones.img"]

    /// Source made of clones (`cp -c`): test media files and the disc images.
    func sourceCreate(_ v: String) throws -> String {
        let q = v + "/source"
        try FileManager.default.createDirectory(atPath: q, withIntermediateDirectories: true)
        let tm = Self.root + "/check/test-media"
        var sources = ((try? FileManager.default.contentsOfDirectory(atPath: tm)) ?? [])
            .filter { ["mkv", "m2ts", "mp4", "iso", "img"].contains(($0 as NSString).pathExtension) }.map { tm + "/" + $0 }
        let td = NSHomeDirectory() + "/Testdaten" // language-check: german-data
        sources += Self.discImages.map { td + "/" + $0 }.filter { FileManager.default.fileExists(atPath: $0) }
        for p in sources {
            let target = q + "/" + (p as NSString).lastPathComponent
            let pr = Process()
            pr.executableURL = URL(fileURLWithPath: "/bin/cp")
            pr.arguments = ["-c", p, target]
            try pr.run(); pr.waitUntilExit()
            #expect(pr.terminationStatus == 0, "cp -c \(p)")
        }
        return q
    }

    @Test func techChecksumsAndIdle() async throws {
        try await withTempDirectory { v in
            let q = try sourceCreate(v)
            let files = try FileManager.default.contentsOfDirectory(atPath: q).sorted()
            try #require(!files.isEmpty, "no test media: check/test-media.sh")
            var lines = ["| File | Size | Reads | Read | Time | Wait with stream (computed) |", "|---|---|---|---|---|---|"]
            for d in files {
                let path = q + "/" + d
                let g = UInt64((try FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber)?.int64Value ?? 0)
                // Count without stream, plus the same reads against a throttle with stream and a clock without sleep
                let counter = ReadThrottle(streamRunning: { false })
                let clock = NIOLockedValueBox(0.0)
                let withStream = ReadThrottle(streamRunning: { true }, clock: { clock.withLockedValue { $0 } },
                                           sleepFor: { s in clock.withLockedValue { $0 += s } })
                let start = Date()
                _ = try? await TechnicalReader.readInto(path: path, size: g) { p in
                    MeasureReader(ThrottledReader(try LocalFile(path: p), throttle: counter, kind: .tech), withStream)
                }
                let time = Date().timeIntervalSince(start)
                let s = counter.currentSnapshot()
                let line = "| \(d) | \(mb(g)) | \(s.reads[.tech] ?? 0) | \(mb(s.bytes[.tech] ?? 0)) | "
                              + "\(String(format: "%.3f s", time)) | \(String(format: "%.2f s", withStream.currentSnapshot().waited)) |"
                lines.append(line)
                print(line)
            }
            // Full run: first with tech, then without change (what the observer triggers after 60 s of idle)
            let catalog = try Catalog(path: v + "/catalog.sqlite")
            catalog.sidecarsOn = false
            catalog.readThrottle = ReadThrottle(streamRunning: { false })
            var t0 = Date()
            let e1 = try await catalog.ingest(Catalog.sources(off: [q]))
            let full = Date().timeIntervalSince(t0)
            t0 = Date()
            let e2 = try await catalog.ingest(Catalog.sources(off: [q]))
            let empty = Date().timeIntervalSince(t0)
            let h = catalog.readThrottle!.currentSnapshot()
            lines.append("")
            lines.append("Full scan: \(e1.total) files, tech of \(e1.techRead), \(String(format: "%.2f s", full)); "
                          + "header checksums \(mb(h.bytes[.headerChecksum] ?? 0)) in \(h.reads[.headerChecksum] ?? 0) reads")
            lines.append("Scan without change: \(e2.total) files, tech of \(e2.techRead), \(String(format: "%.3f s", empty))")
            print(lines.suffix(3).joined(separator: "\n"))
            // Checksums: SHA-256 over each file up to 5 GB in one go (the large disc images take too long in the debug build)
            var bytes: UInt64 = 0
            t0 = Date()
            for d in files {
                let path = q + "/" + d
                guard let i = Posix.info(path), i.size < 5_000_000_000 else { continue }
                let s = await Catalog.checksum(path, size: i.size, changed: i.changed) { _ in true }
                if s != nil { bytes += i.size }
            }
            let pz = Date().timeIntervalSince(t0)
            lines.append("Checksums: \(mb(bytes)) in \(String(format: "%.1f s", pz)) (\(mb(UInt64(Double(bytes) / max(pz, 0.001))))/s)")
            print(lines.last!)
            #expect(e1.techRead == files.count && e2.techRead == 0)
        }
    }

    func mb(_ b: UInt64) -> String { b >= 1 << 20 ? String(format: "%.1f MiB", Double(b) / 1_048_576) : String(format: "%.0f KiB", Double(b) / 1024) }
}

/// Also passes the reads on to a second throttle (the "with stream" computation without waiting).
final class MeasureReader: RangeReader {
    let base: ThrottledReader
    let second: ReadThrottle
    private let end = NIOLockedValueBox<UInt64?>(nil)
    var size: UInt64 { base.size }
    init(_ base: ThrottledReader, _ second: ReadThrottle) { self.base = base; self.second = second }
    func readInto(_ range: Range<UInt64>) async throws -> [UInt8] {
        let d = try await base.readInto(range)
        let follows = end.withLockedValue { e in defer { e = range.upperBound }; return e == range.lowerBound }
        await second.read(d.count, .tech, follows: follows)
        return d
    }
}
