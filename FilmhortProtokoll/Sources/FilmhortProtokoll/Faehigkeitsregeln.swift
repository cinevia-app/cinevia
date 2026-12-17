// Regeln in `Faehigkeiten`: Abhaengigkeiten zwischen den Listen (Aufloesung x Audio, HDR x Container,
// Untertitel je Container). Auswertung nach openapi.yaml, POST /wiedergabe/aushandeln.

/// Wenn ein Angebot alle Bedingungen in `wenn` erfuellt, gelten fuer dieses Angebot nur die Werte in `nur`.
public struct Faehigkeitsregel: Codable, Sendable, Equatable {
    public var wenn: Regelbedingung
    public var nur: Regelfolge
    /// Text fuer Menschen, erscheint im Grund.
    public var hinweis: String?

    public init(wenn: Regelbedingung, nur: Regelfolge, hinweis: String? = nil) {
        self.wenn = wenn
        self.nur = nur
        self.hinweis = hinweis
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case wenn, nur, hinweis }
}

/// Alle angegebenen Felder muessen zutreffen; in einer Liste genuegt ein Treffer.
public struct Regelbedingung: Codable, Sendable, Equatable {
    /// Container des Angebots (bei `abbild_inhalt` der innere, bei `remux` `hls`).
    public var container: [Container]?
    public var video: [VideoCodec]?
    /// Trifft zu, wenn Breite oder Hoehe der Fassung mindestens diesen Wert hat.
    public var abAufloesung: Aufloesung?

    public init(container: [Container]? = nil, video: [VideoCodec]? = nil, abAufloesung: Aufloesung? = nil) {
        self.container = container
        self.video = video
        self.abAufloesung = abAufloesung
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case container, video, abAufloesung = "ab_aufloesung" }

    public func trifftZu(_ m: Angebotsmerkmale) -> Bool {
        if let c = container, !c.contains(m.container) { return false }
        if let v = video {
            guard let codec = m.video, v.contains(codec) else { return false }
        }
        if let a = abAufloesung {
            guard (m.breite ?? 0) >= a.breite || (m.hoehe ?? 0) >= a.hoehe else { return false }
        }
        return true
    }
}

/// Erlaubte Werte, wenn die Regel zutrifft (Schnittmenge mit den gemeldeten Listen).
public struct Regelfolge: Codable, Sendable, Equatable {
    public var video: [VideoCodec]?
    public var hdr: [HDR]?
    /// Gilt fuer `audio` und `audio_durchreichen`.
    public var audio: [AudioCodec]?
    /// Eingebettete Untertitel; leere Liste heisst "keine eingebetteten".
    public var untertitel: [UntertitelFormat]?
    public var maxBitrate: Int?

    public init(video: [VideoCodec]? = nil, hdr: [HDR]? = nil, audio: [AudioCodec]? = nil,
                untertitel: [UntertitelFormat]? = nil, maxBitrate: Int? = nil) {
        self.video = video
        self.hdr = hdr
        self.audio = audio
        self.untertitel = untertitel
        self.maxBitrate = maxBitrate
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case video, hdr, audio, untertitel, maxBitrate = "max_bitrate" }
}

/// Was der Server fuer ein Angebot betrachtet: Container nach der Art des Angebots, Video und Aufloesung der Fassung.
public struct Angebotsmerkmale: Sendable, Equatable {
    public var container: Container
    public var video: VideoCodec?
    public var breite: Int?
    public var hoehe: Int?

    public init(container: Container, video: VideoCodec? = nil, breite: Int? = nil, hoehe: Int? = nil) {
        self.container = container
        self.video = video
        self.breite = breite
        self.hoehe = hoehe
    }
}

/// Faehigkeiten nach Anwendung der Regeln fuer ein Angebot, mit Herkunft jeder Einschraenkung.
public struct WirksameFaehigkeiten: Sendable, Equatable {
    /// Wie gemeldet.
    public let gemeldet: Faehigkeiten
    /// Nach allen zutreffenden Regeln (ohne `regeln`).
    public let faehigkeiten: Faehigkeiten
    /// Indizes der zutreffenden Regeln, aufsteigend.
    public let angewandt: [Int]

    init(_ f: Faehigkeiten, fuer m: Angebotsmerkmale) {
        gemeldet = f
        var w = f
        w.regeln = nil
        var angewandt: [Int] = []
        for (i, r) in (f.regeln ?? []).enumerated() where r.wenn.trifftZu(m) {
            angewandt.append(i)
            let n = r.nur
            if let v = n.video { w.video = w.video.filter(v.contains) }
            if let h = n.hdr { w.hdr = (w.hdr ?? []).filter(h.contains) }
            if let a = n.audio {
                w.audio = w.audio.filter(a.contains)
                w.audioDurchreichen = (w.audioDurchreichen ?? []).filter(a.contains)
            }
            if let u = n.untertitel { w.untertitel = (w.untertitel ?? []).filter(u.contains) }
            if let b = n.maxBitrate { w.maxBitrate = min(w.maxBitrate ?? b, b) }
        }
        faehigkeiten = w
        self.angewandt = angewandt
    }

    func ersteRegel(_ schliesstAus: (Regelfolge) -> Bool) -> Int? {
        angewandt.first { schliesstAus(gemeldet.regeln![$0].nur) }
    }

    /// Regel, die `codec` ausschliesst, obwohl er gemeldet ist (sonst nil).
    public func regel(video codec: VideoCodec) -> Int? {
        guard gemeldet.video.contains(codec) else { return nil }
        return ersteRegel { $0.video.map { !$0.contains(codec) } ?? false }
    }

    public func regel(hdr wert: HDR) -> Int? {
        guard gemeldet.hdr?.contains(wert) == true else { return nil }
        return ersteRegel { $0.hdr.map { !$0.contains(wert) } ?? false }
    }

    public func regel(audio codec: AudioCodec) -> Int? {
        guard gemeldet.audio.contains(codec) || gemeldet.audioDurchreichen?.contains(codec) == true else { return nil }
        return ersteRegel { $0.audio.map { !$0.contains(codec) } ?? false }
    }

    public func regel(untertitel format: UntertitelFormat) -> Int? {
        guard gemeldet.untertitel?.contains(format) == true else { return nil }
        return ersteRegel { $0.untertitel.map { !$0.contains(format) } ?? false }
    }

    /// Regel, die `max_bitrate` unter den gemeldeten Wert senkt.
    public func regelBitrate() -> Int? {
        ersteRegel { n in n.maxBitrate.map { $0 < (gemeldet.maxBitrate ?? Int.max) } ?? false }
    }

    public func hinweis(_ regel: Int?) -> String? {
        regel.flatMap { gemeldet.regeln?[$0].hinweis }
    }

    /// Grund mit Regel-Index; mit `hinweis` der Regel, wenn vorhanden, sonst `text`.
    public func grund(_ code: Grundcode, _ text: String, regel: Int?) -> Grund {
        guard let regel else { return Grund(code: code, text: text) }
        return Grund(code: code, text: hinweis(regel).map { "\(text) (\($0))" } ?? text, regel: regel)
    }
}

extension Faehigkeiten {
    /// Wendet `regeln` fuer ein Angebot an (openapi.yaml, POST /wiedergabe/aushandeln, Schritte 1 bis 3).
    public func wirksam(fuer merkmale: Angebotsmerkmale) -> WirksameFaehigkeiten {
        WirksameFaehigkeiten(self, fuer: merkmale)
    }
}
