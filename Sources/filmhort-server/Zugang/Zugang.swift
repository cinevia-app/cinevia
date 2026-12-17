import FilmhortProtokoll
import NIOConcurrencyHelpers
#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif

/// Rechte eines Tokens: `Recht` aus FilmhortProtokoll; der Server nimmt nur die bekannten an.
extension Recht {
    static var allCases: [Recht] { bekannt }

    /// Kommagetrennt wie in der Datenbank und auf der Kommandozeile, in der Reihenfolge der Beschreibung.
    static func liste(_ text: String) -> [Recht]? {
        var r: [Recht] = []
        for t in text.split(separator: ",") {
            let x = Recht(rawValue: t.ohneRand(" "))
            guard x.istBekannt else { return nil }
            if !r.contains(x) { r.append(x) }
        }
        return geordnet(r)
    }

    static func geordnet(_ r: [Recht]) -> [Recht] { bekannt.filter(r.contains) }
}

/// Geraete und Tokens in SQLite (`zugang.sqlite` im Datenverzeichnis), dazu die Server-ID.
/// Tokens liegen nur als SHA-256 vor; das Geheimnis sieht man genau einmal beim Anlegen.
final class Zugang: @unchecked Sendable {
    struct Token: Sendable, Equatable {
        var nummer: Int64
        var name: String
        var geraet: Int64?
        var rechte: [Recht]
        var angelegt: Int64
        var zuletztBenutzt: Int64?
        var gueltigBis: Int64?

        var id: String { "tok-\(nummer)" }
        func darf(_ r: Recht) -> Bool { rechte.contains(r) }
    }

    struct Geraet: Sendable, Equatable {
        var nummer: Int64
        var name: String
        var art: String
        var plattform: String
        /// `Faehigkeiten` als JSON, aus der Kopplung oder `PATCH /geraete/{id}`.
        var faehigkeiten: String? = nil
        var zuletztVerbunden: Int64? = nil
        /// Hat noch ein gueltiges Token (nicht widerrufen, nicht abgelaufen). Sonst `entkoppelt`:
        /// das Geraet bleibt stehen, bis `DELETE /geraete/{id}` es entfernt (docs/offen.md 34).
        var gekoppelt: Bool = true
        /// Gewaehltes Profil (nil: Standardprofil).
        var profil: Int64? = nil
        var id: String { "ger-\(nummer)" }
    }

    /// Praefix der Geheimnisse (wie in der Protokollbeschreibung), danach 32 Zufallsbytes base64url.
    static let praefix = "mh1_"
    /// Rechte eines frisch gekoppelten Geraets. `pflegen`, `umwandeln` und `verwalten` vergibt nur,
    /// wer `verwalten` hat (`POST /tokens`) oder Zugriff auf den Rechner (Befehl `token anlegen`).
    /// Ausnahme Erstkopplung: gibt es noch gar kein Token, ist die Kopplung die Einrichtung (wie bei
    /// einem neuen Router) und bekommt zusaetzlich `verwalten` (docs/offen.md 16).
    static let rechteNachKopplung: [Recht] = [.lesen, .abspielen, .steuern]
    /// Rechte des ersten Zugangs aus `POST /einrichtung`: alles ausser `umwandeln` (das gehoert dem Umwandler).
    static let rechteEinrichtung: [Recht] = [.lesen, .abspielen, .steuern, .pflegen, .verwalten, .messen]
    /// `zuletzt_benutzt` wird hoechstens so oft geschrieben (Sekunden), nicht bei jedem Block-Abruf.
    static let benutztGenauigkeit: Int64 = 60
    /// `zuletzt_benutzt` steht hoechstens so oft neu in der Datenbank; dazwischen gilt der Wert im Speicher.
    static let benutztSichern: Int64 = 3600
    /// Letzte Benutzung je Token seit dem Start (genauer als die Datenbank).
    private let benutzt = NIOLockedValueBox<[Int64: Int64]>([:])

    let db: Datenbank
    let serverId: String
    /// Kurzlebige Medien-URLs (`?zugang=`), Schluessel aus meta `medien_schluessel`.
    let medien: Medienzugang

