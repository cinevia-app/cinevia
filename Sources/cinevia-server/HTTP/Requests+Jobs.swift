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

/// Jobs for the converter and the event stream (tags `jobs`, `events`).
extension RequestHandler {
    func jobNumber(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String) -> Int64? {
        guard let n = Catalog.jobNumber(id) else {
            failure(context, k, .notFound, "not_found", Message("job_unknown", ["job_id": .text(id)]))
            return nil
        }
        return n
    }

    /// Errors from the catalog as a response.
    func jobError(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ f: Error, id: String? = nil) {
        switch f as? JobError {
        case .notFound?: failure(context, k, .notFound, "not_found", Message("job_unknown", ["job_id": .text(id ?? "")]))
        case let .invalid(field, message)?: invalid(context, k, field, message)
        // `job_reassigned` (server session 52): withdrawn for lack of receipt confirmation, the converter stops
        case let .notAssigned(m)?: failure(context, k, .conflict, m.code == "job_reassigned" ? m.code : "job_not_assigned", m)
        case let .alreadyFinished(a)?: failure(context, k, .conflict, "job_finished", Message("job_already_finished", ["job_id": .text(a.id), "status": .text(a.status.rawValue)]))
        case let .notRetryable(a)?: failure(context, k, .conflict, "job_not_retryable", Message("job_not_retryable", ["job_id": .text(a.id), "status": .text(a.status.rawValue)]))
        case nil:
            services.logger.error("\(k.method.rawValue) \(k.uri): \(f)")
            failure(context, k, .internalServerError, "internal", Message("internal"))
        }
    }

    /// Like `inPool`, but catalog errors become 400/404/409.
    func jobInPool<T: Sendable>(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, id: String? = nil,
                                    _ work: @escaping @Sendable () throws -> T, _ next: @escaping (T) -> Void) {
        services.pool.runIfActive(eventLoop: context.eventLoop, work).assumeIsolated().whenComplete { e in
            switch e {
            case let .success(w): next(w)
            case let .failure(f): self.jobError(context, k, f, id: id)
            }
        }
    }

    func jobCreate(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ content: [UInt8]) {
        guard let creation = readInto(JobCreation.self, context, k, content) else { return }
        let catalog = services.catalog
        let pool = services.pool
        // convert_video reads the DVD title first (opens the disc image, outside the lock)
        let p = context.eventLoop.makePromise(of: (Job, Bool).self)
        p.completeWithTask {
            let v = try await catalog.jobPrepare(creation)
            return try await pool.runIfActive { try catalog.jobCreate(v, now: Posix.now) }
        }
        p.futureResult.assumeIsolated().whenComplete { e in
            guard case let .success((a, new)) = e else {
                if case let .failure(f) = e { self.jobError(context, k, f) }
                return
            }
            if new { self.services.logger.notice("Job \(a.id): \(a.kind) for \(a.fileId ?? "?") created") }
            var h = HTTPHeaders()
            h.add(name: "location", value: "/api/\(Product.apiVersion)/jobs/\(a.id)")
            self.json(context, k, new ? .created : .ok, JSON.encode(a), header: h)
        }
    }

    /// `POST /jobs/batch`: one job per title from `title_ids` or per episode of `series_id` (and `season`),
    /// as with `POST /jobs`; titles without a suitable variant are listed in `rejected`.
    func jobBatch(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ content: [UInt8]) {
        guard let s = readInto(JobBatch.self, context, k, content) else { return }
        let list = s.titleIds ?? []
        guard list.isEmpty != (s.seriesId == nil) else { return invalid(context, k, "title_ids", Message("batch_title_or_series")) }
        if s.season != nil, s.seriesId == nil { return invalid(context, k, "season", Message("season_without_series")) }
        guard list.count <= Catalog.batchAtMost else {
            return invalid(context, k, "title_ids", Message("range_between", ["from": .whole(1), "to": .whole(Catalog.batchAtMost)]))
        }
        let catalog = services.catalog, pool = services.pool, logger = services.logger
        let p = context.eventLoop.makePromise(of: BatchResult?.self)
        p.completeWithTask {
            var title = list
            if let series = s.seriesId {
                guard let f = try await pool.runIfActive({
                    try catalog.seriesEpisodes(series, season: s.season, limit: Catalog.batchAtMost, fromPoint: 0, reachable: catalog.reachability())
                }) else { return nil }
                title = f.items.map(\.id)
            }
            return try await catalog.batchCreate(s, title: title, now: Posix.now)
        }
        p.futureResult.assumeIsolated().whenComplete { e in
            switch e {
            case let .success(r?):
                logger.notice("Batch \(s.kind): \(r.new) jobs created, \(r.items.count - r.new) already open, \(r.rejected.count) rejected")
                self.json(context, k, r.new > 0 ? .created : .ok, JSON.encode(r))
            case .success(nil):
                self.failure(context, k, .notFound, "not_found", Message("series_unknown", ["series_id": .text(s.seriesId ?? "")]))
            case let .failure(f): self.jobError(context, k, f)
            }
        }
    }

