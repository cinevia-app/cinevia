// Einstellungen des Servers zur Laufzeit und Uebersicht der Warteschlange (Server-Sitzung 19).

/// `sicherung_wiederhergestellt` in `GET /einstellungen`: der Stand, den `filmhort-server wiederherstellen` zuletzt
/// zurueckgespielt hat.
public struct SicherungWiederhergestellt: Codable, Sendable, Equatable {
    /// Zeit des Standes (ISO 8601, UTC), wie `zeit` in seiner `stand.json`.
    public var stand: String
    /// Wann zurueckgespielt (ISO 8601, UTC).
    public var am: String
    /// Fassung des Servers, der den Stand angelegt hat.
    public var version: String

    public enum CodingKeys: String, CodingKey, CaseIterable { case stand, am, version }

    public init(stand: String, am: String, version: String) {
        self.stand = stand
        self.am = am
        self.version = version
    }
}

/// `sicherung_geprueft` in `GET /server`, `GET /gesundheit` und `GET /einstellungen` (Server-Sitzung 44): der Server hat
/// den neuesten Stand der taeglichen Sicherung (oder von `filmhort-server sichern`) probeweise in ein Wegwerf-Verzeichnis
/// zurueckgespielt und geprueft (Pruefsummen, Datenbanken lesbar, Tokens, Kopplungen, Titel, Wiedergabestaende, Listen,
/// Einstellungen und Quellen vollstaendig). Nennt keine Pfade und keine Zahlen (auch ohne Token lesbar).
public struct SicherungGeprueft: Codable, Sendable, Equatable {
    /// Zeit des geprueften Standes (ISO 8601, UTC), wie `zeit` in seiner `stand.json`.
    public var stand: String
    /// Wann geprueft (ISO 8601, UTC).
    public var am: String
    /// `ok` oder `fehler` (offen fuer spaetere Werte).
    public var ergebnis: String
    /// Was geprueft wurde bzw. was nicht stimmt, ein Satz auf Deutsch.
    public var befund: String?
    /// Bei `fehler`: `pruefsumme`, `nicht_lesbar`, `unvollstaendig`, `schema_neuer`, `keine_sicherung` oder `fehler`.
    public var befundCode: String?

    public static let ok = "ok"
    public static let fehler = "fehler"

    public enum CodingKeys: String, CodingKey, CaseIterable { case stand, am, ergebnis, befund, befundCode = "befund_code" }

    public init(stand: String, am: String, ergebnis: String, befund: String? = nil, befundCode: String? = nil) {
        self.stand = stand
        self.am = am
        self.ergebnis = ergebnis
        self.befund = befund
        self.befundCode = befundCode
    }
}

/// `einlesen` in `GET /einstellungen` (Server-Sitzung 45): wo das Einlesen steht, damit Clients Einlesen, Technik, Sicherung
/// und Pruefung der Sicherung in einer Zeile zeigen koennen. Jedes Einlesen zaehlt (Start, Beobachter, Zeitplan, Scan), nicht
/// nur ein Scan-Auftrag. Zahlen nur hier (Recht `verwalten`), nicht in `GET /server`.
public struct EinlesenStand: Codable, Sendable, Equatable {
    /// Seit wann der laufende Lauf liest (ISO 8601, UTC); fehlt, wenn gerade keiner laeuft.
    public var laeuftSeit: String?
    /// Beim laufenden Lauf: `dateien` (Ordner durchgehen), `technik` (Technik neuer und geaenderter Dateien lesen) oder
    /// `abschluss` (Kopfsummen, gleiche Filme, Sidecars). Offene Liste.
    public var schritt: String?
    /// Schritt `technik`: so viele Dateien dieses Laufs sind gelesen, von `technik_gesamt`.
    public var technikFertig: Int?
    public var technikGesamt: Int?
    /// Beim laufenden Lauf: warum die Lesebremse gerade greift, `stream` (8 MiB/s), `last` (andere Programme, 16 MiB/s)
    /// oder `stream_und_last` (2 MiB/s); fehlt = ungebremst.
    public var bremse: String?
    /// Ende des letzten fertigen Laufs seit dem Start (ISO 8601, UTC); fehlt, wenn noch keiner fertig ist.
    public var zuletzt: String?
    /// Dauer des letzten Laufs in Sekunden und Dateien, deren Technik er gelesen hat.
    public var zuletztSekunden: Double?
    public var zuletztTechnik: Int?

    public enum CodingKeys: String, CodingKey, CaseIterable {
        case laeuftSeit = "laeuft_seit", schritt, technikFertig = "technik_fertig", technikGesamt = "technik_gesamt", bremse
        case zuletzt, zuletztSekunden = "zuletzt_sekunden", zuletztTechnik = "zuletzt_technik"
    }

    public init(laeuftSeit: String? = nil, schritt: String? = nil, technikFertig: Int? = nil, technikGesamt: Int? = nil, bremse: String? = nil,
                zuletzt: String? = nil, zuletztSekunden: Double? = nil, zuletztTechnik: Int? = nil) {
        self.laeuftSeit = laeuftSeit
        self.schritt = schritt
        self.technikFertig = technikFertig
        self.technikGesamt = technikGesamt
        self.bremse = bremse
        self.zuletzt = zuletzt
        self.zuletztSekunden = zuletztSekunden
        self.zuletztTechnik = zuletztTechnik
    }
}

