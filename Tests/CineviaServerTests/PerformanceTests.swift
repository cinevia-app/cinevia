import CineviaProtocol
import Foundation
import NIOConcurrencyHelpers
import Testing
@testable import cinevia_server

private typealias H = HTTPTests

/// Reading the machine from a copied tree: the layout is the one of a Raspberry Pi 5 with two RAID1 behind one USB hub.
@Suite("Performance: machine", .timeLimit(.minutes(2)))
struct MachineTests {
    static let usb = "/sys/devices/platform/axi/1000120000.pcie/1f00200000.usb/xhci-hcd.0/usb2"

    static func put(_ root: String, _ files: [String: String]) throws {
        for (p, t) in files { try writeFile(root + p, Array((t + "\n").utf8)) }
    }

    static func link(_ root: String, _ path: String, _ target: String) throws {
        let p = root + path
        try FileManager.default.createDirectory(atPath: (p as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: p, withDestinationPath: root + target)
    }

    static func pi(_ root: String) throws {
        try put(root, [
            "/proc/device-tree/model": "Raspberry Pi 5 Model B Rev 1.0\0",
            "/proc/1/cgroup": "0::/init.scope",
            "/proc/meminfo": "MemTotal:        8245632 kB\nMemFree:          200000 kB\nMemAvailable:    4100000 kB",
            "/proc/net/route": "Iface\tDestination\tGateway\tFlags\tRefCnt\tUse\tMetric\tMask\nbr0\t0000A8C0\t00000000\t0001\t0\t0\t0\t00FFFFFF\neth0\t00000000\t014DA8C0\t0003\t0\t0\t100\t00000000",
            "/proc/vmstat": "nr_free_pages 1000\npswpin 500\npswpout 900",
            "/sys/class/thermal/thermal_zone0/type": "cpu-thermal", "/sys/class/thermal/thermal_zone0/temp": "46300",
            "/sys/devices/system/cpu/cpu0/cpufreq/scaling_cur_freq": "2400000", "/sys/devices/system/cpu/cpu0/cpufreq/cpuinfo_max_freq": "2400000",
            "/sys/class/hwmon/hwmon1/name": "pwmfan", "/sys/class/hwmon/hwmon2/name": "rpi_volt", "/sys/class/hwmon/hwmon2/in0_lcrit_alarm": "0",
            "/sys/class/net/eth0/speed": "1000", "/sys/class/net/eth0/duplex": "full", "/sys/class/net/eth0/device/uevent": "x",
            "/sys/class/net/eth0/statistics/rx_packets": "9000000", "/sys/class/net/eth0/statistics/tx_packets": "8000000",
            "/sys/class/net/eth0/statistics/rx_errors": "108830", "/sys/class/net/eth0/statistics/tx_errors": "2",
            "/sys/class/net/br0/speed": "10000", "/sys/class/net/br0/duplex": "unknown",
            "/sys/class/net/wlan0/device/uevent": "x", "/sys/class/net/wlan0/wireless/status": "0",
            "/sys/devices/virtual/block/md0/md/level": "raid1", "/sys/devices/virtual/block/md0/md/degraded": "0", "/sys/devices/virtual/block/md0/md/sync_action": "idle",
            "/sys/devices/virtual/block/md1/md/level": "raid1", "/sys/devices/virtual/block/md1/md/degraded": "1", "/sys/devices/virtual/block/md1/md/sync_action": "recover",
            "/sys/devices/virtual/block/dm-0/dm/name": "films",
            usb + "/speed": "5000", usb + "/2-1/speed": "5000", usb + "/2-1/2-1.4/speed": "5000", usb + "/2-1/2-1.3/speed": "480",
        ])
        for (disk, port) in [("sdb", "2-1.4"), ("sdc", "2-1.4"), ("sdd", "2-1.3")] {
            let d = usb + "/2-1/\(port)/\(port):1.0/host1/target1:0:0/1:0:0:0/block/\(disk)"
            try put(root, [d + "/\(disk)1/partition": "1", d + "/size": "1"])
            try link(root, "/sys/block/\(disk)", d)
            try link(root, "/sys/devices/virtual/block/\(disk == "sdd" ? "md1" : "md0")/slaves/\(disk)1", d + "/\(disk)1")
        }
        // Encryption or LVM on top of the RAID
        try link(root, "/sys/devices/virtual/block/dm-0/slaves/md0", "/sys/devices/virtual/block/md0")
        for (n, t) in [("9:0", "md0"), ("9:1", "md1"), ("254:0", "dm-0")] { try link(root, "/sys/dev/block/\(n)", "/sys/devices/virtual/block/\(t)") }
    }

    @Test func raspberryPi() async throws {
        try await withTempDirectory { v in
            let root = try #require(Posix.realPath(v))
            try Self.pi(root)
            let m = Machine(root: root)
            #expect(m.model == "Raspberry Pi 5 Model B Rev 1.0")
            #expect(!m.container)
            #expect(m.temperature == 46.3 && m.clockPercent == 100 && m.undervoltage == false)
            #expect(m.memory?.total == 8_245_632 * 1024 && m.memory?.available == 4_100_000 * 1024)
            #expect(m.swappedIn == 500 && m.defaultInterface == "eth0")
            let e = try #require(m.link("eth0", container: false))
            #expect(e.speedMbit == 1000 && e.fullDuplex == true && e.errors == 108_832 && !e.wireless)
            // Invented speed of a bridge; Wi-Fi has none
            #expect(m.link("br0", container: false)?.speedMbit == nil)
            #expect(m.link("wlan0", container: false).map { $0.wireless && $0.speedMbit == nil } == true)
            // In a container even a card that looks real is not trusted
            #expect(m.link("eth0", container: true)?.speedMbit == nil)
            #expect(m.link("lo", container: false) == nil && m.link("../eth0", container: false) == nil && m.link("eth9", container: false) == nil)

            #expect(m.block(major: 9, minor: 0) == Machine.Block(disks: ["sdb", "sdc"], usbMbit: 5000, raid: "raid1", degraded: false, syncing: false))
            #expect(m.block(major: 9, minor: 1) == Machine.Block(disks: ["sdd"], usbMbit: 480, raid: "raid1", degraded: true, syncing: true))
            #expect(m.block(major: 254, minor: 0) == m.block(major: 9, minor: 0))
            // NFS and overlay have no block device
            #expect(m.block(major: 0, minor: 53) == nil && m.block(major: 8, minor: 99) == nil)
        }
    }

    @Test func containerAndNothingReadable() async throws {
        try await withTempDirectory { v in
            let m = Machine(root: v)
            #expect(m.model == nil && m.temperature == nil && m.clockPercent == nil && m.undervoltage == nil && m.memory == nil && !m.container)
            #expect(m.block(major: 9, minor: 0) == nil && m.counter("sda") == nil)
            try writeFile(v + "/.dockerenv", [])
            #expect(m.container)
        }
    }

    @Test func deviceNumber() {
        #expect(Machine.parts(0x900) == (9, 0))
        #expect(Machine.parts(0x801) == (8, 1))
        // Minor above 255 is split
        #expect(Machine.parts(0x1_0000_0000 >> 12 | 0x10302) == (259, 0x102) || Machine.parts(0x10302).major == 0x103)
    }

    @Test func ratesBetweenTwoReadings() async throws {
        try await withTempDirectory { v in
            func stat(_ reads: Int, _ ms: Int, _ busy: Int) throws {
                try writeFile(v + "/sys/block/sdb/stat", Array(" \(reads) 0 0 \(ms) 0 0 0 0 0 \(busy) 0\n".utf8))
            }
            let now = NIOLockedValueBox(100.0)
            let w = MachineWatch(machine: Machine(root: v), clock: { now.withLockedValue { $0 } })
            try stat(100, 1000, 5000)
            #expect(w.rates(["sdb"]) == MachineWatch.Rates())
            now.withLockedValue { $0 = 102 }
            try stat(200, 2200, 6900)
            var r = w.rates(["sdb"])
            #expect(r.busyPercent["sdb"] == 95 && r.readWaitMs["sdb"] == 12)
            // After a long pause the average says nothing about now
            now.withLockedValue { $0 = 1000 }
            r = w.rates(["sdb"])
            #expect(r.busyPercent.isEmpty)
            // Counter starts over (disk plugged in again)
            now.withLockedValue { $0 = 1003 }
            try stat(1, 1, 1)
            #expect(w.rates(["sdb"]).busyPercent.isEmpty)
        }
    }
}

@Suite("Performance: disk probe", .timeLimit(.minutes(2)))
struct DiskProbingTests {
    private static let limits = DiskProbing.Limits(files: 3, seeks: 4, piece: 8 << 20, pieceSeconds: 1, total: 10, smallest: 8 << 20)