    /// `POST /jobs/enqueue`: `convert_video` for all DVD titles with `conversion: possible`, movies
    /// first, then series season by season, at most `cap`; `?probe=1` only counts. The body may be missing.
    func enqueue(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ content: [UInt8]) {
        var e = Enqueue()
        if !content.isEmpty { guard let x = readInto(Enqueue.self, context, k, content) else { return }; e = x }
        let q = Query(k.uri)
        if let p = q.earliest("probe") {
            guard ["1", "0", "true", "false"].contains(p) else { return invalid(context, k, "probe", Message("one_of", ["values": .list([.text("1"), .text("0")])])) }
            e.probe = p == "1" || p == "true"
        }
        if let g = e.limit, !(1...Enqueue.limitAtMost).contains(g) {
            return invalid(context, k, "cap", Message("range_between", ["from": .whole(1), "to": .whole(Enqueue.limitAtMost)]))
        }
        let catalog = services.catalog, logger = services.logger, input = e
        let p = context.eventLoop.makePromise(of: EnqueueResult.self)
        let beginning = ContinuousClock.now
        p.completeWithTask { try await catalog.enqueue(input, now: Posix.now) }
        p.futureResult.assumeIsolated().whenComplete { r in
            switch r {
            case let .success(x):
                let ms = (ContinuousClock.now - beginning).components
                if !x.probe { logger.notice("Enqueue: \(x.message) (\(ms.seconds * 1000 + ms.attoseconds / 1_000_000_000_000_000) ms)") }
                self.json(context, k, !x.probe && x.new > 0 ? .created : .ok, JSON.encode(x))
            case let .failure(f): self.jobError(context, k, f)
            }
        }
    }

    /// The profile whose age rating applies to the jobs; a converter works for every title.
    static func jobsProfile(_ t: AccessGrant.Token, _ d: Services) throws -> ProfileLine? { t.isConverter ? nil : try profile(t, d) }

    func jobsList(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ t: AccessGrant.Token) {
        let q = Query(k.uri)
        guard let (limit, fromPoint) = page(context, k, q) else { return }
        let status = q.all("status").map(JobStatus.init(rawValue:))
        let kind = q.earliest("kind").map(JobKind.init(rawValue:))
        let catalog = services.catalog, d = services
        inPool(context, k, { try catalog.jobs(status: status, kind: kind, limit: limit, fromPoint: fromPoint, now: Posix.now, profile: try Self.jobsProfile(t, d)) }) { l in
            self.json(context, k, .ok, JSON.encode(l))
        }
    }

    func jobRead(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ t: AccessGrant.Token) {
        guard let n = jobNumber(context, k, id) else { return }
        let catalog = services.catalog, d = services
        inPool(context, k, { try catalog.job(n, profile: try Self.jobsProfile(t, d)) }) { a in
            guard let a else { return self.failure(context, k, .notFound, "not_found", Message("job_unknown", ["job_id": .text(id)])) }
            self.json(context, k, .ok, JSON.encode(a))
        }
    }

    func jobCancel(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String) {
        guard let n = jobNumber(context, k, id) else { return }
        let catalog = services.catalog
        jobInPool(context, k, id: id, { try catalog.jobCancel(n, now: Posix.now) }) { a in
            self.services.logger.notice("Job \(a.id) canceled")
            self.json(context, k, .ok, JSON.encode(a))
        }
    }

