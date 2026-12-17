import ArgumentParser
import Foundation

/// `cinevia-umwandler dienen`: als Dienst Auftraege vom Server holen und abarbeiten.
struct Dienen: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "dienen",
        abstract: "Auftraege vom Server abholen und ausfuehren (glaetten auf macOS, ton_umwandeln mit ffmpeg).",
        discussion: """
            Das Token braucht die Rechte lesen, abspielen und umwandeln. Mit --quelle-mount liest der \
            Umwandler das Original ueber den Mount und schreibt das Ergebnis daneben (<Name>.eac3.mkv, \
            <Name>.60p.mp4); sonst laedt er es vom Server und das Ergebnis wieder hoch.
            """
    )

    @Option(help: "Adresse des Servers, z. B. https://pi.local:48443") var server: String
    @Option(help: "Token (mh1_...).") var token: String?
    @Option(help: "Datei mit dem Token (statt --token, haelt es aus der Prozessliste).") var tokenDatei: String?
    @Option(help: "SHA-256 des Server-Schluessels (schluessel_fingerabdruck aus GET /api/v1/server); ohne: Zertifikat wie vom System geprueft.")
    var schluessel: String?
    @Option(help: "Wo die Quelle eingehaengt ist: <pfad> fuer alle Quellen oder qu-...=<pfad>; mehrfach moeglich.")
    var quelleMount: [String] = []
    @Option(help: "Ordner fuer heruntergeladene Originale und Ergebnisse vor dem Hochladen.") var arbeitsordner: String?
    @Option(help: "ffmpeg (Pfad oder Name im PATH).") var ffmpeg: String?
    @Option(help: "curl (Pfad oder Name im PATH).") var curl: String = "curl"
    @Option(help: "Frist in Sekunden, die der Server nach jeder Meldung wartet.") var frist: Int = 600
    @Option(help: "Unter so viel freiem Platz (GB) im Arbeitsordner oder auf einem Mount nichts abholen (platz_knapp).")
    var platzMindestens: Double = 20
    @Option(help: "Log in diese Datei (mit Zeitstempel) statt auf stdout; wird bei --log-groesse MB nach <datei>.1 gedreht.")
    var log: String?
    @Option(help: "Groesse des Logs in MB, ab der gedreht wird (eine alte Datei bleibt).") var logGroesse: Int = 10
    @Option(help: "Abschnitte eines video_umwandeln, die gleichzeitig rechnen (Standard: Kerne/2, am Pi 5: 2).")
    var parallel: Int = Werkzeuge.parallelStandard
    @Option(help: "Fertige Begleitton-Tondatei (.mka.teil), die ein Begleitton-Auftrag mit passendem Plan uebernimmt und nur neu prueft (mehrfach moeglich; Dateien im Arbeitsordner werden ohnehin gefunden).")
    var tondatei: [String] = []
    @Flag(help: "Nur einen Auftrag (oder einen leeren Abholversuch), dann Ende.") var einmal = false

    func run() async throws {
        let geheimnis: String
        if let token { geheimnis = token } else if let tokenDatei {
            geheimnis = try String(contentsOfFile: tokenDatei, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        } else { throw ValidationError("--token oder --token-datei fehlt") }
        guard geheimnis.allSatisfy({ $0.isLetter || $0.isNumber || "_-.~+/=".contains($0) }) else {
            throw ValidationError("Token enthaelt unerwartete Zeichen")
        }
        guard let curl = Unterprozess.suchen(curl) else { throw ValidationError("curl nicht gefunden") }
        guard (60...86_400).contains(frist) else { throw ValidationError("--frist 60 bis 86400") }
        guard (0...100_000).contains(platzMindestens) else { throw ValidationError("--platz-mindestens 0 bis 100000 (GB)") }
        guard (1...16).contains(parallel) else { throw ValidationError("--parallel 1 bis 16") }
        guard (1...10_000).contains(logGroesse) else { throw ValidationError("--log-groesse 1 bis 10000 (MB)") }
        let schreiber = try Logschreiber(datei: log, hoechstens: Int64(logGroesse) * 1_000_000,
                                         zeitstempel: log != nil || ProcessInfo.processInfo.environment["JOURNAL_STREAM"] == nil)
        let ordner = arbeitsordner ?? FileManager.default.temporaryDirectory.appendingPathComponent("umwandler").path
        try FileManager.default.createDirectory(atPath: ordner, withIntermediateDirectories: true)
        let mounts = try Mounts(quelleMount)
        for p in [mounts.alle].compactMap({ $0 }) + mounts.je.values where !FileManager.default.fileExists(atPath: p) {
            throw ValidationError("Mount \(p) gibt es nicht")
        }
        var dienst = Dienst(server: Serververbindung(basis: server, token: geheimnis, schluessel: schluessel, curl: curl, arbeitsordner: ordner),
                            ausfuehrer: Werkzeuge.ermitteln(ffmpeg: ffmpeg, parallel: parallel), mounts: mounts, frist: frist,
                            platzMindestens: Int64(platzMindestens * 1e9),
                            protokoll: { m in schreiber.schreibe(m) })
        // ffmpeg fehlt: weiterlaufen und nachsehen, ob es inzwischen installiert ist (nicht bei --einmal)
        dienst.tondateien = tondatei.map { URL(fileURLWithPath: $0).standardizedFileURL.path }
        if !einmal { dienst.neuErmitteln = { [ffmpeg, parallel] in Werkzeuge.ermitteln(ffmpeg: ffmpeg, parallel: parallel) } }
        let laufend = dienst
        // SIGINT/SIGTERM: laufende Arbeit abbrechen (Prozesse beenden, .teil loeschen), dann Ende.
        let arbeit = Task { try await laufend.lauf(einmal: einmal) }
        var quellen: [DispatchSourceSignal] = []
        for s in [SIGINT, SIGTERM] {
            signal(s, SIG_IGN)
            let q = DispatchSource.makeSignalSource(signal: s, queue: .main)
            q.setEventHandler { arbeit.cancel() }
            q.resume()
            quellen.append(q)
        }
        defer { quellen.forEach { $0.cancel() } }
        try await arbeit.value
    }
}

