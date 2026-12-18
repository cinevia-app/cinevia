#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif

/// Local file, read with `pread` (thread-safe, no shared file pointer).
public final class LocalFile: RangeReader, Speakable, @unchecked Sendable {
    public let path: String
    public let size: UInt64
    private let fd: Int32

    public init(path: String) throws {
        let fd = open(path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { throw ReadError.system("open \(path)", code: errno) }
        var st = stat()
        guard fstat(fd, &st) == 0 else {
            let e = errno; close(fd)
            throw ReadError.system("fstat \(path)", code: e)
        }
        self.path = path
        self.fd = fd
        self.size = UInt64(st.st_size)
    }

    deinit { close(fd) }

    public func readInto(_ range: Range<UInt64>) async throws -> [UInt8] {
        try readSynchronous(range)
    }

    /// Blocking read, for callers that run on their own thread anyway.
    public func readSynchronous(_ range: Range<UInt64>) throws -> [UInt8] {
        try check(range)
        let count = Int(range.count)
        if count == 0 { return [] }
        var buffer = [UInt8](repeating: 0, count: count)
        var read = 0
        try buffer.withUnsafeMutableBytes { raw in
            while read < count {
                let n = pread(fd, raw.baseAddress! + read, count - read,
                              off_t(range.lowerBound) + off_t(read))
                if n < 0 {
                    if errno == EINTR { continue }
                    throw ReadError.system("pread \(path)", code: errno)
                }
                if n == 0 { break }
                read += n
            }
        }
        if read != count { throw ReadError.shortRead(expected: count, preserved: read) }
        return buffer
    }

    public func readAloud(_ range: Range<UInt64>) {
        let to = min(range.upperBound, size)
        guard range.lowerBound < to else { return }
        #if canImport(Darwin)
        var r = radvisory(ra_offset: off_t(range.lowerBound), ra_count: Int32(clamping: to - range.lowerBound))
        _ = fcntl(fd, F_RDADVISE, &r)
        #else
        _ = posix_fadvise(fd, off_t(range.lowerBound), off_t(to - range.lowerBound), Int32(POSIX_FADV_WILLNEED))
        #endif
    }
}