    /// `POST /jobs/{id}/retry`: create the creation request of a job with `error` or `canceled` again,
    /// as with `POST /jobs` (`convert_video` reads the DVD title again). `201` with the new
    /// job, `200` if an identical job is already open, `409` for `waiting`, `running` or `done`.
    func jobRetry(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ t: AccessGrant.Token) {
        guard let n = jobNumber(context, k, id) else { return }
        let catalog = services.catalog
        let pool = services.pool
        let p = context.eventLoop.makePromise(of: (Job, Bool).self)
        p.completeWithTask {
            let old = try await pool.runIfActive { try catalog.jobToRetry(n) }
            let v = try await catalog.jobPrepare(old.creation)
            return try await pool.runIfActive { try catalog.jobCreate(v, now: Posix.now) }
        }
        p.futureResult.assumeIsolated().whenComplete { e in
            guard case let .success((a, new)) = e else {
                if case let .failure(f) = e { self.jobError(context, k, f, id: id) }
                return
            }
            if new { self.services.logger.notice("Job \(id) retried as \(a.id)") }
            self.services.audit.writeFile("job_retried", from: t.id, target: id, new ? "new as \(a.id)" : "already open as \(a.id)")
            var h = HTTPHeaders()
            h.add(name: "location", value: "/api/\(Product.apiVersion)/jobs/\(a.id)")
            self.json(context, k, new ? .created : .ok, JSON.encode(a), header: h)
        }
    }

    /// Long polling: check every second, at most `claimWait` seconds, then `204`.
    func jobClaim(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ content: [UInt8], _ token: AccessGrant.Token) {
        guard let a = readInto(JobClaim.self, context, k, content) else { return }
        // `supports.kinds` (server extension): only these kinds; all if not given.
        let kinds = (try? JSON.decode(ClaimKinds.self, content))?.supports?.kinds
        let deadline = a.deadline ?? Catalog.deadlineStandard
        guard (30...86_400).contains(deadline) else { return invalid(context, k, "deadline", Message("range_seconds", ["from": .whole(30), "to": .whole(86400)])) }
        let catalog = services.catalog
        // Remember who claims and what it is missing (server session 33); without kinds there is nothing to assign
        let missing = (a.missing ?? []).filter { !$0.isEmpty }.prefix(8).map { String($0.prefix(40)) }
        let canKinds = kinds ?? JobClaim.Can.standardKinds
        if catalog.converterMessages.report(token: token.number, name: token.name, converter: a.converter, kinds: canKinds,
                                             missing: missing, now: Posix.now) {
            if missing.isEmpty {
                services.logger.notice("Converter \(token.name) (\(token.id)) has all tools again")
            } else if canKinds.isEmpty {
                services.logger.warning("Converter \(token.name) (\(token.id)) reports: \(missing.joined(separator: ", ")) missing, it converts nothing")
            } else {
                services.logger.info("Converter \(token.name) (\(token.id)) reports: \(missing.joined(separator: ", ")) missing, it only takes \(canKinds.map(\.rawValue).joined(separator: ", "))")
            }
        }
        if kinds?.isEmpty == true { return respond(context, k, .noContent, HTTPHeaders(), body: []) }
        let to = Posix.now + Int64(services.claimWait)
        // Before each round, check whether the claimer is still connected, and immediately return a job that went to a
        // connection closed in the meantime during assignment (server session 51): otherwise it hangs as `running` after a
        // converter ends until the deadline expires. If the claimer is gone, close the connection.
        let logger = services.logger
        func attempt() {
            Self.stillConnected(context.channel).assumeIsolated().whenSuccess { open in
                guard open else { return context.close(promise: nil) }
                self.jobInPool(context, k, {
                    try catalog.jobClaim(supports: a.supports, kinds: kinds, deadline: deadline, editor: token.name, token: token.number, now: Posix.now)
                }) { job in
                    guard let job else {
                        guard Posix.now < to else { return self.respond(context, k, .noContent, HTTPHeaders(), body: []) }
                        context.eventLoop.assumeIsolated().scheduleTask(in: .seconds(1)) { attempt() }
                        return
                    }
                    Self.stillConnected(context.channel).assumeIsolated().whenSuccess { open in
                        let id = job.id
                        if open {
                            let confirm = a.confirmReceipt == true
                            logger.notice("Job \(id) assigned to \(token.name) (\(token.id)), deadline \(deadline) s\(confirm ? ", receipt confirmation within \(Self.seconds(catalog.receipt.deadline)) s" : "")")
                            if confirm, let n = Catalog.jobNumber(id) { self.receiptExpect(context.eventLoop, n, id: id, token) }
                            return self.json(context, k, .ok, JSON.encode(job))
                        }
                        context.close(promise: nil)
                        self.services.pool.runIfActive(eventLoop: context.eventLoop) {
                            guard let n = Catalog.jobNumber(id), try catalog.jobReturn(n, token: token.number) != nil else { return }
                            catalog.receipt.reassigned(.connectionClosed)
                            logger.notice("Job \(id) not assigned to \(token.name) (\(token.id)), connection closed, waiting again")
                        }.whenFailure { f in logger.warning("Returning job \(id): \(f)") }
                    }
                }
            }
        }
        attempt()
    }

