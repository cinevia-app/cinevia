import FilmhortMCP
import FilmhortProtokoll
import Foundation
import SocketHTTP
import Testing
@testable import filmhort_umwandler

private let ffmpeg = Unterprozess.suchen("ffmpeg")
private let ffprobe = Unterprozess.suchen("ffprobe")
private let curl = Unterprozess.suchen("curl")!

/// Schein-Server: ein Auftrag, eine Datei, zeichnet Abholungen, Meldungen und Ergebnisse auf.
final class Attrappe: @unchecked Sendable {
    let sperre = NSLock()
    let token = "mh1_attrappe"
    var auftrag: Auftrag?
    /// Der zuletzt abgeholte Auftrag (vorschaubild: Antwort auf das Bild).
    var vergeben: Auftrag?
    var datei: Datei
    var original: Data
    /// Wurzel der Quelle "am Server" (fuer den Verweis; im Test derselbe Ordner wie der Mount).
    var quellwurzel: String?
    var abholungen: [[String: Any]] = []
    var meldungen: [AuftragMeldung] = []
    var verweis: String?
    var hochgeladen: Data?
    var streamAbrufe = 0
    /// Ab dieser Meldung (laeuft) 409: der Server entzieht den Auftrag.
    var entziehenAb: Int?
    var anfragen: [String] = []
    /// `GET /dateien/{id}/titelstrom` (video_umwandeln): Inhalt, abgerufene Bereiche, Rueckruf je Abruf.
    var titelstrom = Data()
    /// Einmal nach der Antwort auf `GET /dateien/{id}` (vor dem Herunterladen): der Test haelt dort den Server an.
    var nachDatei: (@Sendable () -> Void)?
    var bereiche: [String] = []
    var beiTitelstrom: (@Sendable (Int) -> Void)?
    /// Statt des Bereichs eine andere Antwort fuer Abruf n (503 waehrend einer Bewegung, 404 nach dem Loeschen).
    var titelstromAnders: (@Sendable (Int) -> HTTPAntwort?)?
    /// `GET /auftraege/{id}` (Aufraeumen des Arbeitsordners): Stand je Auftrag, fehlt = 404.
    var stati: [String: AuftragStatus] = [:]
    /// `GET /auftraege/{id}`: angenommenes Ergebnis je Auftrag; `PUT .../fortschritt`: 409 fuer diese (anderer Umwandler).
    var ergebnisse: [String: String] = [:]
    /// `PUT .../ergebnis`: statt Annehmen diese Antwort (Server-Sitzung 85: Ziel nicht beschreibbar).
    var ergebnisAntwort: HTTPAntwort?
    var fremd: Set<String> = []
    /// `untertitel_erkennen`: Zeitplan (`?format=bilder`), so oft vorher 503 (Spur wird gelesen); Bilder sind `bild-<nummer>`.
    var zeitplan: UntertitelBilder?
    var zeitplan503 = 0
    var bilder: [String] = []

    init(auftrag: Auftrag, datei: Datei, original: Data) {
        self.auftrag = auftrag; self.datei = datei; self.original = original
        stati[auftrag.id] = .wartet   // offen: das Aufraeumen des Arbeitsordners laesst ihn liegen
    }

    func mit<T>(_ f: () -> T) -> T { sperre.lock(); defer { sperre.unlock() }; return f() }

    static func json<T: Encodable>(_ status: Int, _ w: T) -> HTTPAntwort {
        HTTPAntwort(status: status, kopf: [("Content-Type", "application/json")], inhalt: .daten(try! Protokoll.encoder.encode(w)))
    }

    static func problem(_ status: Int, _ detail: String) -> HTTPAntwort {
        json(status, Fehler(status: status, code: "x", detail: detail))
    }

