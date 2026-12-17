// Selbstaktualisierung (Tag `server`, Server-Sitzung 32): `GET /aktualisierung`, `POST /aktualisierung/pruefen`,
// `POST /aktualisierung/einspielen`, Ereignis `aktualisierung.geaendert`; seit Server-Sitzung 42 mit Ruecksicht auf
// Zuschauer: Schritt `warten` (`wartet_bis`), `trotz_stream`, Ereignis `server.neustart_angekuendigt` (`neustart_um`).

/// Stand der Selbstaktualisierung.
public struct Aktualisierung: Codable, Sendable, Equatable {
    /// Laufende Fassung des Servers.
    public var version: String
    /// Adresse der Freigabeliste; nil: Kanal aus.
    public var kanal: String?
    public var zuletztGeprueft: Zeitpunkt?
    /// Neueste Fassung im Kanal, wenn neuer als `version` und mit Archiv fuer diesen Rechner.
    public var verfuegbar: Freigabe?
    public var zustand: AktualisierungZustand
    /// Bei `laeuft`: `laden`, `pruefen`, `warten` (ein Stream laeuft, hoechstens bis `wartetBis`), `ankuendigung`
    /// (Neustart angekuendigt, `neustartUm`), `einspielen`, `neustart`.
    public var schritt: String?
    public var prozent: Int?
    public var grund: AktualisierungGrund?
    public var detail: String?
    /// Code zu `detail` (protokoll/meldungen.md), etwa `kanal_zertifikat_unbekannt`; der Text nennt den naechsten Schritt.
    public var detailCode: String?
    public var detailWerte: [String: JSONWert]?
    public var weg: AktualisierungWeg
    public var neustartNoetig: Bool?
    public var hinweis: String?
    /// Schritt `warten`: so lange wartet der Server hoechstens auf das Ende der laufenden Streams.
    public var wartetBis: Zeitpunkt?
    /// Schritt `ankuendigung`: ab dann spielt der Server ein und startet neu (`server.neustart_angekuendigt`).
    public var neustartUm: Zeitpunkt?
    /// Wem der Server beim Abruf des Kanals traut (Server-Sitzung 53); fehlt bei Kanal aus.
    public var kanalVertrauen: KanalVertrauen?

    public init(version: String, kanal: String? = nil, zuletztGeprueft: Zeitpunkt? = nil, verfuegbar: Freigabe? = nil,
                zustand: AktualisierungZustand = .keine, schritt: String? = nil, prozent: Int? = nil,
                grund: AktualisierungGrund? = nil, detail: String? = nil, weg: AktualisierungWeg = .vonHand,
                neustartNoetig: Bool? = nil, hinweis: String? = nil, wartetBis: Zeitpunkt? = nil, neustartUm: Zeitpunkt? = nil) {
        self.version = version
        self.kanal = kanal
        self.zuletztGeprueft = zuletztGeprueft
        self.verfuegbar = verfuegbar
        self.zustand = zustand
        self.schritt = schritt
        self.prozent = prozent
        self.grund = grund
        self.detail = detail
        self.weg = weg
        self.neustartNoetig = neustartNoetig
        self.hinweis = hinweis
        self.wartetBis = wartetBis
        self.neustartUm = neustartUm
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case version, kanal, zuletztGeprueft = "zuletzt_geprueft", verfuegbar, zustand, schritt, prozent, grund, detail, weg
        case neustartNoetig = "neustart_noetig", hinweis, wartetBis = "wartet_bis", neustartUm = "neustart_um"
        case detailCode = "detail_code", detailWerte = "detail_werte", kanalVertrauen = "kanal_vertrauen"
    }
}

/// Eine Fassung aus der Freigabeliste.
public struct Freigabe: Codable, Sendable, Equatable {
    public var version: String
    public var datum: String?
    public var hinweis: String?

    public init(version: String, datum: String? = nil, hinweis: String? = nil) {
        self.version = version
        self.datum = datum
        self.hinweis = hinweis
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case version, datum, hinweis }
}

