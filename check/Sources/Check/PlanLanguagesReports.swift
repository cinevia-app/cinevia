import CineviaProtocol
import Foundation

/// S38 language codes (openapi.yaml, conventions: language codes) and S39 check reports
/// (`GET`/`PUT /titles/{id}/check-reports`).
extension Check {
    /// For the input forms in S38: as much as possible playable (also disc images, MPEG-2, DTS), so that
    /// a title with a German track can be found; suitability does not matter here.
    static let profileLanguages = """
    {"container": ["mkv", "mp4", "m2ts", "mpeg_ps", "iso", "img", "hls"], "video": ["h264", "hevc", "mpeg2", "vc1", "av1"],
     "hdr": ["sdr", "hdr10", "hlg", "dv5", "dv7", "dv8", "hdr10plus"],
     "audio": ["aac", "ac3", "eac3", "dts", "dtshd", "truehd", "pcm", "flac", "mp2", "opus"], "subtitles": ["pgs", "srt", "webvtt", "vobsub"]}
    """

    /// A language value in the output is ISO 639-2/B: three lowercase letters, already normalized.
    static func isBibliographic(_ s: String) -> Bool {
        s.count == 3 && LanguageCode.normalize(s) == s
    }

    func titleFull(_ id: String, _ t: String) async throws -> Title? {
        let a = try await client.request("GET", "/titles/\(id)", token: t)
        guard a.status == 200 else { return nil }
        return try? WireProtocol.decoder.decode(Title.self, from: a.data)
    }

    func s38() async throws {
        let t = try token()
        let title = try await allTitle()
        guard !title.isEmpty else { throw Skip(reason: "catalog empty") }
        // 1. Output: tracks of the variants in the B form.
        var wrong: [String: Int] = [:]
        var watched = 0
        var withGerman: String?
        let profile = try WireProtocol.decoder.decode(Capabilities.self, from: Data(Self.profileLanguages.utf8))
        let profileAudio = Set(profile.audio)
        /// Variant the profile can play, with a German track in a codec of the profile
        /// (otherwise the reason language would be justified).
        func germanPlayable(_ d: File) -> Bool {
            guard profile.container.contains(d.tech.container), let v = d.tech.video, profile.video.contains(v.codec) else { return false }
            return d.tech.audio.contains { a in
                LanguageCode.equal(a.language, "de") && (profileAudio.contains(a.codec) || a.core.map(profileAudio.contains) == true)
            }
        }
        // Output of the first 20 titles and those with an offer from S15; the loop keeps searching for the
        // title for the input forms, at most up to title 100.
        let ids = Array(k.offerTitle.prefix(10)) + title.prefix(Self.maxNegotiate).map(\.id).filter { !k.offerTitle.contains($0) }
        for (n, id) in ids.enumerated() {
            if n >= 20 + min(k.offerTitle.count, 10), withGerman != nil { break }
            guard let v = try await titleFull(id, t) else { continue }
            for d in v.variants {
                let values = (d.tech.audio.compactMap(\.language)) + (d.tech.subtitles.compactMap(\.language))
                for s in values {
                    watched += 1
                    if !Self.isBibliographic(s) { wrong[s, default: 0] += 1 }
                }
                if withGerman == nil, germanPlayable(d) { withGerman = v.id }
            }
        }
        guard watched > 0 else { throw Skip(reason: "no track with language in the first titles") }
        let list = wrong.sorted { $0.key < $1.key }.map { "\($0.key) (\($0.value)x)" }.joined(separator: ", ")
        check(wrong.isEmpty, "languages not as ISO 639-2/B: \(list); expected e.g. ger instead of de or deu")

        // 2. Input: languages in every form give the same rating.
        guard let id = withGerman else {
            k.hints.append("S38: no title with a playable German audio track; input forms not checked.")
            return
        }
        k.hints.append("S38: input forms de, ger, deu, de-DE checked on \(id) (playable German audio track).")
        var reasons: [String: [String]] = [:]
        var offerWrong: Set<String> = []
        for form in ["de", "ger", "deu", "de-DE"] {
            let body = Data("{\"title_id\": \"\(id)\", \"capabilities\": \(Self.profileLanguages), \"languages\": [\"\(form)\"]}".utf8)
            let a = try await client.request("POST", "/playback/negotiate", json: body, token: t)
            guard check(a.status == 200, "negotiate with languages [\(form)]: status \(a.status) instead of 200") else { continue }
            let r = try decode(NegotiateResponse.self, a, "negotiate")
            reasons[form] = r.offers.flatMap { ($0.limitations ?? []).map(\.code.rawValue) }.filter { $0 == "language" }
            for x in r.offers {
                for s in (x.audio ?? []).compactMap(\.language) + (x.subtitles ?? []).compactMap(\.language) where !Self.isBibliographic(s) {
                    offerWrong.insert(s)
                }
            }
        }
        let withReason = reasons.filter { !$0.value.isEmpty }.keys.sorted()
        check(withReason.isEmpty, "\(id) has German audio, but negotiate reports reason language for languages \(withReason.map { "[\($0)]" }.joined(separator: ", "))")
        check(offerWrong.isEmpty, "offers list languages not as ISO 639-2/B: \(offerWrong.sorted().joined(separator: ", "))")
    }

    func s39() async throws {
        let t = try token()
        let title = try await firstTitle()
        let a = try await client.request("GET", "/titles/\(title)/check-reports", token: t)
        if a.status == 404, Self.pathMissing(a) { throw Cancel(reason: "GET /titles/{id}/check-reports missing (404)") }
        guard check(a.status == 200, "GET /titles/\(title)/check-reports: status \(a.status) instead of 200") else { return }
        json(a, "GET /titles/{id}/check-reports")
        let list = try decode(Listing<CheckReport>.self, a, "GET /titles/{id}/check-reports")
        for b in list.items {
            let location = "report \(b.id ?? "?")"
            check(b.menus == .notChecked, "\(location): menus \(b.menus.rawValue) instead of not_checked")
            if let w = b.conflict { messages.append("\(location): \(w)") }
            check(b.titleId == nil || b.titleId == title, "\(location): title_id \(b.titleId ?? "") instead of \(title)")
        }
        let times = list.items.map(\.checkedAt)
        check(times == times.sorted(by: >), "reports not newest first: \(times)")
        let v = try await titleFull(title, t)
        if let newest = list.items.first {
            check(v?.lastCheck?.reportId == newest.id, "last_check in the title \(v?.lastCheck?.reportId ?? "missing") instead of \(newest.id ?? "?")")
        } else {
            check(v?.lastCheck == nil, "last_check set, but no reports")
        }
        let b = try await client.request("GET", "/titles/tit-nonexistent/check-reports", token: t)
        problem(b, 404, "not_found", "check reports for unknown title")

        // A contradictory report is rejected (writes nothing).
        guard let file = v?.variants.first?.id else { return }
        let wrong = CheckReport(fileId: file, checkedAt: "2026-11-08T00:00:00Z", device: .init(model: "proto-check"),
                                  software: .init(name: "proto-check", version: "0"), levels: [.inner], result: .passed,
                                  deviations: [.init(feature: "duration", expected: .whole(1), actual: .whole(2))])
        let c = try await client.request("PUT", "/titles/\(title)/check-reports", json: Self.encode(wrong), token: t)
        if c.status == 403 {
            k.hints.append("S39: token without maintain, PUT not checked.")
            return
        }
        problem(c, 400, "invalid_request", "PUT with result passed and a deviation")
    }
}
