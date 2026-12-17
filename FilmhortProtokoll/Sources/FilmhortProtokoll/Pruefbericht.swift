// Pruefberichte des Pruefstands (`GET`/`PUT /titel/{id}/pruefberichte`, siehe docs/pruefstand.md).

/// Wie geprueft wurde.
public struct Pruefebene: OffeneAufzaehlung {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    /// Messung ueber die App-Steuerung.
    public static let innen: Self = "innen"
    /// Vergleich gegen ffmpeg.
    public static let referenzvergleich: Self = "referenzvergleich"
    /// Synthetische Referenz-Discs.
    public static let referenzDisc: Self = "referenz_disc"
    /// HDMI-Aufnahme.
    public static let aussen: Self = "aussen"

    public static let bekannt: [Self] = [.innen, .referenzvergleich, .referenzDisc, .aussen]
}

/// Gesamturteil eines Berichts.
public struct Pruefergebnis: OffeneAufzaehlung {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let bestanden: Self = "bestanden"
    public static let abweichungen: Self = "abweichungen"
    public static let nichtGeprueft: Self = "nicht_geprueft"

    public static let bekannt: [Self] = [.bestanden, .abweichungen, .nichtGeprueft]
}

/// Einstufung einer Abweichung.
public struct Abweichungsschwere: OffeneAufzaehlung {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let muss: Self = "muss"
    public static let soll: Self = "soll"

    public static let bekannt: [Self] = [.muss, .soll]
}

/// Ergebnis eines Pruefstandlaufs: eine Fassung, ein Geraetemodell, eine App-Version.
public struct Pruefbericht: Codable, Sendable, Equatable {
    public struct Geraet: Codable, Sendable, Equatable {
        public var geraetId: String?
        public var modell: String
        public var art: GeraetArt?
        public var ausgabe: String?

        public init(geraetId: String? = nil, modell: String, art: GeraetArt? = nil, ausgabe: String? = nil) {
            self.geraetId = geraetId
            self.modell = modell
            self.art = art
            self.ausgabe = ausgabe
        }

        enum CodingKeys: String, CodingKey, CaseIterable { case geraetId = "geraet_id", modell, art, ausgabe }
    }

    public struct Software: Codable, Sendable, Equatable {
        public var name: String
        public var version: String
        public var system: String?
        public var engine: String?

        public init(name: String, version: String, system: String? = nil, engine: String? = nil) {
            self.name = name
            self.version = version
            self.system = system
            self.engine = engine
        }

        enum CodingKeys: String, CodingKey, CaseIterable { case name, version, system, engine }
    }

    public struct Abweichung: Codable, Sendable, Equatable {
        /// Offene Liste, z. B. `dauer`, `kapitel`, `bildrate`, `untertitel_zeit`.
        public var merkmal: String
        public var soll: JSONWert
        public var ist: JSONWert
        public var schwere: Abweichungsschwere?
        public var playlist: String?
        /// Sekunden in Datei bzw. Playlist.
        public var zeit: Double?
        public var spur: Int?
        public var meldung: String?

        public init(merkmal: String, soll: JSONWert, ist: JSONWert, schwere: Abweichungsschwere? = nil,
                    playlist: String? = nil, zeit: Double? = nil, spur: Int? = nil, meldung: String? = nil) {
            self.merkmal = merkmal
            self.soll = soll
            self.ist = ist
            self.schwere = schwere
            self.playlist = playlist
            self.zeit = zeit
            self.spur = spur
            self.meldung = meldung
        }

        enum CodingKeys: String, CodingKey, CaseIterable {
            case merkmal, soll, ist, schwere, playlist, zeit, spur, meldung
        }
    }

    public struct NichtGeprueft: Codable, Sendable, Equatable {
        public var merkmal: String
        public var grund: String

        public init(merkmal: String, grund: String) {
            self.merkmal = merkmal
            self.grund = grund
        }

        enum CodingKeys: String, CodingKey, CaseIterable { case merkmal, grund }
    }

