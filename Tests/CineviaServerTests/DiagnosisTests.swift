import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

/// Brief 77: diagnosis and error report without secrets.
@Suite("Diagnosis and report")
struct DiagnosisTests {
    @Test func blackOut() {
        let s = Diagnosis.blackOut("""
            Token mh1_AbC-12_x and Authorization: Bearer xyz.abc, pairing pai-1: Code 042137, valid
            /home/anna/movies and /Users/anna/x, computer livingroompi.local 192.168.178.148, tmdb_key=abcdef
            """, computer: "livingroompi")
        #expect(!s.contains("AbC-12") && s.contains("mh1_***"))
        #expect(!s.contains("xyz.abc") && !s.contains("042137"))
        #expect(s.contains("/home/<user>/movies") && s.contains("/Users/<user>/x"))
        #expect(!s.contains("livingroompi") && s.contains("<host>.local"))
        #expect(s.contains("192.x.x.x") && !s.contains("77.148") && !s.contains("abcdef"))
    }

    @Test func folderAndSources() throws {
        let o = NSTemporaryDirectory() + "diagnosis-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: o) }
        try FileManager.default.createDirectory(atPath: o + "/data", withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: o + "/movies/A", withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: o + "/movies/A/A (2001).mkv", contents: Data([0]))
        try FileManager.default.createDirectory(atPath: o + "/empty", withIntermediateDirectories: true)
        let situation = Diagnosis.Situation(dataDirectory: o + "/data", configuration: Configuration(), configurationFile: o + "/k.json",
                                 sources: [o + "/movies", o + "/empty", o + "/missing"], backupFolder: o + "/data",
                                 runningSince: Posix.now - 5, setUp: false)
        let e = Diagnosis.raise(situation)
        func point(_ n: String) -> Diagnosis.Point? { e.points.first { $0.name == n } }
        #expect(point("data")?.state == .ok)
        #expect(point("source_1")?.state == .ok && point("source_1")?.text.contains("1 video files") == true)
        #expect(point("source_2")?.state == .hint)
        #expect(point("source_3")?.state == .problem && point("source_3")?.nextStep != nil)
        #expect(point("setup")?.state == .hint && point("server")?.state == .ok)
        #expect(e.problems == e.points.filter { $0.state == .problem }.count)
        let b = Diagnosis.report(e, description: nil)
        #expect(b.contains("| problem | folder/source_3 |") && b.contains("## Environment"))
    }

    /// Without root (command): data directory not writable, configuration not readable -> "not checkable", not a
    /// problem (Linux finding in server session 78: previously "not writable" and "missing").
    /// Journal only since boot and installation (cross-check 4, server session 81).
    @Test func journalOnlySinceInstallation() throws {
        let a = Diagnosis.journalArguments(service: "cinevia-server", since: 1_765_800_000)
        #expect(a.contains("-b") && a.contains("@1765800000") && a[a.firstIndex(of: "--since")! + 1] == "@1765800000")
        #expect(!Diagnosis.journalArguments(service: "cinevia-server", since: nil).contains("--since"))
        let since = try #require(DiagnosisCommand.installedSince())
        #expect(since > 1_700_000_000 && since <= Int64(Date().timeIntervalSince1970) + 5)
    }

    @Test(.enabled(if: !Posix.isRoot)) func withoutPermissionNotCheckable() throws {
        let o = NSTemporaryDirectory() + "diagnosis-\(UUID().uuidString)"
        let fm = FileManager.default
        try fm.createDirectory(atPath: o + "/data", withIntermediateDirectories: true)
        fm.createFile(atPath: o + "/k.json", contents: Data("{}".utf8))
        chmod(o + "/data", 0o500); chmod(o + "/k.json", 0)
        defer { chmod(o + "/data", 0o700); chmod(o + "/k.json", 0o600); try? fm.removeItem(atPath: o) }
        var situation = Diagnosis.Situation(dataDirectory: o + "/data", configuration: Configuration(), configurationFile: o + "/k.json",
                                 sources: [], backupFolder: nil)
        situation.withoutPermission = true
        let e = Diagnosis.raise(situation)
        let folder = e.points.filter { $0.area == "folder" }
        #expect(folder.allSatisfy { $0.state == .hint && $0.text.contains("not checkable") }, "\(folder)")
        #expect(Set(folder.map(\.name)) == ["data", "configuration", "sources", "backup"])
        situation.withoutPermission = false
        #expect(Diagnosis.raise(situation).points.contains { $0.name == "data" && $0.state == .problem })
    }