    func behandle(_ a: HTTPAnfrage) async -> HTTPAntwort {
        mit { anfragen.append("\(a.methode) \(a.pfad)") }
        guard a.kopf["authorization"] == "Bearer \(token)" else { return Self.problem(401, "Token fehlt") }
        switch (a.methode, a.pfad.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? a.pfad) {
        case ("POST", "/api/v1/auftraege/abholen"):
            return mit {
                let o = (try? JSONSerialization.jsonObject(with: a.koerper)) as? [String: Any] ?? [:]
                abholungen.append(o)
                // wie der Server: ohne Arten nichts vergeben (Umwandler ohne Werkzeug, Server-Sitzung 33)
                if ((o["kann"] as? [String: Any])?["arten"] as? [Any])?.isEmpty == true { return HTTPAntwort(status: 204) }
                guard let x = auftrag else { return HTTPAntwort(status: 204) }
                auftrag = nil
                vergeben = x
                return Self.json(200, x)
            }
        case ("GET", "/api/v1/dateien/\(datei.id)"):
            let danach: (@Sendable () -> Void)? = mit { defer { nachDatei = nil }; return nachDatei }
            danach?()   // schliesst nur den Lauscher; diese Antwort geht noch hinaus
            return Self.json(200, datei)
        case ("GET", let p) where p.hasPrefix("/api/v1/dateien/\(datei.id)/untertitel/"):
            return mit {
                if p.contains("/bilder/") {
                    bilder.append(a.pfad)
                    return HTTPAntwort(status: 200, kopf: [("Content-Type", "image/png")], inhalt: .daten(Data("bild-\(p.split(separator: "/").last ?? "")".utf8)))
                }
                if zeitplan503 > 0 { zeitplan503 -= 1; return Self.problem(503, "wird gelesen") }
                guard let zeitplan else { return Self.problem(404, "keine Spur") }
                return Self.json(200, zeitplan)
            }
        case ("GET", "/api/v1/dateien/\(datei.id)/stream"):
            return mit { streamAbrufe += 1; return HTTPAntwort(status: 200, inhalt: .daten(original)) }
        case ("GET", "/api/v1/dateien/\(datei.id)/titelstrom"):
            let (daten, n, r): (Data, Int, (@Sendable (Int) -> Void)?) = mit { bereiche.append(a.kopf["range"] ?? ""); return (titelstrom, bereiche.count, beiTitelstrom) }
            r?(n)
            if let anders = mit({ titelstromAnders })?(n) { return anders }
            guard let b = a.kopf["range"], b.hasPrefix("bytes="), case let t = b.dropFirst(6).split(separator: "-"), t.count == 2,
                  let von = Int(t[0]), let bis = Int(t[1]), von <= bis, bis < daten.count else { return HTTPAntwort(status: 200, inhalt: .daten(daten)) }
            return HTTPAntwort(status: 206, kopf: [("Content-Range", "bytes \(von)-\(bis)/\(daten.count)")], inhalt: .daten(daten.subdata(in: von..<(bis + 1))))
        case ("GET", let p) where p.hasPrefix("/api/v1/auftraege/auf-"):
            let id = String(p.dropFirst("/api/v1/auftraege/".count))
            guard let st = mit({ stati[id] }) else { return Self.problem(404, "\(id) gibt es nicht") }
            var x = Auftrag(id: id, art: "x", status: st, angelegtAm: "2026-11-08T12:00:00Z")
            x.ergebnisDateiId = mit { ergebnisse[id] }
            return Self.json(200, x)
        case ("PUT", let p) where p.hasSuffix("/fortschritt"):
            guard let m = try? Protokoll.decoder.decode(AuftragMeldung.self, from: a.koerper) else { return Self.problem(400, "Meldung unlesbar") }
            if mit({ fremd.contains(where: { p.contains("/" + $0 + "/") }) }) { return Self.problem(409, "anderem Umwandler zugeteilt") }
            return mit {
                meldungen.append(m)
                if let ab = entziehenAb, meldungen.filter({ $0.status == .laeuft }).count >= ab { return Self.problem(409, "auf-1 ist abgebrochen; neu abholen") }
                return Self.json(200, Auftrag(id: "auf-1", art: "x", status: m.status, angelegtAm: "2026-11-08T12:00:00Z"))
            }
        case ("PUT", let p) where p.hasSuffix("/ergebnis"):
            if let anders = mit({ ergebnisAntwort }) { return anders }
            let ergebnis = Datei(id: "dat-2", titelId: "tit-1", art: .mkv, rolle: .umwandlung, speicherorte: [], technik: Technik(container: .mkv))
            if a.kopf["content-type"]?.hasPrefix("application/json") == true {
                guard let o = try? JSONSerialization.jsonObject(with: a.koerper) as? [String: Any], let pfad = o["pfad"] as? String,
                      let w = quellwurzel else { return Self.problem(400, "Verweis unlesbar") }
                do { try FileManager.default.moveItem(atPath: w + "/" + pfad + ".teil", toPath: w + "/" + pfad) } catch {
                    return Self.problem(400, "\(pfad).teil liegt nicht in der Quelle")
                }
                mit { verweis = pfad }
            } else if a.kopf["content-type"]?.hasPrefix("image/jpeg") == true {
                // vorschaubild: der Server schliesst den Auftrag ab und antwortet mit ihm
                let fertig: Auftrag? = mit {
                    hochgeladen = a.koerper
                    vergeben?.status = .fertig
                    vergeben?.meldung = "Vorschaubild"
                    return vergeben
                }
                guard let fertig else { return Self.problem(404, "kein Auftrag") }
                return Self.json(201, fertig)
            } else if a.kopf["content-type"]?.hasPrefix("text/vtt") == true {
                // untertitel_erkennen: wie das Vorschaubild schliesst das Ergebnis den Auftrag ab
                let fertig: Auftrag? = mit {
                    hochgeladen = a.koerper
                    vergeben?.status = .fertig
                    vergeben?.meldung = "Untertitel erkannt: Film (2020).de.ocr.vtt"
                    return vergeben
                }
                guard let fertig else { return Self.problem(404, "kein Auftrag") }
                return Self.json(201, fertig)
            } else {
                mit { hochgeladen = a.koerper }
            }
            return Self.json(201, ergebnis)
        default:
            return Self.problem(404, "\(a.methode) \(a.pfad)")
        }
    }
}

/// Ausfuehrer fuer glaetten ohne VideoToolbox: schreibt eine kleine Datei, meldet Fortschritt und
/// wartet, bis er abgebrochen wird (wenn `haengen`).
struct Schein: Ausfuehrer {
    var haengen = false
    /// So lange rechnen (Sekunden), mit Fortschritt alle 0,1 s (Serverneustart waehrenddessen).
    var dauer = 0.0
    /// Befund der Selbstpruefung nach dem Schreiben (wie video_umwandeln).
    var befund: Meldung?
    let beendet = Merker()
    /// Der erste Fortschritt ist gemeldet (fuer einen Meldetakt nach Ereignis statt nach Uhr).
    let fortgeschritten = Merker()
    var faehigkeiten: Koennen { Koennen(arten: [.glaetten], video: [.hevc], audio: []) }
    func brauchtDatei(_ art: AuftragArt) -> Bool { true }
    func ausfuehren(_ a: Arbeit, fortschritt: @escaping @Sendable (Double, String) -> Void) async throws {
        guard case let .datei(e) = a.eingabe, FileManager.default.fileExists(atPath: e) else { throw DienstFehler.auftrag("Eingabe fehlt") }
        try Data("geglaettet".utf8).write(to: URL(fileURLWithPath: a.ausgabe))
        fortschritt(0.5, "Bild 12 von 24")
        fortgeschritten.setze()
        if let befund { throw DienstFehler.pruefung(befund) }
        var t = 0.0
        while t < dauer { try await Task.sleep(nanoseconds: 100_000_000); t += 0.1; fortschritt(0.5 + 0.4 * t / dauer, "rechne") }
        do {
            if haengen { try await Task.sleep(nanoseconds: 60_000_000_000) }
        } catch {
            beendet.setze()
            throw error
        }
    }
}

final class Merkliste: @unchecked Sendable {
    private let s = NSLock()
    private var w: [String] = []
    func dazu(_ x: String) { s.lock(); w.append(x); s.unlock() }
    var alle: [String] { s.lock(); defer { s.unlock() }; return w }
}

final class Merker: @unchecked Sendable {
    private let s = NSLock()
    private var w = false
    func setze() { s.lock(); w = true; s.unlock() }
    var wert: Bool { s.lock(); defer { s.unlock() }; return w }
}

