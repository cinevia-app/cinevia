import Beispielkatalog
import FilmhortMCP
import FilmhortProtokoll
#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif
import SocketHTTP
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

// MCP-Beispielserver: In-Memory-Katalog mit sechs Titeln, Streamable HTTP unter /mcp und die REST-Schicht
// der Stufen A bis C unter /api/v1 (Beispielrest; synthetische Datei-Bytes) fuer die Konformitaetspruefung.
//
//   mcp-beispielserver [--host 127.0.0.1] [--port 8765] [--token GEHEIM] [--testmedien pruefen/testmedien]
//   mcp-beispielserver --demo <ordner> --testmedien pruefen/testmedien   # Demo-Katalog statt Beispieldaten (Demo.swift)
//   mcp-beispielserver --werkzeuge     # tools/list als JSON ausgeben (fuer protokoll/mcp.md)
//   mcp-beispielserver --anfragen-je-sekunde 20   # Anfragegrenze je Token wie am Server (Spitze das Dreifache), 0 = aus (Standard 20)
//   mcp-beispielserver --synthetisch 10000   # Lasttest: synthetische Titel dazu (50 Serien zu 20 Folgen)
//   mcp-beispielserver --aushandeln tit-0006 ger-schlafzimmer   # AushandelnAntwort als JSON (fuer openapi.yaml)
//   mcp-beispielserver --umwandler-demo   # simulierter Umwandler erkennt Bilduntertitel (untertitel_erkennen, Erkennen.swift)
//   mcp-beispielserver --umwandler-ohne-tesseract   # derselbe meldet fehlt: tesseract, untertitel_erkennen wartet
//
// Token auch ueber die Umgebungsvariable MCP_TOKEN. Mit --testmedien kommen die synthetischen Medien aus
// pruefen/testmedien.sh als weitere Titel dazu, mit echten Bytes, Technik und Kapiteln aus den Sollwerten.

func meldung(_ s: String) {
    let zeit = Date().formatted(.iso8601.time(includingFractionalSeconds: true))
    fehlerausgabe("[\(zeit)] \(s)\n")
}

var host = "127.0.0.1"
var port: UInt16 = 8765
var token = ProcessInfo.processInfo.environment["MCP_TOKEN"]
var nurWerkzeuge = false
var aushandeln: (titel: String, geraet: String)?
var testmedienOrdner: String?
/// Demo-Katalog (Demo.swift): katalog.json und poster/ in diesem Ordner, braucht --testmedien
var demoOrdner: String?
var synthetisch: Int?
var anfragenJeSekunde = 20
/// Simulierter Umwandler fuer untertitel_erkennen (Erkennen.swift)
var umwandlerDemo: UmwandlerDemo?
var argumente = CommandLine.arguments.dropFirst().makeIterator()
while let a = argumente.next() {
    switch a {
    case "--host": host = argumente.next() ?? host
    case "--port": port = argumente.next().flatMap(UInt16.init) ?? port
    case "--token": token = argumente.next()
    case "--werkzeuge": nurWerkzeuge = true
    case "--testmedien": testmedienOrdner = argumente.next()
    case "--demo": demoOrdner = argumente.next()
    case "--anfragen-je-sekunde": anfragenJeSekunde = argumente.next().flatMap { Int($0) } ?? anfragenJeSekunde
    case "--synthetisch": synthetisch = argumente.next().flatMap { Int($0) }
    case "--umwandler-demo": umwandlerDemo = UmwandlerDemo()
    case "--umwandler-ohne-tesseract": umwandlerDemo = UmwandlerDemo(tesseract: false)
    case "--aushandeln":
        guard let t = argumente.next(), let g = argumente.next() else { meldung("--aushandeln <titel_id> <geraet_id>"); exit(2) }
        aushandeln = (t, g)
    case "-h", "--hilfe", "--help":
        print("mcp-beispielserver [--host 127.0.0.1] [--port 8765] [--token GEHEIM] [--testmedien ORDNER] [--werkzeuge]")
        exit(0)
    default:
        meldung("Unbekanntes Argument \(a)")
        exit(2)
    }
}

var testmedien: [Testmedium] = []
if let ordner = testmedienOrdner {
    do {
        testmedien = try Testmedien.lade(ordner: ordner)
        meldung("Testmedien: \(testmedien.count) aus \(ordner) (\(testmedien.map { "\($0.titel.id) \($0.name)" }.joined(separator: ", ")))")
    } catch {
        meldung("Testmedien in \(ordner) nicht lesbar: \(error)")
        exit(2)
    }
}
let katalog: Katalog
if let ordner = demoOrdner {
    do {
        let demo = try Demo.lade(ordner: ordner, testmedien: testmedien)
        meldung("Demo-Katalog: \(demo.titel.count) Titel, \(demo.fortschritte.count) Staende aus \(ordner)")
        katalog = Katalog(demo: demo)
    } catch {
        meldung("Demo-Katalog in \(ordner) nicht lesbar: \(error)")
        exit(2)
    }
} else {
    katalog = synthetisch.map { Katalog.synthetisch($0) } ?? Katalog(testmedien: testmedien)
}

await katalog.umwandlerDemoSetzen(umwandlerDemo)

if let (titel, geraet) = aushandeln {
    do {
        let antwort = try await katalog.handleAus(titelID: titel, geraetID: geraet)
        print(try JSONWert.aus(antwort).jsonText(huebsch: true))
        exit(0)
    } catch {
        meldung("\(error)")
        exit(1)
    }
}
let transport = await Beispielserver.baue(katalog: katalog, token: token, protokoll: { meldung("mcp: \($0)") })

if nurWerkzeuge {
    let liste = await transport.server.bearbeiteAnfrage(["jsonrpc": "2.0", "id": 1, "method": "tools/list"], sitzung: nil)
    print(liste["result"]!.jsonText(huebsch: true))
    exit(0)
}

let rest = Beispielrest(katalog: katalog, token: token, protokoll: { meldung("rest: \($0)") })
await rest.grenzeSetzen(jeSekunde: anfragenJeSekunde, spitze: anfragenJeSekunde * 3)
let http = SocketHTTPServer(host: host, port: port, protokoll: { meldung("http: \($0)") }) { anfrage in
    Beispielrest.zustaendig(anfrage) ? await rest.bearbeite(anfrage) : await transport.bearbeite(anfrage)
}
do {
    try http.starte()
} catch {
    meldung("Start fehlgeschlagen: \(error)")
    exit(1)
}
meldung("MCP-Beispielserver auf http://\(host):\(http.port)/mcp, REST unter /api/v1 (Token: \(token == nil ? "aus" : "an"), Protokoll \(MCPServer.protokollVersionen.joined(separator: ", ")), zustandslos ab 2026-07-28)")
while true { try? await Task.sleep(for: .seconds(3600)) }
