/// Eintrag im Audit-Log (`GET /audit`, Recht `verwalten`): wer hat wann Zugang oder Zuordnungen
/// geaendert. Der Server haelt die letzten Eintraege in `<daten>/audit.jsonl` (Ringpuffer).
public struct AuditEintrag: Codable, Sendable, Equatable {
    public var zeit: Zeitpunkt
    /// z. B. `kopplung`, `kopplung_code_falsch`, `kopplung_gesperrt`, `token_angelegt`, `token_erneuert`,
    /// `token_widerrufen`, `geraet_entfernt`, `identitaet`, `gleiche_filme`, `export`, `aufraeumen`,
    /// `auftrag_wiederholt`, `datei_umgezogen` (von `server`)
    public var art: String
    /// Token-ID des Aufrufers oder `adresse:<ip>` ohne Token
    public var von: String
    /// Betroffenes Objekt (Token-, Geraete-, Titel-ID), wenn es eins gibt
    public var ziel: String?
    public var text: String

    public init(zeit: Zeitpunkt, art: String, von: String, ziel: String? = nil, text: String) {
        self.zeit = zeit
        self.art = art
        self.von = von
        self.ziel = ziel
        self.text = text
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case zeit, art, von, ziel, text }
}
