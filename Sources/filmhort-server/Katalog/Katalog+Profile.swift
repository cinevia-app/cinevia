import FilmhortProtokoll

/// Profile je Server (Server-Sitzung 14, docs/server.md "Profile"): Tabelle `profil`; Fortschritt,
/// Versatz und Listen haengen am Profil (`fortschritt.profil`, `versatz.profil`, `liste_eintrag.konto`
/// = `pro-<n>`). Genau ein Profil ist das Standardprofil; der erste Start mit dieser Fassung legt es
/// an ("Familie") und stellt die bisherigen Staende darauf um. Welches Profil ein Geraet oder Token
/// gerade nutzt, steht im Zugang (`geraet.profil`, `token.profil`).
struct ProfilZeile: Sendable, Equatable {
    var nummer: Int64
    var name: String
    var farbe: String?
    var symbol: String?
    var fsk: Int?
    var ohneFskZeigen: Bool
    /// `salz:hash` (hex), nil ohne PIN.
    var pin: String?
    var standard: Bool
    var angelegt: Int64
    var geaendert: Int64?

    var id: String { "pro-\(nummer)" }
    /// Konto-Kennung fuer `liste_eintrag`.
    var konto: String { id }

    var protokoll: Profil {
        Profil(id: id, name: name, farbe: farbe, symbol: symbol, fsk: fsk, ohneFskZeigen: fsk == nil ? nil : ohneFskZeigen,
               pinGesetzt: pin != nil, standard: standard, angelegtAm: Zeitformat.iso(angelegt), geaendertAm: geaendert.map(Zeitformat.iso))
    }

    /// Wie `Profil.sieht(fsk:)`, aber ohne die Protokollform zu bauen (die formatiert Zeitpunkte; je
    /// Titelzeile zu teuer, Liste 15 Punkt 3).
    func sieht(fsk titelFsk: Int?) -> Bool {
        guard let grenze = fsk else { return true }
        guard let f = titelFsk else { return ohneFskZeigen }
        return f <= grenze
    }
    /// Ohne Altersfreigabe sieht das Profil alles (die meisten Profile; spart das Filtern).
    var siehtAlles: Bool { fsk == nil }
}

enum ProfilErgebnis: Sendable, Equatable {
    case ok(ProfilZeile)
    case fehlt
    case ungueltig(feld: String, Meldung)
    /// Das Standardprofil laesst sich nicht loeschen.
    case standard
}

extension Katalog {
    static let standardProfilName = "Familie"
    /// Runden des PIN-Hashes (SHA-256 ueber Salz und PIN, wiederholt): eine 4-stellige PIN bleibt
    /// raetbar, wer die Datenbank hat; gegen Raten ueber das Netz hilft die Versuchsgrenze.
    static let pinRunden = 20_000

