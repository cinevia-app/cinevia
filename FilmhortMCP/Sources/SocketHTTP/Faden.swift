#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// Eigener Thread fuer blockierende Socket-Arbeit (`Thread` gibt es in FoundationEssentials nicht).
func starteFaden(_ arbeit: @escaping @Sendable () -> Void) {
    final class Kasten { let arbeit: @Sendable () -> Void; init(_ a: @escaping @Sendable () -> Void) { arbeit = a } }
    let zeiger = Unmanaged.passRetained(Kasten(arbeit)).toOpaque()
    #if canImport(Darwin)
    var faden: pthread_t?
    let ergebnis = pthread_create(&faden, nil, { p in
        Unmanaged<Kasten>.fromOpaque(p).takeRetainedValue().arbeit()
        return nil
    }, zeiger)
    if ergebnis == 0, let faden { pthread_detach(faden) }
    #else
    var faden = pthread_t(bitPattern: 0)
    let ergebnis = pthread_create(&faden, nil, { p in
        Unmanaged<Kasten>.fromOpaque(p!).takeRetainedValue().arbeit()
        return nil
    }, zeiger)
    if ergebnis == 0 { pthread_detach(faden) }
    #endif
    if ergebnis != 0 { Unmanaged<Kasten>.fromOpaque(zeiger).release() }
}

extension StringProtocol {
    /// Ohne Leerzeichen und Tabulatoren an den Enden (statt `trimmingCharacters(in: .whitespaces)`).
    var getrimmt: String {
        let leer: (Character) -> Bool = { $0 == " " || $0 == "\t" }
        guard let a = firstIndex(where: { !leer($0) }), let e = lastIndex(where: { !leer($0) }) else { return "" }
        return String(self[a...e])
    }
}
