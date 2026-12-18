#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif
import CineviaCore
import CineviaProtocol
import NIOConcurrencyHelpers
import NIOCore
import NIOHTTP1

/// Recently used disc images with their file system already read (UDF/ISO), so that range requests for an
/// inner file do not read descriptors and directories every time. Key: path, size
/// and modification time; a changed file is opened again.
final class DiscImageStore: Sendable {
    private let list = NIOLockedValueBox<[(key: String, fs: any Filesystem)]>([])
    static let atMost = 8
    /// Last access (monotonic clock) of the file systems and of the title streams.
    private let last = NIOLockedValueBox<(fs: Double, stream: Double)>((RequestLimit.clock(), RequestLimit.clock()))

    func fetch(_ path: String, snapshot: String) async throws -> any Filesystem {
        let s = path + "|" + snapshot
        last.withLockedValue { $0.fs = RequestLimit.clock() }
        if let fs = list.withLockedValue({ l in l.first { $0.key == s }?.fs }) { return fs }
        let fs = try await DiscImage.openFile(try LocalFile(path: path))
        list.withLockedValue { l in
            l.removeAll { $0.key.hasPrefix(path + "|") }
            l.insert((s, fs), at: 0)
            if l.count > Self.atMost { l.removeLast() }
        }
        return fs
    }

    private let streams = NIOLockedValueBox<[(key: String, stream: TitleStream)]>([])

    /// Title stream of a variant (Blu-ray playlist or DVD title) at angle `angle` (from 1), cached like
    /// the file systems.
    func titleStream(_ path: String, snapshot: String, playlist: Tech.Playlist, angle: Int = 1) async throws -> TitleStream {
        let s = path + "|" + snapshot + "|" + playlist.name + "|\(angle)"
        last.withLockedValue { $0.stream = RequestLimit.clock() }
        if let t = streams.withLockedValue({ l in l.first { $0.key == s }?.stream }) { return t }
        let files = try await DiscImageFiles.openFile(try await fetch(path, snapshot: snapshot))
        let t: TitleStream
        if playlist.name.lowercased().hasSuffix(".mpls") {
            let disc = try await BlurayDisc.open(files)
            guard let p = disc.playlists.first(where: { $0.name.lowercased() == playlist.name.lowercased() }) else {
                throw TitleStream.Problem.unknown("Playlist \(playlist.name)")
            }
            try AngleChoice.check(angle, count: p.angle)
            t = try await TitleStream.bluray(files, disc, playlist: p, angle: angle)
        } else {
            let dvd = try await DVDDisc.open(files)
            guard let title = dvd.title.first(where: { $0.name == playlist.name }) else { throw TitleStream.Problem.unknown(playlist.name) }
            try AngleChoice.check(angle, count: title.angle)
            t = try await TitleStream.dvd(files, dvd, title: title, angle: angle)
        }
        streams.withLockedValue { l in
            l.removeAll { $0.key.hasPrefix(path + "|") && !$0.key.hasPrefix(path + "|" + snapshot + "|") }
            l.insert((s, t), at: 0)
            if l.count > Self.atMost { l.removeLast() }
        }
        return t
    }
}

extension DiscImageStore: Clipboard {
    /// One title stream: per part the location and the ranges (for interleaved DVD cells one per ILVU).
    static func bytes(_ t: TitleStream) -> Int {
        t.parts.reduce(MemoryLayout<TitleStream>.size) { $0 + MemoryLayout<TitleStream.Part>.stride + $1.clip.utf8.count + $1.ranges.count * 16 + 32 }
    }

    func savedStates(now: Double) -> [SavedState] {
        let z = last.withLockedValue { $0 }
        let fs = list.withLockedValue { $0.count }
        let st = streams.withLockedValue { l in (l.count, l.reduce(0) { $0 + Self.bytes($1.stream) }) }
        // A file system holds descriptors and directories (a few hundred KB); it is not counted
        return [SavedState(name: "disc_images", items: fs, limitItems: Self.atMost, idle: fs == 0 ? nil : now - z.fs),
                SavedState(name: "title_streams", items: st.0, bytes: st.1, limitItems: Self.atMost,
                              idle: st.0 == 0 ? nil : now - z.stream)]
    }

