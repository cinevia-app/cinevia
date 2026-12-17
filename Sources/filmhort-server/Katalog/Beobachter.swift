#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif
import Dispatch
import Logging
import NIOConcurrencyHelpers

/// Einlesen bei Aenderungen in den Quellen statt nur nach Zeitplan (docs/offen.md 12 und 39).
///
/// Je Ordner einer Quelle eine Beobachtung: inotify auf Linux, kqueue auf macOS (FSEvents gaebe es nur
/// mit CoreServices). Meldet der Kern einen Ordner, liest der Beobachter ihn neu und vergleicht nur die
/// Medien darin (Name, Groesse, Zeit) und die Unterordner: eigene Sidecars, `.neu`-Dateien und
/// versteckte Eintraege loesen nichts aus. Nach `ruhe` Sekunden ohne weitere Aenderung, und wenn die
/// geaenderten Ordner beim Nachsehen gleich geblieben sind (eine Kopie waechst nicht mehr), meldet er
/// die betroffenen Quellen. Den Zeitplan ersetzt das nicht: Ordner auf Netzlaufwerken (NFS, SMB, ...)
/// beobachtet er gar nicht (`Laufwerk`), dort gilt nur der Zeitplan.
final class Beobachter: @unchecked Sendable {
    /// Hoechstens so viele Ordner (inotify: `max_user_watches`, kqueue: ein Dateideskriptor je Ordner).
    static var hoechstOrdner: Int {
        #if canImport(Darwin)
        var r = rlimit()
        getrlimit(RLIMIT_NOFILE, &r)
        return max(16, min(2048, Int(r.rlim_cur) / 2))
        #else
        return ausWatches(Posix.lesen("/proc/sys/fs/inotify/max_user_watches", hoechstens: 64).map { String(decoding: $0, as: UTF8.self) })
        #endif
    }

    static var grenzeQuelle: String {
        #if canImport(Darwin)
        "RLIMIT_NOFILE"
        #else
        "fs.inotify.max_user_watches, drei Viertel"
        #endif
    }

    /// Grenze aus `max_user_watches`: die Zahl gilt fuer alle Prozesse des Benutzers, deshalb drei
    /// Viertel davon (der Rest fuer andere Dienste), hoechstens 65536 (je Beobachtung rund 1 KB im
    /// Kern, und jeder Ordner wird nach einem Einlesen neu gelistet). Ohne lesbaren Wert 8192.
    static func ausWatches(_ text: String?) -> Int {
        guard let t = text?.split(whereSeparator: { $0 == "\n" || $0 == " " }).first, let n = Int(t), n > 0 else { return 8192 }
        return max(16, min(65536, n * 3 / 4))
    }

    /// Zuletzt gewarnt: mehr Ordner als die Grenze (eine Warnung je neuer Lage, nicht nach jedem Einlesen).
    private var gewarntZuViele = false
    /// Ordner, die beim letzten Angleichen nicht beobachtbar waren (voller Pfad), und ob ihre Pfade seit dem Start
    /// schon im Log standen (Server-Sitzung 71: vorher nur die Zahl, je Aenderung eine Warnung).
    private var nichtBeobachtbarStand: Set<String>?
    private var pfadeGenannt = false
    /// So viele Pfade nennt das Log hoechstens je Zeile.
    static let pfadeImLog = 5

    /// Nach jedem Angleichen: die nicht beobachtbaren Ordner je Quelle (Pfad der Quelle -> volle Pfade), fuer
    /// `nicht_lesbar_ordner` in `GET /quellen`.
    var nichtBeobachtbar: @Sendable ([String: [String]]) -> Void = { _ in }

    struct Ordner {
        var quelle: String
        var kennung: Int32
        var stand: [String: String]
    }

    let ruhe: Int64
    private let kern: Int32
    private let sperre = NIOLock()
    private var ordner: [String: Ordner] = [:]
    private var nachKennung: [Int32: String] = [:]
    /// Ordner mit Aenderung seit der letzten Meldung, mit dem Stand beim letzten Nachsehen.
    private var geaendert: Set<String> = []
    private var letzteAenderung: Int64?
    /// Dateien (volle Pfade), deren Groesse sich zwischen zwei Blicken geaendert hat, noch nicht gemeldet.
    private var wachsend: Set<String> = []
    /// Letzter Blick je Ordner (Uhr in Sekunden) und Ordner, deren Blick wegen der Drosselung aussteht
    /// (nur Schreib-Ereignisse, `IN_MODIFY`: eine Kopie meldet sie dauernd).
    private var gelesen: [String: Double] = [:]
    private var spaeter: Set<String> = []
    private var letzterBlick: Double = 0
    /// So oft sieht er geaenderte Ordner nach, solange die Ruhezeit laeuft, und so oft hoechstens je Ordner
    /// bei reinen Schreib-Ereignissen.
    static let blickSekunden = 10.0
    static let schreibenSekunden = 5.0
    private var laeuft = true
    private let logger: Logger

