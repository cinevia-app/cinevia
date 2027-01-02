import CineviaProtocol
import NIOCore
import NIOHTTP1

#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif

/// Sends random bytes from memory: what arrives measures the network (and TLS) alone, no disk. All blocks share one buffer.
/// Backpressure like `Delivery`: at most `readAhead` bytes are in the channel.
final class MemoryDelivery: DeliverySource {
    static let block: ByteBuffer = {
        var g = SystemRandomNumberGenerator()
        var b = ByteBufferAllocator().buffer(capacity: 256 << 10)
        for _ in 0..<(256 << 10) / 8 { b.writeInteger(g.next()) }
        return b
    }()

    private let context: ChannelHandlerContext
    private var rest: Int
    private let readAhead: Int
    private var inChannel = 0
    private var finished = false
    private var inNext = false
    private let measuredValues: MeasuredValues
    private let done: () -> Void

    init(context: ChannelHandlerContext, bytes: Int, readAhead: Int, measuredValues: MeasuredValues, done: @escaping () -> Void) {
        self.context = context
        self.rest = bytes
        self.readAhead = readAhead
        self.measuredValues = measuredValues
        self.done = done
    }

    func next() {
        // A promise already fulfilled inside the write call comes back here
        guard !inNext else { return }
        inNext = true
        defer { inNext = false }
        while !finished, rest > 0, inChannel < readAhead, context.channel.isWritable {
            let n = min(rest, Self.block.readableBytes)
            rest -= n
            inChannel += n
            measuredValues.sent(n)
            let p = context.eventLoop.makePromise(of: Void.self)
            p.futureResult.assumeIsolated().whenComplete { _ in
                self.inChannel -= n
                self.eventually()
            }
            context.writeAndFlush(NIOAny(HTTPServerResponsePart.body(.byteBuffer(Self.block.getSlice(at: 0, length: n)!))), promise: p)
        }
        if rest == 0, inChannel == 0, !finished { finished = true; done() }
    }

    /// Continue outside of the running pass; inside it the loop goes on by itself.
    private func eventually() {
        guard !finished else { return }
        if inNext { context.eventLoop.assumeIsolated().execute { self.next() } } else { next() }
    }

    func cancel() { finished = true }
}

/// `/performance…`: state of the machine, one check at a time, reports of the last 30 days. Only at home.
extension RequestHandler {
    /// Longest download of one request; the device stops earlier by itself.
    static let performanceBytes = 8 << 30

    func performanceMachine(_ context: ChannelHandlerContext, _ k: HTTPRequestHead) {
        let d = services, address = context.localAddress?.ipAddress
        inPool(context, k, { d.machineStatus(address: address) }) { self.json(context, k, .ok, JSON.encode($0)) }
    }

    func performanceBegin(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ t: AccessGrant.Token) {
        switch services.performance.begin(token: t.number, playing: services.playbackRunning()) {
        case let .failure(r):
            failure(context, k, .conflict, r.reason == .busy ? "performance_busy" : "performance_playing",
                    Message(r.reason == .busy ? "performance_busy" : "performance_playing"))
        case let .success(slot):
            let catalog = services.catalog, service = services.performance
            inPool(context, k, { () throws -> [Demand] in
                do { return try catalog.demands() } catch { service.end(slot.id, token: slot.token); throw error }
            }) { demands in
                self.json(context, k, .created, JSON.encode(PerformanceRun(runId: slot.id, expiresSeconds: Int(PerformanceService.expires), demands: demands)))
            }
        }
    }

    /// Every request of a check keeps its place; false: response written.
    private func running(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ t: AccessGrant.Token) -> Bool {
        if services.performance.touch(id, token: t.number) { return true }
        failure(context, k, .notFound, "not_found", Message("performance_run_unknown"))
        return false
    }

    /// Small answer for measuring the response time.
    func performancePing(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ t: AccessGrant.Token) {
        guard running(context, k, id, t) else { return }
        respond(context, k, .noContent, HTTPHeaders(), body: [])
    }

    func performanceEnd(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ t: AccessGrant.Token) {
        services.performance.end(id, token: t.number)
        respond(context, k, .noContent, HTTPHeaders(), body: [])
    }