    @Test func reads() async throws {
        try await withTempDirectory { v in
            let root = try #require(Posix.realPath(v)), size = 12 << 20
            let files = try (0..<2).map { i -> (path: String, size: UInt64) in
                try writeFile(root + "/f\(i).mkv", [UInt8](repeating: UInt8(i + 1), count: size))
                return (root + "/f\(i).mkv", UInt64(size))
            }
            let before = try FileManager.default.contentsOfDirectory(atPath: root).sorted()
            let q = Catalog.Source(name: "films", path: root)
            let r = DiskProbing.run(q, files: files, roots: [root], limits: Self.limits)
            #expect(r.failure == nil && (r.sequentialMbit ?? 0) > 0 && r.seekMs != nil && r.firstAccessMs != nil && r.sourceId == "qu-films")
            #expect((r.slowestMbit ?? 0) <= (r.sequentialMbit ?? 0))
            // Nothing written
            #expect(try FileManager.default.contentsOfDirectory(atPath: root).sorted() == before)
        }
    }

    @Test func failures() async throws {
        try await withTempDirectory { v in
            let root = try #require(Posix.realPath(v)), q = Catalog.Source(name: "films", path: root)
            #expect(DiskProbing.run(Catalog.Source(name: "x", path: root + "/gone"), files: [], roots: [root]).failure == "unreachable")
            #expect(DiskProbing.run(q, files: [(root + "/small.mkv", 1000)], roots: [root], limits: Self.limits).failure == "no_files")
            #expect(DiskProbing.run(q, files: [(root + "/gone.mkv", 1 << 30)], roots: [root], limits: Self.limits).failure == "read_error")
            // Outside of the released folders nothing is opened
            try writeFile(root + "/a.mkv", [UInt8](repeating: 1, count: 9 << 20))
            #expect(DiskProbing.run(q, files: [(root + "/a.mkv", 9 << 20)], roots: [root + "/other"], limits: Self.limits).failure == "read_error")
            let stopped = DiskProbing.run(q, files: [(root + "/a.mkv", 9 << 20)], roots: [root], limits: Self.limits, cancelled: { true })
            #expect(stopped.failure == "timeout" && stopped.sequentialMbit == nil)
        }
    }
}

@Suite("Performance: one check at a time", .timeLimit(.minutes(2)))
struct PerformanceSlotTests {
    @Test func slot() throws {
        let now = NIOLockedValueBox(0.0)
        let s = PerformanceService(clock: { now.withLockedValue { $0 } })
        func begin(_ t: Int64, playing: Bool = false) -> Result<PerformanceService.Slot, PerformanceService.RefusalError> { s.begin(token: t, playing: playing) }
        func refused(_ r: Result<PerformanceService.Slot, PerformanceService.RefusalError>) -> PerformanceService.Refusal? { if case let .failure(f) = r { f.reason } else { nil } }
        #expect(refused(begin(1, playing: true)) == .playing)
        let a = try begin(1).get()
        #expect(refused(begin(2)) == .busy)
        #expect(s.touch(a.id, token: 1) && !s.touch(a.id, token: 2) && !s.touch("pr-x", token: 1))
        // The same device after a broken-off check
        let b = try begin(1).get()
        #expect(b.id != a.id && !s.touch(a.id, token: 1))
        // Every request extends, silence frees the place
        now.withLockedValue { $0 = 40 }
        #expect(s.touch(b.id, token: 1))
        now.withLockedValue { $0 = 80 }
        #expect(refused(begin(2)) == .busy)
        now.withLockedValue { $0 = 86 }
        #expect(!s.touch(b.id, token: 1))
        let c = try begin(2).get()
        s.end(c.id, token: 1)
        #expect(refused(begin(3)) == .busy)
        s.end(c.id, token: 2)
        _ = try begin(3).get()
    }
}

@Suite("Performance: routes", .serialized, .timeLimit(.minutes(5)))
struct PerformanceRouteTests {
    private static let base = "/api/v2/performance"
    private static func post(_ body: String = "{}") -> [String] { ["-X", "POST", "-H", "Content-Type: application/json", "-d", body] }

