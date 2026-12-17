import FilmhortProtokoll
import Foundation
import NIOConcurrencyHelpers
import NIOPosix

#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif

// Selbstschutz im Dauerbetrieb (Server-Sitzung 31, Auftrag 25 Punkt 3): Platz, Watchdog, Absturz.
// docs/server.md "Selbstschutz", docs/betrieb.md.

/// Platz im Datenordner und bei den Sicherungen. Unter `mindestens` freien Bytes liest der Server nicht
/// ein, sichert nicht und nimmt keine Ergebnisse an, statt mitten im Schreiben an einer vollen Platte zu
/// scheitern; `GET /gesundheit` nennt den Grund. Geprueft im Takt (`pruefen`) und vor jedem Ergebnis.
final class Platzwache: Sendable {
    struct Ordner: Sendable { let pfad: String; let grund: GesundheitGrund }
    /// Wechsel fuer das Log: knapp geworden (mit freien Bytes) oder wieder genug.
    struct Wechsel: Sendable, Equatable { let pfad: String; let grund: GesundheitGrund; let frei: Int64; let knapp: Bool }
    /// Zu wenig Platz fuer ein Ergebnis (Hochladen): Meldung `platz_knapp`.
    struct Mangel: Error { let meldung: Meldung }

    let ordner: [Ordner]
    let mindestens: Int64
    let frei: @Sendable (String) -> Int64?
    private let knapp = NIOLockedValueBox<[String: Int64]>([:])   // Grund -> frei
    /// Anderer Pfad je Grund seit dem Start (`sicherung_ordner` ueber die API, Server-Sitzung 59).
    private let umgelenkt = NIOLockedValueBox<[String: String]>([:])

    func umlenken(_ grund: GesundheitGrund, nach pfad: String) {
        umgelenkt.withLockedValue { $0[grund.rawValue] = pfad }
    }

    func pfad(_ o: Ordner) -> String { umgelenkt.withLockedValue { $0[o.grund.rawValue] } ?? o.pfad }

    init(ordner: [Ordner], mindestens: Int64, frei: @escaping @Sendable (String) -> Int64? = Platzwache.freiBisVorhanden) {
        self.ordner = ordner
        self.mindestens = mindestens
        self.frei = frei
    }

    /// Freie Bytes des Ordners oder, solange es ihn nicht gibt (Sicherungen vor der ersten), des naechsten
    /// vorhandenen Elternordners.
    @Sendable static func freiBisVorhanden(_ pfad: String) -> Int64? {
        var p = pfad
        while true {
            if let f = Posix.frei(p) { return f }
            guard let i = p.lastIndex(of: "/"), p != "/" else { return nil }
            p = i == p.startIndex ? "/" : String(p[..<i])
        }
    }

    /// Alle Ordner pruefen; liefert, was sich seit dem letzten Mal geaendert hat.
    @discardableResult
    func pruefen() -> [Wechsel] {
        var wechsel: [Wechsel] = []
        for o in ordner {
            let pfad = pfad(o)
            guard let f = frei(pfad) else { continue }
            let jetztKnapp = f < mindestens
            knapp.withLockedValue { k in
                let vorher = k[o.grund.rawValue] != nil
                if jetztKnapp { k[o.grund.rawValue] = f } else { k[o.grund.rawValue] = nil }
                if jetztKnapp != vorher { wechsel.append(Wechsel(pfad: pfad, grund: o.grund, frei: f, knapp: jetztKnapp)) }
            }
        }
        return wechsel
    }

    func istKnapp(_ grund: GesundheitGrund) -> Bool { knapp.withLockedValue { $0[grund.rawValue] != nil } }

    /// Knappe Gruende in der Reihenfolge der Ordner.
    var gruende: [GesundheitGrund] {
        let k = knapp.withLockedValue { $0 }
        return ordner.map(\.grund).filter { k[$0.rawValue] != nil }
    }

    /// Reicht der Platz in `pfad` fuer `bytes` und danach noch `mindestens`? Sonst `Mangel`.
    func reicht(_ pfad: String, bytes: Int64) throws(Mangel) {
        guard let f = frei(pfad), f - bytes < mindestens else { return }
        throw Mangel(meldung: Self.meldung(pfad, f))
    }

    static func meldung(_ pfad: String, _ frei: Int64, mindestens: Int64? = nil) -> Meldung {
        Meldung("platz_knapp", ["ordner": .text(pfad), "frei_gb": .zahl((Double(frei) / 1e8).rounded() / 10),
                                "mindestens_gb": .zahl((Double(mindestens ?? 0) / 1e8).rounded() / 10)])
    }

    func meldung(_ w: Wechsel) -> String {
        if w.knapp {
            let was = w.grund == .sicherungPlatzKnapp ? "die taegliche Sicherung faellt aus" : "lese nicht ein und nehme keine Ergebnisse an"
            return Self.meldung(w.pfad, w.frei, mindestens: mindestens).text + "; \(was), bis wieder Platz ist"
        }
        return "Wieder genug Platz in \(w.pfad) (\(String(String((Double(w.frei) / 1e8).rounded() / 10).map { $0 == "." ? "," : $0 })) GB frei)"
    }
}

/// Marke im Datenordner, solange der Server laeuft. Liegt sie beim Start noch da, endete der vorige
/// Lauf ohne sauberes Herunterfahren (Absturz, Watchdog, Strom weg): Ereignis in `/audit`.
enum Absturzmarke {
    static let datei = "laeuft"

