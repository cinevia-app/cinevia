import ArgumentParser
import Foundation

/// `cinevia-converter serve`: as a service, fetch jobs from the server and process them.
struct Serve: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "serve",
        abstract: "Claim jobs from the server and run them (smooth on macOS, convert_audio with ffmpeg).",
        discussion: """
            The token needs the permissions read, play and convert. With --source-mount the \
            converter reads the original through the mount and writes the result next to it (<name>.eac3.mkv, \
            <name>.60p.mp4); otherwise it downloads the original from the server and uploads the result.
            """
    )

    @Option(help: "Server address, e.g. https://pi.local:48443") var server: String
    @Option(help: "Token (mh1_...).") var token: String?
    @Option(help: "File containing the token (instead of --token; keeps it out of the process list).") var tokenFile: String?
    @Option(help: "SHA-256 of the server key (key_fingerprint from GET /api/v2/server); without it: certificate checked by the system.")
    var key: String?
    @Option(help: "Where the source is mounted: <path> for all sources or qu-...=<path>; may be repeated.")
    var sourceMount: [String] = []
    @Option(help: "Folder for downloaded originals and for results before uploading.") var workFolder: String?
    @Option(help: "ffmpeg (path or name in PATH).") var ffmpeg: String?
    @Option(help: "curl (path or name in PATH).") var curl: String = "curl"
    @Option(help: "Deadline in seconds that the server waits after each report.") var deadline: Int = 600
    @Option(help: "Claim nothing while free space (GB) in the work folder or on a mount is below this (space_low).")
    var spaceAtLeast: Double = 20
    @Option(help: "Log to this file (with timestamps) instead of stdout; rotated to <file>.1 at --log-size MB.")
    var log: String?
    @Option(help: "Log size in MB at which it is rotated (one old file is kept).") var logSize: Int = 10
    @Option(help: "Segments of a convert_video job computed at the same time (default: cores/2, on a Pi 5: 2).")
    var parallel: Int = Tools.parallelStandard
    @Option(help: "Finished companion audio file (.mka.part) that a companion audio job with a matching plan adopts and only checks again (may be repeated; files in the work folder are found anyway).")
    var audioFile: [String] = []
    @Flag(help: "Only one job (or one empty claim attempt), then exit.") var once = false

    func run() async throws {
        let secret: String
        if let token { secret = token } else if let tokenFile {
            secret = try String(contentsOfFile: tokenFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        } else { throw ValidationError("--token or --token-file is missing") }
        guard secret.allSatisfy({ $0.isLetter || $0.isNumber || "_-.~+/=".contains($0) }) else {
            throw ValidationError("Token contains unexpected characters")
        }
        guard let curl = Subprocess.search(curl) else { throw ValidationError("curl not found") }
        guard (60...86_400).contains(deadline) else { throw ValidationError("--deadline 60 to 86400") }
        guard (0...100_000).contains(spaceAtLeast) else { throw ValidationError("--space-at-least 0 to 100000 (GB)") }
        guard (1...16).contains(parallel) else { throw ValidationError("--parallel 1 to 16") }
        guard (1...10_000).contains(logSize) else { throw ValidationError("--log-size 1 to 10000 (MB)") }
        let writer = try LogWriter(file: log, atMost: Int64(logSize) * 1_000_000,
                                         timestamp: log != nil || ProcessInfo.processInfo.environment["JOURNAL_STREAM"] == nil)
        let folder = workFolder ?? FileManager.default.temporaryDirectory.appendingPathComponent("converter").path
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let mounts = try Mounts(sourceMount)
        for p in [mounts.all].compactMap({ $0 }) + mounts.per.values where !FileManager.default.fileExists(atPath: p) {
            throw ValidationError("Mount \(p) does not exist")
        }
        var service = Service(server: ServerConnection(base: server, token: secret, key: key, curl: curl, workFolder: folder),
                            runner: Tools.determine(ffmpeg: ffmpeg, parallel: parallel), mounts: mounts, deadline: deadline,
                            spaceAtLeast: Int64(spaceAtLeast * 1e9),
                            proto: { m in writer.writeFile(m) })
        // ffmpeg missing: keep running and check whether it has been installed in the meantime (not with --once)
        service.audioFiles = audioFile.map { URL(fileURLWithPath: $0).standardizedFileURL.path }
        if !once { service.newDetermine = { [ffmpeg, parallel] in Tools.determine(ffmpeg: ffmpeg, parallel: parallel) } }
        let running = service
        // SIGINT/SIGTERM: cancel the running work (terminate processes, delete .part), then exit.
        let work = Task { try await running.run(once: once) }
        var sources: [DispatchSourceSignal] = []
        for s in [SIGINT, SIGTERM] {
            signal(s, SIG_IGN)
            let q = DispatchSource.makeSignalSource(signal: s, queue: .main)
            q.setEventHandler { work.cancel() }
            q.resume()
            sources.append(q)
        }
        defer { sources.forEach { $0.cancel() } }
        try await work.value
    }
}

/// Lines of the service: to stdout (under systemd without its own timestamp, journald adds it) or to
/// a file that is rotated to `<file>.1` at `atMost` bytes (server session 20: on the Pi the
/// converter ran with `> /tmp/cinevia-converter.log`, without time and without a limit).
final class LogWriter: @unchecked Sendable {
    private let lock = NSLock()
    private let file: String?
    private let atMost: Int64
    private let timestamp: Bool
    private var grip: FileHandle?
    private var size: Int64 = 0

    init(file: String?, atMost: Int64, timestamp: Bool) throws {
        self.file = file; self.atMost = atMost; self.timestamp = timestamp
        if let file { try openFile(file) }
    }

    private func openFile(_ d: String) throws {
        if !FileManager.default.fileExists(atPath: d) { FileManager.default.createFile(atPath: d, contents: nil) }
        guard let g = FileHandle(forWritingAtPath: d) else { throw ServiceError.program("Log \(d) not writable") }
        size = Int64(g.seekToEndOfFile())
        grip = g
    }

    static func time(_ d: Date = Date()) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: d)
    }

    func writeFile(_ line: String) {
        let text = (timestamp ? Self.time() + " " : "") + line + "\n"
        lock.lock(); defer { lock.unlock() }
        guard let file, let g = grip else { print(text, terminator: ""); fflush(nil); return }   // nil: all streams, without `stdout` (Glibc, Swift 6)
        let b = Data(text.utf8)
        if size + Int64(b.count) > atMost, size > 0 {
            try? g.close()
            try? FileManager.default.removeItem(atPath: file + ".1")
            try? FileManager.default.moveItem(atPath: file, toPath: file + ".1")
            grip = nil
            try? openFile(file)
        }
        grip?.write(b)
        size += Int64(b.count)
    }
}