/// `GET /einstellungen` (Recht `verwalten`): Einstellungen, die sich ohne Neustart aendern lassen.
/// Heute die des Umwandlers: wann (`umwandlung_nachtfenster`), in welcher Reihenfolge, wie viele
/// gleichzeitig und wie viele je Tag `video_umwandeln` vergeben werden. Die Namen entsprechen denen
/// in `konfiguration.json` (dort camelCase).
public struct Einstellungen: Codable, Sendable, Equatable {
    /// "23:00-06:30" (Ortszeit des Servers, auch ueber Mitternacht); fehlt = jederzeit.
    public var umwandlungNachtfenster: String?
    /// `weiterschauen` (angefangene zuerst, dann Filme nach Jahr, dann Serien) oder `angelegt`.
    public var umwandlungReihenfolge: String
    /// Hoechstens so viele `video_umwandeln` laufen gleichzeitig (ueber alle Umwandler); fehlt = ohne Grenze.
    public var umwandlungGleichzeitig: Int?
    /// Hoechstens so viele `video_umwandeln` beginnen je Tag; mit Nachtfenster zaehlt der Tag ab dessen
    /// Beginn (je Nacht), sonst ab Mitternacht. Fehlt = ohne Grenze.
    public var umwandlungenJeTag: Int?
    /// "03:30" (Ortszeit des Servers): taeglich um diese Zeit das Datenverzeichnis sichern (wie
    /// `filmhort-server sichern`), es bleiben `sicherung_behalten` Staende. Fehlt = aus (Standard).
    public var sicherungTaeglich: String?
    /// Ordner der Sicherungen (Server-Sitzung 59): aus konfiguration.json (`sicherungOrdner`, Standard `<daten>/sicherungen`)
    /// oder ueber die API, dort nur auf einem Laufwerk unter /srv, /mnt, /media, /run/media (macOS /Volumes) oder im
    /// Datenverzeichnis. Fehlt bei Servern ohne.
    public var sicherungOrdner: String?
    /// So viele Staende bleiben (Server-Sitzung 59; Standard 7). Fehlt bei Servern ohne.
    public var sicherungBehalten: Int?
    /// Nur lesend: Zeit (ISO 8601) und Ordnername der letzten taeglichen Sicherung seit dem Start.
    public var sicherungLetzte: String?
    /// Nur lesend: wann die naechste taegliche Sicherung beginnt (ISO 8601, UTC; die jetzige Zeit, wenn sie
    /// gerade faellig ist). Fehlt, wenn `sicherung_taeglich` aus ist (Server-Sitzung 25).
    public var naechsteSicherung: String?
    /// Nur lesend: aus welchem Stand das Datenverzeichnis zuletzt wiederhergestellt wurde (`filmhort-server
    /// wiederherstellen`, Server-Sitzung 38); fehlt, wenn nie. Clients zeigen damit nach einem Neuaufsetzen,
    /// welcher Stand gilt.
    public var sicherungWiederhergestellt: SicherungWiederhergestellt?
    /// Nur lesend: Trockenlauf der Wiederherstellung des neuesten Standes (Server-Sitzung 44); fehlt, solange keiner lief.
    public var sicherungGeprueft: SicherungGeprueft?
    /// Nur lesend: Stand des Einlesens (Server-Sitzung 45); fehlt bei Servern ohne.
    public var einlesen: EinlesenStand?
    /// Woher jeder Wert kommt: `standard`, `konfiguration` (konfiguration.json) oder `api` (zuletzt mit
    /// `PATCH /einstellungen` gesetzt; liegt in `einstellungen.json` im Datenverzeichnis und geht vor).
    public var herkunft: [String: String]
    /// Nur mit Nachtfenster: ist es jetzt offen.
    public var nachtfensterOffen: Bool?
    /// Untertitel nachts von selbst erkennen (Server-Sitzung 59): im Nachtfenster (ohne eines 01:00 bis 06:00) legt der
    /// Server `untertitel_erkennen` fuer Bildspuren selbst an. Fehlt bei Servern ohne; Standard `true`.
    public var untertitelAutomatisch: Bool?
    /// Hoechstens so viele davon je Nacht; fehlt = ohne Grenze (Standard 30, bis Server-Sitzung 64 10).
    public var untertitelJeTag: Int?
    /// Nur lesend (Server-Sitzung 65): ist ein TMDB-Schluessel gesetzt (konfiguration.json `tmdbSchluessel` oder
    /// `PATCH` mit `tmdb_schluessel`). Den Schluessel selbst gibt der Server nie heraus. Fehlt bei Servern ohne.
    public var tmdbSchluesselGesetzt: Bool?
    /// Standbilder erst nach Freigabe zeigen (Server-Sitzung 73, Auftrag 68; Owner 11.12.2026). Fehlt bei Servern ohne;
    /// Standard `true`. Aus: der Server zeigt Standbilder aus eigenen Dateien sofort.
    public var standbildFreigabe: Bool?
    /// Begleitton fuer alle betroffenen Fassungen automatisch rechnen lassen (Auftrag Server 70, Owner-Entscheid 3 vom
    /// 13.12.2026): der Server legt je Fassung, die in einer Sprache nur DTS/DTS-HD/TrueHD ohne gleichwertige Dolby- oder
    /// PCM-Spur hat, genau einen `ton_umwandeln` mit `parameter.begleitton` an. Fehlt bei Servern ohne; Standard `false`
    /// (der Owner-Vertreter schaltet ihn nach der Abnahme frei).
    public var begleittonAutomatisch: Bool?