    /// Im Init des Katalogs (unter der Sperre): Tabelle, Standardprofil, Umstellung alter Staende.
    func profileTabelle() throws {
        try db.ausfuehren("""
            CREATE TABLE IF NOT EXISTS profil (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name TEXT NOT NULL,
                farbe TEXT,
                symbol TEXT,
                fsk INTEGER,
                ohne_fsk_zeigen INTEGER NOT NULL DEFAULT 0,
                pin TEXT,
                standard INTEGER NOT NULL DEFAULT 0,
                angelegt INTEGER NOT NULL,
                geaendert INTEGER
            )
            """)
        let std = try standardNummerRoh() ?? {
            let s = try db.anweisung("INSERT INTO profil (name, standard, angelegt) VALUES (?, 1, ?)")
            s.binde(1, Self.standardProfilName); s.binde(2, Posix.jetzt)
            try s.fertig()
            return db.letzteZeile
        }()
        // Fortschritt und Versatz: Schluessel (profil, titel) bzw. (profil, fassung)
        if try !spalteDa("fortschritt", "profil") {
            try db.transaktion {
                try db.ausfuehren("""
                    CREATE TABLE fortschritt_neu (
                        profil INTEGER NOT NULL,
                        titel INTEGER NOT NULL,
                        fassung INTEGER,
                        position REAL NOT NULL,
                        dauer REAL,
                        gesehen INTEGER NOT NULL,
                        geaendert INTEGER NOT NULL,
                        geraet INTEGER,
                        PRIMARY KEY (profil, titel)
                    );
                    INSERT INTO fortschritt_neu SELECT \(std), titel, fassung, position, dauer, gesehen, geaendert, geraet FROM fortschritt;
                    DROP TABLE fortschritt;
                    ALTER TABLE fortschritt_neu RENAME TO fortschritt;
                    CREATE INDEX IF NOT EXISTS fortschritt_titel ON fortschritt (titel);
                    """)
            }
        }
        if try !spalteDa("versatz", "profil") {
            try db.transaktion {
                try db.ausfuehren("""
                    CREATE TABLE versatz_neu (
                        profil INTEGER NOT NULL,
                        fassung INTEGER NOT NULL,
                        ton_ms INTEGER NOT NULL,
                        untertitel_ms INTEGER NOT NULL,
                        geaendert INTEGER NOT NULL,
                        geraet INTEGER,
                        PRIMARY KEY (profil, fassung)
                    );
                    INSERT INTO versatz_neu SELECT \(std), fassung, ton_ms, untertitel_ms, geaendert, geraet FROM versatz;
                    DROP TABLE versatz;
                    ALTER TABLE versatz_neu RENAME TO versatz;
                    """)
            }
        }
        // Listen der Geraete und Tokens (ger-<n>, tok-<n>) gehen in das Standardprofil; derselbe Titel
        // auf zwei Listen behaelt den aelteren Zeitpunkt.
        try db.transaktion {
            try db.ausfuehren("""
                INSERT OR IGNORE INTO liste_eintrag (liste, konto, titel, hinzugefuegt)
                  SELECT liste, 'pro-\(std)', titel, min(hinzugefuegt) FROM liste_eintrag WHERE konto NOT LIKE 'pro-%' GROUP BY liste, titel;
                DELETE FROM liste_eintrag WHERE konto NOT LIKE 'pro-%';
                """)
        }
    }

    func standardNummerRoh() throws -> Int64? {
        let s = try db.anweisung("SELECT id FROM profil WHERE standard = 1 ORDER BY id LIMIT 1")
        return try s.zeile() ? s.zahl(0) : nil
    }

    private static let profilSpalten = "id, name, farbe, symbol, fsk, ohne_fsk_zeigen, pin, standard, angelegt, geaendert"

    private static func profilZeile(_ s: Anweisung) -> ProfilZeile {
        ProfilZeile(nummer: s.zahl(0), name: s.text(1), farbe: s.textOderNil(2), symbol: s.textOderNil(3),
                    fsk: s.zahlOderNil(4).map(Int.init), ohneFskZeigen: s.zahl(5) != 0, pin: s.textOderNil(6),
                    standard: s.zahl(7) != 0, angelegt: s.zahl(8), geaendert: s.zahlOderNil(9))
    }

    func profileRoh() throws -> [ProfilZeile] {
        if let p = profilSpeicher { return p }
        let s = try db.anweisung("SELECT \(Self.profilSpalten) FROM profil ORDER BY id")
        var r: [ProfilZeile] = []
        while try s.zeile() { r.append(Self.profilZeile(s)) }
        profilSpeicher = r
        return r
    }

    /// Alle Profile, das Standardprofil zuerst, sonst in der Reihenfolge des Anlegens.
    func profile() throws -> [ProfilZeile] {
        try db.mitSperre { try profileRoh().sorted { ($0.standard ? 0 : 1, $0.nummer) < ($1.standard ? 0 : 1, $1.nummer) } }
    }

    func profil(_ nummer: Int64) throws -> ProfilZeile? {
        try db.mitSperre { try profileRoh().first { $0.nummer == nummer } }
    }

    /// Das Profil mit dieser Nummer, sonst (nil, geloescht) das Standardprofil.
    func wirksamesProfil(_ nummer: Int64?) throws -> ProfilZeile {
        try db.mitSperre {
            let alle = try profileRoh()
            if let n = nummer, let p = alle.first(where: { $0.nummer == n }) { return p }
            guard let s = alle.first(where: \.standard) ?? alle.first else { throw KatalogFehler.sqlite("kein Profil") }
            return s
        }
    }

