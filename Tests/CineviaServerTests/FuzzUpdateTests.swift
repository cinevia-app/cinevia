import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

private typealias F = FuzzReaderTests
private typealias T = UpdateTests

/// Mutation tests of the self-update (brief 29 item 3), like `FuzzReaderTests` (fixed seed,
/// `CINEVIA_FUZZ=1` long, `CINEVIA_FUZZ_SEED`, `CINEVIA_FUZZ_CASE`): approval list from the channel (bytes and
/// fields), versions, `job.json` with signature check (helper as root) and the archive when unpacking on the
/// `self` route. Expected: no crash, at most 5 s per case, what is displayed stays short, and a broken archive
/// swaps nothing.
@Suite("Mutation tests of the self-update", .serialized, .timeLimit(.minutes(30)))
struct FuzzUpdateTests {
    static let x = [UInt8](repeating: 7, count: 1000)
    static let baseList: [UInt8] = T.list([
        .init(version: "0.4.0", date: "2026-12-01", hint: "New: findings", archive: [T.archive("0.4.0", "https://a.example/0.4.0.tar.gz", x),
                                                                                           T.archive("0.4.0", "https://a.example/x.tar.gz", x, platform: "linux-x86_64")]),
        .init(version: "0.3.1-rc.2", archive: [T.archive("0.3.1-rc.2", "http://b/1", x)]),
    ])

    /// Bytes of the list: the produced value is the length of the hint (limit 500). Reading only; the Ed25519 check
    /// with broken fields is fuzzed by `jobWithSignature` (in the debug build under CI load one check takes seconds).
    @Test func listAsBytes() async throws {
        try await F.check("approval_list", Self.baseList, limit: ApprovalList.hintAtMost) { m in
            guard let n = try ApprovalList.newest(m, current: "0.3.0", platform: T.pl) else { return 1 }
            #expect(Version.valid(n.0.version) && ApprovalList.urlValid(n.1.url))
            return max(1, n.0.hint?.count ?? 0)
        }
    }

    nonisolated(unsafe) static let maliciousValues: [Any] = [
        "", " ", "0.3.0", "9.9.9", "0.4.0-rc.01", "+1.0.0", "1.0.0\n", String(repeating: "9", count: 400), "\u{0}", "\u{1B}[2J",
        String(repeating: "\u{00C4}", count: 5000), "https://", "http://a b", "javascript:alert(1)", "../../../etc/passwd",
        "linux-aarch64", "macos-aarch64", T.pl, String(repeating: "f", count: 64), String(repeating: "\u{FF10}", count: 64),
        "AAAA", String(repeating: "A", count: 88), -1, 0, 1, Int.max, Int.min, 512 << 20, (512 << 20) + 1, 1.5, true, NSNull(),
        [String](), ["a": 1],
    ]

    /// Fields of the list: one field (version, date, hint, platform, URL, checksum, size, signature, format) gets a
    /// malicious value or is dropped.
    @Test func listAsFields() async throws {
        var z = F.Random(s: F.seed ^ 0xF0E1)
        let cases = F.lang ? 20000 : 600
        var kinds: [String: Int] = [:]
        var discoveries: [String] = []
        for caseItem in 0..<cases {
            var j = try #require(try JSONSerialization.jsonObject(with: Data(Self.baseList)) as? [String: Any])
            var approvals = j["approvals"] as! [[String: Any]]
            let fi = Int.random(in: 0..<approvals.count, using: &z)
            var archive = approvals[fi]["archive"] as! [[String: Any]]
            let ai = Int.random(in: 0..<archive.count, using: &z)
            let value = Self.maliciousValues.randomElement(using: &z)!
            let method = Int.random(in: 0..<8, using: &z) == 0
            switch Int.random(in: 0..<9, using: &z) {
            case 0: approvals[fi]["version"] = method ? nil : value
            case 1: approvals[fi]["date"] = method ? nil : value
            case 2: approvals[fi]["hint"] = method ? nil : value
            case 3: archive[ai]["platform"] = method ? nil : value
            case 4: archive[ai]["url"] = method ? nil : value
            case 5: archive[ai]["sha256"] = method ? nil : value
            case 6: archive[ai]["size"] = method ? nil : value
            case 7: archive[ai]["signature"] = method ? nil : value
            default: j["format"] = method ? nil : value
            }
            approvals[fi]["archive"] = archive
            j["approvals"] = approvals
            let b = Array(try JSONSerialization.data(withJSONObject: j))
            if let n = F.onlyCase, n != caseItem { continue }
            let start = Date()
            do {
                if let n = try ApprovalList.newest(b, current: "0.3.0", platform: T.pl) {
                    kinds["new", default: 0] += 1
                    if !Version.valid(n.0.version) || !ApprovalList.urlValid(n.1.url) || (n.0.hint?.count ?? 0) > ApprovalList.hintAtMost
                        || n.0.date.map(ApprovalList.dateValid) == false || !(1...ApprovalList.archiveAtMost).contains(n.1.size) {
                        discoveries.append("Case \(caseItem): \(n.0.version) \(n.1.url.prefix(40)) \(n.1.size)")
                    }
                    // Ed25519 only if a signed field differs (in the CI debug build one check costs seconds)
                    let original = n.1.size == Self.x.count && n.1.sha256 == hex(SHA256.hash(Self.x)).lowercased()
                        && ["0.4.0", "0.3.1-rc.2"].contains(n.0.version) && [T.pl, "linux-x86_64"].contains(n.1.platform)
                    if !original, ApprovalList.signatureValid(n.1, version: n.0.version, key: [T.key]) {
                        discoveries.append("Case \(caseItem): signature valid for changed fields")
                    }
                } else { kinds["none", default: 0] += 1 }
            } catch { kinds[String(describing: type(of: error)), default: 0] += 1 }
            if Date().timeIntervalSince(start) > 60 { discoveries.append("Case \(caseItem): too slow") }
        }
        print("Fuzz approval-list-fields: \(cases) cases, \(kinds.sorted { $0.key < $1.key })")
        #expect(discoveries.isEmpty, "\(discoveries.prefix(20).joined(separator: "\n"))")
    }

