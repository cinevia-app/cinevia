import Foundation

/// Approval list for self-update (docs/operations.md, section "Update without manual work"): JSON at
/// `updateChannel`, per version the archives of the platforms with size, SHA-256 and Ed25519 signature.
/// The list itself is not signed; what is signed per archive is the message from `message(...)`, which binds
/// version, platform, checksum and size. So an archive can neither be renamed nor passed off as another
/// version.
///
/// ```json
/// {"format": 1, "approvals": [{"version": "0.3.1", "date": "2026-11-20", "hint": "...",
///   "archive": [{"platform": "linux-aarch64", "url": "https://.../cinevia-0.3.1-linux-aarch64.tar.gz",
///                "sha256": "<64 hex>", "size": 51234567, "signature": "<base64, 64 bytes>"}]}]}
/// ```
enum ApprovalList {
    struct Listing: Codable, Equatable {
        var format: Int
        var approvals: [Entry]
    }

    struct Entry: Codable, Equatable {
        var version: String
        var date: String?
        var hint: String?
        var archive: [Archive]
    }

    struct Archive: Codable, Equatable, Sendable {
        var platform: String
        var url: String
        var sha256: String
        var size: Int
        var signature: String
    }

    /// Maximum size of the list and of an archive.
    static let listAtMost = 1 << 20
    static let archiveAtMost = 512 << 20

    /// Trusted keys (Ed25519, public). Two, so that a rotation works without a break: approvals
    /// are signed with the first; the second is kept ready in separate storage. Rotation: ship a version with
    /// the second in first place and a new second (signed with the old first), after that
    /// sign only with the second. The secret keys are not in the repo (docs/offen.md).
    static let key: [[UInt8]] = Probe.value("CINEVIA_PROBE_KEY").map { $0.split(separator: ",").compactMap { base64(String($0)) } } ?? [
        base64("fEM56OpbDkBuAK4pq9jOuwwS+/b2VcdildiGiDxnFVo=")!,
        base64("rBDR5Ag5bhkmqQ7UaSjo+jkyXiRQm+EtgXS5haqjXAI=")!,
    ]

    /// Archive name per platform: `cinevia-<version>-<platform>.tar.gz` (scripts/build-linux.sh).
    static var platform: String {
        if let p = Probe.value("CINEVIA_PROBE_PLATFORM") { return p }
        #if os(Linux)
        let system = "linux"
        #elseif os(macOS)
        let system = "macos"
        #else
        let system = "other"
        #endif
        #if arch(arm64)
        return system + "-aarch64"
        #elseif arch(x86_64)
        return system + "-x86_64"
        #else
        return system + "-other"
        #endif
    }

    /// First line of the signed text; lists of servers before 2.0 sign `LegacyV1.approvalMessagePrefix`.
    static let messagePrefix = "cinevia-approval 1"

    static func message(version: String, platform: String, sha256: String, size: Int, prefix: String = messagePrefix) -> [UInt8] {
        Array("\(prefix)\n\(version)\n\(platform)\n\(sha256.lowercased())\n\(size)\n".utf8)
    }

    /// Valid with the current signed text or with the one of servers before 2.0 (same keys, same binding).
    static func signatureValid(_ a: Archive, version: String, key: [[UInt8]]) -> Bool {
        guard let s = base64(a.signature), s.count == 64 else { return false }
        return [messagePrefix, LegacyV1.approvalMessagePrefix].contains { p in
            let n = message(version: version, platform: a.platform, sha256: a.sha256, size: a.size, prefix: p)
            return key.contains { Ed25519.check(signature: s, message: n, key: $0) }
        }
    }

    /// Signs `a`; `prefix: LegacyV1.approvalMessagePrefix` for the list of servers before 2.0.
    static func sign(_ a: inout Archive, version: String, seed: [UInt8], prefix: String = messagePrefix) {
        let n = message(version: version, platform: a.platform, sha256: a.sha256, size: a.size, prefix: prefix)
        a.signature = Data(Ed25519.sign(n, seed: seed)).base64EncodedString()
    }

    enum Problem: Error, Equatable { case format(String) }

