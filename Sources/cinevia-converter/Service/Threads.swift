import Foundation

/// Blocking work (reading pipes, writing into a FIFO, waiting for a process) on a dedicated thread.
/// Not on `DispatchQueue.global()`: on Linux its pool is limited to the number of cores and does not grow
/// when threads block. With encoder, curl and ffmpeg side by side (companion audio from a disc image) all
/// threads were then occupied, the stderr readers never got a turn, ffmpeg hung on a full pipe buffer and
/// the finished encoder was never reaped (Linux finding, server session 78).
enum Threads {
    static func start(_ name: String, _ work: @escaping @Sendable () -> Void) {
        let t = Thread(block: work)
        t.name = name
        t.start()
    }
}
