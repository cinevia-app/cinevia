import CineviaProtocol

#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif

/// Measures how fast a source delivers: only reads files that are already there, never writes. Blocks; runs on its own thread.
///
/// Reads the way playback does (through the page cache, with the kernel's read-ahead), after dropping the chosen range from
/// the cache: a range that was watched a minute ago would otherwise come from memory at any speed.
enum DiskProbing {
    struct Limits: Sendable {
        /// Files, places for small reads, bytes and seconds per long read, seconds for the whole source.
        var files = 4, seeks = 16, piece = 96 << 20, pieceSeconds = 2.0, total = 15.0
        /// Smaller files say nothing about reading at length.
        var smallest: UInt64 = 64 << 20
    }

    static let block = 1 << 20, small = 64 << 10

    static func run(_ source: Catalog.Source, files: [(path: String, size: UInt64)], roots: [String], limits: Limits = Limits(),
                    clock: () -> Double = { RequestLimit.clock() }, cancelled: () -> Bool = { false }) -> DiskProbe {
        var r = DiskProbe(sourceId: source.id, name: source.name)
        guard Posix.info(source.path)?.isDirectory == true else { r.failure = "unreachable"; return r }
        let start = clock()
        // Random choice: always the same files would soon be read at the disk's or the NAS's own cache speed
        let chosen = files.filter { $0.size >= limits.smallest }.shuffled().prefix(limits.files)
        guard !chosen.isEmpty else { r.failure = "no_files"; return r }

        var open: [(fd: CInt, size: UInt64)] = []
        defer { for o in open { close(o.fd) } }
        let memory = UnsafeMutableRawPointer.allocate(byteCount: block, alignment: 16384)
        defer { memory.deallocate() }
        func late() -> Bool { cancelled() || clock() - start > limits.total }

        var seeks: [Double] = []
        for f in chosen {
            // Opening reads the directory from the disk as well: it belongs to the first access
            let t = clock()
            let g = Posix.openWithin(f.path, roots)
            guard g.fd >= 0 else { continue }
            open.append((g.fd, f.size))
            if !bypass(g.fd) { r.uncached = false }
            guard read(g.fd, memory, small, at: place(f.size, small)) else { r.failure = "read_error"; return r }
            if r.firstAccessMs == nil { r.firstAccessMs = ms(clock() - t) } else { seeks.append(clock() - t) }
        }
        guard !open.isEmpty else { r.failure = "read_error"; return r }

        for i in 0..<limits.seeks where !late() {
            let f = open[i % open.count], p = place(f.size, small)
            forget(f.fd, p, small)
            let t = clock()
            guard read(f.fd, memory, small, at: p) else { r.failure = "read_error"; return r }
            seeks.append(clock() - t)
        }
        seeks.sort()
        if !seeks.isEmpty { r.seekMs = ms(seeks[seeks.count / 2]); r.seekMsMax = ms(seeks[seeks.count - 1]) }

        var speeds: [Double] = []
        for f in open where !late() {
            let length = min(UInt64(limits.piece), f.size), p = place(f.size, Int(length))
            forget(f.fd, p, Int(length))
            Delivery.readHint(f.fd, p..<(p + length))
            let t = clock()
            var done: UInt64 = 0
            while done < length, clock() - t < limits.pieceSeconds, !cancelled() {
                let n = Int(min(UInt64(block), length - done))
                guard read(f.fd, memory, n, at: p + done) else { r.failure = "read_error"; return r }
                done += UInt64(n)
            }
            let dt = clock() - t
            // Leave nothing behind: 100 MB per file would push other things out of the cache
            forget(f.fd, p, Int(length))
            if dt > 0, done >= UInt64(block) * 4 { speeds.append(Double(done) * 8 / dt / 1_000_000) }
        }
        speeds.sort()
        guard !speeds.isEmpty else { r.failure = r.failure ?? "timeout"; return r }
        r.sequentialMbit = speeds[speeds.count / 2].rounded()
        r.slowestMbit = speeds[0].rounded()
        return r
    }

    static func ms(_ s: Double) -> Double { (s * 10_000).rounded() / 10 }

    /// Random place, aligned to 4 KiB.
    static func place(_ size: UInt64, _ length: Int) -> UInt64 {
        let last = size > UInt64(length) ? (size - UInt64(length)) / 4096 : 0
        return UInt64.random(in: 0...last) * 4096
    }

    /// Can this file be read past the cache at all?
    static func bypass(_ fd: CInt) -> Bool {
        #if canImport(Darwin)
        // Keeps new pages out of the cache, but does not drop those already in it
        _ = fcntl(fd, F_NOCACHE, 1)
        return false
        #else
        return posix_fadvise(fd, 0, 0, Int32(POSIX_FADV_DONTNEED)) == 0
        #endif
    }

    static func forget(_ fd: CInt, _ position: UInt64, _ length: Int) {
        #if !canImport(Darwin)
        _ = posix_fadvise(fd, off_t(position), off_t(length), Int32(POSIX_FADV_DONTNEED))
        #endif
    }

    private static func read(_ fd: CInt, _ target: UnsafeMutableRawPointer, _ count: Int, at position: UInt64) -> Bool {
        var done = 0
        while done < count {
            let n = pread(fd, target + done, count - done, off_t(position) + off_t(done))
            if n < 0 { if errno == EINTR { continue }; return false }
            if n == 0 { return done > 0 }
            done += n
        }
        return true
    }
}
