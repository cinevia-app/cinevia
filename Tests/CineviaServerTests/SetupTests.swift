import Foundation
import NIOHTTP1
import Testing
import CineviaProtocol
@testable import cinevia_server

/// Setup without a command line (server session 31): `setup` in `/server` and `/health`,
/// `POST /setup`, `GET /setup/drives`, `POST`/`DELETE /sources`, `GET /pairing`.
@Suite("Setup", .serialized, .timeLimit(.minutes(3)))
struct SetupTests {
    @Test func localNetwork() {
        for a in ["127.0.0.1", "10.1.2.3", "172.16.0.1", "172.31.255.255", "192.168.178.148", "169.254.1.1", "::1",
                  "fe80::1%eth0", "fd12:3456::1", "fc00::5", "::ffff:192.168.1.2", "::FFFF:10.0.0.1"] {
            #expect(LocalNetwork.contains(a), "\(a)")
        }
        for a in ["8.8.8.8", "172.32.0.1", "172.15.0.1", "192.169.0.1", "100.64.0.1", "2001:db8::1", "::ffff:8.8.8.8",
                  "", "unknown", "1.2.3", "300.1.1.1", "fe00::1"] {
            #expect(!LocalNetwork.contains(a), "\(a)")
        }
    }

    @Test func drivesAndSuggestions() async throws {
        try await withTempDirectory { v in
            let disk = v + "/disk"
            for d in ["Movies/a.mkv", "Movies/b.ISO", "Movies/New/c.mp4", "Shows/S1/e1.mkv", "Shows/S1/e2.mkv",
                      "Shows/S2/e1.m2ts", ".hidden/x.mkv", "Music/song.mp3", "lost+found/y.mkv",
                      "Disc/VIDEO_TS/VTS_01_1.VOB", "Deep/1/2/3/4/too-deep.mkv"] {
                try writeFile(disk + "/" + d, [1])
            }
            let z = DriveSearch.search(disk)
            // Disc counts once (folder VIDEO_TS), the VOB inside lies below the depth limit
            #expect(z[disk] == 7 && z[disk + "/Movies"] == 3 && z[disk + "/Movies/New"] == 1)
            #expect(z[disk + "/Shows"] == 3 && z[disk + "/Shows/S1"] == 2 && z[disk + "/Disc"] == 1)
            #expect(z[disk + "/.hidden"] == nil && z[disk + "/Music"] == nil && z[disk + "/Deep"] == nil)
            let vs = DriveSearch.suggest(disk, z)
            #expect(vs.first?.path == disk && vs.first?.videos == 7)
            #expect(vs.map(\.path).prefix(3) == [disk, disk + "/Movies", disk + "/Shows"])
            // Disc, like VIDEO_TS above it, has nothing twice; a subfolder with as many as its parent folder is dropped
            #expect(vs.count <= DriveSearch.atMostSuggestions)
            #expect(DriveSearch.suggest(disk + "/empty", [:]).isEmpty)
            let onlyUnder = DriveSearch.suggest("/w", ["/w": 4, "/w/a": 4, "/w/a/b": 4, "/w/c": 0])
            #expect(onlyUnder.map(\.path) == ["/w", "/w/a"])

            // Mount points: system and pseudo file systems are dropped, disks and network drives stay
            let mountinfo = """
                22 1 179:2 / / rw,noatime shared:1 - ext4 /dev/mmcblk0p2 rw
                23 22 179:1 / /boot/firmware rw,relatime shared:2 - vfat /dev/mmcblk0p1 rw
                24 22 0:5 / /proc rw - proc proc rw
                25 22 0:20 / /run rw - tmpfs tmpfs rw
                26 22 8:1 / /media/pi/Movies\\040Disk rw - exfat /dev/sda1 rw
                27 22 8:17 / /mnt/raid rw - ext4 /dev/md0 rw
                28 22 0:40 / /srv/nas rw - nfs4 nas:/movies rw
                29 22 0:41 / /var/lib/docker/overlay2/x rw - overlay overlay rw
                30 22 8:33 / /home/pi/usb rw - ext4 /dev/sdc1 rw
                """
            let e = Drive.mountinfo(mountinfo)
            let question = e.filter { DriveSearch.comesInQuestion($0.point, type: $0.type) }.map(\.point)
            #expect(question == ["/media/pi/Movies Disk", "/mnt/raid", "/srv/nas"])
            let l = DriveSearch.drives(mounts: [("/", "ext4"), ("/proc", "proc")], searchPlaces: [disk, v + "/missing"],
                                             isSource: { $0.hasPrefix(disk + "/Movies") })
            #expect(l.count == 1 && l[0].path == disk && l[0].filesystem == "folder" && !l[0].isSource)
            #expect((l[0].size ?? 0) > 0 && (l[0].freeSpace ?? -1) >= 0)
            #expect(l[0].suggestions.first { $0.path == disk + "/Movies" }?.isSource == true)
        }
    }