    /// Versions: no crash; valid ones are ASCII, `new` is never true in both directions.
    @Test func versions() async throws {
        try await F.check("versions", Array("0.10.2-rc.3".utf8), limit: 64) { m in
            let v = String(decoding: m, as: UTF8.self)
            for b in ["0.3.0", "0.10.2", "0.10.2-rc.4", v] {
                #expect(!(Version.new(v, asValue: b) && Version.new(b, asValue: v)), "\(v) / \(b)")
            }
            if Version.valid(v) {
                #expect(v.utf8.allSatisfy { $0 < 128 } && v.utf8.count <= 64, "\(v)")
                return v.utf8.count
            }
            return 1
        }
    }

    /// `job.json` for the helper (root): decoding and Ed25519 check with broken signatures, keys and checksums
    /// do not crash; only the original passes.
    @Test func jobWithSignature() async throws {
        let a = T.archive("0.4.0", "", Self.x)
        let job = Updater.Job(version: "0.4.0", platform: T.pl, archive: "/var/lib/cinevia/update/a.tar.gz",
                                            sha256: a.sha256, size: a.size, signature: a.signature)
        let base = Array(try JSONEncoder().encode(job))
        // Ed25519 costs the same per check (up to about 5 s in the CI debug build); 60 s still catches every hang.
        try await F.check("job", base, limit: 1, seconds: 60) { m in
            let b = try JSONDecoder().decode(Updater.Job.self, from: Data(m))
            let f = ApprovalList.Archive(platform: b.platform, url: "", sha256: b.sha256, size: b.size, signature: b.signature)
            let good = ApprovalList.signatureValid(f, version: b.version, key: [T.key])
            if good && (b.version != "0.4.0" || b.platform != T.pl || b.sha256.lowercased() != a.sha256 || b.size != a.size) { return 2 }
            return 1
        }
    }

    /// The archive on the `self` route (without signature, which guards against this; what counts here is that
    /// unpacking and checking cope with any archive): broken gzip, truncated or changed tar headers. Produces 2 if
    /// it swapped although the archive was changed and the new version does not start, otherwise 1.
    @Test func archiveOnUnpack() async throws {
        try await withTempDirectory { v in
            let base = try T.buildArchive("0.9.0", in: v)
            let cases = F.lang ? 2000 : 60
            try await F.check("archive", base, cases: cases, limit: 1) { m in
                let caseItem = v + "/case-\(UUID().uuidString)"
                defer { try? FileManager.default.removeItem(atPath: caseItem) }
                let (program, web) = try T.installation(caseItem + "/inst")
                try Posix.folderCreate(caseItem + "/data")
                try Posix.writeAtomic(caseItem + "/archive.tar.gz", m)
                var u = Updater.Environment(channel: "", folder: caseItem + "/data", version: "0.3.0", key: [], program: program, webFolder: web)
                u.underSystemd = false
                do {
                    try SelfSwap(environment: u, target: "0.9.0", platform: T.pl, archive: caseItem + "/archive.tar.gz").run()
                } catch is SelfSwap.Problem {
                    // nothing swapped, nothing left behind
                    guard T.text(program).contains("echo 0.3.0"), Posix.info(program + ".old") == nil,
                          Posix.info(caseItem + "/data/unpacked") == nil else { return 2 }
                    throw Cancel()
                }
                return T.text(program).contains("echo 0.9.0") ? 1 : 2
            }
        }
    }

    struct Cancel: Error {}
}
