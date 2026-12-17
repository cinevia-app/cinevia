// Offene Aufzaehlungen zu den `enum`-Listen in protokoll/openapi.yaml.
// Der Test `aufzaehlungenVollstaendig` vergleicht `bekannt` mit der Beschreibung.

/// Recht eines Tokens (Schema `Recht`).
public struct Recht: OffeneAufzaehlung {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let lesen: Self = "lesen"
    public static let abspielen: Self = "abspielen"
    public static let steuern: Self = "steuern"
    public static let pflegen: Self = "pflegen"
    public static let umwandeln: Self = "umwandeln"
    public static let verwalten: Self = "verwalten"
    /// Nur `GET /metrics` (Prometheus; Server-Sitzung 24).
    public static let messen: Self = "messen"

    public static let bekannt: [Self] = [.lesen, .abspielen, .steuern, .pflegen, .umwandeln, .verwalten, .messen]
}

/// Optionaler Teil des Protokolls (`ServerAuskunft.erweiterungen`).
public struct Erweiterung: OffeneAufzaehlung {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let hlsRemux: Self = "hls_remux"
    public static let abbildInhalt: Self = "abbild_inhalt"
    public static let untertitelBilder: Self = "untertitel_bilder"
    public static let untertitelWebvttOcr: Self = "untertitel_webvtt_ocr"
    public static let foederation: Self = "foederation"
    public static let umwandler: Self = "umwandler"
    public static let mcp: Self = "mcp"
    public static let dlna: Self = "dlna"

    // Seit 0.2.0 hinzugekommene Operationen und Felder (Server-Sitzung 38, Checkliste 1.0.0 Abschnitt 4): steht der
    // Name hier, kann der Server sie; ein Client muss nicht auf `404` raten.
    /// `GET /quellen/{id}/befunde`.
    public static let befunde: Self = "befunde"
    /// `GET /aktualisierung`, `POST /aktualisierung/pruefen`, `POST /aktualisierung/einspielen`.
    public static let aktualisierung: Self = "aktualisierung"
    /// `POST /quellen`, `DELETE /quellen/{id}` ohne Neustart.
    public static let quellenLaufzeit: Self = "quellen_laufzeit"
    /// `POST /einrichtung`, `GET /einrichtung/laufwerke`, Feld `einrichtung` in `/server` und `/gesundheit`.
    public static let einrichtung: Self = "einrichtung"
    /// Feld `technik.playlist.winkel` (Blickwinkel von Blu-ray und DVD).
    public static let winkel: Self = "winkel"
    /// Feld `treffer_grund` in der Suche.
    public static let trefferGrund: Self = "treffer_grund"
    /// `GET /gesundheit` ohne Token.
    public static let gesundheit: Self = "gesundheit"
    /// `GET /metrics` (Recht `messen`).
    public static let metriken: Self = "metriken"
    /// `GET /pairing` (wartende Kopplungen mit Code, Recht `verwalten`).
    public static let pairingWartend: Self = "pairing_wartend"
    /// Ereignis `server.neustart_angekuendigt`, `trotz_stream` und Schritt `warten` beim Einspielen (Server-Sitzung 42).
    public static let neustartAnkuendigung: Self = "neustart_ankuendigung"
    /// HLS-Remux auch fuer Blu-ray- und UHD-Abbilder neben `abbild_inhalt`: das Aushandeln bietet fuer eine Fassung in
    /// `.iso`/`.img` zusaetzlich `art: remux`, wenn der Client HLS kann (Auftrag Server 69).
    public static let hlsAbbild: Self = "hls_abbild"
    /// Begleitton (Auftrag Server 70): Tonspuren aus einer Tondatei des Umwandlers (`technik.audio[].datei_id`,
    /// `Angebot.audio[].datei_id`/`url`, HLS-Renditions `a2000n`), `faehigkeiten.audio_eingeschraenkt`.
    public static let begleitton: Self = "begleitton"
    /// Freigabe am Server (`POST /pairing/{id}/freigeben`, Felder `kennung`, `freigegeben`, `code` in `PairingVorgang`;
    /// Server-Sitzung 86): ein Geraet fragt `GET /pairing/{id}` ab und bestaetigt selbst, sobald `code` da ist.
    public static let pairingFreigabe: Self = "pairing_freigabe"

