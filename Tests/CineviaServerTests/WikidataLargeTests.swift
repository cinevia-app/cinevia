import Foundation
import Testing
@testable import cinevia_server

/// Reproduces the Pi finding (session 10): metadata for many items with our own client.
/// Only with CINEVIA_NETWORK=1 and CINEVIA_OBJECTS="Q1 Q2 ...".
@Suite("Wikidata: large responses", .timeLimit(.minutes(5)))
struct WikidataLargeTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CINEVIA_NETWORK"] == "1" && ProcessInfo.processInfo.environment["CINEVIA_OBJECTS"] != nil))
    func manyObjects() async throws {
        let objects = ProcessInfo.processInfo.environment["CINEVIA_OBJECTS"]!.split(separator: " ").map(String.init)
        var i = 0
        while i < objects.count {
            let part = Array(objects[i..<min(i + 25, objects.count)])
            let url = "https://query.wikidata.org/sparql?format=json&query=" + Fetch.encoded(Lookup.metadataSparql(part))
            let a = try await Fetch.fetch(url, header: [("Accept", "application/sparql-results+json")], timeout: .seconds(65))
            let ok = (try? JSONDecoder().decode(Lookup.SparqlResponse.self, from: Data(a.body))) != nil
            print("Batch \(i / 25): status \(a.status), \(a.body.count) bytes, JSON \(ok ? "ok" : "BROKEN"), end: \(String(decoding: a.body.suffix(40), as: UTF8.self).replacingOccurrences(of: "\n", with: " "))")
            i += 25
        }
    }
}
