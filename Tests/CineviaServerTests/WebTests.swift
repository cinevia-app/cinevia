import Foundation
import Testing
@testable import cinevia_server

@Suite(.timeLimit(.minutes(3))) struct WebTests {
    typealias H = HTTPTests

    static func withWeb(cors: [String] = [], _ work: (H.Environment) async throws -> Void) async throws {
        try await H.withServer(adjust: { d, v in
            try writeFile(v + "/web/index.html", Array("<!doctype html><title>Test</title>".utf8))
            try writeFile(v + "/web/core/app.js", Array("export {}".utf8))
            try writeFile(v + "/secret.txt", Array("no".utf8))
            d.webFolder = Web.folder(configured: v + "/web", dataDirectory: v, program: "/x/cinevia-server")
            d.cors = Cors(origins: cors)
        }, work)
    }

    @Test func paths() {
        #expect(Web.rest("/web") == "")
        #expect(Web.rest("/web/?x=1") == "/")
        #expect(Web.rest("/webx") == nil)
        #expect(Web.filePath("/") == "index.html")
        #expect(Web.filePath("/core/a.js") == "core/a.js")
        #expect(Web.filePath("/core/") == "core/index.html")
        #expect(Web.filePath("/../secret.txt") == nil)
        #expect(Web.filePath("/%2E%2E/secret.txt") == nil)
        #expect(Web.filePath("/.git/config") == nil)
        #expect(Web.filePath("/a%00b") == nil)
        #expect(Web.type("a/b.js") == "text/javascript; charset=utf-8")
        #expect(Web.type("a.b/c") == "application/octet-stream")
        #expect(Cors(origins: []).allowed("https://pi:48443", host: "pi:48443", tls: true))
        #expect(!Cors(origins: []).allowed("http://pi:48443", host: "pi:48443", tls: true))
        #expect(Cors(origins: ["https://Client.local:8000/"]).allowed("https://client.local:8000", host: "pi", tls: true))
        #expect(Cors(origins: ["*"]).allowed("https://anywhere", host: "pi", tls: true))
    }

    @Test func filesUnderWeb() async throws {
        try await Self.withWeb { u in
            let scheduled_at = try await H.curl(u, "/web", register: false)
            #expect(scheduled_at.status == 301 && scheduled_at.header["location"] == "/web/")
            let i = try await H.curl(u, "/web/", register: false)
            #expect(i.status == 200)
            #expect(i.header["content-type"] == "text/html; charset=utf-8")
            #expect(i.header["cache-control"] == "no-cache")
            #expect(String(decoding: i.body, as: UTF8.self).contains("<title>Test"))
            let etag = try #require(i.header["etag"])
            #expect(try await H.curl(u, "/web/index.html", ["-H", "If-None-Match: \(etag)"], register: false).status == 304)
            let js = try await H.curl(u, "/web/core/app.js", register: false)
            #expect(js.status == 200 && js.header["content-type"] == "text/javascript; charset=utf-8")
            #expect(try await H.curl(u, "/web/../secret.txt", ["--path-as-is"], register: false).status == 404)
            #expect(try await H.curl(u, "/web/%2e%2e/secret.txt", ["--path-as-is"], register: false).status == 404)
            #expect(try await H.curl(u, "/web/fehlt.js", register: false).status == 404)
            #expect(try await H.curl(u, "/web/", ["-X", "POST"], register: false).status == 405)
        }
    }

    @Test func corsAndPreflight() async throws {
        try await Self.withWeb(cors: ["https://client.example:8000"]) { u in
            let before = try await H.curl(u, "/api/v2/titles", ["-X", "OPTIONS", "-H", "Origin: https://client.example:8000",
                                                     "-H", "Access-Control-Request-Method: GET",
                                                     "-H", "Access-Control-Request-Headers: authorization"], register: false)
            #expect(before.status == 204)
            #expect(before.header["access-control-allow-origin"] == "https://client.example:8000")
            #expect(before.header["access-control-allow-headers"]?.contains("Authorization") == true)
            #expect(before.header["access-control-allow-methods"]?.contains("GET") == true)
            #expect(before.header["vary"] == "Origin")

            let foreign = try await H.curl(u, "/api/v2/titles", ["-X", "OPTIONS", "-H", "Origin: https://evil.example",
                                                       "-H", "Access-Control-Request-Method: GET"], register: false)
            #expect(foreign.status == 204 && foreign.header["access-control-allow-origin"] == nil)
            #expect(try await H.curl(u, "/api/v2/doesnotexist", ["-X", "OPTIONS"], register: false).status == 404)

            let list = try await H.curl(u, "/api/v2/titles", ["-H", "Origin: https://client.example:8000"])
            #expect(list.status == 200)
            #expect(list.header["access-control-allow-origin"] == "https://client.example:8000")
            #expect(list.header["access-control-expose-headers"]?.contains("ETag") == true)
            // own address without a list
            let port = u.channel.localAddress!.port!
            let itself = try await H.curl(u, "/api/v2/server", ["-H", "Origin: https://127.0.0.1:\(port)"], register: false)
            #expect(itself.header["access-control-allow-origin"] == "https://127.0.0.1:\(port)")
            let without = try await H.curl(u, "/api/v2/server", ["-H", "Origin: https://evil.example"], register: false)
            #expect(without.header["access-control-allow-origin"] == nil)
        }
    }
}
