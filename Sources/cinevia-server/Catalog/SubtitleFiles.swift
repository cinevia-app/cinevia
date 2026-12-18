import CineviaCore
import CineviaProtocol

/// Subtitles as a separate file next to the movie (server session 39, job 33 item 3): `Film (2001).srt`,
/// `Film (2001).de.srt`, `Film (2001).en.forced.ass`, `Film (2001).Deutsch.sdh.vtt`. They are not in the catalog;
/// the HLS remux finds them on request (one look into the folder) and serves them like the text tracks of an MKV as
/// WebVTT renditions in the group `ut` (HLS.swift). Image subtitles as files (`.sup`, `.idx`/`.sub`) are left out.
enum SubtitleFiles {
    struct File: Sendable, Equatable {
        var path: String
        /// File name without folder
        var name: String
        var format: SubtitleFormat
        /// ISO 639-2/B (`ger`) or nil if the name names no language
        var language: String?
        var forced: Bool
        /// for the hearing impaired (`sdh`, `cc`, `hi`): also describes sounds and music
        var sdh: Bool
        var size: UInt64
        var changed: Int64
        /// Recognized by the converter (`recognize_subtitles`, marker `ocr` in the name): a draft, marked as recognized in HLS.
        var detected = false
    }

    /// The server does not read anything larger (a feature film in SRT has 50 to 150 KB).
    static let atMostBytes = 8 << 20
    /// The master playlist lists no more files per movie.
    static let atMostFiles = 32

    static let suffixes: [String: SubtitleFormat] = ["srt": .srt, "ass": .ass, "ssa": .ass, "vtt": .webvtt]

    /// Language names that file names carry, apart from the codes themselves.
    static let languageNames: [String: String] = [
        "deutsch": "ger", "german": "ger", "englisch": "eng", "english": "eng", "franzoesisch": "fre", "french": "fre",   // language-check: german-data
        "francais": "fre", "français": "fre", "spanisch": "spa", "spanish": "spa", "espanol": "spa", "español": "spa",   // language-check: german-data
        "italienisch": "ita", "italian": "ita", "italiano": "ita", "niederlaendisch": "dut", "dutch": "dut",   // language-check: german-data
        "polnisch": "pol", "polish": "pol", "tuerkisch": "tur", "turkish": "tur", "russisch": "rus", "russian": "rus",   // language-check: german-data
        "japanisch": "jpn", "japanese": "jpn", "portugiesisch": "por", "portuguese": "por", "schwedisch": "swe",   // language-check: german-data
        "swedish": "swe", "daenisch": "dan", "danish": "dan", "norwegisch": "nor", "norwegian": "nor",   // language-check: german-data
        "finnisch": "fin", "finnish": "fin", "tschechisch": "cze", "czech": "cze", "ungarisch": "hun", "hungarian": "hun",   // language-check: german-data
    ]
    static let forcedWords: Set<String> = ["forced", "erzwungen", "foreign"]   // language-check: german-data
    static let sdhWords: Set<String> = ["sdh", "cc", "hi", "hoh"]

    /// Subtitle files for the movie `video` (full path), sorted by name. Only regular files in the same folder,
    /// no links (they could point out of the source), no hidden ones.
    /// `items`: the contents of the folder if the caller already has them (many movies in one folder).
    static func find(video: String, items: [String]? = nil) -> [File] {
        guard let dash = video.lastIndex(of: "/") else { return [] }
        let folder = String(video[..<dash]), name = String(video[video.index(after: dash)...])
        let base = name.lastIndex(of: ".").map { String(name[..<$0]) } ?? name
        guard !base.isEmpty else { return [] }
        var found: [File] = []
        for n in (items ?? Posix.items(folder)).sorted() where !n.hasPrefix(".") && n != name {
            guard let d = match(n, base: base) else { continue }
            let path = folder + "/" + n
            guard !Posix.isLink(path), let info = Posix.info(path), info.isFile, info.size <= atMostBytes else { continue }
            found.append(File(path: path, name: n, format: d.format, language: d.language, forced: d.forced, sdh: d.sdh,
                                  size: info.size, changed: info.changed, detected: detected(n, base: base)))
            if found.count == atMostFiles { break }
        }
        return found
    }