    func empty(afterIdle seconds: Double, now: Double) -> Int {
        let z = last.withLockedValue { $0 }
        var r = 0
        if now - z.fs >= seconds { list.withLockedValue { $0 = [] } }
        if now - z.stream >= seconds {
            r = streams.withLockedValue { l in
                let b = l.reduce(0) { $0 + Self.bytes($1.stream) }
                l = []
                return b
            }
        }
        return r
    }
}

extension RequestHandler {
    enum ContentResult: Sendable {
        case missing(Message)
        case notPossible(Message)
        case invalid(String, Message)
        case folder(DiscImageFolder)
        case file(Opened)
    }

    /// `GET /files/{id}/title-stream`: the stream of a disc image's variant as one file (Range, ETag),
    /// for Blu-ray the playlist's clips from IN to OUT one after another (M2TS), for DVD the cells of the
    /// title (MPEG-PS). Only for variants in `.iso`/`.img` with a playlist or title. `?angle=` selects
    /// the angle (from 1; Blu-ray: the angle's clips, DVD: the angle's cell in each angle block).
    func titleStream(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, id: Int64) {
        let catalog = services.catalog, discImages = services.discImages
        let promised = context.eventLoop.makePromise(of: ContentResult.self)
        let location = Query(k.uri).earliest("location")
        let angle = AngleChoice.readFile(Query(k.uri))
        promised.completeWithTask {
            guard let d = try catalog.place(variant: id, location: location), let file = try catalog.file(id, reachable: [:]) else {
                return .missing(location.map { Message("location_unknown", ["file_id": .text("dat-\(id)"), "location_id": .text($0)]) } ?? Message("file_unknown", ["file_id": .text("dat-\(id)")]))
            }
            guard [.iso, .img].contains(file.tech.container), let playlist = file.tech.playlist else {
                return .missing(Message("no_disc_image_variant", ["file_id": .text("dat-\(id)")]))
            }
            guard let info = Posix.info(d.fullPath) else {
                if !catalog.sourceReachable(d) { throw DeliveryError.sourceMissing(d.source) }
                throw catalog.missingError(d)
            }
            let t: TitleStream
            do {
                try AngleChoice.check(angle, count: playlist.angle)
                t = try await discImages.titleStream(d.fullPath, snapshot: "\(info.size)-\(info.changed)", playlist: playlist, angle: angle)
            } catch let w as AngleChoice {
                return .invalid("angle", w.message)
            } catch let f as TitleStream.Problem {
                switch f {
                case let .unknown(w): return .missing(Message("in_disc_image_unknown", ["path": .text(w)]))
                case let .notPossible(g): return .notPossible(Message("title_stream_" + g.rawValue))
                }
            }
            let (fd, openError) = Posix.openWithin(d.fullPath, catalog.allowedRoots)
            guard fd >= 0 else { throw DeliveryError.readFile(openError) }
            return .file(Opened(fd: fd, info: Posix.FileInfo(size: t.size, changed: info.changed, isDirectory: false, isFile: true),
                                    name: t.kind == .m2ts ? "title.m2ts" : "title.vob", map: t.sections,
                                    identifier: "-t" + playlist.name + (angle == 1 ? "" : "-w\(angle)")))
        }
        promised.futureResult.assumeIsolated().whenComplete { result in
            switch result {
            case let .success(.missing(text)):
                self.failure(context, k, .notFound, "not_found", text)
            case let .success(.notPossible(text)):
                self.failure(context, k, .notImplemented, "not_supported", text)
            case let .success(.invalid(field, reason)):
                self.invalid(context, k, field, reason)
            case .success(.folder):
                self.failure(context, k, .notFound, "not_found", Message("file_unknown", ["file_id": .text("dat-\(id)")]))
            case let .success(.file(g)):
                guard context.channel.isActive else { close(g.fd); return }
                self.deliver(context, k, g)
            case let .failure(DeliveryError.moving(s)):
                self.moving(context, k, "dat-\(id)", seconds: s)
            case .failure(DeliveryError.fileMissing):
                self.failure(context, k, .notFound, "not_found", Message("file_missing", ["file_id": .text("dat-\(id)")]))
            case let .failure(DeliveryError.sourceMissing(q)):
                var h = HTTPHeaders()
                h.add(name: "retry-after", value: "60")
                self.failure(context, k, .serviceUnavailable, "source_unreachable", Message("source_unreachable", ["source_id": .text(q)]), header: h)
            case let .failure(f):
                self.services.logger.warning("Title stream dat-\(id): \(f)")
                self.failure(context, k, .internalServerError, "file_unreadable", Message("file_unreadable", ["file_id": .text("dat-\(id)")]))
            }
        }
    }

