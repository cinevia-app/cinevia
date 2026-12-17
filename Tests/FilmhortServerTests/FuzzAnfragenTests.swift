#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
import FilmhortProtokoll
import Foundation
import NIOCore
import Testing
@testable import filmhort_server

/// Mutations-Tests der HTTP-Seite (Server-Sitzung 51, Auftrag 45 Punkt 2): der Server steht im Heimnetz, oft fuer alle
/// im WLAN sichtbar, und muss fremde oder kaputte Anfragen aushalten. Drei Ziele wie `FuzzLeserTests` (fester Keim,
/// `FILMHORT_FUZZ=1` lang, `FILMHORT_FUZZ_KEIM`, `FILMHORT_FUZZ_FALL`):
/// - `zielUndAbfrage`: Pfad- und Abfragezerlegung (`Ziel(uri:)`, `Abfrage`) mit Prozent-Kodierung, `..`, Unicode.
/// - `bereich`: Range-Kopf gegen beliebige Groessen; ein Teil liegt immer in der Datei, nie ein leerer Bereich.
/// - `anfragenAmServer`: rohe, mutierte HTTP-Anfragen an einen Wegwerf-Server (ohne TLS, 127.0.0.1) fuer die Wege,
///   die seit Sitzung 43 dazugekommen sind: Auftraege (`untertitel_erkennen`, Einlesen einer Quelle), Ergebnis vom
///   Umwandler, HLS mit Anlauf, Range, Inhalt eines Abbilds, Kopplung, Aushandeln, MCP. Erwartet: jede Anfrage endet
///   mit einer Antwort oder einem Schliessen (kein Haenger), keine 5xx ausser 501 und 503, `/gesundheit` antwortet weiter,
///   keine Verbindung bleibt haengen, und das Log waechst hoechstens um zwei Zeilen je Anfrage.
/// - `sicherungMitKaputtemStand`: Trockenlauf der Wiederherstellung (Sicherung pruefen) mit mutiertem `stand.json`.
@Suite("Mutations-Tests der Anfragen", .serialized, .timeLimit(.minutes(30)))
struct FuzzAnfragenTests {
    /// Rechenzeit dieses Threads in Sekunden (fuer synchrone Aufrufe: misst Arbeit, nicht Warten auf einen Kern).
    static func threadZeit() -> Double {
        var t = timespec()
        clock_gettime(CLOCK_THREAD_CPUTIME_ID, &t)
        return Double(t.tv_sec) + Double(t.tv_nsec) / 1e9
    }

    typealias Zufall = FuzzLeserTests.Zufall
    static let lang = FuzzLeserTests.lang
    static let faelle = lang ? 20000 : 300
    static let keim = FuzzLeserTests.keim
    static let nurFall = FuzzLeserTests.nurFall
    /// Hoechstens so lange je Ziel (`FILMHORT_FUZZ_SEKUNDEN`); die Suite bleibt damit im langen Lauf unter 10 Minuten.
    static let budget: Double = ProcessInfo.processInfo.environment["FILMHORT_FUZZ_SEKUNDEN"].flatMap(Double.init) ?? (lang ? 120 : 60)
    /// Rohe Anfragen kosten bis zu einigen Sekunden je Fall (Warten auf den Rest eines Koerpers): kurz nur 80.
    static let anfragenFaelle = lang ? faelle : 80

    static func zufall(_ name: String) -> Zufall {
        Zufall(s: keim ^ UInt64(truncatingIfNeeded: name.utf8.reduce(0) { $0 &* 31 &+ Int($1) }))
    }

    /// Stuecke, die Angreifer gern in Pfade, Koepfe und Koerper setzen.
    static let boese: [String] = [
        "..", "%2e%2e", "%2E%2E%2F", "..%2f..%2f", "%00", "%", "%zz", "%c0%af", "%ff%fe", "\u{00E4}", "\u{2028}", "\u{1F3AC}",
        "/", "//", "\\..\\", "?", "&", "=", "#", "*", "\r\n", "\r\nX-Boese: 1", " ", "\t", "\"", "{", "}", "[", "]",
        "-1", "0", "18446744073709551616", "99999999999999999999", "1e309", "NaN", "null", "true", "\u{FEFF}",
        "bytes=0-0,1-1,2-2,3-3,4-4", "bytes=-0", "bytes=5-1", "bytes=-18446744073709551615", "chunked", "gzip",
    ]

    // MARK: Pfad und Abfrage