    // MARK: Pruefen der Felder

    private static func pruefeName(_ n: String) -> String? {
        let t = n.ohneRand(" ")
        return t.isEmpty || t.count > 40 ? nil : t
    }

    private static func pruefeFarbe(_ f: String) -> Bool {
        f.utf8.count == 7 && f.first == "#" && f.dropFirst().allSatisfy(\.isHexDigit)
    }

    private static func pruefeSymbol(_ s: String) -> Bool {
        (1...32).contains(s.utf8.count) && s.utf8.allSatisfy { ($0 >= 0x61 && $0 <= 0x7A) || ($0 >= 0x30 && $0 <= 0x39) || $0 == 0x2D || $0 == 0x5F }
    }

    private static func pruefePin(_ p: String) -> Bool {
        Profil.pinLaengen.contains(p.utf8.count) && p.utf8.allSatisfy { $0 >= 0x30 && $0 <= 0x39 }
    }

    static func pinHash(_ pin: String, salz: [UInt8]) -> String {
        var h = SHA256.hash(salz + Array(pin.utf8))
        for _ in 1..<pinRunden { h = SHA256.hash(h + salz) }
        return hex(salz).lowercased() + ":" + hex(h).lowercased()
    }

    static func neuerPinHash(_ pin: String) throws -> String { pinHash(pin, salz: try P256.zufallsBytes(16)) }

    /// Vergleich in fester Zeit (nicht schon am ersten falschen Zeichen aufhoeren).
    static func pinPasst(_ pin: String, _ gespeichert: String) -> Bool {
        let teile = gespeichert.split(separator: ":")
        guard teile.count == 2, let salz = ausHex(String(teile[0])) else { return false }
        let a = Array(pinHash(pin, salz: salz).utf8), b = Array(gespeichert.utf8)
        guard a.count == b.count else { return false }
        return zip(a, b).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }

    private static func ausHex(_ s: String) -> [UInt8]? {
        let z = Array(s.utf8)
        guard z.count % 2 == 0 else { return nil }
        var r: [UInt8] = []
        var i = 0
        while i < z.count {
            guard let w = UInt8(String(decoding: z[i..<i + 2], as: UTF8.self), radix: 16) else { return nil }
            r.append(w); i += 2
        }
        return r
    }

    private static func fskUngueltig(_ f: Int) -> ProfilErgebnis? {
        Profil.fskStufen.contains(f) ? nil : .ungueltig(feld: "fsk", Meldung("fsk_stufe", ["stufen": .text("0, 6, 12, 16, 18")]))
    }

    // MARK: Anlegen, Aendern, Loeschen

    func profilAnlegen(_ a: ProfilAnlage, jetzt: Int64) throws -> ProfilErgebnis {
        guard let name = Self.pruefeName(a.name) else { return .ungueltig(feld: "name", Meldung("profil_name")) }
        if let f = a.farbe, !Self.pruefeFarbe(f) { return .ungueltig(feld: "farbe", Meldung("profil_farbe")) }
        if let s = a.symbol, !Self.pruefeSymbol(s) { return .ungueltig(feld: "symbol", Meldung("profil_symbol")) }
        if let f = a.fsk, let u = Self.fskUngueltig(f) { return u }
        if let p = a.pin, !Self.pruefePin(p) { return .ungueltig(feld: "pin", Meldung("profil_pin")) }
        let hash = try a.pin.map(Self.neuerPinHash)
        let p: ProfilZeile = try db.mitSperre {
            try db.transaktion {
                if a.standard == true { try db.ausfuehren("UPDATE profil SET standard = 0") }
                let s = try db.anweisung("INSERT INTO profil (name, farbe, symbol, fsk, ohne_fsk_zeigen, pin, standard, angelegt) VALUES (?, ?, ?, ?, ?, ?, ?, ?)")
                s.binde(1, name); s.binde(2, a.farbe); s.binde(3, a.symbol); s.binde(4, a.fsk.map(Int64.init))
                s.binde(5, Int64(a.ohneFskZeigen == true ? 1 : 0)); s.binde(6, hash); s.binde(7, Int64(a.standard == true ? 1 : 0)); s.binde(8, jetzt)
                try s.fertig()
                let n = db.letzteZeile
                profilSpeicher = nil
                guard let p = try profileRoh().first(where: { $0.nummer == n }) else { throw KatalogFehler.sqlite("Profil \(n) fehlt") }
                return p
            }
        }
        profilGemeldet(p.id, .angelegt, p)
        return .ok(p)
    }