    public static let bekannt: [Self] = [.hlsRemux, .abbildInhalt, .untertitelBilder, .untertitelWebvttOcr, .foederation, .umwandler, .mcp, .dlna,
                                         .befunde, .aktualisierung, .quellenLaufzeit, .einrichtung, .winkel, .trefferGrund,
                                         .gesundheit, .metriken, .pairingWartend, .neustartAnkuendigung, .hlsAbbild, .begleitton, .pairingFreigabe]
    /// Was `filmhort-server` ab 0.3.0 neben den Grundteilen meldet (seit 0.2.0 hinzugekommen).
    public static let seit020: [Self] = [.befunde, .aktualisierung, .quellenLaufzeit, .einrichtung, .winkel, .trefferGrund,
                                         .gesundheit, .metriken, .pairingWartend, .neustartAnkuendigung, .hlsAbbild, .begleitton, .pairingFreigabe]
}

/// `PairingVorgang.status`.
public struct PairingStatus: OffeneAufzaehlung {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let wartet: Self = "wartet"
    public static let gekoppelt: Self = "gekoppelt"
    public static let abgelaufen: Self = "abgelaufen"
    public static let verworfen: Self = "verworfen"

    public static let bekannt: [Self] = [.wartet, .gekoppelt, .abgelaufen, .verworfen]
}

/// Status der Identitaet eines Titels.
public struct Zuordnungsstatus: OffeneAufzaehlung {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let bestaetigt: Self = "bestaetigt"
    public static let vorschlag: Self = "vorschlag"
    public static let offen: Self = "offen"

    public static let bekannt: [Self] = [.bestaetigt, .vorschlag, .offen]
}

/// Film, Serienfolge oder Extra.
public struct TitelArt: OffeneAufzaehlung {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let film: Self = "film"
    public static let folge: Self = "folge"
    public static let extra: Self = "extra"

    public static let bekannt: [Self] = [.film, .folge, .extra]
}

/// Stufe, aus der eine Identitaet oder ein Beleg stammt (`Identitaet.herkunft`, `Beleg.quelle`).
public struct Herkunft: OffeneAufzaehlung {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let bestand: Self = "bestand"
    public static let sidecar: Self = "sidecar"
    public static let disc: Self = "disc"
    public static let tmdb: Self = "tmdb"
    public static let wikidata: Self = "wikidata"
    public static let nfo: Self = "nfo"
    public static let dateiname: Self = "dateiname"
    public static let nutzer: Self = "nutzer"

    public static let bekannt: [Self] = [.bestand, .sidecar, .disc, .tmdb, .wikidata, .nfo, .dateiname, .nutzer]
}

/// Was ein Beleg vergleicht (`Beleg.feld`).
public struct BelegFeld: OffeneAufzaehlung {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let titel: Self = "titel"
    public static let jahr: Self = "jahr"
    public static let laufzeit: Self = "laufzeit"
    public static let regie: Self = "regie"
    public static let poster: Self = "poster"
    public static let discTitel: Self = "disc_titel"
    public static let discId: Self = "disc_id"
    public static let folge: Self = "folge"
    /// Notiz aus `PUT /titel/{id}/identitaet` (Quelle `nutzer`).
    public static let notiz: Self = "notiz"

    public static let bekannt: [Self] = [.titel, .jahr, .laufzeit, .regie, .poster, .discTitel, .discId, .folge, .notiz]
}

/// Art einer Datei.
public struct DateiArt: OffeneAufzaehlung {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let mkv: Self = "mkv"
    public static let iso: Self = "iso"
    public static let img: Self = "img"
    public static let bdmvOrdner: Self = "bdmv_ordner"
    public static let videoTsOrdner: Self = "video_ts_ordner"
    public static let mp4: Self = "mp4"
    public static let m2ts: Self = "m2ts"

    public static let mka: Self = "mka"

    public static let bekannt: [Self] = [.mkv, .iso, .img, .bdmvOrdner, .videoTsOrdner, .mp4, .m2ts, .mka]
}

/// Grobe Art einer Datei nach ihrer Endung (`GET /quellen/{id}/inhalt`); `DateiArt` ist die Container-Art einer Fassung.
public struct Medienart: OffeneAufzaehlung {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let video: Self = "video"
    public static let abbild: Self = "abbild"
    public static let ton: Self = "ton"
    public static let untertitel: Self = "untertitel"
    public static let sonstige: Self = "sonstige"