    public init(umwandlungNachtfenster: String? = nil, umwandlungReihenfolge: String = "weiterschauen", umwandlungGleichzeitig: Int? = nil,
                umwandlungenJeTag: Int? = nil, sicherungTaeglich: String? = nil, sicherungLetzte: String? = nil,
                naechsteSicherung: String? = nil, sicherungWiederhergestellt: SicherungWiederhergestellt? = nil,
                herkunft: [String: String] = [:], nachtfensterOffen: Bool? = nil, sicherungGeprueft: SicherungGeprueft? = nil,
                einlesen: EinlesenStand? = nil, untertitelAutomatisch: Bool? = nil, untertitelJeTag: Int? = nil,
                sicherungOrdner: String? = nil, sicherungBehalten: Int? = nil, tmdbSchluesselGesetzt: Bool? = nil,
                standbildFreigabe: Bool? = nil, begleittonAutomatisch: Bool? = nil) {
        self.begleittonAutomatisch = begleittonAutomatisch
        self.standbildFreigabe = standbildFreigabe
        self.tmdbSchluesselGesetzt = tmdbSchluesselGesetzt
        self.sicherungOrdner = sicherungOrdner
        self.sicherungBehalten = sicherungBehalten
        self.untertitelAutomatisch = untertitelAutomatisch
        self.untertitelJeTag = untertitelJeTag
        self.umwandlungNachtfenster = umwandlungNachtfenster
        self.umwandlungReihenfolge = umwandlungReihenfolge
        self.umwandlungGleichzeitig = umwandlungGleichzeitig
        self.umwandlungenJeTag = umwandlungenJeTag
        self.sicherungTaeglich = sicherungTaeglich
        self.sicherungLetzte = sicherungLetzte
        self.naechsteSicherung = naechsteSicherung
        self.sicherungWiederhergestellt = sicherungWiederhergestellt
        self.sicherungGeprueft = sicherungGeprueft
        self.einlesen = einlesen
        self.herkunft = herkunft
        self.nachtfensterOffen = nachtfensterOffen
    }

    /// `umwandlung_je_tag` hiess bis 1.0.0-entwurf.1 `umwandlungen_je_tag` (Swift-Name unveraendert); der
    /// alte Name steht bis 1.0.0 zusaetzlich in der Antwort (`Veraltet`), auch in `herkunft`.
    public enum CodingKeys: String, CodingKey, CaseIterable {
        case umwandlungNachtfenster = "umwandlung_nachtfenster", umwandlungReihenfolge = "umwandlung_reihenfolge"
        case umwandlungGleichzeitig = "umwandlung_gleichzeitig", umwandlungenJeTag = "umwandlung_je_tag"
        case sicherungTaeglich = "sicherung_taeglich", sicherungLetzte = "sicherung_letzte"
        case naechsteSicherung = "naechste_sicherung", sicherungWiederhergestellt = "sicherung_wiederhergestellt"
        case sicherungGeprueft = "sicherung_geprueft", einlesen
        case herkunft, nachtfensterOffen = "nachtfenster_offen"
        case untertitelAutomatisch = "untertitel_automatisch", untertitelJeTag = "untertitel_je_tag"
        case sicherungOrdner = "sicherung_ordner", sicherungBehalten = "sicherung_behalten"
        case tmdbSchluesselGesetzt = "tmdb_schluessel_gesetzt"
        case standbildFreigabe = "standbild_freigabe"
        case begleittonAutomatisch = "begleitton_automatisch"
        case umwandlungenJeTagVeraltet = "umwandlungen_je_tag"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        umwandlungNachtfenster = try c.decodeIfPresent(String.self, forKey: .umwandlungNachtfenster)
        umwandlungReihenfolge = try c.decode(String.self, forKey: .umwandlungReihenfolge)
        umwandlungGleichzeitig = try c.decodeIfPresent(Int.self, forKey: .umwandlungGleichzeitig)
        umwandlungenJeTag = try c.decodeIfPresent(Int.self, forKey: .umwandlungenJeTag)
            ?? c.decodeIfPresent(Int.self, forKey: .umwandlungenJeTagVeraltet)
        sicherungTaeglich = try c.decodeIfPresent(String.self, forKey: .sicherungTaeglich)
        sicherungLetzte = try c.decodeIfPresent(String.self, forKey: .sicherungLetzte)
        naechsteSicherung = try c.decodeIfPresent(String.self, forKey: .naechsteSicherung)
        sicherungWiederhergestellt = try c.decodeIfPresent(SicherungWiederhergestellt.self, forKey: .sicherungWiederhergestellt)
        sicherungGeprueft = try c.decodeIfPresent(SicherungGeprueft.self, forKey: .sicherungGeprueft)
        einlesen = try c.decodeIfPresent(EinlesenStand.self, forKey: .einlesen)
        herkunft = try c.decode([String: String].self, forKey: .herkunft).filter { Veraltet.felder[$0.key] == nil }
        nachtfensterOffen = try c.decodeIfPresent(Bool.self, forKey: .nachtfensterOffen)
        untertitelAutomatisch = try c.decodeIfPresent(Bool.self, forKey: .untertitelAutomatisch)
        untertitelJeTag = try c.decodeIfPresent(Int.self, forKey: .untertitelJeTag)
        sicherungOrdner = try c.decodeIfPresent(String.self, forKey: .sicherungOrdner)
        sicherungBehalten = try c.decodeIfPresent(Int.self, forKey: .sicherungBehalten)
        tmdbSchluesselGesetzt = try c.decodeIfPresent(Bool.self, forKey: .tmdbSchluesselGesetzt)
        standbildFreigabe = try c.decodeIfPresent(Bool.self, forKey: .standbildFreigabe)
        begleittonAutomatisch = try c.decodeIfPresent(Bool.self, forKey: .begleittonAutomatisch)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(umwandlungNachtfenster, forKey: .umwandlungNachtfenster)
        try c.encode(umwandlungReihenfolge, forKey: .umwandlungReihenfolge)
        try c.encodeIfPresent(umwandlungGleichzeitig, forKey: .umwandlungGleichzeitig)
        try c.encodeIfPresent(umwandlungenJeTag, forKey: .umwandlungenJeTag)
        try c.encodeIfPresent(umwandlungenJeTag, forKey: .umwandlungenJeTagVeraltet)
        try c.encodeIfPresent(sicherungTaeglich, forKey: .sicherungTaeglich)
        try c.encodeIfPresent(sicherungLetzte, forKey: .sicherungLetzte)
        try c.encodeIfPresent(naechsteSicherung, forKey: .naechsteSicherung)
        try c.encodeIfPresent(sicherungWiederhergestellt, forKey: .sicherungWiederhergestellt)
        try c.encodeIfPresent(sicherungGeprueft, forKey: .sicherungGeprueft)
        try c.encodeIfPresent(einlesen, forKey: .einlesen)
        var h = herkunft
        for (alt, neu) in Veraltet.felder { if let w = h[neu], h[alt] == nil { h[alt] = w } }
        try c.encode(h, forKey: .herkunft)
        try c.encodeIfPresent(nachtfensterOffen, forKey: .nachtfensterOffen)
        try c.encodeIfPresent(untertitelAutomatisch, forKey: .untertitelAutomatisch)
        try c.encodeIfPresent(untertitelJeTag, forKey: .untertitelJeTag)
        try c.encodeIfPresent(sicherungOrdner, forKey: .sicherungOrdner)
        try c.encodeIfPresent(sicherungBehalten, forKey: .sicherungBehalten)
        try c.encodeIfPresent(tmdbSchluesselGesetzt, forKey: .tmdbSchluesselGesetzt)
        try c.encodeIfPresent(standbildFreigabe, forKey: .standbildFreigabe)
        try c.encodeIfPresent(begleittonAutomatisch, forKey: .begleittonAutomatisch)
    }

