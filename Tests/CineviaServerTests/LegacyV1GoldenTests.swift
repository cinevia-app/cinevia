import Foundation
import Testing
import CineviaProtocol
@testable import cinevia_server

/// Wire-compat for app build 18, remove after app build 18 is retired: recorded `/api/v1` requests and
/// responses (German wire names) must stay JSON-equal while the code and `/api/v2` are English.
/// Golden file: Tests/CineviaServerTests/Golden/v1-legacy.json. Rewrite (only on purpose) with
/// `CINEVIA_GOLDEN=write swift test --filter LegacyV1GoldenTests`.
@Suite("Legacy v1: golden requests", .serialized, .timeLimit(.minutes(3)))
struct LegacyV1GoldenTests {
    static var file: String {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Golden/v1-legacy.json").path
    }

    /// Method, path (with `{big}`, `{small}`, `{empty}` for title ids and `{file:big}` for file ids), body.
    static let requests: [(String, String, String?)] = [
        ("GET", "/api/v1/server", nil),
        ("GET", "/api/v1/ich", nil),
        ("GET", "/api/v1/profile", nil),
        ("GET", "/api/v1/titel", nil),
        ("GET", "/api/v1/titel?suche=gro&sortierung=-name", nil),
        ("GET", "/api/v1/titel?art=film&status=offen&verfuegbar=true", nil),
        ("GET", "/api/v1/titel/{big}", nil),
        ("GET", "/api/v1/titel/{small}/fassungen", nil),
        ("GET", "/api/v1/titel/{small}/identitaet", nil),
        ("GET", "/api/v1/titel/{small}/pruefberichte", nil),
        ("GET", "/api/v1/titel/tit-999999", nil),
        ("GET", "/api/v1/dateien/{file:big}", nil),
        ("GET", "/api/v1/dateien/{file:small}/untertitel", nil),
        ("GET", "/api/v1/dateien/{file:small}/kapitel", nil),
        ("GET", "/api/v1/dateien/{file:small}/versatz", nil),
        ("GET", "/api/v1/dateien/dat-999999", nil),
        ("GET", "/api/v1/quellen", nil),
        ("GET", "/api/v1/quellen/qu-quelle", nil),
        ("GET", "/api/v1/quellen/qu-quelle/inhalt", nil),
        ("GET", "/api/v1/quellen/qu-quelle/befunde", nil),
        ("GET", "/api/v1/quellen/qu-gibtsnicht", nil),
        ("GET", "/api/v1/genres", nil),
        ("GET", "/api/v1/serien", nil),
        ("GET", "/api/v1/einstellungen", nil),
        ("GET", "/api/v1/auftraege", nil),
        ("GET", "/api/v1/auftraege/uebersicht", nil),
        ("GET", "/api/v1/fortschritt", nil),
        ("PUT", "/api/v1/fortschritt/{small}", #"{"position": 12.5, "gesehen": false, "geaendert_am": "2026-12-01T10:00:00Z"}"#),
        ("GET", "/api/v1/fortschritt/{small}", nil),
        ("GET", "/api/v1/fortschritt", nil),
        ("PUT", "/api/v1/listen/merkliste/{small}", nil),
        ("GET", "/api/v1/listen/merkliste", nil),
        ("GET", "/api/v1/listen/merkliste/{small}", nil),
        ("DELETE", "/api/v1/listen/merkliste/{small}", nil),
        ("GET", "/api/v1/pruefen", nil),
        ("GET", "/api/v1/pruefen/gleiche-filme", nil),
        ("GET", "/api/v1/standbilder", nil),
        ("GET", "/api/v1/geraete", nil),
        ("GET", "/api/v1/tokens", nil),
        ("GET", "/api/v1/aktualisierung", nil),
        ("POST", "/api/v1/wiedergabe/aushandeln",
         #"{"titel_id": "{small}", "datei_id": "{file:small}", "faehigkeiten": {"container": ["mkv", "mp4"], "video": ["h264", "hevc"], "audio": ["aac", "ac3"], "untertitel": ["srt"], "hdr": ["sdr"], "max_aufloesung": {"breite": 3840, "hoehe": 2160}, "audio_durchreichen": [], "max_bitrate": 90000000, "bildraten": [23.976, 25]}}"#),
        ("POST", "/api/v1/auftraege", #"{"art": "vorschaubild", "titel_id": "{small}"}"#),
        ("POST", "/api/v1/auftraege", #"{"art": "gibtsnicht"}"#),
        ("POST", "/api/v1/titel", nil),
        ("GET", "/api/v1/unbekannt", nil),
        ("PUT", "/api/v1/titel/{small}/identitaet", #"{"titel": 5}"#),
        ("PUT", "/api/v1/titel/{small}/identitaet", #"{"titel": "Klein", "jahr": 1999, "art": "film"}"#),
        ("GET", "/api/v1/titel/{small}", nil),
    ]

    static func resolve(_ s: String, _ titles: [String: String], _ files: [String: String]) -> String {
        var r = s
        for (k, v) in titles { r = r.replacingOccurrences(of: "{\(k)}", with: v) }
        for (k, v) in files { r = r.replacingOccurrences(of: "{file:\(k)}", with: v) }
        return r
    }

    /// Volatile values (times, random ids, machine data) become placeholders.
    static func normalize(_ v: JSONValue, key: String?, _ ids: [String: String]) -> JSONValue {
        switch v {
        case .object(let o):
            var r: [String: JSONValue] = [:]
            // Machine-dependent load figures: iowait only exists from the second query on some systems
            for (k, w) in o where k != "iowait_prozent" { r[k] = normalize(w, key: k, ids) }
            // Sidecar files are stored data, not wire: their name and size follow the stored format.
            if case let .text(p)? = o["pfad"], p.hasSuffix(".mediathek.json") || p.hasSuffix(".cinevia.json") {
                r["pfad"] = .text("<sidecar>")
                r["groesse"] = .text("<number>")
            }
            return .object(r)
        case .list(let l):
            return .list(l.map { normalize($0, key: key, ids) })
        case .text(let t):
            if let n = ids[t] { return .text(n) }
            if t.range(of: #"^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(\.\d+)?Z$"#, options: .regularExpression) != nil { return .text("<time>") }
            if ["server_id", "fingerabdruck", "schluessel_fingerabdruck", "token_id", "id", "instanz", "version"].contains(key ?? ""),
               t.hasPrefix("srv-") || t.hasPrefix("tok-") || t.hasPrefix("auf-") || t.count == 95 || t.count == 44 || t.contains(".") && key == "version" {
                return .text("<\(key!)>")
            }
            if key == "pfad" || key == "speicherort", t.hasPrefix("/") { return .text("<path>") }
            if let r = t.range(of: #"zugang=[A-Za-z0-9_.]+"#, options: .regularExpression) {
                return .text(t.replacingCharacters(in: r, with: "zugang=<grant>"))
            }
            return v
        case .number, .whole:
            if ["frei", "platz", "gesamt_platz", "loadavg", "iowait_prozent", "laufzeit_sekunden", "groesse_platz", "zuletzt_sekunden",
                "kerne", "katalog_ms"].contains(key ?? "") {
                return .text("<number>")
            }
            return v
        default: return v
        }
    }

    /// Old German MCP tool names keep answering (hidden aliases), with German wire names in the result.
    static let mcpCalls: [(String, String)] = [
        ("titel_suchen", #"{"suche": "gro"}"#),
        ("titel_pruefen", #"{"titel_id": "{small}"}"#),
        ("offene_zuordnungen", "{}"),
        ("einstellungen_lesen", "{}"),
        ("auftraege_uebersicht", "{}"),
        ("quelle_inhalt", #"{"quelle_id": "qu-quelle"}"#),
        ("quelle_befunde", #"{"quelle_id": "qu-quelle"}"#),
        ("genres_auflisten", "{}"),
        ("serien_auflisten", "{}"),
        ("profile_auflisten", "{}"),
        ("merkliste_lesen", "{}"),
        ("versatz_lesen", #"{"datei_id": "{file:small}"}"#),
        ("pruefbericht_lesen", #"{"titel_id": "{small}"}"#),
        ("aktualisierung_pruefen", "{}"),
        ("gibts_nicht", "{}"),
    ]

    @Test func v1ResponsesUnchanged() async throws {
        try await HTTPTests.withServer(sourceFolder: "quelle") { u in
            let list = try JSONValue.readInto(Data(try await HTTPTests.curl(u, "/api/v1/titel").body))
            var titles: [String: String] = [:]
            for e in list["eintraege"]?.list ?? [] {
                let name = e["titel"]?.text ?? ""
                let key = ["gross": "big", "klein": "small", "leer": "empty"][name] ?? name
                titles[key] = e["id"]?.text
            }
            let files = ["big": u.ids["gross.m2ts"] ?? "", "small": u.ids["klein.mkv"] ?? "", "empty": u.ids["leer.mkv"] ?? ""]
            var placeholders: [String: String] = [:]
            for (k, v) in titles { placeholders[v] = "<title:\(k)>" }
            for (k, v) in files { placeholders[v] = "<file:\(k)>" }
            placeholders[u.base + "/quelle"] = "<source-path>"
            var records: [JSONValue] = []
            for (method, path, body) in Self.requests {
                let p = Self.resolve(path, titles, files)
                var args = ["-X", method]
                if let body { args += ["-H", "Content-Type: application/json", "--data-binary", Self.resolve(body, titles, files)] }
                let a = try await HTTPTests.curl(u, p, args)
                let parsed = (try? JSONValue.readInto(Data(a.body))).map { Self.normalize($0, key: nil, placeholders) }
                    ?? .text(String(decoding: a.body, as: UTF8.self))
                records.append(.object(["request": .text("\(method) \(path)" + (body.map { " " + $0 } ?? "")),
                                        "status": .whole(a.status), "body": parsed]))
            }
            for (tool, args) in Self.mcpCalls {
                let argObj = try JSONSerialization.jsonObject(with: Data(Self.resolve(args, titles, files).utf8))
                let a = try await MCPTests.modern(u, "tools/call", ["name": tool, "arguments": argObj], name: tool)
                // The prose in `content` is English now; compared are the structured result and the error object.
                var parsed = (try? JSONValue.readInto(Data(a.body))).map { Self.normalize($0, key: nil, placeholders) }
                    ?? .text(String(decoding: a.body, as: UTF8.self))
                if case .object(var o) = parsed, case .object(var r)? = o["result"] {
                    r["content"] = nil
                    r["_meta"] = nil
                    o["result"] = .object(r)
                    parsed = .object(o)
                }
                if case .object(var o) = parsed, case .object(var e)? = o["error"] {
                    e["message"] = nil
                    o["error"] = .object(e)
                    parsed = .object(o)
                }
                records.append(.object(["request": .text("MCP \(tool) \(args)"), "status": .whole(a.status), "body": parsed]))
            }
            let actual = try JSONValue.list(records).jsonText(pretty: true) + "\n"
            if ProcessInfo.processInfo.environment["CINEVIA_GOLDEN"] == "write" {
                try actual.write(toFile: Self.file, atomically: true, encoding: .utf8)
                return
            }
            // The golden file is normalized again: it was recorded before the machine-dependent load figures were masked
            let expected = Self.normalize(try JSONValue.readInto(Data(contentsOf: URL(fileURLWithPath: Self.file))), key: nil, [:])
            let got = try JSONValue.readInto(Data(actual.utf8))
            let e = expected.list ?? [], g = got.list ?? []
            #expect(e.count == g.count)
            for (x, y) in zip(e, g) {
                #expect(x == y, "v1 response changed for \(x["request"]?.text ?? "?")")
            }
        }
    }
}
