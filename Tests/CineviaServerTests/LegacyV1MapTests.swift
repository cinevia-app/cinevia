import CineviaProtocol
import Foundation
import NIOHTTP1
import Testing
@testable import cinevia_server

/// Wire-compat for app build 18, remove after 2.0.0: translation between `/api/v1` and `/api/v2` without a server.
@Suite("Legacy v1: names and paths")
struct LegacyV1MapTests {
    static let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    static func body(_ json: String) throws -> JSONValue { try JSONValue.readInto(Data(LegacyV1.requestBody(Array(json.utf8)))) }

    /// Only fields with a fixed list of values are translated: "krieg" is a search word, not the genre.
    @Test func v1FreeTextIsNotTranslated() throws {
        // language-check: german-data (v1 requests)
        #expect(LegacyV1.requestURI("/api/v1/titel?suche=krieg&art=film") == "/api/v2/titles?search=krieg&kind=movie")
        #expect(LegacyV1.requestURI("/api/v1/titel?suche=abenteuer&sortierung=-hinzugefuegt") == "/api/v2/titles?search=abenteuer&sort=-added")
        #expect(LegacyV1.requestURI("/api/v1/titel?genre=krieg") == "/api/v2/titles?genre=war")
        #expect(LegacyV1.requestURI("/api/v1/quellen/qu-a/inhalt?pfad=film&sidecar=fehlt") == "/api/v2/sources/qu-a/content?path=film&sidecar=missing")
        #expect(LegacyV1.requestURI("/api/v1/dateien/dat-1/inhalt/film/musik") == "/api/v2/files/dat-1/content/film/musik")
        #expect(LegacyV1.requestURI("/api/v1/titel/tit-1/bilder/hintergrund") == "/api/v2/titles/tit-1/images/backdrop")

        let profile = try Self.body(#"{"name": "familie"}"#)
        #expect(profile["name"] == .text("familie"))
        let identity = try Self.body(#"{"titel": "krieg", "originaltitel": "film", "art": "film"}"#)
        #expect(identity["title"] == .text("krieg") && identity["original_title"] == .text("film") && identity["kind"] == .text("movie"))

        let r = LegacyV1.response(.object(["title": .text("series"), "kind": .text("movie"), "path": .text("war"),
                                           "episode_title": .text("done"), "device_name": .text("family"),
                                           "poster": .text("/api/v2/titles/tit-1/images/poster")]))
        #expect(r["titel"] == .text("series") && r["pfad"] == .text("war") && r["art"] == .text("film"))
        #expect(r["folgentitel"] == .text("done") && r["geraet_name"] == .text("family"))
        #expect(r["poster"] == .text("/api/v1/titel/tit-1/bilder/poster"))
        #expect(LegacyV1.v1Path("/api/v2/files/dat-1/content/movie/music?access=x") == "/api/v1/dateien/dat-1/inhalt/movie/music?zugang=x")
    }

    /// Every path and method of the v1 description reaches a route ("check now" of build 18 ended in 404).
    @Test func everyV1PathReachesARoute() throws {
        let text = try String(contentsOf: Self.repository.appendingPathComponent("protocol/legacy-v1/openapi.yaml"), encoding: .utf8)
        var path = "", checked = 0, inPaths = false
        for line in text.components(separatedBy: "\n") {
            if !line.hasPrefix(" "), line.hasSuffix(":") { inPaths = line == "paths:" }
            guard inPaths else { continue }
            if line.hasPrefix("  /"), line.hasSuffix(":") {
                path = String(line.dropFirst(2).dropLast()).replacingOccurrences(of: #"\{[a-z_]+\}"#, with: "x-1", options: .regularExpression)
                continue
            }
            guard line.hasPrefix("    "), !line.hasPrefix("     "), line.hasSuffix(":"),
                  let method = ["get", "put", "post", "patch", "delete", "head"].first(where: { line == "    \($0):" }) else { continue }
            checked += 1
            let uri = LegacyV1.requestURI("/api/v1" + path)
            let target = Target(uri: uri)
            #expect(target != nil, "\(method) \(path) -> \(uri)")
            if let target { #expect(target.methods.contains(HTTPMethod(rawValue: method.uppercased())), "\(method) \(path) -> \(target.template)") }
        }
        #expect(checked > 80)
        guard case .checkForUpdate? = Target(uri: LegacyV1.requestURI("/api/v1/aktualisierung/pruefen")) else { Issue.record("not the update check"); return }
        #expect(LegacyV1.v1Path("/api/v2/update/check") == "/api/v1/aktualisierung/pruefen")
        #expect(LegacyV1.requestURI("/api/v1/pruefen/gleiche-filme") == "/api/v2/review/duplicates")
    }

    /// Query keys of protocol 1 that were missing from the map: ignored by the server, wrong copy or image delivered.
    @Test func queryKeysOfV1AreTranslated() {
        #expect(LegacyV1.requestURI("/api/v1/dateien/dat-1/stream?speicherort=ort-2&zugang=a.b") == "/api/v2/files/dat-1/stream?location=ort-2&access=a.b")
        #expect(LegacyV1.requestURI("/api/v1/dateien/dat-1/untertitel/2/bilder/3?darstellung=ocr&rand=4")
            == "/api/v2/files/dat-1/subtitles/2/images/3?rendering=ocr&border=4")
        #expect(LegacyV1.v1Path("/api/v2/files/dat-1/stream?location=ort-2") == "/api/v1/dateien/dat-1/stream?speicherort=ort-2")
    }

    /// Several v1 names for one v2 name: the answer is always the first row of the TSV; path segments and tools are unambiguous.
    @Test func backMapIsDeterministic() throws {
        let text = try String(contentsOf: Self.repository.appendingPathComponent("protocol/legacy-v1-map.tsv"), encoding: .utf8)
        var first: [String: [String: String]] = [:], targets: [String: [String]] = [:]
        for line in text.split(separator: "\n") where !line.hasPrefix("#") {
            let c = line.split(separator: "\t").map(String.init)
            guard c.count >= 3 else { continue }
            if first[c[0], default: [:]][c[2]] == nil { first[c[0], default: [:]][c[2]] = c[1] }
            targets[c[0], default: []].append(c[2])
        }
        #expect(first["key"] == LegacyV1.keysBack)
        #expect(first["value"] == LegacyV1.valuesBack)
        for kind in ["segment", "tool"] {
            let t = targets[kind] ?? []
            #expect(!t.isEmpty && Set(t).count == t.count, "\(kind): several v1 names for one v2 name")
        }
    }
}