    /// Marke setzen; liefert den Inhalt der alten, wenn sie noch dalag (`start=<iso> pid=<n>`).
    static func setzen(_ daten: String, jetzt: Int64) -> String? {
        let pfad = daten + "/" + datei
        let alt = Posix.lesen(pfad, hoechstens: 4096).map { String(decoding: $0, as: UTF8.self) }
        try? Posix.schreibeAtomar(pfad, Array("start=\(Zeitformat.iso(jetzt)) pid=\(getpid())\n".utf8))
        return alt.map { $0.ohneRand(" \n\t") }
    }

    /// Beim sauberen Ende (SIGTERM, SIGINT).
    static func entfernen(_ daten: String) { Posix.loeschen(daten + "/" + datei) }
}

/// Meldungen an systemd (sd_notify, ohne libsystemd): `READY=1` nach dem Start, `WATCHDOG=1` im Takt,
/// `STOPPING=1` beim Ende. Ohne `NOTIFY_SOCKET` (kein systemd, `Type=simple`) geschieht nichts.
enum Systemd {
    /// Steht als Text im Binary (laenger als 15 Bytes, also nicht als kurze Zeichenkette im Code
    /// versteckt): installieren.sh und aktualisieren.sh erkennen daran, dass das Binary den Watchdog
    /// bedient, und schreiben erst dann das Drop-in mit `Type=notify`. Erscheint in `systemctl status`.
    static let bereit = "STATUS=laeuft, meldet sich beim Watchdog (sd_notify)"
    /// Eine Meldung an den Socket aus `NOTIFY_SOCKET` (Pfad oder abstrakt mit `@`); true, wenn gesendet.
    @discardableResult
    static func melden(_ text: String, socket ziel: String? = ProcessInfo.processInfo.environment["NOTIFY_SOCKET"]) -> Bool {
        guard let ziel, !ziel.isEmpty else { return false }
        var name = Array(ziel.utf8)
        if name.first == UInt8(ascii: "@") { name[0] = 0 }
        var adresse = sockaddr_un()
        let platz = MemoryLayout.size(ofValue: adresse.sun_path)
        guard name.count < platz, let versatz = MemoryLayout<sockaddr_un>.offset(of: \sockaddr_un.sun_path) else { return false }
        adresse.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &adresse.sun_path) { $0.copyBytes(from: name) }
        let laenge = versatz + name.count + (name.first == 0 ? 0 : 1)
        #if canImport(Darwin)
        adresse.sun_len = UInt8(laenge)
        let typ = SOCK_DGRAM
        #elseif canImport(Glibc)
        let typ = Int32(SOCK_DGRAM.rawValue)
        #else
        let typ = SOCK_DGRAM
        #endif
        let fd = socket(AF_UNIX, typ, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        let daten = Array(text.utf8)
        let n = withUnsafePointer(to: &adresse) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { a in
                daten.withUnsafeBytes { sendto(fd, $0.baseAddress, daten.count, 0, a, socklen_t(laenge)) }
            }
        }
        return n == daten.count
    }

    /// Watchdog-Abstand in Sekunden aus `WATCHDOG_USEC` (und `WATCHDOG_PID`, falls gesetzt, gleich diesem
    /// Prozess); nil ohne Watchdog.
    static func watchdogSekunden(_ umgebung: [String: String] = ProcessInfo.processInfo.environment, pid: Int32 = getpid()) -> Double? {
        guard let us = umgebung["WATCHDOG_USEC"].flatMap({ Double($0) }), us > 0 else { return nil }
        if let p = umgebung["WATCHDOG_PID"].flatMap({ Int32($0) }), p != pid { return nil }
        return us / 1_000_000
    }
}

/// Lebenszeichen fuer den Watchdog: antworten alle Event-Loops und bekommt man die Sperre der
/// Datenbank, jeweils innerhalb von `zeitgrenze`? Haengt eines, bleibt `WATCHDOG=1` aus und systemd
/// startet den Dienst neu. Die Pruefung selbst haengt nie: sie wartet nur auf Merker.
enum Lebenszeichen {
    /// Eigener Thread fuer die Probe der Datenbank, ausserhalb von Dispatch: dessen Threads (global wie
    /// serielle Warteschlangen) teilen sich eine begrenzte Zahl, und sind die belegt, bliebe das
    /// Lebenszeichen aus, obwohl nichts haengt (in der CI unter Volllast mehrfach). Haengt die Datenbank,
    /// warten weitere Proben hier dahinter; bis systemd neu startet, sind das hoechstens drei.
    static let probe: NIOThreadPool = {
        let p = NIOThreadPool(numberOfThreads: 1)
        p.start()
        return p
    }()

    static func pruefen(schleifen: [@Sendable (@escaping @Sendable () -> Void) -> Void], datenbank: @escaping @Sendable () -> Void,
                        zeitgrenze: Double) async -> (ok: Bool, haengt: [String]) {
        let fertig = NIOLockedValueBox<Set<Int>>([])
        for (i, s) in schleifen.enumerated() { s { _ = fertig.withLockedValue { $0.insert(i) } } }
        let db = schleifen.count
        probe.submit { _ in datenbank(); _ = fertig.withLockedValue { $0.insert(db) } }
        let ende = Date().addingTimeInterval(zeitgrenze)
        while Date() < ende {
            if fertig.withLockedValue({ $0.count }) == schleifen.count + 1 { return (true, []) }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        let f = fertig.withLockedValue { $0 }
        var haengt = (0..<schleifen.count).filter { !f.contains($0) }.map { "Event-Loop \($0)" }
        if !f.contains(db) { haengt.append("Datenbank") }
        return (haengt.isEmpty, haengt)
    }
}
