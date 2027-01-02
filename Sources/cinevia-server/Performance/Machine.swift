import CineviaProtocol
import NIOConcurrencyHelpers

#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif

/// Reads the state of the machine for the performance check from `/proc` and `/sys` (Linux). Works inside the service's
/// sandbox: no device is opened, no root needed. What cannot be read is missing in the answer.
///
/// `root` is "" on a real machine; tests put a copied tree under it.
struct Machine: Sendable {
    var root = ""

    func text(_ path: String) -> String? {
        Posix.text(root + path, atMost: 1 << 20).map { $0.withoutBorder(" \n\0\t") }.flatMap { $0.isEmpty ? nil : $0 }
    }

    func number(_ path: String) -> Int64? { text(path).flatMap { Int64($0) } }

    // MARK: Computer

    var model: String? { text("/proc/device-tree/model") ?? text("/sys/class/dmi/id/product_name") }

    /// Docker, Podman and LXC: only a virtual network card is visible there.
    var container: Bool {
        if Posix.info(root + "/.dockerenv") != nil || Posix.info(root + "/run/.containerenv") != nil { return true }
        guard let c = text("/proc/1/cgroup") else { return false }
        return ["docker", "containerd", "kubepods", "lxc", "libpod"].contains { c.contains($0) }
    }

    /// Hottest sensor that belongs to the processor; boards name them differently.
    var temperature: Double? {
        let base = "/sys/class/thermal"
        var cpu: [Double] = [], other: [Double] = []
        for z in Posix.items(root + base) where z.hasPrefix("thermal_zone") {
            guard let t = number("\(base)/\(z)/temp"), t > 0, t < 150_000 else { continue }
            let kind = text("\(base)/\(z)/type")?.lowercased() ?? ""
            if ["cpu", "soc", "pkg", "core", "k10"].contains(where: kind.contains) { cpu.append(Double(t) / 1000) } else { other.append(Double(t) / 1000) }
        }
        return cpu.max() ?? (other.count == 1 ? other[0] : nil)
    }

    var clockPercent: Double? {
        let b = "/sys/devices/system/cpu/cpu0/cpufreq/"
        guard let now = number(b + "scaling_cur_freq"), let top = number(b + "cpuinfo_max_freq") ?? number(b + "scaling_max_freq"), top > 0 else { return nil }
        return (Double(now) / Double(top) * 100).rounded()
    }

    /// Raspberry Pi: the firmware's low-voltage alarm.
    var undervoltage: Bool? {
        let base = "/sys/class/hwmon"
        for h in Posix.items(root + base) where text("\(base)/\(h)/name") == "rpi_volt" {
            return number("\(base)/\(h)/in0_lcrit_alarm").map { $0 != 0 }
        }
        return nil
    }

    var memory: (total: Int64, available: Int64)? {
        guard let m = text("/proc/meminfo") else { return nil }
        func value(_ n: String) -> Int64? {
            m.split(separator: "\n").first { $0.hasPrefix(n + ":") }?.split(separator: " ").dropFirst().first.flatMap { Int64($0) }.map { $0 * 1024 }
        }
        guard let t = value("MemTotal"), let a = value("MemAvailable") else { return nil }
        return (t, a)
    }

    /// Pages read back from swap since the start.
    var swappedIn: UInt64? {
        text("/proc/vmstat")?.split(separator: "\n").first { $0.hasPrefix("pswpin ") }?.split(separator: " ").last.flatMap { UInt64($0) }
    }

    // MARK: Network

    /// Interface of the default route, for callers without a connection of their own.
    var defaultInterface: String? {
        guard let table = text("/proc/net/route") else { return nil }
        for line in table.split(separator: "\n").dropFirst() {
            let f = line.split { $0 == "\t" || $0 == " " }
            if f.count > 7, f[1] == "00000000", f[7] == "00000000" { return String(f[0]) }
        }
        return nil
    }

    /// Card behind `interface`. Cards without a device (bridge, bond, veth, VPN) report invented speeds: none is given.
    func link(_ interface: String, container: Bool) -> ServerLink? {
        guard interface != "lo", !interface.isEmpty, !interface.contains("/") else { return nil }
        let b = "/sys/class/net/\(interface)"
        guard Posix.info(root + b)?.isDirectory == true else { return nil }
        let wireless = Posix.info(root + b + "/wireless") != nil || Posix.info(root + b + "/phy80211") != nil
        let physical = Posix.info(root + b + "/device") != nil && !container
        let speed = physical && !wireless ? number(b + "/speed").flatMap { $0 > 0 && $0 < 1_000_000 ? Int($0) : nil } : nil
        func counter(_ n: String) -> UInt64? { text("\(b)/statistics/\(n)").flatMap { UInt64($0) } }
        let e = counter("rx_errors").flatMap { r in counter("tx_errors").map { r &+ $0 } }
        return ServerLink(name: interface, wireless: wireless, speedMbit: speed, fullDuplex: speed == nil ? nil : text(b + "/duplex").map { $0 == "full" },
                          received: counter("rx_packets"), sent: counter("tx_packets"), errors: e)
    }