    public static let bekannt: [Self] = [.video, .abbild, .ton, .untertitel, .sonstige]
}

/// `Datei.rolle`.
public struct DateiRolle: OffeneAufzaehlung {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let original: Self = "original"
    public static let umwandlung: Self = "umwandlung"
    /// Tondatei des Begleittons (Auftrag Server 70): nur Ton, gehoert zu `abgeleitet_von`, erscheint nie als eigene Fassung
    /// in `/titel/{id}/fassungen`, sondern nur ueber `technik.audio[].datei_id` der Fassung.
    public static let begleitton: Self = "begleitton"

    public static let bekannt: [Self] = [.original, .umwandlung, .begleitton]
}

/// Container eines Stroms.
public struct Container: OffeneAufzaehlung {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let mkv: Self = "mkv"
    public static let m2ts: Self = "m2ts"
    public static let mpegPs: Self = "mpeg_ps"
    public static let iso: Self = "iso"
    public static let img: Self = "img"
    public static let mp4: Self = "mp4"
    public static let hls: Self = "hls"
    /// Reine Tondatei (Matroska ohne Bild): Begleitton, Auftrag Server 70.
    public static let mka: Self = "mka"

    public static let bekannt: [Self] = [.mkv, .m2ts, .mpegPs, .iso, .img, .mp4, .hls, .mka]
}

/// Videocodec.
public struct VideoCodec: OffeneAufzaehlung {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let hevc: Self = "hevc"
    public static let h264: Self = "h264"
    public static let mpeg2: Self = "mpeg2"
    public static let vc1: Self = "vc1"
    public static let av1: Self = "av1"

    public static let bekannt: [Self] = [.hevc, .h264, .mpeg2, .vc1, .av1]
}

/// HDR-Format.
public struct HDR: OffeneAufzaehlung {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let sdr: Self = "sdr"
    public static let hdr10: Self = "hdr10"
    public static let hdr10plus: Self = "hdr10plus"
    public static let hlg: Self = "hlg"
    public static let dv5: Self = "dv5"
    public static let dv7: Self = "dv7"
    public static let dv8: Self = "dv8"

    public static let bekannt: [Self] = [.sdr, .hdr10, .hdr10plus, .hlg, .dv5, .dv7, .dv8]
}

/// Audiocodec.
public struct AudioCodec: OffeneAufzaehlung {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let ac3: Self = "ac3"
    public static let eac3: Self = "eac3"
    public static let dts: Self = "dts"
    public static let dtshd: Self = "dtshd"
    public static let truehd: Self = "truehd"
    public static let pcm: Self = "pcm"
    public static let aac: Self = "aac"
    public static let mp2: Self = "mp2"
    public static let flac: Self = "flac"
    public static let alac: Self = "alac"
    public static let opus: Self = "opus"

    public static let bekannt: [Self] = [.ac3, .eac3, .dts, .dtshd, .truehd, .pcm, .aac, .mp2, .flac, .alac, .opus]
}

/// Format einer Untertitelspur.
public struct UntertitelFormat: OffeneAufzaehlung {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let pgs: Self = "pgs"
    public static let vobsub: Self = "vobsub"
    public static let webvtt: Self = "webvtt"
    public static let srt: Self = "srt"
    public static let ass: Self = "ass"
    public static let tx3g: Self = "tx3g"

    public static let bekannt: [Self] = [.pgs, .vobsub, .webvtt, .srt, .ass, .tx3g]
}

/// Was `/untertitel/{spur}` fuer eine Spur liefert (`UntertitelSpur.angeboten`).
public struct UntertitelAusgabe: OffeneAufzaehlung {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let webvtt: Self = "webvtt"
    public static let bilder: Self = "bilder"
    public static let roh: Self = "roh"

    public static let bekannt: [Self] = [.webvtt, .bilder, .roh]
}

/// `Quelle.art`.
public struct QuellenArt: OffeneAufzaehlung {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let lokal: Self = "lokal"
    public static let nfsMount: Self = "nfs_mount"
    public static let smbMount: Self = "smb_mount"
    public static let serverFoederation: Self = "server_foederation"

    public static let bekannt: [Self] = [.lokal, .nfsMount, .smbMount, .serverFoederation]
}

