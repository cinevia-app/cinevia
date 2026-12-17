import Foundation
import Logging
import NIOCore
import NIOPosix
import Testing
import FilmhortProtokoll
@testable import filmhort_server

/// Ende zu Ende: echter Server mit TLS auf 127.0.0.1, curl als Client mit SPKI-Pinning.
@Suite("HTTP Ende zu Ende", .serialized, .timeLimit(.minutes(3)))
struct HTTPTests {
    static let gross: UInt64 = 5 * (1 << 30) + 12345
    static let musterStart: UInt64 = 4_500_000_000 - 333
    static let musterLaenge = 40 * 1024 * 1024 + 77

    static func muster(_ i: UInt64) -> UInt8 { UInt8(truncatingIfNeeded: i &* 2654435761 >> 7) }

    struct Umgebung {
        let basis: String
        let kanal: Channel
        let pin: String
        let ids: [String: String]
        let dienste: Dienste
        /// Token mit allen Rechten; `curl` schickt es mit, ausser bei `anmelden: false`.
        let token: String
        let mitschrift: Mitschrift
        func url(_ p: String) -> String { "https://127.0.0.1:\(kanal.localAddress!.port!)\(p)" }
    }

    static func mitServer(tls: Bool = true, pairingOffen: Bool = true, kopplungen: Kopplungen = Kopplungen(),
                          quelle vorbereiten: ((String) async throws -> Void)? = nil,
                          anpassen: ((inout Dienste, String) throws -> Void)? = nil,
                          _ arbeit: (Umgebung) async throws -> Void) async throws {
        try await mitTempVerzeichnis { v in
            let q = v + "/quelle"
            try schreibe(q + "/klein.mkv", (0..<1000).map { UInt8($0 % 256) })
            try schreibe(q + "/leer.mkv", [])
            // Duenne Datei ueber 5 GB, mit Muster ab knapp 4,5 GB.
            let fd = open(q + "/gross.m2ts", O_CREAT | O_RDWR, 0o644)
            #expect(ftruncate(fd, off_t(gross)) == 0)
            let m = (0..<UInt64(musterLaenge)).map { muster(musterStart + $0) }
            #expect(m.withUnsafeBytes { pwrite(fd, $0.baseAddress, m.count, off_t(musterStart)) } == m.count)
            close(fd)

            try await vorbereiten?(q)
            let katalog = try Katalog(pfad: v + "/katalog.sqlite")
            let ereignisse = Ereignisse()
            katalog.ereignisse = ereignisse
            try await katalog.einlesen(Katalog.quellen(aus: [q]))
            let ids = try katalog.fassungKennungen()
            let zugang = try Zugang(pfad: v + "/zugang.sqlite")
            let (_, token) = try zugang.anlegen(name: "Test", rechte: Recht.allCases, jetzt: Posix.jetzt)
            let material = try Zertifikat.laden(verzeichnis: v + "/tls", zertifikat: nil, schluessel: nil, rechnername: "test")
            let pool = NIOThreadPool(numberOfThreads: 4)
            pool.start()
            let mitschrift = Mitschrift()
            let logger = Logger(label: "test") { _ in MitschriftHandler(mitschrift: mitschrift) }
            var dienste = Dienste(katalog: katalog, zugang: zugang, kopplungen: kopplungen, pool: pool, logger: logger,
                                  blockgroesse: 256 * 1024, vorauslesen: 4 * 1024 * 1024, name: "Testserver",
                                  fingerabdruck: tls ? material.fingerabdruck : nil,
                                  schluesselFingerabdruck: tls ? material.schluesselKennung : nil, pairingOffen: pairingOffen,
                                  ereignisse: ereignisse, abholenWarten: 2, herzschlagSekunden: 1)
            dienste.einstellungen = Einstellungsablage(konfiguration: Konfiguration(), ausDatei: [], pfad: v + "/einstellungen.json", katalog: katalog)
            let gestartet = Posix.jetzt
            dienste.mcp = MCPAnbindung.transport(katalog: katalog, zugang: zugang, pool: pool, ereignisse: ereignisse, logger: logger,
                                                 einstellungen: dienste.einstellungen, diagnoseLage: {
                Diagnose.Lage(datenverzeichnis: v, konfiguration: Konfiguration(), konfigurationsdatei: v + "/konfiguration.json",
                              quellen: [q], sicherungOrdner: v, laeuftSeit: gestartet, eingerichtet: true)
            })
            try anpassen?(&dienste, v)
            let kanal = try await Server.starten(adresse: "127.0.0.1", port: 0, dienste: dienste,
                                                 tls: tls ? try Server.tlsKontext(material) : nil,
                                                 gruppe: MultiThreadedEventLoopGroup.singleton)
            do {
                try await arbeit(Umgebung(basis: v, kanal: kanal, pin: material.schluesselKennung, ids: ids, dienste: dienste,
                                          token: token, mitschrift: mitschrift))
            } catch {
                try? await kanal.close()
                try? await pool.shutdownGracefully()
                throw error
            }
            try await kanal.close()
            try await pool.shutdownGracefully()
        }
    }

