import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

private typealias H = HTTPTests

/// Security review of the new routes (brief 29 item 3, SECURITY.md "Files"): whoever may write into a source
/// (network share, family) must not be able to get the server to deliver its own files through links, nor
/// overwrite a foreign file through `<file>.new`.
@Suite("Link targets in sources", .serialized, .timeLimit(.minutes(3)))
struct LinkTargetTests {
    /// A file link into the data directory does not get into the catalog on ingest, and with `linksAfterOutside: false`
    /// none leading out of all sources; a link into another source (library -> archive) always does. Since server session
    /// 62 the server otherwise follows links to the outside too (LinkRule.swift, LinkFolderTests).
    @Test func ingestOnlyLinksInSources() async throws {
        try await withTempDirectory { v in
            let archive = v + "/archive", library = v + "/library", outside = v + "/data", disk = v + "/disk"
            try writeFile(archive + "/gattaca/gattaca.img", [1, 2, 3])
            try writeFile(outside + "/secret.mkv", Array("key".utf8))
            try writeFile(disk + "/film.mkv", [4, 5])
            try FileManager.default.createDirectory(atPath: library, withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(atPath: library + "/Gattaca (1997).iso", withDestinationPath: archive + "/gattaca/gattaca.img")
            try FileManager.default.createSymbolicLink(atPath: library + "/Foreign (2000).mkv", withDestinationPath: outside + "/secret.mkv")
            try FileManager.default.createSymbolicLink(atPath: library + "/Relative (2001).mkv", withDestinationPath: "../data/secret.mkv")
            try FileManager.default.createSymbolicLink(atPath: library + "/Disk (2002).mkv", withDestinationPath: disk + "/film.mkv")
            let k = try Catalog(path: v + "/k.sqlite")
            k.linkLocked = [try #require(Posix.realPath(outside))]
            var e = try await k.ingest(Catalog.sources(off: [archive, library]))
            #expect(e.total == 3, "\(e)")
            var paths = try k.places().map(\.path).sorted()
            #expect(paths == ["Disk (2002).mkv", "Gattaca (1997).iso", "gattaca/gattaca.img"], "\(paths)")
            k.linksAfterOutside = false
            e = try await k.ingest(Catalog.sources(off: [archive, library]))
            #expect(e.total == 2, "\(e)")
            paths = try k.places().map(\.path).sorted()
            #expect(paths == ["Gattaca (1997).iso", "gattaca/gattaca.img"], "\(paths)")
        }
    }

    /// After the ingest a file is replaced by a link to the server's TLS key: stream,
    /// range and HEAD do not deliver it (404), and the observer does not have to run first for that.
    @Test func swappedFileIsNotDelivered() async throws {
        try await H.withServer { u in
            let q = u.base + "/source", key = u.base + "/tls/key.pem"
            #expect(FileManager.default.fileExists(atPath: key))
            let id = try #require(u.ids["klein.mkv"])
            #expect(try await H.curl(u, "/api/v2/files/\(id)/stream").status == 200)
            try FileManager.default.removeItem(atPath: q + "/klein.mkv")
            try FileManager.default.createSymbolicLink(atPath: q + "/klein.mkv", withDestinationPath: key)
            let a = try await H.curl(u, "/api/v2/files/\(id)/stream")
            #expect(a.status == 404, "Status \(a.status)")
            #expect(!String(decoding: a.body, as: UTF8.self).contains("PRIVATE KEY"))
            let r = try await H.curl(u, "/api/v2/files/\(id)/stream", ["-H", "Range: bytes=0-63"])
            #expect(r.status == 404 && !String(decoding: r.body, as: UTF8.self).contains("PRIVATE KEY"))
            // A link to a file inside the source itself stays allowed
            try FileManager.default.removeItem(atPath: q + "/klein.mkv")
            try writeFile(q + "/real/small-real.mkv", Array(repeating: 7, count: 100))
            try FileManager.default.createSymbolicLink(atPath: q + "/klein.mkv", withDestinationPath: q + "/real/small-real.mkv")
            #expect(try await H.curl(u, "/api/v2/files/\(id)/stream").status == 200)
        }
    }

    /// Check after opening (no window between looking and `open`): the open file really lies
    /// inside the source, otherwise `EACCES`.
    @Test func openChecksDenRealPlace() async throws {
        try await withTempDirectory { v in
            let q = v + "/source"
            try writeFile(q + "/a.mkv", [1])
            try writeFile(v + "/outside.mkv", [2])
            symlink(v + "/outside.mkv", q + "/b.mkv")
            let roots = [try #require(Posix.realPath(q))]
            let a = Posix.openWithin(q + "/a.mkv", roots)
            #expect(a.fd >= 0)
            if a.fd >= 0 { close(a.fd) }
            let b = Posix.openWithin(q + "/b.mkv", roots)
            #expect(b.fd == -1 && b.failure == EACCES)
            #expect(Posix.openWithin(q + "/missing.mkv", roots).failure == ENOENT)
            #expect(Posix.liesWithin("/a/bc", ["/a/b"]) == false && Posix.liesWithin("/a/b/c", ["/a/b"]))
        }
    }

    /// `<file>.new` as a link to a foreign file (token database): the atomic write of a sidecar
    /// neither empties nor overwrites it, but does write the sidecar.
    @Test func intermediateFileFollowsNoLink() async throws {
        try await withTempDirectory { v in
            let foreign = v + "/access.sqlite", target = v + "/source/film.mkv.cinevia.json"
            try writeFile(foreign, Array("untouched".utf8))
            try writeFile(v + "/source/film.mkv", [1])
            symlink(foreign, target + ".new")
            try Posix.writeAtomic(target, Array("{}".utf8))
            #expect(Posix.readFile(foreign, atMost: 100).map { String(decoding: $0, as: UTF8.self) } == "untouched")
            #expect(Posix.readFile(target, atMost: 100) == Array("{}".utf8))
            #expect(!Posix.isLink(target) && Posix.info(target + ".new", episodeLinks: false) == nil)
        }
    }

    /// Run 60 on the Pi: under systemd (`UMask=0027`) sidecars were created owned by the service user and group with
    /// mode 0640, which the owner of the movies cannot read. Sidecars and recognized subtitles take the group and read
    /// permissions of the media file.
    @Test func sidecarPermissionsLikeTheMediaFile() async throws {
        try await withTempDirectory { v in
            let movie = v + "/film.mkv"
            try writeFile(movie, [1])
            func mode(_ p: String) -> Int {
                var st = stat()
                return stat(p, &st) == 0 ? Int(st.st_mode & 0o777) : -1
            }
            #expect(chmod(movie, 0o604) == 0)
            try SidecarPerFile(file: .init(kind: .mkv, size: 1, paths: ["film.mkv"]), title: [], writtenAt: "2026-11-16T17:00:00Z")
                .writeFile(for: movie)
            #expect(mode(SidecarPerFile.path(for: movie)) == 0o604)
            #expect(chmod(movie, 0o640) == 0)
            try Posix.writeNew(v + "/film.de.ocr.vtt", Array("WEBVTT\n".utf8), like: movie)
            #expect(mode(v + "/film.de.ocr.vtt") == 0o640)
            // without a media file as before (mode 0644 under the process umask)
            try Posix.writeAtomic(v + "/without.json", [1], like: v + "/missing.mkv")
            #expect(mode(v + "/without.json") & 0o600 == 0o600)

        }
    }
}
