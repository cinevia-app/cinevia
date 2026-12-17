// Faehigkeitsabgleich, Geraete, Steuerung und Fortschritt (Tag `wiedergabe`).

/// Was ein Client abspielen kann. Fehlende Listen bedeuten "nichts davon".
public struct Faehigkeiten: Codable, Sendable, Equatable {
    public var container: [Container]
    public var video: [VideoCodec]
    public var hdr: [HDR]?
    public var audio: [AudioCodec]
    /// Codecs, die der Client per Bitstream an einen Receiver gibt.
    public var audioDurchreichen: [AudioCodec]?
    public var untertitel: [UntertitelFormat]?
    /// Gemessen, Bit/s.
    public var maxBitrate: Int?
    public var maxAufloesung: Aufloesung?
    /// Bildraten, die der Bildschirm ausgeben kann.
    public var bildraten: [Double]?
    /// Hoechste Bildrate, die das Geraet ausgibt.
    public var bildrateMax: Double?
    /// Wie der Client Bewegungsglaettung will; fehlt = `keine`.
    public var bildrateGlaettung: Glaettung?
    /// Abhaengigkeiten zwischen den Listen; Auswertung mit `wirksam(fuer:)`.
    public var regeln: [Faehigkeitsregel]?
    /// Codecs aus `audio`, die der Client nur eingeschraenkt dekodiert (Erweiterung `begleitton`, Auftrag Server 70),
    /// z. B. `[dts, dtshd]` bei einem eigenen DTS-Kern-Decoder mit geschaetztem Praediktor. Das Aushandeln bevorzugt dann
    /// eine Begleitton-Spur derselben Sprache und nennt die Spur sonst als Einschraenkung (`ton_eingeschraenkt`).
    public var audioEingeschraenkt: [AudioCodec]?

    public init(container: [Container], video: [VideoCodec], hdr: [HDR]? = nil, audio: [AudioCodec],
                audioDurchreichen: [AudioCodec]? = nil, untertitel: [UntertitelFormat]? = nil, maxBitrate: Int? = nil,
                maxAufloesung: Aufloesung? = nil, bildraten: [Double]? = nil, bildrateMax: Double? = nil,
                bildrateGlaettung: Glaettung? = nil, regeln: [Faehigkeitsregel]? = nil, audioEingeschraenkt: [AudioCodec]? = nil) {
        self.audioEingeschraenkt = audioEingeschraenkt
        self.container = container
        self.video = video
        self.hdr = hdr
        self.audio = audio
        self.audioDurchreichen = audioDurchreichen
        self.untertitel = untertitel
        self.maxBitrate = maxBitrate
        self.maxAufloesung = maxAufloesung
        self.bildraten = bildraten
        self.bildrateMax = bildrateMax
        self.bildrateGlaettung = bildrateGlaettung
        self.regeln = regeln
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case container, video, hdr, audio, audioDurchreichen = "audio_durchreichen", untertitel
        case maxBitrate = "max_bitrate", maxAufloesung = "max_aufloesung", bildraten
        case bildrateMax = "bildrate_max", bildrateGlaettung = "bildrate_glaettung", regeln
        case audioEingeschraenkt = "audio_eingeschraenkt"
    }
}

public struct Geraet: Codable, Sendable, Equatable {
    public var id: String
    public var name: String
    public var art: GeraetArt
    public var plattform: String
    /// `gekoppelt` mit mindestens einem gueltigen Token, sonst `entkoppelt` (bis `DELETE /geraete/{id}`).
    public var status: GeraetStatus?
    /// Haelt gerade eine Ereignis-Verbindung.
    public var verbunden: Bool
    public var zuletztVerbunden: Zeitpunkt?
    /// Nimmt Wiedergabebefehle an.
    public var steuerbar: Bool?
    public var faehigkeiten: Faehigkeiten?
    public var zustand: Wiedergabezustand?
    /// Aktives Profil des Geraets (ohne Wahl das Standardprofil).
    public var profilId: String?

