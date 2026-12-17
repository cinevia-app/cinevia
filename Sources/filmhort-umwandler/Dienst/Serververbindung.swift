import FilmhortProtokoll
import Foundation

/// REST-Aufrufe an den Server ueber curl als externes Programm: TLS mit Pinning des
/// Schluessels (`--pinnedpubkey`, derselbe Wert wie `schluessel_fingerabdruck` in `GET /server`),
/// grosse Dateien als Strom, ohne FoundationNetworking. Das Token geht ueber stdin an curl
/// (`-K -`), nicht in die Prozessliste.
struct Serververbindung: Sendable {
    /// z. B. `https://pi.local:48443`, ohne `/api/v1`.
    var basis: String
    var token: String
    /// SHA-256 des Schluessels (Base64). Ohne: Zertifikatspruefung des Systems.
    var schluessel: String?
    var curl: String
    /// Fuer Koerper und Antworten.
    var arbeitsordner: String
    /// Herunterladen und Bereiche laden bei voruebergehenden Fehlern wiederholen (Server-Sitzung 47, Pipeline 29991:
    /// der Server startete genau waehrend des Herunterladens neu, und der Auftrag endete als `fehler`, obwohl das
    /// Melden daneben weiterlief). Der Dienst setzt sie mit seiner Pause und Frist; ohne: ein Versuch wie bisher.
    var wiederholung: Wiederholung?

    struct Wiederholung: Sendable {
        var pause: Double
        var hoechstens: Double
        /// Sekunden ab dem ersten Versuch; danach vergibt der Server den Auftrag ohnehin neu.
        var frist: Double
        var protokoll: @Sendable (String) -> Void
    }

    /// `arbeit` wiederholen, solange der Fehler voruebergehend ist (keine Verbindung, 5xx, 429) und die Frist reicht,
    /// mit wachsender Pause. Dasselbe fuer Melden, Hochladen und Herunterladen.
    static func wiederholt<T: Sendable>(_ w: Wiederholung, _ was: String, _ arbeit: @Sendable () async throws -> T) async throws -> T {
        let beginn = Date()
        var warte = w.pause
        while true {
            do { return try await arbeit() } catch where Dienst.voruebergehend(error) && Date().timeIntervalSince(beginn) + warte < w.frist {
                w.protokoll("\(was): \(error); neuer Versuch in \(Int(warte)) s")
                try await Task.sleep(nanoseconds: UInt64(warte * 1e9))
                warte = min(warte * 2, w.hoechstens)
            }
        }
    }

    /// Mit `wiederholung` wiederholt, sonst einmal.
    func wiederholt<T: Sendable>(_ was: String, _ arbeit: @Sendable () async throws -> T) async throws -> T {
        guard let w = wiederholung else { return try await arbeit() }
        return try await Self.wiederholt(w, was, arbeit)
    }

    static let api = "/api/v1"

    struct Antwort: Sendable {
        var status: Int
        var daten: Data

        /// `detail` aus Problem Details, sonst der Text.
        var detail: String {
            if let f = try? Protokoll.decoder.decode(Fehler.self, from: daten), let d = f.detail { return d }
            return String(decoding: daten.prefix(500), as: UTF8.self)
        }
    }

    init(basis: String, token: String, schluessel: String? = nil, curl: String, arbeitsordner: String) {
        var b = basis
        while b.hasSuffix("/") { b.removeLast() }
        if b.hasSuffix(Self.api) { b.removeLast(Self.api.count) }
        self.basis = b
        self.token = token
        self.schluessel = schluessel
        self.curl = curl
        self.arbeitsordner = arbeitsordner
    }

    func url(_ pfad: String) -> String { basis + Self.api + pfad }

    /// Gemeinsame Argumente; die Kopfzeile mit dem Token kommt ueber `konfig` auf stdin.
    var grundargumente: [String] {
        var a = ["-sS", "--http1.1", "-K", "-", "--connect-timeout", "15"]
        if let s = schluessel { a += ["-k", "--pinnedpubkey", "sha256//" + s] }
        return a
    }

    var konfig: Data { Data("header = \"Authorization: Bearer \(token)\"\n".utf8) }

    private func tempDatei(_ art: String) -> String {
        arbeitsordner + "/.\(art)-\(UUID().uuidString)"
    }

    /// Einfache Anfrage mit JSON-Koerper (oder ohne). `maxZeit` in Sekunden.
    func anfrage(_ methode: String, _ pfad: String, json: Data? = nil, maxZeit: Int = 60) async throws -> Antwort {
        let antwort = tempDatei("antwort")
        defer { try? FileManager.default.removeItem(atPath: antwort) }
        var a = grundargumente + ["-X", methode, "-o", antwort, "-w", "%{http_code}", "--max-time", String(maxZeit)]
        var koerper: String?
        if let json {
            let k = tempDatei("koerper")
            try json.write(to: URL(fileURLWithPath: k))
            koerper = k
            a += ["-H", "content-type: application/json", "--data-binary", "@" + k]
        }
        defer { if let koerper { try? FileManager.default.removeItem(atPath: koerper) } }
        a.append(url(pfad))
        return try await ausfuehren(a, antwort: antwort)
    }

