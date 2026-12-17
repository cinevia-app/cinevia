
/// Zwischenspeicher fuer externe Abrufe (`abgleich.sqlite` im Datenverzeichnis): Antworten als
/// Text, Bilder als Dateien in `bilder/`. Gleiche Adresse, gleiche Antwort, bis sie veraltet
/// (Daten 30 Tage, Bilder 180 Tage, Fehlschlaege 1 Tag). Geheimnisse (TMDB-Schluessel) gehoeren
/// nicht in den Schluessel: Aufrufer geben `schluessel` ohne sie an.
final class Ablage: @unchecked Sendable {
    let db: Datenbank
    let bilderOrdner: String
    let takt = Takt()
    /// Pause nach 429/5xx ohne `Retry-After` und nach abgerissenen oder ungueltigen Antworten (Sekunden).
    var pauseOhneAngabe = 10
    /// Fuer Tests: statt des Netzes.
    var abrufer: @Sendable (String, [(String, String)], Int64) async throws -> Abruf.Antwort = { u, k, z in
        try await Abruf.holen(u, kopf: k, zeitlimit: .seconds(z))
    }
    var abrufe = 0

    static let tag: Int64 = 86400

    init(verzeichnis: String) throws {
        try Posix.ordnerAnlegen(verzeichnis)
        db = try Datenbank(pfad: verzeichnis + "/abgleich.sqlite")
        bilderOrdner = verzeichnis + "/bilder"
        try db.mitSperre {
            try db.ausfuehren("""
                CREATE TABLE IF NOT EXISTS abruf (
                    schluessel TEXT PRIMARY KEY,
                    status INTEGER NOT NULL,
                    typ TEXT,
                    inhalt TEXT,
                    datei TEXT,
                    geholt INTEGER NOT NULL
                )
                """)
        }
    }

    struct Eintrag: Sendable, Equatable {
        var status: Int
        var typ: String?
        var inhalt: String?
        var datei: String?
        var geholt: Int64
    }

    func eintrag(_ schluessel: String) throws -> Eintrag? {
        try db.mitSperre {
            let s = try db.anweisung("SELECT status, typ, inhalt, datei, geholt FROM abruf WHERE schluessel = ?")
            s.binde(1, schluessel)
            guard try s.zeile() else { return nil }
            return Eintrag(status: Int(s.zahl(0)), typ: s.textOderNil(1), inhalt: s.textOderNil(2), datei: s.textOderNil(3), geholt: s.zahl(4))
        }
    }

    private func merken(_ schluessel: String, _ e: Eintrag) throws {
        try db.mitSperre {
            let s = try db.anweisung("INSERT OR REPLACE INTO abruf (schluessel, status, typ, inhalt, datei, geholt) VALUES (?, ?, ?, ?, ?, ?)")
            s.binde(1, schluessel); s.binde(2, Int64(e.status)); s.binde(3, e.typ); s.binde(4, e.inhalt); s.binde(5, e.datei); s.binde(6, e.geholt)
            try s.fertig()
        }
    }

    private func frisch(_ e: Eintrag, tage: Int64, jetzt: Int64) -> Bool {
        jetzt - e.geholt < (e.status == 200 ? tage : 1) * Self.tag
    }

    /// Text (JSON) einer Adresse; 200 oder 404 werden gemerkt, andere Fehler nur einen Tag.
    /// Eine Antwort von 200, deren Inhalt `gueltig` nicht besteht (abgeschnittenes JSON, HTML statt
    /// JSON), nach allen Versuchen.
    struct Ungueltig: Error, CustomStringConvertible {
        var rechner: String, status: Int, typ: String?, laenge: Int, anfang: String
        var description: String { "\(rechner): Status \(status), \(typ ?? "ohne Content-Type"), \(laenge) Bytes, ungueltiger Inhalt: \(anfang)" }
    }

    /// Abgerissene Verbindung, Zeitlimit, zu kurze Antwort: noch einmal versuchen.
    static func voruebergehend(_ f: Abruf.Fehler) -> Bool {
        switch f {
        case .abgebrochen, .zeit, .unvollstaendig: true
        default: false
        }
    }

    /// Die ersten Zeichen eines Koerpers fuer das Log (eine Zeile, hoechstens 160 Zeichen).
    static func anfang(_ b: [UInt8]) -> String {
        String(decoding: b.prefix(160), as: UTF8.self).map { $0.isNewline || $0 == "\t" ? " " : $0 }.reduce(into: "") { $0.append($1) }
    }