    /// Uhr in Sekunden fuer die Ruhezeit; Tests setzen eine eigene (Server-Sitzung 30: unter CI-Last lief die
    /// Wanduhr dem Test davon oder hinterher).
    private let uhr: @Sendable () -> Int64

    init?(ruhe: Int64, logger: Logger, uhr: @escaping @Sendable () -> Int64 = { Posix.jetzt }) {
        self.ruhe = max(1, ruhe)
        self.logger = logger
        self.uhr = uhr
        #if canImport(Darwin)
        kern = kqueue()
        #else
        kern = Inotify.anlegen(Inotify.nichtBlockierend | Inotify.cloexec)
        #endif
        guard kern >= 0 else { return nil }
    }

    deinit { close(kern) }

    func beenden() { sperre.withLock { laeuft = false } }

    var anzahl: Int { sperre.withLock { ordner.count } }

    // MARK: Ordner

    /// Ordner-Links (volle Pfade), denen das letzte Einlesen gefolgt ist (Linkregel.swift): der Beobachter steigt
    /// hinein und beobachtet das Ziel mit (inotify und kqueue folgen dem Link beim Anmelden).
    var gefolgt: @Sendable () -> Set<String> = { [] }

    /// Medien und Unterordner eines Ordners, wie sie fuer den Katalog zaehlen. Ein Link auf einen Ordner steht mit
    /// seinem Ziel darin: kommt er dazu, geht er weg oder zeigt er woanders hin, ist das eine Aenderung.
    static func stand(_ pfad: String) -> [String: String] {
        var r: [String: String] = [:]
        for name in Posix.eintraege(pfad) where !name.hasPrefix(".") || name == Posix.umwandlungsordner {
            let p = pfad + "/" + name
            guard let i = Posix.info(p) else { continue }
            if i.istVerzeichnis {
                r[name] = Posix.istLink(p) ? "l|" + (Posix.echterPfad(p) ?? "") : "d"
            } else if i.istDatei, ["video", "abbild", "untertitel"].contains(Medienart.art(name)) {
                r[name] = "\(i.groesse)|\(i.geaendert)"
            }
        }
        return r
    }

    /// Ordner unter den Quellen, breit zuerst (bei zu vielen fehlen die tiefsten). Ordner auf einem
    /// Netzlaufwerk (`netz` nennt den Typ) beobachtet er nicht und steigt nicht hinein: Aenderungen
    /// anderer Rechner meldet dort kein Ereignis, und jedes Angleichen wuerde den Baum uebers Netz
    /// listen. Sie stehen in `netz` und bleiben beim Zeitplan.
    static func ordnerUnter(_ quellen: [Katalog.Quelle], hoechstens: Int, gefolgt: Set<String> = [], netz: (String) -> String? = { _ in nil })
        -> (ordner: [(pfad: String, quelle: String)], netz: [(pfad: String, typ: String)]) {
        var r: [(String, String)] = []
        var aufNetz: [(String, String)] = []
        var reihe = quellen.filter { Posix.info($0.pfad)?.istVerzeichnis == true }.map { ($0.pfad, $0.pfad) }
        var i = 0
        while i < reihe.count, r.count < hoechstens {
            let (p, q) = reihe[i]
            i += 1
            if let t = netz(p) { aufNetz.append((p, t)); continue }
            r.append((p, q))
            for name in Posix.eintraege(p) where !name.hasPrefix(".") || name == Posix.umwandlungsordner {
                let u = p + "/" + name
                // Ordner-Links nur, wenn das Einlesen ihnen gefolgt ist (dort sind Schleifen schon ausgeschlossen)
                if Posix.info(u)?.istVerzeichnis == true, !Posix.istLink(u) || gefolgt.contains(u) { reihe.append((u, q)) }
            }
        }
        return (r, aufNetz)
    }

