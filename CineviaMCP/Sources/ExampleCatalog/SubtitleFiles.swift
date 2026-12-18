import CineviaProtocol
import Foundation

/// Subtitle files next to the movie as tracks from 10001 (server session 40, task 34 item 2): as on the server
/// `GET /files/{id}/subtitles` (tracks from the tech info and files), `GET /files/{id}/subtitles/{track}` for the
/// files as WebVTT or original (`format=raw`), in negotiation and in `check_title`. The example server does not
/// deliver the tech info tracks (no media), only their list.
enum SubtitleFiles {
    struct Entry: Sendable {
        var track: SubtitleTrack
        var srt: String
        /// Recognized files (`recognize_subtitles`, Detect.swift) are already WebVTT.
        var vtt: String? = nil
    }

    /// The Divide (dat-0001): German SRT and English forced SRT next to the MKV.
    static let example: [String: [Entry]] = [
        "dat-0001": [
            Entry(track: SubtitleTrack(track: 10001, format: "srt", language: "ger", forced: false, standard: false, offered: ["webvtt", "raw"],
                                         sdh: false, file: "The Divide (2011).de.srt"),
                    srt: "1\n00:00:12,000 --> 00:00:14,500\nWo sind die anderen?\n\n2\n00:00:20,000 --> 00:00:22,000\nUnten im Keller.\n"),  // language-check: german-data (German subtitle)
            Entry(track: SubtitleTrack(track: 10002, format: "srt", language: "eng", forced: true, standard: false, offered: ["webvtt", "raw"],
                                         sdh: false, file: "The Divide (2011).en.forced.srt"),
                    srt: "1\n00:01:05,000 --> 00:01:07,000\n[Radio message in Russian]\n"),
        ],
    ]

    /// SRT -> WebVTT: drop the numbers, comma in the times becomes a dot.
    static func webvtt(_ srt: String) -> String {
        var out = "WEBVTT\n\n"
        for block in srt.components(separatedBy: "\n\n") {
            let lines = block.split(separator: "\n").map(String.init)
            guard let z = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            out += lines[z].replacingOccurrences(of: ",", with: ".") + "\n" + lines[(z + 1)...].joined(separator: "\n") + "\n\n"
        }
        return out
    }
}

extension Catalog {
    func subtitleFiles(_ id: String) -> [SubtitleTrack] { ((SubtitleFiles.example[id] ?? []) + (detected[id] ?? [])).map(\.track) }

    /// Tech info tracks and subtitle files; nil if the file does not exist.
    public func subtitles(_ id: String) -> [SubtitleTrack]? {
        guard let d = files[id] else { return nil }
        return d.tech.subtitles + subtitleFiles(id)
    }

    /// Text of a subtitle file: (media type, name, content); nil without file or track.
    public func subtitleText(_ id: String, track: Int, format: String) -> (type: String, name: String, text: String)? {
        guard files[id] != nil, let e = ((SubtitleFiles.example[id] ?? []) + (detected[id] ?? [])).first(where: { $0.track.track == track }) else { return nil }
        if let vtt = e.vtt { return ("text/vtt; charset=utf-8", e.track.file ?? "\(id)-track\(track).vtt", vtt) }
        return format == "raw" ? ("application/x-subrip; charset=utf-8", "\(id)-track\(track).srt", e.srt)
            : ("text/vtt; charset=utf-8", "\(id)-track\(track).vtt", SubtitleFiles.webvtt(e.srt))
    }
}
