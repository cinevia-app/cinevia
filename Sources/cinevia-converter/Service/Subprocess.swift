import CineviaProtocol
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// External program (ffmpeg, curl, our own `smooth` command): start it, read its output line by line
/// (separators `\n` and `\r`), wait for it to end. If the task is canceled, the child's process group is terminated
/// (SIGTERM, SIGKILL after 2 s).
///
/// Own start with `posix_spawn` instead of Foundation `Process` (Linux finding, server session 80: companion audio
/// from a disc image with two clips hung every time, the decoder stayed behind as a zombie, the encoder waited forever
/// for the end of its FIFO). What `Process` does not guarantee on Linux, the start here does itself:
/// - No child inherits foreign descriptors: on macOS `POSIX_SPAWN_CLOEXEC_DEFAULT`; on Linux every open descriptor
///   from 3 up gets `FD_CLOEXEC` before each start (list from `/proc/self/fd`), and all starts run one after another
///   under a lock. Otherwise curl, for example, held the decoder's stderr pipe open, or one encoder held another's
///   FIFO open, and the end never arrived.
/// - A dedicated thread detects the child's end with `waitpid` (no zombie, no dispatch source). After that the
///   stdout/stderr readers wait at most 2 s more for EOF, in case a grandchild inherited the pipe.
/// - Empty signal mask, and SIGTERM, SIGINT, SIGPIPE ... set to default (dispatch and concurrency threads block
///   signals, the service ignores SIGINT/SIGTERM; the child used to inherit both, so SIGTERM never arrived).
/// - Own process group: canceling also hits grandchildren (`nice`/`ionice` replace themselves via exec, ffmpeg itself
///   starts none).
final class Subprocess: @unchecked Sendable {
    enum Input { case none, data(Data), pipeEnd(PipePair) }
    enum Output { case capture, pipeEnd(PipePair), discard }

    /// Pipe between two children (curl -> ffmpeg). Created under the start lock and immediately with `FD_CLOEXEC`: no
    /// child starting at the same time can inherit it. With Foundation `Pipe()` (no CLOEXEC, outside the lock) an encoder
    /// on the Pi held both ends of the decoder's stdin pipe, the decoder never saw EOF and the companion audio stalled
    /// (job 541, server session 83). The start closes the side a child gets in the parent process.
    final class PipePair: @unchecked Sendable {
        private let lock = NSLock()
        private var readLoop: Int32, writeFile: Int32

        init() throws {
            Subprocess.startLock.lock()
            defer { Subprocess.startLock.unlock() }
            let fds = try Subprocess.pipePair()
            readLoop = fds[0]; writeFile = fds[1]
        }

        var readSide: Int32 { lock.withLock { readLoop } }
        var writeSide: Int32 { lock.withLock { writeFile } }
        func closeRead() { lock.withLock { if readLoop >= 0 { close(readLoop); readLoop = -1 } } }
        func closeWrite() { lock.withLock { if writeFile >= 0 { close(writeFile); writeFile = -1 } } }
        deinit { if readLoop >= 0 { close(readLoop) }; if writeFile >= 0 { close(writeFile) } }
    }

    struct Outcome: Sendable {
        var status: Int32
        var stdout: Data
        var stderr: Data
        var canceled: Bool
        var errorText: String { String(decoding: stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }

        /// Writer into a pipe (curl) whose reader has already finished: curl reports "(23) Failure writing output"
        /// (EPIPE) or ends on SIGPIPE. That is not an error if the reader itself ended cleanly: ffmpeg stops reading
        /// as soon as all outputs are complete (`atrim` up to the end of a check point; Pi, server session 82:
        /// job 540 failed this way in the self-check after 20 min of computing). A pipe has no other write error
        /// (no full disk); download errors (connection, HTTP) have other codes.
        var readerDone: Bool { status == 23 || status == SIGPIPE }
    }

    let program: String
    let arguments: [String]
    private let lock = NSLock()
    private var canceled = false
    /// > 0 while the child is running and not yet reaped (afterwards the number could have been reassigned).
    private var pid: pid_t = 0

    /// How long the readers keep waiting for EOF after the child has ended.
    static let tail: Double = 2

    init(_ program: String, _ arguments: [String]) {
        self.program = program
        self.arguments = arguments
    }