    public init(id: String, name: String, art: GeraetArt, plattform: String, status: GeraetStatus? = nil, verbunden: Bool,
                zuletztVerbunden: Zeitpunkt? = nil, steuerbar: Bool? = nil, faehigkeiten: Faehigkeiten? = nil,
                zustand: Wiedergabezustand? = nil, profilId: String? = nil) {
        self.profilId = profilId
        self.id = id
        self.name = name
        self.art = art
        self.plattform = plattform
        self.status = status
        self.verbunden = verbunden
        self.zuletztVerbunden = zuletztVerbunden
        self.steuerbar = steuerbar
        self.faehigkeiten = faehigkeiten
        self.zustand = zustand
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case id, name, art, plattform, status, verbunden, zuletztVerbunden = "zuletzt_verbunden", steuerbar, faehigkeiten, zustand
        case profilId = "profil_id"
    }
}

/// `PATCH /geraete/{id}`.
public struct GeraetAenderung: Codable, Sendable, Equatable {
    public var name: String?
    public var faehigkeiten: Faehigkeiten?
    /// Aktives Profil waehlen (Recht `steuern`); mit `pin`, wenn das Profil eine hat.
    public var profilId: String?
    public var pin: String?

    public init(name: String? = nil, faehigkeiten: Faehigkeiten? = nil, profilId: String? = nil, pin: String? = nil) {
        self.name = name
        self.faehigkeiten = faehigkeiten
        self.profilId = profilId
        self.pin = pin
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case name, faehigkeiten, profilId = "profil_id", pin }
}

public struct Wiedergabezustand: Codable, Sendable, Equatable {
    public var status: WiedergabeStatus
    public var titelId: String?
    public var dateiId: String?
    public var position: Double?
    public var dauer: Double?
    public var audioSpur: Int?
    public var untertitelSpur: Int?
    /// Bei Status `fehler`.
    public var meldung: String?
    /// 0...1
    public var lautstaerke: Double?
    public var zeit: Zeitpunkt

    public init(status: WiedergabeStatus, titelId: String? = nil, dateiId: String? = nil, position: Double? = nil,
                dauer: Double? = nil, audioSpur: Int? = nil, untertitelSpur: Int? = nil, meldung: String? = nil,
                lautstaerke: Double? = nil, zeit: Zeitpunkt) {
        self.status = status
        self.titelId = titelId
        self.dateiId = dateiId
        self.position = position
        self.dauer = dauer
        self.audioSpur = audioSpur
        self.untertitelSpur = untertitelSpur
        self.meldung = meldung
        self.lautstaerke = lautstaerke
        self.zeit = zeit
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case status, titelId = "titel_id", dateiId = "datei_id", position, dauer, audioSpur = "audio_spur"
        case untertitelSpur = "untertitel_spur", meldung, lautstaerke, zeit
    }
}

/// `POST /geraete/{id}/wiedergabe`.
public struct WiedergabeStart: Codable, Sendable, Equatable {
    public var titelId: String
    /// Bestimmte Fassung, sonst handelt das Geraet selbst aus.
    public var dateiId: String?
    /// Sekunden; `nil` = gespeicherter Fortschritt, `0` = von vorn.
    public var position: Double?
    public var audioSpur: Int?
    public var audioSprache: String?
    public var untertitelSpur: Int?
    public var untertitelSprache: String?

    public init(titelId: String, dateiId: String? = nil, position: Double? = nil, audioSpur: Int? = nil,
                audioSprache: String? = nil, untertitelSpur: Int? = nil, untertitelSprache: String? = nil) {
        self.titelId = titelId
        self.dateiId = dateiId
        self.position = position
        self.audioSpur = audioSpur
        self.audioSprache = audioSprache
        self.untertitelSpur = untertitelSpur
        self.untertitelSprache = untertitelSprache
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case titelId = "titel_id", dateiId = "datei_id", position, audioSpur = "audio_spur", audioSprache = "audio_sprache"
        case untertitelSpur = "untertitel_spur", untertitelSprache = "untertitel_sprache"
    }
}

/// `POST /geraete/{id}/befehle`.
public struct Steuerbefehl: Codable, Sendable, Equatable {
    public var befehl: Befehl
    /// Bei `springen`: Ziel in Sekunden.
    public var position: Double?
    /// Bei `relativ`: vor (+) oder zurueck (-).
    public var sekunden: Double?
    /// Bei `kapitel`: Nummer.
    public var kapitel: Int?
    /// Bei `audio_spur` und `untertitel`; bei `untertitel` ohne Spur: aus.
    public var spur: Int?
    /// Bei `lautstaerke`: 0...1.
    public var wert: Double?