    /// Expect a receipt confirmation (server session 52): after `receipt.deadline` seconds, check whether the first message
    /// arrived; otherwise set the job back to `waiting` immediately (reassign) and withdraw it from the token. The timer
    /// runs on the connection's event loop, the database in the pool; if it is lost (restart), the follow-up check in
    /// `deadlinesCheck` cleans up on the next claim; after a restart the deadline applies.
    func receiptExpect(_ el: EventLoop, _ n: Int64, id: String, _ token: AccessGrant.Token) {
        let catalog = services.catalog, logger = services.logger, pool = services.pool
        let deadline = catalog.receipt.deadline
        catalog.receipt.expect(n, token: token.number, now: Self.clock())
        el.scheduleTask(in: .milliseconds(Int64(deadline * 1000) + 20)) {
            guard catalog.receipt.due(n, token: token.number, now: Self.clock()) else { return }
            pool.runIfActive(eventLoop: el) {
                guard try catalog.receiptNotConfirmed(n, token: token.number) != nil else { return }
                logger.notice("Job \(id): \(token.name) (\(token.id)) did not confirm receipt within \(Self.seconds(deadline)) s, waiting again and will be reassigned")
            }.whenFailure { f in logger.warning("Reassigning job \(id): \(f)") }
        }
    }

    /// Wall clock in seconds since 1970 with fractions (like `Posix.now`, which the follow-up check in `deadlinesCheck` uses).
    static func clock() -> Double {
        var t = timespec()
        clock_gettime(CLOCK_REALTIME, &t)
        return Double(t.tv_sec) + Double(t.tv_nsec) / 1e9
    }
    /// Whole seconds without decimals, otherwise one decimal place (without `String(format:)`, which is missing on Linux).
    static func seconds(_ s: Double) -> String {
        if s == s.rounded() { return String(Int(s)) }
        let z = Int((s * 10).rounded())
        return "\(z / 10).\(abs(z % 10))"
    }

    /// Whether the claimer of a long poll is still connected. While waiting, the connection does not read (the
    /// pipelining handler holds back `read()` until the response is out), so the client closing does not show in
    /// `isActive`. The TCP state shows it without reading: after its FIN `CLOSE_WAIT`, after RST closed,
    /// only `ESTABLISHED` counts. Without a socket (tests with an embedded channel) or without information, `isActive` applies.
    static func stillConnected(_ channel: Channel) -> EventLoopFuture<Bool> {
        guard channel.isActive else { return channel.eventLoop.makeSucceededFuture(false) }
        guard let s = channel as? SocketOptionProvider else { return channel.eventLoop.makeSucceededFuture(true) }
        #if canImport(Darwin)
        return s.getTCPConnectionInfo().map { $0.tcpi_state == 4 }.recover { _ in channel.isActive }   // TCPS_ESTABLISHED
        #elseif os(Linux)
        return s.getTCPInfo().map { $0.tcpi_state == 1 }.recover { _ in channel.isActive }             // TCP_ESTABLISHED
        #else
        return channel.eventLoop.makeSucceededFuture(channel.isActive)
        #endif
    }