    func json<T: Decodable, K: Encodable>(_ typ: T.Type, _ methode: String, _ pfad: String, _ koerper: K,
                                          maxZeit: Int = 60) async throws -> T {
        try await json(typ, methode, pfad, daten: try Protokoll.encoder.encode(koerper), maxZeit: maxZeit)
    }

    func json<T: Decodable>(_ typ: T.Type, _ methode: String, _ pfad: String, daten: Data? = nil, maxZeit: Int = 60) async throws -> T {
        let a = try await anfrage(methode, pfad, json: daten, maxZeit: maxZeit)
        guard (200..<300).contains(a.status) else { throw DienstFehler.server(status: a.status, a.detail) }
        do { return try Protokoll.decoder.decode(typ, from: a.daten) } catch {
            throw DienstFehler.server(status: a.status, "Antwort unlesbar: \(error)")
        }
    }

    /// Datei hochladen (`PUT`, als Strom von der Platte).
    func hochladen(_ pfad: String, datei: String, typ: String? = nil) async throws -> Antwort {
        let antwort = tempDatei("antwort")
        defer { try? FileManager.default.removeItem(atPath: antwort) }
        let a = grundargumente + ["-T", datei, "-H", "Expect:"] + (typ.map { ["-H", "Content-Type: " + $0] } ?? [])
            + ["-o", antwort, "-w", "%{http_code}", url(pfad)]
        return try await ausfuehren(a, antwort: antwort)
    }

    /// Datei herunterladen; eine angefangene Datei wird fortgesetzt (`-C -`).
    func herunterladen(_ pfad: String, nach ziel: String, groesse: Int64?) async throws {
        try await wiederholt("Herunterladen \(pfad)") { try await herunterladenEinmal(pfad, nach: ziel, groesse: groesse) }
    }

    private func herunterladenEinmal(_ pfad: String, nach ziel: String, groesse: Int64?) async throws {
        if let g = groesse, let ist = (try? FileManager.default.attributesOfItem(atPath: ziel))?[.size] as? Int64, ist == g { return }
        let a = grundargumente + ["-f", "-C", "-", "--retry", "3", "-o", ziel, url(pfad)]
        let e = try await Unterprozess(curl, a).lauf(eingabe: .daten(konfig))
        try Task.checkCancellation()
        guard e.status == 0 else { throw DienstFehler.beimLaden("Herunterladen \(pfad)", datei: Self.dateiAus(pfad), e) }
    }

    /// Byte-Bereich `von..<bis` nach `ziel` (erst `.teil`, dann umbenannt); liegt er schon vollstaendig da, nichts.
    func bereichLaden(_ pfad: String, von: Int, bis: Int, nach ziel: String) async throws {
        try await wiederholt("Laden \(pfad) \(von)-\(bis - 1)") { try await bereichLadenEinmal(pfad, von: von, bis: bis, nach: ziel) }
    }

    private func bereichLadenEinmal(_ pfad: String, von: Int, bis: Int, nach ziel: String) async throws {
        if let ist = (try? FileManager.default.attributesOfItem(atPath: ziel))?[.size] as? Int, ist == bis - von { return }
        let teil = ziel + ".teil"
        let a = grundargumente + ["-f", "--retry", "3", "-r", "\(von)-\(bis - 1)", "-o", teil, url(pfad)]
        let e = try await Unterprozess(curl, a).lauf(eingabe: .daten(konfig))
        try Task.checkCancellation()
        guard e.status == 0 else { throw DienstFehler.beimLaden("Laden \(pfad) \(von)-\(bis - 1)", datei: Self.dateiAus(pfad), e) }
        let ist = (try? FileManager.default.attributesOfItem(atPath: teil))?[.size] as? Int ?? 0
        guard ist == bis - von else { throw DienstFehler.verbindung("Laden \(pfad): \(ist) statt \(bis - von) Bytes") }
        try? FileManager.default.removeItem(atPath: ziel)
        try FileManager.default.moveItem(atPath: teil, toPath: ziel)
    }

    /// `dat-<n>` aus `/dateien/dat-<n>/...`.
    static func dateiAus(_ pfad: String) -> String {
        pfad.split(separator: "/").first { $0.hasPrefix("dat-") }.map(String.init) ?? pfad
    }

    /// curl, das `pfad` nach stdout schreibt (fuer ffmpeg `-i pipe:0`); Aufrufer startet ihn.
    func strom(_ pfad: String) -> Unterprozess {
        Unterprozess(curl, grundargumente + ["-f", url(pfad)])
    }

    private func ausfuehren(_ argumente: [String], antwort: String) async throws -> Antwort {
        let e = try await Unterprozess(curl, argumente).lauf(eingabe: .daten(konfig))
        try Task.checkCancellation()
        guard e.status == 0, let status = Int(String(decoding: e.stdout, as: UTF8.self)), status > 0 else {
            throw DienstFehler.verbindung("curl \(e.status): \(e.fehlertext)")
        }
        let daten = (try? Data(contentsOf: URL(fileURLWithPath: antwort))) ?? Data()
        return Antwort(status: status, daten: daten)
    }
}
