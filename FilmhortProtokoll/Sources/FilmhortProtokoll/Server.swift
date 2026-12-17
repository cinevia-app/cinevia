// Selbstauskunft, Pairing und Tokens (Tags `server` und `pairing`).

/// `GET /server`, ohne Token abrufbar.
public struct ServerAuskunft: Codable, Sendable, Equatable {
    public var name: String
    public var serverId: String
    public var protokollVersion: String
    public var protokollVersionen: [String]
    public var software: Programm?
    /// SHA-256 des TLS-Zertifikats, hex mit Doppelpunkten (fuer Menschen).
    public var fingerabdruck: String?
    /// SHA-256 des SubjectPublicKeyInfo, Base64. Diesen Wert pinnen Clients.
    public var schluesselFingerabdruck: String?
    public var erweiterungen: [Erweiterung]
    public var mcpPfad: String?
    public var pairingOffen: Bool?
    /// Last des Rechners (Server-Sitzung 17); Clients zeigen damit eine Ueberlastung an.
    public var last: Last?
    /// `offen`: noch kein Token mit `verwalten`, `POST /einrichtung` legt es an (Server-Sitzung 31).
    public var einrichtung: Einrichtung?
    /// Neuere Fassung im Aktualisierungskanal (Server-Sitzung 32).
    public var aktualisierungVerfuegbar: String?
    /// Trockenlauf der Wiederherstellung der neuesten Sicherung (Server-Sitzung 44).
    public var sicherungGeprueft: SicherungGeprueft?

    public init(name: String, serverId: String, protokollVersion: String = Protokoll.version,
                protokollVersionen: [String] = [Protokoll.version], software: Programm? = nil, fingerabdruck: String? = nil,
                schluesselFingerabdruck: String? = nil, erweiterungen: [Erweiterung] = [], mcpPfad: String? = nil,
                pairingOffen: Bool? = nil, last: Last? = nil, einrichtung: Einrichtung? = nil, aktualisierungVerfuegbar: String? = nil,
                sicherungGeprueft: SicherungGeprueft? = nil) {
        self.name = name
        self.serverId = serverId
        self.protokollVersion = protokollVersion
        self.protokollVersionen = protokollVersionen
        self.software = software
        self.fingerabdruck = fingerabdruck
        self.schluesselFingerabdruck = schluesselFingerabdruck
        self.erweiterungen = erweiterungen
        self.mcpPfad = mcpPfad
        self.pairingOffen = pairingOffen
        self.last = last
        self.einrichtung = einrichtung
        self.aktualisierungVerfuegbar = aktualisierungVerfuegbar
        self.sicherungGeprueft = sicherungGeprueft
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case last, einrichtung, aktualisierungVerfuegbar = "aktualisierung_verfuegbar", sicherungGeprueft = "sicherung_geprueft"
        case name, serverId = "server_id", protokollVersion = "protokoll_version"
        case protokollVersionen = "protokoll_versionen", software, fingerabdruck
        case schluesselFingerabdruck = "schluessel_fingerabdruck", erweiterungen
        case mcpPfad = "mcp_pfad", pairingOffen = "pairing_offen"
    }
}

/// `ServerAuskunft.last`: Last des Rechners zum Zeitpunkt der Anfrage. Alle Felder optional (iowait
/// gibt es nur unter Linux).
public struct Last: Codable, Sendable, Equatable {
    /// Mittlere Last ueber 1, 5 und 15 Minuten (`getloadavg`).
    public var loadavg: [Double]?
    /// Prozessorkerne, zum Einordnen von `loadavg`.
    public var kerne: Int?
    /// Anteil der Prozessorzeit, die auf Ein- und Ausgabe wartet, in Prozent seit der vorigen Abfrage.
    public var iowaitProzent: Double?
    /// Dauer der letzten Katalogabfrage (`GET /titel`, `/serien`, Folgen, Listen) in Millisekunden.
    public var katalogMs: Int?
    /// Gerade laeuft mindestens ein Stream (das Einlesen ist dann gedrosselt).
    public var streamLaeuft: Bool?

    public init(loadavg: [Double]? = nil, kerne: Int? = nil, iowaitProzent: Double? = nil, katalogMs: Int? = nil, streamLaeuft: Bool? = nil) {
        self.loadavg = loadavg
        self.kerne = kerne
        self.iowaitProzent = iowaitProzent
        self.katalogMs = katalogMs
        self.streamLaeuft = streamLaeuft
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case loadavg, kerne, iowaitProzent = "iowait_prozent", katalogMs = "katalog_ms", streamLaeuft = "stream_laeuft"
    }
}

