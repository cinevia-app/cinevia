#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// Dedicated thread for blocking socket work (`Thread` does not exist in FoundationEssentials).
func startThread(_ work: @escaping @Sendable () -> Void) {
    final class Box { let work: @Sendable () -> Void; init(_ a: @escaping @Sendable () -> Void) { work = a } }
    let pointer = Unmanaged.passRetained(Box(work)).toOpaque()
    #if canImport(Darwin)
    var thread: pthread_t?
    let result = pthread_create(&thread, nil, { p in
        Unmanaged<Box>.fromOpaque(p).takeRetainedValue().work()
        return nil
    }, pointer)
    if result == 0, let thread { pthread_detach(thread) }
    #else
    var thread = pthread_t(bitPattern: 0)
    let result = pthread_create(&thread, nil, { p in
        Unmanaged<Box>.fromOpaque(p!).takeRetainedValue().work()
        return nil
    }, pointer)
    if result == 0 { pthread_detach(thread) }
    #endif
    if result != 0 { Unmanaged<Box>.fromOpaque(pointer).release() }
}

extension StringProtocol {
    /// Without spaces and tabs at the ends (instead of `trimmingCharacters(in: .whitespaces)`).
    var trimmed: String {
        let empty: (Character) -> Bool = { $0 == " " || $0 == "\t" }
        guard let a = firstIndex(where: { !empty($0) }), let e = lastIndex(where: { !empty($0) }) else { return "" }
        return String(self[a...e])
    }
}