    @Test func firstPairingDespiteConverterToken() async throws {
        try await withTempDirectory { v in
            let z = try AccessGrant(path: v + "/access.sqlite")
            #expect(try !z.setUp(now: 100))
            _ = try z.create(name: "Converter pi", permissions: [.read, .play, .convert], now: 100)
            #expect(try !z.setUp(now: 100))
            let g = try z.deviceCreate(name: "TV", kind: "tv", platform: "tvos", client: "", now: 100)
            let (t, _, first) = try z.createAfterPairing(name: "TV", device: g.number, now: 100)
            #expect(first && t.permissions.contains(.manage))
            #expect(try z.setUp(now: 100))
            let (t2, _, first2) = try z.createAfterPairing(name: "TV2", device: g.number, now: 101)
            #expect(!first2 && !t2.permissions.contains(.manage))
            #expect(try z.setUp(name: "Browser", now: 102) == nil)
            // An expired token with manage does not count
            let z2 = try AccessGrant(path: v + "/access2.sqlite")
            _ = try z2.create(name: "old", permissions: [.manage], validUntil: 50, now: 10)
            #expect(try !z2.setUp(now: 100))
            let new = try #require(try z2.setUp(name: "Browser", now: 100))
            #expect(new.0.permissions == Permission.ordered(AccessGrant.permissionsSetup) && new.0.device == nil && new.0.validUntil == nil)
        }
    }

    static func json(_ s: String) -> [String] { ["-H", "Content-Type: application/json", "--data", s] }