    func jobReport(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ content: [UInt8], _ token: AccessGrant.Token) {
        guard let n = jobNumber(context, k, id) else { return }
        // The first message confirms receipt (`confirm_receipt`, server session 52); right on arrival, not
        // only in the pool, so that a queue there does not count as a missing confirmation
        services.catalog.receipt.confirm(n, token: token.number)
        guard let m = readInto(JobMessage.self, context, k, content) else { return }
        if let f = m.progress, !(0...1).contains(f) { return invalid(context, k, "progress", Message("range_between", ["from": .whole(0), "to": .whole(1)])) }
        // `result_path` (protocol 3, optional path): done with a file that the converter itself
        // wrote into the source as `<path>.part`.
        if let path = (try? JSON.decode(MessageWithPath.self, content))?.resultPath {
            guard m.status == .done else { return invalid(context, k, "result_path", Message("only_with_status", ["status": .text("done")])) }
            return doneWithPath(context, k, id, n, path, m, token)
        }
        let catalog = services.catalog
        jobInPool(context, k, id: id, { try catalog.jobReport(n, m, token: token.number, now: Posix.now) }) { a in
            if a.status != .running { self.services.logger.notice("Job \(a.id): \(a.status)\(a.message.map { " (\($0))" } ?? "")") }
            self.json(context, k, .ok, JSON.encode(a))
        }
    }

    /// `PUT /jobs/{id}/result` with `Content-Type: application/json` and `{"path": "..."}`: the
    /// converter wrote the result into the source itself (mounted), as `<path>.part`.
    /// The server checks the header as for an upload, renames it and registers the variant.
    func resultReference(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ content: [UInt8], _ token: AccessGrant.Token) {
        guard let n = jobNumber(context, k, id) else { return }
        services.catalog.receipt.confirm(n, token: token.number)
        guard let v = readInto(ResultReference.self, context, k, content) else { return }
        let catalog = services.catalog
        let p = context.eventLoop.makePromise(of: (File, String).self)
        p.completeWithTask { try await Self.refAccept(catalog, n, v.path, token, field: "path", check: v.check) }
        p.futureResult.assumeIsolated().whenComplete { e in
            switch e {
            case let .success((d, path)):
                self.services.logger.notice("Result \(d.id) for \(id) from \(token.name) accepted in the source: \(path)")
                var h = HTTPHeaders()
                h.add(name: "location", value: "/api/\(Product.apiVersion)/files/\(d.id)")
                self.json(context, k, .created, JSON.encode(d), header: h)
            case let .failure(f):
                self.services.logger.warning("Result for \(id) rejected: \(f)")
                self.jobError(context, k, f, id: id)
            }
        }
    }

    /// `PUT /jobs/{id}/result` with `Content-Type: image/jpeg`: thumbnail of a `thumbnail` job.
    /// 201 with the finished job; `Location` points to the title's poster.
    func thumbnailAccept(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ content: [UInt8], _ token: AccessGrant.Token) {
        guard let n = jobNumber(context, k, id) else { return }
        services.catalog.receipt.confirm(n, token: token.number)
        // `?second=`: the position the converter used (session 23)
        let second: Double?
        if let t = Query(k.uri).earliest("second") {
            guard let z = Double(t), z.isFinite else { return invalid(context, k, "second", Message("positive_number")) }
            second = z
        } else {
            second = nil
        }
        let catalog = services.catalog
        services.pool.runIfActive(eventLoop: context.eventLoop) {
            try catalog.thumbnailAccept(n, image: content, token: token.number, now: Posix.now, second: second)
        }.assumeIsolated().whenComplete { e in
            switch e {
            case let .success(a):
                self.services.logger.notice("Thumbnail for \(id) (\(a.titleId ?? "?")) from \(token.name): \(content.count) bytes\(second.map { " at \($0) s" } ?? "")")
                var h = HTTPHeaders()
                let kind = a.kind == .backdrop ? "backdrop" : "poster"
                if let t = a.titleId { h.add(name: "location", value: "/api/\(Product.apiVersion)/titles/\(t)/images/\(kind)") }
                self.json(context, k, .created, JSON.encode(a), header: h)
            case let .failure(f):
                self.services.logger.warning("Thumbnail for \(id) rejected: \(f)")
                self.jobError(context, k, f, id: id)
            }
        }
    }