    // MARK: Disks

    struct Block: Sendable, Equatable {
        /// Names of the physical disks (`sdb`), sorted.
        var disks: [String] = []
        var usbMbit: Int?
        var raid: String?
        var degraded: Bool?
        var syncing: Bool?
    }

    /// Major and minor number of a `st_dev` (Linux encoding).
    static func parts(_ dev: UInt64) -> (major: UInt64, minor: UInt64) {
        ((dev >> 8) & 0xfff | (dev >> 32) & ~0xfff, dev & 0xff | (dev >> 12) & ~0xff)
    }

    /// Storage behind a device number; nil for file systems without a block device (NFS, overlay, tmpfs, btrfs).
    func block(major: UInt64, minor: UInt64) -> Block? {
        guard major != 0, let real = Posix.realPath("\(root)/sys/dev/block/\(major):\(minor)") else { return nil }
        var b = Block()
        collect(real, &b, depth: 0)
        b.disks = Array(Set(b.disks)).sorted()
        return b.disks.isEmpty ? nil : b
    }

    /// Follows RAID, LVM and encryption down to the disks.
    private func collect(_ path: String, _ b: inout Block, depth: Int) {
        guard depth < 6 else { return }
        func own(_ p: String) -> String? { Posix.text(p, atMost: 4096).map { $0.withoutBorder(" \n") } }
        if let level = own(path + "/md/level"), !level.isEmpty {
            b.raid = level
            b.degraded = own(path + "/md/degraded").flatMap { Int($0) }.map { $0 > 0 }
            b.syncing = own(path + "/md/sync_action").map { $0 != "idle" && $0 != "frozen" }
        }
        let below = Posix.items(path + "/slaves")
        if !below.isEmpty {
            for s in below { if let r = Posix.realPath(path + "/slaves/" + s) { collect(r, &b, depth: depth + 1) } }
            return
        }
        // A partition lies in the folder of its disk
        let disk = Posix.info(path + "/partition") != nil ? String(path[..<(path.lastIndex(of: "/") ?? path.endIndex)]) : path
        if let name = disk.split(separator: "/").last { b.disks.append(String(name)) }
        // Every USB hub on the way has a file `speed`; the slowest one counts
        var p = Substring(disk)
        while let i = p.lastIndex(of: "/"), p.count > root.count + 5 {
            p = p[..<i]
            guard p.contains("/usb"), let s = own(p + "/speed").flatMap({ Double($0) }), s > 0 else { continue }
            b.usbMbit = min(b.usbMbit ?? .max, Int(s))
        }
    }

    struct DiskCounter: Sendable, Equatable {
        var reads: UInt64
        var readMs: UInt64
        var busyMs: UInt64
    }

    /// `/sys/block/<disk>/stat`: reads completed, merged, sectors, ms reading, ... field 10: ms with work.
    func counter(_ disk: String) -> DiskCounter? {
        guard !disk.contains("/"), let z = text("/sys/block/\(disk)/stat")?.split(whereSeparator: { $0 == " " || $0 == "\t" }).map({ UInt64($0) ?? 0 }),
              z.count >= 10 else { return nil }
        return DiskCounter(reads: z[0], readMs: z[3], busyMs: z[9])
    }
}

/// Values that need two readings (disk utilization, swap): the difference to the previous reading, at least a second old.
final class MachineWatch: Sendable {
    let machine: Machine
    private let clock: @Sendable () -> Double
    private struct Reading { var time: Double; var disks: [String: Machine.DiskCounter]; var swap: UInt64? }
    private let last = NIOLockedValueBox<Reading?>(nil)

    init(machine: Machine = Machine(), clock: @escaping @Sendable () -> Double = { RequestLimit.clock() }) {
        self.machine = machine
        self.clock = clock
    }

    struct Rates: Sendable, Equatable {
        var busyPercent: [String: Double] = [:]
        var readWaitMs: [String: Double] = [:]
        var swapInPerSecond: Double?
    }