    /// Felder, die `PATCH` aendern kann (ohne `herkunft`, `nachtfenster_offen`, `sicherung_letzte`, `naechste_sicherung`,
    /// `sicherung_wiederhergestellt`, `sicherung_geprueft` und `einlesen`). `tmdb_schluessel` nur in `PATCH` und `herkunft`
    /// (die Antwort nennt nur `tmdb_schluessel_gesetzt`).
    public static let aenderbar: [String] = [CodingKeys.umwandlungNachtfenster, .umwandlungReihenfolge, .umwandlungGleichzeitig, .umwandlungenJeTag,
                                             .sicherungTaeglich, .untertitelAutomatisch, .untertitelJeTag,
                                             .sicherungOrdner, .sicherungBehalten, .standbildFreigabe, .begleittonAutomatisch].map(\.rawValue) + [EinstellungenAenderung.CodingKeys.tmdbSchluessel.rawValue]
    /// "HH:MM" mit Stunden 0 bis 23 als Minute des Tages.
    public static func uhrzeitMinute(_ text: String) -> Int? {
        let t = text.split(separator: ":", omittingEmptySubsequences: false)
        guard t.count == 2, t[0].count == 2, t[1].count == 2, let h = Int(t[0]), let m = Int(t[1]), (0...23).contains(h), (0...59).contains(m) else { return nil }
        return h * 60 + m
    }
    /// "HH:MM-HH:MM" mit Stunden 0 bis 24, Anfang ungleich Ende (Ende vor Anfang: ueber Mitternacht).
    public static func nachtfensterMinuten(_ text: String) -> (von: Int, bis: Int)? {
        let t = text.split(separator: "-").map { $0.split(separator: ":") }
        guard t.count == 2, t.allSatisfy({ $0.count == 2 }) else { return nil }
        let m = t.map { x -> Int? in
            guard let h = Int(x[0]), let mi = Int(x[1]), (0...24).contains(h), (0...59).contains(mi), h * 60 + mi <= 1440 else { return nil }
            return h * 60 + mi
        }
        guard let a = m[0], let b = m[1], a != b else { return nil }
        return (a, b)
    }

    /// Erstes ungueltige Feld einer Aenderung mit Grund (Server und Beispielserver gleich), sonst nil.
    public static func fehler(_ a: EinstellungenAenderung) -> (feld: String, meldung: Meldung)? {
        if case let .setzen(f) = a.umwandlungNachtfenster, nachtfensterMinuten(f) == nil {
            return (CodingKeys.umwandlungNachtfenster.rawValue, Meldung("nachtfenster_format"))
        }
        if let r = a.umwandlungReihenfolge, !reihenfolgen.contains(r) {
            return (CodingKeys.umwandlungReihenfolge.rawValue, Meldung("eins_von", ["werte": .liste(reihenfolgen.map { .text($0) })]))
        }
        if case let .setzen(g) = a.umwandlungGleichzeitig, !(1...gleichzeitigHoechstens).contains(g) {
            return (CodingKeys.umwandlungGleichzeitig.rawValue, Meldung("bereich", ["von": .ganz(1), "bis": .ganz(gleichzeitigHoechstens)]))
        }
        if case let .setzen(t) = a.umwandlungenJeTag, !(1...jeTagHoechstens).contains(t) {
            return (CodingKeys.umwandlungenJeTag.rawValue, Meldung("bereich", ["von": .ganz(1), "bis": .ganz(jeTagHoechstens)]))
        }
        if case let .setzen(z) = a.sicherungTaeglich, uhrzeitMinute(z) == nil {
            return (CodingKeys.sicherungTaeglich.rawValue, Meldung("uhrzeit_format"))
        }
        if case let .setzen(t) = a.untertitelJeTag, !(1...jeTagHoechstens).contains(t) {
            return (CodingKeys.untertitelJeTag.rawValue, Meldung("bereich", ["von": .ganz(1), "bis": .ganz(jeTagHoechstens)]))
        }
        if case let .setzen(o) = a.sicherungOrdner, !ordnerSauber(o) {
            return (CodingKeys.sicherungOrdner.rawValue, Meldung("pfad_absolut"))
        }
        if case let .setzen(t) = a.tmdbSchluessel, !tmdbSchluesselSauber(t) {
            return (EinstellungenAenderung.CodingKeys.tmdbSchluessel.rawValue, Meldung("tmdb_schluessel_format"))
        }
        if case let .setzen(b) = a.sicherungBehalten, !sicherungBehaltenBereich.contains(b) {
            return (CodingKeys.sicherungBehalten.rawValue, Meldung("bereich", ["von": .ganz(sicherungBehaltenBereich.lowerBound),
                                                                                 "bis": .ganz(sicherungBehaltenBereich.upperBound)]))
        }
        return nil
    }

