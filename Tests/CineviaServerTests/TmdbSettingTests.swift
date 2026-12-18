import CineviaProtocol
import Foundation
import NIOConcurrencyHelpers
import Testing
@testable import cinevia_server

/// TMDB as an optional setting (server session 65, owner 16.11.2026): the customer's own key via
/// `PATCH /settings`, never in responses, log or audit; the TMDB runtime as a second source; credit in the attribution.
@Suite("TMDB as a setting", .timeLimit(.minutes(2)))
struct TmdbSettingTests {
    static let key = String(repeating: "ab12", count: 8)

    @Test func changeAndCheck() throws {
        let a = try JSONDecoder().decode(SettingsChange.self, from: Data(#"{"tmdb_key": null}"#.utf8))
        #expect(a.tmdbKey == .delete && !a.empty)
        #expect(SettingsChange.known.contains("tmdb_key"))
        #expect(ServerSettings.changeable.contains("tmdb_key"))
        for wrong in ["short", "0123456789abcdef 0123456789abcdef", String(repeating: "x", count: 1025), "0123456789abcdef\u{00E4}"] {
            #expect(ServerSettings.failure(SettingsChange(tmdbKey: .set(wrong)))?.field == "tmdb_key", "\(wrong)")
        }
        #expect(ServerSettings.failure(SettingsChange(tmdbKey: .set(Self.key))) == nil)
        #expect(ServerSettings.failure(SettingsChange(tmdbKey: .set("eyJhbGciOiJIUzI1NiJ9.eyJhdWQiOiJ4In0.abc_DEF-123"))) == nil)
    }

    @Test func keySetWithoutShowingIt() async throws {
        try await withTempDirectory { v in
            let k = try Catalog(path: v + "/catalog.sqlite")
            let path = v + "/settings.json"
            let e = SettingsStore(configuration: Configuration(), fromFile: [], path: path, catalog: k)
            let received = NIOLockedValueBox<[String?]>([])
            e.onTmdb.withLockedValue { $0 = { s in received.withLockedValue { $0.append(s) } } }
            var read = e.readFile()
            #expect(read.tmdbKeySet == false && read.origin["tmdb_key"] == "standard" && e.tmdbKey == nil)

            #expect(try e.applyChange(SettingsChange(tmdbKey: .set(Self.key))) == ["tmdb_key"])
            read = e.readFile()
            #expect(read.tmdbKeySet == true && read.origin["tmdb_key"] == "api" && e.tmdbKey == Self.key)
            #expect(received.withLockedValue { $0 } == [Self.key])
            // the response and the text for log and audit do not name the key
            let json = String(decoding: try WireProtocol.encoder.encode(read), as: UTF8.self)
            #expect(!json.contains(Self.key) && json.contains("\"tmdb_key_set\":true"))
            #expect(RequestHandler.settingsText(read, ["tmdb_key"]) == "tmdb_key=set")
            // settings.json keeps it (0600) across a restart
            #expect(try String(contentsOfFile: path, encoding: .utf8).contains(Self.key))
            #expect((try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int) == 0o600)
            let k2 = try Catalog(path: v + "/catalog2.sqlite")
            #expect(SettingsStore(configuration: Configuration(), fromFile: [], path: path, catalog: k2).tmdbKey == Self.key)
            // the same again: nothing changed
            #expect(try e.applyChange(SettingsChange(tmdbKey: .set(Self.key))).isEmpty)
            // null: off
            #expect(try e.applyChange(SettingsChange(tmdbKey: .delete)) == ["tmdb_key"])
            #expect(e.readFile().tmdbKeySet == false && received.withLockedValue { $0 }.last == .some(nil))
            #expect(RequestHandler.settingsText(e.readFile(), ["tmdb_key"]) == "tmdb_key=off")
        }
    }

    @Test func keyFromConfigurationTurnOff() async throws {
        try await withTempDirectory { v in
            var conf = Configuration()
            conf.tmdbKey = Self.key
            let k = try Catalog(path: v + "/catalog.sqlite")
            let e = SettingsStore(configuration: conf, fromFile: ["tmdbKey"], path: nil, catalog: k)
            #expect(e.readFile().tmdbKeySet == true && e.readFile().origin["tmdb_key"] == "configuration")
            try e.applyChange(SettingsChange(tmdbKey: .delete))
            #expect(e.tmdbKey == nil && e.readFile().origin["tmdb_key"] == "api")
            // reset: the one from configuration.json again
            try e.applyChange(SettingsChange(reset: true))
            #expect(e.tmdbKey == Self.key)
        }
    }

    @Test func lookupTakesTheNewKey() async throws {
        try await withTempDirectory { v in
            let a = Lookup(store: try Store(directory: v), tmdbKey: nil)
            #expect(a.tmdbKey == nil)
            a.tmdbSet("  " + Self.key + " ")
            #expect(a.tmdbKey == Self.key)
            a.tmdbSet("   ")
            #expect(a.tmdbKey == nil)
            // the lookup status names TMDB: with a key the next run looks up again
            let request = Lookup.Request(title: "X", year: 2001, series: false, duration: 6000)
            #expect(Catalog.lookupStatus(request, tmdb: true) != Catalog.lookupStatus(request, tmdb: false))
        }
    }

    /// Wikidata says 100 min, TMDB 110 min, the file runs 110: matches against TMDB, the evidence says where from.
    @Test func secondRuntimeFromTmdb() throws {
        var k = LookupRuntimeTests.candidate([100])
        k.tmdbDuration = 6600
        let i = Lookup.apply(k, on: LookupRuntimeTests.identity(.none, actual: 6610), kind: .movie, duration: 6610, durations: [6610])
        let l = try #require(i.evidence.first { $0.field == .runtime })
        #expect(l.matches == true && l.comparisonSource == .tmdb && l.comparisonValue == .number(6600))
        // if the Wikidata one matches, it stays the source
        let w = Lookup.apply(k, on: LookupRuntimeTests.identity(.none, actual: 6010), kind: .movie, duration: 6010, durations: [6010])
        #expect(w.evidence.first { $0.field == .runtime }?.comparisonSource == .wikidata)
        // without TMDB a mismatch as before
        let without = Lookup.apply(LookupRuntimeTests.candidate([100]), on: LookupRuntimeTests.identity(.none, actual: 6610), kind: .movie,
                                     duration: 6610, durations: [6610])
        #expect(without.evidence.first { $0.field == .runtime }?.matches == false)
    }

    @Test func creditInAttribution() throws {
        let json = String(decoding: try WireProtocol.encoder.encode(ImageAttribution.tmdb), as: UTF8.self)
        #expect(json.contains("\"credit\":\"This product uses the TMDB API but is not endorsed or certified by TMDB.\""))
        #expect(json.contains("\"source\":\"tmdb\""))
    }
}