    public init(befehl: Befehl, position: Double? = nil, sekunden: Double? = nil, kapitel: Int? = nil, spur: Int? = nil,
                wert: Double? = nil) {
        self.befehl = befehl
        self.position = position
        self.sekunden = sekunden
        self.kapitel = kapitel
        self.spur = spur
        self.wert = wert
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case befehl, position, sekunden, kapitel, spur, wert }
}

public struct BefehlQuittung: Codable, Sendable, Equatable {
    public var befehlId: String
    public var geraetId: String
    public var zugestelltAm: Zeitpunkt

    public init(befehlId: String, geraetId: String, zugestelltAm: Zeitpunkt) {
        self.befehlId = befehlId
        self.geraetId = geraetId
        self.zugestelltAm = zugestelltAm
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case befehlId = "befehl_id", geraetId = "geraet_id", zugestelltAm = "zugestellt_am" }
}

/// Wiedergabestand eines Titels je Profil, geraeteuebergreifend.
public struct Fortschritt: Codable, Sendable, Equatable {
    public var titelId: String
    public var dateiId: String?
    public var position: Double
    public var dauer: Double?
    public var gesehen: Bool
    public var geaendertAm: Zeitpunkt
    public var geraetId: String?
    /// Profil, dem der Stand gehoert (im Ereignis `fortschritt.geaendert` zum Filtern).
    public var profilId: String?

    public init(titelId: String, dateiId: String? = nil, position: Double, dauer: Double? = nil, gesehen: Bool,
                geaendertAm: Zeitpunkt, geraetId: String? = nil, profilId: String? = nil) {
        self.profilId = profilId
        self.titelId = titelId
        self.dateiId = dateiId
        self.position = position
        self.dauer = dauer
        self.gesehen = gesehen
        self.geaendertAm = geaendertAm
        self.geraetId = geraetId
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case titelId = "titel_id", dateiId = "datei_id", position, dauer, gesehen, geaendertAm = "geaendert_am"
        case geraetId = "geraet_id", profilId = "profil_id"
    }
}

/// `PUT /fortschritt/{titel_id}`.
public struct FortschrittMeldung: Codable, Sendable, Equatable {
    public var position: Double
    public var dauer: Double?
    public var dateiId: String?
    public var gesehen: Bool?
    /// Zeitpunkt am Client.
    public var geaendertAm: Zeitpunkt

    public init(position: Double, dauer: Double? = nil, dateiId: String? = nil, gesehen: Bool? = nil, geaendertAm: Zeitpunkt) {
        self.position = position
        self.dauer = dauer
        self.dateiId = dateiId
        self.gesehen = gesehen
        self.geaendertAm = geaendertAm
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case position, dauer, dateiId = "datei_id", gesehen, geaendertAm = "geaendert_am" }
}

/// Ton- und Untertitel-Versatz einer Fassung (`GET`/`PUT /dateien/{datei_id}/versatz`), je Profil wie
/// der Fortschritt. Positiv: Ton bzw. Untertitel spaeter, negativ: frueher.
/// Nie gesetzt: beide 0, ohne `geaendert_am`.
public struct Versatz: Codable, Sendable, Equatable {
    /// Grenze fuer `ton_ms` und `untertitel_ms` (plus/minus).
    public static let grenzeMs = 5000

    public var dateiId: String
    public var tonMs: Int
    public var untertitelMs: Int
    /// Zeitpunkt der letzten Aenderung (Server); `nil`, wenn nie gesetzt.
    public var geaendertAm: Zeitpunkt?
    /// Geraet, das zuletzt gesetzt hat (Geraete-Token), sonst `nil`.
    public var geraetId: String?
    /// Profil, dem der Wert gehoert.
    public var profilId: String?

    public init(dateiId: String, tonMs: Int = 0, untertitelMs: Int = 0, geaendertAm: Zeitpunkt? = nil, geraetId: String? = nil, profilId: String? = nil) {
        self.profilId = profilId
        self.dateiId = dateiId
        self.tonMs = tonMs
        self.untertitelMs = untertitelMs
        self.geaendertAm = geaendertAm
        self.geraetId = geraetId
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case dateiId = "datei_id", tonMs = "ton_ms", untertitelMs = "untertitel_ms", geaendertAm = "geaendert_am", geraetId = "geraet_id"
        case profilId = "profil_id"
    }
}

