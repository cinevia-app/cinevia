import Foundation

/// Waiting for helper processes (curl, ffmpeg, ffprobe, hdiutil) without blocking a thread.
///
/// `waitUntilExit()` holds on to a thread of the cooperative pool. If enough tests run in parallel
/// (the pool has as many threads as cores), the server in the same process finds no thread left
/// for its responses, and curl, which the tests are waiting for, never returns: the whole run hangs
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

    /// Terminate, reliably also on Linux: there SIGTERM does not reach curl (in the test process the children
    /// inherit a signal mask in which it is blocked), so curl kept running until `--max-time` (GitHub CI, release 1).
    /// First TERM, after one second KILL.
    func stop() async {
        guard isRunning else { return }
        terminate()
        let end = Date().addingTimeInterval(1)
        while isRunning, Date() < end { try? await Task.sleep(for: .milliseconds(10)) }
        if isRunning { kill(processIdentifier, SIGKILL) }
        await finished()
    }

    /// An already started process: poll instead of blocking.
    func finished() async {
        while isRunning { try? await Task.sleep(for: .milliseconds(10)) }
    }
}
