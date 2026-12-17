import FilmhortProtokoll
import NIOCore
import NIOHTTP1

/// Browser-Client unter `/web/` (statische Dateien aus `webOrdner`) und CORS fuer Web-Clients von
/// anderen Urspruengen (protokoll/abgleich.md R1). Unter `/web` liegt die Seite am selben Ursprung
/// wie die API; CORS braucht es nur fuer Seiten, die anderswo liegen (Liste `corsUrspruenge`).
enum Web {
    static let praefix = "/web"

    /// Pfad ohne Abfrage, wenn er unter `/web` liegt: `""` fuer `/web` selbst, sonst der Rest nach `/web/`.
    static func rest(_ uri: String) -> String? {
        let pfad = uri.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        if pfad == praefix { return "" }
        guard pfad.hasPrefix(praefix + "/") else { return nil }
        return String(pfad.dropFirst(praefix.count))
    }

    /// Relativer Dateipfad im Ordner, oder nil bei Ausbruchsversuchen, versteckten Dateien und Steuerzeichen.
    static func dateipfad(_ rest: String) -> String? {
        var r = Abfrage.dekodiere(Substring(rest.replacingPlus()))
        if r.hasSuffix("/") { r += "index.html" }
        var teile: [String] = []
        for t in r.split(separator: "/", omittingEmptySubsequences: true) {
            guard !t.hasPrefix("."), !t.contains("\\"), !t.utf8.contains(where: { $0 < 0x20 || $0 == 0x7F }) else { return nil }
            teile.append(String(t))
        }
        return teile.isEmpty ? nil : teile.joined(separator: "/")
    }

    static let typen: [String: String] = [
        "html": "text/html; charset=utf-8", "htm": "text/html; charset=utf-8",
        "js": "text/javascript; charset=utf-8", "mjs": "text/javascript; charset=utf-8",
        "css": "text/css; charset=utf-8", "json": "application/json; charset=utf-8",
        "map": "application/json; charset=utf-8", "webmanifest": "application/manifest+json",
        "svg": "image/svg+xml", "png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg",
        "webp": "image/webp", "gif": "image/gif", "ico": "image/x-icon",
        "woff2": "font/woff2", "woff": "font/woff", "txt": "text/plain; charset=utf-8",
        "wasm": "application/wasm",
    ]

    static func typ(_ pfad: String) -> String {
        guard let punkt = pfad.lastIndex(of: "."), !pfad[punkt...].contains("/") else { return "application/octet-stream" }
        return typen[pfad[pfad.index(after: punkt)...].lowercased()] ?? "application/octet-stream"
    }

    /// Erster vorhandener Ordner: konfiguriert, `<daten>/web`, `web` neben dem Programm, `clients/referenz-web`.
    static func ordner(konfiguriert: String?, datenverzeichnis: String, programm: String) -> String? {
        if let k = konfiguriert { return Posix.info(k)?.istVerzeichnis == true ? Posix.absolut(k) : nil }
        let neben = Posix.absolut(programm).split(separator: "/").dropLast().joined(separator: "/")
        for o in [datenverzeichnis + "/web", "/" + neben + "/web", "clients/referenz-web"]
        where Posix.info(o + "/index.html")?.istDatei == true { return Posix.absolut(o) }
        return nil
    }

    static let hoechstgroesse = 16 << 20
}

/// Wer per CORS darf. Die eigene Adresse immer, sonst die Liste; `*` fuer alle.
struct Cors: Sendable {
    var urspruenge: [String] = []

    static let erlaubteKopfzeilen = "Authorization, Content-Type, If-Match, If-None-Match, If-Range, Range, Last-Event-ID"
    static let sichtbareKopfzeilen = "ETag, Location, Retry-After, Content-Range, Accept-Ranges, Content-Length, WWW-Authenticate"

    static func normal(_ s: String) -> String {
        var r = s.ohneRand(" ").lowercased()
        while r.hasSuffix("/") { r.removeLast() }
        return r
    }

    func erlaubt(_ origin: String, host: String?, tls: Bool) -> Bool {
        let o = Self.normal(origin)
        if let host, o == Self.normal((tls ? "https://" : "http://") + host) { return true }
        return urspruenge.contains { $0 == "*" || Self.normal($0) == o }
    }
}

extension AnfrageHandler {
    func corsErlaubt(_ k: HTTPRequestHead) -> String? {
        guard let o = k.headers.first(name: "origin"), o != "null" else { return nil }
        return dienste.cors.erlaubt(o, host: k.headers.first(name: "host"), tls: dienste.fingerabdruck != nil) ? o : nil
    }