/// `GET /gesundheit`: ohne Token, fuer systemd, Docker-Healthcheck und Uptime-Pruefer. Nennt nichts
/// ueber Katalog, Geraete oder Rechner ausser der Version.
public struct Gesundheit: Codable, Sendable, Equatable {
    /// Immer `ok`, solange der Server antwortet (offen fuer spaetere Werte).
    public var status: String
    /// Version der Server-Software.
    public var version: String
    /// Sekunden seit dem Start des Servers.
    public var laufzeitSekunden: Int
    /// Das erste Einlesen der Quellen seit dem Start ist fertig. Bis dahin antwortet der Server mit dem
    /// Katalog vom letzten Lauf.
    public var katalogBereit: Bool
    /// Wie `ServerAuskunft.einrichtung` (Server-Sitzung 31).
    public var einrichtung: Einrichtung?
    /// Warum `status` `eingeschraenkt` ist; fehlt bei `ok` (Server-Sitzung 31).
    public var gruende: [GesundheitGrund]?
    /// Wie `ServerAuskunft.aktualisierungVerfuegbar` (Server-Sitzung 32).
    public var aktualisierungVerfuegbar: String?
    /// Wie `ServerAuskunft.sicherungGeprueft` (Server-Sitzung 44); bei `fehler` dazu der Grund `sicherung_nicht_wiederherstellbar`.
    public var sicherungGeprueft: SicherungGeprueft?

    public init(status: String = "ok", version: String, laufzeitSekunden: Int, katalogBereit: Bool, einrichtung: Einrichtung? = nil,
                gruende: [GesundheitGrund]? = nil, aktualisierungVerfuegbar: String? = nil, sicherungGeprueft: SicherungGeprueft? = nil) {
        self.status = status
        self.version = version
        self.laufzeitSekunden = laufzeitSekunden
        self.katalogBereit = katalogBereit
        self.einrichtung = einrichtung
        self.gruende = gruende
        self.aktualisierungVerfuegbar = aktualisierungVerfuegbar
        self.sicherungGeprueft = sicherungGeprueft
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case status, version, laufzeitSekunden = "laufzeit_sekunden", katalogBereit = "katalog_bereit", einrichtung, gruende
        case aktualisierungVerfuegbar = "aktualisierung_verfuegbar", sicherungGeprueft = "sicherung_geprueft"
    }
}

/// `POST /einrichtung`: Name des ersten Verwaltungszugangs.
public struct EinrichtungAnfrage: Codable, Sendable, Equatable {
    public var name: String

    public init(name: String) { self.name = name }

    enum CodingKeys: String, CodingKey, CaseIterable { case name }
}

/// Antwort von `POST /einrichtung`: das erste Token mit `verwalten`, nur dieses eine Mal im Klartext.
public struct EinrichtungErgebnis: Codable, Sendable, Equatable {
    public var token: String
    public var tokenId: String
    public var name: String
    public var rechte: [Recht]
    public var fingerabdruck: String?
    public var schluesselFingerabdruck: String?

    public init(token: String, tokenId: String, name: String, rechte: [Recht], fingerabdruck: String? = nil,
                schluesselFingerabdruck: String? = nil) {
        self.token = token
        self.tokenId = tokenId
        self.name = name
        self.rechte = rechte
        self.fingerabdruck = fingerabdruck
        self.schluesselFingerabdruck = schluesselFingerabdruck
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case token, tokenId = "token_id", name, rechte, fingerabdruck, schluesselFingerabdruck = "schluessel_fingerabdruck"
    }
}

/// `GET /einrichtung/laufwerke`.
public struct Laufwerke: Codable, Sendable, Equatable {
    public var eintraege: [Laufwerk]

    public init(eintraege: [Laufwerk]) { self.eintraege = eintraege }

    enum CodingKeys: String, CodingKey, CaseIterable { case eintraege }
}

/// Ein eingehaengtes Laufwerk mit Ordnern, die Filme enthalten.
public struct Laufwerk: Codable, Sendable, Equatable {
    public struct Vorschlag: Codable, Sendable, Equatable {
        public var pfad: String
        /// Videos und Abbilder darin (bis drei Ebenen tief).
        public var videos: Int
        public var istQuelle: Bool

        public init(pfad: String, videos: Int, istQuelle: Bool) {
            self.pfad = pfad
            self.videos = videos
            self.istQuelle = istQuelle
        }

        enum CodingKeys: String, CodingKey, CaseIterable { case pfad, videos, istQuelle = "ist_quelle" }
    }

    public var pfad: String
    public var dateisystem: String?
    public var groesse: Int64?
    public var frei: Int64?
    public var istQuelle: Bool
    public var vorschlaege: [Vorschlag]