    @Test func zielUndAbfrage() {
        let basis = ["/api/v1/dateien/dat-12/inhalt/BDMV/STREAM/00001.m2ts", "/api/v1/dateien/dat%2D12/hls/v-3.m4s?w=2&p=00001",
                     "/api/v1/titel?suche=Br%C3%BCcke&status=offen,fertig&seite=2", "/api/v1/auftraege/auf-7/ergebnis",
                     "/api/v1/quellen/q-1/scannen", "/api/v1/pairing/pair-1/bestaetigen", "/web/index.html",
                     "/api/v1/dateien/dat-1/untertitel/3/bilder/17?darstellung=ocr"]
        var z = Self.zufall("ziel")
        var arten: [String: Int] = [:]
        var funde: [String] = []
        let ende = Date().addingTimeInterval(Self.budget)
        for fall in 0..<(Self.faelle * 5) where Date() < ende {
            var s = basis.randomElement(using: &z)!
            for _ in 0..<Int.random(in: 1...4, using: &z) {
                let p = s.index(s.startIndex, offsetBy: Int.random(in: 0...s.count, using: &z))
                switch Int.random(in: 0..<4, using: &z) {
                case 0: s.insert(contentsOf: Self.boese.randomElement(using: &z)!, at: p)
                case 1: s = String(s[..<p])
                case 2: s.insert(contentsOf: String(repeating: Self.boese.randomElement(using: &z)!, count: Int.random(in: 1...2000, using: &z)), at: p)
                default: s.insert(Character(Unicode.Scalar(UInt8.random(in: 0...255, using: &z))), at: p)
                }
            }
            if let n = Self.nurFall, n != fall { continue }
            let start = Date()
            let ziel = Ziel(uri: s)
            let a = Abfrage(s)
            _ = a.alle("status"); _ = a.erster("suche")
            arten[ziel.map { $0.vorlage } ?? "nil", default: 0] += 1
            // Kennungen und innere Pfade bleiben Text (auch mit `%2F` darin): Kennungen sucht der Katalog in der Datenbank,
            // innere Pfade loest der Abbild-Leser im Abbild auf; beides erreicht das Dateisystem nie
            if let ziel, ziel.vorlage.isEmpty { funde.append("Fall \(fall): Ziel ohne Vorlage") }
            let d = Date().timeIntervalSince(start)
            if d > 0.5 { funde.append("Fall \(fall): \(String(format: "%.2f", d)) s fuer \(s.utf8.count) Bytes") }
        }
        print("Fuzz ziel: Keim \(Self.keim), \(arten.count) Vorlagen, nil \(arten["nil", default: 0])")
        #expect(funde.isEmpty, "\(funde.count) Fundstellen:\n\(funde.prefix(20).joined(separator: "\n"))")
    }

    // MARK: Range

    @Test func bereich() {
        var z = Self.zufall("bereich")
        var funde: [String] = []
        var arten: [String: Int] = [:]
        let ende = Date().addingTimeInterval(Self.budget)
        for fall in 0..<(Self.faelle * 20) where Date() < ende {
            let groesse: UInt64 = [0, 1, 2, 1000, 1 << 32, .max - 1, .max, UInt64.random(in: 0...(1 << 40), using: &z)].randomElement(using: &z)!
            var teile: [String] = []
            for _ in 0..<Int.random(in: 1...6, using: &z) {
                func zahl() -> String {
                    switch Int.random(in: 0..<6, using: &z) {
                    case 0: ""
                    case 1: String(UInt64.random(in: 0...2000, using: &z))
                    case 2: String(groesse &- UInt64.random(in: 0...2, using: &z))
                    case 3: "18446744073709551615"
                    case 4: "99999999999999999999999"
                    default: Self.boese.randomElement(using: &z)!
                    }
                }
                teile.append("\(zahl())-\(zahl())")
            }
            var kopf = (Bool.random(using: &z) ? "bytes=" : ["Bytes = ", "bytes", "=", "items=", " bytes=\t"].randomElement(using: &z)!) + teile.joined(separator: [",", ", ", ",,"].randomElement(using: &z)!)
            if Int.random(in: 0..<10, using: &z) == 0 { kopf = "bytes=" + (0..<5000).map { "\($0 * 2)-\($0 * 2)" }.joined(separator: ",") }
            if let n = Self.nurFall, n != fall { continue }
            // CPU-Zeit des Threads, nicht die Uhr: unter Last (CI 31044: 32 Faelle "langsam") wartet der Aufruf, ohne
            // zu arbeiten; ein quadratischer Zerleger braucht auch so mehr als 0,5 s Rechenzeit
            let start = Self.threadZeit()
            let r = Bereichsanfrage.auswerten(kopf, groesse: groesse)
            if Self.threadZeit() - start > 0.5 { funde.append("Fall \(fall): langsam (\(kopf.utf8.count) Bytes)") }
            switch r {
            case .ganz: arten["ganz", default: 0] += 1
            case .unerfuellbar: arten["416", default: 0] += 1
            case let .teil(b):
                arten["teil", default: 0] += 1
                if groesse == 0 || b.upperBound >= groesse { funde.append("Fall \(fall): \(b) bei Groesse \(groesse) aus \(kopf.prefix(80))") }
            }
        }
        print("Fuzz bereich: Keim \(Self.keim), \(arten.sorted { $0.key < $1.key })")
        #expect(funde.isEmpty, "\(funde.count) Fundstellen:\n\(funde.prefix(20).joined(separator: "\n"))")
    }