/// Worauf ein Link in einer Quelle zeigt (`Quellenlink.art`).
public struct QuellenlinkArt: OffeneAufzaehlung {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let ordner: Self = "ordner"
    public static let datei: Self = "datei"

    public static let bekannt: [Self] = [.ordner, .datei]
}

/// Warum der Server einem Link in einer Quelle nicht folgt (`Quellenlink.grund`).
public struct QuellenlinkGrund: OffeneAufzaehlung {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    /// Ziel ausserhalb aller Quellen, und Links nach aussen sind abgeschaltet.
    public static let ausserhalb: Self = "ausserhalb"
    /// Ziel ist das Datenverzeichnis des Servers oder ein Systemordner.
    public static let gesperrt: Self = "gesperrt"
    /// Der Link gehoert weder root noch dem Benutzer des Servers noch dem Eigentuemer des Quellordners.
    public static let fremderEigentuemer: Self = "fremder_eigentuemer"
    /// Ziel ist der Ordner selbst oder einer darueber.
    public static let schleife: Self = "schleife"
    /// Das Ziel ist gerade nicht da; die Dateien dahinter bleiben im Katalog.
    public static let zielFehlt: Self = "ziel_fehlt"

    public static let bekannt: [Self] = [.ausserhalb, .gesperrt, .fremderEigentuemer, .schleife, .zielFehlt]
}

/// Art eines Geraets.
public struct GeraetArt: OffeneAufzaehlung {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let tv: Self = "tv"
    public static let telefon: Self = "telefon"
    public static let tablet: Self = "tablet"
    public static let rechner: Self = "rechner"
    public static let web: Self = "web"
    public static let skript: Self = "skript"

    public static let bekannt: [Self] = [.tv, .telefon, .tablet, .rechner, .web, .skript]
}

/// `Geraet.status`.
public struct GeraetStatus: OffeneAufzaehlung {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let gekoppelt: Self = "gekoppelt"
    public static let entkoppelt: Self = "entkoppelt"

    public static let bekannt: [Self] = [.gekoppelt, .entkoppelt]
}

/// `Wiedergabezustand.status`.
public struct WiedergabeStatus: OffeneAufzaehlung {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let leer: Self = "leer"
    public static let laedt: Self = "laedt"
    public static let spielt: Self = "spielt"
    public static let pausiert: Self = "pausiert"
    public static let beendet: Self = "beendet"
    public static let fehler: Self = "fehler"

    public static let bekannt: [Self] = [.leer, .laedt, .spielt, .pausiert, .beendet, .fehler]
}

/// `Steuerbefehl.befehl`.
public struct Befehl: OffeneAufzaehlung {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let pause: Self = "pause"
    public static let weiter: Self = "weiter"
    public static let stopp: Self = "stopp"
    public static let springen: Self = "springen"
    public static let relativ: Self = "relativ"
    public static let kapitel: Self = "kapitel"
    public static let audioSpur: Self = "audio_spur"
    public static let untertitel: Self = "untertitel"
    public static let lautstaerke: Self = "lautstaerke"

    public static let bekannt: [Self] = [.pause, .weiter, .stopp, .springen, .relativ, .kapitel, .audioSpur, .untertitel, .lautstaerke]
}

/// `AushandelnAntwort.vorschlag.aktion`.
public struct VorschlagAktion: OffeneAufzaehlung {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let umwandlungAnfordern: Self = "umwandlung_anfordern"
    public static let quellePruefen: Self = "quelle_pruefen"

    public static let glaettenAnfordern: Self = "glaetten_anfordern"

    public static let bekannt: [Self] = [.umwandlungAnfordern, .glaettenAnfordern, .quellePruefen]
}

/// `Angebot.art`.
public struct AngebotArt: OffeneAufzaehlung {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let original: Self = "original"
    public static let abbildInhalt: Self = "abbild_inhalt"
    public static let remux: Self = "remux"
    public static let umwandlung: Self = "umwandlung"

    public static let bekannt: [Self] = [.original, .abbildInhalt, .remux, .umwandlung]
}

/// `Angebot.protokoll`: Range auf die Datei oder HLS.
public struct Abspielweg: OffeneAufzaehlung {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let range: Self = "range"
    public static let hls: Self = "hls"

    public static let bekannt: [Self] = [.range, .hls]
}