    init(pfad: String) throws {
        // Nur fuer den Server-Benutzer lesbar; SQLite legt -wal und -shm mit denselben Rechten an.
        let fd = open(pfad, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        if fd >= 0 { fchmod(fd, 0o600); close(fd) }
        let db = try Datenbank(pfad: pfad)
        try db.mitSperre {
            try db.ausfuehren("""
                CREATE TABLE IF NOT EXISTS geraet (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    name TEXT NOT NULL,
                    art TEXT NOT NULL,
                    plattform TEXT NOT NULL,
                    client TEXT NOT NULL DEFAULT '',
                    angelegt INTEGER NOT NULL
                );
                CREATE TABLE IF NOT EXISTS token (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    name TEXT NOT NULL,
                    geraet INTEGER REFERENCES geraet(id),
                    rechte TEXT NOT NULL,
                    hash TEXT NOT NULL UNIQUE,
                    angelegt INTEGER NOT NULL,
                    zuletzt_benutzt INTEGER,
                    gueltig_bis INTEGER
                );
                INSERT OR IGNORE INTO meta VALUES ('schema', '1');
                """)
            for (spalte, typ) in [("faehigkeiten", "TEXT"), ("zuletzt_verbunden", "INTEGER"), ("profil", "INTEGER")] {
                let s = try db.anweisung("SELECT count(*) FROM pragma_table_info('geraet') WHERE name = ?")
                s.binde(1, spalte)
                if try s.zeile(), s.zahl(0) == 0 { try db.ausfuehren("ALTER TABLE geraet ADD COLUMN \(spalte) \(typ)") }
            }
            // Rotation: das alte Token kennt seinen Nachfolger und darf nicht ein zweites Mal erneuern
            let ohneNachfolger = try { () throws -> Bool in
                let n = try db.anweisung("SELECT count(*) FROM pragma_table_info('token') WHERE name = 'nachfolger'")
                return try n.zeile() && n.zahl(0) == 0
            }()
            if ohneNachfolger { try db.ausfuehren("ALTER TABLE token ADD COLUMN nachfolger INTEGER") }
            // Profilwahl eines Tokens ohne Geraet (Server-Sitzung 14); mit Geraet gilt geraet.profil
            let ohneProfil = try { () throws -> Bool in
                let n = try db.anweisung("SELECT count(*) FROM pragma_table_info('token') WHERE name = 'profil'")
                return try n.zeile() && n.zahl(0) == 0
            }()
            if ohneProfil { try db.ausfuehren("ALTER TABLE token ADD COLUMN profil INTEGER") }
            // IDs nach dem Loeschen nicht neu vergeben (protokoll/abgleich.md Zeile 18)
            try db.transaktion { for t in ["geraet", "token"] { try db.mitAutoincrement(t) } }
        }
        self.db = db
        serverId = try db.metaEinmal("server_id") { "srv-" + hex(try P256.zufallsBytes(6)).lowercased() }
        let ms = try db.metaEinmal("medien_schluessel") { hex(try P256.zufallsBytes(32)).lowercased() }
        medien = Medienzugang(schluessel: Array(ms.utf8))
    }

    static func hash(_ geheimnis: String) -> String { hex(SHA256.hash(Array(geheimnis.utf8))).lowercased() }

    static func neuesGeheimnis() throws -> String {
        let b = Base64.kodiere(try P256.zufallsBytes(32))
        return praefix + String(b.compactMap { z -> Character? in
            switch z { case "+": "-"; case "/": "_"; case "=": nil; default: z }
        })
    }

    // MARK: Geraete

    func geraetAnlegen(name: String, art: String, plattform: String, client: String, faehigkeiten: String? = nil,
                       jetzt: Int64) throws -> Geraet {
        try db.mitSperre {
            let s = try db.anweisung("INSERT INTO geraet (name, art, plattform, client, angelegt, faehigkeiten) VALUES (?, ?, ?, ?, ?, ?)")
            s.binde(1, name); s.binde(2, art); s.binde(3, plattform); s.binde(4, client); s.binde(5, jetzt); s.binde(6, faehigkeiten)
            try s.fertig()
            return Geraet(nummer: db.letzteZeile, name: name, art: art, plattform: plattform, faehigkeiten: faehigkeiten)
        }
    }

    /// Die letzte Spalte zaehlt die gueltigen Tokens; `?1` ist die Zeit (Sekunden, `Posix.jetzt`).
    private static let geraeteSpalten = """
        id, name, art, plattform, faehigkeiten, zuletzt_verbunden, profil,
        (SELECT count(*) FROM token t WHERE t.geraet = geraet.id AND (t.gueltig_bis IS NULL OR t.gueltig_bis > ?1))
        """

    private static func geraet(_ s: Anweisung) -> Geraet {
        Geraet(nummer: s.zahl(0), name: s.text(1), art: s.text(2), plattform: s.text(3), faehigkeiten: s.textOderNil(4),
               zuletztVerbunden: s.zahlOderNil(5), gekoppelt: s.zahl(7) > 0, profil: s.zahlOderNil(6))
    }

    func geraete() throws -> [Geraet] {
        try db.mitSperre {
            let s = try db.anweisung("SELECT \(Self.geraeteSpalten) FROM geraet ORDER BY id")
            s.binde(1, Posix.jetzt)
            var r: [Geraet] = []
            while try s.zeile() { r.append(Self.geraet(s)) }
            return r
        }
    }

    func geraet(nummer: Int64) throws -> Geraet? {
        try db.mitSperre {
            let s = try db.anweisung("SELECT \(Self.geraeteSpalten) FROM geraet WHERE id = ?2")
            s.binde(1, Posix.jetzt); s.binde(2, nummer)
            return try s.zeile() ? Self.geraet(s) : nil
        }
    }

    /// `PATCH /geraete/{id}`: nil-Felder bleiben. nil, wenn es das Geraet nicht gibt.
    func geraetAendern(nummer: Int64, name: String?, faehigkeiten: String?) throws -> Geraet? {
        try db.mitSperre {
            let s = try db.anweisung("UPDATE geraet SET name = coalesce(?, name), faehigkeiten = coalesce(?, faehigkeiten) WHERE id = ?")
            s.binde(1, name); s.binde(2, faehigkeiten); s.binde(3, nummer)
            try s.fertig()
            guard db.geaenderteZeilen > 0 else { return nil }
            let l = try db.anweisung("SELECT \(Self.geraeteSpalten) FROM geraet WHERE id = ?2")
            l.binde(1, Posix.jetzt); l.binde(2, nummer)
            return try l.zeile() ? Self.geraet(l) : nil
        }
    }

    func geraetVerbunden(nummer: Int64, jetzt: Int64) throws {
        try db.mitSperre {
            let s = try db.anweisung("UPDATE geraet SET zuletzt_verbunden = ? WHERE id = ?")
            s.binde(1, jetzt); s.binde(2, nummer)
            try s.fertig()
        }
    }

    /// Entkoppeln: Geraet und alle seine Tokens weg. Liefert die widerrufenen Tokens, nil ohne Geraet.
    func geraetEntfernen(nummer: Int64) throws -> [Int64]? {
        try db.mitSperre {
            try db.transaktion {
                let t = try db.anweisung("SELECT id FROM token WHERE geraet = ?")
                t.binde(1, nummer)
                var tokens: [Int64] = []
                while try t.zeile() { tokens.append(t.zahl(0)) }
                let d = try db.anweisung("DELETE FROM geraet WHERE id = ?")
                d.binde(1, nummer)
                try d.fertig()
                guard db.geaenderteZeilen > 0 else { return nil }
                let w = try db.anweisung("DELETE FROM token WHERE geraet = ?")
                w.binde(1, nummer)
                try w.fertig()
                return tokens
            }
        }
    }

    // MARK: Tokens

    /// Legt ein Token an und liefert es mit dem Geheimnis (nur hier im Klartext).
    func anlegen(name: String, rechte: [Recht], geraet: Int64? = nil, gueltigBis: Int64? = nil,
                 jetzt: Int64) throws -> (Token, geheimnis: String) {
        let geheimnis = try Self.neuesGeheimnis()
        let rechte = Recht.geordnet(rechte)
        return try db.mitSperre {
            let s = try db.anweisung("INSERT INTO token (name, geraet, rechte, hash, angelegt, gueltig_bis) VALUES (?, ?, ?, ?, ?, ?)")
            s.binde(1, name); s.binde(2, geraet); s.binde(3, rechte.map(\.rawValue).joined(separator: ","))
            s.binde(4, Self.hash(geheimnis)); s.binde(5, jetzt); s.binde(6, gueltigBis)
            try s.fertig()
            return (Token(nummer: db.letzteZeile, name: name, geraet: geraet, rechte: rechte, angelegt: jetzt,
                          zuletztBenutzt: nil, gueltigBis: gueltigBis), geheimnis)
        }
    }

    /// Bedingung fuer "eingerichtet": ein gueltiges Token mit `verwalten` (Server-Sitzung 31). Ein Token nur
    /// fuer den Umwandler (vom Installationsskript) zaehlt nicht.
    private static let mitVerwalten = "SELECT count(*) FROM token WHERE (',' || rechte || ',') LIKE '%,verwalten,%' AND (gueltig_bis IS NULL OR gueltig_bis > ?)"

    /// `GET /server` und `/gesundheit`: `einrichtung` ist `fertig`, sobald es ein Token mit `verwalten` gibt.
    func eingerichtet(jetzt: Int64) throws -> Bool {
        try db.mitSperre {
            let z = try db.anweisung(Self.mitVerwalten)
            z.binde(1, jetzt)
            return try z.zeile() && z.zahl(0) > 0
        }
    }

    /// `POST /einrichtung`: das erste Token mit `verwalten`, nur solange es keines gibt (sonst nil). Pruefen
    /// und Anlegen unter einer Sperre, damit zwei gleichzeitige Anfragen nicht beide eines bekommen.
    func einrichten(name: String, jetzt: Int64) throws -> (Token, geheimnis: String)? {
        let geheimnis = try Self.neuesGeheimnis()
        let rechte = Recht.geordnet(Self.rechteEinrichtung)
        return try db.mitSperre {
            try db.transaktion { () throws -> (Token, geheimnis: String)? in
                let z = try db.anweisung(Self.mitVerwalten)
                z.binde(1, jetzt)
                guard try z.zeile(), z.zahl(0) == 0 else { return nil }
                let s = try db.anweisung("INSERT INTO token (name, geraet, rechte, hash, angelegt, gueltig_bis) VALUES (?, NULL, ?, ?, ?, NULL)")
                s.binde(1, name); s.binde(2, rechte.map(\.rawValue).joined(separator: ","))
                s.binde(3, Self.hash(geheimnis)); s.binde(4, jetzt)
                try s.fertig()
                return (Token(nummer: db.letzteZeile, name: name, geraet: nil, rechte: rechte, angelegt: jetzt,
                              zuletztBenutzt: nil, gueltigBis: nil), geheimnis)
            }
        }
    }

    /// Token fuer ein frisch gekoppeltes Geraet. Prueft und legt unter einer Sperre an, damit von
    /// zwei gleichzeitigen Erstkopplungen nur eine `verwalten` bekommt. Erstkopplung heisst seit
    /// Server-Sitzung 31: es gibt noch kein Token mit `verwalten` (frueher: gar keines; das Token des
    /// Umwandlers aus dem Installationsskript nahm dem ersten Geraet sonst die Verwaltung).
    func anlegenNachKopplung(name: String, geraet: Int64, gueltigBis: Int64? = nil, jetzt: Int64) throws -> (Token, geheimnis: String, erstkopplung: Bool) {
        let geheimnis = try Self.neuesGeheimnis()
        return try db.mitSperre {
            try db.transaktion {
                let z = try db.anweisung(Self.mitVerwalten)
                z.binde(1, jetzt)
                let erst = try z.zeile() && z.zahl(0) == 0
                let rechte = Recht.geordnet(Self.rechteNachKopplung + (erst ? [.verwalten] : []))
                let s = try db.anweisung("INSERT INTO token (name, geraet, rechte, hash, angelegt, gueltig_bis) VALUES (?, ?, ?, ?, ?, ?)")
                s.binde(1, name); s.binde(2, geraet); s.binde(3, rechte.map(\.rawValue).joined(separator: ","))
                s.binde(4, Self.hash(geheimnis)); s.binde(5, jetzt); s.binde(6, gueltigBis)
                try s.fertig()
                return (Token(nummer: db.letzteZeile, name: name, geraet: geraet, rechte: rechte, angelegt: jetzt,
                              zuletztBenutzt: nil, gueltigBis: gueltigBis), geheimnis, erst)
            }
        }
    }

    /// Rotation (`POST /ich/erneuern`): neues Token mit Name, Rechten und Geraet des alten; das alte gilt
    /// noch `nachlauf` Sekunden (laufende Anfragen, Umstellen im Client), hoechstens bis zu seinem Ablauf.
    /// Ein schon erneuertes Token erneuert nicht noch einmal: nil (sonst koennte ein abgefangenes altes
    /// Token in seinem Nachlauf beliebig viele neue mit voller Laufzeit erzeugen).
    func erneuern(_ alt: Token, gueltigBis: Int64?, nachlauf: Int64 = 600, jetzt: Int64) throws -> (Token, geheimnis: String)? {
        let geheimnis = try Self.neuesGeheimnis()
        return try db.mitSperre {
            try db.transaktion {
                let offen = try { () throws -> Bool in
                    let v = try db.anweisung("SELECT nachfolger FROM token WHERE id = ?")
                    v.binde(1, alt.nummer)
                    return try v.zeile() && v.zahlOderNil(0) == nil
                }()
                guard offen else { return nil }
                // die Profilwahl eines Tokens ohne Geraet zieht mit
                let s = try db.anweisung("INSERT INTO token (name, geraet, rechte, hash, angelegt, gueltig_bis, profil) VALUES (?, ?, ?, ?, ?, ?, (SELECT profil FROM token WHERE id = ?))")
                s.binde(1, alt.name); s.binde(2, alt.geraet); s.binde(3, alt.rechte.map(\.rawValue).joined(separator: ","))
                s.binde(4, Self.hash(geheimnis)); s.binde(5, jetzt); s.binde(6, gueltigBis); s.binde(7, alt.nummer)
                try s.fertig()
                let neu = Token(nummer: db.letzteZeile, name: alt.name, geraet: alt.geraet, rechte: alt.rechte, angelegt: jetzt,
                                zuletztBenutzt: nil, gueltigBis: gueltigBis)
                let ende = min(alt.gueltigBis ?? Int64.max, jetzt + nachlauf)
                let u = try db.anweisung("UPDATE token SET gueltig_bis = ?, nachfolger = ? WHERE id = ?")
                u.binde(1, ende); u.binde(2, neu.nummer); u.binde(3, alt.nummer)
                try u.fertig()
                return (neu, geheimnis)
            }
        }
    }

    /// Prueft ein vorgelegtes Geheimnis. Unbekannt, widerrufen oder abgelaufen: nil.
    func pruefen(_ geheimnis: String, jetzt: Int64) throws -> Token? {
        guard geheimnis.hasPrefix(Self.praefix), geheimnis.utf8.count < 200 else { return nil }
        return try db.mitSperre {
            let s = try db.anweisung("SELECT \(Self.spalten) FROM token WHERE hash = ?")
            s.binde(1, Self.hash(geheimnis))
            guard try s.zeile() else { return nil }
            var t = Self.token(s)
            if let bis = t.gueltigBis, bis <= jetzt { return nil }
            // Im Speicher auf die Minute genau, auf der Platte hoechstens einmal je Stunde und Token (Schonung der
            // Karte, Server-Sitzung 42: ein Umwandler fragt rund um die Uhr, das war ein Schreibvorgang je Minute)
            let gemerkt = benutzt.withLockedValue { $0[t.nummer] }
            if let gemerkt, gemerkt > (t.zuletztBenutzt ?? 0) { t.zuletztBenutzt = gemerkt }
            if (t.zuletztBenutzt ?? 0) <= jetzt - Self.benutztGenauigkeit {
                let aufPlatte = Self.token(s).zuletztBenutzt
                // Die Abfrage abschliessen, bevor geschrieben wird: steht sie noch auf ihrer Zeile, laesst SQLite den
                // automatischen Checkpoint nach dem UPDATE still aus, und weil dies fast der einzige Schreibvorgang in
                // zugang.sqlite ist, wuchs das WAL ohne Ende (Lauf 63 am Pi: 10,7 MB neben 36 KB Datenbank).
                s.zuruecksetzen()
                if aufPlatte.map({ $0 <= jetzt - Self.benutztSichern }) ?? true {
                    let a = try db.anweisung("UPDATE token SET zuletzt_benutzt = ? WHERE id = ?")
                    a.binde(1, jetzt); a.binde(2, t.nummer)
                    try a.fertig()
                }
                benutzt.withLockedValue { $0[t.nummer] = jetzt }
                t.zuletztBenutzt = jetzt
            }
            return t
        }
    }

    func tokens() throws -> [Token] {
        try db.mitSperre {
            let s = try db.anweisung("SELECT \(Self.spalten) FROM token ORDER BY id")
            var r: [Token] = []
            let gemerkt = benutzt.withLockedValue { $0 }
            while try s.zeile() {
                var t = Self.token(s)
                if let g = gemerkt[t.nummer], g > (t.zuletztBenutzt ?? 0) { t.zuletztBenutzt = g }
                r.append(t)
            }
            return r
        }
    }

    func token(nummer: Int64) throws -> Token? {
        try db.mitSperre {
            let s = try db.anweisung("SELECT \(Self.spalten) FROM token WHERE id = ?")
            s.binde(1, nummer)
            guard try s.zeile() else { return nil }
            var t = Self.token(s)
            if let g = benutzt.withLockedValue({ $0[nummer] }), g > (t.zuletztBenutzt ?? 0) { t.zuletztBenutzt = g }
            return t
        }
    }

    /// true, wenn es das Token gab. Vorgaenger im Nachlauf einer Rotation gehen mit (wer das neue
    /// widerruft, will das Geraet aussperren, nicht noch zehn Minuten mit dem alten Token).
    @discardableResult
    func widerrufen(nummer: Int64) throws -> Bool {
        try db.mitSperre {
            let gab = try { () throws -> Bool in
                let g = try db.anweisung("SELECT count(*) FROM token WHERE id = ?")
                g.binde(1, nummer)
                return try g.zeile() && g.zahl(0) > 0
            }()
            guard gab else { return false }
            let s = try db.anweisung("""
                WITH RECURSIVE kette(id) AS (SELECT ? UNION SELECT t.id FROM token t JOIN kette k ON t.nachfolger = k.id)
                DELETE FROM token WHERE id IN kette
                """)
            s.binde(1, nummer)
            try s.fertig()
            return true
        }
    }

    // MARK: Profilwahl

    /// Gewaehltes Profil (Nummer) fuer ein Token: das des Geraets, sonst das des Tokens; nil ohne Wahl.
    /// Ob es das Profil noch gibt, prueft der Katalog (`wirksamesProfil`).
    func profilNummer(_ t: Token) throws -> Int64? {
        try db.mitSperre {
            let s = try db.anweisung(t.geraet == nil ? "SELECT profil FROM token WHERE id = ?" : "SELECT profil FROM geraet WHERE id = ?")
            s.binde(1, t.geraet ?? t.nummer)
            return try s.zeile() ? s.zahlOderNil(0) : nil
        }
    }

    /// Gewaehltes Profil eines Geraets (nil ohne Wahl).
    func profilNummer(geraet: Int64) throws -> Int64? {
        try db.mitSperre {
            let s = try db.anweisung("SELECT profil FROM geraet WHERE id = ?")
            s.binde(1, geraet)
            return try s.zeile() ? s.zahlOderNil(0) : nil
        }
    }

    /// Profil fuer ein Geraet waehlen (nil: zurueck auf das Standardprofil).
    func profilWaehlen(geraet: Int64, _ profil: Int64?) throws {
        try db.mitSperre {
            let s = try db.anweisung("UPDATE geraet SET profil = ? WHERE id = ?")
            s.binde(1, profil); s.binde(2, geraet)
            try s.fertig()
        }
    }

    /// Profil fuer das Token waehlen; ein Geraete-Token waehlt fuer sein Geraet.
    func profilWaehlen(_ t: Token, _ profil: Int64?) throws {
        if let g = t.geraet { return try profilWaehlen(geraet: g, profil) }
        try db.mitSperre {
            let s = try db.anweisung("UPDATE token SET profil = ? WHERE id = ?")
            s.binde(1, profil); s.binde(2, t.nummer)
            try s.fertig()
        }
    }

    /// Geloeschtes Profil: Geraete und Tokens fallen auf das Standardprofil zurueck.
    func profilVergessen(_ profil: Int64) throws {
        try db.mitSperre {
            for t in ["geraet", "token"] {
                let s = try db.anweisung("UPDATE \(t) SET profil = NULL WHERE profil = ?")
                s.binde(1, profil)
                try s.fertig()
            }
        }
    }

    /// `tok-12` -> 12; alles andere nil.
    static func nummer(_ id: String, praefix: String) -> Int64? {
        guard id.hasPrefix(praefix), let n = Int64(id.dropFirst(praefix.count)), n > 0,
              id.dropFirst(praefix.count).first != "+" else { return nil }
        return n
    }

    private static let spalten = "id, name, geraet, rechte, angelegt, zuletzt_benutzt, gueltig_bis"

    private static func token(_ s: Anweisung) -> Token {
        Token(nummer: s.zahl(0), name: s.text(1), geraet: s.zahlOderNil(2), rechte: Recht.liste(s.text(3)) ?? [],
              angelegt: s.zahl(4), zuletztBenutzt: s.zahlOderNil(5), gueltigBis: s.zahlOderNil(6))
    }
}