@Suite("Umwandler: dienen gegen einen Schein-Server", .serialized, .timeLimit(.minutes(3)))
struct DienstTests {
    static func mitOrdner<T>(_ arbeit: (String) async throws -> T) async throws -> T {
        let v = FileManager.default.temporaryDirectory.appendingPathComponent("umwandler-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: v + "/arbeit", withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: v + "/quelle/Filme", withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: v) }
        return try await arbeit(v)
    }

    static func mitServer<T>(_ attrappe: Attrappe, _ arbeit: (String) async throws -> T) async throws -> T {
        let s = SocketHTTPServer(port: 0) { await attrappe.behandle($0) }
        try s.starte()
        defer { s.stoppe() }
        return try await arbeit("http://127.0.0.1:\(s.port)")
    }

    /// 2 s H.264 mit DTS 5.1 (deu) und AAC mono (eng), wie eine Blu-ray im Kleinen.
    static func film(_ ziel: String) async throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: ffmpeg!)
        p.arguments = ["-v", "error", "-y", "-f", "lavfi", "-i", "testsrc2=size=320x240:rate=24",
                       "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000", "-f", "lavfi", "-i", "sine=frequency=880:sample_rate=48000",
                       "-t", "2", "-filter_complex", "[1:a]pan=5.1|c0=c0|c1=c0|c2=c0|c3=c0|c4=c0|c5=c0[s]",
                       "-map", "0:v", "-map", "[s]", "-map", "2:a", "-c:v", "libx264", "-c:a:0", "dca", "-strict", "-2",
                       "-c:a:1", "aac", "-metadata:s:a:0", "language=deu", "-metadata:s:a:1", "language=eng", ziel]
        try await p.laufenLassen()
        #expect(p.terminationStatus == 0)
    }

    static func probe(_ pfad: String) async throws -> [[String: Any]] {
        let p = Process(), aus = Pipe()
        p.executableURL = URL(fileURLWithPath: ffprobe!)
        p.arguments = ["-v", "error", "-show_streams", "-of", "json", pfad]
        p.standardOutput = aus
        try p.run()
        let d = aus.fileHandleForReading.readDataToEndOfFile()
        await p.beendet()
        return (try JSONSerialization.jsonObject(with: d) as? [String: Any])?["streams"] as? [[String: Any]] ?? []
    }

    static let technik = Technik(dauer: 2, container: .mkv, video: .init(codec: .h264, breite: 320, hoehe: 240, bildrate: 24),
                                 audio: [AudioSpur(spur: 2, codec: .dts, kanaele: 6, sprache: "deu"),
                                         AudioSpur(spur: 3, codec: .aac, kanaele: 1, sprache: "eng")])

    static func tonAuftrag(_ ziel: AudioCodec = .eac3, spuren: [Int] = [2]) -> Auftrag {
        Auftrag(id: "auf-1", art: .tonUmwandeln, status: .laeuft, titelId: "tit-1", dateiId: "dat-1",
                ziel: Umwandlungsziel(container: .mkv, audio: ziel), parameter: ["spuren": .liste(spuren.map { .ganz($0) })],
                angelegtAm: "2026-11-08T12:00:00Z")
    }

    static func datei(_ pfad: String, groesse: Int64) -> Datei {
        Datei(id: "dat-1", titelId: "tit-1", art: .mkv, groesse: groesse,
              speicherorte: [Speicherort(id: "ort-1", quelleId: "qu-filme", pfad: pfad, groesse: groesse, erreichbar: true)], technik: technik)
    }

    static func dienst(_ url: String, _ v: String, _ ausfuehrer: any Ausfuehrer, mounts: [String] = [], token: String = "mh1_attrappe") throws -> Dienst {
        Dienst(server: Serververbindung(basis: url, token: token, curl: curl, arbeitsordner: v + "/arbeit"),
               ausfuehrer: ausfuehrer, mounts: try Mounts(mounts), meldeabstand: 0.3, pause: 0.1, protokoll: { _ in })
    }

    // MARK: Einheiten

    @Test func argumenteFuerFFmpeg() throws {
        var t = Self.technik
        t.audio.append(AudioSpur(spur: 5, codec: .truehd, kanaele: 8, sprache: "eng"))
        let a = try Werkzeuge.tonArgumente(Self.tonAuftrag(spuren: [2, 5]), technik: t, eingabe: "pipe:0", ausgabe: "/x/F.eac3.mkv.teil")
        let s = a.joined(separator: " ")
        #expect(s.contains("-i pipe:0 -map 0 -c copy -c:a:0 eac3 -b:a:0 640k -ar:a:0 48000 -c:a:2 eac3 -b:a:2 640k -ar:a:2 48000 -ac:a:2 6"))
        #expect(s.hasSuffix("-f matroska /x/F.eac3.mkv.teil") && !s.contains("-ac:a:0"))
        var k = Self.tonAuftrag(.flac, spuren: [5]); k.parameter?["kanaele"] = 2
        #expect(try Werkzeuge.tonArgumente(k, technik: t, eingabe: "e", ausgabe: "a").joined(separator: " ").contains("-c:a:2 flac -ac:a:2 2"))
        #expect(throws: DienstFehler.self) { try Werkzeuge.tonArgumente(Self.tonAuftrag(spuren: [9]), technik: t, eingabe: "e", ausgabe: "a") }
        #expect(throws: DienstFehler.self) { try Werkzeuge.tonArgumente(Self.tonAuftrag(.opus), technik: t, eingabe: "e", ausgabe: "a") }

        var g = Auftrag(id: "auf-7", art: .glaetten, status: .laeuft, parameter: ["bildrate": 59.94], angelegtAm: "x")
        #expect(Dienst.ergebnisname("Filme/Dune (2021).mkv", Self.tonAuftrag(), endung: "mkv") { _ in false } == "Filme/Dune (2021).eac3.mkv")
        #expect(Dienst.ergebnisname("Dune.mkv", g, endung: "mp4") { _ in false } == "Dune.60p.mp4")
        #expect(Dienst.ergebnisname("Dune.mkv", g, endung: "mp4") { $0 == "Dune.60p.mp4" } == "Dune.60p.auf-7.mp4")
        g.parameter = nil
        #expect(Werkzeuge.glaettenArgumente(Arbeit(auftrag: g, datei: Self.datei("a", groesse: 1), eingabe: .datei("/e.mkv"), ausgabe: "/a.60p.mp4.teil"),
                                            eingabe: "/e.mkv") == ["glaetten", "/e.mkv", "/a.60p.mp4.teil", "--bildrate", "60.0", "--ueberschreiben"])

        let m = try Mounts(["/Volumes/Filme/", "qu-zwei=/mnt/zwei"])
        #expect(m.alle == "/Volumes/Filme" && m.je == ["qu-zwei": "/mnt/zwei"])
        #expect(throws: DienstFehler.self) { try Mounts(["/a", "/b"]) }
        #expect(Serververbindung(basis: "https://pi:48443/api/v1/", token: "t", curl: "c", arbeitsordner: "/").url("/server") == "https://pi:48443/api/v1/server")
    }

    /// Abbruch der Task beendet den Prozess; Zeilen kommen mit \n und \r getrennt an.
    @Test func unterprozess() async throws {
        let beginn = Date()
        let t = Task { try await Unterprozess("/bin/sleep", ["30"]).lauf() }
        try await Task.sleep(nanoseconds: 200_000_000)
        t.cancel()
        let e = try await t.value
        #expect(e.abgebrochen && e.status != 0 && Date().timeIntervalSince(beginn) < 5)
        let zeilen = Merkliste()
        let z = try await Unterprozess("/bin/sh", ["-c", "printf 'a\\rb\\nc'; printf 'x\\n' >&2; exit 3"]).lauf { k, s in zeilen.dazu("\(k):\(s)") }
        #expect(z.status == 3 && z.fehlertext == "x" && Set(zeilen.alle) == ["1:a", "1:b", "1:c", "2:x"])
    }

    /// Eigener Start (Linux-Befund Server-Sitzung 80): SIGTERM kommt an, auch wenn der Elternprozess es blockiert;
    /// der Abbruch trifft die ganze Prozessgruppe; ein Enkel, der stdout geerbt hat, haelt das Ende nicht auf;
    /// offene Deskriptoren des Elternprozesses erbt das Kind nicht.
    @Test func unterprozessSauber() async throws {
        // SIGTERM wirkt sofort (vorher unter Linux erst das SIGKILL nach 2 bzw. 5 s)
        var beginn = Date()
        let t = Task { try await Unterprozess("/bin/sh", ["-c", "sleep 37 & sleep 37; wait"]).lauf() }
        try await Task.sleep(nanoseconds: 300_000_000)
        t.cancel()
        let e = try await t.value
        #expect(e.abgebrochen && e.status == SIGTERM && Date().timeIntervalSince(beginn) < 1.5, "\(e.status) \(Date().timeIntervalSince(beginn))")
        // Enkel aus der Gruppe ist auch weg
        // (das Signal ist zugestellt, das Ende des Enkels kann einen Moment dauern)
        var uebrig = "?"
        for _ in 0..<30 {
            let rest = try await Unterprozess("/bin/sh", ["-c", "ps -A -o stat=,command= | grep -v '^Z' | grep -c ' sleep 37$' || true"]).lauf()
            uebrig = String(decoding: rest.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if uebrig == "0" { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        #expect(uebrig == "0")

        // Enkel mit geerbtem stdout: Ende nach dem Kind plus Nachlauf, nicht nach dem Enkel
        beginn = Date()
        let z = try await Unterprozess("/bin/sh", ["-c", "sleep 6 & echo fertig"]).lauf()
        #expect(z.status == 0 && String(decoding: z.stdout, as: UTF8.self) == "fertig\n")
        #expect(Date().timeIntervalSince(beginn) < Unterprozess.nachlauf + 2.5, "\(Date().timeIntervalSince(beginn))")

        // Fremder Deskriptor (ohne FD_CLOEXEC) bleibt im Elternprozess
        let null = open("/dev/null", O_RDONLY)
        let fremd = fcntl(null, F_DUPFD, 60)
        close(null)
        defer { close(fremd) }
        let liste = try await Unterprozess("/bin/sh", ["-c", "ls /dev/fd/"]).lauf()
        let fds = String(decoding: liste.stdout, as: UTF8.self).split(separator: "\n").compactMap { Int32($0) }
        #expect(fremd >= 60 && !fds.isEmpty && !fds.contains(fremd), "\(fremd) \(fds)")

        // Eingabe als Daten, Programm fehlt
        let k = try await Unterprozess("/bin/cat", []).lauf(eingabe: .daten(Data("hallo".utf8)))
        #expect(String(decoding: k.stdout, as: UTF8.self) == "hallo")
        await #expect(throws: DienstFehler.self) { try await Unterprozess("/gibt/es/nicht", []).lauf() }
    }

    /// Pi, auf-541 (Server-Sitzung 83): ein gleichzeitig gestarteter Encoder erbte beide Enden der stdin-Pipe des
    /// Decoders, der Decoder sah nie EOF. Hier wie im Begleitton: lange laufende "Encoder" und curl->ffmpeg-Paare ueber
    /// `Rohrpaar`, alle gleichzeitig. Kein Kind haelt einen Deskriptor ausser 0, 1, 2 (und denen von `ls`), und jedes
    /// Paar endet, waehrend die Encoder noch laufen.
    @Test func keinKindErbtFremdePipes() async throws {
        func fds(_ e: Unterprozess.Ergebnis) -> [Int32] {
            String(decoding: e.stderr, as: UTF8.self).split(separator: "\n").compactMap { Int32($0) }
        }
        // ls oeffnet selbst Deskriptoren fuer den Ordner (Linux 3, macOS 3 und 4): Grundwert aus einem Kind allein
        let liste = "ls /dev/fd/ >&2"
        let grund = fds(try await Unterprozess("/bin/sh", ["-c", liste]).lauf())
        #expect(grund.count <= 5 && grund.starts(with: [0, 1, 2]), "\(grund)")
        let erlaubt = Set(grund)
        let beginn = Date()
        let encoder = (0..<4).map { _ in Task { try await Unterprozess("/bin/sh", ["-c", "\(liste); sleep 6"]).lauf() } }
        let paare = try await withThrowingTaskGroup(of: (Unterprozess.Ergebnis, Unterprozess.Ergebnis, Double).self) { g in
            for _ in 0..<12 {
                g.addTask {
                    let r = try Unterprozess.Rohrpaar()
                    let schreiber = Unterprozess("/bin/sh", ["-c", "\(liste); head -c 300000 /dev/zero"])
                    let leser = Unterprozess("/bin/sh", ["-c", "\(liste); wc -c"])
                    async let s = schreiber.lauf(ausgabe: .rohr(r))
                    async let l = leser.lauf(eingabe: .rohr(r))
                    let (a, b) = try await (s, l)
                    return (a, b, Date().timeIntervalSince(beginn))
                }
            }
            var r: [(Unterprozess.Ergebnis, Unterprozess.Ergebnis, Double)] = []
            for try await x in g { r.append(x) }
            return r
        }
        for (s, l, t) in paare {
            #expect(Set(fds(s)).isSubset(of: erlaubt) && Set(fds(l)).isSubset(of: erlaubt), "Schreiber \(fds(s)), Leser \(fds(l))")
            #expect(String(decoding: l.stdout, as: UTF8.self).trimmingCharacters(in: .whitespaces).hasPrefix("300000"))
            #expect(t < 5, "Paar endete erst nach \(t) s (ein Encoder haelt ein Ende?)")
        }
        for e in encoder {
            let x = try await e.value
            #expect(Set(fds(x)).isSubset(of: erlaubt), "Encoder \(fds(x))")
        }
    }

    // MARK: ton_umwandeln mit ffmpeg

    /// Mount: Original lesen, Ergebnis als .teil daneben, Verweis an den Server, dann fertig.
    @Test(.enabled(if: ffmpeg != nil && ffprobe != nil))
    func tonUeberMount() async throws {
        try await Self.mitOrdner { v in
            let original = v + "/quelle/Filme/Film (2020).mkv"
            try await Self.film(original)
            let groesse = try FileManager.default.attributesOfItem(atPath: original)[.size] as! Int64
            let x = Attrappe(auftrag: Self.tonAuftrag(), datei: Self.datei("Filme/Film (2020).mkv", groesse: groesse), original: Data())
            x.quellwurzel = v + "/quelle"
            try await Self.mitServer(x) { url in
                let d = try Self.dienst(url, v, Werkzeuge(ffmpeg: ffmpeg, selbst: nil), mounts: [v + "/quelle"])
                try await d.lauf(einmal: true)
            }
            let k = try #require(x.abholungen.first?["kann"] as? [String: Any])
            #expect(k["arten"] as? [String] == ["ton_umwandeln", "vorschaubild", "hintergrundbild"] && k["video"] as? [String] == [] && (k["audio"] as? [String])?.contains("eac3") == true)
            #expect(x.abholungen.first?["frist"] as? Int == 600)
            // Empfang bestaetigen (Server-Sitzung 52): Feld beim Abholen, erste Meldung sofort mit Fortschritt 0
            #expect(x.abholungen.first?["empfang_bestaetigen"] as? Bool == true)
            #expect(x.meldungen.first == AuftragMeldung(status: .laeuft, fortschritt: 0, meldung: "Angenommen"))
            #expect(x.verweis == "Filme/Film (2020).eac3.mkv" && x.streamAbrufe == 0 && x.hochgeladen == nil)
            #expect(x.meldungen.last == AuftragMeldung(status: .fertig, meldung: "Fertig", ergebnisDateiId: "dat-2"))
            let ergebnis = v + "/quelle/Filme/Film (2020).eac3.mkv"
            let s = try await Self.probe(ergebnis)
            #expect(s.map { $0["codec_name"] as? String } == ["h264", "eac3", "aac"])
            #expect(s[1]["channels"] as? Int == 6 && s[1]["sample_rate"] as? String == "48000")
            #expect((s[1]["tags"] as? [String: Any])?["language"] as? String == "deu")
            #expect(!FileManager.default.fileExists(atPath: ergebnis + ".teil"))
            #expect(((try? FileManager.default.contentsOfDirectory(atPath: v + "/arbeit")) ?? []).isEmpty)
        }
    }

    /// Ohne Mount: Original als Strom (curl | ffmpeg), Ergebnis hochladen.
    @Test(.enabled(if: ffmpeg != nil && ffprobe != nil))
    func tonUeberHTTP() async throws {
        try await Self.mitOrdner { v in
            let original = v + "/film.mkv"
            try await Self.film(original)
            let daten = try Data(contentsOf: URL(fileURLWithPath: original))
            let x = Attrappe(auftrag: Self.tonAuftrag(.flac), datei: Self.datei("Filme/Film (2020).mkv", groesse: Int64(daten.count)), original: daten)
            try await Self.mitServer(x) { url in
                try await Self.dienst(url, v, Werkzeuge(ffmpeg: ffmpeg, selbst: nil), mounts: [v + "/quelle"]).lauf(einmal: true)
            }
            #expect(x.streamAbrufe == 1 && x.verweis == nil)
            let hoch = try #require(x.hochgeladen)
            try hoch.write(to: URL(fileURLWithPath: v + "/hoch.mkv"))
            #expect(try await Self.probe(v + "/hoch.mkv").map { $0["codec_name"] as? String } == ["h264", "flac", "aac"])
            #expect(x.meldungen.last?.status == .fertig && x.meldungen.last?.ergebnisDateiId == "dat-2")
            #expect(((try? FileManager.default.contentsOfDirectory(atPath: v + "/arbeit")) ?? []).isEmpty)
        }
    }

    /// ffmpeg scheitert (kaputtes Original): Fehler an den Server, nichts bleibt liegen.
    @Test(.enabled(if: ffmpeg != nil))
    func fehlerWirdGemeldet() async throws {
        try await Self.mitOrdner { v in
            try Data("kein Matroska".utf8).write(to: URL(fileURLWithPath: v + "/quelle/Filme/Film (2020).mkv"))
            let x = Attrappe(auftrag: Self.tonAuftrag(), datei: Self.datei("Filme/Film (2020).mkv", groesse: 13), original: Data())
            x.quellwurzel = v + "/quelle"
            try await Self.mitServer(x) { url in
                try await Self.dienst(url, v, Werkzeuge(ffmpeg: ffmpeg, selbst: nil), mounts: [v + "/quelle"]).lauf(einmal: true)
            }
            #expect(x.meldungen.last?.status == .fehler && x.meldungen.last?.meldung?.contains("ffmpeg") == true, "\(x.meldungen)")
            #expect(try FileManager.default.contentsOfDirectory(atPath: v + "/quelle/Filme") == ["Film (2020).mkv"])
        }
    }

    // MARK: glaetten (Schein-Ausfuehrer) und Abbruch

    /// Ohne Mount: Original herunterladen, Ergebnis hochladen, heruntergeladene Datei wieder weg.
    @Test func glaettenOhneMount() async throws {
        try await Self.mitOrdner { v in
            var a = Self.tonAuftrag(); a.art = .glaetten; a.ziel = Umwandlungsziel(container: .mp4, video: .hevc); a.parameter = ["bildrate": 60]
            let x = Attrappe(auftrag: a, datei: Self.datei("Film.mkv", groesse: 5), original: Data("12345".utf8))
            try await Self.mitServer(x) { url in try await Self.dienst(url, v, Schein()).lauf(einmal: true) }
            #expect(x.streamAbrufe == 1 && x.hochgeladen == Data("geglaettet".utf8))
            #expect(x.meldungen.last?.status == .fertig)
            #expect(x.abholungen.first?["kann"] as? [String: [String]] == ["arten": ["glaetten"], "video": ["hevc"], "audio": []])
            #expect(((try? FileManager.default.contentsOfDirectory(atPath: v + "/arbeit")) ?? []).isEmpty)
        }
    }

    /// Befund der Selbstpruefung: `fehler` mit `meldung_code` und Einzelheiten, das Ergebnis bleibt als
    /// `.teil` neben dem Original, kein Verweis (also keine Sidecar).
    @Test func befundDerSelbstpruefung() async throws {
        try await Self.mitOrdner { v in
            var a = Self.tonAuftrag(); a.art = .glaetten; a.parameter = ["bildrate": 60]; a.ziel = Umwandlungsziel(container: .mp4, video: .hevc)
            try Data("x".utf8).write(to: URL(fileURLWithPath: v + "/quelle/Filme/Film.mkv"))
            let x = Attrappe(auftrag: a, datei: Self.datei("Filme/Film.mkv", groesse: 1), original: Data())
            x.quellwurzel = v + "/quelle"
            let b = Selbstpruefung.Befund(art: "luecke", text: "Fuge 1 bei 4.000 s: Bild Luecke", fuge: 1, spur: "Bild", zeit: 4, wert: 0.28, erwartet: 0.04)
            try await Self.mitServer(x) { url in
                try await Self.dienst(url, v, Schein(befund: Selbstpruefung.meldung([b])), mounts: ["qu-filme=" + v + "/quelle"]).lauf(einmal: true)
            }
            let m = try #require(x.meldungen.last)
            #expect(m.status == .fehler && m.meldungCode == "ergebnis_unstimmig" && m.meldung?.contains("Fuge 1") == true, "\(m)")
            #expect(m.meldungWerte?["einzelheiten"]?.liste?.first?["fuge"] == .ganz(1))
            #expect(x.verweis == nil && x.hochgeladen == nil)
            #expect(try FileManager.default.contentsOfDirectory(atPath: v + "/quelle/Filme").sorted() == ["Film.60p.mp4.teil", "Film.mkv"])
        }
    }

    /// Der Server entzieht den Auftrag (409 beim Melden): Arbeit abbrechen, .teil loeschen, nichts mehr melden.
    /// Deterministisch (Server-Sitzung 30): die erste Meldung geht erst, wenn die Arbeit ihren Fortschritt
    /// gesetzt hat, und der Abbruch zeigt sich daran, dass die haengende Arbeit abgebrochen wurde, nicht an
    /// der Uhr (unter CI-Last kamen Meldung und Fortschritt in falscher Reihenfolge, die 10 s reichten nicht).
    @Test func abbruchDurchDenServer() async throws {
        try await Self.mitOrdner { v in
            var a = Self.tonAuftrag(); a.art = .glaetten; a.parameter = ["bildrate": 60]; a.ziel = Umwandlungsziel(container: .mp4, video: .hevc)
            try Data("x".utf8).write(to: URL(fileURLWithPath: v + "/quelle/Filme/Film.mkv"))
            let x = Attrappe(auftrag: a, datei: Self.datei("Filme/Film.mkv", groesse: 1), original: Data())
            x.quellwurzel = v + "/quelle"
            // erste Meldung: Empfang bestaetigt; zweite (erster Fortschritt der Arbeit): 409
            x.entziehenAb = 2
            let schein = Schein(haengen: true)
            try await Self.mitServer(x) { url in
                var d = try Self.dienst(url, v, schein, mounts: ["qu-filme=" + v + "/quelle"])
                d.meldetakt = { n in
                    if n == 0 { while !schein.fortgeschritten.wert { try await Task.sleep(for: .milliseconds(10)) } }
                }
                try await d.lauf(einmal: true)
            }
            // die Arbeit haengt 60 s; zurueck ist der Lauf vorher nur, wenn der Abbruch sie beendet hat
            #expect(schein.beendet.wert)
            #expect(x.meldungen.map(\.status) == [.laeuft, .laeuft])
            #expect(x.meldungen[0].fortschritt == 0 && x.meldungen[0].meldung == "Angenommen")
            #expect(x.meldungen[1].fortschritt == 0.49 && x.meldungen[1].meldung == "Bild 12 von 24")
            #expect(try FileManager.default.contentsOfDirectory(atPath: v + "/quelle/Filme") == ["Film.mkv"])
        }
    }

    /// Die Bestaetigung des Empfangs kam zu spaet (Server-Sitzung 52): der Server hat den Auftrag schon neu vergeben und
    /// antwortet `409 auftrag_neu_vergeben`; der Umwandler faengt nicht an, laedt nichts und meldet nichts weiter.
    @Test func bestaetigungZuSpaet() async throws {
        try await Self.mitOrdner { v in
            var a = Self.tonAuftrag(); a.art = .glaetten; a.parameter = ["bildrate": 60]; a.ziel = Umwandlungsziel(container: .mp4, video: .hevc)
            try Data("x".utf8).write(to: URL(fileURLWithPath: v + "/quelle/Filme/Film.mkv"))
            let x = Attrappe(auftrag: a, datei: Self.datei("Filme/Film.mkv", groesse: 1), original: Data())
            x.quellwurzel = v + "/quelle"
            x.entziehenAb = 1
            let schein = Schein(haengen: true)
            try await Self.mitServer(x) { url in
                try await Self.dienst(url, v, schein, mounts: ["qu-filme=" + v + "/quelle"]).lauf(einmal: true)
            }
            #expect(!schein.fortgeschritten.wert && !schein.beendet.wert, "Arbeit begonnen")
            #expect(x.meldungen.map(\.meldung) == ["Angenommen"] && x.streamAbrufe == 0 && x.hochgeladen == nil && x.verweis == nil)
            #expect(try FileManager.default.contentsOfDirectory(atPath: v + "/quelle/Filme") == ["Film.mkv"])
        }
    }

    /// Falsches Token: Abholen scheitert mit einer Meldung zu den Rechten; nichts da: 204, Ende.
    @Test func tokenUndLeererPoll() async throws {
        try await Self.mitOrdner { v in
            let x = Attrappe(auftrag: Self.tonAuftrag(), datei: Self.datei("a.mkv", groesse: 1), original: Data())
            try await Self.mitServer(x) { url in
                await #expect(throws: DienstFehler.self) { try await Self.dienst(url, v, Schein(), token: "mh1_falsch").lauf(einmal: true) }
                x.auftrag = nil
                try await Self.dienst(url, v, Schein()).lauf(einmal: true)
            }
            #expect(x.abholungen.count == 1 && x.meldungen.isEmpty)
            await #expect(throws: DienstFehler.self) {
                try await Dienst(server: Serververbindung(basis: "http://127.0.0.1:9", token: "t", curl: curl, arbeitsordner: v + "/arbeit"),
                                 ausfuehrer: Werkzeuge(ffmpeg: nil, selbst: nil), mounts: try Mounts([])).lauf(einmal: true)
            }
        }
    }
}


/// Dauerbetrieb (Auftrag 14 Schritt 3): Serverneustart, Backoff, Platz, Arbeitsordner, Log.
@Suite("Umwandler: Dauerbetrieb", .serialized, .timeLimit(.minutes(3)))
struct DauerbetriebTests {
    typealias D = DienstTests

    static func glaettAuftrag() -> Auftrag {
        Auftrag(id: "auf-1", art: .glaetten, status: .laeuft, titelId: "tit-1", dateiId: "dat-1",
                ziel: Umwandlungsziel(container: .mp4, video: .hevc), parameter: ["bildrate": .zahl(60)], angelegtAm: "2026-11-08T12:00:00Z")
    }

    /// Der Server startet waehrend der Arbeit neu (Verbindung weg, dann auf demselben Port wieder da):
    /// der Umwandler rechnet weiter, meldet danach weiter und liefert ab.
    @Test func serverNeustartWaehrendDerArbeit() async throws {
        try await D.mitOrdner { v in
            let original = Data("original".utf8)
            let x = Attrappe(auftrag: Self.glaettAuftrag(), datei: D.datei("Filme/F.mkv", groesse: Int64(original.count)), original: original)
            let s1 = SocketHTTPServer(port: 0) { await x.behandle($0) }
            try s1.starte()
            let port = s1.port
            let log = Merkliste()
            var d = try D.dienst("http://127.0.0.1:\(port)", v, Schein(dauer: 3))
            d.meldeabstand = 0.2
            d.protokoll = { log.dazu($0) }
            let dienst = d
            let lauf = Task { try await dienst.lauf(einmal: true) }
            // warten, bis gemeldet wird, dann Server weg fuer gut eine Sekunde
            for _ in 0..<50 where x.mit({ x.meldungen.isEmpty }) { try await Task.sleep(nanoseconds: 100_000_000) }
            s1.stoppe()
            try await Task.sleep(nanoseconds: 1_200_000_000)
            let s2 = SocketHTTPServer(port: port) { await x.behandle($0) }
            try s2.starte()
            defer { s2.stoppe() }
            try await lauf.value
            let m = x.mit { x.meldungen }
            #expect(m.last?.status == .fertig, "\(m.map(\.status))")
            #expect(x.mit { x.hochgeladen } == Data("geglaettet".utf8))
            #expect(log.alle.contains { $0.contains("Server nicht erreichbar") && $0.contains("rechne weiter") }, "\(log.alle)")
            #expect(log.alle.contains { $0.contains("Server wieder erreichbar") }, "\(log.alle)")
            #expect(!log.alle.contains { $0.contains("Fehler") }, "\(log.alle)")
        }
    }

    /// Der Server startet genau zwischen `GET /dateien/{id}` und dem Herunterladen neu (Pipeline 29991: dort endete der
    /// Auftrag mit "Herunterladen ...: curl: (7) Failed to connect" als `fehler`): der Umwandler laedt erneut, sobald
    /// der Server wieder da ist, und liefert ab.
    @Test func serverNeustartBeimHerunterladen() async throws {
        try await D.mitOrdner { v in
            let original = Data("original".utf8)
            let x = Attrappe(auftrag: Self.glaettAuftrag(), datei: D.datei("Filme/F.mkv", groesse: Int64(original.count)), original: original)
            let s1 = SocketHTTPServer(port: 0) { await x.behandle($0) }
            try s1.starte()
            let port = s1.port
            let weg = Merkliste()
            x.mit { x.nachDatei = { s1.stoppe(); weg.dazu("weg") } }
            let log = Merkliste()
            var d = try D.dienst("http://127.0.0.1:\(port)", v, Schein())
            d.protokoll = { log.dazu($0) }
            let dienst = d
            let lauf = Task { try await dienst.lauf(einmal: true) }
            // bis der Server weg ist, dann bis der erste Versuch gescheitert ist, dann wieder da
            for _ in 0..<100 where weg.alle.isEmpty { try await Task.sleep(nanoseconds: 50_000_000) }
            for _ in 0..<100 where !log.alle.contains(where: { $0.contains("Herunterladen") }) { try await Task.sleep(nanoseconds: 50_000_000) }
            let s2 = SocketHTTPServer(port: port) { await x.behandle($0) }
            try s2.starte()
            defer { s2.stoppe() }
            try await lauf.value
            let m = x.mit { x.meldungen }
            #expect(!weg.alle.isEmpty)
            #expect(log.alle.contains { $0.contains("Herunterladen /dateien/dat-1/stream") && $0.contains("neuer Versuch") }, "\(log.alle)")
            #expect(x.mit { x.streamAbrufe } == 1, "nur der zweite Versuch erreicht den Server")
            #expect(m.last?.status == .fertig, "\(m.map(\.status))")
            #expect(!m.contains { $0.status == .fehler }, "\(m.map(\.status))")
            #expect(x.mit { x.hochgeladen } == Data("geglaettet".utf8))
            #expect(!log.alle.contains { $0.contains("Fehler") }, "\(log.alle)")
        }
    }

    /// Der Server ist beim Start nicht da: der Umwandler versucht es mit wachsender Pause weiter und holt
    /// ab, sobald er da ist.
    @Test func abholenBisDerServerDaIst() async throws {
        try await D.mitOrdner { v in
            let original = Data("original".utf8)
            let x = Attrappe(auftrag: Self.glaettAuftrag(), datei: D.datei("Filme/F.mkv", groesse: Int64(original.count)), original: original)
            let s0 = SocketHTTPServer(port: 0) { _ in HTTPAntwort(status: 204) }
            try s0.starte()
            let port = s0.port
            s0.stoppe()
            let log = Merkliste()
            var d = try D.dienst("http://127.0.0.1:\(port)", v, Schein())
            d.pause = 0.1
            d.pauseHoechstens = 0.4
            d.protokoll = { log.dazu($0) }
            let dienst = d
            let lauf = Task { try await dienst.lauf() }
            try await Task.sleep(nanoseconds: 1_500_000_000)
            let s = SocketHTTPServer(port: port) { await x.behandle($0) }
            try s.starte()
            defer { s.stoppe() }
            // `contains`, nicht `last`: eine Fortschrittsmeldung, deren curl beim Abschluss abgebrochen wurde,
            // kann bei der Attrappe nach `fertig` ankommen (der Server antwortet darauf 409)
            for _ in 0..<150 where !x.mit({ x.meldungen.contains { $0.status == .fertig } }) { try await Task.sleep(nanoseconds: 100_000_000) }
            lauf.cancel()
            _ = try? await lauf.value
            #expect(x.mit { x.meldungen.contains { $0.status == .fertig } })
            let versuche = log.alle.filter { $0.hasPrefix("Abholen:") }
            #expect(versuche.count >= 3 && versuche.count <= 8, "\(versuche)")
            #expect(log.alle.contains("Server wieder erreichbar"), "\(log.alle)")
        }
    }

    /// Unter der Platzgrenze holt der Umwandler nichts ab.
    @Test func platzKnapp() async throws {
        try await D.mitOrdner { v in
            let x = Attrappe(auftrag: Self.glaettAuftrag(), datei: D.datei("Filme/F.mkv", groesse: 8), original: Data("original".utf8))
            try await D.mitServer(x) { url in
                let log = Merkliste()
                var d = try D.dienst(url, v, Schein())
                d.freierPlatz = { _ in 5_000_000_000 }
                d.protokoll = { log.dazu($0) }
                await #expect(throws: DienstFehler.self) { try await d.lauf(einmal: true) }
                #expect(x.mit { x.abholungen.isEmpty })
                #expect(log.alle.contains { $0.hasPrefix("Platz knapp in \(v)/arbeit: 5 GB frei, mindestens 20 GB") }, "\(log.alle)")
                d.freierPlatz = { _ in 50_000_000_000 }
                try await d.lauf(einmal: true)
                #expect(x.mit { x.meldungen.last?.status } == .fertig)
            }
        }
    }

    /// Ohne ffmpeg endet der Dienst nicht (unter systemd sonst Neustart alle 10 s), sondern meldet es
    /// verstaendlich und nimmt das Werkzeug, sobald es da ist.
    @Test func ohneWerkzeugWarten() async throws {
        try await D.mitOrdner { v in
            let x = Attrappe(auftrag: Self.glaettAuftrag(), datei: D.datei("Filme/F.mkv", groesse: 8), original: Data("original".utf8))
            try await D.mitServer(x) { url in
                let log = Merkliste(), suche = Merkliste()
                var d = try D.dienst(url, v, Werkzeuge(ffmpeg: nil, selbst: nil))
                d.protokoll = { log.dazu($0) }
                d.werkzeugPause = 0.05
                d.neuErmitteln = {
                    suche.dazu("x")
                    return suche.alle.count < 3 ? Werkzeuge(ffmpeg: nil, selbst: nil) : Schein()
                }
                try await d.lauf(einmal: true)
                #expect(suche.alle.count == 3)
                #expect(log.alle.first?.contains("ffmpeg fehlt (Raspberry Pi und Debian: sudo apt install ffmpeg") == true, "\(log.alle)")
                #expect(log.alle.filter { $0.contains("ffmpeg fehlt") }.count == 1)
                #expect(x.mit { x.meldungen.last?.status } == .fertig)
                // beim Warten je Runde eine Meldung an den Server, dass ffmpeg fehlt (Server-Sitzung 33), und tesseract
                let ab = x.mit { x.abholungen }
                let ohne = ab.filter { ($0["fehlt"] as? [String]) == ["ffmpeg", "tesseract"] }
                #expect(ohne.count == 3 && ab.count == 4, "\(ab)")
                #expect(ohne.allSatisfy { (($0["kann"] as? [String: Any])?["arten"] as? [Any])?.isEmpty == true && ($0["umwandler"] as? [String: Any])?["version"] != nil })
                #expect(ab.last?["fehlt"] == nil)
            }
        }
    }

    /// Reste beendeter Auftraege verschwinden, offene und fremde bleiben.
    @Test func arbeitsordnerAufraeumen() async throws {
        try await D.mitOrdner { v in
            let a = v + "/arbeit"
            for o in ["auf-1.video", "auf-3.video", "alt-auf-2"] { try FileManager.default.createDirectory(atPath: a + "/" + o, withIntermediateDirectories: true) }
            try Data(count: 1000).write(to: URL(fileURLWithPath: a + "/auf-1.video/teil-0.mkv"))
            try Data("x".utf8).write(to: URL(fileURLWithPath: a + "/auf-2.quelle.iso"))
            try Data("x".utf8).write(to: URL(fileURLWithPath: a + "/auf-4.mkv.teil"))
            try Data("x".utf8).write(to: URL(fileURLWithPath: a + "/notiz.txt"))
            let x = Attrappe(auftrag: Self.glaettAuftrag(), datei: D.datei("F.mkv", groesse: 1), original: Data())
            x.stati = ["auf-1": .fertig, "auf-3": .laeuft, "auf-4": .fehler]
            try await D.mitServer(x) { url in
                let log = Merkliste()
                var d = try D.dienst(url, v, Schein())
                d.protokoll = { log.dazu($0) }
                let weg = await d.arbeitsordnerAufraeumen()
                #expect(weg.sorted() == ["auf-1.video", "auf-2.quelle.iso", "auf-4.mkv.teil"], "\(weg)")
                let bleibt = try FileManager.default.contentsOfDirectory(atPath: a).sorted()
                #expect(bleibt == ["alt-auf-2", "auf-3.video", "notiz.txt"], "\(bleibt)")
                #expect(log.alle.contains { $0.contains("auf-1.video geloescht (auf-1 ist fertig, 1 KB)") }, "\(log.alle)")
            }
        }
    }

    /// Absturz mitten im Auftrag (Server-Sitzung 41): `laufend.json` sagt dem naechsten Start, was liegen blieb.
    @Test func neustartNachAbsturz() async throws {
        try await D.mitOrdner { v in
            let a = v + "/arbeit", q = v + "/mount/Filme"
            try FileManager.default.createDirectory(atPath: a, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(atPath: q, withIntermediateDirectories: true)
            for n in [1, 3, 5, 6] { try Data("halb".utf8).write(to: URL(fileURLWithPath: q + "/F.auf-\(n).eac3.mkv.teil")) }
            let vermerke = [1, 2, 3, 4, 5, 6].map { n in LaufendVermerk(auftrag: "auf-\(n)", teil: [1, 3, 5, 6].contains(n) ? q + "/F.auf-\(n).eac3.mkv.teil" : nil) }
            try JSONEncoder().encode(vermerke).write(to: URL(fileURLWithPath: a + "/laufend.json"))
            let x = Attrappe(auftrag: Self.glaettAuftrag(), datei: D.datei("F.mkv", groesse: 1), original: Data())
            x.stati = ["auf-1": .laeuft, "auf-2": .laeuft, "auf-3": .fertig, "auf-5": .wartet, "auf-6": .laeuft]
            x.ergebnisse = ["auf-2": "dat-9"]
            x.fremd = ["auf-6"]
            try await D.mitServer(x) { url in
                let log = Merkliste()
                var d = try D.dienst(url, v, Schein())
                d.protokoll = { log.dazu($0) }
                let r = try #require(await d.vermerkeKlaeren())
                #expect(r == ["auf-1": "freigegeben", "auf-2": "fertig gemeldet", "auf-3": "fertig", "auf-4": "unbekannt", "auf-6": "fremd"], "\(r)")
                // eigenes .teil weg (freigegeben, fertig); bei wartet und fremd bleibt es (der naechste schreibt es neu)
                let bleibt = try FileManager.default.contentsOfDirectory(atPath: q).sorted()
                #expect(bleibt == ["F.auf-5.eac3.mkv.teil", "F.auf-6.eac3.mkv.teil"], "\(bleibt)")
                #expect(d.vermerke() == [vermerke[4]])
                let puts = x.mit { x.anfragen.filter { $0.hasPrefix("PUT") } }
                #expect(puts == ["auf-1", "auf-1", "auf-2", "auf-6"].map { "PUT /api/v1/auftraege/\($0)/fortschritt" }, "\(puts)")
                let m = x.mit { x.meldungen }
                #expect(m.map(\.status) == [.laeuft, .wartet, .fertig] && m[2].ergebnisDateiId == "dat-9", "\(m)")
            }
            // Server weg: nichts geklaert, alles bleibt
            let d = try D.dienst("https://127.0.0.1:9", v, Schein())
            #expect(await d.vermerkeKlaeren() == nil && d.vermerke() == [vermerke[4]])
        }
    }

    @Test func logWirdGedreht() throws {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("log-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: d); try? FileManager.default.removeItem(atPath: d + ".1") }
        let l = try Logschreiber(datei: d, hoechstens: 200, zeitstempel: true)
        for i in 0..<10 { l.schreibe("Zeile \(i) mit etwas Text") }
        let jetzt = try String(contentsOfFile: d, encoding: .utf8), alt = try String(contentsOfFile: d + ".1", encoding: .utf8)
        #expect(jetzt.utf8.count <= 200 && alt.utf8.count <= 200)
        #expect(jetzt.hasSuffix("Zeile 9 mit etwas Text\n") && jetzt.hasPrefix("20"), "\(jetzt)")
        #expect(alt.contains("Zeile"))
    }
}