/// Vertrauen in das Zertifikat des Kanals (Server-Sitzung 53): gilt nur fuer Rechner und Port des Kanals, nie fuer
/// Clients des Servers. `system`: die Wurzeln des Systems (Vorgabe); `fingerabdruck`: genau dieser Schluessel (SPKI
/// SHA-256, Base64); `ca_datei`: eine CA-Datei nur fuer den Kanal (Konfiguration `aktualisierungKanalCA`).
public struct KanalVertrauen: Codable, Sendable, Equatable {
    public var art: KanalVertrauenArt
    public var fingerabdruck: String?
    public var caDatei: String?
    /// `konfiguration` (Datei, nur dort aenderbar) oder `web` (`PUT /aktualisierung/kanal/vertrauen`)
    public var quelle: KanalVertrauenQuelle
    public var gesetztAm: Zeitpunkt?

    public init(art: KanalVertrauenArt, fingerabdruck: String? = nil, caDatei: String? = nil, quelle: KanalVertrauenQuelle, gesetztAm: Zeitpunkt? = nil) {
        self.art = art
        self.fingerabdruck = fingerabdruck
        self.caDatei = caDatei
        self.quelle = quelle
        self.gesetztAm = gesetztAm
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case art, fingerabdruck, caDatei = "ca_datei", quelle, gesetztAm = "gesetzt_am"
    }
}

public struct KanalVertrauenArt: OffeneAufzaehlung {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let system: Self = "system"
    public static let fingerabdruck: Self = "fingerabdruck"
    public static let caDatei: Self = "ca_datei"
    public static let bekannt: [Self] = [.system, .fingerabdruck, .caDatei]
}

public struct KanalVertrauenQuelle: OffeneAufzaehlung {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let konfiguration: Self = "konfiguration"
    public static let web: Self = "web"
    /// Festgenagelt im Server fuer seinen Vorgabe-Kanal (Server-Sitzung 59).
    public static let vorgabe: Self = "vorgabe"
    public static let bekannt: [Self] = [.konfiguration, .web, .vorgabe]
}

/// `GET /aktualisierung/kanal/zertifikat`: was der Kanal gerade vorzeigt, zum Vergleichen und Bestaetigen.
public struct KanalZertifikat: Codable, Sendable, Equatable {
    public var rechner: String
    public var port: Int
    /// SPKI SHA-256, Base64: das, was `PUT /aktualisierung/kanal/vertrauen` bestaetigt.
    public var fingerabdruck: String
    /// SHA-256 des ganzen Zertifikats (DER), Hex mit Doppelpunkten, wie es Browser zeigen.
    public var zertifikatSha256: String
    public var betreff: String?
    public var aussteller: String?
    public var gueltigBis: Zeitpunkt?
    public var selbstSigniert: Bool
    /// Besteht gegen die Wurzeln des Systems (dann braucht es kein eigenes Vertrauen).
    public var systemVertraut: Bool
    /// Besteht mit dem eingestellten Vertrauen (`kanal_vertrauen`).
    public var vertraut: Bool

    public init(rechner: String, port: Int, fingerabdruck: String, zertifikatSha256: String, betreff: String? = nil, aussteller: String? = nil,
                gueltigBis: Zeitpunkt? = nil, selbstSigniert: Bool, systemVertraut: Bool, vertraut: Bool) {
        self.rechner = rechner
        self.port = port
        self.fingerabdruck = fingerabdruck
        self.zertifikatSha256 = zertifikatSha256
        self.betreff = betreff
        self.aussteller = aussteller
        self.gueltigBis = gueltigBis
        self.selbstSigniert = selbstSigniert
        self.systemVertraut = systemVertraut
        self.vertraut = vertraut
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case rechner, port, fingerabdruck, zertifikatSha256 = "zertifikat_sha256", betreff, aussteller, gueltigBis = "gueltig_bis"
        case selbstSigniert = "selbst_signiert", systemVertraut = "system_vertraut", vertraut
    }
}

/// `PUT /aktualisierung/kanal/vertrauen`: der Fingerabdruck, den der Mensch gesehen und verglichen hat.
public struct KanalVertrauenSetzen: Codable, Sendable, Equatable {
    public var fingerabdruck: String
    public init(fingerabdruck: String) { self.fingerabdruck = fingerabdruck }
    enum CodingKeys: String, CodingKey, CaseIterable { case fingerabdruck }
}

