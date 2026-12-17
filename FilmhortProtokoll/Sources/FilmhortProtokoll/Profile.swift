/// Profile je Server (Server-Sitzung 14): ein Server dient einer Familie, ein Geraet (Apple TV)
/// mehreren Personen. Fortschritt, Weiterschauen, Merkliste und Versatz gehoeren dem Profil; ein Geraet
/// oder ein Token ohne Geraet waehlt sein aktives Profil (`PATCH /geraete/{id}`, `PATCH /ich`), ohne
/// Wahl gilt das Standardprofil. Eine Altersfreigabe (`fsk`) blendet Titel ueber der Stufe aus und
/// sperrt ihre Streams (`403 altersfreigabe`).
public struct Profil: Codable, Sendable, Equatable {
    public var id: String
    public var name: String
    /// `#RRGGBB`
    public var farbe: String?
    /// Name eines Symbols, das der Client zeigt (frei, z. B. `stern`, `katze`).
    public var symbol: String?
    /// Hoechste Altersfreigabe (0, 6, 12, 16, 18); fehlt: keine Grenze.
    public var fsk: Int?
    /// Mit `fsk`: Titel ohne bekannte Freigabe trotzdem zeigen (Standard false: ausgeblendet).
    public var ohneFskZeigen: Bool?
    /// Wechsel in dieses Profil braucht die PIN (der Server speichert nur einen Hash).
    public var pinGesetzt: Bool
    /// Genau ein Profil ist das Standardprofil; es laesst sich nicht loeschen.
    public var standard: Bool
    public var angelegtAm: Zeitpunkt
    public var geaendertAm: Zeitpunkt?

    public init(id: String, name: String, farbe: String? = nil, symbol: String? = nil, fsk: Int? = nil, ohneFskZeigen: Bool? = nil,
                pinGesetzt: Bool = false, standard: Bool = false, angelegtAm: Zeitpunkt, geaendertAm: Zeitpunkt? = nil) {
        self.id = id
        self.name = name
        self.farbe = farbe
        self.symbol = symbol
        self.fsk = fsk
        self.ohneFskZeigen = ohneFskZeigen
        self.pinGesetzt = pinGesetzt
        self.standard = standard
        self.angelegtAm = angelegtAm
        self.geaendertAm = geaendertAm
    }

    /// Sieht dieses Profil einen Titel mit dieser FSK (nil: unbekannt)?
    public func sieht(fsk titelFsk: Int?) -> Bool {
        guard let grenze = fsk else { return true }
        guard let f = titelFsk else { return ohneFskZeigen == true }
        return f <= grenze
    }

    /// Stufen fuer `fsk`.
    public static let fskStufen = [0, 6, 12, 16, 18]
    /// Laenge der PIN (Ziffern).
    public static let pinLaengen = 4...8

    enum CodingKeys: String, CodingKey, CaseIterable {
        case id, name, farbe, symbol, fsk, ohneFskZeigen = "ohne_fsk_zeigen", pinGesetzt = "pin_gesetzt", standard
        case angelegtAm = "angelegt_am", geaendertAm = "geaendert_am"
    }
}

/// Feld einer Aenderung (PATCH): fehlt (bleibt), `null` (loeschen) oder ein Wert.
public enum Feldaenderung<T: Codable & Sendable & Equatable>: Sendable, Equatable {
    case bleibt
    case loeschen
    case setzen(T)

    public var wert: T? { if case let .setzen(w) = self { return w }; return nil }
}

extension KeyedDecodingContainer {
    public func feld<T>(_ typ: T.Type, _ k: Key) throws -> Feldaenderung<T> {
        guard contains(k) else { return .bleibt }
        if try decodeNil(forKey: k) { return .loeschen }
        return .setzen(try decode(T.self, forKey: k))
    }
}

extension KeyedEncodingContainer {
    public mutating func feld<T>(_ f: Feldaenderung<T>, _ k: Key) throws {
        switch f {
        case .bleibt: break
        case .loeschen: try encodeNil(forKey: k)
        case let .setzen(w): try encode(w, forKey: k)
        }
    }
}