    /// TMDB-Schluessel (Server-Sitzung 65): v3-Schluessel (32 Hex-Zeichen) oder Lese-Token (v4), 16 bis 1024 sichtbare
    /// ASCII-Zeichen ohne Leerzeichen. Ob TMDB ihn annimmt, zeigt erst der Abgleich (Log).
    public static func tmdbSchluesselSauber(_ s: String) -> Bool {
        (16...1024).contains(s.utf8.count) && s.utf8.allSatisfy { (0x21...0x7e).contains($0) }
    }

    /// Absolut, ohne `.` und `..` als Teil, ohne Steuerzeichen, hoechstens 1024 Zeichen.
    public static func ordnerSauber(_ p: String) -> Bool {
        guard p.hasPrefix("/"), p.utf8.count <= 1024, !p.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f }) else { return false }
        return !p.split(separator: "/").contains { $0 == "." || $0 == ".." }
    }

    /// Staende ueber die API: 3 bis 90 (konfiguration.json 1 bis 365). Ein Token mit `verwalten` soll nicht mit einem
    /// Schritt alle alten Staende wegraeumen lassen koennen.
    public static let sicherungBehaltenBereich = 3...90

    public static let reihenfolgen = ["weiterschauen", "angelegt"]
    public static let gleichzeitigHoechstens = 16
    public static let jeTagHoechstens = 1000
}

/// `PATCH /einstellungen` (Recht `verwalten`): fehlende Felder bleiben; `null` schaltet aus
/// (kein Nachtfenster, keine Grenze). `zuruecksetzen: true` verwirft alle ueber die API gesetzten
/// Werte (dann gilt wieder konfiguration.json), danach gelten die Felder dieser Anfrage.
public struct EinstellungenAenderung: Codable, Sendable, Equatable {
    public var umwandlungNachtfenster: Feldaenderung<String>
    /// `null` ist hier ungueltig.
    public var umwandlungReihenfolge: String?
    public var umwandlungGleichzeitig: Feldaenderung<Int>
    public var umwandlungenJeTag: Feldaenderung<Int>
    public var sicherungTaeglich: Feldaenderung<String>
    /// `null` ist hier ungueltig (Server-Sitzung 59).
    public var untertitelAutomatisch: Bool?
    public var untertitelJeTag: Feldaenderung<Int>
    /// `null`: wieder der Ordner aus konfiguration.json (Server-Sitzung 59).
    public var sicherungOrdner: Feldaenderung<String>
    /// `null`: wieder die Zahl aus konfiguration.json.
    public var sicherungBehalten: Feldaenderung<Int>
    /// Eigener TMDB-Schluessel des Kunden (Server-Sitzung 65, Owner 16.11.2026): Poster und eine zweite Laufzeit aus TMDB.
    /// `null` schaltet TMDB aus (auch einen aus konfiguration.json). Nur schreibbar.
    public var tmdbSchluessel: Feldaenderung<String>
    /// `null` ist hier ungueltig (Server-Sitzung 73).
    public var standbildFreigabe: Bool?
    /// `null` ist hier ungueltig (Auftrag Server 70).
    public var begleittonAutomatisch: Bool?
    public var zuruecksetzen: Bool?