/// `POST /aktualisierung/einspielen`.
public struct AktualisierungEinspielen: Codable, Sendable, Equatable {
    public var version: String?
    /// Nicht auf das Ende laufender Streams warten: mit Ankuendigung (`server.neustart_angekuendigt`) einspielen.
    public var trotzStream: Bool?
    public init(version: String? = nil, trotzStream: Bool? = nil) { self.version = version; self.trotzStream = trotzStream }
    enum CodingKeys: String, CodingKey, CaseIterable { case version, trotzStream = "trotz_stream" }
}

/// `daten` des Ereignisses `server.neustart_angekuendigt` (an alle Stroeme, unabhaengig vom Recht): der Server
/// startet in `sekunden` neu (fruehestens; das Einspielen selbst dauert noch einige Sekunden). Clients zeigen
/// "Server startet in n s neu" und verbinden sich danach wieder.
public struct NeustartAnkuendigung: Codable, Sendable, Equatable {
    /// Sekunden ab `Ereignis.zeit` bis zum Neustart.
    public var sekunden: Int
    /// Derselbe Zeitpunkt absolut (fuer Clients, die das Ereignis verspaetet lesen).
    public var um: Zeitpunkt
    /// Anlass; bisher nur `aktualisierung`.
    public var grund: String
    /// Bei `aktualisierung`: die Fassung, die danach laeuft.
    public var version: String?

    public init(sekunden: Int, um: Zeitpunkt, grund: String = "aktualisierung", version: String? = nil) {
        self.sekunden = sekunden
        self.um = um
        self.grund = grund
        self.version = version
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case sekunden, um, grund, version }
}

public struct AktualisierungZustand: OffeneAufzaehlung {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let keine: Self = "keine"
    public static let verfuegbar: Self = "verfuegbar"
    public static let laeuft: Self = "laeuft"
    public static let fertig: Self = "fertig"
    public static let fehlgeschlagen: Self = "fehlgeschlagen"

    public static let bekannt: [Self] = [.keine, .verfuegbar, .laeuft, .fertig, .fehlgeschlagen]
}

public struct AktualisierungWeg: OffeneAufzaehlung {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    /// Systemdienst mit Helfer (`filmhort-aktualisieren.path`): Tausch, Neustart, Rueckfall.
    public static let automatisch: Self = "automatisch"
    /// Ohne Systemdienst, Binary beschreibbar: Tausch mit Rueckfall, Neustart von Hand.
    public static let selbst: Self = "selbst"
    /// Nur laden und pruefen; `hinweis` nennt den Befehl.
    public static let vonHand: Self = "von_hand"

    public static let bekannt: [Self] = [.automatisch, .selbst, .vonHand]
}

public struct AktualisierungGrund: OffeneAufzaehlung {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let kanalNichtErreichbar: Self = "kanal_nicht_erreichbar"
    public static let freigabeUngueltig: Self = "freigabe_ungueltig"
    public static let ladenAbgebrochen: Self = "laden_abgebrochen"
    public static let pruefsummeFalsch: Self = "pruefsumme_falsch"
    public static let signaturFalsch: Self = "signatur_falsch"
    public static let einspielenNichtMoeglich: Self = "einspielen_nicht_moeglich"
    public static let einspielenFehlgeschlagen: Self = "einspielen_fehlgeschlagen"
    public static let neueFassungStartetNicht: Self = "neue_fassung_startet_nicht"
    public static let platzKnapp: Self = "platz_knapp"
    /// Nicht eingespielt: nach der Wartezeit lief noch ein Stream (Server-Sitzung 42); mit `trotz_stream` erneut.
    public static let streamLaeuft: Self = "stream_laeuft"

    public static let bekannt: [Self] = [.kanalNichtErreichbar, .freigabeUngueltig, .ladenAbgebrochen, .pruefsummeFalsch, .signaturFalsch,
                                         .einspielenNichtMoeglich, .einspielenFehlgeschlagen, .neueFassungStartetNicht, .platzKnapp, .streamLaeuft]
}
