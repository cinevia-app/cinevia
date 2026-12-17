// Alte Namen, die das Protokoll eine Version lang weiter annimmt (Versionsregel in openapi.yaml,
// Abschnitt "Versionen"; Server-Sitzung 25, Protokoll 1.0.0-rc.1).

/// Umbenennungen seit `1.0.0-entwurf.1`. Ein Server nimmt den alten Namen in Anfragen an, gibt ihn in
/// Antworten zusaetzlich zum neuen aus (in openapi.yaml `deprecated: true`) und setzt den Kopf
/// `Deprecation` (RFC 9745), wenn eine Anfrage einen alten Namen benutzt. Mit `1.0.0` fallen sie weg.
public enum Veraltet {
    /// Seit wann die alten Namen veraltet sind: 10.11.2026 00:00 UTC (Unix-Sekunden).
    public static let seit: Int64 = 1_794_268_800
    /// Wert des Kopfes `Deprecation` nach RFC 9745 (Structured-Field-Datum).
    public static var kopf: String { "@\(seit)" }
    /// Bis zu welcher Protokollversion die alten Namen gelten (ausschliesslich).
    public static let entfaelltMit = "1.0.0"
    /// Felder in JSON-Koerpern (REST und MCP): alt -> neu.
    public static let felder: [String: String] = ["umwandlungen_je_tag": "umwandlung_je_tag"]
    /// Eingaben der MCP-Listenwerkzeuge: alt -> neu (`ab` als Zahl, `nach` als Cursor `weiter`).
    public static let werkzeugeingaben: [String: String] = ["ab": "nach"]

    /// Alte Feldnamen, die in einem JSON-Objekt vorkommen (sortiert).
    public static func alteFelder(in schluessel: some Sequence<String>) -> [String] {
        schluessel.filter { felder[$0] != nil }.sorted()
    }
}