    func performanceDisks(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ t: AccessGrant.Token) {
        guard running(context, k, id, t) else { return }
        let d = services, p = context.eventLoop.makePromise(of: [DiskProbe]?.self)
        // Background work steps back as it does for a film; otherwise the check would measure the server's own ingest
        d.last.media(who: "performance check")
        p.completeWithTask {
            let sources = try await d.pool.runIfActive { try d.catalog.filesBySource() }
            return try await d.performance.probe(id, sources: sources, roots: d.catalog.allowedRoots)
        }
        p.futureResult.assumeIsolated().whenComplete { r in
            switch r {
            case let .success(items?): self.json(context, k, .ok, JSON.encode(DiskProbeList(items: items)))
            case .success(nil): self.failure(context, k, .conflict, "performance_busy", Message("performance_busy"))
            case let .failure(f):
                d.logger.error("Performance check, disks: \(f)")
                self.failure(context, k, .internalServerError, "internal", Message("internal"))
            }
        }
    }

    private func payloadHeader(_ bytes: Int) -> HTTPHeaders {
        var h = HTTPHeaders()
        h.add(name: "content-type", value: "application/octet-stream")
        h.add(name: "content-length", value: String(bytes))
        h.add(name: "cache-control", value: "no-store")
        return h
    }

    /// Network alone.
    func performanceMemory(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ t: AccessGrant.Token) {
        guard running(context, k, id, t) else { return }
        services.last.media(who: "performance check")
        let bytes = Self.performanceBytes
        writeHeader(context, k, .ok, payloadHeader(bytes))
        guard k.method != .HEAD else { return stop(context, k, status: .ok, bytes: 0) }
        let a = MemoryDelivery(context: context, bytes: bytes, readAhead: services.readAhead, measuredValues: services.measuredValues) {
            self.delivery = nil
            self.stop(context, k, status: .ok, bytes: UInt64(bytes))
        }
        delivery = a
        a.next()
    }

    /// Disk, server and network together: a piece of a random film, read like for playback. `source_id`: from this source.
    /// Only films the profile may see: the piece can be a whole small file.
    func performanceFilm(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ t: AccessGrant.Token) {
        guard running(context, k, id, t) else { return }
        let d = services, wanted = Query(k.uri).earliest("source_id")
        d.last.media(who: "performance check")
        d.pool.runIfActive(eventLoop: context.eventLoop) { () throws -> (fd: CInt, range: Range<UInt64>)? in
            let files = try d.catalog.filesBySource(seenBy: Self.profile(t, d)).filter { wanted == nil || $0.source.id == wanted }.flatMap(\.files)
            // Long enough for the whole measurement, if there is such a file
            let large = files.filter { $0.size >= 2 << 30 }
            for f in (large.isEmpty ? files.sorted { $0.size > $1.size }.prefix(5) : large.shuffled().prefix(5)) {
                let g = Posix.openWithin(f.path, d.catalog.allowedRoots)
                guard g.fd >= 0 else { continue }
                var st = stat()
                guard fstat(g.fd, &st) == 0, st.st_size > 0 else { close(g.fd); continue }
                let size = UInt64(st.st_size), start = size >= 2 << 30 ? UInt64.random(in: 0...(size / 2) / 4096) * 4096 : 0
                let end = min(size, start + UInt64(Self.performanceBytes))
                DiskProbing.forget(g.fd, start, Int(end - start))
                return (g.fd, start..<end)
            }
            return nil
        }.assumeIsolated().whenComplete { r in
            switch r {
            case let .success(g?):
                guard context.channel.isActive else { close(g.fd); return }
                self.writeHeader(context, k, .ok, self.payloadHeader(g.range.count))
                guard k.method != .HEAD else { close(g.fd); return self.stop(context, k, status: .ok, bytes: 0) }
                let a = Delivery(context: context, fd: g.fd, range: g.range, pool: d.pool, blockSize: d.blockSize, readAhead: d.readAhead,
                                 snapshot: d.bufferLevel, playback: false, measuredValues: d.measuredValues) { result in
                    self.delivery = nil
                    switch result {
                    case let .success(n): self.stop(context, k, status: .ok, bytes: n)
                    case let .failure(f):
                        d.logger.warning("Performance check, film: \(f)")
                        context.close(promise: nil)
                    }
                }
                self.delivery = a
                a.start()
            case .success(nil): self.failure(context, k, .notFound, "not_found", Message("performance_no_film"))
            case let .failure(f):
                d.logger.error("Performance check, film: \(f)")
                self.failure(context, k, .internalServerError, "internal", Message("internal"))
            }
        }
    }