/// Wie ein Untertitel zum Client kommt (`Angebot.untertitel[].weg`).
public struct UntertitelWeg: OffeneAufzaehlung {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let eingebettet: Self = "eingebettet"
    public static let webvtt: Self = "webvtt"
    public static let bilder: Self = "bilder"
    /// Untertiteldatei im Original ueber `/untertitel/{spur}?format=roh` (SRT, ASS/SSA), seit Server-Sitzung 40.
    public static let datei: Self = "datei"

    public static let bekannt: [Self] = [.eingebettet, .webvtt, .bilder, .datei]
}

/// `Angebot.eignung`.
public struct Eignung: OffeneAufzaehlung {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let voll: Self = "voll"
    public static let eingeschraenkt: Self = "eingeschraenkt"

    public static let bekannt: [Self] = [.voll, .eingeschraenkt]
}

/// Art eines Auftrags.
public struct AuftragArt: OffeneAufzaehlung {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let scan: Self = "scan"
    public static let `import`: Self = "import"
    public static let anreicherung: Self = "anreicherung"
    public static let umwandlung: Self = "umwandlung"
    public static let pruefsumme: Self = "pruefsumme"

    public static let glaetten: Self = "glaetten"
    public static let tonUmwandeln: Self = "ton_umwandeln"
    /// Video einer DVD (MPEG-2) nach H.264 umwandeln (Server-Sitzung 15, docs/umwandler.md 9).
    public static let videoUmwandeln: Self = "video_umwandeln"
    /// Ein Bild bei 10 % der Laufzeit eines DVD-Titels (600 px breit, JPEG) als Poster-Rueckfall, wenn
    /// Wikidata/TMDB keins haben (Server-Sitzung 22, docs/umwandler.md 10).
    public static let vorschaubild: Self = "vorschaubild"
    /// Bildspur (PGS, VobSub) per OCR als WebVTT-Entwurf (Server-Sitzung 34, docs/umwandler.md 11). Nur
    /// beschrieben: der Server nimmt die Art noch nicht an, der Umwandler kennt sie noch nicht.
    public static let untertitelErkennen: Self = "untertitel_erkennen"
    /// Standbild aus der eigenen Fassung als Hintergrund (Querformat, hoechstens 1920 breit, JPEG), wenn der Abgleich
    /// keinen hat (Server-Sitzung 73, docs/umwandler.md 12). Der Server legt es nachts selbst an.
    public static let hintergrundbild: Self = "hintergrundbild"

    public static let bekannt: [Self] = [.scan, .`import`, .anreicherung, .umwandlung, .glaetten, .tonUmwandeln, .videoUmwandeln, .vorschaubild, .pruefsumme,
                                         .untertitelErkennen, .hintergrundbild]
}

/// Status eines Auftrags.
public struct AuftragStatus: OffeneAufzaehlung {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let wartet: Self = "wartet"
    public static let laeuft: Self = "laeuft"
    public static let fertig: Self = "fertig"
    public static let fehler: Self = "fehler"
    public static let abgebrochen: Self = "abgebrochen"

    public static let bekannt: [Self] = [.wartet, .laeuft, .fertig, .fehler, .abgebrochen]
}

/// `TitelKurz.umwandlung` und Filter `umwandlung` von `GET /titel` (Server-Sitzung 16): Stand der
/// Umwandlung einer DVD-Fassung nach H.264 (`video_umwandeln`). Ohne Wert hat der Titel keine DVD-Fassung.
public struct Umwandlungsstand: OffeneAufzaehlung {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    /// DVD-Fassung mit MPEG-2, noch nicht umgewandelt und kein offener Auftrag.
    public static let moeglich: Self = "moeglich"
    /// Ein Auftrag `video_umwandeln` wartet.
    public static let wartet: Self = "wartet"
    /// Ein Auftrag `video_umwandeln` laeuft.
    public static let laeuft: Self = "laeuft"
    /// Eine Fassung `umgewandelt` (H.264) liegt vor.
    public static let fertig: Self = "fertig"

    public static let bekannt: [Self] = [.moeglich, .wartet, .laeuft, .fertig]
}