    /// Ordner auf Netzlaufwerken beim letzten Angleichen (Pfad und Typ), fuer Log und Zeitplan.
    private(set) var netz: [(pfad: String, typ: String)] {
        get { sperre.withLock { netzStand } }
        set { sperre.withLock { netzStand = newValue } }
    }
    private var netzStand: [(pfad: String, typ: String)] = []

    /// Beobachtete Ordner an den Stand der Quellen angleichen (nach jedem Einlesen).
    func angleichen(_ quellen: [Katalog.Quelle]) {
        let grenze = Self.hoechstOrdner
        // Einer mehr als die Grenze zeigt, ob welche fehlen
        let pruefer = Laufwerk.Pruefer()
        let (gefunden, aufNetz) = Self.ordnerUnter(quellen, hoechstens: grenze + 1, gefolgt: gefolgt(), netz: pruefer.netz)
        var soll = gefunden
        let neuAufNetz = aufNetz.map(\.pfad) != netz.map(\.pfad)
        netz = aufNetz
        if neuAufNetz, !aufNetz.isEmpty {
            logger.notice("Beobachter: \(aufNetz.map { "\($0.pfad) (\($0.typ))" }.joined(separator: ", ")) auf einem Netzlaufwerk, dort nur nach Zeitplan")
        }
        let zuViele = soll.count > grenze
        if zuViele { soll.removeLast() }
        var fehlgeschlagen: [(pfad: String, quelle: String)] = []
        var fehler: Int32 = 0
        let sollPfade = Set(soll.map(\.pfad))
        sperre.withLock {
            for (p, o) in ordner where !sollPfade.contains(p) {
                entfernen(o.kennung)
                ordner[p] = nil
                nachKennung[o.kennung] = nil
            }
            for (p, q) in soll where ordner[p] == nil {
                guard let k = hinzufuegen(p) else { fehlgeschlagen.append((p, q)); fehler = errno; continue }
                ordner[p] = Ordner(quelle: q, kennung: k, stand: Self.stand(p))
                nachKennung[k] = p
            }
        }
        if zuViele, sperre.withLock({ !gewarntZuViele }) {
            logger.warning("Beobachter: mehr als \(grenze) Ordner in den Quellen, die tiefsten nur nach Zeitplan (Grenze aus \(Self.grenzeQuelle))")
        }
        sperre.withLock { gewarntZuViele = zuViele }
        meldeNichtBeobachtbar(fehlgeschlagen.map(\.pfad), fehler: fehler)
        nichtBeobachtbar(Dictionary(grouping: fehlgeschlagen, by: \.quelle).mapValues { $0.map(\.pfad).sorted() })
    }

    /// Log zu nicht beobachtbaren Ordnern (meist fehlt dem Dienst r oder x, etwa ein Ordner mit 0700 eines anderen
    /// Nutzers, den jemand gerade befuellt): beim ersten Mal je Start die Zahl und die ersten Pfade als Warnung; kommen
    /// spaeter welche dazu, eine Warnung mit den neuen; werden es weniger, nur ein Hinweis mit der Zahl.
    func meldeNichtBeobachtbar(_ pfade: [String], fehler: Int32) {
        let neu = Set(pfade)
        let (alt, genannt) = sperre.withLock { () -> (Set<String>?, Bool) in
            let r = (nichtBeobachtbarStand, pfadeGenannt)
            nichtBeobachtbarStand = neu
            if !neu.isEmpty { pfadeGenannt = true }
            return r
        }
        func liste(_ l: Set<String>) -> String {
            let s = l.sorted()
            return s.prefix(Self.pfadeImLog).joined(separator: ", ") + (s.count > Self.pfadeImLog ? ", ..." : "")
        }
        let grund = String(cString: strerror(fehler))
        if !neu.isEmpty, !genannt {
            logger.warning("Beobachter: \(neu.count) Ordner nicht beobachtbar (\(grund)), nur nach Zeitplan: \(liste(neu)) (Ordner brauchen r und x fuer den Dienst, docs/betrieb.md \"Rechte der Quellen\")")
        } else if !neu.subtracting(alt ?? []).isEmpty {
            logger.warning("Beobachter: \(neu.count) Ordner nicht beobachtbar (\(grund)), nur nach Zeitplan; neu: \(liste(neu.subtracting(alt ?? [])))")
        } else if let alt, neu.count < alt.count {
            if neu.isEmpty {
                logger.notice("Beobachter: alle Ordner wieder beobachtbar")
            } else {
                logger.notice("Beobachter: noch \(neu.count) Ordner nicht beobachtbar (\(alt.count - neu.count) wieder lesbar)")
            }
        }
    }

