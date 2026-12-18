import CineviaProtocol
import Foundation

extension Check {
    /// Engine client that supports DTS only as core (like the app since engine 54): `audio_limited`.
    static let profileDTSRestricted = """
    {"container": ["mkv", "mp4", "m2ts"], "video": ["h264", "hevc"], "hdr": ["sdr", "hdr10", "hlg"],
     "audio": ["aac", "ac3", "eac3", "dts", "dtshd"], "audio_limited": ["dts", "dtshd"], "subtitles": ["pgs", "webvtt"],
     "max_bitrate": 200000000, "max_resolution": {"width": 3840, "height": 2160}}
    """

    /// S79 (server session 76, job 70, read-only): companion audio. Looks among the disc images from S41 and the sample
    /// for a variant with tracks from 20001 up; checks ID, source track, audio file, stream, negotiation and overview.
    func s79() async throws {
        let t = try token()
        guard k.info?.extensions.contains(.companionAudio) == true else { throw Skip(reason: "server does not list companion_audio") }
        var found: (title: String, file: File)?
        for (title, d) in k.discImages where d.tech.audio.contains(where: { $0.track >= AudioTrack.firstCompanionTrack }) {
            found = (title, d); break
        }
        var read = 0
        if found == nil {
            search: for x in try await sample() {
                read += 1
                let a = try await client.request("GET", "/titles/\(x.id)", token: t)
                guard a.status == 200, let v = try? WireProtocol.decoder.decode(Title.self, from: a.data) else { continue }
                for d in v.variants where d.tech.audio.contains(where: { $0.track >= AudioTrack.firstCompanionTrack }) {
                    found = (v.id, d); break search
                }
            }
        }
        guard let (title, d) = found else { throw Skip(reason: "no variant with companion audio (S41 and \(read) titles of the sample)") }
        let location = "\(d.id)"
        let own = Dictionary(d.tech.audio.filter { $0.fileId == nil }.map { ($0.track, $0) }, uniquingKeysWith: { a, _ in a })
        var audioFiles = Set<String>()
        for s in d.tech.audio where s.track >= AudioTrack.firstCompanionTrack {
            check(s.codec == .eac3, "\(location) track \(s.track): codec \(s.codec.rawValue) instead of eac3")
            guard check(s.fileId != nil && s.fileId != d.id, "\(location) track \(s.track): without file_id"), let id = s.fileId else { continue }
            audioFiles.insert(id)
            if let q = s.derivedFrom {
                let source = own[q]
                check(source != nil && [.dts, .dtshd, .truehd].contains(source!.codec),
                       "\(location) track \(s.track): derived_from \(q) is not a DTS/TrueHD track of the variant")
                check(source?.language == s.language, "\(location) track \(s.track): language \(s.language ?? "-") instead of \(source?.language ?? "-") of the source track")
            }
        }
        check(d.tech.audio.filter { $0.fileId == nil }.allSatisfy { $0.track < AudioTrack.firstCompanionTrack }, "\(location): own track from 20001 up")
        // The audio file: its own ID, role companion_audio, never a variant of the title
        let f = try await client.request("GET", "/titles/\(title)/variants", token: t)
        let variants = (try? WireProtocol.decoder.decode([File].self, from: f.data)).map { $0.map(\.id) } ?? []
        for id in audioFiles.sorted() {
            check(!variants.contains(id), "\(id): audio file listed in /titles/\(title)/variants")
            let a = try await client.request("GET", "/files/\(id)", token: t)
            guard check(a.status == 200, "GET /files/\(id): status \(a.status)"),
                  let td = try? WireProtocol.decoder.decode(File.self, from: a.data) else { continue }
            check(td.role == .companionAudio && td.tech.container == .mka && td.tech.video == nil,
                   "\(id): role \(td.role.rawValue), container \(td.tech.container.rawValue), video \(td.tech.video == nil ? "none" : "present")")
            let s = try await client.request("GET", "/files/\(id)/stream", header: ["Range": "bytes=0-3"], token: t)
            check(s.status == 206 && [UInt8](s.data) == [0x1A, 0x45, 0xDF, 0xA3], "\(id)/stream: status \(s.status), no EBML header")
        }
        // Negotiation: DTS only limited -> the companion audio track with its own URL
        if let response = try await handle(title, Self.profileDTSRestricted).1, let x = response.offers.first(where: { $0.fileId == d.id }) {
            let b = (x.audio ?? []).filter { $0.track >= AudioTrack.firstCompanionTrack }
            if check(!b.isEmpty, "\(location) with audio_limited [dts, dtshd]: no track from 20001 up in offer \(x.kind.rawValue)") {
                for s in b where x.kind != .remux {
                    check(s.url?.contains("/files/\(s.fileId ?? "?")/stream") == true, "\(location) track \(s.track): url \(s.url ?? "-")")
                }
            }
        } else {
            k.hints.append("S79: no offer for \(location) with audio_limited.")
        }
        // Overview: with at most affected (needs read)
        let u = try await client.request("GET", "/jobs/overview", token: t)
        if u.status == 200, let ue = try? WireProtocol.decoder.decode(JobOverview.self, from: u.data) {
            if check(ue.companionAudio != nil, "GET /jobs/overview without companion_audio"), let b = ue.companionAudio {
                check(b.with >= 1 && b.with <= b.affected, "overview.companion_audio: with \(b.with), affected \(b.affected)")
            }
        }
        k.hints.append("S79: \(location) with \(audioFiles.count) audio file(s), tracks \(d.tech.audio.filter { $0.track >= AudioTrack.firstCompanionTrack }.map(\.track)).")
    }
}
