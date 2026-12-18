import Foundation
import CineviaProtocol
import Testing
@testable import cinevia_server

private let ffmpeg = testTool("ffmpeg")

/// Converter jobs across a restart of server or converter (server session 41, brief 35 item 4).
@Suite(.serialized) struct RestartTests {
    typealias H = HTTPTests

    /// Job `running` for token 1 on the variant of `dat`.
    static func running(_ k: Catalog, _ dat: String, kind: String = "convert_audio", deadline: Int64, result: Int64? = nil) throws -> Int64 {
        let variant = Int64(dat.dropFirst(4))!
        let creation = #"{"kind":"\#(kind)","file_id":"\#(dat)"}"#
        return try k.db.withLock { () throws -> Int64 in
            let s = try k.db.instruction("""
                INSERT INTO job (kind, status, title, variant, creation, created, started, editor, editor_token, deadline_to, result)
                VALUES (?1, 'running', (SELECT title FROM variant WHERE id = ?2), ?2, ?3, 1700000000, 1700000000, 'test', 1, ?4, ?5)
                """)
            s.bindTo(1, kind); s.bindTo(2, variant); s.bindTo(3, creation); s.bindTo(4, deadline)
            if let e = result { s.bindTo(5, e) }
            try s.done()
            return k.db.lastLine
        }
    }

    static func titleNumber(_ k: Catalog) throws -> Int64 {
        try k.db.withLock { () throws -> Int64 in
            let s = try k.db.instruction("SELECT count(*) FROM title")
            _ = try s.line()
            return s.number(0)
        }
    }

    /// Deadline expired or converter reports `waiting`, but the result is already accepted: done, not assigned
    /// again (otherwise a converter recomputes everything and creates a second result file).
    @Test func withResultNotAssignedAgain() async throws {
        try await H.withServer { u in
            let k = u.services.catalog
            let dat = try #require(u.ids["klein.mkv"])   // language-check: german-data (fixture file from HTTPTests)
            let variant = Int64(dat.dropFirst(4))!
            let now = Posix.now
            let expired = try Self.running(k, dat, deadline: now - 10, result: variant)
            let without = try Self.running(k, dat, kind: "smooth", deadline: now - 10)
            try k.deadlinesCheck(now: now)
            let a = try #require(try k.job(expired))
            #expect(a.status == .done && a.progress == 1 && a.endedAt != nil, "\(a)")
            let b = try #require(try k.job(without))
            #expect(b.status == .waiting && b.editor == nil, "\(b)")

            let approved = try Self.running(k, dat, deadline: now + 600, result: variant)
            let c = try k.jobReport(approved, JobMessage(status: .waiting, message: "converter restarted"), token: 1, now: now)
            #expect(c.status == .done, "\(c)")
            // The two with a result are no longer assigned (whatever else waits depends on codec and file)
            k.conversionSet(nightWindow: nil, order: "created", concurrent: nil, perDay: nil)
            let supports = JobClaim.Can(kinds: JobKind.known, video: [.h264, .hevc], audio: [.flac, .eac3])
            while let g = try k.jobClaim(supports: supports, deadline: 600, editor: "test", token: 2, now: now) {
                #expect(g.id != Catalog.jobId(expired) && g.id != Catalog.jobId(approved))
            }
            #expect(try k.job(expired)?.status == .done && (try k.job(approved)?.status) == .done)
        }
    }

    /// Server fails between renaming `.part` and recording it: at start the result is recorded (with sidecar),
    /// the ingest does not make a new title from it. Not yet renamed: remark gone, `.part` stays for the
    /// converter.
    @Test(.enabled(if: ffmpeg != nil))
    func resultAfterTheOutage() async throws {
        try await H.withServer { u in
            let k = u.services.catalog
            let source = u.base + "/source"
            let dat = try #require(u.ids["klein.mkv"])   // language-check: german-data (fixture file from HTTPTests)
            let titleBefore = try Self.titleNumber(k)
            let n = try Self.running(k, dat, deadline: Posix.now + 600)
            let z = try k.resultTarget(n, token: 1)
            try FileManager.default.createDirectory(atPath: source + "/" + Posix.conversionFolder, withIntermediateDirectories: true)
            let p = Process()
            p.executableURL = URL(fileURLWithPath: ffmpeg!)
            p.arguments = ["-v", "error", "-y", "-f", "lavfi", "-i", "testsrc2=size=160x120:rate=25", "-t", "1",
                           "-c:v", "libx264", "-pix_fmt", "yuv420p", "-f", "matroska", z.part]
            try await p.runLet()
            #expect(p.terminationStatus == 0)

            // 1. Remarked, but not renamed (outage during upload)
            try k.resultTargetRemark(z)
            #expect(await k.resultsCatchUp(now: Posix.now) == 0)
            #expect(Posix.info(z.part) != nil && Posix.info(z.full) == nil)
            #expect(try k.job(n)?.resultFileId == nil)

            // 2. Remarked and renamed, then outage
            try k.resultTargetRemark(z)
            #expect(rename(z.part, z.full) == 0)
            #expect(await k.resultsCatchUp(now: Posix.now) == 1)
            let a = try #require(try k.job(n))
            let result = try #require(a.resultFileId)
            #expect(a.status == .running)   // done is reported by the converter (or the deadline)
            let sc = try #require(try SidecarPerFile.readFile(for: z.full))
            #expect(sc.file.origin == .converter && sc.title.first?.titleId == Catalog.titleId(z.title))
            #expect(await k.resultsCatchUp(now: Posix.now) == 0)   // nothing twice
            let e = try await k.ingest(Catalog.sources(off: [source]))
            #expect(e.titleNew == 0, "\(e)")
            #expect(try Self.titleNumber(k) == titleBefore)
            let d = try #require(try k.file(Int64(result.dropFirst(4))!, reachable: k.reachability()))
            #expect(d.role == .conversion && d.derivedFrom == dat)
            // The converter then reports done (or waiting, after its own restart): done
            #expect(try k.jobReport(n, JobMessage(status: .waiting), token: 1, now: Posix.now).status == .done)
        }
    }
}