/// `Ereignis.typ`.
public struct Ereignistyp: OffeneAufzaehlung {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let scanBegonnen: Self = "scan.begonnen"
    public static let scanFortschritt: Self = "scan.fortschritt"
    public static let scanBeendet: Self = "scan.beendet"
    public static let titelNeu: Self = "titel.neu"
    public static let titelGeaendert: Self = "titel.geaendert"
    public static let titelEntfernt: Self = "titel.entfernt"
    public static let zuordnungGeaendert: Self = "zuordnung.geaendert"
    public static let quelleErreichbar: Self = "quelle.erreichbar"
    public static let quelleNichtErreichbar: Self = "quelle.nicht_erreichbar"
    public static let geraetVerbunden: Self = "geraet.verbunden"
    public static let geraetGetrennt: Self = "geraet.getrennt"
    public static let geraetBefehl: Self = "geraet.befehl"
    public static let wiedergabeZustand: Self = "wiedergabe.zustand"
    public static let fortschrittGeaendert: Self = "fortschritt.geaendert"
    public static let versatzGeaendert: Self = "versatz.geaendert"
    public static let listeGeaendert: Self = "liste.geaendert"
    public static let profilGeaendert: Self = "profil.geaendert"
    public static let auftragGeaendert: Self = "auftrag.geaendert"
    public static let stromLuecke: Self = "strom.luecke"

    public static let auftragFertig: Self = "auftrag.fertig"
    /// Selbstaktualisierung: neue Fassung, Fortgang, Ende (Server-Sitzung 32); nur an `verwalten`.
    public static let aktualisierungGeaendert: Self = "aktualisierung.geaendert"
    /// Der Server startet in `sekunden` neu (`NeustartAnkuendigung`, Server-Sitzung 42); an alle Stroeme.
    public static let serverNeustartAngekuendigt: Self = "server.neustart_angekuendigt"
    /// Der angekuendigte Neustart kommt nicht (das Einspielen ist gescheitert): `{grund}`.
    public static let serverNeustartAbgesagt: Self = "server.neustart_abgesagt"

    public static let bekannt: [Self] = [.scanBegonnen, .scanFortschritt, .scanBeendet, .titelNeu, .titelGeaendert, .titelEntfernt, .zuordnungGeaendert, .quelleErreichbar, .quelleNichtErreichbar, .geraetVerbunden, .geraetGetrennt, .geraetBefehl, .wiedergabeZustand, .fortschrittGeaendert, .versatzGeaendert, .listeGeaendert, .profilGeaendert, .auftragGeaendert, .auftragFertig, .stromLuecke, .aktualisierungGeaendert, .serverNeustartAngekuendigt, .serverNeustartAbgesagt]
}

/// Stabiler Code in `Fehler.code` (Liste der Beispiele in openapi.yaml; der Server darf weitere senden).
public struct Fehlercode: OffeneAufzaehlung {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let ungueltigeAnfrage: Self = "ungueltige_anfrage"
    public static let nichtAngemeldet: Self = "nicht_angemeldet"
    public static let originAbgelehnt: Self = "origin_abgelehnt"
    public static let rechtFehlt: Self = "recht_fehlt"
    public static let nichtGefunden: Self = "nicht_gefunden"
    public static let titelGesperrt: Self = "titel_gesperrt"
    public static let etagVeraltet: Self = "etag_veraltet"
    public static let geraetNichtErreichbar: Self = "geraet_nicht_erreichbar"
    public static let quelleNichtErreichbar: Self = "quelle_nicht_erreichbar"
    public static let scanLaeuft: Self = "scan_laeuft"
    public static let fortschrittVeraltet: Self = "fortschritt_veraltet"
    public static let pairingAbgelaufen: Self = "pairing_abgelaufen"
    public static let codeFalsch: Self = "code_falsch"
    public static let nichtUnterstuetzt: Self = "nicht_unterstuetzt"
    public static let formatNichtVerfuegbar: Self = "format_nicht_verfuegbar"
    /// Bilduntertitel aus dem Strom (Abbild, M2TS, MPEG-PS) werden noch gelesen (503, `Retry-After`).
    public static let untertitelWirdGelesen: Self = "untertitel_wird_gelesen"
    public static let methodeNichtErlaubt: Self = "methode_nicht_erlaubt"
    public static let bereichUnerfuellbar: Self = "bereich_unerfuellbar"
    public static let dateiNichtLesbar: Self = "datei_nicht_lesbar"
    /// Datei fehlt an ihrem Pfad, das Einlesen nach einer Aenderung im Ordner steht aus (503, `Retry-After`): vielleicht nur verschoben.
    public static let dateiInBewegung: Self = "datei_in_bewegung"
    public static let zuVieleAnfragen: Self = "zu_viele_anfragen"
    public static let intern: Self = "intern"