    #if canImport(Darwin)
    private func hinzufuegen(_ p: String) -> Int32? {
        let fd = open(p, O_EVTONLY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        var e = kevent(ident: UInt(fd), filter: Int16(EVFILT_VNODE), flags: UInt16(EV_ADD | EV_CLEAR),
                       fflags: UInt32(NOTE_WRITE | NOTE_DELETE | NOTE_RENAME | NOTE_EXTEND), data: 0, udata: nil)
        guard kevent(kern, &e, 1, nil, 0, nil) == 0 else { close(fd); return nil }
        return fd
    }

    private func entfernen(_ k: Int32) { close(k) }   // schliessen nimmt das Ereignis aus der kqueue
    #else
    private func hinzufuegen(_ p: String) -> Int32? {
        let wd = Inotify.beobachten(kern, p, Inotify.maske)
        return wd >= 0 ? wd : nil
    }

    private func entfernen(_ k: Int32) { _ = Inotify.entfernen(kern, k) }
    #endif

    // MARK: Ereignisse

    /// Ein Ordner hat sich geaendert (laut Kern): neu lesen, Medien vergleichen. `nurGeschrieben`: das
    /// Ereignis war nur ein Schreiben in eine Datei; dann hoechstens alle `schreibenSekunden` je Ordner.
    private func gemeldet(_ k: Int32?, nurGeschrieben: Bool = false) {
        sperre.withLock {
            let ziele = k.map { nachKennung[$0].map { [$0] } ?? [] } ?? Array(ordner.keys)
            let uhr = Anfragegrenze.uhr()
            for p in ziele {
                if nurGeschrieben, let g = gelesen[p], uhr - g < Self.schreibenSekunden { spaeter.insert(p); continue }
                nachsehen(p, uhr: uhr)
            }
        }
    }

    /// Unter der Sperre: Ordner neu lesen; geaendert, merkt ihn vor und sammelt wachsende Dateien.
    @discardableResult
    private func nachsehen(_ p: String, uhr: Double) -> Bool {
        gelesen[p] = uhr
        spaeter.remove(p)
        guard var o = ordner[p] else { return false }
        let neu = Self.stand(p)
        guard neu != o.stand else { return false }
        for n in Self.gewachsen(alt: o.stand, neu: neu) { wachsend.insert(p + "/" + n) }
        o.stand = neu
        ordner[p] = o
        geaendert.insert(p)
        letzteAenderung = self.uhr()
        return true
    }

    /// Dateien, die in beiden Staenden vorkommen und deren Groesse sich geaendert hat (Kopie laeuft).
    static func gewachsen(alt: [String: String], neu: [String: String]) -> [String] {
        neu.compactMap { name, w in
            guard w != "d", !w.hasPrefix("l|"), let a = alt[name], a != "d", !a.hasPrefix("l|"), a != w,
                  a.split(separator: "|").first != w.split(separator: "|").first else { return nil }
            return name
        }.sorted()
    }

    /// Im Takt der Schleife: gedrosselte Ordner nachholen und, solange die Ruhezeit laeuft, die
    /// geaenderten alle `blickSekunden` nachsehen (eine Kopie meldet unter kqueue kein Wachsen).
    private func takt() -> Set<String> {
        sperre.withLock {
            let uhr = Anfragegrenze.uhr()
            for p in spaeter where uhr - (gelesen[p] ?? 0) >= Self.schreibenSekunden { nachsehen(p, uhr: uhr) }
            if uhr - letzterBlick >= Self.blickSekunden {
                letzterBlick = uhr
                for p in geaendert { nachsehen(p, uhr: uhr) }
            }
            let w = wachsend
            wachsend = []
            return w
        }
    }

    /// Fuer Tests: wie ein Ereignis des Kerns fuer alle Ordner (unter Linux `IN_MODIFY` beim Ueberschreiben).
    func gemeldetFuerTest(nurGeschrieben: Bool = false) { gemeldet(nil, nurGeschrieben: nurGeschrieben) }

    /// Fuer Tests: einen Takt ausfuehren, als waeren `blickSekunden` vergangen.
    func taktFuerTest() -> Set<String> {
        sperre.withLock { letzterBlick = 0; for p in spaeter { gelesen[p] = 0 } }
        return takt()
    }

    /// Liest Ereignisse, bis `beenden`; im eigenen Thread.
    /// `wachsend`: Dateien, die zwischen zwei Blicken ihre Groesse geaendert haben (volle Pfade).
    func starten(melden: @escaping @Sendable (Set<String>) -> Void, wachsend: @escaping @Sendable (Set<String>) -> Void = { _ in }) {
        DispatchQueue(label: "beobachter").async { [self] in
            while sperre.withLock({ laeuft }) {
                warteAufEreignisse()
                let w = takt()
                if !w.isEmpty { wachsend(w) }
                if let quellen = faellig() { melden(quellen) }
            }
        }
    }

    #if canImport(Darwin)
    private func warteAufEreignisse() {
        let leer = kevent(ident: 0, filter: 0, flags: 0, fflags: 0, data: 0, udata: nil)
        var ereignisse: [kevent] = Array(repeating: leer, count: 64)
        var frist = timespec(tv_sec: 1, tv_nsec: 0)
        let n = kevent(kern, nil, 0, &ereignisse, Int32(ereignisse.count), &frist)
        guard n > 0 else { return }
        for e in ereignisse.prefix(Int(n)) { gemeldet(Int32(e.ident)) }
    }
    #else
    private func warteAufEreignisse() {
        var p = pollfd(fd: kern, events: Int16(POLLIN), revents: 0)
        guard poll(&p, 1, 1000) > 0 else { return }
        var puffer = [UInt8](repeating: 0, count: 64 * 1024)
        let n = puffer.withUnsafeMutableBytes { read(kern, $0.baseAddress, $0.count) }
        guard n > 0 else { return }
        var i = 0, kennungen = Set<Int32>(), geschrieben = Set<Int32>(), ueberlauf = false
        while i + 16 <= n {
            // struct inotify_event { int wd; uint32_t mask; uint32_t cookie; uint32_t len; char name[]; }
            let wd = puffer.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: i, as: Int32.self) }
            let maske = puffer.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: i + 4, as: UInt32.self) }
            let laenge = puffer.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: i + 12, as: UInt32.self) }
            if maske & Inotify.ueberlauf != 0 { ueberlauf = true }
            else if maske & Inotify.weg != 0 { }
            else if maske & ~(Inotify.geschrieben | Inotify.istOrdner) == 0 { geschrieben.insert(wd) }
            else { kennungen.insert(wd) }
            i += 16 + Int(laenge)
        }
        if ueberlauf { gemeldet(nil) }
        for k in kennungen { gemeldet(k) }
        for k in geschrieben.subtracting(kennungen) { gemeldet(k, nurGeschrieben: true) }
    }
    #endif

    /// Quellen, deren Aenderungen `ruhe` Sekunden zurueckliegen und beim Nachsehen gleich geblieben sind.
    private func faellig(jetzt: Int64? = nil) -> Set<String>? {
        let jetzt = jetzt ?? uhr()
        return sperre.withLock {
            guard let l = letzteAenderung, jetzt - l >= ruhe else { return nil }
            // Waechst noch etwas (kqueue meldet kein Wachsen einer Datei)? Dann weiter warten.
            var still = true
            for p in geaendert {
                guard var o = ordner[p] else { continue }
                let neu = Self.stand(p)
                if neu != o.stand {
                    for n in Self.gewachsen(alt: o.stand, neu: neu) { wachsend.insert(p + "/" + n) }
                    o.stand = neu; ordner[p] = o; still = false
                }
            }
            if !still {
                letzteAenderung = jetzt
                return nil
            }
            let quellen = Set(geaendert.compactMap { ordner[$0]?.quelle })
            geaendert = []
            letzteAenderung = nil
            return quellen.isEmpty ? nil : quellen
        }
    }

    /// Steht fuer die Quelle `quelle` (Pfad) ein Einlesen nach der Ruhezeit aus, weil sich in einem ihrer Ordner
    /// etwas geaendert hat? Sekunden bis zum Ende der Ruhezeit, sonst nil (Server-Sitzung 41: eine Datei fehlt an
    /// ihrem Pfad, waehrend sie abgespielt wird). Sieht vorher den Ordner von `datei` (voller Pfad) selbst nach,
    /// damit ein Ereignis des Kerns, das die Schleife noch nicht abgeholt hat, schon zaehlt; ist der Ordner weg
    /// (ganzer Ordner verschoben), den naechsten beobachteten darueber.
    func ausstehend(quelle: String, datei: String) -> Int64? {
        sperre.withLock {
            var p = String(datei[..<(datei.lastIndex(of: "/") ?? datei.endIndex)])
            while ordner[p] == nil, p.count > quelle.count, let i = p.lastIndex(of: "/") { p = String(p[..<i]) }
            if ordner[p] != nil { nachsehen(p, uhr: Anfragegrenze.uhr()) }
            guard let l = letzteAenderung, geaendert.contains(where: { ordner[$0]?.quelle == quelle }) else { return nil }
            return max(0, ruhe - (uhr() - l))
        }
    }

    /// Fuer Tests: so tun, als waeren `ruhe` Sekunden vergangen.
    func faelligFuerTest(nach sekunden: Int64) -> Set<String>? { faellig(jetzt: uhr() + sekunden) }
    /// Eine Aenderung ist gemerkt (wartet auf die Ruhezeit), ohne sie abzuholen.
    var gemerktFuerTest: Bool { sperre.withLock { letzteAenderung != nil } }
}

