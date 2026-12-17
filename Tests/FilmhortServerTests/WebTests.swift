import Foundation
import Testing
@testable import filmhort_server

@Suite(.timeLimit(.minutes(3))) struct WebTests {
    typealias H = HTTPTests

    static func mitWeb(cors: [String] = [], _ arbeit: (H.Umgebung) async throws -> Void) async throws {
        try await H.mitServer(anpassen: { d, v in
            try schreibe(v + "/web/index.html", Array("<!doctype html><title>Test</title>".utf8))
            try schreibe(v + "/web/kern/app.js", Array("export {}".utf8))
            try schreibe(v + "/geheim.txt", Array("nein".utf8))
            d.webOrdner = Web.ordner(konfiguriert: v + "/web", datenverzeichnis: v, programm: "/x/filmhort-server")
            d.cors = Cors(urspruenge: cors)
        }, arbeit)
    }

    @Test func pfade() {
        #expect(Web.rest("/web") == "")
        #expect(Web.rest("/web/?x=1") == "/")
        #expect(Web.rest("/webx") == nil)
        #expect(Web.dateipfad("/") == "index.html")
        #expect(Web.dateipfad("/kern/a.js") == "kern/a.js")
        #expect(Web.dateipfad("/kern/") == "kern/index.html")
        #expect(Web.dateipfad("/../geheim.txt") == nil)
        #expect(Web.dateipfad("/%2E%2E/geheim.txt") == nil)
        #expect(Web.dateipfad("/.git/config") == nil)
        #expect(Web.dateipfad("/a%00b") == nil)
        #expect(Web.typ("a/b.js") == "text/javascript; charset=utf-8")
        #expect(Web.typ("a.b/c") == "application/octet-stream")
        #expect(Cors(urspruenge: []).erlaubt("https://pi:48443", host: "pi:48443", tls: true))
        #expect(!Cors(urspruenge: []).erlaubt("http://pi:48443", host: "pi:48443", tls: true))
        #expect(Cors(urspruenge: ["https://Client.local:8000/"]).erlaubt("https://client.local:8000", host: "pi", tls: true))
        #expect(Cors(urspruenge: ["*"]).erlaubt("https://irgendwo", host: "pi", tls: true))
    }

    @Test func dateienUnterWeb() async throws {
        try await Self.mitWeb { u in
            let um = try await H.curl(u, "/web", anmelden: false)
            #expect(um.status == 301 && um.kopf["location"] == "/web/")
            let i = try await H.curl(u, "/web/", anmelden: false)
            #expect(i.status == 200)
            #expect(i.kopf["content-type"] == "text/html; charset=utf-8")
            #expect(i.kopf["cache-control"] == "no-cache")
            #expect(String(decoding: i.koerper, as: UTF8.self).contains("<title>Test"))
            let etag = try #require(i.kopf["etag"])
            #expect(try await H.curl(u, "/web/index.html", ["-H", "If-None-Match: \(etag)"], anmelden: false).status == 304)
            let js = try await H.curl(u, "/web/kern/app.js", anmelden: false)
            #expect(js.status == 200 && js.kopf["content-type"] == "text/javascript; charset=utf-8")
            #expect(try await H.curl(u, "/web/../geheim.txt", ["--path-as-is"], anmelden: false).status == 404)
            #expect(try await H.curl(u, "/web/%2e%2e/geheim.txt", ["--path-as-is"], anmelden: false).status == 404)
            #expect(try await H.curl(u, "/web/fehlt.js", anmelden: false).status == 404)
            #expect(try await H.curl(u, "/web/", ["-X", "POST"], anmelden: false).status == 405)
        }
    }

    @Test func corsUndPreflight() async throws {
        try await Self.mitWeb(cors: ["https://client.example:8000"]) { u in
            let vor = try await H.curl(u, "/api/v1/titel", ["-X", "OPTIONS", "-H", "Origin: https://client.example:8000",
                                                     "-H", "Access-Control-Request-Method: GET",
                                                     "-H", "Access-Control-Request-Headers: authorization"], anmelden: false)
            #expect(vor.status == 204)
            #expect(vor.kopf["access-control-allow-origin"] == "https://client.example:8000")
            #expect(vor.kopf["access-control-allow-headers"]?.contains("Authorization") == true)
            #expect(vor.kopf["access-control-allow-methods"]?.contains("GET") == true)
            #expect(vor.kopf["vary"] == "Origin")

            let fremd = try await H.curl(u, "/api/v1/titel", ["-X", "OPTIONS", "-H", "Origin: https://boese.example",
                                                       "-H", "Access-Control-Request-Method: GET"], anmelden: false)
            #expect(fremd.status == 204 && fremd.kopf["access-control-allow-origin"] == nil)
            #expect(try await H.curl(u, "/api/v1/gibtsnicht", ["-X", "OPTIONS"], anmelden: false).status == 404)

            let liste = try await H.curl(u, "/api/v1/titel", ["-H", "Origin: https://client.example:8000"])
            #expect(liste.status == 200)
            #expect(liste.kopf["access-control-allow-origin"] == "https://client.example:8000")
            #expect(liste.kopf["access-control-expose-headers"]?.contains("ETag") == true)
            // Eigene Adresse ohne Liste
            let port = u.kanal.localAddress!.port!
            let selbst = try await H.curl(u, "/api/v1/server", ["-H", "Origin: https://127.0.0.1:\(port)"], anmelden: false)
            #expect(selbst.kopf["access-control-allow-origin"] == "https://127.0.0.1:\(port)")
            let ohne = try await H.curl(u, "/api/v1/server", ["-H", "Origin: https://boese.example"], anmelden: false)
            #expect(ohne.kopf["access-control-allow-origin"] == nil)
        }
    }
}
