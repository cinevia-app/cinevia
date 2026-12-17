import FilmhortProtokoll
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// Externes Programm (ffmpeg, curl, der eigene `glaetten`-Befehl): starten, Ausgaben zeilenweise
/// lesen (Trenner `\n` und `\r`), auf das Ende warten. Bricht die Task ab, wird die Prozessgruppe des Kindes beendet
/// (SIGTERM, nach 2 s SIGKILL).
///
/// Eigener Start mit `posix_spawn` statt Foundation `Process` (Linux-Befund Server-Sitzung 80: Begleitton aus einem
/// Abbild mit zwei Clips hing jedes Mal, der Decoder blieb als Zombie stehen, der Encoder wartete ewig auf das Ende
/// seiner FIFO). Was `Process` unter Linux nicht sicherstellt, macht der Start hier selbst:
/// - Kein Kind erbt fremde Deskriptoren: unter macOS `POSIX_SPAWN_CLOEXEC_DEFAULT`, unter Linux bekommt vor jedem
///   Start jeder offene Deskriptor ab 3 `FD_CLOEXEC` (Liste aus `/proc/self/fd`), alle Starts laufen nacheinander
///   unter einer Sperre. Sonst hielt etwa curl die stderr-Pipe des Decoders oder ein Encoder die FIFO eines
///   anderen offen, und das Ende kam nie an.
/// - Das Ende des Kindes erkennt ein eigener Thread mit `waitpid` (kein Zombie, keine Dispatch-Quelle). Die Leser von
///   stdout/stderr warten danach hoechstens noch 2 s auf EOF, falls ein Enkel die Pipe geerbt hat.
/// - Signalmaske leer und SIGTERM, SIGINT, SIGPIPE ... auf Standard (Dispatch- und Concurrency-Threads blockieren
///   Signale, der Dienst ignoriert SIGINT/SIGTERM; beides erbte das Kind bisher, SIGTERM kam nicht an).
/// - Eigene Prozessgruppe: der Abbruch trifft auch Enkel (`nice`/`ionice` ersetzen sich per exec, ffmpeg selbst
///   startet keine).
final class Unterprozess: @unchecked Sendable {
    enum Eingabe { case keine, daten(Data), rohr(Rohrpaar) }
    enum Ausgabe { case erfassen, rohr(Rohrpaar), verwerfen }

    /// Pipe zwischen zwei Kindern (curl -> ffmpeg). Angelegt unter der Startsperre und sofort mit `FD_CLOEXEC`: kein
    /// gleichzeitig startendes Kind kann sie erben. Mit Foundation `Pipe()` (ohne CLOEXEC, ausserhalb der Sperre) hielt
    /// am Pi ein Encoder beide Enden der stdin-Pipe des Decoders, der Decoder sah nie EOF und der Begleitton stand
    /// (auf-541, Server-Sitzung 83). Die Seite, die ein Kind bekommt, schliesst der Start im Elternprozess.
    final class Rohrpaar: @unchecked Sendable {
        private let sperre = NSLock()
        private var lesen: Int32, schreiben: Int32

        init() throws {
            Unterprozess.startsperre.lock()
            defer { Unterprozess.startsperre.unlock() }
            let fds = try Unterprozess.rohrpaar()
            lesen = fds[0]; schreiben = fds[1]
        }

        var leseseite: Int32 { sperre.withLock { lesen } }
        var schreibseite: Int32 { sperre.withLock { schreiben } }
        func schliesseLesen() { sperre.withLock { if lesen >= 0 { close(lesen); lesen = -1 } } }
        func schliesseSchreiben() { sperre.withLock { if schreiben >= 0 { close(schreiben); schreiben = -1 } } }
        deinit { if lesen >= 0 { close(lesen) }; if schreiben >= 0 { close(schreiben) } }
    }

    struct Ergebnis: Sendable {
        var status: Int32
        var stdout: Data
        var stderr: Data
        var abgebrochen: Bool
        var fehlertext: String { String(decoding: stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }

        /// Schreiber in eine Pipe (curl), dessen Leser schon fertig ist: curl meldet "(23) Failure writing output"
        /// (EPIPE) oder endet an SIGPIPE. Das ist kein Fehler, wenn der Leser selbst sauber endete: ffmpeg hoert auf zu
        /// lesen, sobald alle Ausgaben fertig sind (`atrim` bis zum Ende einer Pruefstelle; Pi, Server-Sitzung 82:
        /// auf-540 scheiterte so in der Selbstpruefung nach 20 min Rechnen). In eine Pipe gibt es keinen anderen
        /// Schreibfehler (kein voller Datentraeger); Fehler beim Laden (Verbindung, HTTP) haben andere Codes.
        var leserFertig: Bool { status == 23 || status == SIGPIPE }
    }

