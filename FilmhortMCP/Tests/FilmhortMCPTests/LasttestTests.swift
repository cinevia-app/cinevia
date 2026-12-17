@testable import Beispielkatalog
import FilmhortMCP
import FilmhortProtokoll
import Foundation
import Testing

/// Lasttest des Beispielservers (offen.md 56): 10.000 synthetische Titel, REST im Prozess (ohne
/// Netz). Nur mit `FILMHORT_LAST=1`; Werte nach `<tmp>/filmhort-lasttest-beispiel.txt`.
@Suite("Lasttest Beispielserver (FILMHORT_LAST=1)", .serialized,
       .enabled(if: ProcessInfo.processInfo.environment["FILMHORT_LAST"] == "1"))
struct LasttestTests {
    @Test func zehntausendTitel() async throws {
        var t0 = Date()
        let k = Katalog.synthetisch(10_000)
        let r = Beispielrest(katalog: k, token: "geheim")
        var bericht = ["Katalog angelegt: \(Int(Date().timeIntervalSince(t0) * 1000)) ms"]
        let serie = try JSONWert.lies(await r.bearbeite(HTTPAnfrage(methode: "GET", pfad: "/api/v1/serien", kopf: ["Authorization": "Bearer geheim"])).koerper ?? Data())
        let sid = serie["eintraege"]?.liste?.first(where: { $0["titel"]?.text == "Serie 0" })?["id"]?.text ?? "?"
        let faelle = [
            ("titel, erste Seite", "/api/v1/titel?limit=50"),
            ("titel, limit 500", "/api/v1/titel?limit=500"),
            ("suche ein Wort", "/api/v1/titel?suche=spiegel&limit=50"),
            ("suche Tippfehler", "/api/v1/titel?suche=spigel&limit=50"),
            ("filter genre", "/api/v1/titel?genre=Q471839&limit=50"),
            ("filter genre+jahr+fsk", "/api/v1/titel?genre=Thriller&jahr_von=1980&jahr_bis=1999&fsk=12&limit=50"),
            ("sortierung jahr absteigend", "/api/v1/titel?sortierung=jahr&absteigend=true&limit=50"),
            ("serien", "/api/v1/serien"),
            ("serie folgen", "/api/v1/serien/\(sid)/folgen"),
            ("genres", "/api/v1/genres"),
            ("pruefen", "/api/v1/pruefen?limit=50"),
        ]
        for (name, pfad) in faelle {
            var zeiten: [Double] = []
            for _ in 0..<5 {
                t0 = Date()
                let a = await r.bearbeite(HTTPAnfrage(methode: "GET", pfad: pfad, kopf: ["Authorization": "Bearer geheim"]))
                zeiten.append(Date().timeIntervalSince(t0) * 1000)
                #expect(a.status == 200, "\(pfad)")
            }
            let s = zeiten.sorted()
            bericht.append("\(name.padding(toLength: 30, withPad: " ", startingAt: 0)) median \(Int(s[2].rounded())) ms, max \(Int(s[4].rounded())) ms   \(pfad)")
        }
        try (bericht.joined(separator: "\n") + "\n").write(toFile: NSTemporaryDirectory() + "filmhort-lasttest-beispiel.txt", atomically: true, encoding: .utf8)
        print("LASTTEST\n" + bericht.joined(separator: "\n"))
    }
}
