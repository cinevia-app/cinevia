import CineviaCore
import CineviaProtocol
import NIOCore
import NIOHTTP1

/// `GET /files/{id}/chapters` and `GET /files/{id}/subtitles` (protocol/reconciliation.md R3).
/// Chapters with times from Matroska (Chapters), Blu-ray (PlayListMarks of the playlist), DVD (PTT_SRPT and
/// cell times of the IFO) and MP4 (chapter track `chap` or Nero `chpl`). Subtitles: the tracks
/// from the technical data with `offered` (Catalog/Subtitle.swift); `/subtitles/{track}` delivers them.
extension RequestHandler {
    func chapters(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String) {
        guard let n = AccessGrant.number(id, prefix: "dat-") else {
            return failure(context, k, .notFound, "not_found", Message("file_unknown", ["file_id": .text(id)]))
        }
        let playlist = Query(k.uri).earliest("playlist")
        if let playlist, Int(playlist) == nil { return invalid(context, k, "playlist", Message("integer")) }
        // Angles have the same chapters; the value is only checked
        let angle = AngleChoice.readFile(Query(k.uri))
        let catalog = services.catalog
        let p = context.eventLoop.makePromise(of: [ChapterInfo]?.self)
        p.completeWithTask {
            guard let place = try catalog.place(variant: n), let d = try catalog.file(n, reachable: [:]) else { return nil }
            guard catalog.sourceReachable(place) else { throw DeliveryError.sourceMissing(place.source) }
            // File gone, sidecar still there (available_reason disc_image_missing): 404 like the stream
            guard Posix.info(place.fullPath) != nil else { throw catalog.missingError(place) }
            return try await Self.chapterRead(place.fullPath, tech: d.tech, playlist: playlist.flatMap { Int($0) }, angle: angle)
        }
        p.futureResult.assumeIsolated().whenComplete { result in
            switch result {
            case .success(nil): self.failure(context, k, .notFound, "not_found", Message("file_unknown", ["file_id": .text(id)]))
            case let .success(list?): self.json(context, k, .ok, JSON.encode(Listing(list)))
            case let .failure(HLS.Problem.unknown(was)): self.failure(context, k, .notFound, "not_found", was)
            case let .failure(w as AngleChoice): self.invalid(context, k, "angle", w.message)
            case let .failure(DeliveryError.moving(s)):
                self.moving(context, k, id, seconds: s)
            case .failure(DeliveryError.fileMissing):
                self.failure(context, k, .notFound, "not_found", Message("file_missing", ["file_id": .text(id)]))
            case let .failure(DeliveryError.sourceMissing(q)):
                var h = HTTPHeaders()
                h.add(name: "retry-after", value: "60")
                self.failure(context, k, .serviceUnavailable, "source_unreachable", Message("source_unreachable", ["source_id": .text(q)]), header: h)
            case let .failure(f):
                self.services.logger.warning("Chapters \(id): \(f)")
                self.failure(context, k, .internalServerError, "file_unreadable", Message("file_unreadable", ["file_id": .text(id)]))
            }
        }
    }

