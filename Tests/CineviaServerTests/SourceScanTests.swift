import CineviaCore
import CineviaProtocol
import Foundation
import NIOConcurrencyHelpers
import Testing
@testable import cinevia_server

private typealias H = HTTPTests

private final class Collected: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [String] = []
    func extra(_ s: String) { lock.lock(); list.append(s); lock.unlock() }
    var all: [String] { lock.lock(); defer { lock.unlock() }; return list }
}

/// `POST /sources/{id}/scan` and `GET /sources/{id}/content` (server session 26, brief 20 item 2).
@Suite("Scan sources and content", .serialized, .timeLimit(.minutes(3)))
struct SourceScanTests {
    fileprivate static func waitDone(_ u: H.Environment, _ id: String) async throws -> Job {
        // up to 60 s: with checksums and under the load of the full run (debug build) it takes a while
        for _ in 0..<1200 {
            let a = try WireProtocol.decoder.decode(Job.self, from: Data(try await H.curl(u, "/api/v2/jobs/\(id)").body))
            if a.status == .done || a.status == .failure { return a }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw CancellationError()
    }

    fileprivate static func post(_ u: H.Environment, _ path: String, _ json: String? = nil, token: String? = nil) async throws -> H.Response {
        var a = ["-X", "POST"]
        if let json { a += ["-H", "Content-Type: application/json", "--data", json] }
        if let token { a += ["-H", "Authorization: Bearer \(token)"] }
        return try await H.curl(u, path, a, register: token == nil)
    }

    @Test func scanCreatesJobAndIngests() async throws {
        try await H.withServer { u in
            let k = u.services.catalog
            let q = try #require(k.sources.first)
            try writeFile(q.path + "/new/Film (2020).mkv", Array(repeating: 7, count: 2048))
            let types = Collected()
            u.services.catalog.events!.observe { type, _ in types.extra(type) }
            let r = try await Self.post(u, "/api/v2/sources/\(q.id)/scan")
            #expect(r.status == 202, "\(String(decoding: r.body, as: UTF8.self))")
            let a = try WireProtocol.decoder.decode(Job.self, from: Data(r.body))
            #expect(a.kind == .scan && a.sourceId == q.id && [.waiting, .running, .done].contains(a.status))
            #expect(r.header["location"] == "/api/v2/jobs/\(a.id)")
            let done = try await Self.waitDone(u, a.id)
            #expect(done.status == .done && done.messageCode == "scan_done" && done.progress == 1, "\(done)")
            #expect(done.messageValues?["new"] == .whole(1) && done.startedAt != nil && done.endedAt != nil)
            #expect(try k.variantIds()["new/Film (2020).mkv"] != nil)
            // Events scan.started and scan.finished with the ID
            let t = types.all
            #expect(t.contains("scan.started") && t.contains("scan.finished"), "\(t)")
            // Scans are absent from the converter's queue
            let ue = try WireProtocol.decoder.decode(JobOverview.self, from: Data(try await H.curl(u, "/api/v2/jobs/overview").body))
            #expect(ue.count["done"] == nil)
        }
    }

    /// Brief 21 item 3: SHA-256 of the whole files, in `content`, `File`, sidecar; dropped on change.
    @Test func scanWithChecksums() async throws {
        try await H.withServer { u in
            let k = u.services.catalog
            let q = try #require(k.sources.first)
            // across several chunks (1 MiB) and with a remainder
            let content = (0..<(3 << 20) + 17).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 9) }
            try writeFile(q.path + "/series/a.mkv", content)
            // the test skips the sparse 5 GB file (too slow in the debug build)
            try FileManager.default.removeItem(atPath: q.path + "/gross.m2ts")   // language-check: german-data (fixture file from HTTPTests)
            let r = try await Self.post(u, "/api/v2/sources/\(q.id)/scan", #"{"checksums":true}"#)
            #expect(r.status == 202)
            let a = try await Self.waitDone(u, try WireProtocol.decoder.decode(Job.self, from: Data(r.body)).id)
            #expect(a.status == .done && a.messageCode == "scan_done_with_checksums" && a.progress == 1, "\(a)")
            let media = try FileManager.default.subpathsOfDirectory(atPath: q.path)
                .filter { !$0.hasPrefix(".") && ["video", "disc_image"].contains(MediaKind.kind($0)) && !$0.hasSuffix(".part") }
            #expect(a.messageValues?["checksums"] == .whole(media.count) && a.messageValues?["skipped"] == .whole(0), "\(a) \(media)")
            func list() async throws -> [String: SourceItem] {
                let l = try WireProtocol.decoder.decode(SourceContent.self, from: Data(try await H.curl(u, "/api/v2/sources/\(q.id)/content").body))
                return Dictionary(uniqueKeysWithValues: l.items.map { ($0.path, $0) })
            }
            var l = try await list()
            let expected = hex(SHA256.hash(content)).lowercased()
            #expect(l["series/a.mkv"]?.sha256 == expected)
            let small = try Array(Data(contentsOf: URL(fileURLWithPath: q.path + "/klein.mkv")))   // language-check: german-data (fixture file from HTTPTests)
            #expect(l["klein.mkv"]?.sha256 == hex(SHA256.hash(small)).lowercased())   // language-check: german-data (fixture file from HTTPTests)
            // File and location of the variant, sidecar
            let id = try #require(u.ids["klein.mkv"])   // language-check: german-data (fixture file from HTTPTests)
            let d = try WireProtocol.decoder.decode(File.self, from: Data(try await H.curl(u, "/api/v2/files/\(id)").body))
            #expect(d.sha256 == l["klein.mkv"]?.sha256 && d.locations.first?.sha256 == d.sha256)   // language-check: german-data (fixture file from HTTPTests)
            if k.sidecarsOn {
                let sc = try #require(try SidecarPerFile.readFile(for: q.path + "/klein.mkv"))   // language-check: german-data (fixture file from HTTPTests)
                #expect(sc.file.sha256 == d.sha256)
            }
            // A second scan computes nothing more
            let r2 = try await Self.post(u, "/api/v2/sources/\(q.id)/scan", #"{"checksums":true,"path":"series"}"#)
            let a2 = try await Self.waitDone(u, try WireProtocol.decoder.decode(Job.self, from: Data(r2.body)).id)
            #expect(a2.messageValues?["checksums"] == .whole(0), "\(a2)")
            // Changed: the checksum is dropped
            try writeFile(q.path + "/series/a.mkv", content + [1, 2, 3])
            try await k.ingest(k.sources)
            l = try await list()
            #expect(l["series/a.mkv"]?.sha256 == nil && l["klein.mkv"]?.sha256 != nil)   // language-check: german-data (fixture file from HTTPTests)
        }
    }

    /// Outside the night window the scan waits; cancel ends it as `canceled`.
    @Test func checksumsWaitForNightWindowAndCancel() async throws {
        try await H.withServer { u in
            let k = u.services.catalog
            let q = try #require(k.sources.first)
            let m = NightWindow.minute(Posix.now)
            let window = Catalog.time((m + 120) % 1440) + "-" + Catalog.time((m + 180) % 1440)
            k.conversionSet(nightWindow: NightWindow(window), order: "continue_watching", concurrent: nil, perDay: nil)
            k.checkWaitTick = 0.05
            let r = try await Self.post(u, "/api/v2/sources/\(q.id)/scan", #"{"checksums":true}"#)
            let id = try WireProtocol.decoder.decode(Job.self, from: Data(r.body)).id
            var a: Job?
            for _ in 0..<200 {
                a = try WireProtocol.decoder.decode(Job.self, from: Data(try await H.curl(u, "/api/v2/jobs/\(id)").body))
                if a?.messageCode == "scan_checksums_waiting" { break }
                try await Task.sleep(for: .milliseconds(50))
            }
            #expect(a?.status == .running && a?.messageCode == "scan_checksums_waiting" && a?.messageValues?["night_window"] == .text(window), "\(String(describing: a))")
            #expect(try await Self.post(u, "/api/v2/sources/\(q.id)/scan").status == 409)
            #expect(try await H.curl(u, "/api/v2/jobs/\(id)", ["-X", "DELETE"]).status == 200)
            try await Task.sleep(for: .milliseconds(300))
            let b = try WireProtocol.decoder.decode(Job.self, from: Data(try await H.curl(u, "/api/v2/jobs/\(id)").body))
            #expect(b.status == .canceled, "\(b)")
            let l = try WireProtocol.decoder.decode(SourceContent.self, from: Data(try await H.curl(u, "/api/v2/sources/\(q.id)/content").body))
            #expect(l.items.allSatisfy { $0.sha256 == nil })
            #expect(try await Self.post(u, "/api/v2/sources/\(q.id)/scan").status == 202)
        }
    }

    @Test func secondScanIs409() async throws {
        try await H.withServer { u in
            let k = u.services.catalog
            let q = try #require(k.sources.first)
            // an open scan that is not running (yet)
            let open = try k.scanCreate(q, subfolder: nil, checksums: false, now: Posix.now)
            #expect(throws: ScanError.self) { try k.scanCreate(q, subfolder: nil, checksums: false, now: Posix.now) }
            let r = try await Self.post(u, "/api/v2/sources/\(q.id)/scan")
            let f = try WireProtocol.decoder.decode(Problem.self, from: Data(r.body))
            #expect(r.status == 409 && f.code == .scanRunning && f.jobId == open.id && f.detailCode == "scan_already_running", "\(f)")
            // after a restart it is lost
            try k.openScansStop(now: Posix.now)
            let number = try #require(AccessGrant.number(open.id, prefix: "job-"))
            let a = try #require(try k.job(number))
            #expect(a.status == .failure && a.messageCode == "scan_restart")
            #expect(try await Self.post(u, "/api/v2/sources/\(q.id)/scan").status == 202)
        }
    }

    @Test func pathOnlySubfolderAndPermissions() async throws {
        try await H.withServer { u in
            let k = u.services.catalog
            let q = try #require(k.sources.first)
            try writeFile(q.path + "/series/a.mkv", Array(repeating: 1, count: 100))
            try await k.ingest(k.sources)
            #expect(try k.variantIds()["series/a.mkv"] != nil)
            // deleted outside, new inside: only the subfolder counts
            try FileManager.default.removeItem(atPath: q.path + "/klein.mkv")   // language-check: german-data (fixture file from HTTPTests)
            try writeFile(q.path + "/series/b.mkv", Array(repeating: 2, count: 100))
            let r = try await Self.post(u, "/api/v2/sources/\(q.id)/scan", #"{"path":"series/"}"#)
            let a = try await Self.waitDone(u, try WireProtocol.decoder.decode(Job.self, from: Data(r.body)).id)
            #expect(a.status == .done && a.parameter?["path"] == .text("series") && a.messageValues?["total"] == .whole(2), "\(a)")
            let ids = try k.variantIds()
            #expect(ids["series/b.mkv"] != nil && ids["klein.mkv"] != nil)   // language-check: german-data (fixture file from HTTPTests)
            for (path, status, code) in [("../x", 400, "subfolder"), ("/etc", 400, "subfolder"), (".orphaned", 400, "subfolder"),
                                         ("doesnotexist", 404, "folder_unknown")] {
                let f = try await Self.post(u, "/api/v2/sources/\(q.id)/scan", #"{"path":"\#(path)"}"#)
                #expect(f.status == status && String(decoding: f.body, as: UTF8.self).contains(code), "\(path)")
            }
            #expect(try await Self.post(u, "/api/v2/sources/qu-doesnotexist/scan").status == 404)
            #expect(try await Self.post(u, "/api/v2/sources/\(q.id)/scan", "not json").status == 400)
            let (_, readFile) = try u.services.access.create(name: "read", permissions: [.read, .manage], now: Posix.now)
            #expect(try await Self.post(u, "/api/v2/sources/\(q.id)/scan", token: readFile).status == 403)
            #expect(try await H.curl(u, "/api/v2/sources/\(q.id)/scan").status == 405)
        }
    }

    @Test func contentWithSidecarState() async throws {
        try await H.withServer { u in
            let k = u.services.catalog
            let q = try #require(k.sources.first)
            try writeFile(q.path + "/klein.mkv" + WireProtocol.sidecarSuffix, Array("{}".utf8))   // language-check: german-data (fixture file from HTTPTests)
            try writeFile(q.path + "/gone.iso" + WireProtocol.sidecarSuffix, Array("{}".utf8))
            try writeFile(q.path + "/info.txt", Array("x".utf8))
            try writeFile(q.path + "/.orphaned/old.mkv", Array("x".utf8))
            let r = try await H.curl(u, "/api/v2/sources/\(q.id)/content")
            #expect(r.status == 200)
            let l = try WireProtocol.decoder.decode(SourceContent.self, from: Data(r.body))
            let after = Dictionary(uniqueKeysWithValues: l.items.map { ($0.path, $0) })
            #expect(l.items.map(\.path) == l.items.map(\.path).sorted() && after[".orphaned/old.mkv"] == nil)
            #expect(after["klein.mkv"]?.sidecar == "present" && after["klein.mkv"]?.fileIds == [u.ids["klein.mkv"]!] && after["klein.mkv"]?.mediaKind == .video)   // language-check: german-data (fixture file from HTTPTests)
            #expect(after["gross.m2ts"]?.sidecar == "missing" && after["info.txt"]?.mediaKind == .other && after["info.txt"]?.sidecar == nil)   // language-check: german-data (fixture file from HTTPTests)
            #expect(after["gone.iso" + WireProtocol.sidecarSuffix]?.sidecar == "orphaned" && after["klein.mkv" + WireProtocol.sidecarSuffix]?.sidecar == nil)   // language-check: german-data (fixture file from HTTPTests)
            // Filters and pages
            let v = try WireProtocol.decoder.decode(SourceContent.self, from: Data(try await H.curl(u, "/api/v2/sources/\(q.id)/content?sidecar=orphaned").body))
            #expect(v.items.map(\.path) == ["gone.iso" + WireProtocol.sidecarSuffix])
            let m = try WireProtocol.decoder.decode(SourceContent.self, from: Data(try await H.curl(u, "/api/v2/sources/\(q.id)/content?media_kind=video").body))
            #expect(!m.items.isEmpty && m.items.allSatisfy { $0.mediaKind == .video })
            let s1 = try WireProtocol.decoder.decode(SourceContent.self, from: Data(try await H.curl(u, "/api/v2/sources/\(q.id)/content?limit=2").body))
            let next = try #require(s1.next)
            let s2 = try WireProtocol.decoder.decode(SourceContent.self, from: Data(try await H.curl(u, "/api/v2/sources/\(q.id)/content?limit=2&after=\(next)").body))
            #expect(s1.items.count == 2 && s2.items.first?.path == l.items[2].path)
            #expect(try await H.curl(u, "/api/v2/sources/\(q.id)/content?media_kind=movie").status == 400)
            #expect(try await H.curl(u, "/api/v2/sources/\(q.id)/content?sidecar=yes").status == 400)
            #expect(try await H.curl(u, "/api/v2/sources/\(q.id)/content?path=..").status == 400)
            #expect(try await H.curl(u, "/api/v2/sources/\(q.id)/content?path=notthere").status == 404)
            // Permission manage, not maintain
            let (_, maintain) = try u.services.access.create(name: "maintain", permissions: [.read, .maintain], now: Posix.now)
            #expect(try await H.curl(u, "/api/v2/sources/\(q.id)/content", ["-H", "Authorization: Bearer \(maintain)"], register: false).status == 403)
        }
    }

    /// With `space_low` the schedule does not ingest; neither does a scan on request (`507` with the reason).
    @Test func scanWithSpaceLowIsRefused() async throws {
        let free = NIOLockedValueBox<Int64>(100 << 20)
        try await H.withServer(adjust: { d, v in
            let w = SpaceWatch(folder: [.init(path: v, reason: .spaceLow)], atLeast: 1 << 30, freeSpace: { _ in free.withLockedValue { $0 } })
            w.check()
            d.spaceWatch = w
            d.catalog.spaceLow = { w.shortage(.spaceLow) }   // as in `serve`
        }) { u in
            let k = u.services.catalog
            let q = try #require(k.sources.first)
            try writeFile(q.path + "/new/Film (2020).mkv", Array(repeating: 7, count: 2048))
            let count = k.count
            let r = try await Self.post(u, "/api/v2/sources/\(q.id)/scan")
            try #require(r.status == 507, "\(r.status)")
            let f = try WireProtocol.decoder.decode(Problem.self, from: Data(r.body))
            #expect(f.detailCode == "space_low", "\(r.status) \(f)")
            try await Task.sleep(for: .milliseconds(300))
            #expect(k.count == count)
            let m = try await MCPTests.call(u, "scan_source", ["source_id": q.id])
            #expect(m["isError"] as? Bool == true, "\(m)")
            #expect(k.count == count)
            // space again: the scan runs
            free.withLockedValue { $0 = 10 << 30 }
            u.services.spaceWatch?.check()
            let a = try await Self.waitDone(u, try WireProtocol.decoder.decode(Job.self, from: Data(try await Self.post(u, "/api/v2/sources/\(q.id)/scan").body)).id)
            #expect(a.status == .done && k.count == count + 1, "\(a)")
        }
    }
}