    /// Vom Server vergeben.
    public var id: String?
    /// Vom Server vergeben.
    public var titelId: String?
    public var dateiId: String
    public var playlists: [String]?
    public var geprueftAm: Zeitpunkt
    public var pruefplan: String?
    public var geraet: Geraet
    public var software: Software
    public var ebenen: [Pruefebene]
    public var ergebnis: Pruefergebnis
    /// Leer genau dann, wenn `ergebnis` `bestanden` ist.
    public var abweichungen: [Abweichung]
    public var nichtGeprueft: [NichtGeprueft]?
    /// Immer `nicht_geprueft`: Disc-Menues spielt der Server nicht ab.
    public var menues: Pruefergebnis

    public init(id: String? = nil, titelId: String? = nil, dateiId: String, playlists: [String]? = nil,
                geprueftAm: Zeitpunkt, pruefplan: String? = nil, geraet: Geraet, software: Software,
                ebenen: [Pruefebene], ergebnis: Pruefergebnis, abweichungen: [Abweichung] = [],
                nichtGeprueft: [NichtGeprueft]? = nil, menues: Pruefergebnis = .nichtGeprueft) {
        self.id = id
        self.titelId = titelId
        self.dateiId = dateiId
        self.playlists = playlists
        self.geprueftAm = geprueftAm
        self.pruefplan = pruefplan
        self.geraet = geraet
        self.software = software
        self.ebenen = ebenen
        self.ergebnis = ergebnis
        self.abweichungen = abweichungen
        self.nichtGeprueft = nichtGeprueft
        self.menues = menues
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case id, titelId = "titel_id", dateiId = "datei_id", playlists, geprueftAm = "geprueft_am", pruefplan
        case geraet, software, ebenen, ergebnis, abweichungen, nichtGeprueft = "nicht_geprueft", menues
    }

    /// Schluessel, unter dem der Server ersetzt: Fassung, Modell, Software und Version.
    public var schluessel: String {
        [dateiId, geraet.modell, software.name, software.version].joined(separator: "\u{1F}")
    }

    /// Fehler nach den Regeln von `PUT /titel/{id}/pruefberichte`, oder `nil`, wenn der Bericht stimmig ist.
    public var widerspruch: String? { widerspruchMeldung?.text }

    /// `widerspruch` als Meldung (protokoll/meldungen.md).
    public var widerspruchMeldung: Meldung? {
        if menues != .nichtGeprueft { return Meldung("pruefbericht_menues") }
        if ergebnis == .bestanden && !abweichungen.isEmpty {
            return Meldung("pruefbericht_bestanden_mit_abweichungen", ["anzahl": .ganz(abweichungen.count)])
        }
        if ergebnis == .abweichungen && abweichungen.isEmpty { return Meldung("pruefbericht_ohne_abweichung") }
        return nil
    }

    /// Kurzform fuer `Titel.letzte_pruefung`.
    public var kurz: PruefungKurz? {
        id.map { PruefungKurz(berichtId: $0, dateiId: dateiId, geprueftAm: geprueftAm, modell: geraet.modell, ergebnis: ergebnis) }
    }
}

/// Neuester Pruefbericht eines Titels (Feld `letzte_pruefung`).
public struct PruefungKurz: Codable, Sendable, Equatable {
    public var berichtId: String
    public var dateiId: String?
    public var geprueftAm: Zeitpunkt
    public var modell: String
    public var ergebnis: Pruefergebnis

    public init(berichtId: String, dateiId: String? = nil, geprueftAm: Zeitpunkt, modell: String, ergebnis: Pruefergebnis) {
        self.berichtId = berichtId
        self.dateiId = dateiId
        self.geprueftAm = geprueftAm
        self.modell = modell
        self.ergebnis = ergebnis
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case berichtId = "bericht_id", dateiId = "datei_id", geprueftAm = "geprueft_am", modell, ergebnis
    }
}