    /// `line`: called per line on stdout (with `.capture`) or stderr, with identifier 1 or 2.
    func run(input: Input = .none, output: Output = .capture,
              line: (@Sendable (Int, String) -> Void)? = nil) async throws -> Outcome {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (k: CheckedContinuation<Outcome, Error>) in
                Threads.start("subprocess") { k.resume(with: Result { try self.blocking(input, output, line) }) }
            }
        } onCancel: {
            self.cancel()
        }
    }

    /// Without a task: start and wait (short queries like `ffmpeg -encoders`).
    /// `line` as in `run`: every line, even if `stdout` in the outcome is capped at 1 MiB.
    func waitFor(input: Input = .none, output: Output = .capture, line: (@Sendable (Int, String) -> Void)? = nil) throws -> Outcome {
        try blocking(input, output, line)
    }

    func cancel() {
        lock.lock()
        canceled = true
        let p = pid
        if p > 0 { kill(-p, SIGTERM) }
        lock.unlock()
        guard p > 0 else { return }
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [self] in
            lock.withLock { if pid == p { kill(-p, SIGKILL) } }
        }
    }

    // MARK: Start and end

    /// All starts one after another: between creating a pipe and closing its child side in the parent process
    /// no other child may be spawned.
    fileprivate static let startLock = NSLock()

    private static let sigpipeFrom: Void = { signal(SIGPIPE, SIG_IGN); return () }()

    private func blocking(_ input: Input, _ output: Output, _ line: (@Sendable (Int, String) -> Void)?) throws -> Outcome {
        _ = Self.sigpipeFrom
        var one: [Int32] = [-1, -1], off: [Int32] = [-1, -1], failure: [Int32] = [-1, -1]
        var kind: pid_t = 0
        var startError: Int32 = 0
        var beforeCanceled = false

        Self.startLock.lock()
        do {
            defer {
                // Close the sides the child received in the parent process (even if the start fails, so that the
                // peer on a handed-over pipe sees EOF or EPIPE).
                if one[0] >= 0 { close(one[0]) }
                if off[1] >= 0 { close(off[1]) }
                if failure[1] >= 0 { close(failure[1]) }
                if case let .pipeEnd(p) = input { p.closeRead() }
                if case let .pipeEnd(p) = output { p.closeWrite() }
                Self.startLock.unlock()
            }
            if case .data = input { one = try Self.pipePair() }
            if case .capture = output { off = try Self.pipePair() }
            failure = try Self.pipePair()
            Self.foreignDescriptorsCloseOnStart()

            #if canImport(Darwin)
            var fa: posix_spawn_file_actions_t?
            var at: posix_spawnattr_t?
            #else
            var fa = posix_spawn_file_actions_t()
            var at = posix_spawnattr_t()
            #endif
            posix_spawn_file_actions_init(&fa)
            posix_spawnattr_init(&at)
            defer { posix_spawn_file_actions_destroy(&fa); posix_spawnattr_destroy(&at) }

            switch input {
            case .none: posix_spawn_file_actions_addopen(&fa, 0, "/dev/null", O_RDONLY, 0)
            case .data: posix_spawn_file_actions_adddup2(&fa, one[0], 0)
            case let .pipeEnd(p):
                // already closed (second start with the same pipe): do not start a child without input
                guard p.readSide >= 0 else { throw ServiceError.program("pipe already in use") }
                posix_spawn_file_actions_adddup2(&fa, p.readSide, 0)
            }
            switch output {
            case .capture: posix_spawn_file_actions_adddup2(&fa, off[1], 1)
            case let .pipeEnd(p):
                guard p.writeSide >= 0 else { throw ServiceError.program("pipe already in use") }
                posix_spawn_file_actions_adddup2(&fa, p.writeSide, 1)
            case .discard: posix_spawn_file_actions_addopen(&fa, 1, "/dev/null", O_WRONLY, 0)
            }
            posix_spawn_file_actions_adddup2(&fa, failure[1], 2)
            #if !canImport(Darwin)
            // Third safeguard (glibc): close everything from 3 up in the child, atomically. Covers descriptors that
            // another thread opens without CLOEXEC between the list above and posix_spawn (GitHub CI: a reader inherited fd 62).
            if let fromPoint = Self.closeFrom { _ = fromPoint(&fa, 3) }
            #endif

            var flags = Int32(POSIX_SPAWN_SETPGROUP) | Int32(POSIX_SPAWN_SETSIGMASK) | Int32(POSIX_SPAWN_SETSIGDEF)
            #if canImport(Darwin)
            flags |= Int32(POSIX_SPAWN_CLOEXEC_DEFAULT)
            #endif
            posix_spawnattr_setflags(&at, Int16(flags))
            posix_spawnattr_setpgroup(&at, 0)
            var empty = sigset_t()
            sigemptyset(&empty)
            posix_spawnattr_setsigmask(&at, &empty)
            var standard = sigset_t()
            sigemptyset(&standard)
            for s in [SIGTERM, SIGINT, SIGHUP, SIGQUIT, SIGPIPE, SIGCHLD, SIGUSR1, SIGUSR2, SIGALRM, SIGXFSZ] { sigaddset(&standard, s) }
            posix_spawnattr_setsigdefault(&at, &standard)

            let argv = ([program] + arguments).map { strdup($0) } + [nil]
            let environment = ProcessInfo.processInfo.environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
            defer { for z in argv + environment { free(z) } }

            lock.lock()
            if canceled {
                beforeCanceled = true
            } else {
                startError = posix_spawn(&kind, program, &fa, &at, argv, environment)
                if startError == 0 { pid = kind }
            }
            lock.unlock()
        }
        if beforeCanceled || startError != 0 {
            if one[1] >= 0 { close(one[1]) }
            if off[0] >= 0 { close(off[0]) }
            if failure[0] >= 0 { close(failure[0]) }
        }
        if beforeCanceled { return Outcome(status: -1, stdout: Data(), stderr: Data(), canceled: true) }
        guard startError == 0 else {
            throw ServiceError.program("\(program) failed to start: \(String(cString: strerror(startError)))")
        }

        // Child is running: write input, read outputs, wait for the end
        let end = End()
        let group = DispatchGroup()
        let stdout = Buffer(), stderr = Buffer()
        func readInto(_ fd: Int32, _ buffer: Buffer, _ identifier: Int) {
            group.enter()
            Threads.start("subprocess-\(identifier)") {
                Self.readLoop(fd, end: end) { buffer.append($0, identifier: identifier, line: line) }
                close(fd)
                buffer.end(identifier: identifier, line: line)
                group.leave()
            }
        }
        if off[0] >= 0 { readInto(off[0], stdout, 1) }
        readInto(failure[0], stderr, 2)
        if case let .data(d) = input {
            let fd = one[1]
            Threads.start("subprocess-0") {
                d.withUnsafeBytes { b in
                    var pos = 0
                    while pos < b.count {
                        let n = write(fd, b.baseAddress! + pos, b.count - pos)
                        if n > 0 { pos += n } else if n < 0, errno == EINTR { continue } else { break }
                    }
                }
                close(fd)
            }
        }

        let status = collect(kind)
        end.set()
        group.wait()
        let fromPoint = lock.withLock { canceled }
        return Outcome(status: status, stdout: stdout.everything, stderr: stderr.everything, canceled: fromPoint)
    }

    /// Waits for the child to end and reaps it. Status like Foundation `terminationStatus`: exit code or
    /// signal number.
    private func collect(_ kind: pid_t) -> Int32 {
        var st: Int32 = 0
        while true {
            let r = waitpid(kind, &st, 0)
            if r == kind { break }
            if r < 0, errno == EINTR { continue }
            st = 0x7f00 // gone: treat as error 127
            break
        }
        lock.withLock { pid = 0 }
        let signal = st & 0x7f
        return signal == 0 ? (st >> 8) & 0xff : signal
    }

    /// Pipe with `FD_CLOEXEC` on both sides (call only under `startLock`).
    fileprivate static func pipePair() throws -> [Int32] {
        var fds: [Int32] = [-1, -1]
        guard pipe(&fds) == 0 else { throw ServiceError.program("pipe: \(String(cString: strerror(errno)))") }
        for fd in fds { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
        return fds
    }

    /// Linux, second safeguard: every open descriptor from 3 up gets `FD_CLOEXEC` (files, sockets, whatever Foundation
    /// opens). The sides a child is meant to get go to 0 through 2 via dup2 and stay open there. List from
    /// `/proc/self/fd` with opendir/readdir (not Foundation: it reads /proc incorrectly on Linux, server session 83);
    /// if that fails, all numbers up to the limit. On macOS `POSIX_SPAWN_CLOEXEC_DEFAULT` takes care of this.
    #if !canImport(Darwin)
    typealias CloseFromFunction = @convention(c) (UnsafeMutablePointer<posix_spawn_file_actions_t>?, Int32) -> Int32
    /// `posix_spawn_file_actions_addclosefrom_np` (glibc 2.34 and later), looked up at runtime: musl (static release
    /// binaries) does not have it, so there it stays with `foreignDescriptorsCloseOnStart`.
    static let closeFrom: CloseFromFunction? = {
        guard let f = dlsym(nil, "posix_spawn_file_actions_addclosefrom_np") else { return nil }
        return unsafeBitCast(f, to: CloseFromFunction.self)
    }()
    #endif

    static func foreignDescriptorsCloseOnStart() {
        #if os(Linux)
        func mark(_ fd: Int32) {
            let f = fcntl(fd, F_GETFD)
            if f >= 0, f & FD_CLOEXEC == 0 { _ = fcntl(fd, F_SETFD, f | FD_CLOEXEC) }
        }
        if let d = opendir("/proc/self/fd") {
            let own = dirfd(d)
            while let e = readdir(d) {
                let name = withUnsafeBytes(of: e.pointee.d_name) { b in String(decoding: b.prefix { $0 != 0 }, as: UTF8.self) }
                if let fd = Int32(name), fd > 2, fd != own { mark(fd) }
            }
            closedir(d)
        } else {
            let limit = min(Int32(clamping: sysconf(Int32(_SC_OPEN_MAX))), 65_536)
            for fd in 3..<max(3, limit) { mark(fd) }
        }
        #endif
    }

    /// Read until EOF; once the child has ended, for at most `tail` more seconds (a grandchild may have inherited
    /// the pipe and keep it open).
    private static func readLoop(_ fd: Int32, end: End, _ data: (Data) -> Void) {
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let r = poll(&p, 1, 200)
            if r < 0, errno == EINTR { continue }
            if r == 0 {
                if let t = end.time, Date().timeIntervalSince(t) > tail { return }
                continue
            }
            let n = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress!, $0.count) }
            if n > 0 { data(Data(buffer[0..<n])); continue }
            if n < 0, errno == EINTR || errno == EAGAIN { continue }
            return
        }
    }

    /// Point in time at which the child was reaped.
    private final class End: @unchecked Sendable {
        private let lock = NSLock()
        private var t: Date?
        func set() { lock.withLock { t = Date() } }
        var time: Date? { lock.withLock { t } }
    }

    /// Full output (capped at 1 MiB so that chatty output does not fill memory)
    /// and the remainder of the last line.
    private final class Buffer: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        private var rest = Data()
        static let atMost = 1 << 20

        func append(_ d: Data, identifier: Int, line: (@Sendable (Int, String) -> Void)?) {
            lock.lock()
            if data.count < Self.atMost { data.append(d.prefix(Self.atMost - data.count)) }
            var lines: [String] = []
            if line != nil {
                rest.append(d)
                while let i = rest.firstIndex(where: { $0 == 10 || $0 == 13 }) {
                    let z = rest[rest.startIndex..<i]
                    if !z.isEmpty { lines.append(String(decoding: z, as: UTF8.self)) }
                    rest = Data(rest[rest.index(after: i)...])
                }
                if rest.count > 64 * 1024 { rest.removeAll() }
            }
            lock.unlock()
            for z in lines { line?(identifier, z) }
        }

        func end(identifier: Int, line: (@Sendable (Int, String) -> Void)?) {
            lock.lock()
            let z = rest.isEmpty ? nil : String(decoding: rest, as: UTF8.self)
            rest.removeAll()
            lock.unlock()
            if let z { line?(identifier, z) }
        }

        var everything: Data { lock.lock(); defer { lock.unlock() }; return data }
    }

    /// Look up a program in PATH.
    static func search(_ name: String) -> String? {
        if name.contains("/") { return FileManager.default.isExecutableFile(atPath: name) ? name : nil }
        let path = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"
        let places = path.split(separator: ":").map(String.init) + ["/opt/homebrew/bin", "/usr/local/bin"]
        return places.map { $0 + "/" + name }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }
}

