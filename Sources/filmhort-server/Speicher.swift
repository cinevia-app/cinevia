#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif
import CSQLite
import Foundation

/// Stand eines Zwischenspeichers im Arbeitsspeicher fuer `GET /metrics` (`filmhort_speicher_*`,
/// Server-Sitzung 29, docs/server.md "Speicher").
struct Speicherstand: Sendable, Equatable {
    var name: String
    var eintraege: Int
    /// Geschaetzt: Nutzdaten plus Verwaltung je Eintrag; nil, wo der Server es nicht zaehlt (Dateisysteme).
    var bytes: Int?
    var grenzeEintraege: Int?
    var grenzeBytes: Int?
    /// Sekunden seit dem letzten Lesen; nil, wenn leer.
    var leerlauf: Double?
}

/// Ein Zwischenspeicher, den der Server nach Leerlauf leert. Was er haelt, kann er jederzeit neu lesen;
/// leeren kostet also nur die Zeit des naechsten Abrufs.
protocol Zwischenablage: Sendable {
    func speicherstaende(jetzt: Double) async -> [Speicherstand]
    /// Leert, was seit mindestens `sekunden` nicht gelesen wurde; gibt die geschaetzten Bytes zurueck.
    func leeren(nachLeerlauf sekunden: Double, jetzt: Double) async -> Int
}

enum Speicher {
    /// Nach so vielen Sekunden ohne Abruf gibt der Server einen Zwischenspeicher frei (Auftrag 23: 5 min).
    static let leerlaufSekunden: Double = 300
    /// So oft sieht er nach.
    static let pruefTakt: Int64 = 60

    /// Verwaltung je Eintrag einer Liste (Kopf eines Arrays, Schluessel), grob.
    static let jeEintrag = 64

    /// Was der Prozess vom Betriebssystem haelt, ueber RSS hinaus (Linux: `/proc/self/smaps_rollup`).
    struct Prozess: Sendable, Equatable {
        /// Anonyme Seiten (Heap, Stapel), ohne Programmdatei.
        var anonym: UInt64?
        /// Mit `MADV_FREE` freigegeben, zaehlt noch zu RSS, der Kernel holt es bei Bedarf zurueck.
        var lazyFree: UInt64?
        /// macOS: lebende Bytes im Allokator (RSS zeigt dort vor allem dessen Cache).
        var heap: UInt64?
        /// Linux: hoechste RSS seit dem Start (`VmHWM`).
        var rssSpitze: UInt64?
        /// SQLite: Seitencache und Anweisungen aller Verbindungen.
        var sqlite: UInt64?
    }

    static func prozess() -> Prozess {
        var p = Prozess()
        #if canImport(Darwin)
        var s = malloc_statistics_t()
        malloc_zone_statistics(nil, &s)
        p.heap = UInt64(s.size_in_use)
        #else
        let r = smaps(Posix.text("/proc/self/smaps_rollup"))
        p.anonym = r.anonym
        p.lazyFree = r.lazyFree
        p.rssSpitze = vmHWM(Posix.text("/proc/self/status"))
        #endif
        let m = sqlite3_memory_used()
        p.sqlite = m > 0 ? UInt64(m) : nil
        return p
    }

    /// `VmHWM:` (kB) aus `/proc/self/status`: hoechste RSS seit dem Start.
    static func vmHWM(_ text: String?) -> UInt64? {
        for zeile in (text ?? "").split(separator: "\n") where zeile.hasPrefix("VmHWM:") {
            let f = zeile.split(whereSeparator: { $0 == " " || $0 == "\t" })
            if f.count >= 2, let kb = UInt64(f[1]) { return kb * 1024 }
        }
        return nil
    }

    /// `Anonymous:` und `LazyFree:` (kB) aus `smaps_rollup`.
    static func smaps(_ text: String?) -> (anonym: UInt64?, lazyFree: UInt64?) {
        var anonym: UInt64?, lazy: UInt64?
        for zeile in (text ?? "").split(separator: "\n") {
            let f = zeile.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard f.count >= 2, let kb = UInt64(f[1]) else { continue }
            if f[0] == "Anonymous:" { anonym = kb * 1024 }
            if f[0] == "LazyFree:" { lazy = kb * 1024 }
        }
        return (anonym, lazy)
    }
}

extension Dienste {
    /// Alle Zwischenspeicher im Arbeitsspeicher (Reihenfolge wie in docs/server.md "Speicher").
    var zwischenablagen: [any Zwischenablage] { [untertitel, untertitelbilder, hls, hlsSegmente, abbilder, untertitelDateien] }

    func speicherstaende(jetzt: Double = Anfragegrenze.uhr()) async -> [Speicherstand] {
        var r: [Speicherstand] = []
        for z in zwischenablagen { r += await z.speicherstaende(jetzt: jetzt) }
        return r
    }

    /// Leert, was seit `Speicher.leerlaufSekunden` nicht gelesen wurde; Bytes je Zwischenspeicher.
    @discardableResult
    func leerlaufFreigeben(jetzt: Double = Anfragegrenze.uhr(), sekunden: Double = Speicher.leerlaufSekunden) async -> Int {
        var summe = 0
        for z in zwischenablagen { summe += await z.leeren(nachLeerlauf: sekunden, jetzt: jetzt) }
        return summe
    }
}
