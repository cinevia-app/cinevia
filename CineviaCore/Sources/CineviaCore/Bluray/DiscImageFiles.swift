/// The files of a disc image (UDF, ISO 9660) as a `FileProvider`, so `BlurayDisc` reads directly from
/// the .img. Directories are read once and remembered; a disc does not change.
public struct DiscImageFiles: FileProvider {
    public let filesystem: any Filesystem
    private let directories = DirectoryStore()
    /// For `source(_:)`, which must not be async: all files, collected when opening.
    let files: [String: DiscImageItem]

    public static func openFile(_ filesystem: any Filesystem) async throws -> DiscImageFiles {
        var d: [String: DiscImageItem] = [:]
        for (path, e) in try await filesystem.all() where !e.isDirectory {
            d[Self.key(path)] = e
        }
        return DiscImageFiles(filesystem: filesystem, files: d)
    }

    private init(filesystem: any Filesystem, files: [String: DiscImageItem]) {
        self.filesystem = filesystem
        self.files = files
    }

    public var description: String { "Image \(filesystem.label)" }

    /// Paths without a leading slash, case-insensitive (ISO names).
    static func key(_ path: String) -> String {
        path.split(separator: "/").joined(separator: "/").lowercased()
    }

    public func source(_ path: String) throws -> any RangeReader {
        guard let e = files[Self.key(path)] else { throw FileProviderError.notFound(path) }
        return filesystem.file(e)
    }

    public func list(_ directory: String) async throws -> [String] {
        try await children(directory).map(\.name).sorted()
    }

    public func contents(of path: String) async throws -> [UInt8]? {
        guard let e = files[Self.key(path)] else { return nil }
        guard e.size <= UInt64(Self.contentsLimit) else { throw FileProviderError.tooLarge(path, Int(e.size)) }
        return try await filesystem.file(e).readInto(0..<e.size)
    }

    private func children(_ directory: String) async throws -> [DiscImageItem] {
        let s = Self.key(directory)
        if let k = await directories.children[s] { return k }
        let k = try await filesystem.content(from: filesystem.item(path: s))
        await directories.remember(s, k)
        return k
    }
}

actor DirectoryStore {
    var children: [String: [DiscImageItem]] = [:]
    func remember(_ path: String, _ k: [DiscImageItem]) { children[path] = k }
}
