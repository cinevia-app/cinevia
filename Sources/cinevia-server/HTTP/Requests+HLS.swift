import CineviaCore
import CineviaProtocol
import NIOCore
import NIOHTTP1

/// `GET /files/{id}/hls/{name}` (permission `play` or `?access=`): playlists and fMP4 segments
/// from an MKV file, without transcoding (HLS/HLS.swift). If the request comes with `access`, all
/// URIs in the playlists carry it along; players without their own headers need that.
extension RequestHandler {
    enum HLSResponse: Sendable {
        case done(String, [UInt8])
        /// Media segment: header and length are fixed, the data comes during delivery.
        case stream(HLS.SegmentStream)
    }

    /// Media segment with `Content-Length` and backpressure (HTTP/SegmentDelivery.swift); HEAD only the header.
    func segmentDeliver(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ s: HLS.SegmentStream,
                           delivered: (() -> Void)? = nil) {
        var h = HTTPHeaders()
        h.add(name: "content-type", value: "video/mp4")
        h.add(name: "cache-control", value: "private, max-age=3600")
        h.add(name: "content-length", value: String(s.length))
        writeHeader(context, k, .ok, h)
        if k.method == .HEAD { return stop(context, k, status: .ok, bytes: 0) }
        let a = SegmentDelivery(context: context, stream: s, limit: services.readAhead, counter: services.hlsSegments,
                                 measuredValues: services.measuredValues) { result in
            self.delivery = nil
            switch result {
            case let .success(n):
                delivered?()
                self.stop(context, k, status: .ok, bytes: n)
            case let .failure(f):
                // Header with Content-Length is already out: only closing the connection signals the error
                self.services.logger.warning("HLS segment \(k.uri) aborted: \(f)")
                context.close(promise: nil)
            }
        }
        delivery = a
        a.start()
    }

