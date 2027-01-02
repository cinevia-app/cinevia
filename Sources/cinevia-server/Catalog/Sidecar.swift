#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif
#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif
import CineviaProtocol

/// `<file>.cinevia.json` in the form of the protocol-2 branch (one file per disc image or film, list
/// `title`). Also reads the old form from main (`title_id`, `files`). Goes away as soon as
/// CineviaProtocol on main has the new form (docs/offen.md 19).
struct SidecarPerFile: Codable, Sendable, Equatable {
    struct FilePart: Codable, Sendable, Equatable {
        var kind: FileKind
        var size: Int64
        var sha256: String?
        var paths: [String]
        /// Missing = `original`.
        var origin: FileOrigin? = nil
        var conversion: Conversion? = nil
        /// Tech of the only variant (not for disc images with several titles), for information only.
        var tech: Tech? = nil
        enum CodingKeys: String, CodingKey { case kind, size, sha256, paths, origin, conversion, tech }
    }

    /// With `origin: converter`: so that a later recalculation knows what lies here.
    struct Conversion: Codable, Sendable, Equatable {
        var kind: JobKind
        /// Path of the original relative to the source.
        var source: String
        var target: JSONValue?
        var parameter: [String: JSONValue]?
        var converter: String?
        var generatedAt: Timestamp?
        enum CodingKeys: String, CodingKey { case kind, source, target, parameter, converter, generatedAt = "generated_at" }
    }

    struct TitlePart: Codable, Sendable, Equatable {
        var titleId: String
        var kind: TitleKind
        var playlist: String?
        var duration: Double?
        var identity: Identity
        enum CodingKeys: String, CodingKey { case titleId = "title_id", kind, playlist, duration, identity }
    }

    var format = Sidecar.formatName
    var version = 1
    var file: FilePart
    var title: [TitlePart]
    var writtenAt: Timestamp

    enum CodingKeys: String, CodingKey { case format, version, file, title, writtenAt = "written_at" }

    init(file: FilePart, title: [TitlePart], writtenAt: Timestamp) {
        self.file = file; self.title = title; self.writtenAt = writtenAt
    }

    static func path(for file: String) -> String { file + WireProtocol.sidecarSuffix }

    /// Sidecar endings: the current one first, then the one older servers wrote (still read).
    static let suffixes = [WireProtocol.sidecarSuffix, LegacyV1.sidecarSuffix]

    /// The media file name a sidecar name belongs to; nil if `name` is no sidecar.
    static func fileName(of name: String) -> String? {
        for s in suffixes where name.hasSuffix(s) && name.count > s.count { return String(name.dropLast(s.count)) }
        return nil
    }

    /// The sidecar that exists next to `file` (current name first); nil if there is none.
    static func existingPath(for file: String) -> String? {
        suffixes.map { file + $0 }.first { Posix.info($0)?.isFile == true }
    }

    /// Accepted `format` values: the current one and the one of servers before 2.0.
    static let formats = [Sidecar.formatName, LegacyV1.sidecarFormatName]

    /// nil if there is none; error if it is there but not readable (then do not overwrite).
    static func readFile(for file: String) throws -> SidecarPerFile? {
        guard let p = existingPath(for: file) else { return nil }
        guard let b = Posix.readFile(p, atMost: 1 << 20) else { throw SidecarError.unreadable(p) }
        let d = LegacyV1.storedData(Data(b))
        if var new = try? WireProtocol.decoder.decode(SidecarPerFile.self, from: d), formats.contains(new.format) {
            new.format = Sidecar.formatName
            new.title = new.title.map { t in var t = t; t.identity.dropImpossibleNumbers(); return t }
            return new
        }
        if let old = try? WireProtocol.decoder.decode(OldSidecar.self, from: d), formats.contains(old.format) {
            let first = old.files.first
            var identity = old.identity
            identity.dropImpossibleNumbers()
            return SidecarPerFile(
                file: FilePart(kind: first?.kind ?? TechnicalReader.fileKind(file), size: first?.size ?? 0,
                                 sha256: first?.sha256, paths: first?.paths ?? []),
                title: [TitlePart(titleId: old.titleId, kind: old.kind, playlist: first?.playlist, duration: first?.duration,
                                  identity: identity)],
                writtenAt: old.writtenAt)
        }
        throw SidecarError.unreadable(p)
    }

    /// Writes via a temporary file and `rename`, so readers never see half a file.
    func writeFile(for file: String) throws {
        let e = WireProtocol.encoder
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes, .prettyPrinted]
        let b = Array(try e.encode(self)) + [0x0A]
        let target = Self.path(for: file)
        try Posix.writeAtomic(target, b, like: file)
        // A sidecar under the old name is replaced by the new one.
        let old = file + LegacyV1.sidecarSuffix
        if Posix.info(old)?.isFile == true { try? FileManager.default.removeItem(atPath: old) }
    }
}

extension Identity {
    /// A sidecar is a file anybody can edit. What `PUT /titles/{id}/identity` refuses does not get in this way either:
    /// the matching calculates with these numbers.
    mutating func dropImpossibleNumbers() {
        if let y = year, !(1870...2100).contains(y) { year = nil }
        if let r = runtimeExpected, !(r >= 0 && PlaybackSeconds.plausible(r)) { runtimeExpected = nil }
        if let t = tmdbId, t < 1 { tmdbId = nil }
    }
}

/// Old form from main (one title, list `files`), for reading only. `CineviaProtocol.Sidecar`
/// has had the new form since the protocol-2 branch; this type holds the old one until the switch (docs/offen.md 19).
private struct OldSidecar: Decodable {
    struct SidecarFile: Decodable {
        var kind: FileKind
        var size: Int64
        var duration: Double?
        var sha256: String?
        var playlist: String?
        var paths: [String]
    }

    var format: String
    var titleId: String
    var kind: TitleKind
    var identity: Identity
    var files: [SidecarFile]
    var writtenAt: Timestamp

    enum CodingKeys: String, CodingKey {
        case format, titleId = "title_id", kind, identity, files, writtenAt = "written_at"
    }
}

enum SidecarError: Error, CustomStringConvertible {
    case unreadable(String)
    var description: String { switch self { case let .unreadable(p): "Sidecar \(p) is not readable" } }
}