    /// Does `name` match the movie `base` (name without extension)? Then format, language and markers from the parts in between.
    static func match(_ name: String, base: String) -> (format: SubtitleFormat, language: String?, forced: Bool, sdh: Bool)? {
        guard let point = name.lastIndex(of: "."), let format = suffixes[name[name.index(after: point)...].lowercased()] else { return nil }
        let without = name[..<point]
        // exactly the movie, or the movie, a dot and markers (not "Film 2.srt" for "Film")
        guard without == base || without.hasPrefix(base + ".") else { return nil }
        var language: String?, forced = false, sdh = false
        for part in without.dropFirst(base.count).split(separator: ".") {
            let t = part.lowercased()
            if forcedWords.contains(t) { forced = true; continue }
            if sdhWords.contains(t) { sdh = true; continue }
            if isDetected(t) { continue }
            if language == nil, let s = languageCode(t) { language = s }
        }
        return (format, language, forced, sdh)
    }

    /// Marker `ocr` or `ocr-2` to `ocr-9` (Catalog.detectedPath).
    static func isDetected(_ t: String) -> Bool { t == "ocr" || (t.count == 5 && t.hasPrefix("ocr-") && t.last!.isNumber) }

    /// Does the name carry the marker `ocr` (result of `recognize_subtitles`)?
    static func detected(_ name: String, base: String) -> Bool {
        guard let point = name.lastIndex(of: "."), name.hasPrefix(base + ".") else { return false }
        return name[name.index(name.startIndex, offsetBy: base.count)..<point].split(separator: ".").contains { isDetected($0.lowercased()) }
    }

    /// `de`, `ger`, `deu`, `de-DE`, `pt_BR`, `deutsch` -> ISO 639-2/B; otherwise nil (not a language part).
    static func languageCode(_ t: String) -> String? {
        if let s = languageNames[t] { return s }
        let header = t.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? t
        guard (2...3).contains(header.count), header.allSatisfy({ $0.isASCII && $0.isLetter }) else { return nil }
        guard let n = LanguageCode.normalize(header), LanguageCode.twoLetters(n) != nil || LanguageCode.special.contains(n) else { return nil }
        return n
    }

    // MARK: As tracks (server session 40)

    /// The files as tracks for `/subtitles` and negotiation: numbers from `SubtitleTrack.firstFileTrack` in the
    /// order of `find` (the same as `s<n>` in HLS), outside the numbers of the tech info (Matroska tracks,
    /// PIDs up to 8191, VobSub substreams). Served as WebVTT and as the original (`raw`).
    static func tracks(_ files: [File]) -> [SubtitleTrack] {
        files.enumerated().map { i, d in
            SubtitleTrack(track: SubtitleTrack.firstFileTrack + i, format: d.format, language: d.language, forced: d.forced,
                           standard: false, offered: [.webvtt, .raw], sdh: d.sdh, file: d.name, detected: d.detected ? true : nil)
        }
    }

    /// The file for the track number, nil outside the file tracks.
    static func file(track: Int, in files: [File]) -> File? {
        let i = track - SubtitleTrack.firstFileTrack
        return files.indices.contains(i) ? files[i] : nil
    }

    /// Media type of the original for `format=raw`.
    static func mediaType(_ f: SubtitleFormat) -> String {
        switch f {
        case .ass: "text/x-ssa; charset=utf-8"
        case .webvtt: "text/vtt; charset=utf-8"
        default: "application/x-subrip; charset=utf-8"
        }
    }

    // MARK: Reading

    enum Problem: Error, Equatable { case unreadable(String) }

