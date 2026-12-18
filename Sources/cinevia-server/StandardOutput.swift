// Deliberately without `import Foundation`: on Linux Foundation pulls in Glibc without @preconcurrency, and then
// every access to `stdout` (a mutable global there) is an error in Swift 6 mode. In a file that imports
// Glibc only with @preconcurrency it works (as in Journal.swift; Linux finding, server session 78).
#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
@preconcurrency import Glibc
#endif

enum StandardOutput {
    /// Buffers stdout line by line, also into a file or to journald (otherwise the fingerprint gets stuck in the buffer).
    static func lineByLine() {
        setvbuf(stdout, nil, _IOLBF, 0)
    }
}