    struct Antwort { var status: Int; var kopf: [String: String]; var koerper: [UInt8] }

    /// curl mit festgenageltem Schluessel (wie ein gekoppelter Client).
    /// `koerper: false`: der Koerper geht nach /dev/null (nur Status und Kopf). Sonst landet er ganz im Speicher; ein
    /// Stream ohne Range mit `--max-time 10` waren unter Linux 5 GB (Gegenprobe 4, Server-Sitzung 81: OOM).
    static func curl(_ u: Umgebung, _ pfad: String, _ argumente: [String] = [], anmelden: Bool = true,
                     koerper: Bool = true) async throws -> Antwort {
        let datei = u.basis + "/antwort-\(UUID().uuidString)"
        let ziel = koerper ? datei : "/dev/null"
        let kopfDatei = datei + ".kopf"
        defer { if koerper { try? FileManager.default.removeItem(atPath: datei) }; try? FileManager.default.removeItem(atPath: kopfDatei) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        p.arguments = ["-s", "--http1.1", "-k", "--pinnedpubkey", "sha256//\(u.pin)", "-D", kopfDatei, "-o", ziel]
            + (anmelden ? ["-H", "Authorization: Bearer \(u.token)"] : []) + argumente + [u.url(pfad)]
        try await p.laufenLassen()
        // 28 = --max-time abgelaufen (Ereignisstrom); der Inhalt bis dahin zaehlt.
        guard p.terminationStatus == 0 || (p.terminationStatus == 28 && argumente.contains("--max-time")) else {
            throw AbbildTestFehler.curl(p.terminationStatus)
        }
        let kopfText = try String(contentsOfFile: kopfDatei, encoding: .utf8)
        var kopf: [String: String] = [:]
        var status = 0
        for zeile in kopfText.components(separatedBy: "\r\n") {
            if zeile.hasPrefix("HTTP/") { status = Int(zeile.split(separator: " ")[1]) ?? 0; kopf = [:]; continue }
            if let d = zeile.firstIndex(of: ":") {
                kopf[zeile[..<d].lowercased()] = zeile[zeile.index(after: d)...].trimmingCharacters(in: .whitespaces)
            }
        }
        let inhalt = koerper ? (try? Data(contentsOf: URL(fileURLWithPath: datei))).map { Array($0) } ?? [] : []
        return Antwort(status: status, kopf: kopf, koerper: inhalt)
    }

    enum AbbildTestFehler: Error { case curl(Int32) }

    static var decoder: JSONDecoder {
        Protokoll.decoder
    }

    @Test func serverauskunftUndListe() async throws {
        try await Self.mitServer { u in
            let g = try await Self.curl(u, "/api/v1/server", anmelden: false)
            #expect(g.status == 200)
            #expect(g.kopf["content-type"] == "application/json; charset=utf-8")
            let text = String(decoding: g.koerper, as: UTF8.self)
            #expect(text.contains("\"server_id\"") && text.contains("\"protokoll_versionen\"") && text.contains("mcp_pfad"))
            let a = try Self.decoder.decode(ServerAuskunft.self, from: Data(g.koerper))
            #expect(a.mcpPfad == "/mcp")
            #expect(a.name == "Testserver" && a.protokollVersion == Protokoll.version && a.protokollVersionen == [Protokoll.version])
            #expect(a.software == .init(name: "\(Produkt.kennung)-server", version: Produkt.version))
            #expect(a.serverId.hasPrefix("srv-") && a.serverId == u.dienste.zugang.serverId)
            #expect(a.fingerabdruck?.split(separator: ":").count == 32 && a.pairingOffen == true && a.erweiterungen == [.hlsRemux, .abbildInhalt, .untertitelBilder] + Erweiterung.seit020)
            #expect(text.contains("\"schluessel_fingerabdruck\":\"\(u.pin)\""))   // derselbe Wert, den curl pinnt

            // Die Dateiliste ausserhalb des Protokolls ist mit den Titeln entfallen.
            #expect(try await Self.curl(u, "/api/v1/dateien").status == 404)
            let l = try await Self.curl(u, "/api/v1/titel")
            let d = try Self.decoder.decode(Suchergebnis.self, from: Data(l.koerper))
            #expect(d.eintraege.map(\.titel) == ["gross", "klein", "leer"] && d.weiter == nil && d.gesamt == 3)
            #expect(d.eintraege.allSatisfy { $0.status == .offen && $0.verfuegbar && $0.art == .film })
            let gross = try #require(d.eintraege.first { $0.titel == "gross" })
            let f = try Self.decoder.decode(Liste<Datei>.self, from: Data(try await Self.curl(u, "/api/v1/titel/\(gross.id)/fassungen").koerper))
            #expect(f.eintraege.count == 1 && f.eintraege[0].id == u.ids["gross.m2ts"] && f.eintraege[0].groesse == Int64(Self.gross))
            #expect(f.eintraege[0].speicherorte.first?.quelleId == "qu-quelle" && f.eintraege[0].technik.container == .m2ts)

            let fehlt = try await Self.curl(u, "/api/v1/unbekannt")
            #expect(fehlt.status == 404 && fehlt.kopf["content-type"] == "application/problem+json")
            let problem = try Self.decoder.decode(Fehler.self, from: Data(fehlt.koerper))
            #expect(problem.code == "nicht_gefunden" && problem.status == 404 && problem.titel == "Not Found")
            #expect(try await Self.curl(u, "/api/v1/gesundheitszustand").status == 404)
            #expect(try await Self.curl(u, "/api/v2/server").status == 404)
            #expect(try await Self.curl(u, "/api/v1/dateien/dat-999/stream").status == 404)
            let nackt = String(gross.id.dropFirst(4))   // alte Form ohne Praefix
            #expect(try await Self.curl(u, "/api/v1/dateien/\(nackt)/stream").status == 404)
            #expect(try await Self.curl(u, "/api/v1/dateien/dat-+\(nackt)/stream").status == 404)
            let post = try await Self.curl(u, "/api/v1/titel", ["-X", "POST"])
            #expect(post.status == 405 && post.kopf["allow"] == "GET, HEAD")
            let entf = try await Self.curl(u, "/api/v1/pairing", ["-X", "DELETE"])
            #expect(entf.status == 405 && entf.kopf["allow"] == "GET, HEAD, POST")
        }
    }

    @Test func rangeUeber4GB() async throws {
        try await Self.mitServer { u in
            let pfad = "/api/v1/dateien/\(u.ids["gross.m2ts"]!)/stream"
            // Bereich ueber viele Lesebloecke, Anfang und Ende nicht ausgerichtet.
            let von = Self.musterStart + 1000, bis = Self.musterStart + UInt64(Self.musterLaenge) - 500
            let r = try await Self.curl(u, pfad, ["-r", "\(von)-\(bis)"])
            #expect(r.status == 206)
            #expect(r.kopf["content-range"] == "bytes \(von)-\(bis)/\(Self.gross)")
            #expect(r.kopf["content-length"] == String(bis - von + 1))
            #expect(r.kopf["accept-ranges"] == "bytes")
            #expect(r.kopf["content-type"] == "video/mp2t")
            #expect(r.koerper.count == Int(bis - von + 1))
            var abweichung: Int?
            for (i, b) in r.koerper.enumerated() where b != Self.muster(von + UInt64(i)) { abweichung = i; break }
            #expect(abweichung == nil, "erste Abweichung bei \(abweichung ?? -1)")

            // Suffix: letztes MiB (duenn, also Nullen)
            let s = try await Self.curl(u, pfad, ["-r", "-1048576"])
            #expect(s.status == 206 && s.koerper.count == 1_048_576 && s.koerper.allSatisfy { $0 == 0 })
            #expect(s.kopf["content-range"] == "bytes \(Self.gross - 1_048_576)-\(Self.gross - 1)/\(Self.gross)")

            // HEAD ohne Range: Groesse ohne Koerper
            let h = try await Self.curl(u, pfad, ["-I"])
            #expect(h.status == 200); #expect(h.kopf["content-length"] == String(Self.gross)); #expect(String(decoding: h.koerper, as: UTF8.self).hasPrefix("HTTP/1.1 200"))  // curl -I schreibt den Kopf auch nach -o

            // Unerfuellbar
            let x = try await Self.curl(u, pfad, ["-r", "\(Self.gross)-"])
            #expect(x.status == 416 && x.kopf["content-range"] == "bytes */\(Self.gross)")
        }
    }

    @Test func ganzeDateiIfRangeUndKeepAlive() async throws {
        try await Self.mitServer { u in
            let pfad = "/api/v1/dateien/\(u.ids["klein.mkv"]!)/stream"
            let g = try await Self.curl(u, pfad)
            #expect(g.status == 200 && g.koerper == (0..<1000).map { UInt8($0 % 256) })
            let etag = try #require(g.kopf["etag"])
            #expect(g.kopf["last-modified"] != nil)

            let passt = try await Self.curl(u, pfad, ["-r", "10-19", "-H", "If-Range: \(etag)"])
            #expect(passt.status == 206 && passt.koerper == (10..<20).map { UInt8($0) })
            let alt = try await Self.curl(u, pfad, ["-r", "10-19", "-H", "If-Range: \"0-0\""])
            #expect(alt.status == 200 && alt.koerper.count == 1000)

            let mehrere = try await Self.curl(u, pfad, ["-r", "0-9,500-509"])
            #expect(mehrere.status == 206 && mehrere.koerper == (0..<10).map { UInt8($0) })
            #expect(mehrere.kopf["content-range"] == "bytes 0-9/1000")

            let leer = try await Self.curl(u, "/api/v1/dateien/\(u.ids["leer.mkv"]!)/stream")
            #expect(leer.status == 200 && leer.koerper.isEmpty)

            // Zwei Anfragen auf einer Verbindung (curl verwendet sie wieder)
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
            p.arguments = ["-s", "-k", "--http1.1", "-H", "Authorization: Bearer \(u.token)", "-o", "/dev/null", "-o", "/dev/null", "-w", "%{num_connects} ",
                           u.url(pfad), u.url("/api/v1/server")]
            let pipe = Pipe(); p.standardOutput = pipe
            try await p.laufenLassen()
            let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            #expect(text.trimmingCharacters(in: .whitespaces) == "1 0")
        }
    }

    /// Rueckstau: Langsame Clients duerfen den Server nicht mehr als `vorauslesen` je Stream halten
    /// lassen (frueher lief bei TLS alles Bereitliegende auf einmal in den Handler, Pi: 830 MB).
    @Test func rueckstauBeiLangsamenClients() async throws {
        try await Self.mitServer { u in
            let pfad = "/api/v1/dateien/\(u.ids["gross.m2ts"]!)/stream"
            let laeufe = (0..<3).map { i -> Process in
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
                let von = Self.musterStart + UInt64(i) * 1_000_000
                p.arguments = ["-s", "-k", "--http1.1", "-H", "Authorization: Bearer \(u.token)", "--limit-rate", "8M", "-o", "/dev/null",
                               "-r", "\(von)-\(von + 24 * 1024 * 1024 - 1)", u.url(pfad)]
                return p
            }
            for p in laeufe { try p.run() }
            for p in laeufe { await p.beendet(); #expect(p.terminationStatus == 0) }
            let grenze = 3 * u.dienste.vorauslesen
            #expect(u.dienste.pufferstand.hoechst > 0)
            #expect(u.dienste.pufferstand.hoechst <= grenze, "hoechstens \(grenze), war \(u.dienste.pufferstand.hoechst)")
            #expect(u.dienste.pufferstand.aktuell == 0)
        }
    }

    @Test func abbruchMittenImStream() async throws {
        try await Self.mitServer { u in
            let pfad = "/api/v1/dateien/\(u.ids["gross.m2ts"]!)/stream"
            // curl bricht nach 2 MB ab; der Server muss weiterlaufen.
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
            p.arguments = ["-s", "-k", "--http1.1", "-H", "Authorization: Bearer \(u.token)", "--max-filesize", "1", "-o", "/dev/null", "-r", "0-", "--limit-rate", "50M", "-m", "1", u.url(pfad)]
            try await p.laufenLassen()
            #expect(try await Self.curl(u, "/api/v1/server").status == 200)
            try await Task.sleep(nanoseconds: 300_000_000)
            #expect(u.dienste.pufferstand.aktuell == 0, "nach Abbruch noch \(u.dienste.pufferstand.aktuell) Bytes gehalten")
        }
    }

    /// Quelle weg (Mount fehlt): 503, der Client versucht es spaeter. Datei weg: 404 mit `datei_fehlt`
    /// (offen.md 65 (8), vorher 500 `datei_nicht_lesbar` nach abgleich.md 7).
    @Test func quelleOderDateiFehlt() async throws {
        try await Self.mitServer { u in
            let q = u.basis + "/quelle"
            try FileManager.default.removeItem(atPath: q + "/leer.mkv")
            let datei = try await Self.curl(u, "/api/v1/dateien/\(u.ids["leer.mkv"]!)/stream")
            let f = try Self.decoder.decode(Fehler.self, from: Data(datei.koerper))
            #expect(datei.status == 404 && f.code == "nicht_gefunden" && f.detailCode == "datei_fehlt")

            try FileManager.default.moveItem(atPath: q, toPath: q + "-weg")
            let quelle = try await Self.curl(u, "/api/v1/dateien/\(u.ids["klein.mkv"]!)/stream")
            #expect(quelle.status == 503 && quelle.kopf["retry-after"] == "60")
            #expect(try Self.decoder.decode(Fehler.self, from: Data(quelle.koerper)).code == "quelle_nicht_erreichbar")
            try FileManager.default.moveItem(atPath: q + "-weg", toPath: q)
            #expect(try await Self.curl(u, "/api/v1/dateien/\(u.ids["klein.mkv"]!)/stream").status == 200)
        }
    }

    @Test func ohneTLSUndFalscherPin() async throws {
        try await Self.mitServer { u in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
            p.arguments = ["-s", "-k", "--pinnedpubkey", "sha256//AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=", "-o", "/dev/null", u.url("/api/v1/server")]
            try await p.laufenLassen()
            #expect(p.terminationStatus == 90)  // CURLE_SSL_PINNEDPUBKEYNOTMATCH
        }
    }
}