    public static let fassungVorhanden: Self = "fassung_vorhanden"
    /// Auftrag ist nicht (mehr) an diesen Umwandler vergeben.
    public static let auftragNichtZugeteilt: Self = "auftrag_nicht_zugeteilt"
    /// Auftrag wurde dem Umwandler entzogen, weil er den Empfang nicht rechtzeitig bestaetigt hat (`empfang_bestaetigen`,
    /// Server-Sitzung 52); er soll nicht weiterarbeiten, der Auftrag wird neu vergeben.
    public static let auftragNeuVergeben: Self = "auftrag_neu_vergeben"
    /// Auftrag ist `fertig`, `fehler` oder `abgebrochen`.
    public static let auftragBeendet: Self = "auftrag_beendet"
    /// `POST /auftraege/{id}/wiederholen` bei `wartet`, `laeuft` oder `fertig` (409).
    public static let auftragNichtWiederholbar: Self = "auftrag_nicht_wiederholbar"
    /// `POST /einrichtung`, wenn es schon ein Token mit `verwalten` gibt (409, Server-Sitzung 31).
    public static let schonEingerichtet: Self = "schon_eingerichtet"
    /// `POST /einrichtung` von ausserhalb des eigenen Netzes (403).
    public static let nurLokalesNetz: Self = "nur_lokales_netz"
    /// `POST /aktualisierung/einspielen`: diese Fassung wird nicht angeboten (409, Server-Sitzung 32).
    public static let keineAktualisierung: Self = "keine_aktualisierung"
    /// `POST /aktualisierung/einspielen` waehrend eines Laufs (409).
    public static let aktualisierungLaeuft: Self = "aktualisierung_laeuft"
    /// `POST /aktualisierung/einspielen` ohne `trotz_stream`: es wurde schon vergeblich auf das Ende der Streams
    /// gewartet, und es laeuft noch einer (409, Server-Sitzung 42).
    public static let streamLaeuft: Self = "stream_laeuft"
    /// `GET /aktualisierung/kanal/zertifikat`, `PUT .../vertrauen`: Kanal nicht erreichbar (502, Server-Sitzung 53).
    public static let kanalNichtErreichbar: Self = "kanal_nicht_erreichbar"
    /// Kanal mit `http://`: kein Zertifikat (409).
    public static let kanalOhneTls: Self = "kanal_ohne_tls"
    /// Vertrauen in den Kanal steht in der Konfiguration (409).
    public static let kanalVertrauenKonfiguration: Self = "kanal_vertrauen_konfiguration"
    /// Der Kanal zeigt jetzt einen anderen Schluessel als den bestaetigten (409, nichts gespeichert).
    public static let kanalFingerabdruckPasstNicht: Self = "kanal_fingerabdruck_passt_nicht"
    /// `POST /quellen`: Ordner liegt in einer Quelle oder enthaelt eine (409).
    public static let quelleUeberschneidung: Self = "quelle_ueberschneidung"
    /// `DELETE /quellen/{id}` fuer eine Quelle aus der Konfiguration (409).
    public static let quelleFest: Self = "quelle_fest"
    /// `POST /pruefen/gleiche-filme`: Jahr, TMDB- oder Wikidata-ID widersprechen sich, oder kein Film.
    public static let nichtVertraeglich: Self = "nicht_vertraeglich"
    /// `POST /ich/erneuern` mit einem Token, das schon erneuert wurde (409).
    public static let tokenErneuert: Self = "token_erneuert"
    /// Titel oder Stream ueber der Altersfreigabe des aktiven Profils (403).
    public static let altersfreigabe: Self = "altersfreigabe"
    /// Profilwechsel mit falscher oder fehlender PIN (403).
    public static let pinFalsch: Self = "pin_falsch"
    /// Das Standardprofil laesst sich nicht loeschen (409).
    public static let profilStandard: Self = "profil_standard"

