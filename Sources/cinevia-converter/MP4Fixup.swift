import Foundation

/// Adds to a finished MP4 file the configuration boxes `dac3` (AC-3) and `dec3` (E-AC-3) that
/// AVAssetWriter does not write on passthrough (ETSI TS 102 366 Annex F requires them; without `dec3`
/// AVFoundation ignores the E-AC-3 track entirely). Requires `moov` to be the last box
/// (AVAssetWriter without shouldOptimizeForNetworkUse); then only the tail of the file is rewritten.
enum MP4Fixup {
    enum Problem: Error, CustomStringConvertible {
        case moovNotAtEnd
        case structure(String)
        var description: String {
            switch self {
            case .moovNotAtEnd: return "moov is not at the end of the file, configuration boxes not added"
            case .structure(let s): return "MP4 structure: \(s)"
            }
        }
    }

    /// `boxes`: per audio track, in order of the `trak` boxes after the video track, (box name, content) or nil.
    /// Returns the number of boxes added.
    static func audioBoxesBackfill(path: String, boxes: [(String, Data)?]) throws -> Int {
        let fh = try FileHandle(forUpdating: URL(fileURLWithPath: path))
        defer { try? fh.close() }
        let size = Int(try fh.seekToEnd())
        // Walk the top-level boxes up to moov
        var p = 0
        var moov: (start: Int, length: Int)?
        while p + 8 <= size {
            try fh.seek(toOffset: UInt64(p))
            guard let header = try fh.read(upToCount: 16), header.count >= 8 else { break }
            var length = Int(be32(header, 0))
            let type = String(decoding: header[4..<8], as: UTF8.self)
            if length == 1, header.count >= 16 { length = Int(be64(header, 8)) }
            if length == 0 { length = size - p }
            if type == "moov" { moov = (p, length) }
            p += length
        }
        guard let moov else { throw Problem.structure("no moov") }
        guard moov.start + moov.length == size else { throw Problem.moovNotAtEnd }
        try fh.seek(toOffset: UInt64(moov.start))
        guard let old = try fh.read(upToCount: moov.length), old.count == moov.length else { throw Problem.structure("moov unreadable") }
        var audioIndex = -2   // first trak is video (-> -1), the first audio track gets 0
        var entered = 0
        let new = try patch(old, path: [], audioIndex: &audioIndex, boxes: boxes, entered: &entered)
        if entered == 0 { return 0 }
        try fh.truncate(atOffset: UInt64(moov.start))
        try fh.seek(toOffset: UInt64(moov.start))
        try fh.write(contentsOf: new)
        return entered
    }

    private static let container: Set<String> = ["moov", "trak", "mdia", "minf", "stbl"]

    /// Returns the box (including header) with the added child boxes.
    private static func patch(_ box: Data, path: [String], audioIndex: inout Int, boxes: [(String, Data)?], entered: inout Int) throws -> Data {
        guard box.count >= 8 else { return box }
        let type = String(decoding: box[box.startIndex + 4..<box.startIndex + 8], as: UTF8.self)
        let headerLength = be32(box, 0) == 1 ? 16 : 8
        var content = box.subdata(in: box.startIndex + headerLength..<box.endIndex)
        if type == "trak" { audioIndex += 1 }
        if container.contains(type) {
            content = try childrenPatch(content, path: path + [type], audioIndex: &audioIndex, boxes: boxes, entered: &entered)
        } else if type == "stsd" {
            // FullBox: version/flags (4) + entry_count (4), then the sample entries
            guard content.count >= 8 else { return box }
            let header = content.subdata(in: content.startIndex..<content.startIndex + 8)
            var items = try childrenPatch(content.subdata(in: content.startIndex + 8..<content.endIndex), path: path + [type], audioIndex: &audioIndex, boxes: boxes, entered: &entered)
            var d = header; d.append(items); content = d
            items.removeAll()
        } else if type == "ac-3" || type == "ec-3", audioIndex >= 0, audioIndex < boxes.count, let (name, data) = boxes[audioIndex] {
            // AudioSampleEntry: 28 bytes of fixed fields, then child boxes
            guard content.count >= 28 else { return box }
            let children = content.subdata(in: content.startIndex + 28..<content.endIndex)
            if !contains(children, name) {
                var kind = Data(); kind.be32(UInt32(8 + data.count)); kind.append(contentsOf: Array(name.utf8)); kind.append(data)
                content.append(kind)
                entered += 1
            }
        }
        var d = Data()
        if headerLength == 16 { d.be32(1); d.append(contentsOf: Array("\(type)".utf8)); d.be64(UInt64(16 + content.count)) } else { d.be32(UInt32(8 + content.count)); d.append(contentsOf: Array(type.utf8)) }
        d.append(content)
        return d
    }

    private static func childrenPatch(_ data: Data, path: [String], audioIndex: inout Int, boxes: [(String, Data)?], entered: inout Int) throws -> Data {
        var off = Data()
        var p = data.startIndex
        while p + 8 <= data.endIndex {
            var length = Int(be32(data, p - data.startIndex))
            if length == 1, p + 16 <= data.endIndex { length = Int(be64(data, p - data.startIndex + 8)) }
            if length == 0 { length = data.endIndex - p }
            guard length >= 8, p + length <= data.endIndex else { throw Problem.structure("box length in \(path.joined(separator: "/"))") }
            off.append(try patch(data.subdata(in: p..<p + length), path: path, audioIndex: &audioIndex, boxes: boxes, entered: &entered))
            p += length
        }
        return off
    }

    private static func contains(_ children: Data, _ name: String) -> Bool {
        var p = children.startIndex
        while p + 8 <= children.endIndex {
            let length = Int(be32(children, p - children.startIndex))
            if String(decoding: children[p + 4..<p + 8], as: UTF8.self) == name { return true }
            if length < 8 { return false }
            p += length
        }
        return false
    }

    static func be32(_ d: Data, _ o: Int) -> UInt32 { (0..<4).reduce(0) { $0 << 8 | UInt32(d[d.startIndex + o + $1]) } }
    static func be64(_ d: Data, _ o: Int) -> UInt64 { (0..<8).reduce(0) { $0 << 8 | UInt64(d[d.startIndex + o + $1]) } }
}

extension Data {
    mutating func be64(_ v: UInt64) { for s in stride(from: 56, through: 0, by: -8) { append(UInt8((v >> UInt64(s)) & 0xFF)) } }
}