    func profilAendern(_ nummer: Int64, _ a: ProfilAenderung, jetzt: Int64) throws -> ProfilErgebnis {
        var name: String?
        if let n = a.name { guard let t = Self.pruefeName(n) else { return .ungueltig(feld: "name", Meldung("profil_name")) }; name = t }
        if let f = a.farbe.wert, !Self.pruefeFarbe(f) { return .ungueltig(feld: "farbe", Meldung("profil_farbe")) }
        if let s = a.symbol.wert, !Self.pruefeSymbol(s) { return .ungueltig(feld: "symbol", Meldung("profil_symbol")) }
        if let f = a.fsk.wert, let u = Self.fskUngueltig(f) { return u }
        if let p = a.pin.wert, !Self.pruefePin(p) { return .ungueltig(feld: "pin", Meldung("profil_pin")) }
        if a.standard == false { return .ungueltig(feld: "standard", Meldung("profil_standard_wechseln")) }
        let pinNeu: String?? = switch a.pin { case .bleibt: .none; case .loeschen: .some(nil); case let .setzen(p): .some(try Self.neuerPinHash(p)) }
        let p: ProfilZeile? = try db.mitSperre {
            try db.transaktion {
                guard var p = try profileRoh().first(where: { $0.nummer == nummer }) else { return nil }
                if let name { p.name = name }
                switch a.farbe { case .bleibt: break; case .loeschen: p.farbe = nil; case let .setzen(f): p.farbe = f }
                switch a.symbol { case .bleibt: break; case .loeschen: p.symbol = nil; case let .setzen(s): p.symbol = s }
                switch a.fsk { case .bleibt: break; case .loeschen: p.fsk = nil; case let .setzen(f): p.fsk = f }
                if let o = a.ohneFskZeigen { p.ohneFskZeigen = o }
                if let neu = pinNeu { p.pin = neu }
                if a.standard == true, !p.standard {
                    try db.ausfuehren("UPDATE profil SET standard = 0")
                    p.standard = true
                }
                p.geaendert = jetzt
                let s = try db.anweisung("UPDATE profil SET name = ?, farbe = ?, symbol = ?, fsk = ?, ohne_fsk_zeigen = ?, pin = ?, standard = ?, geaendert = ? WHERE id = ?")
                s.binde(1, p.name); s.binde(2, p.farbe); s.binde(3, p.symbol); s.binde(4, p.fsk.map(Int64.init))
                s.binde(5, Int64(p.ohneFskZeigen ? 1 : 0)); s.binde(6, p.pin); s.binde(7, Int64(p.standard ? 1 : 0)); s.binde(8, jetzt); s.binde(9, nummer)
                try s.fertig()
                profilSpeicher = nil
                return p
            }
        }
        guard let p else { return .fehlt }
        profilGemeldet(p.id, .geaendert, p)
        return .ok(p)
    }

    /// Loescht das Profil mit Fortschritt, Versatz und Listen. Geraete und Tokens, die es gewaehlt
    /// hatten, fallen auf das Standardprofil zurueck (`wirksamesProfil`).
    func profilLoeschen(_ nummer: Int64) throws -> ProfilErgebnis {
        let p: ProfilErgebnis = try db.mitSperre {
            try db.transaktion {
                guard let p = try profileRoh().first(where: { $0.nummer == nummer }) else { return .fehlt }
                guard !p.standard else { return .standard }
                let s = try db.anweisung("DELETE FROM profil WHERE id = ?")
                s.binde(1, nummer); try s.fertig()
                for t in ["fortschritt", "versatz"] {
                    let d = try db.anweisung("DELETE FROM \(t) WHERE profil = ?")
                    d.binde(1, nummer); try d.fertig()
                }
                let l = try db.anweisung("DELETE FROM liste_eintrag WHERE konto = ?")
                l.binde(1, p.konto); try l.fertig()
                profilSpeicher = nil
                return .ok(p)
            }
        }
        if case let .ok(z) = p { profilGemeldet(z.id, .entfernt, nil) }
        return p
    }