    // MARK: Rohe Anfragen an einen Wegwerf-Server

    /// 501 `nicht_unterstuetzt` (HLS oder Inhalt fuer eine Fassung, die das nicht hergibt, openapi.yaml) und 503 sind
    /// Antworten des Protokolls; jede andere 5xx ist eine Fundstelle.
    static let erlaubt5xx: Set<Int> = [501, 503]

    /// Ergebnis einer rohen Anfrage: Status (nil = keine Statuszeile), ob der Server schloss, ob sie haengen blieb.
    struct Ausgang { var status: Int?; var zu: Bool; var haengt: Bool; var sekunden: Double }

    /// Schickt Bytes ueber eine neue Verbindung und liest, bis die Antwort vollstaendig ist (Content-Length oder
    /// letzter Chunk) oder der Server schliesst. Kommt nach `warten` nichts, schliesst der Client seine Senderichtung
    /// (wie ein Client, der aufgibt); bleibt die Verbindung danach noch `danach` Sekunden offen, haengt sie.
    static func roh(port: Int, _ daten: [UInt8], warten: Double = 1.5, danach: Double = 6) -> Ausgang {
        let start = Date()
        let fd = socket(AF_INET, tcpSocketTyp, 0)
        defer { close(fd) }
        var a = sockaddr_in()
        a.sin_family = sa_family_t(AF_INET)
        a.sin_port = in_port_t(UInt16(port).bigEndian)
        a.sin_addr.s_addr = inet_addr("127.0.0.1")
        let r = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard r == 0 else { return Ausgang(status: nil, zu: true, haengt: false, sekunden: 0) }
        var t = timeval(tv_sec: 0, tv_usec: 100_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &t, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &t, socklen_t(MemoryLayout<timeval>.size))
        var eins: Int32 = 1
        #if canImport(Darwin)
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &eins, socklen_t(MemoryLayout<Int32>.size))
        #endif
        _ = eins
        var gesendet = 0
        while gesendet < daten.count {
            let n = daten[gesendet...].withUnsafeBytes { send(fd, $0.baseAddress, $0.count, Self.ohneSignal) }
            if n <= 0 { break }   // Server liest nicht mehr (zu oder Grenze): zaehlt unten
            gesendet += n
        }
        var antwort: [UInt8] = []
        var b = [UInt8](repeating: 0, count: 65536)
        var aufgegeben = false
        var zuletzt = Date()
        while true {
            let n = recv(fd, &b, b.count, 0)
            if n == 0 || (n < 0 && errno != EAGAIN && errno != EWOULDBLOCK) {
                return Ausgang(status: status(antwort), zu: true, haengt: false, sekunden: Date().timeIntervalSince(start))
            }
            if n > 0 {
                antwort += b[0..<n]
                zuletzt = Date()
                if fertig(antwort) || antwort.count > 32 << 20 {
                    return Ausgang(status: status(antwort), zu: false, haengt: false, sekunden: Date().timeIntervalSince(start))
                }
                continue
            }
            let still = Date().timeIntervalSince(zuletzt)
            if !aufgegeben, still > warten {
                shutdown(fd, Int32(SHUT_WR))
                aufgegeben = true
                zuletzt = Date()
            } else if aufgegeben, still > danach {
                return Ausgang(status: status(antwort), zu: false, haengt: true, sekunden: Date().timeIntervalSince(start))
            }
        }
    }

    #if canImport(Darwin)
    static let ohneSignal: Int32 = 0
    #else
    static let ohneSignal = Int32(MSG_NOSIGNAL)
    #endif

    static func status(_ a: [UInt8]) -> Int? {
        guard a.count >= 12, a.starts(with: Array("HTTP/1.1 ".utf8)) else { return nil }
        return Int(String(decoding: a[9..<12], as: UTF8.self))
    }

    /// Antwort vollstaendig: Kopf da und Koerper nach Content-Length, Chunk-Ende oder ohne Koerper (204, 304, HEAD).
    static func fertig(_ a: [UInt8]) -> Bool {
        guard let ende = a.indices.dropLast(3).first(where: { a[$0] == 13 && a[$0 + 1] == 10 && a[$0 + 2] == 13 && a[$0 + 3] == 10 }) else { return false }
        let kopf = String(decoding: a[..<ende], as: UTF8.self).lowercased()
        let rest = a.count - ende - 4
        if let z = kopf.split(separator: "\r\n").first(where: { $0.hasPrefix("content-length:") }) {
            return rest >= Int(z.dropFirst(15).ohneRand(" ")) ?? 0
        }
        if kopf.contains("transfer-encoding: chunked") {
            return a.count >= 5 && Array(a.suffix(5)) == Array("0\r\n\r\n".utf8)
        }
        return [204, 304].contains(status(a) ?? 0)
    }

    /// Ausgangsanfragen; `T` ist das Token, `D`/`A`/`Q` eine Datei, ein Abbild und die Quelle.
    static func ausgang(_ u: HTTPTests.Umgebung, quelle: String) -> [String] {
        let d = u.ids["klein.mkv"]!, g = u.ids["gross.m2ts"]!
        func json(_ m: String, _ p: String, _ k: String, token: Bool = true) -> String {
            "\(m) \(p) HTTP/1.1\r\nHost: x\r\n\(token ? "Authorization: Bearer \(u.token)\r\n" : "")Content-Type: application/json\r\nContent-Length: \(k.utf8.count)\r\n\r\n\(k)"
        }
        func get(_ p: String, _ kopf: String = "") -> String {
            "GET \(p) HTTP/1.1\r\nHost: x\r\nAuthorization: Bearer \(u.token)\r\n\(kopf)\r\n"
        }
        return [
            get("/api/v1/titel?suche=klein&status=offen,fertig&anzahl=5"),
            get("/api/v1/dateien/\(g)/stream", "Range: bytes=4500000000-4500000099\r\n"),
            get("/api/v1/dateien/\(d)/stream", "Range: bytes=-100, 5-7\r\n"),
            get("/api/v1/dateien/\(d)/hls/master.m3u8"),
            get("/api/v1/dateien/\(d)/hls/v-1.m4s?w=1", "Range: bytes=0-10\r\n"),
            get("/api/v1/dateien/\(g)/inhalt/BDMV/index.bdmv"),
            get("/api/v1/dateien/\(d)/untertitel/2/bilder/1?darstellung=ocr"),
            json("POST", "/api/v1/auftraege", #"{"art": "untertitel_erkennen", "datei_id": "\#(d)", "parameter": {"spur": 2, "format": "srt", "tesseract_sprache": "deu"}}"#),
            json("POST", "/api/v1/auftraege", #"{"art": "ton_umwandeln", "datei_id": "\#(g)", "parameter": {"spuren": [1, 2], "ziel": {"bildrate": 25}}}"#),
            json("POST", "/api/v1/quellen/\(quelle)/scannen", "{}"),
            json("PUT", "/api/v1/auftraege/auf-1/ergebnis", #"{"datei": "klein.de.srt", "spur": {"sprache": "de"}}"#),
            json("POST", "/api/v1/auftraege/auf-1/fortschritt", #"{"anteil": 0.5, "meldung": "x"}"#),
            json("POST", "/api/v1/pairing", #"{"geraet_name": "Fuzz", "geraet_art": "tv", "plattform": "tvos", "client": {"name": "f", "version": "1"}}"#, token: false),
            json("POST", "/api/v1/pairing/pair-0123456789abcdef/bestaetigen", #"{"code": "123456"}"#, token: false),
            json("POST", "/api/v1/wiedergabe/aushandeln", #"{"datei_id": "\#(d)", "faehigkeiten": {"container": ["mp4"], "video": ["h264"], "ton": ["aac"]}}"#),
            json("POST", "/mcp", #"{"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": "titel_suchen", "arguments": {"suche": "klein"}}}"#),
            json("POST", "/api/v1/auftraege/stapel", #"{"art": "ton_umwandeln", "titel_ids": ["tit-1"], "parameter": {}}"#),
            "GET /api/v1/gesundheit HTTP/1.1\r\nHost: x\r\n\r\n",
        ]
    }

    /// Mutation einer Anfrage: Bytes wie bei den Lesern, dazu boese Stuecke, Kopien von Zeilen, falsche Laengen,
    /// lange Kopfzeilen und Pipelining.
    static func mutiert(_ z: inout Zufall, _ s: String) -> [UInt8] {
        var b = Array(s.utf8)
        for _ in 0..<Int.random(in: 1...3, using: &z) {
            let p = Int.random(in: 0...b.count, using: &z)
            switch Int.random(in: 0..<9, using: &z) {
            case 0, 1: b = FuzzLeserTests.mutiert(&z, b)
            case 2: b.insert(contentsOf: Array(Self.boese.randomElement(using: &z)!.utf8), at: p)
            case 3: b.insert(contentsOf: Array("Content-Length: \(["0", "1", "-1", "99999", "18446744073709551616", " 5", "5, 5"].randomElement(using: &z)!)\r\n".utf8), at: min(p, b.count))
            case 4: b.insert(contentsOf: Array("X-Lang: \(String(repeating: "a", count: Int.random(in: 1000...70000, using: &z)))\r\n".utf8), at: min(p, b.count))
            case 5:   // eine Zeile verdoppeln
                let zeilen = String(decoding: b, as: UTF8.self).components(separatedBy: "\r\n")
                if zeilen.count > 2 {
                    var n = zeilen
                    let i = Int.random(in: 1..<(zeilen.count - 1), using: &z)
                    n.insert(zeilen[i], at: i)
                    b = Array(n.joined(separator: "\r\n").utf8)
                }
            case 6: b += b   // Pipelining derselben Anfrage
            case 7: b.insert(contentsOf: Array("Transfer-Encoding: chunked\r\n".utf8), at: min(p, b.count))
            default: b = Array(b.prefix(p))
            }
        }
        return b
    }

    @Test func anfragenAmServer() async throws {
        try await HTTPTests.mitServer(tls: false, kopplungen: Kopplungen()) { u in
            let port = u.kanal.localAddress!.port!
            let quelle = try u.dienste.katalog.quellenAuskunft().first?.id ?? "q-1"
            let ausgang = Self.ausgang(u, quelle: quelle)
            // Die Ausgangsanfragen selbst: Antwort ohne 5xx
            // Hier geht es um "kein 5xx", nicht um Haenger: 10 s Zeit. Mit 1,5 s blieb unter Linux bei voller
            // Testlast eine Antwort aus (der Client schloss seine Senderichtung, der Server die Verbindung).
            for a in ausgang {
                let r = Self.roh(port: port, Array(a.utf8), warten: 10)
                #expect(r.status.map { $0 < 500 || Self.erlaubt5xx.contains($0) } == true, "\(a.prefix(70)): \(String(describing: r.status))")
            }
            let vorher = u.mitschrift.alle.count
            var z = Self.zufall("anfragen")
            var funde: [String] = []
            var arten: [String: Int] = [:]
            let ende = Date().addingTimeInterval(Self.budget)
            var n = 0
            for fall in 0..<Self.anfragenFaelle where Date() < ende {
                let i = Int.random(in: 0..<ausgang.count, using: &z)
                let m = Self.mutiert(&z, ausgang[i])
                if let nf = Self.nurFall {
                    guard fall == nf else { continue }
                    print("Fall \(nf): \(String(decoding: m.prefix(2000), as: UTF8.self).debugDescription)")
                }
                n += 1
                let r = Self.roh(port: port, m)
                arten[r.status.map(String.init) ?? (r.zu ? "zu" : "offen"), default: 0] += 1
                if r.haengt { funde.append("Fall \(fall) (Ausgang \(i)): haengt nach \(String(format: "%.1f", r.sekunden)) s") }
                if let s = r.status, s >= 500, !Self.erlaubt5xx.contains(s) { funde.append("Fall \(fall) (Ausgang \(i)): \(s)") }
                if fall % 50 == 49 {
                    let g = Self.roh(port: port, Array(ausgang.last!.utf8), warten: 5)
                    if g.status != 200 { funde.append("Fall \(fall): /gesundheit \(String(describing: g.status))") }
                }
            }
            // Keine Verbindung bleibt offen (alle Clients haben geschlossen)
            let bis = Date().addingTimeInterval(10)
            while u.dienste.verbindungen.offen > 0, Date() < bis { try await Task.sleep(for: .milliseconds(100)) }
            if u.dienste.verbindungen.offen > 0 { funde.append("\(u.dienste.verbindungen.offen) Verbindungen bleiben offen") }
            let zeilen = u.mitschrift.alle.count - vorher
            if zeilen > 2 * n + 50 { funde.append("\(zeilen) Logzeilen fuer \(n) Anfragen") }
            print("Fuzz anfragen: \(n) Faelle, Keim \(Self.keim), \(zeilen) Logzeilen, \(arten.sorted { $0.key < $1.key })")
            #expect(funde.isEmpty, "\(funde.count) Fundstellen:\n\(funde.prefix(20).joined(separator: "\n"))")
        }
    }

    // MARK: Sicherung pruefen

    @Test func sicherungMitKaputtemStand() async throws {
        try await mitTempVerzeichnis { v in
            let daten = v + "/daten"
            try FileManager.default.createDirectory(atPath: daten + "/tls", withIntermediateDirectories: true)
            _ = try Katalog(pfad: daten + "/katalog.sqlite")
            let zugang = try Zugang(pfad: daten + "/zugang.sqlite")
            _ = try zugang.anlegen(name: "Telefon", rechte: [.lesen], jetzt: 1_700_000_000)
            try Data("-----BEGIN PRIVATE KEY-----\nabc\n".utf8).write(to: URL(fileURLWithPath: daten + "/tls/schluessel.pem"))
            let (ordner, _) = try Sicherung.sichern(daten: daten, nach: v + "/sicherungen", jetzt: 1_762_745_400)
            let standPfad = ordner + "/stand.json"
            let sauber = try String(contentsOfFile: standPfad, encoding: .utf8)
            #expect(Sicherung.trockenlauf(ordner).0.ergebnis == SicherungGeprueft.ok)
            var z = Self.zufall("sicherung")
            var funde: [String] = []
            var arten: [String: Int] = [:]
            let ende = Date().addingTimeInterval(Self.budget)
            let ausserhalb = v + "/ausserhalb"
            for fall in 0..<(Self.faelle / 3) where Date() < ende {
                var m = sauber
                // Dateinamen gegen boese Namen tauschen oder Bytes aendern
                if Bool.random(using: &z), let r = m.range(of: "\"name\" *: *\"[^\"]*\"", options: .regularExpression) {
                    m.replaceSubrange(r, with: "\"name\":\"\(["../ausserhalb/x", "/etc/passwd", "tls/../../ausserhalb", "", ".", "a\\u0000b", "katalog.sqlite"].randomElement(using: &z)!)\"")
                } else {
                    m = String(decoding: FuzzLeserTests.mutiert(&z, Array(m.utf8)), as: UTF8.self)
                }
                if let nf = Self.nurFall, nf != fall { continue }
                try Data(m.utf8).write(to: URL(fileURLWithPath: standPfad))
                // Rechenzeit des Threads statt Uhr: der Trockenlauf ist synchron, und auf einem ausgelasteten Runner
                // wartet er laenger als 5 s auf Platte und Kern, ohne selbst langsam zu sein (CI 34119, "Fall 2: langsam").
                let start = Self.threadZeit()
                let (g, _) = Sicherung.trockenlauf(ordner)
                arten[g.befundCode ?? g.ergebnis, default: 0] += 1
                if Self.threadZeit() - start > 5 { funde.append("Fall \(fall): langsam") }
                if FileManager.default.fileExists(atPath: ausserhalb) { funde.append("Fall \(fall): ausserhalb geschrieben") }
                let reste = try FileManager.default.contentsOfDirectory(atPath: v + "/sicherungen").filter { $0.hasPrefix(Sicherung.pruefPraefix) }
                if !reste.isEmpty { funde.append("Fall \(fall): Wegwerf-Verzeichnis bleibt (\(reste))") }
            }
            print("Fuzz sicherung: Keim \(Self.keim), \(arten.sorted { $0.key < $1.key })")
            #expect(funde.isEmpty, "\(funde.count) Fundstellen:\n\(funde.prefix(20).joined(separator: "\n"))")
        }
    }
}