    @Test func setUpDrivesAndSources() async throws {
        let diskBox = Box<String>()
        try await HTTPTests.withServer(adjust: { d, v in
            // Without a token with manage: revoke the test token, create one only for the converter
            for t in try d.access.tokens() { _ = try d.access.revoke(number: t.number) }
            _ = try d.access.create(name: "Converter", permissions: [.read, .play, .convert], now: Posix.now)
            let disk = v + "/disk"
            try writeFile(disk + "/Movies/a.mkv", [1])
            try writeFile(disk + "/Movies/b.mkv", [1])
            diskBox.value = disk
            try FileManager.default.createDirectory(atPath: v + "/data", withIntermediateDirectories: true)
            let management = SourceManagement(configured: [v + "/source"], dataDirectory: v + "/data")
            let catalog = d.catalog
            management.onChange { all, _ in catalog.sourcesSet(all) }
            catalog.sourcesSet(management.sources)
            d.sourceManagement = management
            d.setupSearchPlaces = [disk]
        }) { u in
            let disk = try #require(diskBox.value)
            let d = HTTPTests.decoder
            var s = try d.decode(ServerDetails.self, from: Data(try await HTTPTests.curl(u, "/api/v2/server", register: false).body))
            #expect(s.setup == .open)
            var g = try d.decode(Health.self, from: Data(try await HTTPTests.curl(u, "/api/v2/health", register: false).body))
            #expect(g.setup == .open)

            #expect(try await HTTPTests.curl(u, "/api/v2/setup", Self.json("{}"), register: false).status == 400)
            #expect(try await HTTPTests.curl(u, "/api/v2/setup", Self.json(#"{"name":"  "}"#), register: false).status == 400)
            let a = try await HTTPTests.curl(u, "/api/v2/setup", Self.json(#"{"name":"Browser"}"#), register: false)
            #expect(a.status == 201)
            let e = try d.decode(SetupResult.self, from: Data(a.body))
            #expect(e.token.hasPrefix("mh1_") && e.name == "Browser" && e.permissions.contains(.manage) && !e.permissions.contains(.convert))
            #expect(e.keyFingerprint == u.pin)
            let second = try await HTTPTests.curl(u, "/api/v2/setup", Self.json(#"{"name":"Another one"}"#), register: false)
            #expect(second.status == 409 && String(decoding: second.body, as: UTF8.self).contains("already_set_up"))
            s = try d.decode(ServerDetails.self, from: Data(try await HTTPTests.curl(u, "/api/v2/server", register: false).body))
            g = try d.decode(Health.self, from: Data(try await HTTPTests.curl(u, "/api/v2/health", register: false).body))
            #expect(s.setup == .done && g.setup == .done)
            #expect(u.transcript.all.contains { $0.contains("Setup: first management access") })

            let with = ["-H", "Authorization: Bearer \(e.token)"]
            #expect(try await HTTPTests.curl(u, "/api/v2/setup/drives", register: false).status == 401)
            var lw = try d.decode(Drives.self, from: Data(try await HTTPTests.curl(u, "/api/v2/setup/drives", with, register: false).body))
            let item = try #require(lw.items.first { $0.path == disk })
            #expect(item.suggestions.map(\.path) == [disk, disk + "/Movies"] && item.suggestions.allSatisfy { !$0.isSource })

            // Add a source, error cases
            var r = try await HTTPTests.curl(u, "/api/v2/sources", with + Self.json(#"{"path":"relative/folder"}"#), register: false)
            #expect(r.status == 400 && String(decoding: r.body, as: UTF8.self).contains("path_absolute"))
            r = try await HTTPTests.curl(u, "/api/v2/sources", with + Self.json(#"{"path":"\#(disk)/does-not-exist"}"#), register: false)
            #expect(r.status == 400 && String(decoding: r.body, as: UTF8.self).contains("no_folder"))
            // Never the root, system folders, the data directory or folders above it (links there would otherwise be "in a source")
            for locked in ["/", "/etc", "/usr/bin", u.base + "/data", u.base] {
                r = try await HTTPTests.curl(u, "/api/v2/sources", with + Self.json(#"{"path":"\#(locked)"}"#), register: false)
                #expect(r.status == 400 && String(decoding: r.body, as: UTF8.self).contains("source_locked"), "\(locked): \(r.status)")
            }
            r = try await HTTPTests.curl(u, "/api/v2/sources", with + Self.json(#"{"path":"\#(disk)/Movies/"}"#), register: false)
            #expect(r.status == 201 && r.header["location"] == "/api/v2/sources/qu-Movies")
            let q = try d.decode(CineviaProtocol.Source.self, from: Data(r.body))
            #expect(q.id == "qu-Movies" && q.root == disk + "/Movies" && q.removable == true)
            r = try await HTTPTests.curl(u, "/api/v2/sources", with + Self.json(#"{"path":"\#(disk)"}"#), register: false)
            #expect(r.status == 409 && String(decoding: r.body, as: UTF8.self).contains("source_overlap"))
            // Without manage: 403 (test token with read)
            let (_, reader) = try u.services.access.create(name: "Reader", permissions: [.read], now: Posix.now)
            #expect(try await HTTPTests.curl(u, "/api/v2/sources", ["-H", "Authorization: Bearer \(reader)"] + Self.json(#"{"path":"/tmp"}"#), register: false).status == 403)

            let list = try d.decode(Listing<CineviaProtocol.Source>.self, from: Data(try await HTTPTests.curl(u, "/api/v2/sources", with, register: false).body))
            #expect(list.items.map(\.id) == ["qu-source", "qu-Movies"])
            #expect(list.items.map { $0.removable ?? false } == [false, true])
            lw = try d.decode(Drives.self, from: Data(try await HTTPTests.curl(u, "/api/v2/setup/drives", with, register: false).body))
            #expect(lw.items.first { $0.path == disk }?.suggestions.first { $0.path == disk + "/Movies" }?.isSource == true)
            #expect(SourceManagement.readFile(u.base + "/data/sources.json") == [disk + "/Movies"])

            // Remove: only the added one
            r = try await HTTPTests.curl(u, "/api/v2/sources/qu-source", with + ["-X", "DELETE"], register: false)
            #expect(r.status == 409 && String(decoding: r.body, as: UTF8.self).contains("source_fixed"))
            #expect(try await HTTPTests.curl(u, "/api/v2/sources/qu-doesnotexist", with + ["-X", "DELETE"], register: false).status == 404)
            #expect(try await HTTPTests.curl(u, "/api/v2/sources/qu-Movies", with + ["-X", "DELETE"], register: false).status == 204)
            #expect(SourceManagement.readFile(u.base + "/data/sources.json") == [])
            #expect(u.services.catalog.sourcesPaths() == [u.base + "/source"])
        }
    }

    /// A damaged `sources.json` is not "no sources": the sources come back from the catalog, their titles stay, the
    /// damaged file is kept as a copy before the first change writes a new one.
    @Test func damagedSourcesFileIsReported() async throws {
        try await withTempDirectory { v in
            let data = v + "/data", file = data + "/sources.json"
            for n in ["one", "two", "three"] { try writeFile(v + "/\(n)/Film \(n).mkv", Array(n.utf8)) }
            try FileManager.default.createDirectory(atPath: data, withIntermediateDirectories: true)
            let k = try Catalog(path: data + "/catalog.sqlite")
            k.sidecarsOn = false
            let first = SourceManagement(configured: [], dataDirectory: data)
            _ = try first.add(v + "/one")
            _ = try first.add(v + "/two")
            try await k.ingest(first.sources)
            let ids = try k.variantIds()
            #expect(ids.count == 2)

            let damaged = Array(try Data(contentsOf: URL(fileURLWithPath: file)).dropLast(20))
            try writeFile(file, damaged)
            let m = SourceManagement(configured: [], dataDirectory: data)
            #expect(m.damaged && m.sources.isEmpty)
            #expect(m.recover(try k.knownSources()) == [v + "/one", v + "/two"])   // as in `serve`
            try await k.ingest(m.sources)
            #expect(try k.variantIds() == ids && k.count == 2)
            #expect(try Array(Data(contentsOf: URL(fileURLWithPath: file))) == damaged)   // reading alone changes nothing

            _ = try m.add(v + "/three")
            #expect(SourceManagement.readFile(file) == [v + "/one", v + "/two", v + "/three"])
            #expect(try Array(Data(contentsOf: URL(fileURLWithPath: file + ".damaged"))) == damaged)
            #expect(!SourceManagement(configured: [], dataDirectory: data).damaged)
            #expect(!SourceManagement(configured: [], dataDirectory: v + "/one").damaged)   // no file at all
        }
    }

    @Test func waitingPairingsWithCode() async throws {
        try await HTTPTests.withServer { u in
            let p = try await HTTPTests.curl(u, "/api/v2/pairing", Self.json(#"{"device_name":"Living Room","device_kind":"tv","platform":"tvos"}"#), register: false)
            #expect(p.status == 201)
            let v = try HTTPTests.decoder.decode(PairingProcess.self, from: Data(p.body))
            #expect(try await HTTPTests.curl(u, "/api/v2/pairing", register: false).status == 401)
            let w = try HTTPTests.decoder.decode(Listing<PairingWaiting>.self, from: Data(try await HTTPTests.curl(u, "/api/v2/pairing").body))
            let code = try #require(u.services.pairings.flow(v.id, now: Posix.now)?.code)
            #expect(w.items.map(\.id) == [v.id] && w.items[0].code == code && w.items[0].deviceKind == .tv)
            #expect(w.items[0].platform == "tvos" && w.items[0].deviceName == "Living Room")
            _ = try await HTTPTests.curl(u, "/api/v2/pairing/\(v.id)/confirm", Self.json(#"{"code":"\#(code)"}"#), register: false)
            let afterwards = try HTTPTests.decoder.decode(Listing<PairingWaiting>.self, from: Data(try await HTTPTests.curl(u, "/api/v2/pairing").body))
            #expect(afterwards.items.isEmpty)
        }
    }

    @Test func forwardedAddresses() {
        func header(_ h: [(String, String)]) -> (header: HTTPRequestHead, Int) {
            (HTTPRequestHead(version: .http1_1, method: .POST, uri: "/api/v2/setup", headers: HTTPHeaders(h)), 0)
        }
        #expect(RequestHandler.fromLocalNetwork("127.0.0.1", header([]).header))
        #expect(!RequestHandler.fromLocalNetwork("8.8.8.8", header([]).header))
        #expect(!RequestHandler.fromLocalNetwork("127.0.0.1", header([("X-Forwarded-For", "203.0.113.9, 127.0.0.1")]).header))
        #expect(RequestHandler.fromLocalNetwork("127.0.0.1", header([("X-Forwarded-For", "192.168.1.20")]).header))
        #expect(!RequestHandler.fromLocalNetwork("127.0.0.1", header([("Forwarded", "for=\"[2001:db8::1]\";proto=https")]).header))
        #expect(RequestHandler.fromLocalNetwork("::1", header([("Forwarded", "for=10.0.0.2")]).header))
    }
}

/// A value out of a closure (Sendable for the tests).

final class Box<T: Sendable>: @unchecked Sendable {
    var value: T?
}
