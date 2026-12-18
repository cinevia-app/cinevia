// Deliberately without Foundation: on Linux, Foundation(Essentials) pulls in Glibc without @preconcurrency, and then
// `stderr` (a mutable global there) is an error in Swift 6 mode (Linux finding, server session 79).
#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
@preconcurrency import Glibc
#endif

/// One line to stderr.
func errorOutput(_ line: String) {
    fputs(line, stderr)
}
