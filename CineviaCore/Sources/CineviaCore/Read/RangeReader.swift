/// Reads byte ranges from a source of fixed size: local file, file inside an image,
/// later HTTP Range. All readers in the disc core work only against this protocol.
public protocol RangeReader: Sendable {
    /// Total size in bytes.
    var size: UInt64 { get }

    /// Reads exactly `range`. A range past the end is an error
    /// (`ReadError.outside`); callers truncate it themselves beforehand.
    func readInto(_ range: Range<UInt64>) async throws -> [UInt8]
}

/// Reader that can request a range in advance: the operating system reads it into the page cache without the
/// caller waiting (Linux `posix_fadvise` WILLNEED, macOS `F_RDADVISE`). The server uses this when starting an
/// HLS stream: under unrelated load, each read window would otherwise wait separately in the disk's queue.
/// A hint, not a read: errors and ranges past the end have no effect.
public protocol Speakable: Sendable {
    func readAloud(_ range: Range<UInt64>)
}

public enum ReadError: Error, Equatable, CustomStringConvertible {
    case outside(Range<UInt64>, size: UInt64)
    case shortRead(expected: Int, preserved: Int)
    case system(String, code: Int32)

    public var description: String {
        switch self {
        case let .outside(b, g): "Range \(b) outside of size \(g)"
        case let .shortRead(e, h): "only \(h) of \(e) bytes read"
        case let .system(was, code): "\(was): error \(code)"
        }
    }
}

extension RangeReader {
    /// Reads at most `count` bytes from `position` (correspondingly fewer at the end).
    public func readInto(fromPoint position: UInt64, atMost count: Int) async throws -> [UInt8] {
        guard position < size else { return [] }
        let end = min(size, position + UInt64(count))
        return try await readInto(position..<end)
    }

    func check(_ range: Range<UInt64>) throws {
        if range.upperBound > size { throw ReadError.outside(range, size: size) }
    }
}

/// Bytes in memory, mainly for tests and small structures.
public struct MemoryReader: RangeReader {
    public let bytes: [UInt8]
    public init(_ bytes: [UInt8]) { self.bytes = bytes }
    public var size: UInt64 { UInt64(bytes.count) }
    public func readInto(_ range: Range<UInt64>) async throws -> [UInt8] {
        try check(range)
        return Array(bytes[Int(range.lowerBound)..<Int(range.upperBound)])
    }
}

/// Subrange of another reader, e.g. a contiguous extent.
public struct Excerpt: RangeReader {
    public let base: any RangeReader
    public let start: UInt64
    public let size: UInt64
    public init(_ base: any RangeReader, start: UInt64, size: UInt64) {
        self.base = base; self.start = start; self.size = size
    }
    public func readInto(_ range: Range<UInt64>) async throws -> [UInt8] {
        try check(range)
        return try await base.readInto((start + range.lowerBound)..<(start + range.upperBound))
    }
}