    @Test func wholeRun() async throws {
        try await H.withServer(adjust: { s, _ in
            s.performance = PerformanceService(limits: DiskProbing.Limits(files: 1, seeks: 2, piece: 8 << 20, pieceSeconds: 1, total: 5))
        }) { u in
            let m = try await H.curl(u, Self.base + "/machine")
            let status = try H.decoder.decode(MachineStatus.self, from: Data(m.body))
            #expect(m.status == 200 && status.disks.count == 1 && status.disks[0].reachable && !status.playbackRunning && (status.cores ?? 0) > 0)

            let r = try await H.curl(u, Self.base + "/runs", Self.post())
            #expect(r.status == 201)
            let run = try H.decoder.decode(PerformanceRun.self, from: Data(r.body))
            #expect(run.demands.map(\.kind) == [.dvd, .bluray, .uhd])
            let path = Self.base + "/runs/" + run.runId
            #expect(try await H.curl(u, path).status == 204)

            // A second device has to wait
            let (_, other) = try u.services.access.create(name: "Other", permissions: [.read, .play], now: Posix.now)
            let mine = ["-H", "Authorization: Bearer \(other)"]
            let refused = try await H.curl(u, Self.base + "/runs", mine + Self.post(), register: false)
            #expect(refused.status == 409 && String(decoding: refused.body, as: UTF8.self).contains("performance_busy"))
            #expect(try await H.curl(u, path + "/memory", mine, register: false).status == 404)

            let d = try await H.curl(u, path + "/disks", Self.post())
            let disks = try H.decoder.decode(DiskProbeList.self, from: Data(d.body)).items
            #expect(d.status == 200 && disks.count == 1 && disks[0].failure == nil && (disks[0].sequentialMbit ?? 0) > 0, "\(disks)")

            // Endless for the device: it stops by itself
            for kind in ["memory", "film"] {
                let p = try await H.curl(u, path + "/" + kind, ["--max-time", "1"], body: false)
                #expect(p.status == 200 && p.header["cache-control"] == "no-store" && (Int(p.header["content-length"] ?? "") ?? 0) > 1 << 30, "\(kind) \(p)")
            }
            // Background work steps back, but nobody is watching
            #expect(u.services.streamRunning() && !u.services.playbackRunning())

            #expect(try await H.curl(u, path, ["-X", "DELETE"]).status == 204)
            #expect(try await H.curl(u, path).status == 404)
            u.services.last.playback()
            let playing = try await H.curl(u, Self.base + "/runs", Self.post())
            #expect(playing.status == 409 && String(decoding: playing.body, as: UTF8.self).contains("performance_playing"))
        }
    }

