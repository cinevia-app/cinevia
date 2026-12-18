import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

/// Server session 57: original title without a matching original language (list 57 item 5). The query by identifier returns
/// all values of P1476 and the codes of P364; the choice is made in Swift, the query's own match takes precedence.
@Suite("Lookup: original title fallback", .timeLimit(.minutes(2)))
struct LookupSession57Tests {
    static func line(_ q: String, label: String, original: String? = nil, every: (String, String)? = nil, code: String? = nil) -> String {
        var f = [#""item":{"value":"http://www.wikidata.org/entity/\#(q)"}"#, #""itemLabel":{"value":"\#(label)"}"#,
                 #""type":{"value":"http://www.wikidata.org/entity/Q11424"}"#]
        if let original { f.append(#""original":{"xml:lang":"en","value":"\#(original)"}"#) }
        if let every { f.append(#""every":{"xml:lang":"\#(every.1)","value":"\#(every.0)"}"#) }
        if let code { f.append(#""uc1":{"value":"\#(code)"}"#) }
        return "{" + f.joined(separator: ",") + "}"
    }

    static func candidates(_ lines: [String]) throws -> [String: String?] {
        let json = #"{"results":{"bindings":["# + lines.joined(separator: ",") + "]}}"
        return Dictionary(uniqueKeysWithValues: try Lookup.candidates(sparql: json).map { ($0.wikidataId ?? "", $0.originalTitle) })
    }

    @Test func fallbackInSwift() throws {
        let k = try Self.candidates([
            // original language "American English" (en-us), title in en: the query finds nothing, Swift does
            Self.line("Q3001", label: "Zerbrechlich", every: ("Breaking Point", "en"), code: "en-us"),
            Self.line("Q3001", label: "Zerbrechlich", every: ("Point de rupture", "fr"), code: "en-us"),
            // without P364: the only value (the same text in two languages)
            Self.line("Q3002", label: "Der Hase", every: ("Big Rabbit", "en")),   // language-check: german-data
            Self.line("Q3002", label: "Der Hase", every: ("Big Rabbit", "nl")),   // language-check: german-data
            // without P364, several different ones: none (not an arbitrary one)
            Self.line("Q3003", label: "Sternreich III", every: ("스타워즈", "ko")),
            Self.line("Q3003", label: "Sternreich III", every: ("Sternreich Episode III", "en")),
            // the query's match takes precedence over the fallback
            Self.line("Q3004", label: "Parasit", original: "Gisaengchung", every: ("Parasite", "en"), code: "ko"),
            // equal to the label: no original title
            Self.line("Q3005", label: "Gattaca", every: ("Gattaca", "en"), code: "en"),
        ])
        #expect(k["Q3001"] == "Breaking Point")
        #expect(k["Q3002"] == "Big Rabbit")
        #expect(k["Q3003"] == .some(nil))
        #expect(k["Q3004"] == "Gisaengchung")
        #expect(k["Q3005"] == .some(nil))
        #expect(Lookup.originalTitleFallback([("Mad Max", "en")], originalLanguages: ["en-au"]) == "Mad Max")
        #expect(Lookup.originalTitleFallback([("A", "en"), ("B", "fr")], originalLanguages: ["zxx"]) == nil)
        #expect(Lookup.originalTitleFallback([("A", "en"), ("B", "ja")], originalLanguages: ["jpn"]) == "B")   // language-check: german-data (ja = Japanese language code)
        #expect(Lookup.originalTitleFallback([], originalLanguages: ["en"]) == nil)
    }

    /// All titles per language only in the query by identifier; the search stays at one row per movie.
    @Test func query() {
        let identifier = Lookup.sparql(wikidataId: "Q42051"), tmdb = Lookup.sparql(tmdbId: 1895), search = Lookup.sparql(search: "Sternreich")
        #expect(identifier.contains("OPTIONAL { ?item wdt:P1476 ?every }") && identifier.contains("?every ?uc1 ?uc2 WHERE"))
        #expect(tmdb.contains("?item wdt:P1476 ?every"))
        #expect(!search.contains("?every") && !search.contains("?uc1"))
        for q in [identifier, tmdb, search] { #expect(q.contains("?item wdt:P1476 ?original . ?item wdt:P364 ?originalLanguage")) }
    }
}