    /// `angle` (from 1) is checked against the angles of the playlist or the title (`AngleChoice`).
    static func chapterRead(_ path: String, tech: Tech, playlist: Int?, angle: Int = 1) async throws -> [ChapterInfo] {
        func list(_ c: [Chapter]) -> [ChapterInfo] {
            c.filter { !$0.isHidden && $0.isEnabled }.enumerated().map { i, c in
                ChapterInfo(number: i + 1, start: (c.start.seconds * 1000).rounded() / 1000, title: c.title)
            }
        }
        switch TechnicalReader.fileKind(path) {
        case .mkv:
            try AngleChoice.check(angle, count: 1)
            return list(try await Matroska.header(try LocalFile(path: path)).chapters)
        case .iso, .img:
            let fs = try await DiscImage.openFile(try LocalFile(path: path))
            let files = try await DiscImageFiles.openFile(fs)
            guard let disc = try? await BlurayDisc.open(files) else {
                // DVD: the variant's title (`title-<n>`), otherwise the main feature; `playlist` is the title number
                guard let dvd = try? await DVDDisc.open(files) else { try AngleChoice.check(angle, count: 1); return [] }
                let name = playlist.map { "title-\($0)" } ?? tech.playlist?.name
                guard let t = name.flatMap({ n in dvd.title.first { $0.name == n } }) ?? (playlist == nil ? dvd.mainTitle : nil) else {
                    throw HLS.Problem.unknown(Message("dvd_title_unknown", ["title": .text(playlist.map(String.init) ?? "")]))
                }
                try AngleChoice.check(angle, count: t.angle)
                return t.chapterStarts.enumerated().map { i, s in ChapterInfo(number: i + 1, start: (s * 1000).rounded() / 1000, title: nil) }
            }
            let number = playlist ?? tech.playlist?.number
            let p = number.flatMap { n in disc.playlists.first { Int($0.name.prefix { $0 != "." }) == n } } ?? (playlist == nil ? disc.mainPlaylist : nil)
            guard let p else { throw HLS.Problem.unknown(Message("playlist_unknown", ["playlist": playlist.map { .whole($0) } ?? .text("")])) }
            try AngleChoice.check(angle, count: p.angle)
            return list(p.chapters)
        case .mp4, "mov":
            try AngleChoice.check(angle, count: 1)
            return list(try await MP4.chapters(try LocalFile(path: path)))
        default:
            try AngleChoice.check(angle, count: 1)
            return []
        }
    }

    func subtitles(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String) {
        guard let n = AccessGrant.number(id, prefix: "dat-") else {
            return failure(context, k, .notFound, "not_found", Message("file_unknown", ["file_id": .text(id)]))
        }
        let catalog = services.catalog
        inPool(context, k, { () throws -> [SubtitleTrack]? in
            guard let d = try catalog.file(n, reachable: [:]) else { return nil }
            let tracks = d.tech.subtitles.map { s -> SubtitleTrack in
                var s = s
                s.offered = Subtitle.offered(s.format, container: d.tech.container)
                return s
            }
            // Subtitle files next to the movie (server session 40): tracks from 10001, like s<n> in HLS
            let files = try catalog.place(variant: n).map { SubtitleFiles.find(video: $0.fullPath) } ?? []
            return tracks + SubtitleFiles.tracks(files)
        }) { tracks in
            guard let tracks else { return self.failure(context, k, .notFound, "not_found", Message("file_unknown", ["file_id": .text(id)])) }
            self.json(context, k, .ok, JSON.encode(Listing(tracks)))
        }
    }