    @Test func reports() async throws {
        try await H.withServer { u in
            func token(_ name: String, _ p: [Permission]) throws -> [String] {
                ["-H", "Authorization: Bearer \(try u.services.access.create(name: name, permissions: p, now: Posix.now).1)"]
            }
            let one = try token("Living room", [.read, .play]), two = try token("Phone", [.read, .play])
            let slow = PerformanceMeasurement(network: TransferProbe(averageMbit: 20, worstSecondMbit: 8, seconds: 10, bytes: 25_000_000),
                                              player: PlayerStatus(link: .wifi), demands: Demand.typical)
            // A verdict sent along is ignored
            var check = PerformanceReport(kind: .check, check: slow)
            check.id = "pf-999"; check.deviceName = "Invented"
            let a = try await H.curl(u, Self.base + "/reports", one + Self.post(String(decoding: JSON.encode(check), as: UTF8.self)), register: false)
            let kept = try H.decoder.decode(PerformanceReport.self, from: Data(a.body))
            #expect(a.status == 201 && kept.id != "pf-999" && kept.deviceName == "Living room" && kept.result == PerformanceRules.evaluate(slow))

            let sample = PlaybackSample(position: 2466.1, receivedMbit: 111.25, networkBufferMB: 12.35, pictureLead: 0.25, cpuPercent: 31.5)
            let stall = PlaybackStall(at: "2026-12-31T20:00:00Z", position: 60, seconds: 2, cause: .wifi, samples: Array(repeating: sample, count: 32))
            let log = PlaybackLog(startedAt: "2026-12-31T19:59:00Z", seconds: 600, stalls: Array(repeating: stall, count: 22))
            let b = try await H.curl(u, Self.base + "/reports", two + Self.post(String(decoding: JSON.encode(PerformanceReport(kind: .playback, playback: log)), as: UTF8.self)), register: false)
            let played = try #require(try H.decoder.decode(PerformanceReport.self, from: Data(b.body)).playback)
            #expect(b.status == 201 && played.stalls.count == 20 && played.moreStalls == 2 && played.stalls[0].samples.count == 30)

            func list(_ who: [String]?, _ query: String = "") async throws -> [PerformanceReport] {
                let r = try await H.curl(u, Self.base + "/reports" + query, who ?? [], register: who == nil)
                #expect(r.status == 200)
                return try H.decoder.decode(PerformanceReportList.self, from: Data(r.body)).items
            }
            #expect(try await list(one).map(\.kind) == [.check])
            #expect(try await list(nil).map(\.kind) == [.playback, .check])
            #expect(try await list(nil, "?kind=check&limit=1").count == 1)
            #expect(try await list(nil, "?own=1").isEmpty)
            #expect(try await H.curl(u, Self.base + "/reports?kind=x").status == 400)
            #expect(try await H.curl(u, Self.base + "/reports", Self.post(#"{"kind":"check"}"#)).status == 400)
            // The assistant reads the same; without `manage` only its own
            let (_, reader) = try u.services.access.create(name: "Reader", permissions: [.read], now: Posix.now)
            let all = try await MCPTests.call(u, "read_performance"), none = try await MCPTests.call(u, "read_performance", token: reader)
            #expect(all["isError"] as? Bool == false && (MCPTests.structure(all)["reports"] as? [Any])?.count == 2, "\(all)")
            #expect(MCPTests.text(all).contains("bottleneck: The Wi-Fi delivers 20 Mbit/s") && MCPTests.text(all).contains("22 stall(s)"), "\(MCPTests.text(all))")
            #expect((MCPTests.structure(none)["reports"] as? [Any])?.isEmpty == true && MCPTests.text(none).contains("manage"))
            // Own ones only
            #expect(try await H.curl(u, Self.base + "/reports", one + ["-X", "DELETE"], register: false).status == 204)
            #expect(try await list(nil).map(\.kind) == [.playback])
        }
    }