    /// Reads the list and picks the highest version above `current` with an archive for `platform`
    /// (fields checked, signature not yet). `nil`: nothing newer.
    static func newest(_ data: [UInt8], current: String, platform: String) throws -> (Entry, Archive)? {
        let l: Listing
        do { l = try JSONDecoder().decode(Listing.self, from: Data(LegacyV1.approvalList(data))) } catch { throw Problem.format("not approval list JSON: \(error)") }
        guard l.format == 1 else { throw Problem.format("format \(l.format) unknown") }
        var best: (Entry, Archive)?
        for e in l.approvals where Version.valid(e.version) && Version.new(e.version, asValue: current) {
            guard let a = e.archive.first(where: { $0.platform == platform }) else { continue }
            if let b = best, !Version.new(e.version, asValue: b.0.version) { continue }
            guard a.sha256.utf8.count == 64, a.sha256.utf8.allSatisfy(isHex), (1...archiveAtMost).contains(a.size),
                  urlValid(a.url) else {
                throw Problem.format("archive \(e.version) \(platform): fields invalid")
            }
            // What the server shows (`/server`, web client, log) stays short and without control characters.
            var item = e
            item.hint = e.hint.map(shorten)
            item.date = e.date.flatMap { dateValid($0) ? $0 : nil }
            best = (item, a)
        }
        return best
    }

    static func base64(_ s: String) -> [UInt8]? { Data(base64Encoded: s).map { Array($0) } }

    static let hintAtMost = 500
    static let urlAtMost = 2048

    private static func isHex(_ c: UInt8) -> Bool { (48...57).contains(c) || (97...102).contains(c) || (65...70).contains(c) }

    /// `http(s)://`, at most 2048 bytes, only visible ASCII (no spaces or control characters).
    static func urlValid(_ u: String) -> Bool {
        (u.hasPrefix("https://") || u.hasPrefix("http://")) && u.utf8.count <= urlAtMost && u.utf8.allSatisfy { (33...126).contains($0) }
    }

    /// `YYYY-MM-DD`.
    static func dateValid(_ d: String) -> Bool {
        let b = Array(d.utf8)
        return b.count == 10 && b[4] == 45 && b[7] == 45 && [0, 1, 2, 3, 5, 6, 8, 9].allSatisfy { (48...57).contains(b[$0]) }
    }

    /// Strips control characters, at most `hintAtMost` characters.
    static func shorten(_ s: String) -> String {
        let without = String(String.UnicodeScalarView(s.unicodeScalars.map { $0.properties.generalCategory == .control ? " " : $0 }))
        return without.count > hintAtMost ? String(without.prefix(hintAtMost - 1)) + "…" : without
    }
}

extension Version {
    /// `1.2.3` or `1.2.3-rc.1` (SemVer without build part).
    static func valid(_ v: String) -> Bool { v.utf8.count <= 64 && parts(v) != nil }

    /// ASCII only: core of three numbers without leading zero (at most 9 digits), pre-release part of letters and
    /// digits. No `+1`, no digits of other scripts: the version ends up in file names and in the `hint` command.
    private static func parts(_ v: String) -> (core: [Int], before: [Substring])? {
        guard v.utf8.count <= 64 else { return nil }
        func digits(_ t: Substring) -> Bool { !t.isEmpty && t.utf8.count <= 9 && t.utf8.allSatisfy { (48...57).contains($0) } && (t == "0" || t.first != "0") }
        let s = v.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        let kt = s[0].split(separator: ".", omittingEmptySubsequences: false)
        guard kt.count == 3, kt.allSatisfy(digits) else { return nil }
        let before = s.count > 1 ? s[1].split(separator: ".", omittingEmptySubsequences: false) : []
        guard s.count == 1 || (!before.isEmpty && before.allSatisfy { t in
            !t.isEmpty && t.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) }
                && (!t.utf8.allSatisfy { (48...57).contains($0) } || digits(t))
        }) else { return nil }
        return (kt.map { Int($0)! }, before)
    }

    /// SemVer precedence: `a > b`? Pre-releases come before the version itself (`0.4.0-rc.1 < 0.4.0`).
    static func new(_ a: String, asValue b: String) -> Bool {
        guard let x = parts(a) else { return false }
        guard let y = parts(b) else { return true }
        if x.core != y.core { return x.core.lexicographicallyPrecedes(y.core) == false }
        if x.before.isEmpty || y.before.isEmpty { return x.before.isEmpty && !y.before.isEmpty }
        for (p, q) in zip(x.before, y.before) where p != q {
            switch (Int(p), Int(q)) {
            case let (m?, n?): return m > n
            case (nil, _?): return true
            case (_?, nil): return false
            default: return p > q
            }
        }
        return x.before.count > y.before.count
    }
}