    private func profilGemeldet(_ id: String, _ art: ProfilGeaendert.Art, _ p: ProfilZeile?) {
        if let d = try? JSONWert.aus(ProfilGeaendert(profilId: id, art: art, profil: p?.protokoll)).objekt {
            ereignisse?.senden(.profilGeaendert, d)
        }
    }

    // MARK: Altersfreigabe

    /// Ohne Sperre. Titel-Nummern, die dieses Profil nicht sieht (leer ohne Altersfreigabe).
    func gesperrteTitelOhneSperre(_ p: ProfilZeile) throws -> Set<Int64> {
        guard !p.siehtAlles else { return [] }
        return Set(try zeilen().filter { !p.sieht(fsk: $0.fsk) }.map(\.id))
    }

    func gesperrteTitel(_ p: ProfilZeile) throws -> Set<Int64> {
        guard !p.siehtAlles else { return [] }
        return try db.mitSperre { try gesperrteTitelOhneSperre(p) }
    }

    /// Unter der Sperre. FSK je Titel (aus der Titelliste, einmal je Stand aufgebaut).
    func fskJeTitel() throws -> [Int64: Int?] {
        if let f = fskSpeicher, titelSpeicher != nil { return f }
        let z = try zeilen()
        var f: [Int64: Int?] = [:]
        f.reserveCapacity(z.count)
        for zeile in z { f[zeile.id] = zeile.fsk }
        fskSpeicher = f
        return f
    }

    /// Sieht das Profil den Titel? Unbekannte Titel: true (der Aufrufer antwortet 404).
    func sieht(_ p: ProfilZeile, titel: Int64) throws -> Bool {
        guard !p.siehtAlles else { return true }
        return try db.mitSperre {
            guard let f = try fskJeTitel()[titel] else { return true }
            return p.sieht(fsk: f)
        }
    }

    /// Sieht das Profil eine Serie? Gesperrt, wenn es keine ihrer Folgen sieht (Bilder und Folgenliste,
    /// Liste 15 Punkt 4). Unbekannte Serien: true (der Aufrufer antwortet 404).
    func sieht(_ p: ProfilZeile, serie kennung: String) throws -> Bool {
        guard !p.siehtAlles else { return true }
        return try db.mitSperre {
            var bekannt = false
            for z in try zeilen() {
                guard let s = z.identitaet.serie, Self.serienKennung(s) == kennung else { continue }
                if p.sieht(fsk: z.fsk) { return true }
                bekannt = true
            }
            return !bekannt
        }
    }

    /// Sieht das Profil eine Fassung? Sie ist gesperrt, wenn jeder Titel, zu dem sie gehoert, gesperrt ist.
    /// Unbekannte Fassungen: true (der Aufrufer antwortet 404).
    func sieht(_ p: ProfilZeile, fassung: Int64) throws -> Bool {
        guard !p.siehtAlles else { return true }
        return try db.mitSperre {
            let titel: [Int64] = try {
                let s = try db.anweisung("SELECT titel FROM fassung WHERE id = ? OR ort = (SELECT ort FROM fassung WHERE id = ?)")
                s.binde(1, fassung); s.binde(2, fassung)
                var r: [Int64] = []
                while try s.zeile() { r.append(s.zahl(0)) }
                return r
            }()
            guard !titel.isEmpty else { return true }
            // Nur die FSK dieser Titel nachsehen statt der Menge aller gesperrten (Liste 15 Punkt 3)
            let fsk = try fskJeTitel()
            return titel.contains { n in fsk[n].map { p.sieht(fsk: $0) } ?? true }   // ohne Zeile: nicht sperren
        }
    }
}