    /// `PUT /jobs/{id}/result` with `Content-Type: text/vtt`: recognized subtitles of a `recognize_subtitles` job
    /// (server session 46). 201 with the finished job; the file then sits next to the variant's file.
    func subtitleAccept(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ content: [UInt8], _ token: AccessGrant.Token) {
        guard let n = jobNumber(context, k, id) else { return }
        services.catalog.receipt.confirm(n, token: token.number)
        let catalog = services.catalog
        services.pool.runIfActive(eventLoop: context.eventLoop) {
            try catalog.subtitleAccept(n, text: content, token: token.number, now: Posix.now)
        }.assumeIsolated().whenComplete { e in
            switch e {
            case let .success((a, path, addition)):
                self.services.logger.notice("Subtitles recognized for \(id) (\(a.fileId ?? "?")) from \(token.name): \(content.count) bytes to \(path)\(addition.isEmpty ? "" : " (\(addition))")")
                var h = HTTPHeaders()
                if let d = a.fileId { h.add(name: "location", value: "/api/\(Product.apiVersion)/files/\(d)/subtitles") }
                self.json(context, k, .created, JSON.encode(a), header: h)
            case let .failure(f):
                self.services.logger.warning("Subtitles for \(id) rejected: \(f)")
                self.jobError(context, k, f, id: id)
            }
        }
    }

    static func refAccept(_ catalog: Catalog, _ n: Int64, _ path: String, _ token: AccessGrant.Token, field: String,
                                check: [String: JSONValue]? = nil) async throws -> (File, String) {
        var z: ResultTarget
        do { z = try catalog.resultTarget(n, token: token.number, path: path) } catch let JobError.invalid(_, m) {
            throw JobError.invalid(field: field, message: m)
        }
        z.check = check
        guard let info = Posix.info(z.part) else {
            throw JobError.invalid(field: field, message: Message("part_not_in_source", ["path": .text(path)]))
        }
        return (try await Upload.acceptConnection(z, size: info.size, catalog: catalog), z.path)
    }

    /// `PUT /progress` with `status: done` and `result_path`: accept the result, then finish.
    func doneWithPath(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ n: Int64, _ path: String,
                       _ m: JobMessage, _ token: AccessGrant.Token) {
        let catalog = services.catalog
        let p = context.eventLoop.makePromise(of: (Job, String).self)
        p.completeWithTask {
            let (d, place) = try await Self.refAccept(catalog, n, path, token, field: "result_path")
            var done = m
            done.resultFileId = d.id
            return (try catalog.jobReport(n, done, token: token.number, now: Posix.now), place)
        }
        p.futureResult.assumeIsolated().whenComplete { e in
            switch e {
            case let .success((a, place)):
                self.services.logger.notice("Job \(id): done, result \(a.resultFileId ?? "?") from \(token.name) in the source: \(place)")
                self.json(context, k, .ok, JSON.encode(a))
            case let .failure(f):
                self.services.logger.warning("Result for \(id) rejected: \(f)")
                self.jobError(context, k, f, id: id)
            }
        }
    }

    // MARK: Events (SSE)

    /// Whether the profile of the token has an age rating now. In the pool; if it cannot be read, yes.
    private static func limited(_ t: AccessGrant.Token, _ d: Services) -> Bool { (try? !profile(t, d).seesEverything) ?? true }

    func events(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ token: AccessGrant.Token) {
        // Only catching up needs the profile beforehand
        guard k.headers.contains(name: "last-event-id") else { return events(context, k, token, limited: true) }
        let d = services
        inPool(context, k, { Self.limited(token, d) }) { limited in
            guard context.channel.isActive else { return }
            self.events(context, k, token, limited: limited)
        }
    }

    /// Keeps the order of a stream while the form of an event is decided in the pool. Only on the event loop of the stream.
    private final class EventOrder: @unchecked Sendable {
        private var last: EventLoopFuture<Void>?

        func now(_ work: @escaping @Sendable () -> Void) {
            if let last { last.whenComplete { _ in work() } } else { work() }
        }

        func after(_ f: EventLoopFuture<Bool>, _ work: @escaping @Sendable (Bool) -> Void) {
            let own = (last ?? f.eventLoop.makeSucceededVoidFuture()).flatMap { f }.recover { _ in true }.map(work)
            last = own
            own.whenComplete { _ in if self.last === own { self.last = nil } }
        }
    }