    /// Zusaetzliche Kopfzeilen fuer jede Antwort an einen erlaubten Ursprung.
    func corsKopf(_ k: HTTPRequestHead, _ h: inout HTTPHeaders) {
        guard k.headers.contains(name: "origin") else { return }
        h.add(name: "vary", value: "Origin")
        guard let o = corsErlaubt(k) else { return }
        h.replaceOrAdd(name: "access-control-allow-origin", value: o)
        h.replaceOrAdd(name: "access-control-expose-headers", value: Cors.sichtbareKopfzeilen)
    }

    /// `OPTIONS`: Preflight (mit `Access-Control-Request-Method`) oder einfache Frage nach `Allow`.
    func vorabanfrage(_ context: ChannelHandlerContext, _ k: HTTPRequestHead) {
        let methoden: [HTTPMethod]
        if let z = Ziel(uri: k.uri) { methoden = z.methoden } else if MCPAnbindung.istPfad(k.uri) { methoden = [.GET, .POST, .DELETE] } else if Web.rest(k.uri) != nil { methoden = [.GET, .HEAD] } else {
            let pfad = k.uri.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
            return fehler(context, k, .notFound, "nicht_gefunden", Meldung("pfad_unbekannt", ["pfad": .text(pfad)]))
        }
        let liste = (methoden + [.OPTIONS]).map(\.rawValue).joined(separator: ", ")
        var h = HTTPHeaders()
        h.add(name: "allow", value: liste)
        h.add(name: "cache-control", value: "no-store")
        if corsErlaubt(k) != nil, k.headers.contains(name: "access-control-request-method") {
            h.add(name: "access-control-allow-methods", value: liste)
            h.add(name: "access-control-allow-headers", value: Cors.erlaubteKopfzeilen)
            h.add(name: "access-control-max-age", value: "600")
        }
        antworte(context, k, .noContent, h, koerper: [])
    }

    /// `GET /web/...`: Dateien aus dem Web-Ordner; `/web` leitet auf `/web/` um.
    func web(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ rest: String) {
        guard k.method == .GET || k.method == .HEAD else {
            var h = HTTPHeaders()
            h.add(name: "allow", value: "GET, HEAD, OPTIONS")
            return fehler(context, k, .methodNotAllowed, "methode_nicht_erlaubt", Meldung("methode_nicht_erlaubt", ["methode": .text(k.method.rawValue)]), kopf: h)
        }
        guard let ordner = dienste.webOrdner else {
            return fehler(context, k, .notFound, "nicht_gefunden", Meldung("kein_web_client"))
        }
        if rest.isEmpty {
            var h = HTTPHeaders()
            h.add(name: "location", value: Web.praefix + "/")
            h.add(name: "cache-control", value: "no-cache")
            return antworte(context, k, .movedPermanently, h, koerper: [])
        }
        guard let relativ = Web.dateipfad(rest) else {
            return fehler(context, k, .notFound, "nicht_gefunden", Meldung("web_datei_fehlt"))
        }
        let voll = ordner + "/" + relativ
        imPool(context, k, { () -> (Posix.Dateiinfo, [UInt8])? in
            // Keine Links aus dem Ordner heraus folgen: nur echte Dateien
            guard let i = Posix.info(voll, folgeLinks: false), i.istDatei, i.groesse <= Web.hoechstgroesse,
                  let b = Posix.lesen(voll, hoechstens: Web.hoechstgroesse) else { return nil }
            return (i, b)
        }) { gelesen in
            guard let (info, inhalt) = gelesen else {
                return self.fehler(context, k, .notFound, "nicht_gefunden", Meldung("web_datei_fehlt"))
            }
            let etag = "\"w\(info.groesse)-\(info.geaendert)\""
            if self.nichtGeaendert(context, k, etag) { return }
            var h = HTTPHeaders()
            h.add(name: "content-type", value: Web.typ(relativ))
            // Immer nachfragen: der Client aendert sich mit dem Server, 304 macht es billig
            h.add(name: "cache-control", value: "no-cache")
            h.add(name: "etag", value: etag)
            h.add(name: "last-modified", value: Zeitformat.http(info.geaendert))
            h.add(name: "x-content-type-options", value: "nosniff")
            h.add(name: "referrer-policy", value: "no-referrer")
            h.add(name: "x-frame-options", value: "DENY")
            self.antworte(context, k, .ok, h, koerper: inhalt)
        }
    }
}

private extension String {
    /// `+` ist im Pfad ein Zeichen, kein Leerzeichen (anders als in der Abfrage).
    func replacingPlus() -> String { split(separator: "+", omittingEmptySubsequences: false).joined(separator: "%2B") }
}
