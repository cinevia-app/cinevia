/// Problem Details nach RFC 9457 (`application/problem+json`, Schema `Fehler`).
///
/// Clients entscheiden nach `code`. Felder, die die Beschreibung nicht kennt, landen in `weitere`
/// und werden beim Kodieren wieder geschrieben (`additionalProperties: true`).
public struct Fehler: Codable, Sendable, Equatable, Error {
    public struct Feldfehler: Codable, Sendable, Equatable {
        public var feld: String
        public var meldung: String
        public var meldungCode: String?
        public var meldungWerte: [String: JSONWert]?

        public init(feld: String, meldung: String, meldungCode: String? = nil, meldungWerte: [String: JSONWert]? = nil) {
            self.feld = feld
            self.meldung = meldung
            self.meldungCode = meldungCode
            self.meldungWerte = meldungWerte
        }

        enum CodingKeys: String, CodingKey, CaseIterable { case feld, meldung, meldungCode = "meldung_code", meldungWerte = "meldung_werte" }
    }

    /// `about:blank`, solange es keine Fehlerseiten gibt.
    public var typ: String
    /// Bei `about:blank` der HTTP-Statustext (`Not Found`).
    public var titel: String
    public var status: Int
    public var code: Fehlercode
    /// Lesbare Meldung (deutsch).
    public var detail: String?
    /// Meldungscode zu `detail` (feiner als `code`) und seine Werte (Meldung.swift). Fehlt eine feinere
    /// Meldung, ist `detail_code` gleich `code`.
    public var detailCode: String?
    public var detailWerte: [String: JSONWert]?
    public var instanz: String?
    public var felder: [Feldfehler]?
    public var auftragId: String?
    /// Bei Konflikten der gueltige Stand.
    public var aktuell: JSONWert?
    public var weitere: [String: JSONWert]

    public init(status: Int, code: Fehlercode, detail: String? = nil, titel: String? = nil, typ: String = "about:blank",
                instanz: String? = nil, felder: [Feldfehler]? = nil, auftragId: String? = nil, aktuell: JSONWert? = nil,
                weitere: [String: JSONWert] = [:], detailCode: String? = nil, detailWerte: [String: JSONWert]? = nil) {
        self.detailCode = detailCode
        self.detailWerte = detailWerte
        self.typ = typ
        self.titel = titel ?? Self.statustext(status)
        self.status = status
        self.code = code
        self.detail = detail
        self.instanz = instanz
        self.felder = felder
        self.auftragId = auftragId
        self.aktuell = aktuell
        self.weitere = weitere
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case typ = "type", titel = "title", status, code, detail, detailCode = "detail_code", detailWerte = "detail_werte"
        case instanz = "instance", felder
        case auftragId = "auftrag_id", aktuell
    }

    struct Beliebig: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        typ = try c.decode(String.self, forKey: .typ)
        titel = try c.decode(String.self, forKey: .titel)
        status = try c.decode(Int.self, forKey: .status)
        code = try c.decode(Fehlercode.self, forKey: .code)
        detail = try c.decodeIfPresent(String.self, forKey: .detail)
        detailCode = try c.decodeIfPresent(String.self, forKey: .detailCode)
        detailWerte = try c.decodeIfPresent([String: JSONWert].self, forKey: .detailWerte)
        instanz = try c.decodeIfPresent(String.self, forKey: .instanz)
        felder = try c.decodeIfPresent([Feldfehler].self, forKey: .felder)
        auftragId = try c.decodeIfPresent(String.self, forKey: .auftragId)
        aktuell = try c.decodeIfPresent(JSONWert.self, forKey: .aktuell)
        let bekannt = Set(CodingKeys.allCases.map(\.stringValue))
        let rest = try decoder.container(keyedBy: Beliebig.self)
        var weitere: [String: JSONWert] = [:]
        for k in rest.allKeys where !bekannt.contains(k.stringValue) {
            weitere[k.stringValue] = try rest.decode(JSONWert.self, forKey: k)
        }
        self.weitere = weitere
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(typ, forKey: .typ)
        try c.encode(titel, forKey: .titel)
        try c.encode(status, forKey: .status)
        try c.encode(code, forKey: .code)
        try c.encodeIfPresent(detail, forKey: .detail)
        try c.encodeIfPresent(detailCode, forKey: .detailCode)
        try c.encodeIfPresent(detailWerte, forKey: .detailWerte)
        try c.encodeIfPresent(instanz, forKey: .instanz)
        try c.encodeIfPresent(felder, forKey: .felder)
        try c.encodeIfPresent(auftragId, forKey: .auftragId)
        try c.encodeIfPresent(aktuell, forKey: .aktuell)
        var rest = encoder.container(keyedBy: Beliebig.self)
        for (k, v) in weitere { try rest.encode(v, forKey: Beliebig(stringValue: k)) }
    }

    /// HTTP-Statustext nach RFC 9110 fuer die Codes, die das Protokoll benutzt.
    public static func statustext(_ status: Int) -> String {
        switch status {
        case 400: "Bad Request"
        case 401: "Unauthorized"
        case 403: "Forbidden"
        case 404: "Not Found"
        case 405: "Method Not Allowed"
        case 406: "Not Acceptable"
        case 409: "Conflict"
        case 410: "Gone"
        case 412: "Precondition Failed"
        case 415: "Unsupported Media Type"
        case 416: "Range Not Satisfiable"
        case 428: "Precondition Required"
        case 429: "Too Many Requests"
        case 500: "Internal Server Error"
        case 501: "Not Implemented"
        case 503: "Service Unavailable"
        default: "Error"
        }
    }
}