    /// `anfang`: bei einem Fehlerstatus die ersten Zeichen des Koerpers (fuers Log).
    /// `gueltig` prueft den Inhalt einer 200-Antwort: nur gueltiger Inhalt kommt in den Speicher, ein
    /// ungueltiger Eintrag dort gilt als nicht vorhanden; ungueltig nach drei Versuchen: `Ungueltig`.
    func text(_ url: String, schluessel: String? = nil, kopf: [(String, String)] = [], abstand: Duration = .seconds(1),
              tage: Int64 = 30, zeitlimit: Int64 = 30, jetzt: Int64 = Posix.jetzt,
              gueltig: (@Sendable (String) -> Bool)? = nil) async throws -> (status: Int, text: String?, anfang: String?) {
        let sch = schluessel ?? url
        if let e = try eintrag(sch), frisch(e, tage: tage, jetzt: jetzt),
           e.status != 200 || gueltig == nil || e.inhalt.map({ gueltig!($0) }) == true {
            return (e.status, e.inhalt, nil)
        }
        let rechner = Abruf.zerlegen(url)?.rechner ?? ""
        var a = Abruf.Antwort(status: 0, koerper: [])
        var text: String?
        for versuch in 0..<3 {
            await takt.warten(rechner, abstand: abstand)
            abrufe += 1
            do { a = try await abrufer(url, kopf, zeitlimit) } catch let f as Abruf.Fehler where versuch < 2 && Self.voruebergehend(f) {
                // abgerissene Verbindung: wie 503 behandeln
                await takt.bremsen(rechner, pause: pauseOhneAngabe)
                continue
            }
            text = a.status == 200 ? String(decoding: a.koerper, as: UTF8.self) : nil
            if a.status == 200, let g = gueltig, let t = text, !g(t) {
                text = nil
                guard versuch < 2 else {
                    throw Ungueltig(rechner: rechner, status: a.status, typ: a.typ, laenge: a.koerper.count, anfang: Self.anfang(a.koerper))
                }
                await takt.bremsen(rechner, pause: a.wiederNach ?? pauseOhneAngabe)
                continue
            }
            guard [429, 502, 503, 504].contains(a.status), versuch < 2 else { break }
            await takt.bremsen(rechner, pause: a.wiederNach ?? pauseOhneAngabe)
        }
        // 429/5xx: nicht merken, beim naechsten Lauf erneut
        if a.status == 200 || a.status == 404 || a.status == 400 {
            try merken(sch, Eintrag(status: a.status, typ: a.typ, inhalt: text, geholt: jetzt))
        }
        return (a.status, text, a.status == 200 ? nil : Self.anfang(a.koerper))
    }

    /// Bild einer Adresse als Datei (Pfad und Typ), oder nil (404 und Nicht-Bilder).
    func bild(_ url: String, abstand: Duration = .milliseconds(200), jetzt: Int64 = Posix.jetzt) async throws -> (pfad: String, typ: String)? {
        if let e = try eintrag(url), frisch(e, tage: 180, jetzt: jetzt) {
            guard e.status == 200, let d = e.datei, Posix.info(bilderOrdner + "/" + d) != nil else {
                if e.status != 200 { return nil }
                return try await neuesBild(url, abstand: abstand, jetzt: jetzt)
            }
            return (bilderOrdner + "/" + d, e.typ ?? "image/jpeg")
        }
        return try await neuesBild(url, abstand: abstand, jetzt: jetzt)
    }

    private func neuesBild(_ url: String, abstand: Duration, jetzt: Int64) async throws -> (pfad: String, typ: String)? {
        if let z = Abruf.zerlegen(url) { await takt.warten(z.rechner, abstand: abstand) }
        abrufe += 1
        let a = try await abrufer(url, [], 30)
        let typ = (a.typ ?? "").split(separator: ";").first.map { String($0).ohneRand(" ").lowercased() } ?? ""
        guard a.status == 200, ["image/jpeg", "image/png", "image/webp"].contains(typ), !a.koerper.isEmpty else {
            if a.status == 404 || a.status == 200 { try merken(url, Eintrag(status: 404, geholt: jetzt)) }
            return nil
        }
        let name = hex(Array(SHA256.hash(Array(url.utf8)).prefix(12))).lowercased() + (typ == "image/png" ? ".png" : typ == "image/webp" ? ".webp" : ".jpg")
        try Posix.ordnerAnlegen(bilderOrdner)
        try Posix.schreibeAtomar(bilderOrdner + "/" + name, a.koerper)
        try merken(url, Eintrag(status: 200, typ: typ, datei: name, geholt: jetzt))
        return (bilderOrdner + "/" + name, typ)
    }
}