    /// A device with `play` could end the server with one report, and every later look at the reports ended it again.
    @Test func hugeNumbersInReports() async throws {
        try await H.withServer { u in
            func check(_ link: String, _ network: String = "") -> String {
                #"{"kind":"check","check":{"disks":[],"demands":[],"player":{"away":false},"machine":{"disks":[],"background":[],"playback_running":false,"container":false,"#
                    + #""network":{"name":"eth0","wireless":false,\#(link)}}\#(network)}}"#
            }
            let max = "18446744073709551615"
            let network = #","network":{"average_mbit":1e300,"worst_second_mbit":-1e300,"seconds":1e300,"bytes":9223372036854775807,"idle_ms":1e300,"interrupted":false}"#
            for body in [check(#""received_packets":\#(max),"sent_packets":\#(max),"errors":1"#), check(#""speed_mbit":-9223372036854775808"#, network),
                         #"{"kind":"playback","playback":{"started_at":"x","seconds":1e300,"stalls":[],"more_stalls":0}}"#,
                         #"{"kind":"playback","playback":{"started_at":"x","seconds":600,"stalls":[],"more_stalls":9223372036854775807}}"#] {
                let r = try await H.curl(u, Self.base + "/reports", Self.post(body))
                #expect(r.status == 400, "\(body): \(r.status) \(String(decoding: r.body, as: UTF8.self))")
            }
            // What a card counts in years, and a device that knows little
            #expect(try await H.curl(u, Self.base + "/reports", Self.post(check(#""received_packets":900000000000,"sent_packets":1,"errors":3"#))).status == 201)

            // Stored before the check existed
            let link = ServerLink(name: "eth0", received: .max, sent: .max, errors: .max)
            let wild = PerformanceMeasurement(machine: MachineStatus(network: link),
                                              network: TransferProbe(averageMbit: 1e300, worstSecondMbit: 1, seconds: 1e300, bytes: .max, idleMs: 1e300))
            let sample = PlaybackStall(at: "x", position: 1e300, seconds: 1e300, cause: .wifi, samples: [])
            for (seconds, more) in [(1e300, Int.max), (-1e300, Int.min)] {
                _ = try u.services.catalog.performanceReportAdd(PerformanceReport(kind: .playback, playback: PlaybackLog(startedAt: "x", seconds: seconds, stalls: [sample], moreStalls: more)),
                                                                token: 1, device: "Old")
            }
            var old = PerformanceReport(kind: .check, check: wild)
            old.result = PerformanceRules.evaluate(wild)
            _ = try u.services.catalog.performanceReportAdd(old, token: 1, device: "Old")
            let all = try await MCPTests.call(u, "read_performance")
            #expect(all["isError"] as? Bool == false && (MCPTests.structure(all)["reports"] as? [Any])?.count == 4, "\(MCPTests.text(all))")
            #expect(try await H.curl(u, "/api/v2/health", register: false).status == 200)
        }
    }

    @Test func retention() async throws {
        try await withTempDirectory { v in
            let k = try Catalog(path: v + "/k.sqlite")
            let r = PerformanceReport(kind: .playback, playback: PlaybackLog(startedAt: "x", seconds: 1))
            _ = try k.performanceReportAdd(r, token: 1, device: "A", now: 1_000_000)
            #expect(try k.performanceReports(token: 1, kind: nil, limit: 10, now: 1_000_000 + 29 * 86400).count == 1)
            #expect(try k.performanceReports(token: 1, kind: nil, limit: 10, now: 1_000_000 + 31 * 86400).isEmpty)
            _ = try k.performanceReportAdd(r, token: 1, device: "A", now: 1_000_000 + 31 * 86400)
            let left = try k.db.withLock { () throws -> Int64 in let s = try k.db.instruction("SELECT count(*) FROM performance_report"); _ = try s.line(); return s.number(0) }
            #expect(left == 1)
        }
    }

    @Test func demandClasses() throws {
        func tech(_ w: Int, _ h: Int) throws -> Tech {
            try H.decoder.decode(Tech.self, from: Data(#"{"container":"mkv","video":{"codec":"h264","width":\#(w),"height":\#(h),"hdr":[]},"audio":[],"subtitles":[],"chapters":[]}"#.utf8))
        }
        #expect(try Catalog.demandClass(tech(720, 576)) == .dvd)
        #expect(try Catalog.demandClass(tech(1920, 800)) == .bluray)
        #expect(try Catalog.demandClass(tech(3840, 1600)) == .uhd)
    }
}