    public init(pfad: String, dateisystem: String? = nil, groesse: Int64? = nil, frei: Int64? = nil, istQuelle: Bool,
                vorschlaege: [Vorschlag] = []) {
        self.pfad = pfad
        self.dateisystem = dateisystem
        self.groesse = groesse
        self.frei = frei
        self.istQuelle = istQuelle
        self.vorschlaege = vorschlaege
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case pfad, dateisystem, groesse, frei, istQuelle = "ist_quelle", vorschlaege
    }
}

/// `POST /quellen`: ein Ordner des Servers.
public struct QuelleAnlage: Codable, Sendable, Equatable {
    public var pfad: String

    public init(pfad: String) { self.pfad = pfad }

    enum CodingKeys: String, CodingKey, CaseIterable { case pfad }
}

/// `POST /pairing`.
public struct PairingAnfrage: Codable, Sendable, Equatable {
    public var geraetName: String
    public var geraetArt: GeraetArt
    /// z. B. tvos, ios, macos, android, androidtv, xbox, web, linux, skript
    public var plattform: String
    public var client: Programm?
    public var faehigkeiten: Faehigkeiten?

    public init(geraetName: String, geraetArt: GeraetArt, plattform: String, client: Programm? = nil,
                faehigkeiten: Faehigkeiten? = nil) {
        self.geraetName = geraetName
        self.geraetArt = geraetArt
        self.plattform = plattform
        self.client = client
        self.faehigkeiten = faehigkeiten
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case geraetName = "geraet_name", geraetArt = "geraet_art", plattform, client, faehigkeiten
    }
}

public struct PairingVorgang: Codable, Sendable, Equatable {
    public var id: String
    public var status: PairingStatus
    public var codeLaenge: Int?
    public var gueltigBis: Zeitpunkt
    public var fingerabdruck: String?
    public var schluesselFingerabdruck: String?
    public var geraetName: String?
    /// Vier Zeichen, die das Geraet zeigt und der Server neben der wartenden Kopplung (Server-Sitzung 86): so sieht,
    /// wer am Server freigibt, dass es das gemeinte Geraet ist.
    public var kennung: String?
    /// Am Server freigegeben (`POST /pairing/{id}/freigeben`): dann steht hier auch `code`, und das Geraet schickt ihn
    /// selbst an `/bestaetigen`, ohne dass jemand ihn eintippt. Fehlt sonst.
    public var freigegeben: Bool?
    public var code: String?

    public init(id: String, status: PairingStatus, codeLaenge: Int? = 6, gueltigBis: Zeitpunkt,
                fingerabdruck: String? = nil, schluesselFingerabdruck: String? = nil, geraetName: String? = nil,
                kennung: String? = nil, freigegeben: Bool? = nil, code: String? = nil) {
        self.id = id
        self.status = status
        self.codeLaenge = codeLaenge
        self.gueltigBis = gueltigBis
        self.fingerabdruck = fingerabdruck
        self.schluesselFingerabdruck = schluesselFingerabdruck
        self.geraetName = geraetName
        self.kennung = kennung
        self.freigegeben = freigegeben
        self.code = code
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case id, status, codeLaenge = "code_laenge", gueltigBis = "gueltig_bis", fingerabdruck
        case schluesselFingerabdruck = "schluessel_fingerabdruck", geraetName = "geraet_name", kennung, freigegeben, code
    }
}

/// Eintrag von `GET /pairing` (Recht `verwalten`): eine wartende Kopplung mit ihrem Code, damit die
/// Web-Oberflaeche ihn zeigen kann.
public struct PairingWartend: Codable, Sendable, Equatable {
    public var id: String
    public var status: PairingStatus
    public var codeLaenge: Int?
    public var gueltigBis: Zeitpunkt
    public var geraetName: String?
    public var geraetArt: GeraetArt?
    public var plattform: String?
    public var code: String
    public var fingerabdruck: String?
    public var schluesselFingerabdruck: String?
    /// Wie `PairingVorgang.kennung` (Server-Sitzung 86).
    public var kennung: String?
    /// Schon freigegeben, das Geraet holt sich den Code gleich selbst.
    public var freigegeben: Bool?