#if !canImport(Darwin)
/// inotify(7) ohne Header: die drei Aufrufe und die Konstanten aus `<sys/inotify.h>` (stabile ABI,
/// in glibc und musl gleich); so braucht das statische musl-Binary kein eigenes C-Modul.
@_silgen_name("inotify_init1") private func c_inotify_init1(_ flags: Int32) -> Int32
@_silgen_name("inotify_add_watch") private func c_inotify_add_watch(_ fd: Int32, _ pfad: UnsafePointer<CChar>, _ maske: UInt32) -> Int32
@_silgen_name("inotify_rm_watch") private func c_inotify_rm_watch(_ fd: Int32, _ wd: Int32) -> Int32

enum Inotify {
    static func anlegen(_ flags: Int32) -> Int32 { c_inotify_init1(flags) }
    static func beobachten(_ fd: Int32, _ pfad: String, _ maske: UInt32) -> Int32 { c_inotify_add_watch(fd, pfad, maske) }
    static func entfernen(_ fd: Int32, _ wd: Int32) -> Int32 { c_inotify_rm_watch(fd, wd) }

    static let nichtBlockierend: Int32 = 0o4000
    static let cloexec: Int32 = 0o2000000
    // IN_MODIFY, IN_CLOSE_WRITE, IN_MOVED_FROM, IN_MOVED_TO, IN_CREATE, IN_DELETE, IN_DELETE_SELF, IN_MOVE_SELF,
    // IN_ONLYDIR. IN_MODIFY (Server-Sitzung 22): eine Kopie ueber eine Datei, die der Katalog kennt, meldet
    // sonst nichts bis zum Ende; gedrosselt (`schreibenSekunden`).
    static let maske: UInt32 = 0x2 | 0x8 | 0x40 | 0x80 | 0x100 | 0x200 | 0x400 | 0x800 | 0x0100_0000
    static let geschrieben: UInt32 = 0x2
    /// IN_ISDIR: das Ereignis betrifft einen Unterordner.
    static let istOrdner: UInt32 = 0x4000_0000
    static let ueberlauf: UInt32 = 0x4000
    /// IN_IGNORED: Beobachtung entfernt (Ordner weg); das naechste Angleichen raeumt auf.
    static let weg: UInt32 = 0x8000
}
#endif

