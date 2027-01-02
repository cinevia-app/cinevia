import Foundation

/// Generated media for the tests (`check/test-media.sh`), like `TestMedia` in the server tests: without them the tests that
/// need them are skipped; in the CI scripts/check-skipped-tests.py turns that into an error.
enum TestMedia {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../check/test-media").standardized.path
    /// Loose Matroska, transport and program streams (check/tools/loose.py), or another folder with the same file names.
    static let loose = ProcessInfo.processInfo.environment["CINEVIA_TEST_DATA"].flatMap { $0.isEmpty ? nil : $0 } ?? folder + "/loose"

    /// ffmpeg/ffprobe: first in PATH, then at the usual places.
    static func tool(_ name: String) -> String? {
        let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
        let places = path.split(separator: ":").map(String.init) + ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"]
        return places.map { $0 + "/" + name }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }
}