/// Zeilen des Dienstes: auf stdout (unter systemd ohne eigenen Zeitstempel, journald setzt ihn) oder in
/// eine Datei, die ab `hoechstens` Bytes nach `<datei>.1` gedreht wird (Server-Sitzung 20: am Pi lief der
/// Umwandler mit `> /tmp/cinevia-umwandler.log`, ohne Zeit und ohne Grenze).
final class Logschreiber: @unchecked Sendable {
    private let sperre = NSLock()
    private let datei: String?
    private let hoechstens: Int64
    private let zeitstempel: Bool
    private var griff: FileHandle?
    private var groesse: Int64 = 0

    init(datei: String?, hoechstens: Int64, zeitstempel: Bool) throws {
        self.datei = datei; self.hoechstens = hoechstens; self.zeitstempel = zeitstempel
        if let datei { try oeffnen(datei) }
    }

    private func oeffnen(_ d: String) throws {
        if !FileManager.default.fileExists(atPath: d) { FileManager.default.createFile(atPath: d, contents: nil) }
        guard let g = FileHandle(forWritingAtPath: d) else { throw DienstFehler.programm("Log \(d) nicht schreibbar") }
        groesse = Int64(g.seekToEndOfFile())
        griff = g
    }

    static func zeit(_ d: Date = Date()) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: d)
    }

    func schreibe(_ zeile: String) {
        let text = (zeitstempel ? Self.zeit() + " " : "") + zeile + "\n"
        sperre.lock(); defer { sperre.unlock() }
        guard let datei, let g = griff else { print(text, terminator: ""); fflush(nil); return }   // nil: alle Stroeme, ohne `stdout` (Glibc, Swift 6)
        let b = Data(text.utf8)
        if groesse + Int64(b.count) > hoechstens, groesse > 0 {
            try? g.close()
            try? FileManager.default.removeItem(atPath: datei + ".1")
            try? FileManager.default.moveItem(atPath: datei, toPath: datei + ".1")
            griff = nil
            try? oeffnen(datei)
        }
        griff?.write(b)
        groesse += Int64(b.count)
    }
}