    public init(id: String, status: PairingStatus = .wartet, codeLaenge: Int? = 6, gueltigBis: Zeitpunkt, geraetName: String? = nil,
                geraetArt: GeraetArt? = nil, plattform: String? = nil, code: String, fingerabdruck: String? = nil,
                schluesselFingerabdruck: String? = nil, kennung: String? = nil, freigegeben: Bool? = nil) {
        self.kennung = kennung
        self.freigegeben = freigegeben
        self.id = id
        self.status = status
        self.codeLaenge = codeLaenge
        self.gueltigBis = gueltigBis
        self.geraetName = geraetName
        self.geraetArt = geraetArt
        self.plattform = plattform
        self.code = code
        self.fingerabdruck = fingerabdruck
        self.schluesselFingerabdruck = schluesselFingerabdruck
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case id, status, codeLaenge = "code_laenge", gueltigBis = "gueltig_bis", geraetName = "geraet_name"
        case geraetArt = "geraet_art", plattform, code, fingerabdruck, schluesselFingerabdruck = "schluessel_fingerabdruck"
        case kennung, freigegeben
    }
}

/// `POST /pairing/{id}/bestaetigen`: der sechsstellige Code vom Bildschirm des Servers.
public struct PairingBestaetigung: Codable, Sendable, Equatable {
    public var code: String

    public init(code: String) { self.code = code }

    enum CodingKeys: String, CodingKey, CaseIterable { case code }
}

public struct PairingErgebnis: Codable, Sendable, Equatable {
    public var geraetId: String
    /// Nur dieses eine Mal im Klartext.
    public var token: String
    public var tokenId: String
    public var rechte: [Recht]
    public var fingerabdruck: String?

    public var schluesselFingerabdruck: String?

    public init(geraetId: String, token: String, tokenId: String, rechte: [Recht], fingerabdruck: String? = nil,
                schluesselFingerabdruck: String? = nil) {
        self.geraetId = geraetId
        self.token = token
        self.tokenId = tokenId
        self.rechte = rechte
        self.fingerabdruck = fingerabdruck
        self.schluesselFingerabdruck = schluesselFingerabdruck
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case geraetId = "geraet_id", token, tokenId = "token_id", rechte, fingerabdruck
        case schluesselFingerabdruck = "schluessel_fingerabdruck"
    }
}

/// Token ohne Geheimnis.
public struct Token: Codable, Sendable, Equatable {
    public var id: String
    public var name: String
    public var geraetId: String?
    public var rechte: [Recht]
    public var angelegtAm: Zeitpunkt
    public var zuletztBenutzt: Zeitpunkt?
    public var gueltigBis: Zeitpunkt?

    public init(id: String, name: String, geraetId: String? = nil, rechte: [Recht], angelegtAm: Zeitpunkt,
                zuletztBenutzt: Zeitpunkt? = nil, gueltigBis: Zeitpunkt? = nil) {
        self.id = id
        self.name = name
        self.geraetId = geraetId
        self.rechte = rechte
        self.angelegtAm = angelegtAm
        self.zuletztBenutzt = zuletztBenutzt
        self.gueltigBis = gueltigBis
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case id, name, geraetId = "geraet_id", rechte, angelegtAm = "angelegt_am"
        case zuletztBenutzt = "zuletzt_benutzt", gueltigBis = "gueltig_bis"
    }
}

/// `POST /tokens`.
public struct TokenAnlage: Codable, Sendable, Equatable {
    public var name: String
    public var rechte: [Recht]
    public var gueltigBis: Zeitpunkt?

    public init(name: String, rechte: [Recht], gueltigBis: Zeitpunkt? = nil) {
        self.name = name
        self.rechte = rechte
        self.gueltigBis = gueltigBis
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case name, rechte, gueltigBis = "gueltig_bis" }
}

/// Antwort auf `POST /tokens`: das Token mit Geheimnis.
public struct TokenNeu: Codable, Sendable, Equatable {
    public var id: String
    public var name: String
    public var geraetId: String?
    public var rechte: [Recht]
    public var angelegtAm: Zeitpunkt
    public var zuletztBenutzt: Zeitpunkt?
    public var gueltigBis: Zeitpunkt?
    public var token: String

    public init(_ t: Token, token: String) {
        id = t.id
        name = t.name
        geraetId = t.geraetId
        rechte = t.rechte
        angelegtAm = t.angelegtAm
        zuletztBenutzt = t.zuletztBenutzt
        gueltigBis = t.gueltigBis
        self.token = token
    }

    /// Das Token ohne Geheimnis.
    public var ohneGeheimnis: Token {
        Token(id: id, name: name, geraetId: geraetId, rechte: rechte, angelegtAm: angelegtAm,
              zuletztBenutzt: zuletztBenutzt, gueltigBis: gueltigBis)
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case id, name, geraetId = "geraet_id", rechte, angelegtAm = "angelegt_am"
        case zuletztBenutzt = "zuletzt_benutzt", gueltigBis = "gueltig_bis", token
    }
}