    // MARK: Reports

    func performanceReports(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ t: AccessGrant.Token) {
        let q = Query(k.uri), catalog = services.catalog
        let kind = q.earliest("kind").map(PerformanceReport.Kind.init(rawValue:))
        if let raw = kind?.rawValue, kind?.isKnown == false {
            return invalid(context, k, "kind", Message("value_unknown_known", ["value": .text(raw), "known": "check, playback"]))
        }
        let limit = min(200, max(1, q.earliest("limit").flatMap { Int($0) } ?? 50))
        // Everybody sees the own device, `manage` the whole home
        let token = t.may(.manage) && q.earliest("own") != "1" ? nil : t.number
        inPool(context, k, { try catalog.performanceReports(token: token, kind: kind, limit: limit) }) {
            self.json(context, k, .ok, JSON.encode(PerformanceReportList(items: $0)))
        }
    }

    /// Largest number in a report: more than any counter, size or time reaches (9 PB, 285 million years).
    static let performanceNumberAtMost = 9.0e15

    static func plausible(_ v: JSONValue) -> Bool {
        switch v {
        case .whole, .number: abs(v.number ?? 0) <= performanceNumberAtMost
        case let .list(l): l.allSatisfy(plausible)
        case let .object(o): o.values.allSatisfy(plausible)
        default: true
        }
    }

    func performanceReportAdd(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ content: [UInt8], _ t: AccessGrant.Token) {
        guard var r = readInto(PerformanceReport.self, context, k, content) else { return }
        guard r.kind.isKnown else { return invalid(context, k, "kind", Message("value_unknown_known", ["value": .text(r.kind.rawValue), "known": "check, playback"])) }
        guard r.kind == .check ? r.check != nil : r.playback != nil else {
            return invalid(context, k, r.kind.rawValue, Message("json_missing"))
        }
        // No device measures such values; the rules calculate with them, and the report would be read again and again
        if let sent = try? JSON.decode(JSONValue.self, content), !Self.plausible(sent) {
            let most = Self.performanceNumberAtMost
            return invalid(context, k, r.kind.rawValue, Message("range_between", ["from": .number(-most), "to": .number(most)]))
        }
        // The verdict always comes from the server's own rules
        if r.kind == .check { r.playback = nil; r.result = r.check.map(PerformanceRules.evaluate) } else { r.check = nil; r.result = nil }
        if var p = r.playback {
            p.moreStalls = max(0, p.moreStalls).addingSaturating(max(0, p.stalls.count - PlaybackLog.stallsKept))
            p.stalls = p.stalls.prefix(PlaybackLog.stallsKept).map { s in var s = s; s.samples = s.samples.suffix(PlaybackLog.samplesKept); return s }
            r.playback = p
        }
        let catalog = services.catalog, access = services.access, report = r
        inPool(context, k, { () throws -> PerformanceReport in
            let device = try t.device.flatMap { try access.device(number: $0)?.name } ?? t.name
            return try catalog.performanceReportAdd(report, token: t.number, device: device)
        }) { self.json(context, k, .created, JSON.encode($0)) }
    }

    func performanceReportsRemove(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ t: AccessGrant.Token) {
        let catalog = services.catalog, token = t.may(.manage) ? nil : t.number
        inPool(context, k, { try catalog.performanceReportsRemove(token: token) }) { self.respond(context, k, .noContent, HTTPHeaders(), body: []) }
    }
}

extension Services {
    /// State of the machine, as the performance check and the MCP tool see it.
    func machineStatus(address: String?) -> MachineStatus {
        var work: [String] = []
        if catalog.ingestState.withLockedValue({ $0.runningSince }) != nil { work.append("ingest") }
        if let j = try? catalog.runningJobs() { work += j }
        return performance.watch.status(address: address, sources: catalog.db.withLock { catalog.sources }, pressure: loadPressure?.currentSnapshot(),
                                        background: work, playbackRunning: playbackRunning())
    }
}

extension Catalog {
    /// Kinds of the jobs being worked on right now: `checksums` for a running scan, `conversion` for everything of the converter.
    func runningJobs() throws -> [String] {
        try db.withLock {
            let s = try db.instruction("SELECT DISTINCT kind FROM job WHERE status = 'running'")
            var r: Set<String> = []
            while try s.line() { r.insert(s.text(0) == "scan" ? "checksums" : "conversion") }
            return r.sorted()
        }
    }
}
