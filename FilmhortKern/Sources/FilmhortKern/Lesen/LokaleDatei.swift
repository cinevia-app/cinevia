#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif

/// Lokale Datei, gelesen mit `pread` (threadsicher, kein gemeinsamer Dateizeiger).
public final class LokaleDatei: Bereichsleser, Vorlesbar, @unchecked Sendable {
    public let pfad: String
    public let groesse: UInt64
    private let fd: Int32

    public init(pfad: String) throws {
        let fd = open(pfad, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { throw LeseFehler.system("open \(pfad)", code: errno) }
        var st = stat()
        guard fstat(fd, &st) == 0 else {
            let e = errno; close(fd)
            throw LeseFehler.system("fstat \(pfad)", code: e)
        }
        self.pfad = pfad
        self.fd = fd
        self.groesse = UInt64(st.st_size)
    }

    deinit { close(fd) }

    public func lies(_ bereich: Range<UInt64>) async throws -> [UInt8] {
        try liesSynchron(bereich)
    }

    /// Blockierendes Lesen, fuer Aufrufer, die ohnehin auf einem eigenen Thread sitzen.
    public func liesSynchron(_ bereich: Range<UInt64>) throws -> [UInt8] {
        try pruefe(bereich)
        let anzahl = Int(bereich.count)
        if anzahl == 0 { return [] }
        var puffer = [UInt8](repeating: 0, count: anzahl)
        var gelesen = 0
        try puffer.withUnsafeMutableBytes { roh in
            while gelesen < anzahl {
                let n = pread(fd, roh.baseAddress! + gelesen, anzahl - gelesen,
                              off_t(bereich.lowerBound) + off_t(gelesen))
                if n < 0 {
                    if errno == EINTR { continue }
                    throw LeseFehler.system("pread \(pfad)", code: errno)
                }
                if n == 0 { break }
                gelesen += n
            }
        }
        if gelesen != anzahl { throw LeseFehler.kurzGelesen(erwartet: anzahl, erhalten: gelesen) }
        return puffer
    }

    public func vorlesen(_ bereich: Range<UInt64>) {
        let bis = min(bereich.upperBound, groesse)
        guard bereich.lowerBound < bis else { return }
        #if canImport(Darwin)
        var r = radvisory(ra_offset: off_t(bereich.lowerBound), ra_count: Int32(clamping: bis - bereich.lowerBound))
        _ = fcntl(fd, F_RDADVISE, &r)
        #else
        _ = posix_fadvise(fd, off_t(bereich.lowerBound), off_t(bis - bereich.lowerBound), Int32(POSIX_FADV_WILLNEED))
        #endif
    }
}
