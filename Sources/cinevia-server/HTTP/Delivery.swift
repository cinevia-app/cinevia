#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif
import CineviaCore
import NIOConcurrencyHelpers
import NIOCore
import NIOHTTP1
import NIOPosix

/// Delivers a byte range of a file as the HTTP body. Reads in blocks on the thread pool
/// (pread, no shared file pointer) and keeps up to `readAhead` bytes in flight, so that
/// disk (USB RAID, NFS) and network work at the same time.
///
/// Backpressure: a block counts against `readAhead` until its write promise is fulfilled,
/// i.e. until it sits in the socket (with TLS: encrypted). Each block is written individually
/// and flushed immediately, so the channel sees it and `isWritable` is correct; without a flush
/// the TLS handler collects the plaintext, the channel stays "writable", and everything that is
/// ready goes through at once (this is how memory on the Pi rose to 830 MB with 3 streams).
/// `next()` continues after `channelWritabilityChanged` and after every fulfilled promise.
///
/// Everything except the actual reading runs on the channel's event loop.
final class Delivery {
    private let context: ChannelHandlerContext
    private let fd: CInt
    private let map: [Segment]?
    private let pool: NIOThreadPool
    private let blockSize: Int
    private let readAhead: Int
    private let end: UInt64
    private var nextReadPosition: UInt64
    private var nextReadNumber = 0
    private var nextWriteNumber = 0
    private var ready: [Int: ByteBuffer] = [:]
    private var inFlight = 0
    /// Bytes read or being read whose write has not completed yet.
    private var buffered = 0
    private var inChannel = 0
    private var inNext = false
    private var again = false
    private var finished = false
    private var fdClosed = false
    private let done: (Result<UInt64, Error>) -> Void
    private let snapshot: BufferLevel?
    /// Goes to a player (`false`: to a converter).
    private let playback: Bool
    /// Bytes and running streams for `GET /metrics`.
    private let measuredValues: MeasuredValues?
    private var started = false
    private(set) var written: UInt64 = 0

    init(context: ChannelHandlerContext, fd: CInt, range: Range<UInt64>, map: [Segment]? = nil, pool: NIOThreadPool,
         blockSize: Int, readAhead: Int, snapshot: BufferLevel? = nil, playback: Bool = true, measuredValues: MeasuredValues? = nil,
         done: @escaping (Result<UInt64, Error>) -> Void) {
        self.snapshot = snapshot
        self.playback = playback
        self.measuredValues = measuredValues
        self.context = context
        self.fd = fd
        self.map = map
        self.pool = pool
        self.blockSize = blockSize
        self.readAhead = max(readAhead, blockSize)
        self.nextReadPosition = range.lowerBound
        self.end = range.upperBound
        self.done = done
        if map == nil { Self.readHint(fd, range) }
    }

    /// Tells the kernel that reads are sequential (larger readahead).
    static func readHint(_ fd: CInt, _ range: Range<UInt64>) {
        #if os(Linux)
        _ = posix_fadvise(fd, off_t(range.lowerBound), off_t(range.count), Int32(POSIX_FADV_SEQUENTIAL))
        #elseif canImport(Darwin)
        _ = fcntl(fd, F_RDAHEAD, 1)
        #endif
    }

    func start() {
        if !started, !finished { started = true; measuredValues?.streamBegins() }
        next()
    }

    /// Writes what is ready and kicks off new reads. Reentry (a promise that is already
    /// fulfilled inside the write call) becomes another pass of the loop.
    func next() {
        if inNext { again = true; return }
        inNext = true
        defer { inNext = false }
        repeat {
            again = false
            pass()
        } while again && !finished
    }

    private func pass() {
        guard !finished else { return }
        while context.channel.isWritable, let b = ready.removeValue(forKey: nextWriteNumber) {
            nextWriteNumber += 1
            let n = b.readableBytes
            written += UInt64(n)
            measuredValues?.sent(n)
            inChannel += 1
            let promise = context.eventLoop.makePromise(of: Void.self)
            promise.futureResult.assumeIsolated().whenComplete { _ in
                self.inChannel -= 1
                if !self.finished {
                    self.buffered -= n
                    self.snapshot?.change(-n, playback: self.playback)
                }
                self.next()
            }
            context.writeAndFlush(NIOAny(HTTPServerResponsePart.body(.byteBuffer(b))), promise: promise)
            if finished { return }
        }

        if nextReadPosition >= end && inFlight == 0 && ready.isEmpty && inChannel == 0 {
            stop(.success(written))
            return
        }
        while !finished && nextReadPosition < end && buffered + blockSize <= readAhead {
            let n = Int(min(UInt64(blockSize), end - nextReadPosition))
            let position = nextReadPosition, number = nextReadNumber
            nextReadPosition += UInt64(n)
            nextReadNumber += 1
            buffered += n
            snapshot?.change(n, playback: playback)
            inFlight += 1
            // Allocate the buffer on the event loop (it is also freed there); the pool thread only fills it.
            // With mimalloc (Static Linux SDK), many pool threads would otherwise each hold their own pages.
            let crate = Crate(context.channel.allocator.buffer(capacity: n))
            let fd = self.fd, map = self.map
            pool.runIfActive(eventLoop: context.eventLoop) {
                try Self.readInto(fd: fd, fromPoint: position, count: n, map: map, in: crate.take())
            }.assumeIsolated().whenComplete { result in
                self.inFlight -= 1
                switch result {
                case let .success(b): if !self.finished { self.ready[number] = b }
                case let .failure(f): self.stop(.failure(f))
                }
                if self.finished { self.closeIfFree() } else { self.next() }
            }
        }
    }

