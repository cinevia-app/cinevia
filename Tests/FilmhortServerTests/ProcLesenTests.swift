import Foundation
import Testing
@testable import filmhort_server

/// Dateien, deren `stat` die Groesse 0 meldet, obwohl Inhalt kommt (/proc, /sys): Foundation unter Linux las sie falsch
/// (`String(contentsOfFile:)` warf Code 259, `FileManager.contents(atPath:)` lieferte 9479 statt 5383 Bytes; Abschlussprobe
/// Server-Sitzung 83). `Posix.text` liest mit open/read bis EOF.
@Suite("Dateien ohne Groesse lesen (/proc)")
struct ProcLesenTests {
    /// Benannte Pipe: `st_size` 0 wie /proc, Inhalt kommt in Stuecken von einem Schreiber.
    @Test func dateiMitGroesseNull() throws {
        let ordner = NSTemporaryDirectory() + "proc-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: ordner, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: ordner) }
        let pfad = ordner + "/stat"
        #expect(mkfifo(pfad, 0o600) == 0)
        let inhalt = (0..<5383).map { UInt8(65 + $0 % 26) }
        let schreiber = Thread {
            let fd = open(pfad, O_WRONLY)
            for i in stride(from: 0, to: inhalt.count, by: 1000) {
                let n = min(1000, inhalt.count - i)
                _ = inhalt[i..<(i + n)].withUnsafeBytes { write(fd, $0.baseAddress, n) }
            }
            close(fd)
        }
        schreiber.start()
        var st = stat()
        #expect(stat(pfad, &st) == 0 && st.st_size == 0)
        #expect(Posix.text(pfad) == String(decoding: inhalt, as: UTF8.self))
    }

    /// Unter Linux die echten Dateien, die Last und Speicher messen.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: "/proc/stat"))) func echteProcDateien() throws {
        #expect(Posix.text("/proc/stat")?.hasPrefix("cpu ") == true)
        #expect(Laststand.cpuZaehler() != nil)
        #expect(Posix.text("/proc/self/status")?.contains("VmRSS:") == true)
        #expect(Posix.text("/proc/self/statm")?.split(separator: " ").count ?? 0 >= 2)
    }
}