    public static let bekannt: [Self] = [.ungueltigeAnfrage, .nichtAngemeldet, .originAbgelehnt, .rechtFehlt, .nichtGefunden, .titelGesperrt, .etagVeraltet, .geraetNichtErreichbar, .quelleNichtErreichbar, .scanLaeuft, .fortschrittVeraltet, .pairingAbgelaufen, .codeFalsch, .nichtUnterstuetzt, .formatNichtVerfuegbar, .untertitelWirdGelesen, .methodeNichtErlaubt, .bereichUnerfuellbar, .dateiNichtLesbar, .dateiInBewegung, .zuVieleAnfragen, .fassungVorhanden, .auftragNichtZugeteilt, .auftragNeuVergeben, .auftragBeendet, .auftragNichtWiederholbar, .schonEingerichtet, .nurLokalesNetz, .keineAktualisierung, .aktualisierungLaeuft, .streamLaeuft, .kanalNichtErreichbar, .kanalOhneTls, .kanalVertrauenKonfiguration, .kanalFingerabdruckPasstNicht, .quelleUeberschneidung, .quelleFest, .nichtVertraeglich, .tokenErneuert, .altersfreigabe, .pinFalsch, .profilStandard, .intern]
}

/// Code eines Grundes beim Aushandeln (`Grund.code`, Liste der Beispiele).
public struct Grundcode: OffeneAufzaehlung {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let container: Self = "container"
    public static let videoCodec: Self = "video_codec"
    public static let hdr: Self = "hdr"
    public static let hdrRueckfall: Self = "hdr_rueckfall"
    public static let audioCodec: Self = "audio_codec"
    public static let audioNurKern: Self = "audio_nur_kern"
    public static let sprache: Self = "sprache"
    public static let bitrate: Self = "bitrate"
    public static let aufloesung: Self = "aufloesung"
    public static let quelleOffline: Self = "quelle_offline"
    public static let untertitel: Self = "untertitel"

    public static let bildrate: Self = "bildrate"
    public static let bekannt: [Self] = [.container, .videoCodec, .hdr, .hdrRueckfall, .audioCodec, .audioNurKern, .sprache, .bitrate, .aufloesung, .bildrate, .quelleOffline, .untertitel]
}

/// `Datei.herkunft`: vom Umwandler erzeugt oder Original.
public struct Dateiherkunft: OffeneAufzaehlung {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let original: Self = "original"
    public static let umwandler: Self = "umwandler"

    public static let bekannt: [Self] = [.original, .umwandler]
}

/// `Faehigkeiten.bildrate_glaettung`: wie ein Client Bewegungsglaettung will.
public struct Glaettung: OffeneAufzaehlung {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let live: Self = "live"
    public static let vorab: Self = "vorab"
    public static let keine: Self = "keine"

    public static let bekannt: [Self] = [.live, .vorab, .keine]
}

/// Stand der Einrichtung in `GET /server` und `GET /gesundheit` (Server-Sitzung 31): `offen`, solange es
/// kein Token mit `verwalten` gibt (`POST /einrichtung` legt das erste an), danach `fertig`.
public struct Einrichtung: OffeneAufzaehlung {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let offen: Self = "offen"
    public static let fertig: Self = "fertig"

    public static let bekannt: [Self] = [.offen, .fertig]
}

/// Warum `GET /gesundheit` `eingeschraenkt` meldet (Server-Sitzung 31).
public struct GesundheitGrund: OffeneAufzaehlung {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let platzKnapp: Self = "platz_knapp"
    public static let sicherungPlatzKnapp: Self = "sicherung_platz_knapp"
    public static let neustartNachAbsturz: Self = "neustart_nach_absturz"
    /// Ein Umwandler meldet sich, dem ein Werkzeug fehlt (`ffmpeg`), Server-Sitzung 33: Abspielen geht, Ton,
    /// DVDs und Vorschaubilder umwandeln nicht.
    public static let umwandlerOhneWerkzeug: Self = "umwandler_ohne_werkzeug"
    /// Der Trockenlauf der Wiederherstellung der neuesten Sicherung schlug fehl (`sicherung_geprueft`, Server-Sitzung 44):
    /// der Server laeuft, aber diese Sicherung taugt nicht zum Zurueckspielen.
    public static let sicherungNichtWiederherstellbar: Self = "sicherung_nicht_wiederherstellbar"

    public static let bekannt: [Self] = [.platzKnapp, .sicherungPlatzKnapp, .neustartNachAbsturz, .umwandlerOhneWerkzeug, .sicherungNichtWiederherstellbar]
}
