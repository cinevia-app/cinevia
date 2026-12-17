import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_server

/// Server-Sitzung 57: Originaltitel ohne passende Originalsprache (Liste 57 Punkt 5). Die Abfrage nach Kennung bringt
/// alle Werte von P1476 und die Codes von P364; gewaehlt wird in Swift, der Treffer der Abfrage hat Vorrang.
@Suite("Abgleich: Originaltitel-Rueckfall", .timeLimit(.minutes(2)))
struct AbgleichSitzung57Tests {
    static func zeile(_ q: String, label: String, original: String? = nil, jeder: (String, String)? = nil, code: String? = nil) -> String {
        var f = [#""item":{"value":"http://www.wikidata.org/entity/\#(q)"}"#, #""itemLabel":{"value":"\#(label)"}"#,
                 #""typ":{"value":"http://www.wikidata.org/entity/Q11424"}"#]
        if let original { f.append(#""original":{"xml:lang":"en","value":"\#(original)"}"#) }
        if let jeder { f.append(#""jeder":{"xml:lang":"\#(jeder.1)","value":"\#(jeder.0)"}"#) }
        if let code { f.append(#""uc1":{"value":"\#(code)"}"#) }
        return "{" + f.joined(separator: ",") + "}"
    }

    static func kandidaten(_ zeilen: [String]) throws -> [String: String?] {
        let json = #"{"results":{"bindings":["# + zeilen.joined(separator: ",") + "]}}"
        return Dictionary(uniqueKeysWithValues: try Abgleich.kandidaten(sparql: json).map { ($0.wikidataId ?? "", $0.originaltitel) })
    }

    @Test func rueckfallInSwift() throws {
        let k = try Self.kandidaten([
            // Originalsprache "amerikanisches Englisch" (en-us), Titel in en: die Abfrage findet nichts, Swift schon
            Self.zeile("Q3001", label: "Zerbrechlich", jeder: ("Breaking Point", "en"), code: "en-us"),
            Self.zeile("Q3001", label: "Zerbrechlich", jeder: ("Point de rupture", "fr"), code: "en-us"),
            // ohne P364: der einzige Wert (derselbe Text in zwei Sprachen)
            Self.zeile("Q3002", label: "Der Hase", jeder: ("Big Rabbit", "en")),
            Self.zeile("Q3002", label: "Der Hase", jeder: ("Big Rabbit", "nl")),
            // ohne P364, mehrere verschiedene: keiner (kein beliebiger)
            Self.zeile("Q3003", label: "Sternreich III", jeder: ("스타워즈", "ko")),
            Self.zeile("Q3003", label: "Sternreich III", jeder: ("Sternreich Episode III", "en")),
            // der Treffer der Abfrage hat Vorrang vor dem Rueckfall
            Self.zeile("Q3004", label: "Parasit", original: "Gisaengchung", jeder: ("Parasite", "en"), code: "ko"),
            // gleich der Bezeichnung: kein Originaltitel
            Self.zeile("Q3005", label: "Gattaca", jeder: ("Gattaca", "en"), code: "en"),
        ])
        #expect(k["Q3001"] == "Breaking Point")
        #expect(k["Q3002"] == "Big Rabbit")
        #expect(k["Q3003"] == .some(nil))
        #expect(k["Q3004"] == "Gisaengchung")
        #expect(k["Q3005"] == .some(nil))
        #expect(Abgleich.originaltitelRueckfall([("Mad Max", "en")], ursprachen: ["en-au"]) == "Mad Max")
        #expect(Abgleich.originaltitelRueckfall([("A", "en"), ("B", "fr")], ursprachen: ["zxx"]) == nil)
        #expect(Abgleich.originaltitelRueckfall([("A", "en"), ("B", "ja")], ursprachen: ["jpn"]) == "B")
        #expect(Abgleich.originaltitelRueckfall([], ursprachen: ["en"]) == nil)
    }

    /// Alle Titel je Sprache nur bei der Abfrage nach Kennung; die Suche bleibt bei einer Zeile je Film.
    @Test func abfrage() {
        let kennung = Abgleich.sparql(wikidataId: "Q42051"), tmdb = Abgleich.sparql(tmdbId: 1895), suche = Abgleich.sparql(suche: "Sternreich")
        #expect(kennung.contains("OPTIONAL { ?item wdt:P1476 ?jeder }") && kennung.contains("?jeder ?uc1 ?uc2 WHERE"))
        #expect(tmdb.contains("?item wdt:P1476 ?jeder"))
        #expect(!suche.contains("?jeder") && !suche.contains("?uc1"))
        for q in [kennung, tmdb, suche] { #expect(q.contains("?item wdt:P1476 ?original . ?item wdt:P364 ?ursprache")) }
    }
}