    /// `GET /files/{id}/content/{inner_path}`: inner file like `/stream` (Range, ETag), or with
    /// `/` at the end (also empty: root) the folder's items as JSON.
    func discImageContent(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, id: Int64, inner: String) {
        let catalog = services.catalog, discImages = services.discImages
        let promised = context.eventLoop.makePromise(of: ContentResult.self)
        let location = Query(k.uri).earliest("location")
        promised.completeWithTask {
            guard let d = try catalog.place(variant: id, location: location) else {
                return .missing(location.map { Message("location_unknown", ["file_id": .text("dat-\(id)"), "location_id": .text($0)]) } ?? Message("file_unknown", ["file_id": .text("dat-\(id)")]))
            }
            guard let info = Posix.info(d.fullPath) else {
                if !catalog.sourceReachable(d) { throw DeliveryError.sourceMissing(d.source) }
                throw catalog.missingError(d)
            }
            guard info.isFile else { return .missing(Message("no_disc_image", ["file_id": .text("dat-\(id)")])) }
            let fs: any Filesystem
            do { fs = try await discImages.fetch(d.fullPath, snapshot: "\(info.size)-\(info.changed)") } catch DiscImageError.noKnownFilesystem {
                return .missing(Message("no_disc_image_format", ["file_id": .text("dat-\(id)")]))
            }
            let parts = inner.split(separator: "/", omittingEmptySubsequences: true)
            if parts.contains(where: { $0 == ".." || $0 == "." }) { return .missing(Message("in_disc_image_unknown", ["path": .text(inner)])) }
            let e: DiscImageItem
            do { e = try await fs.item(path: "/" + parts.joined(separator: "/")) } catch let f as DiscImageError {
                switch f {
                case .notFound, .noDirectory: return .missing(Message("in_disc_image_unknown", ["path": .text(inner)]))
                default: throw f
                }
            }
            if inner.isEmpty || inner.hasSuffix("/") || e.isDirectory {
                guard e.isDirectory else { return .missing(Message("no_folder_in_disc_image", ["path": .text(inner)])) }
                let children = try await fs.content(from: e).sorted { $0.name < $1.name }
                let path = parts.isEmpty ? "" : parts.joined(separator: "/") + "/"
                return .folder(DiscImageFolder(path: path, items: children.map {
                    .init(name: $0.name, directory: $0.isDirectory, size: $0.isDirectory ? nil : $0.size)
                }))
            }
            let (fd, openError) = Posix.openWithin(d.fullPath, catalog.allowedRoots)
            guard fd >= 0 else { throw DeliveryError.readFile(openError) }
            let start = e.sections.first?.position ?? 0
            return .file(Opened(fd: fd, info: Posix.FileInfo(size: e.size, changed: info.changed, isDirectory: false, isFile: true),
                                    name: e.name, map: e.sections, identifier: "-" + String(start, radix: 16)))
        }
        promised.futureResult.assumeIsolated().whenComplete { result in
            switch result {
            case let .success(.missing(text)):
                self.failure(context, k, .notFound, "not_found", text)
            case let .success(.notPossible(text)):
                self.failure(context, k, .notImplemented, "not_supported", text)
            case let .success(.invalid(field, reason)):
                self.invalid(context, k, field, reason)
            case let .success(.folder(o)):
                self.json(context, k, .ok, JSON.encode(o))
            case let .success(.file(g)):
                guard context.channel.isActive else { close(g.fd); return }
                self.deliver(context, k, g)
            case let .failure(DeliveryError.moving(s)):
                self.moving(context, k, "dat-\(id)", seconds: s)
            case .failure(DeliveryError.fileMissing):
                self.failure(context, k, .notFound, "not_found", Message("file_missing", ["file_id": .text("dat-\(id)")]))
            case let .failure(DeliveryError.sourceMissing(q)):
                var h = HTTPHeaders()
                h.add(name: "retry-after", value: "60")
                self.failure(context, k, .serviceUnavailable, "source_unreachable", Message("source_unreachable", ["source_id": .text(q)]), header: h)
            case let .failure(f):
                self.services.logger.warning("Disc image dat-\(id) \(inner): \(f)")
                self.failure(context, k, .internalServerError, "file_unreadable", Message("file_unreadable", ["file_id": .text("dat-\(id)")]))
            }
        }
    }
}