    @Test func warningBufferLimited() {
        for i in 0..<(Diagnosis.warningBufferSize + 5) { Diagnosis.remember("warning", "Test \(i)") }
        let l = Diagnosis.warningBuffer.withLockedValue { $0 }
        #expect(l.count == Diagnosis.warningBufferSize && l.last?.hasSuffix("Test \(Diagnosis.warningBufferSize + 4)") == true)
    }
}

/// Write permission for converter results (server session 85: on the Pi a 500 on delivery, archive root 755 owned by another
/// user).
@Suite("Target for converter results writable")
struct ConversionTargetTests {
    @Test(.enabled(if: !Posix.isRoot)) func targetAndDiagnosis() async throws {
        try await withTempDirectory { v in
            let q = v + "/Movies"
            try writeFile(q + "/Film (2020)/Film (2020).iso", [1, 2, 3])
            #expect(Catalog.targetNotWritable(sourcePath: q, original: "Film (2020)/Film (2020).iso", companionAudio: true) == nil)
            #expect(Catalog.targetNotWritable(sourcePath: q, original: "Film (2020)/Film (2020).iso", companionAudio: false) == nil)
            #expect(Diagnosis.conversionTargets(q).0 == .ok)
            // root without write permission: conversions (.conversions is created there) not, companion audio in the subfolder yes
            chmod(q, 0o555)
            defer { chmod(q, 0o755); chmod(q + "/Film (2020)", 0o755) }
            #expect(Catalog.targetNotWritable(sourcePath: q, original: "Film (2020)/Film (2020).iso", companionAudio: false) == q)
            #expect(Catalog.targetNotWritable(sourcePath: q, original: "Film (2020)/Film (2020).iso", companionAudio: true) == nil)
            chmod(q + "/Film (2020)", 0o555)
            #expect(Catalog.targetNotWritable(sourcePath: q, original: "Film (2020)/Film (2020).iso", companionAudio: true) == q + "/Film (2020)")
            let (snapshot, text, step) = Diagnosis.conversionTargets(q)
            #expect(snapshot == .hint && text.contains("2 of 2") && step?.contains(q) == true, "\(text) \(step ?? "-")")

            // creating the job: rejected before any computing
            let k = try Catalog(path: v + "/k.sqlite")
            chmod(q, 0o755); chmod(q + "/Film (2020)", 0o755)
            try await k.ingest(Catalog.sources(off: [q]))
            let id = try #require(k.variantIds()["Film (2020)/Film (2020).iso"])
            chmod(q, 0o555)
            do {
                _ = try k.jobCreate(JobCreation(kind: .convertAudio, fileId: id, target: ConversionTarget(audio: .eac3)), now: Posix.now)
                Issue.record("job created although the target is not writable")

            } catch let JobError.invalid(_, m) {
                #expect(m.code == "target_not_writable" && m.values["path"] == .text(q), "\(m)")
            }
        }
    }

    /// `sudo cinevia-server diagnose` after the recommended `setfacl`: needs root, the user of the service and the package acl.
    static let asRoot = Posix.isRoot && Diagnosis.serviceUser != nil
        && ["/usr/bin/setfacl", "/usr/bin/setpriv"].allSatisfy { Posix.info($0) != nil }

    @Test(.enabled(if: asRoot)) func rootSeesAcl() async throws {
        try await withTempDirectory { v in
            chmod(v, 0o755)
            let q = v + "/It's a \"Movie\" $HOME", sub = q + "/Film (2020)"
            try writeFile(sub + "/Film (2020).iso", [1])
            chmod(q, 0o755); chmod(sub, 0o755)
            let (state, text, step) = Diagnosis.conversionTargets(q)
            #expect(state == .hint && text.contains("2 of 2") && step?.contains("setfacl") == true && step?.contains("install -y acl") == true, "\(text) \(step ?? "-")")

            // only one of the two folders, then the recommended command
            _ = try Updater.run("/usr/bin/setfacl", ["-m", "u:\(Product.identifier):rwX", sub], timeout: 10)
            #expect(Diagnosis.serviceMayWrite([q, sub]) == [sub])
            _ = try Updater.run("/usr/bin/setfacl", ["-R", "-m", "u:\(Product.identifier):rwX", q], timeout: 10)
            #expect(Diagnosis.conversionTargets(q).0 == .ok)

            // the mask takes the permission away again, and a closed folder above blocks as well
            _ = try Updater.run("/usr/bin/setfacl", ["-m", "m::rx", sub], timeout: 10)
            #expect(Diagnosis.serviceMayWrite([q, sub]) == [q])
            chmod(v, 0o700)
            #expect(Diagnosis.serviceMayWrite([q, sub]).isEmpty)
        }
    }
}
