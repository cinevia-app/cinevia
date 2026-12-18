#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

import CineviaProtocol

/// The JSON shapes of the API come from CineviaProtocol (protocol/openapi.yaml). Only the server's
/// additions that are not (yet) in the description on main are here.

/// A protocol type with additional fields on the same level. For `key_fingerprint`
/// (docs/offen.md 8), until CineviaProtocol has the field on main (branch protokoll-2). // language-check: german-data
struct WithAddition<Value: Encodable>: Encodable {
    var value: Value
    var addition: [String: String?]

    struct LookupKey: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    func encode(to encoder: Encoder) throws {
        try value.encode(to: encoder)
        var c = encoder.container(keyedBy: LookupKey.self)
        for (k, v) in addition { try c.encodeIfPresent(v, forKey: LookupKey(stringValue: k)) }
    }
}

extension PairingRequest {
    static let deviceKinds = Set(DeviceKind.known.map(\.rawValue))
}

extension Token {
    init(_ t: AccessGrant.Token) {
        self.init(id: t.id, name: t.name, deviceId: t.device.map { "ger-\($0)" }, permissions: t.permissions,
                  createdAt: TimeFormat.iso(t.created), lastUsed: t.lastUsed.map(TimeFormat.iso),
                  validUntil: t.validUntil.map(TimeFormat.iso))
    }
}

enum MediaKind {
    static let video: Set<String> = ["mkv", "mk3d", "mp4", "m4v", "mov", "m2ts", "mts", "ts", "avi", "webm", "vob", "mpg", "mpeg", "wmv"]
    static let discImage: Set<String> = ["iso", "img", "udf"]
    static let audio: Set<String> = ["mka", "flac", "mp3", "m4a", "aac", "ac3", "dts", "wav"]
    static let subtitles: Set<String> = ["srt", "ass", "ssa", "sup", "sub", "idx", "vtt"]

    static func suffix(_ name: String) -> String {
        guard let p = name.lastIndex(of: "."), p != name.startIndex else { return "" }
        return name[name.index(after: p)...].lowercased()
    }

    static func kind(_ name: String) -> String {
        let e = suffix(name)
        if video.contains(e) { return "video" }
        if discImage.contains(e) { return "disc_image" }
        if audio.contains(e) { return "audio" }
        if subtitles.contains(e) { return "subtitles" }
        return "other"
    }

    static func contentType(_ name: String) -> String {
        switch suffix(name) {
        case "mkv", "mk3d": "video/x-matroska"
        case "mka": "audio/x-matroska"
        case "mp4", "m4v": "video/mp4"
        case "mov": "video/quicktime"
        case "m2ts", "mts", "ts": "video/mp2t"
        case "webm": "video/webm"
        case "avi": "video/x-msvideo"
        case "vob", "mpg", "mpeg": "video/mpeg"
        case "iso": "application/x-iso9660-image"
        case "srt": "application/x-subrip"
        case "vtt": "text/vtt"
        case "flac": "audio/flac"
        case "mp3": "audio/mpeg"
        case "m4a": "audio/mp4"
        case "jpg", "jpeg": "image/jpeg"
        case "png": "image/png"
        case "json": "application/json"
        case "txt", "nfo": "text/plain; charset=utf-8"
        default: "application/octet-stream"
        }
    }
}

enum JSON {
    static func decode<T: Decodable>(_ type: T.Type, _ data: [UInt8]) throws -> T {
        try WireProtocol.decoder.decode(type, from: Data(data))
    }

    /// Short message for `detail` instead of the decoder's long description.
    static func message(_ f: Error) -> Message {
        func path(_ p: [CodingKey], _ k: CodingKey? = nil) -> String {
            (p + (k.map { [$0] } ?? [])).map { $0.intValue.map(String.init) ?? $0.stringValue }.joined(separator: ".")
        }
        switch f as? DecodingError {
        case let .keyNotFound(k, c)?: return Message("json_field_missing", ["field": .text(path(c.codingPath, k))])
        case let .typeMismatch(_, c)?, let .valueNotFound(_, c)?:
            return Message("json_wrong_type", ["field": .text(path(c.codingPath))])
        case let .dataCorrupted(c)?:
            return c.codingPath.isEmpty ? Message("json_invalid") : Message("json_value_invalid", ["field": .text(path(c.codingPath))])
        default: return Message("json_invalid")
        }
    }

    static func encode<T: Encodable>(_ value: T) -> [UInt8] {
        (try? Array(WireProtocol.encoder.encode(value))) ?? Array("{}".utf8)
    }
}