    /// The channel is gone: write nothing more, close the file as soon as no read is running.
    func cancel() {
        guard !finished else { return }
        finished = true
        if started { measuredValues?.streamEnds() }
        cleanOn()
    }

    private func stop(_ r: Result<UInt64, Error>) {
        guard !finished else { return }
        finished = true
        if started { measuredValues?.streamEnds() }
        cleanOn()
        done(r)
    }

    /// Discard ready blocks; whatever is still being read or sits in the channel signs off
    /// later. The counter is reset here for everything outstanding at once.
    private func cleanOn() {
        ready.removeAll()
        snapshot?.change(-buffered, playback: playback)
        buffered = 0
        closeIfFree()
    }

    private func closeIfFree() {
        if inFlight == 0 && !fdClosed {
            fdClosed = true
            close(fd)
        }
    }

    /// Reads `count` bytes from `position` of the file; with `map`, the file lies in segments
    /// of a disc image (gaps as zeros).
    static func readInto(fd: CInt, fromPoint position: UInt64, count: Int, map: [Segment]? = nil, in b: consuming ByteBuffer) throws -> ByteBuffer {
        let memoryBefore = b.withVeryUnsafeBytes { UInt(bitPattern: $0.baseAddress) }
        let read = try b.writeWithUnsafeMutableBytes(minimumWritableBytes: count) { target -> Int in
            guard let map else { return try full(fd, target.baseAddress!, count, position) }
            let end = position + UInt64(count)
            var filePos: UInt64 = 0, done = 0
            for a in map {
                let aEnd = filePos + a.length
                if aEnd > position, filePos < end {
                    let from = max(position, filePos), to = min(end, aEnd), n = Int(to - from)
                    let z = target.baseAddress! + Int(from - position)
                    if let p = a.position {
                        guard try full(fd, z, n, p + (from - filePos)) == n else { break }
                    } else {
                        memset(z, 0, n)
                    }
                    done += n
                }
                filePos = aEnd
                if filePos >= end { break }
            }
            return done
        }
        guard read == count else { throw DeliveryError.shorter }
        assert(b.withVeryUnsafeBytes { UInt(bitPattern: $0.baseAddress) } == memoryBefore, "Buffer was copied (copy-on-write)")
        return b
    }

    /// pread up to `count` bytes or end of file; returns the number read.
    private static func full(_ fd: CInt, _ target: UnsafeMutableRawPointer, _ count: Int, _ position: UInt64) throws -> Int {
        var done = 0
        while done < count {
            let r = pread(fd, target + done, count - done, off_t(position) + off_t(done))
            if r < 0 {
                if errno == EINTR { continue }
                throw DeliveryError.readFile(errno)
            }
            if r == 0 { break }
            done += r
        }
        return done
    }
}

/// How many bytes all deliveries hold together (read or in the channel), with the high-water mark.
/// For tests and the log; the limit per stream is `readAhead`.
final class BufferLevel: Sendable {
    private let values = NIOLockedValueBox((current: 0, highest: 0, last: -1_000_000.0, playback: -1_000_000.0))
    /// `playback`: the delivery goes to a player, not to a converter.
    func change(_ n: Int, playback: Bool = true) {
        let now = RequestLimit.clock()
        values.withLockedValue { w in
            w.current += n
            w.highest = max(w.highest, w.current)
            w.last = now
            if playback { w.playback = now }
        }
    }
    /// Time (monotonic) of the last block read or written by a delivery.
    var last: Double { values.withLockedValue { $0.last } }
    /// The same, only deliveries to players.
    var playback: Double { values.withLockedValue { $0.playback } }
    var current: Int { values.withLockedValue { $0.current } }
    var highest: Int { values.withLockedValue { $0.highest } }
}

/// Hands a buffer to exactly one other thread without holding a second reference
/// (otherwise ByteBuffer copies on write, copy-on-write).
final class Crate: @unchecked Sendable {
    private var content: ByteBuffer?
    init(_ b: ByteBuffer) { content = b }
    func take() -> ByteBuffer {
        let b = content!
        content = nil
        return b
    }
}

enum DeliveryError: Error, CustomStringConvertible {
    case readFile(Int32)
    case sourceMissing(String)
    /// The file is gone (moved or deleted), the source is there (server session 20).
    case fileMissing
    case shorter
    /// Missing at its path, ingest is pending (Catalog+Motion.swift): this many seconds until then.
    case moving(seconds: Int)
    var description: String {
        switch self {
        case let .readFile(e): "Read error \(e)"
        case let .sourceMissing(q): "Source \(q) not reachable"
        case .fileMissing: "File missing"
        case .shorter: "File got shorter during delivery"
        case let .moving(s): "File missing at its path, ingest in \(s) s"
        }
    }
}
