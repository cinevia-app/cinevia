import Foundation

/// ffmpeg/ffprobe fuer die Tests: zuerst im PATH (so laesst sich eine andere Fassung vorschalten, etwa
/// ffmpeg 6.1 wie unter Ubuntu 24.04), dann an den ueblichen Orten.
func testWerkzeug(_ name: String) -> String? {
    let pfad = ProcessInfo.processInfo.environment["PATH"] ?? ""
    let orte = pfad.split(separator: ":").map(String.init) + ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"]
    return orte.map { $0 + "/" + name }.first { FileManager.default.isExecutableFile(atPath: $0) }
}
