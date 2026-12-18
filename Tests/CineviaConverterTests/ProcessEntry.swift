import Foundation

/// Waiting for helper processes (curl, ffmpeg, ffprobe, hdiutil) without blocking a thread.
///
/// `waitUntilExit()` holds on to a thread of the cooperative pool. If enough tests run in parallel
/// (the pool has as many threads as cores), the server in the same process finds no thread left
/// for its responses, and curl, which the tests wait for, never returns: the whole run hangs
/// (server session 4, block 2, on the first full run with the new HLS and stream tests).
extension Process {
    /// Start and wait for the end.
    func runLet() async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, any Error>) in
            terminationHandler = { _ in c.resume() }
            do { try run() } catch {
                terminationHandler = nil
                c.resume(throwing: error)
            }
        }
    }

    /// A process that is already running: poll instead of blocking.
    func finished() async {
        while isRunning { try? await Task.sleep(for: .milliseconds(10)) }
    }
}
