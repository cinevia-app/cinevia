import Foundation
import Testing
@testable import cinevia_server

/// Files whose `stat` reports size 0 although content follows (/proc, /sys): Foundation on Linux read them wrongly
/// (`String(contentsOfFile:)` threw code 259, `FileManager.contents(atPath:)` returned 9479 instead of 5383 bytes; final probe
/// of server session 83). `Posix.text` reads with open/read until EOF.
@Suite("Reading files without a size (/proc)")
struct ProcReadTests {
    /// Named pipe: `st_size` 0 like /proc, content arrives in pieces from a writer.
    @Test func fileWithSizeZero() throws {
        let folder = NSTemporaryDirectory() + "proc-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let path = folder + "/stat"
        #expect(mkfifo(path, 0o600) == 0)
        let content = (0..<5383).map { UInt8(65 + $0 % 26) }
        let writer = Thread {
            let fd = open(path, O_WRONLY)
            for i in stride(from: 0, to: content.count, by: 1000) {
                let n = min(1000, content.count - i)
                _ = content[i..<(i + n)].withUnsafeBytes { write(fd, $0.baseAddress, n) }
            }
            close(fd)
        }
        writer.start()
        var st = stat()
        #expect(stat(path, &st) == 0 && st.st_size == 0)
        #expect(Posix.text(path) == String(decoding: content, as: UTF8.self))
    }

    /// On Linux the real files that measure load and memory.

    @Test(.enabled(if: FileManager.default.fileExists(atPath: "/proc/stat"))) func realProcFiles() throws {
        #expect(Posix.text("/proc/stat")?.hasPrefix("cpu ") == true)
        #expect(LoadStatus.cpuCounter() != nil)
        #expect(Posix.text("/proc/self/status")?.contains("VmRSS:") == true)
        #expect(Posix.text("/proc/self/statm")?.split(separator: " ").count ?? 0 >= 2)
    }
}