/// Weckt die Einlese-Schleife: nach `sekunden` (Zeitplan, `nil`) oder sobald der Beobachter Quellen
/// meldet (deren Pfade). Meldungen waehrend eines Laufs sammeln sich fuer den naechsten.
actor Anstoss {
    private var offen: Set<String> = []
    private var wartend: (nummer: Int, fortsetzung: CheckedContinuation<Set<String>?, Never>)?
    private var nummer = 0

    func melden(_ quellen: Set<String>) {
        offen.formUnion(quellen)
        guard let w = wartend else { return }
        wartend = nil
        let r = offen
        offen = []
        w.fortsetzung.resume(returning: r)
    }

    /// `sekunden` 0: nur auf Meldungen warten.
    func warten(sekunden: Int) async -> Set<String>? {
        if !offen.isEmpty {
            let r = offen
            offen = []
            return r
        }
        nummer += 1
        let n = nummer
        return await withCheckedContinuation { c in
            wartend = (n, c)
            if sekunden > 0 {
                Task {
                    try? await Task.sleep(nanoseconds: UInt64(sekunden) * 1_000_000_000)
                    self.abgelaufen(n)
                }
            }
        }
    }

    private func abgelaufen(_ n: Int) {
        guard let w = wartend, w.nummer == n else { return }
        wartend = nil
        w.fortsetzung.resume(returning: nil)
    }
}
