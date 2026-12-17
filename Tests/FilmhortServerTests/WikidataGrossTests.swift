import Foundation
import Testing
@testable import filmhort_server

/// Nachstellung des Pi-Befunds (Sitzung 10): Metadaten fuer viele Objekte mit dem eigenen Client.
/// Nur mit FILMHORT_NETZ=1 und FILMHORT_OBJEKTE="Q1 Q2 ...".
@Suite("Wikidata: grosse Antworten", .timeLimit(.minutes(5)))
struct WikidataGrossTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["FILMHORT_NETZ"] == "1" && ProcessInfo.processInfo.environment["FILMHORT_OBJEKTE"] != nil))
    func vieleObjekte() async throws {
        let objekte = ProcessInfo.processInfo.environment["FILMHORT_OBJEKTE"]!.split(separator: " ").map(String.init)
        var i = 0
        while i < objekte.count {
            let teil = Array(objekte[i..<min(i + 25, objekte.count)])
            let url = "https://query.wikidata.org/sparql?format=json&query=" + Abruf.kodiert(Abgleich.metadatenSparql(teil))
            let a = try await Abruf.holen(url, kopf: [("Accept", "application/sparql-results+json")], zeitlimit: .seconds(65))
            let ok = (try? JSONDecoder().decode(Abgleich.SparqlAntwort.self, from: Data(a.koerper))) != nil
            print("Stapel \(i / 25): Status \(a.status), \(a.koerper.count) Bytes, JSON \(ok ? "ok" : "KAPUTT"), Ende: \(String(decoding: a.koerper.suffix(40), as: UTF8.self).replacingOccurrences(of: "\n", with: " "))")
            i += 25
        }
    }
}
