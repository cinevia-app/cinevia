/// Common view of UDF and ISO 9660.
public protocol Filesystem: Sendable {
    var kind: FileSystemKind { get }
    var label: String { get }
    var root: DiscImageItem { get }
    var reader: any RangeReader { get }
    func content(from directory: DiscImageItem) async throws -> [DiscImageItem]
}

public enum FileSystemKind: String, Sendable { case udf, iso9660 }

/// An entry (file or directory) in an image.
public struct DiscImageItem: Sendable, Hashable {
    public var name: String
    public var isDirectory: Bool
    /// Logical size in bytes.
    public var size: UInt64
    /// Where the bytes lie in the image, in file order. Gaps (unrecorded
    /// extents) have `position == nil` and read as zeros.
    public var sections: [Segment]
    /// Number of extents in the filesystem (UDF: allocation descriptors, ISO: directory records)
    /// before adjacent ones were merged into `sections`.
    public var extents: Int
    /// Filesystem-internal address (UDF: ICB), for directories when reading further.
    var internalValue: UInt64

    public init(name: String, isDirectory: Bool, size: UInt64, sections: [Segment], extents: Int? = nil, internalValue: UInt64 = 0) {
        self.name = name; self.isDirectory = isDirectory; self.size = size
        self.sections = sections; self.extents = extents ?? sections.count; self.internalValue = internalValue
    }
}

public struct Segment: Sendable, Hashable {
    /// Byte position in the image, `nil` for a gap.
    public var position: UInt64?
    public var length: UInt64
    public init(position: UInt64?, length: UInt64) { self.position = position; self.length = length }
}

public enum DiscImageError: Error, Equatable, CustomStringConvertible {
    case noKnownFilesystem
    case broken(String)
    case notSupported(String)
    case notFound(String)
    case noDirectory(String)

    public var description: String {
        switch self {
        case .noKnownFilesystem: "neither UDF nor ISO 9660 detected"
        case let .broken(s): "image broken: \(s)"
        case let .notSupported(s): "not supported: \(s)"
        case let .notFound(s): "not found: \(s)"
        case let .noDirectory(s): "not a directory: \(s)"
        }
    }
}

extension Filesystem {
    /// Looks up a path like `/BDMV/PLAYLIST/00800.mpls`. Names are compared case-sensitively
    /// first, then case-insensitively (ISO names are often upper case).
    public func item(path: String) async throws -> DiscImageItem {
        var current = root
        for part in path.split(separator: "/") where !part.isEmpty {
            guard current.isDirectory else { throw DiscImageError.noDirectory(current.name) }
            let children = try await content(from: current)
            let t = String(part)
            guard let k = children.first(where: { $0.name == t })
                ?? children.first(where: { $0.name.lowercased() == t.lowercased() })
            else { throw DiscImageError.notFound(path) }
            current = k
        }
        return current
    }

    /// Reads a file of the image as its own range reader.
    public func file(_ item: DiscImageItem) -> FileInDiscImage {
        FileInDiscImage(reader: reader, item: item)
    }

    /// All entries recursively, with path.
    public func all(fromPoint start: DiscImageItem? = nil, path: String = "") async throws -> [(String, DiscImageItem)] {
        var result: [(String, DiscImageItem)] = []
        var visited: Set<UInt64> = []
        try await all(fromPoint: start ?? root, path: path, depth: 0, visited: &visited, in: &result)
        return result
    }

    /// Corrupted images: a directory that points to a parent directory would otherwise loop forever.
    /// Each directory (first extent) only once, at most 64 levels and 1 million entries.
    private func all(fromPoint v: DiscImageItem, path: String, depth: Int, visited: inout Set<UInt64>,
                      in result: inout [(String, DiscImageItem)]) async throws {
        guard depth < 64 else { throw DiscImageError.broken("directories deeper than 64 levels at \(path)") }
        if let p = v.sections.first?.position, !visited.insert(p).inserted { return }
        for k in try await content(from: v) {
            guard result.count < 1_000_000 else { throw DiscImageError.broken("more than 1 million entries") }
            let p = path + "/" + k.name
            result.append((p, k))
            if k.isDirectory { try await all(fromPoint: k, path: p, depth: depth + 1, visited: &visited, in: &result) }
        }
    }
}

/// File in an image, mapped onto the image's reader through its extents.
public struct FileInDiscImage: RangeReader, Speakable {
    public let reader: any RangeReader
    public let item: DiscImageItem
    public var size: UInt64 { item.size }

    /// For readers outside the core (app: its own reader for the image, entry from `Filesystem`).
    public init(reader: any RangeReader, item: DiscImageItem) {
        self.reader = reader
        self.item = item
    }

    public func readInto(_ range: Range<UInt64>) async throws -> [UInt8] {
        try check(range)
        var result: [UInt8] = []
        result.reserveCapacity(Int(range.count))
        var filePos: UInt64 = 0
        for a in item.sections {
            let aEnd = filePos + a.length
            defer { filePos = aEnd }
            if aEnd <= range.lowerBound { continue }
            if filePos >= range.upperBound { break }
            let from = max(range.lowerBound, filePos), to = min(range.upperBound, aEnd)
            if let p = a.position {
                result += try await reader.readInto((p + from - filePos)..<(p + to - filePos))
            } else {
                result += [UInt8](repeating: 0, count: Int(to - from))
            }
        }
        if result.count != Int(range.count) {
            throw DiscImageError.broken("extents of \(item.name) shorter than the file size")
        }
        return result
    }

    /// Passes the hint on per extent to the image's reader, if it can read ahead.
    public func readAloud(_ range: Range<UInt64>) {
        guard let v = reader as? any Speakable else { return }
        var filePos: UInt64 = 0
        for a in item.sections {
            let aEnd = filePos + a.length
            defer { filePos = aEnd }
            if aEnd <= range.lowerBound { continue }
            if filePos >= range.upperBound { break }
            let from = max(range.lowerBound, filePos), to = min(range.upperBound, aEnd)
            if let p = a.position { v.readAloud((p + from - filePos)..<(p + to - filePos)) }
        }
    }
}