    /// The file as a track as if from an MKV: SRT as `S_TEXT/UTF8`, ASS/SSA as `S_TEXT/ASS` (events in the
    /// Matroska form, `Subtitle.assText`), WebVTT as `S_TEXT/WEBVTT`. Times in ns from the start of the movie.
    static func readFile(_ d: File) throws -> Subtitle.MediaTrack {
        guard let b = Posix.readFile(d.path, atMost: atMostBytes) else { throw Problem.unreadable(d.name) }
        let text = Self.text(b)
        let items: [Subtitle.Entry]
        let codec: String
        switch d.format {
        case .ass: (codec, items) = ("S_TEXT/ASS", ass(text))
        case .webvtt: (codec, items) = ("S_TEXT/WEBVTT", cues(text))
        default: (codec, items) = ("S_TEXT/UTF8", cues(text))
        }
        return Subtitle.MediaTrack(codecID: codec, codecPrivate: nil, language: d.language, items: items.sorted { $0.start < $1.start })
    }

    /// UTF-8 (with or without BOM), UTF-16 with BOM, otherwise Windows-1252 (older SRT from Europe). Without Foundation
    /// encodings, which would need ICU in the static Linux build.
    static func text(_ b: [UInt8]) -> String {
        if b.starts(with: [0xEF, 0xBB, 0xBF]) { return String(decoding: b.dropFirst(3), as: UTF8.self) }
        if b.starts(with: [0xFF, 0xFE]) || b.starts(with: [0xFE, 0xFF]) {
            let le = b[0] == 0xFF
            var units: [UInt16] = []
            units.reserveCapacity(b.count / 2)
            var i = 2
            while i + 1 < b.count { units.append(le ? UInt16(b[i]) | UInt16(b[i + 1]) << 8 : UInt16(b[i]) << 8 | UInt16(b[i + 1])); i += 2 }
            return String(decoding: units, as: UTF16.self)
        }
        // valid UTF-8 comes back unchanged (String(validating:) only from macOS 15)
        let utf8 = String(decoding: b, as: UTF8.self)
        if utf8.utf8.elementsEqual(b) { return utf8 }
        var s = ""
        s.unicodeScalars.reserveCapacity(b.count)
        for x in b {
            let u: UInt32 = (0x80...0x9F).contains(x) ? cp1252[Int(x - 0x80)] : UInt32(x)
            s.unicodeScalars.append(Unicode.Scalar(u) ?? "\u{FFFD}")
        }
        return s
    }

    /// Windows-1252 0x80 to 0x9F (undefined positions as in Latin-1).
    static let cp1252: [UInt32] = [0x20AC, 0x81, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021, 0x02C6, 0x2030, 0x0160, 0x2039, 0x0152,
                                   0x8D, 0x017D, 0x8F, 0x90, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014, 0x02DC, 0x2122,
                                   0x0161, 0x203A, 0x0153, 0x9D, 0x017E, 0x0178]

    /// SRT and WebVTT: a line with `-->` starts an entry, the lines up to the next empty line are its text.
    /// Numbers, header (`WEBVTT`), `NOTE`, `STYLE` and `REGION` blocks are dropped; so are settings after the end time.
    static func cues(_ text: String) -> [Subtitle.Entry] {
        var out: [Subtitle.Entry] = []
        var lines = text.replacing("\r\n", with: "\n").replacing("\r", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)[...]
        while let z = lines.popFirst() {
            guard let arrow = z.firstRange(of: "-->") else { continue }
            let right = z[arrow.upperBound...].trimmingPrefix(while: { $0 == " " || $0 == "\t" })
            guard let from = time(z[..<arrow.lowerBound]), let to = time(right.prefix { $0 != " " && $0 != "\t" }) else { continue }
            var content: [Substring] = []
            while let n = lines.first, !n.trimmingPrefix(while: { $0 == " " || $0 == "\t" }).isEmpty {
                // a missing blank line before the next entry: stop there
                if n.contains("-->") { break }
                content.append(n); lines.removeFirst()
            }
            guard to > from, !content.isEmpty else { continue }
            out.append(.init(start: from, end: to, data: Array(content.joined(separator: "\n").utf8)))
        }
        return out
    }

