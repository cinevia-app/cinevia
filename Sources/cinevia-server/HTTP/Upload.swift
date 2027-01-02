#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif
import CineviaProtocol
import NIOCore
import NIOHTTP1
import NIOPosix

/// `PUT /jobs/{id}/result`: the converter uploads the finished file. The body goes as a
/// stream to disk (`<source>/.conversions/<name>.part`), with backpressure via `autoRead`;
/// none of it stays in memory longer than the buffer (at most `upperBound`). Then the server
/// reads the header, checks it against the job and registers the file as a new variant.
final class Upload {
    static let upperBound = 8 * 1024 * 1024
    static let lowerBound = 2 * 1024 * 1024

    enum State { case check, writeFile, complete, past }

    private unowned let handler: RequestHandler
    private let context: ChannelHandlerContext
    private let header: HTTPRequestHead
    private let expected: UInt64
    private var state = State.check
    private var waitQueue: [ByteBuffer] = []
    private var waiting = 0
    private var writesCurrently = false
    private var endWatched = false
    private var readsNot = false
    private var fd: CInt = -1
    private var written: UInt64 = 0
    private var target: ResultTarget?

    init(handler: RequestHandler, context: ChannelHandlerContext, header: HTTPRequestHead, expected: UInt64) {
        self.handler = handler; self.context = context; self.header = header; self.expected = expected
    }

    private var services: Services { handler.services }

    func readOn(_ on: Bool) {
        guard on == readsNot else { return }
        readsNot = !on
        context.channel.setOption(ChannelOptions.autoRead, value: on).whenComplete { _ in }
        if on { context.read() }
    }

    /// Check token and job, create the file. Buffer until then (at most `upperBound`).
    func start(_ secret: String, job n: Int64) {
        readOn(false)
        let access = services.access
        services.pool.runIfActive(eventLoop: context.eventLoop) { try access.check(secret, now: Posix.now) }
            .assumeIsolated().whenComplete { e in
                switch e {
                case let .success(t?) where t.may(.convert) && !t.waiting:
                    self.prepare(n, t)
                case .success(_?):
                    self.fail { self.handler.failure(self.context, self.header, .forbidden, "permission_missing", Message("permission_needed", ["permission": .text("convert")])) }
                case .success(nil):
                    self.fail { self.handler.notRegistered(self.context, self.header, Message("token_invalid")) }
                case let .failure(f):
                    self.fail { self.handler.jobError(self.context, self.header, f) }
                }
            }
    }