    public init(umwandlungNachtfenster: Feldaenderung<String> = .bleibt, umwandlungReihenfolge: String? = nil,
                umwandlungGleichzeitig: Feldaenderung<Int> = .bleibt, umwandlungenJeTag: Feldaenderung<Int> = .bleibt,
                sicherungTaeglich: Feldaenderung<String> = .bleibt, zuruecksetzen: Bool? = nil,
                untertitelAutomatisch: Bool? = nil, untertitelJeTag: Feldaenderung<Int> = .bleibt,
                sicherungOrdner: Feldaenderung<String> = .bleibt, sicherungBehalten: Feldaenderung<Int> = .bleibt,
                tmdbSchluessel: Feldaenderung<String> = .bleibt, standbildFreigabe: Bool? = nil, begleittonAutomatisch: Bool? = nil) {
        self.begleittonAutomatisch = begleittonAutomatisch
        self.standbildFreigabe = standbildFreigabe
        self.tmdbSchluessel = tmdbSchluessel
        self.sicherungOrdner = sicherungOrdner
        self.sicherungBehalten = sicherungBehalten
        self.untertitelAutomatisch = untertitelAutomatisch
        self.untertitelJeTag = untertitelJeTag
        self.umwandlungNachtfenster = umwandlungNachtfenster
        self.umwandlungReihenfolge = umwandlungReihenfolge
        self.umwandlungGleichzeitig = umwandlungGleichzeitig
        self.umwandlungenJeTag = umwandlungenJeTag
        self.sicherungTaeglich = sicherungTaeglich
        self.zuruecksetzen = zuruecksetzen
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        umwandlungNachtfenster = try c.feld(String.self, .umwandlungNachtfenster)
        if c.contains(.umwandlungReihenfolge), try c.decodeNil(forKey: .umwandlungReihenfolge) {
            throw DecodingError.valueNotFound(String.self, .init(codingPath: [CodingKeys.umwandlungReihenfolge],
                                                                 debugDescription: "umwandlung_reihenfolge darf nicht null sein"))
        }
        umwandlungReihenfolge = try c.decodeIfPresent(String.self, forKey: .umwandlungReihenfolge)
        umwandlungGleichzeitig = try c.feld(Int.self, .umwandlungGleichzeitig)
        // Alter Name bis 1.0.0 (Veraltet); beide mit verschiedenem Wert ist ein Fehler
        let neu = try c.feld(Int.self, .umwandlungenJeTag), alt = try c.feld(Int.self, .umwandlungenJeTagVeraltet)
        if neu != .bleibt, alt != .bleibt, neu != alt {
            throw DecodingError.dataCorruptedError(forKey: .umwandlungenJeTagVeraltet, in: c,
                                                   debugDescription: "umwandlung_je_tag und umwandlungen_je_tag (alter Name) widersprechen sich")
        }
        umwandlungenJeTag = neu != .bleibt ? neu : alt
        sicherungTaeglich = try c.feld(String.self, .sicherungTaeglich)
        if c.contains(.untertitelAutomatisch), try c.decodeNil(forKey: .untertitelAutomatisch) {
            throw DecodingError.valueNotFound(Bool.self, .init(codingPath: [CodingKeys.untertitelAutomatisch],
                                                               debugDescription: "untertitel_automatisch darf nicht null sein"))
        }
        untertitelAutomatisch = try c.decodeIfPresent(Bool.self, forKey: .untertitelAutomatisch)
        untertitelJeTag = try c.feld(Int.self, .untertitelJeTag)
        sicherungOrdner = try c.feld(String.self, .sicherungOrdner)
        sicherungBehalten = try c.feld(Int.self, .sicherungBehalten)
        tmdbSchluessel = try c.feld(String.self, .tmdbSchluessel)
        if c.contains(.standbildFreigabe), try c.decodeNil(forKey: .standbildFreigabe) {
            throw DecodingError.valueNotFound(Bool.self, .init(codingPath: [CodingKeys.standbildFreigabe],
                                                               debugDescription: "standbild_freigabe darf nicht null sein"))
        }
        standbildFreigabe = try c.decodeIfPresent(Bool.self, forKey: .standbildFreigabe)
        if c.contains(.begleittonAutomatisch), try c.decodeNil(forKey: .begleittonAutomatisch) {
            throw DecodingError.valueNotFound(Bool.self, .init(codingPath: [CodingKeys.begleittonAutomatisch],
                                                               debugDescription: "begleitton_automatisch darf nicht null sein"))
        }
        begleittonAutomatisch = try c.decodeIfPresent(Bool.self, forKey: .begleittonAutomatisch)
        zuruecksetzen = try c.decodeIfPresent(Bool.self, forKey: .zuruecksetzen)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.feld(umwandlungNachtfenster, .umwandlungNachtfenster)
        try c.encodeIfPresent(umwandlungReihenfolge, forKey: .umwandlungReihenfolge)
        try c.feld(umwandlungGleichzeitig, .umwandlungGleichzeitig)
        try c.feld(umwandlungenJeTag, .umwandlungenJeTag)
        try c.feld(sicherungTaeglich, .sicherungTaeglich)
        try c.encodeIfPresent(untertitelAutomatisch, forKey: .untertitelAutomatisch)
        try c.feld(untertitelJeTag, .untertitelJeTag)
        try c.feld(sicherungOrdner, .sicherungOrdner)
        try c.feld(sicherungBehalten, .sicherungBehalten)
        try c.feld(tmdbSchluessel, .tmdbSchluessel)
        try c.encodeIfPresent(standbildFreigabe, forKey: .standbildFreigabe)
        try c.encodeIfPresent(begleittonAutomatisch, forKey: .begleittonAutomatisch)
        try c.encodeIfPresent(zuruecksetzen, forKey: .zuruecksetzen)
    }

    public var leer: Bool {
        umwandlungNachtfenster == .bleibt && umwandlungReihenfolge == nil && umwandlungGleichzeitig == .bleibt && umwandlungenJeTag == .bleibt
            && sicherungTaeglich == .bleibt && untertitelAutomatisch == nil && untertitelJeTag == .bleibt
            && sicherungOrdner == .bleibt && sicherungBehalten == .bleibt && tmdbSchluessel == .bleibt && standbildFreigabe == nil && begleittonAutomatisch == nil
            && zuruecksetzen != true
    }

    public enum CodingKeys: String, CodingKey, CaseIterable {
        case umwandlungNachtfenster = "umwandlung_nachtfenster", umwandlungReihenfolge = "umwandlung_reihenfolge"
        case umwandlungGleichzeitig = "umwandlung_gleichzeitig", umwandlungenJeTag = "umwandlung_je_tag"
        case sicherungTaeglich = "sicherung_taeglich", zuruecksetzen
        case untertitelAutomatisch = "untertitel_automatisch", untertitelJeTag = "untertitel_je_tag"
        case sicherungOrdner = "sicherung_ordner", sicherungBehalten = "sicherung_behalten"
        case tmdbSchluessel = "tmdb_schluessel"
        case standbildFreigabe = "standbild_freigabe"
        case begleittonAutomatisch = "begleitton_automatisch"
        /// Alter Name von `umwandlung_je_tag`, angenommen bis 1.0.0 (`Veraltet`).
        case umwandlungenJeTagVeraltet = "umwandlungen_je_tag"
    }