/// `POST /profile` (Recht `pflegen`).
public struct ProfilAnlage: Codable, Sendable, Equatable {
    public var name: String
    public var farbe: String?
    public var symbol: String?
    public var fsk: Int?
    public var ohneFskZeigen: Bool?
    /// 4 bis 8 Ziffern; der Server speichert nur einen Hash.
    public var pin: String?
    /// true: wird das neue Standardprofil.
    public var standard: Bool?

    public init(name: String, farbe: String? = nil, symbol: String? = nil, fsk: Int? = nil, ohneFskZeigen: Bool? = nil,
                pin: String? = nil, standard: Bool? = nil) {
        self.name = name
        self.farbe = farbe
        self.symbol = symbol
        self.fsk = fsk
        self.ohneFskZeigen = ohneFskZeigen
        self.pin = pin
        self.standard = standard
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case name, farbe, symbol, fsk, ohneFskZeigen = "ohne_fsk_zeigen", pin, standard
    }
}

/// `PATCH /profile/{id}` (Recht `pflegen`): fehlende Felder bleiben, `null` loescht (`farbe`,
/// `symbol`, `fsk`, `pin`). `standard: true` macht das Profil zum Standardprofil.
public struct ProfilAenderung: Codable, Sendable, Equatable {
    public var name: String?
    public var farbe: Feldaenderung<String>
    public var symbol: Feldaenderung<String>
    public var fsk: Feldaenderung<Int>
    public var ohneFskZeigen: Bool?
    public var pin: Feldaenderung<String>
    public var standard: Bool?

    public init(name: String? = nil, farbe: Feldaenderung<String> = .bleibt, symbol: Feldaenderung<String> = .bleibt,
                fsk: Feldaenderung<Int> = .bleibt, ohneFskZeigen: Bool? = nil, pin: Feldaenderung<String> = .bleibt, standard: Bool? = nil) {
        self.name = name
        self.farbe = farbe
        self.symbol = symbol
        self.fsk = fsk
        self.ohneFskZeigen = ohneFskZeigen
        self.pin = pin
        self.standard = standard
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        farbe = try c.feld(String.self, .farbe)
        symbol = try c.feld(String.self, .symbol)
        fsk = try c.feld(Int.self, .fsk)
        ohneFskZeigen = try c.decodeIfPresent(Bool.self, forKey: .ohneFskZeigen)
        pin = try c.feld(String.self, .pin)
        standard = try c.decodeIfPresent(Bool.self, forKey: .standard)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(name, forKey: .name)
        try c.feld(farbe, .farbe)
        try c.feld(symbol, .symbol)
        try c.feld(fsk, .fsk)
        try c.encodeIfPresent(ohneFskZeigen, forKey: .ohneFskZeigen)
        try c.feld(pin, .pin)
        try c.encodeIfPresent(standard, forKey: .standard)
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case name, farbe, symbol, fsk, ohneFskZeigen = "ohne_fsk_zeigen", pin, standard
    }
}

/// `PATCH /ich` (Recht `steuern`): aktives Profil des Tokens waehlen; bei einem Geraete-Token gilt die
/// Wahl fuer das Geraet. `profil_id: null` setzt auf das Standardprofil zurueck. Hat das Profil eine
/// PIN, muss `pin` passen (sonst `403 pin_falsch`, nach 5 Fehlversuchen 15 Minuten `429`).
public struct ProfilWahl: Codable, Sendable, Equatable {
    public var profilId: String?
    public var pin: String?

    public init(profilId: String?, pin: String? = nil) {
        self.profilId = profilId
        self.pin = pin
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case profilId = "profil_id", pin }
}

/// `daten` des Ereignisses `profil.geaendert`.
public struct ProfilGeaendert: Codable, Sendable, Equatable {
    /// `ProfilGeaendert.art` (offen wie die anderen Aufzaehlungen).
    public struct Art: OffeneAufzaehlung {
        public let rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }

        public static let angelegt: Self = "angelegt"
        public static let geaendert: Self = "geaendert"
        public static let entfernt: Self = "entfernt"

        public static let bekannt: [Self] = [.angelegt, .geaendert, .entfernt]
    }
    public var profilId: String
    public var art: Art
    /// Stand nach der Aenderung; fehlt bei `entfernt`.
    public var profil: Profil?

    public init(profilId: String, art: Art, profil: Profil? = nil) {
        self.profilId = profilId
        self.art = art
        self.profil = profil
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case profilId = "profil_id", art, profil }
}
