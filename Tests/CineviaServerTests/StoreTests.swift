import Foundation
import NIOConcurrencyHelpers
import Testing
@testable import cinevia_server

/// Pi finding in session 10: a Wikidata response broke off after 256 KiB, arrived as a 200 and sat in the cache
/// for 30 days. Now: check the content, remember only valid responses, fetch invalid ones again.
@Suite("Store: incomplete responses", .timeLimit(.minutes(2)))
struct StoreTests {
    static let whole = #"{"results":{"bindings":[]}}"#
    static let half = #"{"results":{"bindi"#

    @Test func truncatedJSONIsNewFetched() async throws {
        try await withTempDirectory { v in
            let store = try Store(directory: v)
            store.pauseWithoutSpec = 1
            let n = NIOLockedValueBox(0)
            store.fetcher = { _, _, _ in
                let i = n.withLockedValue { $0 += 1; return $0 }
                return .init(status: 200, type: "application/sparql-results+json", body: Array((i == 1 ? Self.half : Self.whole).utf8))
            }
            let r = try await store.text("https://query.wikidata.org/sparql?a", distance: .milliseconds(10), valid: Lookup.isJSON)
            #expect(r.status == 200 && r.text == Self.whole && n.withLockedValue { $0 } == 2)
            // now from the cache
            _ = try await store.text("https://query.wikidata.org/sparql?a", distance: .milliseconds(10), valid: Lookup.isJSON)
            #expect(n.withLockedValue { $0 } == 2)
        }
    }

    @Test func alwaysTruncatedReturnsErrorAndRemembersNothing() async throws {
        try await withTempDirectory { v in
            let store = try Store(directory: v)
            store.pauseWithoutSpec = 1
            store.fetcher = { _, _, _ in .init(status: 200, type: "text/html", body: Array("<html>\n<body>Too many requests".utf8)) }
            do {
                _ = try await store.text("https://query.wikidata.org/sparql?b", distance: .milliseconds(10), valid: Lookup.isJSON)
                Issue.record("no error")
            } catch let f as Store.Invalid {
                #expect(f.status == 200 && f.type == "text/html" && f.start == "<html> <body>Too many requests")
                #expect("\(f)".contains("query.wikidata.org: Status 200, text/html"))
            }
            #expect(try store.item("https://query.wikidata.org/sparql?b") == nil)
        }
    }

    /// A broken entry that is already stored (as on the Pi) counts as not present.
    @Test func brokenItemInMemory() async throws {
        try await withTempDirectory { v in
            let store = try Store(directory: v)
            let n = NIOLockedValueBox(0)
            store.fetcher = { _, _, _ in
                let i = n.withLockedValue { $0 += 1; return $0 }
                return .init(status: 200, body: Array((i == 1 ? Self.half : Self.whole).utf8))
            }
            _ = try await store.text("https://query.wikidata.org/sparql?c", distance: .milliseconds(10))   // remembered without a check
            let r = try await store.text("https://query.wikidata.org/sparql?c", distance: .milliseconds(10), valid: Lookup.isJSON)
            #expect(r.text == Self.whole && n.withLockedValue { $0 } == 2)
        }
    }

    @Test func errorStatusWithBodyStart() async throws {
        try await withTempDirectory { v in
            let store = try Store(directory: v)
            store.pauseWithoutSpec = 1
            store.fetcher = { _, _, _ in .init(status: 403, type: "text/html", body: Array("<!DOCTYPE html><title>Forbidden</title>".utf8)) }
            let a = Lookup(store: store, tmdbKey: nil)
            do {
                _ = try await a.wikidataText("SELECT 1")
                Issue.record("no error")
            } catch {
                #expect("\(error)" == "Wikidata responds 403: <!DOCTYPE html><title>Forbidden</title>")
            }
        }
    }

    @Test func userAgentAfterWikimediaPolicy() {
        let old = Fetch.contact
        defer { Fetch.contact = old }
        Fetch.contact = "ops@example.org"
        #expect(Fetch.identifier == "Cinevia/\(Version.number) (media server; ops@example.org) swift-nio/2")
    }

    @Test func configurationWithContact() throws {
        let k = try JSONDecoder().decode(PartialConfiguration.self, from: Data(#"{"lookupContact": "me@example.org"}"#.utf8))
        var c = Configuration()
        k.apply(on: &c)
        #expect(c.lookupContact == "me@example.org")

    }
}
