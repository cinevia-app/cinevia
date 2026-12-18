#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif
import CineviaCore
import NIOConcurrencyHelpers

/// Extraction and storage of image subtitles from stream containers (server session 27).
///
/// One pass reads the whole title stream once (DVD 4 to 8 GB, Blu-ray up to 50 GB) and extracts all
/// image tracks at the same time. It runs in the background, one after the other; the request waits up to
/// two seconds and otherwise gets `503 subtitle_being_read` with `Retry-After`. The result is stored
/// per title in `<data>/subtitles/<key>/` (per track `<identifier>.index` and `<identifier>.daten`) and
/// survives restarts; at most `limit` bytes, the ones not read for the longest time are evicted first.
extension StreamSubtitle {
    struct TrackInfo: Sendable, Equatable {
        var identifier: Int
        var codecID: String
        var codecPrivate: [UInt8]?
        var language: String?
    }

    struct Job: Sendable {
        var reader: any RangeReader
        var kind: Kind
        var sections: [Segment]
        var tracks: [TrackInfo]
    }

    enum Problem: Error, Equatable {
        /// The pass is running (`fraction` 0...1) or waiting behind `before` others.
        case beingRead(fraction: Double, before: Int)
        case failed(String)
    }

    /// Bytes read by the running pass.
    final class Status: Sendable {
        private let values = NIOLockedValueBox<(read: UInt64, total: UInt64)>((0, 0))
        func set(_ read: UInt64, _ total: UInt64) { values.withLockedValue { $0 = (read, total) } }
        var fraction: Double { values.withLockedValue { $0.total > 0 ? Double($0.read) / Double($0.total) : 0 } }
    }

    /// At most this many findings per pass (all tracks): a good 100 bytes per finding stay in memory. A
    /// Blu-ray with 30 tracks of 3000 display sets each is far below that (server session 28).
    static let atMostDiscoveries = 250_000

    /// A whole pass: data per track goes straight into the file, only the position of each finding stays in memory. Per track
    /// at most `Subtitle.atMostTrack`, in total at most `atMost` bytes on disk;
    /// beyond that the pass fails instead of filling the data directory.
    static func extract(_ a: Job, after folder: String, piece: Int = 1 << 20, snapshot: Status? = nil,
                          atMost: UInt64 = 512 << 20) async throws {
        var z = Parser(kind: a.kind, tracks: Set(a.tracks.map(\.identifier)), sections: a.sections)
        var files: [Int: UnsafeMutablePointer<FILE>] = [:]
        defer { for f in files.values { fclose(f) } }
        for s in a.tracks {
            guard let f = fopen(folder + "/\(s.identifier).daten", "wb") else { throw PosixError.file(folder, errno) }   // language-check: german-data (on-disk name of existing stores)
            files[s.identifier] = f
        }
        var situation: [Int: UInt64] = [:]
        // per finding: track, PTS, section, start (for clearing PGS sets), position in the file
        var discoveries: [(discovery: Discovery, fromPoint: UInt64, length: Int)] = []
        var sum: UInt64 = 0
        func store(_ new: [Discovery]) throws {
            for f in new {
                guard let file = files[f.track] else { continue }
                let soFar = situation[f.track, default: 0]
                guard soFar + UInt64(f.data.count) <= UInt64(Subtitle.atMostTrack) else {
                    throw Problem.failed("track \(f.track) larger than \(Subtitle.atMostTrack >> 20) MB")
                }
                guard sum + UInt64(f.data.count) <= atMost else {
                    throw Problem.failed("image subtitles larger than \(atMost >> 20) MB")
                }
                guard discoveries.count < atMostDiscoveries else { throw Problem.failed("more than \(atMostDiscoveries) subtitles") }
                sum += UInt64(f.data.count)
                let n = f.data.withUnsafeBytes { fwrite($0.baseAddress, 1, f.data.count, file) }
                guard n == f.data.count else { throw PosixError.file(folder + "/\(f.track).daten", errno) }   // language-check: german-data (on-disk name of existing stores)
                let fromPoint = situation[f.track, default: 0]
                situation[f.track] = fromPoint + UInt64(n)
                var short = f
                short.data = Array(f.data.prefix(16))
                discoveries.append((short, fromPoint, f.data.count))
            }
        }
        let total = a.reader.size
        var pos: UInt64 = 0
        while pos < total {
            try Task.checkCancellation()
            let to = min(total, pos + UInt64(piece))
            let b = try await a.reader.readInto(pos..<to)
            try store(z.fodder(b, fromPoint: pos))
            pos = to
            snapshot?.set(pos, total)
            await Task.yield()
        }
        try store(z.end())
        // times per section, end per track, then the index
        var fallback: [Int: Int64] = [:]
        for f in discoveries where fallback[f.discovery.section] == nil { fallback[f.discovery.section] = f.discovery.pts }
        var per: [Int: [(start: Int64, fromPoint: UInt64, length: Int)]] = [:]
        for f in discoveries {
            guard let t = time(f.discovery, a.sections, anchor: z.anchor, fallback: fallback[f.discovery.section]) else { continue }
            per[f.discovery.track, default: []].append((t, f.fromPoint, f.length))
        }
        for s in a.tracks {
            let list = (per[s.identifier] ?? []).enumerated().sorted { ($0.element.start, $0.offset) < ($1.element.start, $1.offset) }.map(\.element)
            let withEnd = list.enumerated().map { i, e in
                let next = i + 1 < list.count ? list[i + 1].start : Int64.max
                return (e.start, max(e.start, min(next, e.start + Subtitle.standardDuration)), e.fromPoint, e.length)
            }
            try Posix.writeAtomic(folder + "/\(s.identifier).index", index(codecID: s.codecID, codecPrivate: s.codecPrivate, language: s.language, withEnd))
        }
    }