    /// Die Felder, die `PATCH` kennt, ohne die veralteten Namen (fuer Fehlermeldungen).
    public static var bekannt: [String] { CodingKeys.allCases.map(\.rawValue).filter { Veraltet.felder[$0] == nil } }
}

/// `GET /auftraege/uebersicht` (Recht `lesen`): wie weit die Warteschlange ist, wann es weitergeht,
/// wie lange sie noch braucht und wie viel Platz die Ergebnisse belegen. Fuer eine Fortschrittsanzeige
/// in der App, ohne alle Auftraege zu laden.
public struct Auftragsuebersicht: Codable, Sendable, Equatable {
    /// Anzahl je Status (`wartet`, `laeuft`, `fertig`, `fehler`, `abgebrochen`), alle Arten.
    public var anzahl: [String: Int]
    /// Nur `video_umwandeln`, je Status.
    public var video: [String: Int]
    /// Mit Nachtfenster: "23:00-06:30" und ob es jetzt offen ist.
    public var nachtfenster: String?
    public var nachtfensterOffen: Bool?
    /// Wann der naechste wartende `video_umwandeln` voraussichtlich beginnt (ISO 8601): jetzt, wenn ein
    /// Platz frei und das Fenster offen ist, sonst Beginn des naechsten Fensters bzw. Tages. Fehlt ohne
    /// wartende Auftraege.
    public var naechsterStart: String?
    /// Seit wann der am laengsten laufende `video_umwandeln` rechnet (ISO 8601); fehlt, wenn keiner laeuft.
    public var laeuftSeit: String?
    /// Wann der erste laufende `video_umwandeln` voraussichtlich fertig ist (ISO 8601): jetzt plus seine
    /// gemeldete `restzeit` (der Umwandler misst sie an den Abschnitten dieses Auftrags), ohne Meldung aus
    /// der gemessenen Geschwindigkeit; fehlt, wenn keiner laeuft oder nichts zu schaetzen ist.
    public var naechsterFertig: String?
    /// Warum der naechste nicht sofort beginnt: `nachtfenster`, `gleichzeitig`, `tagesgrenze`; fehlt, wenn er sofort darf.
    public var wartetAuf: String?
    public static let wartegruende = ["nachtfenster", "gleichzeitig", "tagesgrenze"]
    /// Heute (bzw. in dieser Nacht) begonnene `video_umwandeln` und die Grenze dafuer.
    public var heuteBegonnen: Int
    public var jeTag: Int?
    public var gleichzeitig: Int?
    /// Summe der Laufzeiten (Film, Sekunden) der wartenden und laufenden `video_umwandeln`.
    public var filmSekunden: Double
    /// Gemessene Geschwindigkeit: Sekunden Film je Sekunde Rechenzeit (Median der letzten fertigen
    /// `video_umwandeln`, Pi rund 2,7); fehlt ohne Messung.
    public var geschwindigkeit: Double?
    /// Aus wie vielen fertigen Auftraegen `geschwindigkeit` stammt.
    public var gemessen: Int
    /// Reine Rechenzeit der Warteschlange in Sekunden (laufende mit ihrer gemeldeten `restzeit`), ohne
    /// Pausen ausserhalb des Nachtfensters; fehlt ohne Geschwindigkeit.
    public var restzeit: Double?
    /// Voraussichtliches Ende der Warteschlange (ISO 8601) mit Nachtfenster, Tagesgrenze und
    /// gleichzeitigen Umwandlern; fehlt ohne Geschwindigkeit.
    public var fertigEtwa: String?
    /// Bytes aller Ergebnisse des Umwandlers im Katalog (Fassungen `umwandlung`).
    public var belegt: Int64
    /// Davon aus `video_umwandeln` (Fassungen `umgewandelt`), mit Anzahl und Filmdauer fuer die Schaetzung.
    public var belegtVideo: Int64
    /// Geschaetzter Platz fuer die wartenden und laufenden `video_umwandeln` in Bytes (Bytes je Sekunde
    /// der bisherigen Ergebnisse mal `film_sekunden`); fehlt ohne Ergebnis.
    public var platzGeschaetzt: Int64?
    /// Freier Platz je Quelle, auf der wartende Originale liegen (Bytes, aus statvfs).
    public var frei: [Frei]
    public var meldung: String
    public var meldungCode: String?
    public var meldungWerte: [String: JSONWert]?
    /// Umwandler, die in den letzten 15 Minuten abgeholt haben, mit dem, was ihnen fehlt (Server-Sitzung 33);
    /// fehlt, wenn sich keiner gemeldet hat.
    public var umwandler: [Umwandlerstand]?
    /// Begleitton (Auftrag Server 70): "n von m Fassungen haben Begleitton"; fehlt bei Servern ohne.
    public var begleitton: Begleittonstand?

    public struct Begleittonstand: Codable, Sendable, Equatable {
        /// Fassungen mit gueltiger Tondatei.
        public var mit: Int
        /// Fassungen, die einen Begleitton brauchen (in mindestens einer Sprache nur DTS/DTS-HD/TrueHD), samt `mit`.
        public var betroffen: Int
        /// Fassungen mit Tondatei, die nicht mehr zum Original passt (Groesse, Aenderungszeit oder Playlist anders).
        public var ungueltig: Int
        /// `ton_umwandeln` mit `parameter.begleitton` je Status.
        public var wartet: Int
        public var laeuft: Int
        public var fehler: Int
        /// Ist die automatische Warteschlange an (`begleitton_automatisch`)?
        public var automatisch: Bool
        /// Warum sie gerade nicht weitergeht: `aus`, `platz` (unter 200 GB frei), `wiedergabe` (Wiedergabe vom selben
        /// Laufwerk); fehlt, wenn sie laeuft oder nichts zu tun ist.
        public var angehalten: String?
        public init(mit: Int = 0, betroffen: Int = 0, ungueltig: Int = 0, wartet: Int = 0, laeuft: Int = 0, fehler: Int = 0,
                    automatisch: Bool = false, angehalten: String? = nil) {
            self.mit = mit
            self.betroffen = betroffen
            self.ungueltig = ungueltig
            self.wartet = wartet
            self.laeuft = laeuft
            self.fehler = fehler
            self.automatisch = automatisch
            self.angehalten = angehalten
        }
        public enum CodingKeys: String, CodingKey, CaseIterable { case mit, betroffen, ungueltig, wartet, laeuft, fehler, automatisch, angehalten }
        /// Werte von `angehalten`.
        public static let angehaltenWerte = ["aus", "platz", "wiedergabe"]
    }

