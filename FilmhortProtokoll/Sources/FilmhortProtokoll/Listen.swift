/// Listen je Profil (`/listen/{liste}/{titel_id}`): zuerst die Merkliste, weitere koennen dazukommen.
/// Seit Server-Sitzung 14 ist das Konto das aktive Profil des Tokens (`pro-<n>`, `GET /ich`
/// `profil_id`); vorher das Geraet oder Token. Zwei Personen am selben Apple TV haben so je eine Liste.
public enum Listen {
    public static let merkliste = "merkliste"
    /// Listen, die ein Server mindestens kennt.
    public static let bekannt = [merkliste]

    /// Konto-Kennung vor den Profilen: `ger-<n>` fuer ein gekoppeltes Geraet, sonst `tok-<n>`.
    /// Heute ist das Konto die Profil-ID; die Funktion bleibt fuer die Umstellung alter Daten.
    public static func konto(geraetId: String?, tokenId: String) -> String { geraetId ?? tokenId }
}

/// Ein Eintrag einer Liste (`GET /listen/{liste}`, `PUT /listen/{liste}/{titel_id}`).
public struct ListenEintrag: Codable, Sendable, Equatable {
    public var titelId: String
    public var liste: String
    public var hinzugefuegtAm: Zeitpunkt
    /// Kurzform des Titels, nur in `GET /listen/{liste}`.
    public var titel: TitelKurz?

    public init(titelId: String, liste: String, hinzugefuegtAm: Zeitpunkt, titel: TitelKurz? = nil) {
        self.titelId = titelId
        self.liste = liste
        self.hinzugefuegtAm = hinzugefuegtAm
        self.titel = titel
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case titelId = "titel_id", liste, hinzugefuegtAm = "hinzugefuegt_am", titel }
}

/// `daten` des Ereignisses `liste.geaendert`.
public struct ListeGeaendert: Codable, Sendable, Equatable {
    public var liste: String
    public var titelId: String
    /// true: aufgenommen, false: entfernt.
    public var enthalten: Bool
    /// Profil-ID (`pro-<n>`, wie `GET /ich` `profil_id`).
    public var konto: String

    public init(liste: String, titelId: String, enthalten: Bool, konto: String) {
        self.liste = liste
        self.titelId = titelId
        self.enthalten = enthalten
        self.konto = konto
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case liste, titelId = "titel_id", enthalten, konto }
}