    let programm: String
    let argumente: [String]
    private let sperre = NSLock()
    private var abgebrochen = false
    /// > 0, solange das Kind laeuft und noch nicht eingesammelt ist (danach koennte die Nummer neu vergeben sein).
    private var pid: pid_t = 0

    /// Wie lange die Leser nach dem Ende des Kindes noch auf EOF warten.
    static let nachlauf: Double = 2

    init(_ programm: String, _ argumente: [String]) {
        self.programm = programm
        self.argumente = argumente
    }

    /// `zeile`: je Zeile auf stdout (bei `.erfassen`) bzw. stderr, mit Kennung 1 oder 2.
    func lauf(eingabe: Eingabe = .keine, ausgabe: Ausgabe = .erfassen,
              zeile: (@Sendable (Int, String) -> Void)? = nil) async throws -> Ergebnis {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (k: CheckedContinuation<Ergebnis, Error>) in
                Faden.starte("unterprozess") { k.resume(with: Result { try self.blockierend(eingabe, ausgabe, zeile) }) }
            }
        } onCancel: {
            self.abbrechen()
        }
    }

    /// Ohne Task: starten und warten (kurze Abfragen wie `ffmpeg -encoders`).
    /// `zeile` wie bei `lauf`: jede Zeile, auch wenn `stdout` im Ergebnis bei 1 MiB gekappt ist.
    func warten(eingabe: Eingabe = .keine, ausgabe: Ausgabe = .erfassen, zeile: (@Sendable (Int, String) -> Void)? = nil) throws -> Ergebnis {
        try blockierend(eingabe, ausgabe, zeile)
    }

    func abbrechen() {
        sperre.lock()
        abgebrochen = true
        let p = pid
        if p > 0 { kill(-p, SIGTERM) }
        sperre.unlock()
        guard p > 0 else { return }
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [self] in
            sperre.withLock { if pid == p { kill(-p, SIGKILL) } }
        }
    }

    // MARK: Start und Ende

    /// Alle Starts nacheinander: zwischen dem Anlegen einer Pipe und dem Schliessen ihrer Kindseite im Elternprozess
    /// darf kein anderes Kind entstehen.
    fileprivate static let startsperre = NSLock()

    private static let sigpipeAus: Void = { signal(SIGPIPE, SIG_IGN); return () }()

    private func blockierend(_ eingabe: Eingabe, _ ausgabe: Ausgabe, _ zeile: (@Sendable (Int, String) -> Void)?) throws -> Ergebnis {
        _ = Self.sigpipeAus
        var ein: [Int32] = [-1, -1], aus: [Int32] = [-1, -1], fehler: [Int32] = [-1, -1]
        var kind: pid_t = 0
        var startfehler: Int32 = 0
        var vorherAbgebrochen = false

        Self.startsperre.lock()
        do {
            defer {
                // Die Seiten, die das Kind bekommen hat, im Elternprozess schliessen (auch wenn der Start scheitert,
                // damit der Partner an einer uebergebenen Pipe EOF bzw. EPIPE sieht).
                if ein[0] >= 0 { close(ein[0]) }
                if aus[1] >= 0 { close(aus[1]) }
                if fehler[1] >= 0 { close(fehler[1]) }
                if case let .rohr(p) = eingabe { p.schliesseLesen() }
                if case let .rohr(p) = ausgabe { p.schliesseSchreiben() }
                Self.startsperre.unlock()
            }
            if case .daten = eingabe { ein = try Self.rohrpaar() }
            if case .erfassen = ausgabe { aus = try Self.rohrpaar() }
            fehler = try Self.rohrpaar()
            Self.fremdeDeskriptorenSchliessenBeimStart()

            #if canImport(Darwin)
            var fa: posix_spawn_file_actions_t?
            var at: posix_spawnattr_t?
            #else
            var fa = posix_spawn_file_actions_t()
            var at = posix_spawnattr_t()
            #endif
            posix_spawn_file_actions_init(&fa)
            posix_spawnattr_init(&at)
            defer { posix_spawn_file_actions_destroy(&fa); posix_spawnattr_destroy(&at) }

            switch eingabe {
            case .keine: posix_spawn_file_actions_addopen(&fa, 0, "/dev/null", O_RDONLY, 0)
            case .daten: posix_spawn_file_actions_adddup2(&fa, ein[0], 0)
            case let .rohr(p):
                // schon geschlossen (zweiter Start mit demselben Rohr): kein Kind ohne Eingabe starten
                guard p.leseseite >= 0 else { throw DienstFehler.programm("Rohr schon vergeben") }
                posix_spawn_file_actions_adddup2(&fa, p.leseseite, 0)
            }
            switch ausgabe {
            case .erfassen: posix_spawn_file_actions_adddup2(&fa, aus[1], 1)
            case let .rohr(p):
                guard p.schreibseite >= 0 else { throw DienstFehler.programm("Rohr schon vergeben") }
                posix_spawn_file_actions_adddup2(&fa, p.schreibseite, 1)
            case .verwerfen: posix_spawn_file_actions_addopen(&fa, 1, "/dev/null", O_WRONLY, 0)
            }
            posix_spawn_file_actions_adddup2(&fa, fehler[1], 2)
            #if !canImport(Darwin)
            // Dritte Sicherung (glibc): alles ab 3 im Kind schliessen, atomar. Deckt Deskriptoren, die ein anderer
            // Thread zwischen der Liste oben und posix_spawn ohne CLOEXEC oeffnet (GitHub-CI: Leser erbte fd 62).
            if let ab = Self.schliessenAb { _ = ab(&fa, 3) }
            #endif

            var flags = Int32(POSIX_SPAWN_SETPGROUP) | Int32(POSIX_SPAWN_SETSIGMASK) | Int32(POSIX_SPAWN_SETSIGDEF)
            #if canImport(Darwin)
            flags |= Int32(POSIX_SPAWN_CLOEXEC_DEFAULT)
            #endif
            posix_spawnattr_setflags(&at, Int16(flags))
            posix_spawnattr_setpgroup(&at, 0)
            var leer = sigset_t()
            sigemptyset(&leer)
            posix_spawnattr_setsigmask(&at, &leer)
            var standard = sigset_t()
            sigemptyset(&standard)
            for s in [SIGTERM, SIGINT, SIGHUP, SIGQUIT, SIGPIPE, SIGCHLD, SIGUSR1, SIGUSR2, SIGALRM, SIGXFSZ] { sigaddset(&standard, s) }
            posix_spawnattr_setsigdefault(&at, &standard)

            let argv = ([programm] + argumente).map { strdup($0) } + [nil]
            let umgebung = ProcessInfo.processInfo.environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
            defer { for z in argv + umgebung { free(z) } }

            sperre.lock()
            if abgebrochen {
                vorherAbgebrochen = true
            } else {
                startfehler = posix_spawn(&kind, programm, &fa, &at, argv, umgebung)
                if startfehler == 0 { pid = kind }
            }
            sperre.unlock()
        }
        if vorherAbgebrochen || startfehler != 0 {
            if ein[1] >= 0 { close(ein[1]) }
            if aus[0] >= 0 { close(aus[0]) }
            if fehler[0] >= 0 { close(fehler[0]) }
        }
        if vorherAbgebrochen { return Ergebnis(status: -1, stdout: Data(), stderr: Data(), abgebrochen: true) }
        guard startfehler == 0 else {
            throw DienstFehler.programm("\(programm) startet nicht: \(String(cString: strerror(startfehler)))")
        }

        // Kind laeuft: Eingabe schreiben, Ausgaben lesen, auf das Ende warten
        let ende = Ende()
        let gruppe = DispatchGroup()
        let stdout = Puffer(), stderr = Puffer()
        func lies(_ fd: Int32, _ puffer: Puffer, _ kennung: Int) {
            gruppe.enter()
            Faden.starte("unterprozess-\(kennung)") {
                Self.lesen(fd, ende: ende) { puffer.anhaengen($0, kennung: kennung, zeile: zeile) }
                close(fd)
                puffer.ende(kennung: kennung, zeile: zeile)
                gruppe.leave()
            }
        }
        if aus[0] >= 0 { lies(aus[0], stdout, 1) }
        lies(fehler[0], stderr, 2)
        if case let .daten(d) = eingabe {
            let fd = ein[1]
            Faden.starte("unterprozess-0") {
                d.withUnsafeBytes { b in
                    var pos = 0
                    while pos < b.count {
                        let n = write(fd, b.baseAddress! + pos, b.count - pos)
                        if n > 0 { pos += n } else if n < 0, errno == EINTR { continue } else { break }
                    }
                }
                close(fd)
            }
        }

        let status = einsammeln(kind)
        ende.setze()
        gruppe.wait()
        let ab = sperre.withLock { abgebrochen }
        return Ergebnis(status: status, stdout: stdout.alles, stderr: stderr.alles, abgebrochen: ab)
    }

    /// Wartet auf das Ende des Kindes und sammelt es ein. Status wie Foundation `terminationStatus`: Exit-Code oder
    /// Nummer des Signals.
    private func einsammeln(_ kind: pid_t) -> Int32 {
        var st: Int32 = 0
        while true {
            let r = waitpid(kind, &st, 0)
            if r == kind { break }
            if r < 0, errno == EINTR { continue }
            st = 0x7f00 // nicht mehr da: als Fehler 127 werten
            break
        }
        sperre.withLock { pid = 0 }
        let signal = st & 0x7f
        return signal == 0 ? (st >> 8) & 0xff : signal
    }

    /// Pipe mit `FD_CLOEXEC` auf beiden Seiten (Aufruf nur unter `startsperre`).
    fileprivate static func rohrpaar() throws -> [Int32] {
        var fds: [Int32] = [-1, -1]
        guard pipe(&fds) == 0 else { throw DienstFehler.programm("pipe: \(String(cString: strerror(errno)))") }
        for fd in fds { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
        return fds
    }

    /// Linux, zweite Sicherung: jeder offene Deskriptor ab 3 bekommt `FD_CLOEXEC` (Dateien, Sockets, was Foundation
    /// oeffnet). Die Seiten, die ein Kind bekommen soll, gehen per dup2 auf 0 bis 2 und bleiben dort offen. Liste aus
    /// `/proc/self/fd` mit opendir/readdir (nicht Foundation: das liest /proc unter Linux falsch, Server-Sitzung 83);
    /// geht das nicht, alle Nummern bis zur Grenze. Unter macOS erledigt das `POSIX_SPAWN_CLOEXEC_DEFAULT`.
    #if !canImport(Darwin)
    typealias SchliessenAbFunktion = @convention(c) (UnsafeMutablePointer<posix_spawn_file_actions_t>?, Int32) -> Int32
    /// `posix_spawn_file_actions_addclosefrom_np` (glibc ab 2.34), zur Laufzeit gesucht: musl (statische Release-Binaries)
    /// hat es nicht, dort bleibt es bei `fremdeDeskriptorenSchliessenBeimStart`.
    static let schliessenAb: SchliessenAbFunktion? = {
        guard let f = dlsym(nil, "posix_spawn_file_actions_addclosefrom_np") else { return nil }
        return unsafeBitCast(f, to: SchliessenAbFunktion.self)
    }()
    #endif

    static func fremdeDeskriptorenSchliessenBeimStart() {
        #if os(Linux)
        func markiere(_ fd: Int32) {
            let f = fcntl(fd, F_GETFD)
            if f >= 0, f & FD_CLOEXEC == 0 { _ = fcntl(fd, F_SETFD, f | FD_CLOEXEC) }
        }
        if let d = opendir("/proc/self/fd") {
            let eigen = dirfd(d)
            while let e = readdir(d) {
                let name = withUnsafeBytes(of: e.pointee.d_name) { b in String(decoding: b.prefix { $0 != 0 }, as: UTF8.self) }
                if let fd = Int32(name), fd > 2, fd != eigen { markiere(fd) }
            }
            closedir(d)
        } else {
            let grenze = min(Int32(clamping: sysconf(Int32(_SC_OPEN_MAX))), 65_536)
            for fd in 3..<max(3, grenze) { markiere(fd) }
        }
        #endif
    }

    /// Bis EOF lesen; ist das Kind beendet, hoechstens noch `nachlauf` Sekunden (ein Enkel kann die Pipe geerbt
    /// haben und offen halten).
    private static func lesen(_ fd: Int32, ende: Ende, _ daten: (Data) -> Void) {
        var puffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let r = poll(&p, 1, 200)
            if r < 0, errno == EINTR { continue }
            if r == 0 {
                if let t = ende.zeit, Date().timeIntervalSince(t) > nachlauf { return }
                continue
            }
            let n = puffer.withUnsafeMutableBytes { read(fd, $0.baseAddress!, $0.count) }
            if n > 0 { daten(Data(puffer[0..<n])); continue }
            if n < 0, errno == EINTR || errno == EAGAIN { continue }
            return
        }
    }

    /// Zeitpunkt, zu dem das Kind eingesammelt wurde.
    private final class Ende: @unchecked Sendable {
        private let sperre = NSLock()
        private var t: Date?
        func setze() { sperre.withLock { t = Date() } }
        var zeit: Date? { sperre.withLock { t } }
    }

    /// Volle Ausgabe (gekappt auf 1 MiB, damit eine gespraechige Ausgabe nicht den Speicher fuellt)
    /// und der Rest der letzten Zeile.
    private final class Puffer: @unchecked Sendable {
        private let sperre = NSLock()
        private var daten = Data()
        private var rest = Data()
        static let hoechstens = 1 << 20

        func anhaengen(_ d: Data, kennung: Int, zeile: (@Sendable (Int, String) -> Void)?) {
            sperre.lock()
            if daten.count < Self.hoechstens { daten.append(d.prefix(Self.hoechstens - daten.count)) }
            var zeilen: [String] = []
            if zeile != nil {
                rest.append(d)
                while let i = rest.firstIndex(where: { $0 == 10 || $0 == 13 }) {
                    let z = rest[rest.startIndex..<i]
                    if !z.isEmpty { zeilen.append(String(decoding: z, as: UTF8.self)) }
                    rest = Data(rest[rest.index(after: i)...])
                }
                if rest.count > 64 * 1024 { rest.removeAll() }
            }
            sperre.unlock()
            for z in zeilen { zeile?(kennung, z) }
        }

        func ende(kennung: Int, zeile: (@Sendable (Int, String) -> Void)?) {
            sperre.lock()
            let z = rest.isEmpty ? nil : String(decoding: rest, as: UTF8.self)
            rest.removeAll()
            sperre.unlock()
            if let z { zeile?(kennung, z) }
        }

        var alles: Data { sperre.lock(); defer { sperre.unlock() }; return daten }
    }

    /// Programm im PATH suchen.
    static func suchen(_ name: String) -> String? {
        if name.contains("/") { return FileManager.default.isExecutableFile(atPath: name) ? name : nil }
        let pfad = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"
        let orte = pfad.split(separator: ":").map(String.init) + ["/opt/homebrew/bin", "/usr/local/bin"]
        return orte.map { $0 + "/" + name }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }
}

