import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

private typealias T = UpdateTests

/// Security review of the self-update (brief 29 item 3, SECURITY.md "Self-update"): what a
/// malicious release list or a malicious channel can achieve without having a signing key.
@Suite("Self-update: malicious list and malicious archive", .timeLimit(.minutes(3)))
struct UpdateSecurityTests {
    /// Versions only in ASCII, without sign and leading zeros: they end up in file names and in the command
    /// of the hint (path `manual`).
    @Test func versionsStrict() {
        for v in ["+1.0.0", "1.+0.0", "01.2.3", "0.03.0", "0.3.0-rc.01", "0.\u{0663}.0", "0.3.0-r\u{00FC}c", "1234567890.0.0",
                  "0.3.0-rc.1/../x", "0.3.0 ", " 0.3.0", "0.3.0-rc.1;rm", "0.3.0\n", "0.3.0-" + String(repeating: "a", count: 60)] {
            #expect(!Version.valid(v), "\(v)")
            #expect(!Version.new(v, asValue: "0.3.0"), "\(v)")
        }
        for v in ["0.3.0", "10.20.30", "0.3.0-rc.1", "1.0.0-alpha.beta.1", "0.0.0", "999999999.0.0"] { #expect(Version.valid(v), "\(v)") }
    }

    /// Hint short and without control characters, date only `YYYY-MM-DD`; an address with whitespace or control characters
    /// and a checksum with non-ASCII digits make the list invalid.
    @Test func fieldsOfTheList() throws {
        let x = [UInt8](repeating: 1, count: 10)
        let long = String(repeating: "\u{00C4}", count: 2000) + "\u{1B}[31m\nsecond line"
        var l = T.list([.init(version: "0.4.0", date: "tomorrow", hint: long, archive: [T.archive("0.4.0", "https://a/4", x)])])
        let n = try #require(try ApprovalList.newest(l, current: "0.3.0", platform: T.pl))
        #expect(n.0.date == nil)
        #expect(n.0.hint.map { $0.count <= ApprovalList.hintAtMost } == true)
        #expect(n.0.hint?.unicodeScalars.contains { $0.properties.generalCategory == .control } == false)
        #expect(ApprovalList.signatureValid(n.1, version: "0.4.0", key: [T.key]))
        for url in ["https://a/x y", "https://a/\u{7F}", "file:///etc/passwd", "https://a/" + String(repeating: "x", count: 3000), "https://\u{00E4}/"] {
            l = T.list([.init(version: "0.4.0", archive: [T.archive("0.4.0", url, x)])])
            #expect(throws: ApprovalList.Problem.self, "\(url)") { try ApprovalList.newest(l, current: "0.3.0", platform: T.pl) }
        }
        var a = T.archive("0.4.0", "https://a/4", x)
        a.sha256 = String(repeating: "\u{FF10}", count: 64)  // fullwidth zero: isHexDigit, but not ASCII
        l = T.list([.init(version: "0.4.0", archive: [a])])
        #expect(throws: ApprovalList.Problem.self) { try ApprovalList.newest(l, current: "0.3.0", platform: T.pl) }
    }

    /// Channel (not signed) points to an archive that is larger than the signed size: abort after
    /// the signed size, not only after 512 MiB; nothing is left behind, nothing is swapped.
    @Test func loadNotOverTheSignedSize() async throws {
        try await T.withRun(archive: { try T.buildArchive("0.9.0", in: $0) },
                            item: { url, content in T.archive("0.9.0", url, Array(content.prefix(100))) }) { l in
            _ = await l.a.check()
            let (_, t) = try l.a.install(version: "0.9.0", from: "tok-1")
            await t.value
            let e = l.a.snapshot
            #expect(e.state == .failed && e.reason == .loadCanceled, "\(e)")
            #expect(e.detail?.contains("100 bytes") == true, "\(e.detail ?? "")")
            #expect(T.text(l.program).contains("echo 0.3.0") && Posix.info(l.program + ".old") == nil)
            #expect(Posix.items(l.folder).allSatisfy { !$0.hasSuffix(".tar.gz") }, "\(Posix.items(l.folder))")
        }
    }

    /// A (signed) archive with a link inside is not installed.
    @Test func archiveWithLinkIsNotInstalled() async throws {
        try await T.withRun(archive: { v in
            _ = try T.buildArchive("0.9.0", in: v)
            let up = v + "/build/\(Product.identifier)-0.9.0-\(T.pl)"
            symlink("/etc/hosts", up + "/web/hosts")
            let t = try Updater.run("/usr/bin/tar", ["-czf", v + "/archive.tar.gz", "-C", v + "/build", "\(Product.identifier)-0.9.0-\(T.pl)"])
            #expect(t.status == 0)
            return try #require(Posix.readFile(v + "/archive.tar.gz", atMost: 1 << 24))
        }) { l in
            _ = await l.a.check()
            let (_, t) = try l.a.install(version: "0.9.0", from: "tok-1")
            await t.value
            let e = l.a.snapshot
            #expect(e.state == .failed && e.reason == .approvalInvalid && e.detail?.contains("web/hosts") == true, "\(e)")
            #expect(T.text(l.program).contains("echo 0.3.0") && T.text(l.web + "/index.html") == "old")
        }
    }
}