/// `PUT /dateien/{datei_id}/versatz`. Ein fehlendes Feld behaelt den gespeicherten Wert.
public struct VersatzMeldung: Codable, Sendable, Equatable {
    public var tonMs: Int?
    public var untertitelMs: Int?

    public init(tonMs: Int? = nil, untertitelMs: Int? = nil) {
        self.tonMs = tonMs
        self.untertitelMs = untertitelMs
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case tonMs = "ton_ms", untertitelMs = "untertitel_ms" }
}

/// `POST /wiedergabe/aushandeln`.
public struct AushandelnAnfrage: Codable, Sendable, Equatable {
    public var titelId: String
    public var geraetId: String?
    public var faehigkeiten: Faehigkeiten
    /// Bevorzugte Tonsprachen, wichtigste zuerst.
    public var sprachen: [String]?
    /// z. B. `zuhause`, `unterwegs`.
    public var standort: String?
    /// Gewuenschte Bildrate; fehlt sie, gilt bei `bildrate_glaettung: vorab` `bildrate_max`.
    public var bildrate: Double?

    public init(titelId: String, geraetId: String? = nil, faehigkeiten: Faehigkeiten, sprachen: [String]? = nil,
                standort: String? = nil, bildrate: Double? = nil) {
        self.titelId = titelId
        self.geraetId = geraetId
        self.faehigkeiten = faehigkeiten
        self.sprachen = sprachen
        self.standort = standort
        self.bildrate = bildrate
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case titelId = "titel_id", geraetId = "geraet_id", faehigkeiten, sprachen, standort, bildrate
    }
}

public struct AushandelnAntwort: Codable, Sendable, Equatable {
    public struct Ablehnung: Codable, Sendable, Equatable {
        public var dateiId: String
        public var gruende: [Grund]

        public init(dateiId: String, gruende: [Grund]) {
            self.dateiId = dateiId
            self.gruende = gruende
        }

        enum CodingKeys: String, CodingKey, CaseIterable { case dateiId = "datei_id", gruende }
    }

    /// Wenn nichts oder nur Eingeschraenktes passt.
    public struct Vorschlag: Codable, Sendable, Equatable {
        public var aktion: VorschlagAktion
        public var text: String
        public var textCode: String?
        public var textWerte: [String: JSONWert]?
        public var auftrag: AuftragAnlage?

        public init(aktion: VorschlagAktion, text: String, auftrag: AuftragAnlage? = nil, textCode: String? = nil,
                    textWerte: [String: JSONWert]? = nil) {
            self.aktion = aktion
            self.text = text
            self.auftrag = auftrag
            self.textCode = textCode
            self.textWerte = textWerte
        }

        public init(aktion: VorschlagAktion, _ m: Meldung, auftrag: AuftragAnlage? = nil) {
            self.init(aktion: aktion, text: m.text, auftrag: auftrag, textCode: m.code, textWerte: m.werteOderNil)
        }

        enum CodingKeys: String, CodingKey, CaseIterable { case aktion, text, textCode = "text_code", textWerte = "text_werte", auftrag }
    }

    public var titelId: String
    /// Bestes Angebot zuerst.
    public var angebote: [Angebot]
    public var abgelehnt: [Ablehnung]
    public var vorschlag: Vorschlag?

    public init(titelId: String, angebote: [Angebot], abgelehnt: [Ablehnung] = [], vorschlag: Vorschlag? = nil) {
        self.titelId = titelId
        self.angebote = angebote
        self.abgelehnt = abgelehnt
        self.vorschlag = vorschlag
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case titelId = "titel_id", angebote, abgelehnt, vorschlag }
}

/// Eine abspielbare Fassung fuer genau diesen Client.
public struct Angebot: Codable, Sendable, Equatable {
    /// Abspielbare Audiospur (Spurnummer, wie der Client sie dekodiert).
    public struct Audio: Codable, Sendable, Equatable {
        public var spur: Int
        public var codec: AudioCodec
        public var sprache: String?
        /// Nur der enthaltene Kern ist abspielbar.
        public var ueberKern: Bool?
        /// Spur aus einer anderen Datei (Original oder Tondatei), gleiche Zeitbasis.
        public var dateiId: String?
        /// Abspiel-URL dieser anderen Datei.
        public var url: String?