    private func events(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ token: AccessGrant.Token, limited: Bool) {
        let q = Query(k.uri)
        let types = q.all("types")
        var h = HTTPHeaders()
        h.add(name: "content-type", value: "text/event-stream; charset=utf-8")
        h.add(name: "cache-control", value: "no-store")
        h.add(name: "x-accel-buffering", value: "no")
        writeHeader(context, k, .ok, h)
        let channel = context.channel
        let loop = context.eventLoop
        let v1 = legacyV1
        let write: @Sendable ([UInt8]) -> Void = { block in
            guard channel.isActive else { return }
            let block = v1 ? LegacyV1.eventBlock(block) : block
            channel.writeAndFlush(HTTPServerResponsePart.body(.byteBuffer(channel.allocator.buffer(bytes: block))), promise: nil)
        }
        let order = EventOrder(), d = services
        let sendMessage: @Sendable ([UInt8]) -> Void = { block in loop.execute { order.now { write(block) } } }
        let choose: Events.Choice = { full, short in
            loop.execute { order.after(d.pool.runIfActive(eventLoop: loop) { Self.limited(token, d) }) { write($0 ? short : full) } }
        }
        // Revoked or unpaired: stream closed; the next login gets 401.
        let closeNow: @Sendable () -> Void = { channel.close(promise: nil) }
        let (subscription, catchUp, earliest) = services.events.subscribe(types: types, last: k.headers.first(name: "last-event-id"),
                                                                     loop: loop, token: token.number, device: token.device, limited: limited,
                                                                     closeNow: closeNow, choose: choose, sendMessage)
        self.subscription = subscription
        if earliest, let g = token.device { deviceConnection(g, connected: true) }
        // Keep reading so that the client closing shows up immediately (device `connected`). The
        // pipelining handler holds back `read()` while a response is running, and an event stream
        // never ends; under kqueue (macOS) the end would only show with the next heartbeat. Further
        // requests on this connection are discarded by `channelRead`.
        if let p = try? context.pipeline.syncOperations.handler(type: HTTPServerPipelineHandler.self) {
            context.pipeline.syncOperations.removeHandler(p, promise: nil)
        }
        context.read()
        var start = Array(": \(Product.name) events\n\n".utf8)
        switch catchUp {
        case .nothing: break
        case .gap: start += services.events.gapBlock()
        case let .blocks(b): for x in b { start += x }
        }
        // If a restart is pending, a client that opens its stream only now learns about it too (with the remaining time)
        // (when catching up with `Last-Event-ID` the event itself is in the blocks; `at` gives the time there)
        if case .blocks = catchUp {} else if let b = services.events.announcementBlock(types: types) { start += b }
        if v1 { start = LegacyV1.eventBlock(start) }
        context.writeAndFlush(wrapOutboundOut(.body(.byteBuffer(context.channel.allocator.buffer(bytes: start)))), promise: nil)
        let live = Array(": alive\n\n".utf8)
        heartbeat = loop.scheduleRepeatedTask(initialDelay: .seconds(services.heartbeatSeconds),
                                                   delay: .seconds(services.heartbeatSeconds)) { _ in sendMessage(live) }
        services.logger.debug("Event stream opened (\(types.isEmpty ? "all" : types.joined(separator: ","))), \(services.events.subscribers) open")
    }
}

extension RequestHandler {
    /// First stream of a device opened or last one closed: event and `last_connected`.
    func deviceConnection(_ g: Int64, connected: Bool) {
        services.events.sendMessage(connected ? .deviceConnected : .deviceDisconnected, ["device_id": .text("ger-\(g)")])
        services.logger.info("Device ger-\(g) \(connected ? "connected" : "disconnected")")
        let access = services.access
        services.pool.submit { _ in try? access.deviceConnected(number: g, now: Posix.now) }
    }
}

/// Server extensions to the protocol (docs/server.md, converter section).
struct ClaimKinds: Decodable {
    struct Can: Decodable { var kinds: [JobKind]? }
    var supports: Can?
}

/// `JobMessage.result_path` from protocol 3 (not yet in the CineviaProtocol package on main).
struct MessageWithPath: Decodable {
    var resultPath: String?
    enum CodingKeys: String, CodingKey { case resultPath = "result_path" }
}

struct ResultReference: Decodable, Sendable {
    /// Relative to the original's source; the file is there as `<path>.part`.
    var path: String
    /// Companion audio: summary of the self-check (server task 70).
    var check: [String: JSONValue]?
}