    /// `GET /files/{id}/subtitles/{track}`: `format` (webvtt, raw, images) or `Accept: text/vtt`,
    /// otherwise the first offered one. VobSub: `raw` is the `.sub`, `raw&part=idx` the matching `.idx`.
    /// With `image` the PNG display `/subtitles/{track}/images/{number}` (server session 26).
    func subtitleRead(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ trackText: String, image: String? = nil) {
        guard let n = AccessGrant.number(id, prefix: "dat-") else {
            return failure(context, k, .notFound, "not_found", Message("file_unknown", ["file_id": .text(id)]))
        }
        let query = Query(k.uri)
        let requested = image != nil ? "images" : query.earliest("format")
        let imageNumber = image.flatMap { Int($0) }
        if let image, imageNumber == nil || imageNumber! < 0 {
            return failure(context, k, .notFound, "not_found", Message("subtitle_image_unknown", ["number": .text(image), "track": .text(trackText), "file_id": .text(id)]))
        }
        if let requested, !["webvtt", "raw", "images"].contains(requested) {
            return invalid(context, k, "format", Message("one_of", ["values": .list([.text("webvtt"), .text("raw"), .text("images")])]))
        }
        let part = query.earliest("part")
        if let part, part != "idx" { return invalid(context, k, "part", Message("only_idx")) }
        // `rendering=ocr` (images only, server session 46): dark text on white, twice the size, for `recognize_subtitles`
        let rendering = query.earliest("rendering")
        if let rendering, rendering != "ocr" || image == nil {
            return invalid(context, k, "rendering", Message("one_of", ["values": .list([.text("ocr")])]))
        }
        let ocr = rendering == "ocr"
        // `border` (server session 51, only with `rendering=ocr`): white border in pixels around the double-size image.
        // tesseract loses characters that touch the image edge (Blu-ray: "here do" instead of "Where do", docs/converter.md 11)
        let borderText = query.earliest("border")
        let border = borderText.flatMap(Int.init) ?? 0
        if borderText != nil, !ocr || Int(borderText!) == nil || !(0...PNG.atMostBorder).contains(border) {
            return invalid(context, k, "border", Message("range_between", ["from": .whole(0), "to": .whole(PNG.atMostBorder)]))
        }
        let angle = AngleChoice.readFile(query)
        let catalog = services.catalog, store = services.subtitles, images = services.subtitleImages, fileStore = services.subtitleFiles
        let accepted = k.headers["accept"].joined(separator: ",")
        struct Response: Sendable { var type: String; var name: String; var body: [UInt8] }
        enum Outcome: Sendable { case noFile, noTrack, noImage, not([String]), done(Response), beingRead(Double, Int), angle(AngleChoice) }
        let p = context.eventLoop.makePromise(of: Outcome.self)
        p.completeWithTask {
            guard let place = try catalog.place(variant: n), let d = try catalog.file(n, reachable: [:]) else { return .noFile }
            guard catalog.sourceReachable(place) else { throw DeliveryError.sourceMissing(place.source) }
            // File gone, sidecar still there (available_reason disc_image_missing): 404 like the stream,
            // and before the track and format check (406)
            guard Posix.info(place.fullPath) != nil else { throw catalog.missingError(place) }
            // Angle: only meaningful for tracks from the title stream of a disc image, otherwise only 1
            do { try AngleChoice.check(angle, count: d.tech.playlist?.angle) } catch let w as AngleChoice { return .angle(w) }
            guard let number = Int(trackText) else { return .noTrack }
            if number >= SubtitleTrack.firstFileTrack {
                // Subtitle file next to the movie: WebVTT or the original (converted to UTF-8), no images
                guard let file = SubtitleFiles.file(track: number, in: SubtitleFiles.find(video: place.fullPath)) else {
                    return .noTrack
                }
                let offered = ["webvtt", "raw"]
                // WebVTT if not specified (as for text tracks from MKV), `images` does not exist (406 as there)
                let format = requested ?? "webvtt"
                guard offered.contains(format) else { return .not(offered) }
                let base = "\(id)-track\(number)"
                if format == "raw" {
                    guard let b = Posix.readFile(file.path, atMost: SubtitleFiles.atMostBytes) else {
                        throw SubtitleFiles.Problem.unreadable(file.name)
                    }
                    let suffix = file.name.lastIndex(of: ".").map { String(file.name[file.name.index(after: $0)...]).lowercased() } ?? "srt"
                    return .done(Response(type: SubtitleFiles.mediaType(file.format), name: base + "." + suffix,
                                           body: Array(SubtitleFiles.text(b).utf8)))
                }
                let s = try await fileStore.track(file)
                return .done(Response(type: "text/vtt; charset=utf-8", name: base + ".vtt", body: Array(Subtitle.webvtt(s).utf8)))
            }
            guard let track = d.tech.subtitles.first(where: { $0.track == number }) else { return .noTrack }
            let offered = Subtitle.offered(track.format, container: d.tech.container).map(\.rawValue)
            let format = requested ?? (accepted.contains("text/vtt") ? "webvtt"
                : accepted.contains("application/json") && offered.contains("images") ? "images" : offered.first)
            guard let format, offered.contains(format) else { return .not(offered) }
            let s: Subtitle.MediaTrack
            do {
                s = try await store.track(place.fullPath, size: place.size, changed: place.changed, number: number, tech: d.tech, angle: angle)
            } catch let StreamSubtitle.Problem.beingRead(fraction, before) {
                return .beingRead(fraction, before)
            }
            let base = "\(id)-track\(number)"
            if format == "webvtt" { return .done(Response(type: "text/vtt; charset=utf-8", name: base + ".vtt", body: Array(Subtitle.webvtt(s).utf8))) }
            if format == "images" {
                guard let imageNumber else {
                    let plan = BitmapSubtitle.schedule(s, track: number, base: "/api/v2/files/\(id)/subtitles/\(number)/images",
                                                       attachment: angle == 1 ? "" : "?angle=\(angle)")
                    return .done(Response(type: "application/json", name: base + ".json", body: Array(try WireProtocol.encoder.encode(plan))))
                }
                let key = "\(place.fullPath)|\(place.size)|\(place.changed)|\(d.tech.playlist?.name ?? "")|\(angle)|\(number)|\(imageNumber)|\(ocr)|\(border)"
                let png = await images.png(key) { BitmapSubtitle.png(s, number: imageNumber, ocr: ocr, border: border) }
                guard let png else { return .noImage }
                return .done(Response(type: "image/png", name: "\(base)-\(imageNumber)\(ocr ? "-ocr" : "").png", body: png))
            }
            switch track.format {
            case .pgs: return .done(Response(type: "application/x-pgs", name: base + ".sup", body: try Subtitle.sup(s)))
            default:
                let v = try Subtitle.vobsub(s)
                return part == "idx" ? .done(Response(type: "text/plain; charset=utf-8", name: base + ".idx", body: Array(v.idx.utf8)))
                    : .done(Response(type: "application/x-vobsub", name: base + ".sub", body: v.sub))
            }
        }
        p.futureResult.assumeIsolated().whenComplete { result in
            switch result {
            case .success(.noFile): self.failure(context, k, .notFound, "not_found", Message("file_unknown", ["file_id": .text(id)]))
            case let .success(.angle(w)): self.invalid(context, k, "angle", w.message)
            case .success(.noImage):
                self.failure(context, k, .notFound, "not_found", Message("subtitle_image_unknown", ["number": .text(image ?? ""), "track": .text(trackText), "file_id": .text(id)]))
            case .success(.noTrack): self.failure(context, k, .notFound, "not_found", Message("subtitle_track_unknown", ["track": .text(trackText), "file_id": .text(id)]))
            case let .success(.beingRead(fraction, before)):
                // Image tracks from disc images and transport streams: the pass is still running (StreamSubtitle)
                var h = HTTPHeaders()
                h.add(name: "retry-after", value: before > 0 ? "30" : "5")
                self.failure(context, k, .serviceUnavailable, "subtitle_being_read", Message("subtitle_being_read", [
                    "file_id": .text(id), "percent": .whole(Int(saturating: (fraction * 100).rounded(.down))), "before": .whole(before),
                ]), header: h)
            case let .success(.not(offered)):
                self.failure(context, k, .notAcceptable, "format_not_available", Message("format_not_available", ["offered": .list(offered.map { .text($0) })]))
            case let .success(.done(a)):
                var h = HTTPHeaders()
                h.add(name: "content-type", value: a.type)
                h.add(name: "content-disposition", value: "inline; filename=\"\(a.name)\"")
                h.add(name: "cache-control", value: "private, max-age=3600")
                self.respond(context, k, .ok, h, body: k.method == .HEAD ? [] : a.body)
            case let .failure(DeliveryError.moving(s)):
                self.moving(context, k, id, seconds: s)
            case .failure(DeliveryError.fileMissing):
                self.failure(context, k, .notFound, "not_found", Message("file_missing", ["file_id": .text(id)]))
            case let .failure(DeliveryError.sourceMissing(q)):
                var h = HTTPHeaders()
                h.add(name: "retry-after", value: "60")
                self.failure(context, k, .serviceUnavailable, "source_unreachable", Message("source_unreachable", ["source_id": .text(q)]), header: h)
            case let .failure(f):
                self.services.logger.warning("Subtitles \(id)/\(trackText): \(f)")
                self.failure(context, k, .internalServerError, "file_unreadable", Message("file_unreadable", ["file_id": .text(id)]))
            }
        }
    }
}