enum ServiceError: Error, CustomStringConvertible, Equatable {
    case program(String)
    case connection(String)
    case server(status: Int, String)
    case job(String)
    /// The server revoked the job (409/404 when reporting): report nothing more.
    case revoked(String)
    /// Self-check of the result found a problem (`result_inconsistent`): the result stays behind as `.part`.
    case check(Message)
    /// The original is gone on the server (`404` on download, server session 41: deleted or no longer there after
    /// the scan): the job ends as `error` with `file_missing`, the leftovers in the work folder are removed.
    case sourceMissing(Message)

    /// Error of a download with `curl -f`: 404 means the original is gone; otherwise connection. A `503
    /// file_moving` (file moved, scan pending) counts as a temporary error, `ServerConnection.retried` repeats it.
    static func onLoad(_ was: String, file: String, _ e: Subprocess.Outcome) -> ServiceError {
        if e.status == 22, e.errorText.contains("error: 404") {
            return .sourceMissing(Message("file_missing", ["file_id": .text(file)]))
        }
        return .connection("\(was): \(e.errorText)")
    }

    var description: String {
        switch self {
        case let .check(m), let .sourceMissing(m): m.text
        case let .program(m), let .connection(m), let .job(m), let .revoked(m): m
        case let .server(status, m): "Server \(status): \(m)"
        }
    }
}
