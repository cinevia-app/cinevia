#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// Sperre auf pthread-Mutex. `NSLock` gibt es in FoundationEssentials nicht, `Mutex` aus
/// Synchronization erst ab macOS 15 und iOS 18.
public final class Sperre: @unchecked Sendable {
    private let mutex: UnsafeMutablePointer<pthread_mutex_t>

    public init() {
        mutex = .allocate(capacity: 1)
        mutex.initialize(to: pthread_mutex_t())
        pthread_mutex_init(mutex, nil)
    }

    deinit {
        pthread_mutex_destroy(mutex)
        mutex.deinitialize(count: 1)
        mutex.deallocate()
    }

    public func withLock<T>(_ arbeit: () throws -> T) rethrows -> T {
        pthread_mutex_lock(mutex)
        defer { pthread_mutex_unlock(mutex) }
        return try arbeit()
    }
}

/// Kleinbuchstaben-Hex ohne `String(format:)`.
public func hex<S: Sequence>(_ bytes: S) -> String where S.Element == UInt8 {
    let ziffern = Array("0123456789abcdef")
    var s = ""
    for b in bytes {
        s.append(ziffern[Int(b >> 4)])
        s.append(ziffern[Int(b & 0x0f)])
    }
    return s
}