    func hls(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ name: String, token: AccessGrant.Token? = nil) {
        guard let n = AccessGrant.number(id, prefix: "dat-") else {
            return failure(context, k, .notFound, "not_found", Message("file_unknown", ["file_id": .text(id)]))
        }
        guard let part = HLS.part(name) else { return failure(context, k, .notFound, "not_found", Message("hls_part_unknown", ["name": .text(name)])) }
        let access = Query(k.uri).earliest("access"), languages = Query(k.uri).all("languages")
        // `?playlist=`: another playlist of the same Blu-ray disc image (otherwise the variant's own)
        let choice = Query(k.uri).earliest("playlist")
        if let w = choice, Int(w) == nil || Int(w)! < 0 { return invalid(context, k, "playlist", Message("integer_from", ["from": .whole(0)])) }
        let angle = AngleChoice.readFile(Query(k.uri))
        // Warmup per stream (file, playlist, angle, viewer): the first segments take precedence (HLS/HLS+Warmup.swift)
        let warmup = services.warmup, since = RequestLimit.clock()
        let stream = Warmup.key(file: id, playlist: choice, angle: "\(angle)", token: token?.number, address: Self.source(context))
        let prefix: String, inWarmup: Bool
        switch part {
        case let .segment(p, number): prefix = p; inWarmup = warmup.request(stream, prefix: p, number: number)
        case let .playlist(p), let .initSegment(p), let .text(p, _): prefix = p; inWarmup = warmup.request(stream)
        case .master: prefix = ""; inWarmup = warmup.request(stream)
        }
        let logger = services.logger
        let report: @Sendable () -> Void = {
            guard let e = warmup.delivered(stream, prefix: prefix, name: name, since: since), e.seconds > Warmup.slow else { return }
            logger.notice("HLS warmup \(id) slow: \(LoadPressure.text(e.seconds)) s until the first video and audio segment (longest response \(e.longest) with \(LoadPressure.text(e.longestSeconds)) s)")
        }
        let catalog = services.catalog, store = services.hls, subtitles = services.subtitles, segments = services.hlsSegments
        let companionStore = services.companionStore
        let fileStore = services.subtitleFiles
        let p = context.eventLoop.makePromise(of: HLSResponse.self)
        p.completeWithTask {
            guard let place = try catalog.place(variant: n), let d = try catalog.file(n, reachable: [:]) else {
                throw HLS.Problem.unknown(Message("file_unknown", ["file_id": .text(id)]))
            }
            guard catalog.sourceReachable(place) else { throw DeliveryError.sourceMissing(place.source) }
            // File gone, sidecar still there (available_reason disc_image_missing): 404 like the stream,
            // and before the format check (501), otherwise the server says "not possible" instead of "missing"
            guard Posix.info(place.fullPath) != nil else { throw catalog.missingError(place) }
            guard HLS.possible(d) else {
                // failed only because of the audio (e.g. only DTS-HD): say so, not container and video
                let codecs = JSONValue.list(Array(Set(d.tech.audio.map(\.codec.rawValue))).sorted().map { .text($0) })
                throw HLS.Problem.notPossible(HLS.possibleWithoutAudio(d) ? Message("hls_no_audio", ["codecs": codecs])
                    : Message("hls_container_video", ["container": .text(d.tech.container.rawValue), "video": .text(d.tech.video?.codec.rawValue ?? "-")]))
            }
            // only for disc images; meaningless otherwise (as with `/chapters`)
            let selected = HLS.discImage(d) == nil ? nil : choice.flatMap { Int($0) }
            var i = try await store.index(place.fullPath, size: place.size, changed: place.changed, playlist: selected ?? HLS.discImage(d), angle: angle)
            // Companion audio (server task 70): tracks of the valid audio file as a20001 ...; only for the variant's playlist
            if selected == nil || selected == HLS.discImage(d) {
                var positions: [String: Int] = [:]
                let sources: [HLS.CompanionSource] = d.tech.audio.compactMap { s in
                    guard let id = s.fileId, let b = AccessGrant.number(id, prefix: "dat-"), let o = try? catalog.place(variant: b) else { return nil }
                    let k = positions[id, default: 0]
                    positions[id] = k + 1
                    return HLS.CompanionSource(number: s.track, language: s.language, name: s.label, path: o.fullPath, size: o.size,
                                             changed: o.changed, spot: k)
                }
                if !sources.isEmpty { i = await HLS.withCompanionAudio(i, sources, store: companionStore) }
            }
            switch part {
            case .master:
                return .done("application/vnd.apple.mpegurl", Array(HLS.master(i, d, access: access, playlist: selected, angle: angle, languages: languages,
                                                                                         files: SubtitleFiles.find(video: place.fullPath)).utf8))
            case let .playlist(prefix):
                guard HLS.valid(i, prefix) || HLS.subtitleFile(SubtitleFiles.find(video: place.fullPath), prefix) != nil else {
                    throw HLS.Problem.unknown(Message("hls_part_unknown", ["name": .text(name)]))
                }
                return .done("application/vnd.apple.mpegurl", Array(HLS.playlist(i, prefix: prefix, access: access, playlist: selected, angle: angle).utf8))
            case let .initSegment(prefix):
                guard HLS.valid(i, prefix) else { throw HLS.Problem.unknown(Message("hls_part_unknown", ["name": .text(name)])) }
                return .done("video/mp4", try HLS.initSegment(i, prefix))
            case let .segment(prefix, number):
                guard HLS.valid(i, prefix), number < i.sections.count else { throw HLS.Problem.unknown(Message("hls_part_unknown", ["name": .text(name)])) }
                // running streams let a warming-up one read first (at most Warmup.precedenceAtMost)
                if !inWarmup { await warmup.precedence(stream) }
                // piecewise (HLS+Piecewise.swift): only the first pass here, the data during delivery
                return .stream(try await HLS.segmentStream(i, prefix, number, try LocalFile(path: place.fullPath), snapshot: segments.snapshot,
                                                         stock: inWarmup))
            case let .text(prefix, number) where prefix.hasPrefix("s"):
                guard let f = HLS.subtitleFile(SubtitleFiles.find(video: place.fullPath), prefix), number < i.sections.count else {
                    throw HLS.Problem.unknown(Message("hls_part_unknown", ["name": .text(name)]))
                }
                return .done("text/vtt; charset=utf-8", Array(try HLS.textSegment(i, try await fileStore.track(f), number).utf8))
            case let .text(prefix, number):
                guard let t = HLS.textTrack(i, prefix), number < i.sections.count else { throw HLS.Problem.unknown(Message("hls_part_unknown", ["name": .text(name)])) }
                let s = try await subtitles.track(place.fullPath, size: place.size, changed: place.changed, number: Int(t.number))
                return .done("text/vtt; charset=utf-8", Array(try HLS.textSegment(i, s, number).utf8))
            }
        }
        p.futureResult.assumeIsolated().whenComplete { result in
            switch result {
            case let .success(.done(type, body)):
                var h = HTTPHeaders()
                h.add(name: "content-type", value: type)
                h.add(name: "cache-control", value: "private, max-age=3600")
                self.respond(context, k, .ok, h, body: k.method == .HEAD ? [] : body)
                report()
            case let .success(.stream(s)):
                let after: (() -> Void)? = k.method == .HEAD ? nil : { report() }
                self.segmentDeliver(context, k, s, delivered: after)
            case let .failure(w as AngleChoice):
                self.invalid(context, k, "angle", w.message)
            case let .failure(HLS.Problem.unknown(was)):
                self.failure(context, k, .notFound, "not_found", was)
            case let .failure(f as HLS.Problem):
                self.failure(context, k, .notImplemented, "not_supported", f.message)
            case let .failure(DeliveryError.moving(s)):
                self.moving(context, k, id, seconds: s)
            case .failure(DeliveryError.fileMissing):
                self.failure(context, k, .notFound, "not_found", Message("file_missing", ["file_id": .text(id)]))
            case let .failure(DeliveryError.sourceMissing(q)):
                var h = HTTPHeaders()
                h.add(name: "retry-after", value: "60")
                self.failure(context, k, .serviceUnavailable, "source_unreachable", Message("source_unreachable", ["source_id": .text(q)]), header: h)
            case let .failure(f):
                self.services.logger.warning("HLS \(id)/\(name): \(f)")
                self.failure(context, k, .internalServerError, "file_unreadable", Message("file_unreadable_reason", ["file_id": .text(id), "reason": .text(self.entrance == .away ? "see the server's log" : "\(f)")]))
            }
        }
    }
}