    /// Rates since the previous call; empty on the first one and when the previous one is too fresh or too old to say anything.
    func rates(_ disks: Set<String>) -> Rates {
        var counters: [String: Machine.DiskCounter] = [:]
        for d in disks { counters[d] = machine.counter(d) }
        let now = Reading(time: clock(), disks: counters, swap: machine.swappedIn)
        let before = last.withLockedValue { l -> Reading? in
            if let b = l, now.time - b.time < 1 { return b }
            defer { l = now }
            return l
        }
        var r = Rates()
        guard let before else { return r }
        let dt = now.time - before.time
        guard dt >= 0.2, dt <= 300 else { return r }
        for (d, c) in counters {
            guard let v = before.disks[d], c.busyMs >= v.busyMs, c.reads >= v.reads, c.readMs >= v.readMs else { continue }
            r.busyPercent[d] = min(100, (Double(c.busyMs - v.busyMs) / (dt * 10)).rounded())
            if c.reads > v.reads { r.readWaitMs[d] = (Double(c.readMs - v.readMs) / Double(c.reads - v.reads) * 10).rounded() / 10 }
        }
        if let s = now.swap, let v = before.swap, s >= v { r.swapInPerSecond = Double(s - v) * Double(sysconf(Int32(_SC_PAGESIZE))) / dt }
        return r
    }

    /// State of the storage behind the sources.
    func disks(_ sources: [Catalog.Source]) -> (disks: [SourceDisk], swapInPerSecond: Double?) {
        let drives = Drive.Checker()
        let found: [(Catalog.Source, Machine.Block?)] = sources.map { q in
            guard let st = Posix.fileStatus(q.path) else { return (q, nil) }
            let p = Machine.parts(UInt64(truncatingIfNeeded: st.st_dev))
            return (q, machine.block(major: p.major, minor: p.minor))
        }
        let rates = rates(Set(found.flatMap { $0.1?.disks ?? [] }))
        let all = found.map { q, b in
            let names = b?.disks ?? []
            return SourceDisk(sourceId: q.id, name: q.name, reachable: Posix.info(q.path)?.isDirectory == true, networkDrive: drives.network(q.path) != nil,
                              usbMbit: b?.usbMbit, raid: b?.raid, raidDegraded: b?.degraded, raidSyncing: b?.syncing,
                              busyPercent: names.compactMap { rates.busyPercent[$0] }.max(), readWaitMs: names.compactMap { rates.readWaitMs[$0] }.max(),
                              freeBytes: Posix.freeSpace(q.path))
        }
        return (all, rates.swapInPerSecond)
    }

    /// Everything about the machine; `address`: the server's own address of the connection asking (IPv4 or IPv6), nil: default route.
    func status(address: String?, sources: [Catalog.Source], pressure: LoadPressure.Status?, background: [String], playbackRunning: Bool) -> MachineStatus {
        let container = machine.container, m = machine.memory, storage = disks(sources)
        return MachineStatus(model: machine.model, cores: Int(sysconf(Int32(_SC_NPROCESSORS_ONLN))), memoryTotal: m?.total, memoryAvailable: m?.available,
                             swapInPerSecond: storage.swapInPerSecond, temperatureCelsius: machine.temperature, clockPercent: machine.clockPercent,
                             undervoltage: machine.undervoltage, ownCPUPercent: (pressure?.latest).map { Self.round($0.ownCPU) }, foreignCPUPercent: (pressure?.latest).map { Self.round($0.foreignCPU) },
                             foreignIowaitPercent: (pressure?.latest).map { Self.round($0.foreignIowait) },
                             network: (address.map(Self.interface) ?? machine.defaultInterface).flatMap { machine.link($0, container: container) },
                             disks: storage.disks, background: background, playbackRunning: playbackRunning, container: container)
    }

    static func round(_ x: Double) -> Double { (x * 10).rounded() / 10 }

    /// Name of the interface that carries `address`.
    static func interface(_ address: String) -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let list else { return nil }
        defer { freeifaddrs(list) }
        let wanted = address.hasPrefix("::ffff:") ? String(address.dropFirst(7)) : String(address.split(separator: "%").first ?? "")
        for i in sequence(first: list, next: { $0.pointee.ifa_next }) {
            guard let a = i.pointee.ifa_addr else { continue }
            let family = Int32(a.pointee.sa_family)
            guard family == AF_INET || family == AF_INET6 else { continue }
            let size = family == AF_INET ? MemoryLayout<sockaddr_in>.size : MemoryLayout<sockaddr_in6>.size
            var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(a, socklen_t(size), &text, socklen_t(text.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let t = String(decoding: text.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
            if t.split(separator: "%").first.map(String.init) == wanted { return String(cString: i.pointee.ifa_name) }
        }
        return nil
    }
}