        public init(spur: Int, codec: AudioCodec, sprache: String? = nil, ueberKern: Bool? = nil, dateiId: String? = nil,
                    url: String? = nil) {
            self.spur = spur
            self.codec = codec
            self.sprache = sprache
            self.ueberKern = ueberKern
            self.dateiId = dateiId
            self.url = url
        }

        enum CodingKeys: String, CodingKey, CaseIterable {
            case spur, codec, sprache, ueberKern = "ueber_kern", dateiId = "datei_id", url
        }
    }

    public struct Untertitel: Codable, Sendable, Equatable {
        public var spur: Int
        public var sprache: String?
        public var weg: UntertitelWeg
        public var erzwungen: Bool?
        public var sdh: Bool?
        /// Untertiteldatei neben dem Film (Name), wie `UntertitelSpur.datei`; Spurnummer ab 10001.
        public var datei: String?

        public init(spur: Int, sprache: String? = nil, weg: UntertitelWeg, erzwungen: Bool? = nil, sdh: Bool? = nil, datei: String? = nil) {
            self.spur = spur
            self.sprache = sprache
            self.weg = weg
            self.erzwungen = erzwungen
            self.sdh = sdh
            self.datei = datei
        }

        enum CodingKeys: String, CodingKey, CaseIterable { case spur, sprache, weg, erzwungen, sdh, datei }
    }

    public var rang: Int
    public var art: AngebotArt
    public var dateiId: String
    public var speicherortId: String?
    /// Abspiel-URL inkl. `zugang`.
    public var url: String
    public var protokoll: Abspielweg
    public var container: Container?
    public var videoCodec: VideoCodec?
    public var hdrEffektiv: HDR?
    public var audio: [Audio]?
    public var untertitel: [Untertitel]?
    public var bitrate: Int?
    /// Bildrate der Fassung.
    public var bildrate: Double?
    public var eignung: Eignung
    public var einschraenkungen: [Grund]?
    public var playlist: Int?

    public init(rang: Int, art: AngebotArt, dateiId: String, speicherortId: String? = nil, url: String,
                protokoll: Abspielweg, container: Container? = nil, videoCodec: VideoCodec? = nil, hdrEffektiv: HDR? = nil,
                audio: [Audio]? = nil, untertitel: [Untertitel]? = nil, bitrate: Int? = nil, bildrate: Double? = nil,
                eignung: Eignung, einschraenkungen: [Grund]? = nil, playlist: Int? = nil) {
        self.rang = rang
        self.art = art
        self.dateiId = dateiId
        self.speicherortId = speicherortId
        self.url = url
        self.protokoll = protokoll
        self.container = container
        self.videoCodec = videoCodec
        self.hdrEffektiv = hdrEffektiv
        self.audio = audio
        self.untertitel = untertitel
        self.bitrate = bitrate
        self.bildrate = bildrate
        self.eignung = eignung
        self.einschraenkungen = einschraenkungen
        self.playlist = playlist
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case rang, art, dateiId = "datei_id", speicherortId = "speicherort_id", url, protokoll, container
        case videoCodec = "video_codec", hdrEffektiv = "hdr_effektiv", audio, untertitel, bitrate, bildrate, eignung
        case einschraenkungen, playlist
    }
}

/// Grund fuer eine Ablehnung oder Einschraenkung.
public struct Grund: Codable, Sendable, Equatable {
    public var code: Grundcode
    public var text: String
    /// Meldungscode zu `text` (feiner als `code`) und seine Werte (Meldung.swift). Ein `hinweis` der
    /// Regel steht nur in `text`, nicht in den Werten.
    public var textCode: String?
    public var textWerte: [String: JSONWert]?
    /// Index in `faehigkeiten.regeln`, wenn der Grund erst durch diese Regel entsteht.
    public var regel: Int?

    public init(code: Grundcode, text: String, regel: Int? = nil, textCode: String? = nil, textWerte: [String: JSONWert]? = nil) {
        self.code = code
        self.text = text
        self.regel = regel
        self.textCode = textCode
        self.textWerte = textWerte
    }

    public init(code: Grundcode, _ m: Meldung, regel: Int? = nil) {
        self.init(code: code, text: m.text, regel: regel, textCode: m.code, textWerte: m.werteOderNil)
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case code, text, textCode = "text_code", textWerte = "text_werte", regel }
}
