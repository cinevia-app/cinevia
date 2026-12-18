import Foundation

/// ffmpeg/ffprobe for the tests: first in PATH (so another version can be put in front, e.g.
/// ffmpeg 6.1 as on Ubuntu 24.04), then at the usual places.
func testTool(_ name: String) -> String? {
    let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
    let places = path.split(separator: ":").map(String.init) + ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"]
    return places.map { $0 + "/" + name }.first { FileManager.default.isExecutableFile(atPath: $0) }
}