    public struct Frei: Codable, Sendable, Equatable {
        public var quelleId: String
        public var frei: Int64
        public init(quelleId: String, frei: Int64) {
            self.quelleId = quelleId
            self.frei = frei
        }
        public enum CodingKeys: String, CodingKey, CaseIterable { case quelleId = "quelle_id", frei }
    }

    public init(anzahl: [String: Int] = [:], video: [String: Int] = [:], nachtfenster: String? = nil, nachtfensterOffen: Bool? = nil,
                naechsterStart: String? = nil, laeuftSeit: String? = nil, naechsterFertig: String? = nil, wartetAuf: String? = nil, heuteBegonnen: Int = 0, jeTag: Int? = nil, gleichzeitig: Int? = nil,
                filmSekunden: Double = 0, geschwindigkeit: Double? = nil, gemessen: Int = 0, restzeit: Double? = nil, fertigEtwa: String? = nil,
                belegt: Int64 = 0, belegtVideo: Int64 = 0, platzGeschaetzt: Int64? = nil, frei: [Frei] = [], meldung: String = "",
                meldungCode: String? = nil, meldungWerte: [String: JSONWert]? = nil, umwandler: [Umwandlerstand]? = nil, begleitton: Begleittonstand? = nil) {
        self.begleitton = begleitton
        self.umwandler = umwandler
        self.anzahl = anzahl
        self.video = video
        self.nachtfenster = nachtfenster
        self.nachtfensterOffen = nachtfensterOffen
        self.naechsterStart = naechsterStart
        self.laeuftSeit = laeuftSeit
        self.naechsterFertig = naechsterFertig
        self.wartetAuf = wartetAuf
        self.heuteBegonnen = heuteBegonnen
        self.jeTag = jeTag
        self.gleichzeitig = gleichzeitig
        self.filmSekunden = filmSekunden
        self.geschwindigkeit = geschwindigkeit
        self.gemessen = gemessen
        self.restzeit = restzeit
        self.fertigEtwa = fertigEtwa
        self.belegt = belegt
        self.belegtVideo = belegtVideo
        self.platzGeschaetzt = platzGeschaetzt
        self.frei = frei
        self.meldung = meldung
        self.meldungCode = meldungCode
        self.meldungWerte = meldungWerte
    }

    public enum CodingKeys: String, CodingKey, CaseIterable {
        case anzahl, video, nachtfenster, nachtfensterOffen = "nachtfenster_offen", naechsterStart = "naechster_start", wartetAuf = "wartet_auf"
        case laeuftSeit = "laeuft_seit", naechsterFertig = "naechster_fertig"
        case heuteBegonnen = "heute_begonnen", jeTag = "je_tag", gleichzeitig, filmSekunden = "film_sekunden", geschwindigkeit, gemessen
        case restzeit, fertigEtwa = "fertig_etwa", belegt, belegtVideo = "belegt_video", platzGeschaetzt = "platz_geschaetzt", frei
        case meldung, meldungCode = "meldung_code", meldungWerte = "meldung_werte", umwandler, begleitton
    }

    /// Kurztext: "174 warten (30,6 h Film), 0 laufen, 2 fertig; bei 2,7-facher Echtzeit 11,3 h Rechenzeit".
    ///
    /// `anzahl` (je Art und Status, ohne Scan): warten oder laufen Auftraege anderer Arten als `video_umwandeln`, haengt
    /// die Meldung sie an (`_andere`, Server-Sitzung 48); der Teil fuer Video bleibt wortgleich.
    public static func zusammenfassung(wartet: Int, laeuft: Int, fertig: Int, filmSekunden: Double, geschwindigkeit: Double?,
                                       restzeit: Double?, andere: [String: [String: Int]] = [:]) -> Meldung {
        var werte: [String: JSONWert] = ["wartet": .ganz(wartet), "laeuft": .ganz(laeuft), "fertig": .ganz(fertig),
                                         "stunden": .zahl((filmSekunden / 360).rounded() / 10)]
        var code = "auftraege_uebersicht"
        if let geschwindigkeit, let restzeit {
            werte["geschwindigkeit"] = .zahl((geschwindigkeit * 10).rounded() / 10)
            werte["rechenstunden"] = .zahl((restzeit / 360).rounded() / 10)
            code += "_zeit"
        }
        let offen = andere.filter { $0.key != AuftragArt.videoUmwandeln.rawValue && ($0.value["wartet", default: 0] + $0.value["laeuft", default: 0]) > 0 }
        guard !offen.isEmpty else { return Meldung(code, werte) }
        werte["andere_wartet"] = .ganz(offen.values.reduce(0) { $0 + $1["wartet", default: 0] })
        werte["andere_laeuft"] = .ganz(offen.values.reduce(0) { $0 + $1["laeuft", default: 0] })
        werte["arten"] = .liste(offen.keys.sorted().map { .text($0) })
        return Meldung(code + "_andere", werte)
    }
}