enum DienstFehler: Error, CustomStringConvertible, Equatable {
    case programm(String)
    case verbindung(String)
    case server(status: Int, String)
    case auftrag(String)
    /// Der Server hat den Auftrag entzogen (409/404 beim Melden): nichts mehr melden.
    case entzogen(String)
    /// Selbstpruefung des Ergebnisses mit Befund (`ergebnis_unstimmig`): das Ergebnis bleibt als `.teil` liegen.
    case pruefung(Meldung)
    /// Das Original ist am Server weg (`404` beim Laden, Server-Sitzung 41: geloescht oder nach dem Einlesen nicht
    /// mehr da): der Auftrag endet als `fehler` mit `datei_fehlt`, die Reste im Arbeitsordner gehen.
    case quelleFehlt(Meldung)

    /// Fehler eines Ladevorgangs mit `curl -f`: 404 heisst, das Original ist weg; sonst Verbindung. Ein `503
    /// datei_in_bewegung` (Datei verschoben, Einlesen steht aus) wartet curl mit `--retry` nach `Retry-After` ab.
    static func beimLaden(_ was: String, datei: String, _ e: Unterprozess.Ergebnis) -> DienstFehler {
        if e.status == 22, e.fehlertext.contains("error: 404") {
            return .quelleFehlt(Meldung("datei_fehlt", ["datei_id": .text(datei)]))
        }
        return .verbindung("\(was): \(e.fehlertext)")
    }

    var description: String {
        switch self {
        case let .pruefung(m), let .quelleFehlt(m): m.text
        case let .programm(m), let .verbindung(m), let .auftrag(m), let .entzogen(m): m
        case let .server(status, m): "Server \(status): \(m)"
        }
    }
}
