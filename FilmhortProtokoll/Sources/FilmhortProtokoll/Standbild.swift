/// Freigabe der Standbilder (Server-Sitzung 73, Auftrag 68 Punkt 2; Owner-Entscheidung 11.12.2026: Standbilder erst nach
/// Ansicht zeigen). Ein Standbild vom Umwandler (Auftrag `hintergrundbild`) ist `ungeprueft`, bis jemand mit `verwalten` es
/// freigibt; bis dahin liefert `/titel/{id}/bilder/hintergrund` den bisherigen Rueckfall. Verwerfen loescht es und legt
/// einen neuen Auftrag an, der die verworfenen Stellen meidet.
public struct Standbild: Codable, Sendable, Equatable {
    public var titelId: String
    public var titel: String
    public var jahr: Int?
    /// Pfad zum Bild (`/api/v1/standbilder/{titel_id}/bild`, Recht `verwalten`), auch vor der Freigabe.
    public var bild: String
    public var breite: Int?
    public var hoehe: Int?
    /// Stelle in der Laufzeit, die der Umwandler genommen hat.
    public var sekunde: Double?
    /// `ungeprueft` oder `freigegeben` (`Standbild.freigaben`).
    public var freigabe: String
    public var angelegtAm: String
    public var geprueftAm: String?
    public var auftragId: String?
    /// So viele Standbilder des Titels wurden schon verworfen.
    public var verworfen: Int

    public static let freigaben = ["ungeprueft", "freigegeben"]

    public init(titelId: String, titel: String, jahr: Int? = nil, bild: String, breite: Int? = nil, hoehe: Int? = nil,
                sekunde: Double? = nil, freigabe: String, angelegtAm: String, geprueftAm: String? = nil, auftragId: String? = nil,
                verworfen: Int = 0) {
        self.titelId = titelId
        self.titel = titel
        self.jahr = jahr
        self.bild = bild
        self.breite = breite
        self.hoehe = hoehe
        self.sekunde = sekunde
        self.freigabe = freigabe
        self.angelegtAm = angelegtAm
        self.geprueftAm = geprueftAm
        self.auftragId = auftragId
        self.verworfen = verworfen
    }

    public enum CodingKeys: String, CodingKey, CaseIterable {
        case titelId = "titel_id", titel, jahr, bild, breite, hoehe, sekunde, freigabe
        case angelegtAm = "angelegt_am", geprueftAm = "geprueft_am", auftragId = "auftrag_id", verworfen
    }
}

/// `GET /standbilder` und MCP `standbilder_offen`.
public struct StandbildListe: Codable, Sendable, Equatable {
    public var eintraege: [Standbild]
    /// Einstellung `standbild_freigabe`: ohne sie zeigt der Server Standbilder sofort.
    public var freigabeNoetig: Bool

    public init(eintraege: [Standbild], freigabeNoetig: Bool) {
        self.eintraege = eintraege
        self.freigabeNoetig = freigabeNoetig
    }

    public enum CodingKeys: String, CodingKey, CaseIterable { case eintraege, freigabeNoetig = "freigabe_noetig" }
}

/// `POST /standbilder/{titel_id}/verwerfen` und MCP `standbild_verwerfen`.
public struct StandbildVerworfen: Codable, Sendable, Equatable {
    public var titelId: String
    /// Alle verworfenen Stellen des Titels (Sekunden); der neue Auftrag meidet sie.
    public var verworfeneSekunden: [Double]
    /// Der neue Auftrag `hintergrundbild`; fehlt, wenn keine andere Stelle mehr geht (dann `grund`).
    public var auftrag: Auftrag?
    public var grund: String?

    public init(titelId: String, verworfeneSekunden: [Double], auftrag: Auftrag? = nil, grund: String? = nil) {
        self.titelId = titelId
        self.verworfeneSekunden = verworfeneSekunden
        self.auftrag = auftrag
        self.grund = grund
    }

    public enum CodingKeys: String, CodingKey, CaseIterable {
        case titelId = "titel_id", verworfeneSekunden = "verworfene_sekunden", auftrag, grund
    }
}

/// Eingabe von MCP `standbilder_offen`.
public struct StandbilderOffenEingabe: Codable, Sendable, Equatable {
    /// Auch freigegebene zeigen (Standard nur ungepruefte).
    public var alle: Bool?
    public init(alle: Bool? = nil) { self.alle = alle }
    enum CodingKeys: String, CodingKey, CaseIterable { case alle }
}

/// Eingabe von MCP `standbild_freigeben` und `standbild_verwerfen`.
public struct StandbildEingabe: Codable, Sendable, Equatable {
    public var titelId: String
    public init(titelId: String) { self.titelId = titelId }
    enum CodingKeys: String, CodingKey, CaseIterable { case titelId = "titel_id" }
}