    /// `hh:mm:ss,mmm`, `hh:mm:ss.mmm`, `mm:ss.mmm` (WebVTT), hours also with one or more digits -> ns.
    static func time<S: StringProtocol>(_ raw: S) -> Int64? {
        let t = raw.withoutBorder(" \t")
        let parts = t.split(separator: ":", omittingEmptySubsequences: false)
        guard (2...3).contains(parts.count) else { return nil }
        let sec = parts.last!.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "," || $0 == "." })
        guard (1...2).contains(sec.count), let s = Int64(sec[0]), s < 60 else { return nil }
        var ms: Int64 = 0
        if sec.count == 2 {
            let f = sec[1].prefix(3)
            guard !f.isEmpty, let w = Int64(f) else { return nil }
            ms = w * [100, 10, 1][f.count - 1]
        }
        let numbers = parts.dropLast().map { Int64($0) }
        guard numbers.allSatisfy({ $0 != nil && $0! >= 0 }) else { return nil }
        let h = parts.count == 3 ? numbers[0]! : 0, m = numbers.last!!
        guard m < 60 else { return nil }
        return ((h * 3600 + m * 60 + s) * 1000 + ms) * 1_000_000
    }

    /// ASS/SSA: `Dialogue:` lines in the `[Events]` section after the `Format:` line (default: Layer, Start, End,
    /// Style, Name, MarginL, MarginR, MarginV, Effect, Text). The text keeps its commas.
    static func ass(_ text: String) -> [Subtitle.Entry] {
        var format = ["layer", "start", "end", "style", "name", "marginl", "marginr", "marginv", "effect", "text"]
        var out: [Subtitle.Entry] = []
        var events = false
        for line in text.replacing("\r\n", with: "\n").replacing("\r", with: "\n").split(separator: "\n") {
            let z = line.trimmingPrefix(while: { $0 == " " || $0 == "\t" })
            if z.hasPrefix("[") { events = z.lowercased().hasPrefix("[events]"); continue }
            guard events, let double = z.firstIndex(of: ":") else { continue }
            let kind = z[..<double].lowercased(), rest = z[z.index(after: double)...]
            if kind == "format" {
                format = rest.split(separator: ",").map { $0.withoutBorder(" \t").lowercased() }
                continue
            }
            guard kind == "dialogue", let iText = format.firstIndex(of: "text"), let iStart = format.firstIndex(of: "start"),
                  let iEnd = format.firstIndex(of: "end") else { continue }
            let fields = rest.split(separator: ",", maxSplits: iText, omittingEmptySubsequences: false)
            guard fields.count == iText + 1, let from = assTime(fields[iStart]), let to = assTime(fields[iEnd]), to > from else { continue }
            // Matroska form for `Subtitle.assText`: eight fields before the text
            out.append(.init(start: from, end: to, data: Array(("0,0,,,,,,," + fields[iText]).utf8)))
        }
        return out
    }

    /// `h:mm:ss.cc` (hundredths)
    static func assTime(_ raw: Substring) -> Int64? { time(raw) }
}

extension SubtitleFiles {
    /// Read files in memory (per path, size and modification time), emptied after idle time like the others.
    actor Store: Clipboard {
        static let atMost = 8
        private var items: [(key: String, track: Subtitle.MediaTrack)] = []
        private var last = RequestLimit.clock()

        func track(_ d: File) throws -> Subtitle.MediaTrack {
            let s = "\(d.path)|\(d.size)|\(d.changed)"
            last = RequestLimit.clock()
            if let i = items.firstIndex(where: { $0.key == s }) {
                let e = items.remove(at: i)
                items.append(e)
                return e.track
            }
            let new = try SubtitleFiles.readFile(d)
            items.append((s, new))
            if items.count > Self.atMost { items.removeFirst() }
            return new
        }

        func savedStates(now: Double) -> [SavedState] {
            [SavedState(name: "subtitle_files", items: items.count, bytes: items.reduce(0) { $0 + $1.track.bytes },
                           limitItems: Self.atMost, idle: items.isEmpty ? nil : now - last)]
        }

        func empty(afterIdle seconds: Double, now: Double) -> Int {
            guard !items.isEmpty, now - last >= seconds else { return 0 }
            let r = items.reduce(0) { $0 + $1.track.bytes }
            items = []
            return r
        }
    }
}