    private func prepare(_ n: Int64, _ token: AccessGrant.Token) {
        guard state == .check else { return }
        let catalog = services.catalog, space = services.spaceWatch, bytes = Int64(clamping: expected)
        services.pool.runIfActive(eventLoop: context.eventLoop) { () throws -> (ResultTarget, CInt) in
            let z = try catalog.resultTarget(n, token: token.number)
            // Source disk full: reject before anything is written (the converter retries later)
            try space?.suffices(z.sourcePath, bytes: bytes)
            // `.conversions/` only if the result goes there (companion audio sits next to the original; server session
            // 85: the folder was always created, and in an archive root without write permission that gave a 500)
            let folder = Catalog.folderFrom(z.full)
            if Posix.isConversion(z.path) {
                do { try Posix.folderCreate(folder) } catch let PosixError.file(p, e) where e == EACCES || e == EPERM || e == EROFS {
                    throw JobError.invalid(field: "result", message: Message("target_not_writable", ["path": .text(Catalog.folderFrom(p))]))
                }
            }
            // Like `.orphaned`: a link in place of the folder (or the part file) would divert the result out of the source
            guard !Posix.isLink(folder) else { throw PosixError.file(folder, ELOOP) }
            unlink(z.part)
            let fd = open(z.part, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
            guard fd >= 0 else {
                let e = errno
                if e == EACCES || e == EPERM || e == EROFS {
                    throw JobError.invalid(field: "result", message: Message("target_not_writable", ["path": .text(folder)]))
                }
                throw PosixError.file(z.part, e)
            }
            return (z, fd)
        }.assumeIsolated().whenComplete { e in
            switch e {
            case let .success((z, fd)):
                guard self.state == .check else { close(fd); Posix.delete(z.part); return }
                self.target = z; self.fd = fd; self.state = .writeFile
                self.services.logger.info("Result for \(Catalog.jobId(n)) from \(token.name): \(self.expected) bytes to \(z.path)")
                if self.header.headers.first(name: "expect")?.lowercased() == "100-continue" {
                    self.context.writeAndFlush(self.handler.wrapOutboundOut(.head(HTTPResponseHead(version: self.header.version, status: .continue))), promise: nil)
                }
                self.readOn(true)
                self.pump()
            case let .failure(f as SpaceWatch.Defect):
                self.services.logger.warning("Result for \(Catalog.jobId(n)) rejected: \(f.message.text)")
                self.fail { self.handler.failure(self.context, self.header, .insufficientStorage, "internal", f.message) }
            case let .failure(f):
                self.fail { self.handler.jobError(self.context, self.header, f, id: Catalog.jobId(n)) }
            }
        }
    }

    func data(_ b: ByteBuffer) {
        guard state == .check || state == .writeFile else { return }
        if written + UInt64(waiting) + UInt64(b.readableBytes) > expected {
            return fail { self.handler.failure(self.context, self.header, .badRequest, "invalid_request", Message("more_than_length")) }
        }
        waitQueue.append(b)
        waiting += b.readableBytes
        if waiting > Self.upperBound { readOn(false) }
        pump()
    }

    func end() {
        endWatched = true
        pump()
    }

    private func pump() {
        guard state == .writeFile, !writesCurrently else { return }
        if waitQueue.isEmpty {
            if endWatched { complete() }
            return
        }
        let parts = waitQueue
        waitQueue.removeAll(keepingCapacity: true)
        let n = waiting
        waiting = 0
        writesCurrently = true
        let fd = self.fd
        services.pool.runIfActive(eventLoop: context.eventLoop) { () throws -> Int in
            for t in parts {
                try t.withUnsafeReadableBytes { p in
                    var fromPoint = 0
                    while fromPoint < p.count {
                        let w = write(fd, p.baseAddress! + fromPoint, p.count - fromPoint)
                        if w < 0 { if errno == EINTR { continue }; throw PosixError.file("result", errno) }
                        fromPoint += w
                    }
                }
            }
            return n
        }.assumeIsolated().whenComplete { e in
            self.writesCurrently = false
            switch e {
            case let .success(n):
                self.written += UInt64(n)
                if self.waiting < Self.lowerBound { self.readOn(true) }
                self.pump()
            case let .failure(f):
                self.services.logger.error("Writing result: \(f)")
                self.fail { self.handler.failure(self.context, self.header, .insufficientStorage, "internal", Message("result_not_written", ["reason": .text("\(f)")])) }
            }
        }
    }

    private func complete() {
        guard let z = target else { return }
        state = .complete
        close(fd); fd = -1
        guard written == expected else {
            return fail { self.handler.failure(self.context, self.header, .badRequest, "invalid_request", Message("less_than_length", ["actual": .whole(Int(self.written)), "should": .whole(Int(clamping: self.expected))])) }
        }
        let catalog = services.catalog
        let expected = self.expected
        let p = context.eventLoop.makePromise(of: File.self)
        p.completeWithTask { try await Self.acceptConnection(z, size: expected, catalog: catalog) }
        p.futureResult.assumeIsolated().whenComplete { e in
            self.state = .past
            self.handler.upload = nil
            switch e {
            case let .success(d):
                self.services.logger.notice("Result \(d.id) for \(Catalog.jobId(z.job)) accepted: \(z.path)")
                var h = HTTPHeaders()
                h.add(name: "location", value: "/api/\(Product.apiVersion)/files/\(d.id)")
                self.handler.json(self.context, self.header, .created, JSON.encode(d), header: h)
            case let .failure(f):
                self.services.logger.warning("Result for \(Catalog.jobId(z.job)) rejected: \(f)")
                self.handler.jobError(self.context, self.header, f)
            }
        }
    }

    /// `<target>.part` is complete: read the header, check it against the job, rename, register.
    /// On any error, the partial file is gone afterwards.
    static func acceptConnection(_ z: ResultTarget, size: UInt64, catalog: Catalog) async throws -> File {
        do {
            let e = try await TechnicalReader.readInto(path: z.part, size: size, kind: TechnicalReader.fileKind(z.full))
            if let reason = Catalog.resultCheck(e.tech, z.creation) { throw JobError.invalid(field: "result", message: reason) }
            // First note the target, then rename, then register: if the server goes down in between, the
            // next start finds the file via the note (Catalog+Restart.swift) instead of ingesting it as a new movie
            try catalog.resultTargetRemark(z)
            try Posix.renameItem(z.part, z.full)
            guard let info = Posix.info(z.full) else { throw PosixError.file(z.full, ENOENT) }
            return try catalog.resultAccept(z, e, info: info, now: Posix.now)
        } catch let f as JobError {
            Posix.delete(z.part)
            throw f
        } catch {
            Posix.delete(z.part)
            throw JobError.invalid(field: "result", message: Message("header_unreadable", ["reason": .text("\(error)")]))
        }
    }

    /// Write the response and close the connection (the rest of the body is not read).
    private func fail(_ response: () -> Void) {
        guard state != .past else { return }
        state = .past
        cleanup()
        handler.upload = nil
        response()
        context.channel.close(promise: nil)
    }

    private func cleanup() {
        if fd >= 0 { close(fd); fd = -1 }
        if let z = target { Posix.delete(z.part) }
    }

    func cancel() {
        guard state != .past else { return }
        state = .past
        cleanup()
    }
}

extension RequestHandler {
    /// From `channelRead` on the header of `PUT /jobs/{id}/result`.
    func beginUpload(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String) {
        guard let n = Catalog.jobNumber(id) else {
            return closingError(context, k, .notFound, "not_found", "Job \(id) does not exist.")
        }
        guard let length = k.headers.first(name: "content-length").flatMap({ UInt64($0) }), length > 0 else {
            return closingError(context, k, .lengthRequired, "invalid_request", "Content-Length missing")
        }
        guard let secret = Self.bearer(k.headers) else {
            var h = HTTPHeaders()
            h.add(name: "www-authenticate", value: "Bearer")
            h.add(name: "connection", value: "close")
            failure(context, k, .unauthorized, "not_authenticated", Message("token_missing"), header: h)
            context.channel.close(promise: nil)
            return
        }
        let h = Upload(handler: self, context: context, header: k, expected: length)
        upload = h
        h.start(secret, job: n)
    }

    func closingError(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ status: HTTPResponseStatus, _ code: String, _ detail: String) {
        var h = HTTPHeaders()
        h.add(name: "connection", value: "close")
        failure(context, k, status, code, detail, header: h)
        context.channel.close(promise: nil)
    }
}