    /// Header and, per entry, start, end (ns), position and length in `<identifier>.daten`.
    static func index(codecID: String, codecPrivate: [UInt8]?, language: String?, _ list: [(Int64, Int64, UInt64, Int)]) -> [UInt8] {
        var b: [UInt8] = Array("FHU1".utf8)
        func number<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.bigEndian) { b += $0 } }
        func text(_ t: [UInt8]) { number(UInt32(t.count)); b += t }
        text(Array(codecID.utf8))
        text(codecPrivate ?? [])
        text(Array((language ?? "").utf8))
        number(UInt32(list.count))
        for e in list {
            number(e.0)
            number(e.1)
            number(e.2)
            number(UInt32(e.3))
        }
        return b
    }

    /// Write an already read track (MKV) to `folder`: `<identifier>.daten` and `<identifier>.index`.
    static func writeFile(_ s: Subtitle.MediaTrack, after folder: String, identifier: Int) throws {
        var data: [UInt8] = []
        data.reserveCapacity(s.items.reduce(0) { $0 + $1.data.count })
        var list: [(Int64, Int64, UInt64, Int)] = []
        for e in s.items {
            list.append((e.start, e.end, UInt64(data.count), e.data.count))
            data += e.data
        }
        try Posix.writeAtomic(folder + "/\(identifier).daten", data)   // language-check: german-data (on-disk name of existing stores)
        try Posix.writeAtomic(folder + "/\(identifier).index", index(codecID: s.codecID, codecPrivate: s.codecPrivate, language: s.language, list))
    }

    /// A track from the store; nil if it is not there.
    static func load(_ folder: String, identifier: Int) -> Subtitle.MediaTrack? {
        guard let b = Posix.readFile(folder + "/\(identifier).index", atMost: 64 << 20), b.count >= 4, b.prefix(4).elementsEqual("FHU1".utf8) else { return nil }
        var i = 4
        func number<T: FixedWidthInteger>(_: T.Type) -> T? {
            let n = MemoryLayout<T>.size
            guard i + n <= b.count else { return nil }
            var v: T = 0
            for k in 0..<n { v = v << 8 | T(b[i + k]) }
            i += n
            return v
        }
        func text() -> [UInt8]? {
            guard let n = number(UInt32.self), i + Int(n) <= b.count else { return nil }
            defer { i += Int(n) }
            return Array(b[i..<(i + Int(n))])
        }
        guard let codec = text(), let privateValue = text(), let language = text(), let count = number(UInt32.self) else { return nil }
        let data = Posix.readFile(folder + "/\(identifier).daten", atMost: Subtitle.atMostTrack) ?? []   // language-check: german-data (on-disk name of existing stores)
        var items: [Subtitle.Entry] = []
        // the index comes from the server itself; still never more bytes than the file has (overlapping entries)
        var sum: UInt64 = 0
        for _ in 0..<count {
            guard let s = number(Int64.self), let e = number(Int64.self), let fromPoint = number(UInt64.self), let n = number(UInt32.self),
                  fromPoint <= UInt64(data.count), UInt64(n) <= UInt64(data.count) - fromPoint else { return nil }
            sum += UInt64(n)
            guard sum <= UInt64(data.count) else { return nil }
            items.append(Subtitle.Entry(start: s, end: e, data: Array(data[Int(fromPoint)..<Int(fromPoint + UInt64(n))])))
        }
        return Subtitle.MediaTrack(codecID: String(decoding: codec, as: UTF8.self), codecPrivate: privateValue.isEmpty ? nil : privateValue,
                               language: language.isEmpty ? nil : String(decoding: language, as: UTF8.self), items: items)
    }

    actor Store {
        let folder: String
        let limit: UInt64
        /// How long a request waits for a fresh pass before it gets 503.
        let waitFor: Duration
        /// What a queue entry does: a pass over the stream (all image tracks of a title) or
        /// a track that another reader supplies (image tracks from MKV via the cues, server session 30).
        enum Work: Sendable {
            case pass(@Sendable () async throws -> Job)
            case track(identifier: Int, @Sendable (Status) async throws -> Subtitle.MediaTrack)
        }

        private var queue: [(key: String, work: Work)] = []
        private var running: String?
        private let snapshot = Status()
        private var failure: [String: (time: Int64, text: String)] = [:]
        private var worker: Task<Void, Never>?

        init(folder: String, limit: UInt64 = 512 << 20, waitFor: Duration = .seconds(2)) {
            self.folder = folder
            self.limit = limit
            self.waitFor = waitFor
        }

        static func name(_ key: String) -> String {
            SHA256.hash(Array(key.utf8)).prefix(16).map { b in
                let s = String(b, radix: 16)
                return s.count == 1 ? "0" + s : s
            }.joined()
        }

        nonisolated func directory(_ key: String) -> String { folder + "/" + Self.name(key) }

        /// Used on disk (bytes of all files under `folder`, including a running pass).
        nonisolated func used() -> UInt64 {
            Posix.items(folder).reduce(UInt64(0)) { sum, n in
                let d = folder + "/" + n
                return sum + Posix.items(d).reduce(UInt64(0)) { $0 + (Posix.info(d + "/" + $1)?.size ?? 0) }
            }
        }

        /// Track `identifier` of the title `key`; reads the title the first time (see above).
        func track(_ key: String, identifier: Int, job: @escaping @Sendable () async throws -> Job) async throws -> Subtitle.MediaTrack {
            try await track(key, identifier: identifier, work: .pass(job))
        }

        /// Read and store a single track in the background (`readFile` reports its progress to the
        /// `Status`); until then, as with a pass, `beingRead` after `waitFor`.
        func track(_ key: String, identifier: Int, readFile: @escaping @Sendable (Status) async throws -> Subtitle.MediaTrack) async throws -> Subtitle.MediaTrack {
            try await track(key, identifier: identifier, work: .track(identifier: identifier, readFile))
        }

        private func track(_ key: String, identifier: Int, work: Work) async throws -> Subtitle.MediaTrack {
            let d = directory(key)
            if let s = done(d, identifier) { return s }
            if let f = failure[key], Posix.now - f.time < 600 { throw Problem.failed(f.text) }
            if running != key, !queue.contains(where: { $0.key == key }) {
                failure[key] = nil
                queue.append((key, work))
                if worker == nil { worker = Task { await self.work() } }
            }
            let end = ContinuousClock.now + waitFor
            while ContinuousClock.now < end {
                try await Task.sleep(for: .milliseconds(20))
                if let s = done(d, identifier) { return s }
                if let f = failure[key] { throw Problem.failed(f.text) }
            }
            if running == key { throw Problem.beingRead(fraction: snapshot.fraction, before: 0) }
            throw Problem.beingRead(fraction: 0, before: (queue.firstIndex { $0.key == key } ?? 0) + (running == nil ? 0 : 1))
        }

        /// Store an already read track (image tracks from MKV, server session 29): if the server evicts it
        /// from memory or restarts, it loads it from here instead of reading the file again
        /// via the cues. Falls under the same limit as the passes.
        func store(_ key: String, identifier: Int, _ track: Subtitle.MediaTrack) {
            let d = directory(key), tmp = d + ".new"
            do {
                try Posix.folderCreate(folder)
                Self.removeItem(tmp)
                try Posix.folderCreate(tmp)
                try StreamSubtitle.writeFile(track, after: tmp, identifier: identifier)
                try Posix.writeAtomic(tmp + "/done", Array(key.utf8))
                Self.removeItem(d)
                try Posix.renameItem(tmp, d)
                cleanup(keep: d)
            } catch {
                Self.removeItem(tmp)   // without storing, things go on as before (in memory only)
            }
        }

        /// A stored track, otherwise nil (without a pass).
        nonisolated func stored(_ key: String, identifier: Int) -> Subtitle.MediaTrack? { done(directory(key), identifier) }

        private nonisolated func done(_ d: String, _ identifier: Int) -> Subtitle.MediaTrack? {
            guard Posix.info(d + "/done") != nil else { return nil }
            utimes(d + "/done", nil)
            return StreamSubtitle.load(d, identifier: identifier)
                ?? Subtitle.MediaTrack(codecID: "", codecPrivate: nil, language: nil, items: [])
        }

        private func work() async {
            while !queue.isEmpty {
                let j = queue.removeFirst()
                running = j.key
                snapshot.set(0, 0)
                let d = directory(j.key), tmp = d + ".new"
                do {
                    try Posix.folderCreate(folder)
                    Self.removeItem(tmp)
                    try Posix.folderCreate(tmp)
                    switch j.work {
                    case let .pass(make):
                        let a = try await make()
                        try await StreamSubtitle.extract(a, after: tmp, snapshot: snapshot, atMost: max(limit, UInt64(Subtitle.atMostTrack)))
                    case let .track(identifier, readFile):
                        try StreamSubtitle.writeFile(try await readFile(snapshot), after: tmp, identifier: identifier)
                    }
                    try Posix.writeAtomic(tmp + "/done", Array(j.key.utf8))
                    Self.removeItem(d)
                    try Posix.renameItem(tmp, d)
                    cleanup(keep: d)
                } catch {
                    Self.removeItem(tmp)
                    failure[j.key] = (Posix.now, "\(error)")
                }
                running = nil
            }
            worker = nil
        }

        static func removeItem(_ d: String) {
            for n in Posix.items(d) { unlink(d + "/" + n) }
            rmdir(d)
        }

        /// At most `limit` bytes; the titles not read for the longest time are evicted first.
        private func cleanup(keep: String) {
            var title: [(path: String, last: Int64, bytes: UInt64)] = []
            for n in Posix.items(folder) {
                let d = folder + "/" + n
                guard let f = Posix.info(d + "/done") else { continue }
                let bytes = Posix.items(d).reduce(UInt64(0)) { $0 + (Posix.info(d + "/" + $1)?.size ?? 0) }
                title.append((d, f.changed, bytes))
            }
            var sum = title.reduce(UInt64(0)) { $0 + $1.bytes }
            for t in title.sorted(by: { $0.last < $1.last }) where sum > limit && t.path != keep {
                Self.removeItem(t.path)
                sum -= t.bytes
            }
        }
    }
}
