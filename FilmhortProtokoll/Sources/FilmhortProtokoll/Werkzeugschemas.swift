/// Schemas und Beschreibungen der MCP-Werkzeuge, die Server (`Sources/filmhort-server/MCP`) und
/// Beispielkatalog (`FilmhortMCP/Sources/Beispielkatalog`) gleich anbieten. Eine Quelle, damit die
/// beiden nicht auseinanderlaufen; protokoll/mcp.md zeigt sie (aus `mcp-beispielserver --werkzeuge`).
/// Die aelteren Werkzeuge haben ihre Schemas noch je Umsetzung (gleich gehalten durch Tests).
extension Werkzeugdaten {
    /// Name, Text, Schemas und Art eines Werkzeugs; `Werkzeug(_:aktion:)` in FilmhortMCP macht daraus eins.
    public struct Beschreibung: Sendable {
        public var name: String
        public var titel: String
        public var text: String
        public var eingabe: JSONWert
        public var ausgabe: JSONWert
        public var nurLesend: Bool
        public var idempotent: Bool
        /// Recht aus protokoll/mcp.md, Abschnitt 2 (prueft der Server).
        public var recht: Recht
    }

    public enum Schema {
        public static func objekt(_ eigenschaften: [String: JSONWert], pflicht: [String] = []) -> JSONWert {
            ["type": "object", "properties": .objekt(eigenschaften), "required": .liste(pflicht.map { .text($0) }), "additionalProperties": false]
        }

        public static func ausgabe(_ eigenschaften: [String: JSONWert], pflicht: [String]) -> JSONWert {
            ["type": "object", "properties": .objekt(eigenschaften), "required": .liste(pflicht.map { .text($0) })]
        }

        public static let statusEnum: JSONWert = ["type": "string", "enum": ["bestaetigt", "vorschlag", "offen"]]
        public static let sprache: JSONWert = ["type": "string", "enum": ["de", "en"], "default": "de",
                                               "description": "Sprache der Texte (Genres, Beschreibung)"]
        public static let limit: JSONWert = ["type": "integer", "minimum": 1, "maximum": 100, "default": 20]
        /// Veraltet seit 1.0.0-rc.1, faellt mit 1.0.0 weg (`nach` gilt, wenn beide kommen).
        public static let ab: JSONWert = ["type": "integer", "minimum": 0, "default": 0, "deprecated": true,
                                          "description": "Veraltet, entfaellt mit Protokoll 1.0.0: ab dem wievielten Eintrag. Neu: nach"]
        public static let nach: JSONWert = ["type": "string", "description": "Naechste Seite: der Wert weiter der vorigen Antwort (wie nach bei REST)"]
        public static let dateiID: JSONWert = ["type": "string", "description": "Fassungs-ID aus titel_pruefen (titel.fassungen[].id), z. B. dat-3"]

        /// `Umwandlungsstand` (openapi.yaml): nur bei Titeln mit DVD-Fassung.
        public static let umwandlungsstand: JSONWert = ["type": "string", "enum": ["moeglich", "wartet", "laeuft", "fertig"],
                                                        "description": "DVD-Fassung (MPEG-2): moeglich (noch nichts angelegt), wartet/laeuft (Auftrag video_umwandeln), fertig (Fassung umgewandelt mit H.264)"]

        /// `Auftrag` (openapi.yaml), Kurzfassung fuer Werkzeugausgaben.
        public static let auftrag: JSONWert = [
            "type": "object",
            "properties": [
                "id": ["type": "string"], "art": ["type": "string"],
                "status": ["type": "string", "enum": ["wartet", "laeuft", "fertig", "fehler", "abgebrochen"]],
                "fortschritt": ["type": "number"], "meldung": ["type": "string"], "titel_id": ["type": "string"],
                "datei_id": ["type": "string"], "quelle_id": ["type": "string"], "ziel": ["type": "object"],
                "parameter": ["type": "object"], "angelegt_am": ["type": "string"], "bearbeiter": ["type": "string"],
                "ergebnis_datei_id": ["type": "string"],
            ],
            "required": ["id", "art", "status", "angelegt_am"],
        ]

        /// `TitelKurz` (openapi.yaml), Kurzfassung in Listen.
        public static let titelKurz: JSONWert = [
            "type": "object",
            "properties": [
                "id": ["type": "string"], "art": ["type": "string", "enum": ["film", "folge", "extra"]],
                "titel": ["type": "string"], "originaltitel": ["type": "string"], "jahr": ["type": "integer"],
                "status": statusEnum, "verfuegbar": ["type": "boolean"], "laufzeit_soll": ["type": "number"],
                "verfuegbar_grund": ["type": "string", "enum": ["abbild_fehlt", "quelle_nicht_erreichbar", "wird_kopiert"],
                                     "description": "Nur bei verfuegbar false: abbild_fehlt (Datei verschoben oder geloescht, Sidecar noch da), quelle_nicht_erreichbar (Mount weg), wird_kopiert (Datei waechst noch)"],
                "tmdb_id": ["type": "integer"], "serie": ["type": "object"], "poster": ["type": "string"],
                "formate": ["type": "array", "items": ["type": "string", "enum": ["uhd", "bluray", "dvd"]],
                            "description": "Formate der erreichbaren Fassungen nach Aufloesung, bestes zuerst"],
                "aufloesung": ["type": "string", "description": "Hoechste Aufloesung: 2160p, 1080p, 720p, 576p, 480p"],
                "hdr": ["type": "array", "items": ["type": "string"], "description": "HDR-Arten der Fassungen ohne sdr (hdr10, hdr10plus, hlg, dv5, dv7, dv8)"],
                "hintergrund": ["type": "string", "description": "Querformat-Bild (Pfad), fuer Querformat-Karten"],
                "logo": ["type": "string", "description": "Titel-Schriftzug (Pfad, PNG freigestellt)"],
                "relevanz": ["type": "number"],
                "treffer_grund": ["type": "string", "enum": .liste(TrefferGrund.bekannt.map { .text($0.rawValue) }),
                                  "description": "Nur bei Suche: worueber der Titel getroffen wurde; die Liste ist danach geordnet (titel vor titel_anfang vor titel_woerter vor titel_teilwort vor besetzung)"],
                "genres": ["type": "array", "items": ["type": "string"]],
                "laufzeit": ["type": "number", "description": "Sekunden, aus den Metadaten"],
                "gemerkt": ["type": "boolean", "description": "Auf der Merkliste des Kontos"],
                "umwandlung": umwandlungsstand,
            ],
            "required": ["id", "art", "titel", "status", "verfuegbar"],
        ]

        public static let suchergebnis: JSONWert = ausgabe([
            "eintraege": ["type": "array", "items": titelKurz], "gesamt": ["type": "integer"],
            "weiter": ["type": "string"],
        ], pflicht: ["eintraege", "gesamt"])

        /// Eingabe von `titel_suchen` (Filter wie `GET /titel`).
        public static let titelSuchenEingabe: JSONWert = objekt([
            "suche": ["type": "string", "description": "Suchtext, z. B. \"divide\" oder \"thrones 2011\"; findet auch Besetzung, Regie und Beschreibung"],
            "status": ["type": "array", "items": statusEnum, "description": "Nur Titel mit diesem Zuordnungsstatus"],
            "art": ["type": "string", "enum": ["film", "folge", "extra"]],
            "genre": ["type": "string", "description": "Genre-Familie aus genres_auflisten (id oder name, z. B. science-fiction oder Komödie) oder ein Genre daraus (Q-ID, z. B. Q471839)"],
            "jahr_von": ["type": "integer"], "jahr_bis": ["type": "integer"],
            "fsk": ["type": "integer", "enum": [0, 6, 12, 16, 18], "description": "Nur Titel mit bekannter FSK bis einschliesslich"],
            "sortierung": ["type": "string", "enum": ["name", "jahr", "hinzugefuegt", "laufzeit"], "description": "Ohne: mit suche nach Relevanz, sonst nach Name"],
            "absteigend": ["type": "boolean", "default": false],
            "sprache": sprache,
            "limit": limit,
            "ab": ab,
            "nach": nach,
            "umwandlung": ["type": "array", "items": umwandlungsstand,
                           "description": "Nur DVD-Titel in diesem Stand; moeglich findet die, fuer die sich auftrag_anlegen mit video_umwandeln lohnt"],
            "verfuegbar": ["type": "boolean", "description": "true: nur abspielbare Titel; false: nur die anderen, mit verfuegbar_grund"],
            "format": ["type": "array", "items": ["type": "string", "enum": ["uhd", "bluray", "dvd"]],
                       "description": "Nur Titel mit einer Fassung in einem dieser Formate (nach Aufloesung: uhd 4K, bluray HD, dvd SD)"],
            "hdr": ["type": "boolean", "description": "true: nur Titel mit HDR-Fassung; false: nur ohne"],
        ])

        /// `gleiche_filme` der Pruefliste: moeglicherweise derselbe Film (fuer gleiche_filme_entscheiden).
        public static let gleicheFilme: JSONWert = ["type": "array", "items": ausgabe([
            "titel": ["type": "array", "items": titelKurz], "tmdb_id": ["type": "integer"], "wikidata_id": ["type": "string"],
            "grund": ["type": "string"], "grund_code": ["type": "string"], "grund_werte": ["type": "object"],
        ], pflicht: ["titel", "grund"])]

        public static let genre: JSONWert = ausgabe([
            "id": ["type": "string"], "name": ["type": "string"], "anzahl": ["type": "integer"],
            "genres": ["type": "array", "items": ausgabe(["id": ["type": "string"], "name": ["type": "string"], "anzahl": ["type": "integer"]],
                                                       pflicht: ["id", "name", "anzahl"])],
        ], pflicht: ["id", "name", "anzahl"])
        public static let serie: JSONWert = ausgabe([
            "id": ["type": "string"], "titel": ["type": "string"], "tmdb_id": ["type": "integer"], "wikidata_id": ["type": "string"],
            "staffeln": ["type": "array", "items": ausgabe(["nummer": ["type": "integer"], "folgen": ["type": "integer"]], pflicht: ["nummer", "folgen"])],
            "folgen": ["type": "integer"], "gesehen": ["type": "integer"], "erste_folge": titelKurz,
            "naechste_folge": titelKurz, "poster": ["type": "string"], "hintergrund": ["type": "string"], "logo": ["type": "string"], "verfuegbar": ["type": "boolean"],
        ], pflicht: ["id", "titel", "staffeln", "folgen"])
        public static let versatz: JSONWert = ausgabe([
            "datei_id": ["type": "string"], "ton_ms": ["type": "integer"], "untertitel_ms": ["type": "integer"],
            "geaendert_am": ["type": "string"], "geraet_id": ["type": "string"],
        ], pflicht: ["datei_id", "ton_ms", "untertitel_ms"])
    }

    public static let genresAuflisten = Beschreibung(
        name: Name.genresAuflisten, titel: "Genres auflisten",
        text: "Genre-Familien im Katalog (Drama, Science-Fiction, Krimi ..., aus den Genres der Metadaten, Wikidata P136) mit der Zahl ihrer Titel, haeufigste zuerst, sonstiges zuletzt; je Familie die Genres aus Wikidata darin. id oder name einer Familie oder die Q-ID eines Genres taugen fuer titel_suchen mit genre. Leer, solange keine Metadaten geholt sind.",
        eingabe: Schema.objekt(["sprache": Schema.sprache]),
        ausgabe: Schema.ausgabe(["eintraege": ["type": "array", "items": Schema.genre], "sprache": ["type": "string"]], pflicht: ["eintraege", "sprache"]),
        nurLesend: true, idempotent: true, recht: .lesen)

    public static let serienAuflisten = Beschreibung(
        name: Name.serienAuflisten, titel: "Serien auflisten",
        text: "Serien aus den Folgen im Katalog, mit Staffeln, Zahl der Folgen, gesehenen Folgen und naechster Folge zum Weiterschauen.",
        eingabe: Schema.objekt(["limit": Schema.limit, "ab": Schema.ab, "nach": Schema.nach]),
        ausgabe: Schema.ausgabe(["eintraege": ["type": "array", "items": Schema.serie], "gesamt": ["type": "integer"], "weiter": ["type": "string"]],
                                pflicht: ["eintraege"]),
        nurLesend: true, idempotent: true, recht: .lesen)

    public static let serieFolgen = Beschreibung(
        name: Name.serieFolgen, titel: "Folgen einer Serie",
        text: "Folgen einer Serie in Reihenfolge (Staffel, Folge), optional nur eine Staffel. Die IDs taugen fuer titel_pruefen und wiedergabe_starten.",
        eingabe: Schema.objekt([
            "serie_id": ["type": "string", "description": "Serien-ID aus serien_auflisten, z. B. ser-1399"],
            "staffel": ["type": "integer", "minimum": 0], "limit": Schema.limit, "ab": Schema.ab, "nach": Schema.nach,
        ], pflicht: ["serie_id"]),
        ausgabe: Schema.suchergebnis,
        nurLesend: true, idempotent: true, recht: .lesen)

    public static let versatzLesen = Beschreibung(
        name: Name.versatzLesen, titel: "Versatz lesen",
        text: "Ton- und Untertitel-Versatz einer Fassung in Millisekunden (positiv: spaeter). Nie gesetzt: beide 0.",
        eingabe: Schema.objekt(["datei_id": Schema.dateiID], pflicht: ["datei_id"]),
        ausgabe: Schema.versatz,
        nurLesend: true, idempotent: true, recht: .lesen)

    public static let versatzSetzen = Beschreibung(
        name: Name.versatzSetzen, titel: "Versatz setzen",
        text: "Setzt Ton- und/oder Untertitel-Versatz einer Fassung (Millisekunden, -5000 bis 5000, positiv: spaeter). Gilt fuer alle Geraete; nicht angegebene Werte bleiben.",
        eingabe: Schema.objekt([
            "datei_id": Schema.dateiID,
            "ton_ms": ["type": "integer", "minimum": -5000, "maximum": 5000],
            "untertitel_ms": ["type": "integer", "minimum": -5000, "maximum": 5000],
        ], pflicht: ["datei_id"]),
        ausgabe: Schema.versatz,
        nurLesend: false, idempotent: true, recht: .abspielen)

    public static let gleicheFilmeEntscheiden = Beschreibung(
        name: Name.gleicheFilmeEntscheiden, titel: "Gleiche Filme entscheiden",
        text: "Entscheidet ueber Titel, die moeglicherweise derselbe Film sind (offene_zuordnungen, gleiche_filme): zusammenlegen macht einen Titel mit allen Fassungen, getrennt merkt sie als verschiedene Filme. Nur nach Rueckfrage beim Nutzer.",
        eingabe: Schema.objekt([
            "titel_ids": ["type": "array", "items": ["type": "string"], "minItems": 2, "description": "Titel-IDs der Gruppe"],
            "entscheidung": ["type": "string", "enum": ["zusammenlegen", "getrennt"]],
        ], pflicht: ["titel_ids", "entscheidung"]),
        ausgabe: Schema.ausgabe([
            "entscheidung": ["type": "string", "enum": ["zusammenlegen", "getrennt"]], "bleibt": ["type": "string"],
            "entfernt": ["type": "array", "items": ["type": "string"]],
        ], pflicht: ["entscheidung"]),
        nurLesend: false, idempotent: false, recht: .pflegen)

    public static let merklisteLesen = Beschreibung(
        name: Name.merklisteLesen, titel: "Merkliste lesen",
        text: "Titel auf der Merkliste des aktiven Profils (das Profil des Geraets oder Tokens, mit dem das Modell verbunden ist), zuletzt aufgenommen zuerst, mit Kurzform. Jedes Profil hat seine eigene Merkliste.",
        eingabe: Schema.objekt(["limit": Schema.limit, "ab": Schema.ab, "nach": Schema.nach, "sprache": Schema.sprache]),
        ausgabe: Schema.ausgabe([
            "eintraege": ["type": "array", "items": Schema.ausgabe([
                "titel_id": ["type": "string"], "liste": ["type": "string"], "hinzugefuegt_am": ["type": "string"], "titel": Schema.titelKurz,
            ], pflicht: ["titel_id", "liste", "hinzugefuegt_am"])],
            "weiter": ["type": "string"],
        ], pflicht: ["eintraege"]),
        nurLesend: true, idempotent: true, recht: .lesen)

    public static let merklisteSetzen = Beschreibung(
        name: Name.merklisteSetzen, titel: "Merkliste setzen",
        text: "Setzt einen Titel auf die Merkliste des aktiven Profils (gemerkt true) oder nimmt ihn herunter (false). Idempotent.",
        eingabe: Schema.objekt([
            "titel_id": ["type": "string", "description": "Titel-ID aus titel_suchen, z. B. tit-12"],
            "gemerkt": ["type": "boolean"],
        ], pflicht: ["titel_id", "gemerkt"]),
        ausgabe: Schema.ausgabe([
            "titel_id": ["type": "string"], "gemerkt": ["type": "boolean"], "hinzugefuegt_am": ["type": "string"],
        ], pflicht: ["titel_id", "gemerkt"]),
        nurLesend: false, idempotent: true, recht: .abspielen)

    public static let profileAuflisten = Beschreibung(
        name: Name.profileAuflisten, titel: "Profile auflisten",
        text: "Profile des Servers (Name, Farbe, Symbol, Altersfreigabe, ob eine PIN gesetzt ist) und das aktive Profil dieser Verbindung. Merkliste, Fortschritt und Versatz gelten je Profil; Titel ueber der Altersfreigabe des aktiven Profils fehlen in den Listen. Wechseln kann nur der Mensch in der App (PIN).",
        eingabe: Schema.objekt([:]),
        ausgabe: Schema.ausgabe([
            "eintraege": ["type": "array", "items": Schema.ausgabe([
                "id": ["type": "string"], "name": ["type": "string"], "farbe": ["type": "string"], "symbol": ["type": "string"],
                "fsk": ["type": "integer"], "ohne_fsk_zeigen": ["type": "boolean"], "pin_gesetzt": ["type": "boolean"],
                "standard": ["type": "boolean"], "angelegt_am": ["type": "string"], "geaendert_am": ["type": "string"],
            ], pflicht: ["id", "name", "pin_gesetzt", "standard", "angelegt_am"])],
            "aktiv": ["type": "string", "description": "Profil-ID dieser Verbindung"],
        ], pflicht: ["eintraege", "aktiv"]),
        nurLesend: true, idempotent: true, recht: .lesen)

    public static let auftraegeAnlegen = Beschreibung(
        name: Name.auftraegeAnlegen, titel: "Auftraege fuer mehrere Titel anlegen",
        text: "Wie auftrag_anlegen, aber je Titel einer Liste (titel_ids) oder je Folge einer Serie (serie_id: serie.id einer Folge aus titel_suchen oder id aus GET /serien, wahlweise nur staffel) ein Auftrag, in Spielreihenfolge. Fuer DVD-Serien: art video_umwandeln mit serie_id und staffel wandelt jede Folge (je DVD-Titel) einzeln um; Folgen mit Fassung umgewandelt oder ohne DVD-Fassung stehen in abgelehnt mit Grund. Offene gleiche Auftraege werden nicht doppelt angelegt. Hoechstens 500 Titel.",
        eingabe: Schema.objekt([
            "art": ["type": "string", "enum": ["glaetten", "ton_umwandeln", "video_umwandeln"]],
            "titel_ids": ["type": "array", "items": ["type": "string", "description": "Titel-ID aus titel_suchen, z. B. tit-12"], "maxItems": 500],
            "serie_id": ["type": "string", "description": "id der Serie (serie.id einer Folge), z. B. ser-1408; statt titel_ids"],
            "staffel": ["type": "integer", "minimum": 0, "description": "Nur diese Staffel (mit serie_id)"],
            "ziel": ["type": "object", "description": "wie auftrag_anlegen"],
            "parameter": ["type": "object", "description": "wie auftrag_anlegen, fuer jeden Titel gleich"],
        ], pflicht: ["art"]),
        ausgabe: Schema.ausgabe([
            "eintraege": ["type": "array", "items": Schema.auftrag], "neu": ["type": "integer"],
            "abgelehnt": ["type": "array", "items": Schema.ausgabe(["titel_id": ["type": "string"], "grund": ["type": "string"],
                                                                     "grund_code": ["type": "string"], "grund_werte": ["type": "object"]],
                                                                    pflicht: ["titel_id", "grund"])],
        ], pflicht: ["eintraege", "neu", "abgelehnt"]),
        nurLesend: false, idempotent: true, recht: .pflegen)

    public static let dvdsEinreihen = Beschreibung(
        name: Name.dvdsEinreihen, titel: "Alle DVDs zum Umwandeln einreihen",
        text: "Legt video_umwandeln fuer alle DVD-Titel mit umwandlung moeglich an (wie POST /auftraege/einreihen): zuerst Filme (angefangene, dann nach Jahr, neuere zuerst), dann Serien Staffel fuer Staffel in Spielreihenfolge; hoechstens grenze Titel je Aufruf (Standard 100, hoechstens 500), eine Staffel wird nicht geteilt. Mit probe true wird nur gezaehlt und die Reihenfolge gezeigt. Die Auftraege holt der Umwandler nur im Nachtfenster (nachtfenster in der Antwort). uebrig sagt, wie viele DVD-Titel danach noch bleiben (naechster Aufruf). Mit vorschaubilder true zusaetzlich je DVD-Titel ohne Poster einen Auftrag vorschaubild (ein Bild bei 10 % der Laufzeit als Poster-Rueckfall; ohne Grenze und Nachtfenster, dauert Sekunden).",
        eingabe: Schema.objekt([
            "grenze": ["type": "integer", "minimum": 1, "maximum": 500, "description": "Hoechstens so viele Titel (Standard 100)"],
            "probe": ["type": "boolean", "description": "Nur zaehlen und die Reihenfolge zeigen, nichts anlegen"],
            "parameter": ["type": "object", "description": "wie auftrag_anlegen fuer video_umwandeln (crf, preset), fuer jeden Titel gleich"],
            "vorschaubilder": ["type": "boolean", "description": "Zusaetzlich vorschaubild fuer alle DVD-Titel ohne Poster"],
        ], pflicht: []),
        ausgabe: Schema.ausgabe([
            "probe": ["type": "boolean"], "moeglich": ["type": "integer"], "neu": ["type": "integer"], "uebrig": ["type": "integer"],
            "filme": ["type": "integer"], "folgen": ["type": "integer"], "dauer": ["type": "number", "description": "Summe der Laufzeiten in Sekunden"],
            "titel": ["type": "array", "items": Schema.ausgabe([
                "titel_id": ["type": "string"], "titel": ["type": "string"], "jahr": ["type": "integer"], "serie_id": ["type": "string"],
                "staffel": ["type": "integer"], "folge": ["type": "integer"], "dauer": ["type": "number"], "auftrag_id": ["type": "string"],
                "platz": ["type": "integer"],
            ], pflicht: ["titel_id", "titel"])],
            "abgelehnt": ["type": "array", "items": Schema.ausgabe(["titel_id": ["type": "string"], "grund": ["type": "string"],
                                                                     "grund_code": ["type": "string"], "grund_werte": ["type": "object"]],
                                                                    pflicht: ["titel_id", "grund"])],
            "uebersprungen": ["type": "array", "description": "Warum DVD-Abbilder nicht dabei sind (schon_umgewandelt, uebersprungen_abbild_fehlt, uebersprungen_gleiche_datei ...)",
                              "items": Schema.ausgabe(["titel_id": ["type": "string"], "quelle_id": ["type": "string"], "pfad": ["type": "string"],
                                                       "folgen": ["type": "integer"], "grund": ["type": "string"], "grund_code": ["type": "string"],
                                                       "grund_werte": ["type": "object"]], pflicht: ["grund"])],
            "nachtfenster": ["type": "string"], "nachtfenster_offen": ["type": "boolean"],
            "vorschaubilder": ["type": "integer", "description": "Mit vorschaubilder: neu angelegte (bei probe moegliche) vorschaubild"],
            "meldung": ["type": "string"], "meldung_code": ["type": "string"], "meldung_werte": ["type": "object"],
        ], pflicht: ["probe", "moeglich", "neu", "uebrig", "filme", "folgen", "dauer", "titel", "abgelehnt", "meldung"]),
        nurLesend: false, idempotent: true, recht: .pflegen)

    /// Die gemeinsamen neuen Werkzeuge in der Reihenfolge von tools/list.
    static let einstellungenAusgabe = Schema.ausgabe([
        "umwandlung_nachtfenster": ["type": "string", "description": "z. B. 23:00-06:30 (Ortszeit des Servers); fehlt = jederzeit"],
        "umwandlung_reihenfolge": ["type": "string", "enum": ["weiterschauen", "angelegt"]],
        "umwandlung_gleichzeitig": ["type": "integer", "description": "hoechstens so viele video_umwandeln gleichzeitig; fehlt = ohne Grenze"],
        "umwandlung_je_tag": ["type": "integer", "description": "hoechstens so viele video_umwandeln beginnen je Tag (mit Nachtfenster je Nacht); fehlt = ohne Grenze"],
        "umwandlungen_je_tag": ["type": "integer", "deprecated": true, "description": "Veraltet, entfaellt mit Protokoll 1.0.0: alter Name von umwandlung_je_tag"],
        "sicherung_taeglich": ["type": "string", "description": "HH:MM: taeglich um diese Zeit das Datenverzeichnis sichern (sicherung_behalten Staende); fehlt = aus"],
        "sicherung_letzte": ["type": "string", "description": "Zeit und Ordner der letzten taeglichen Sicherung seit dem Start"],
        "naechste_sicherung": ["type": "string", "description": "Beginn der naechsten taeglichen Sicherung (ISO 8601); fehlt, wenn aus"],
        "sicherung_wiederhergestellt": ["type": "object", "description": "Nur lesend: aus welchem Stand (stand, am, version; ISO 8601) das Datenverzeichnis zuletzt wiederhergestellt wurde; fehlt, wenn nie"],
        "sicherung_geprueft": ["type": "object", "description": "Nur lesend: Trockenlauf der Wiederherstellung des neuesten Standes (stand, am, ergebnis ok oder fehler, befund, befund_code); fehlt, solange keiner lief"],
        "einlesen": ["type": "object", "description": "Nur lesend: Stand des Einlesens (laeuft_seit, schritt dateien/technik/abschluss, technik_fertig, technik_gesamt, bremse stream/last/stream_und_last, zuletzt, zuletzt_sekunden, zuletzt_technik)"],
        "herkunft": ["type": "object", "description": "je Feld standard, konfiguration oder api"],
        "nachtfenster_offen": ["type": "boolean"],
        "untertitel_automatisch": ["type": "boolean", "description": "Untertitel nachts von selbst erkennen: im Nachtfenster legt der Server untertitel_erkennen fuer Bildspuren selbst an (Sehverlauf, Merkliste, dann alles); fehlt bei aelteren Servern"],
        "standbild_freigabe": ["type": "boolean", "description": "Standbilder aus eigenen Dateien erst nach Freigabe als Hintergrund zeigen (standbilder_offen, standbild_freigeben); fehlt bei aelteren Servern"],
        "begleitton_automatisch": ["type": "boolean", "description": "Begleitton-Schlange: der Server legt je Fassung mit nur DTS/TrueHD in einer Sprache nacheinander eine E-AC-3-Tondatei an (Standard aus); fehlt bei aelteren Servern"],
        "untertitel_je_tag": ["type": "integer", "description": "hoechstens so viele selbst angelegte untertitel_erkennen je Nacht; fehlt = ohne Grenze"],
        "sicherung_ordner": ["type": "string", "description": "Ordner der Sicherungen (konfiguration.json oder API); fehlt bei aelteren Servern"],
        "sicherung_behalten": ["type": "integer", "description": "so viele Staende bleiben (Standard 7); fehlt bei aelteren Servern"],
        "tmdb_schluessel_gesetzt": ["type": "boolean", "description": "ist ein eigener TMDB-Schluessel gesetzt (Poster und zweite Laufzeit von TMDB); setzen nur im Web-Client oder mit PATCH /einstellungen, nicht ueber MCP; fehlt bei aelteren Servern"],
    ], pflicht: ["umwandlung_reihenfolge", "herkunft"])

    public static let einstellungenLesen = Beschreibung(
        name: Name.einstellungenLesen, titel: "Einstellungen des Umwandlers lesen",
        text: "Wann und wie viel der Umwandler rechnet (wie GET /einstellungen): Nachtfenster, Reihenfolge der Warteschlange, wie viele video_umwandeln gleichzeitig und wie viele je Tag, dazu die taegliche Sicherung des Datenverzeichnisses; herkunft sagt je Feld, ob der Wert aus konfiguration.json, aus der API oder der Standard ist. Braucht das Recht verwalten.",
        eingabe: Schema.objekt([:]),
        ausgabe: einstellungenAusgabe,
        nurLesend: true, idempotent: true, recht: .verwalten)

    public static let einstellungenSetzen = Beschreibung(
        name: Name.einstellungenSetzen, titel: "Einstellungen des Umwandlers aendern",
        text: "Aendert die Einstellungen des Umwandlers sofort und dauerhaft (wie PATCH /einstellungen): fehlende Felder bleiben, null schaltet aus (kein Nachtfenster, keine Grenze); zuruecksetzen true verwirft alle ueber die API gesetzten Werte (dann gilt konfiguration.json). Laufende Umwandlungen rechnen zu Ende. Nur aendern, wenn der Nutzer es will. Braucht das Recht verwalten.",
        eingabe: Schema.objekt([
            "umwandlung_nachtfenster": ["type": ["string", "null"], "description": "HH:MM-HH:MM, z. B. 23:00-06:30; null = jederzeit"],
            "umwandlung_reihenfolge": ["type": "string", "enum": ["weiterschauen", "angelegt"]],
            "umwandlung_gleichzeitig": ["type": ["integer", "null"], "minimum": 1, "maximum": 16, "description": "null = ohne Grenze"],
            "umwandlung_je_tag": ["type": ["integer", "null"], "minimum": 1, "maximum": 1000, "description": "null = ohne Grenze"],
            "umwandlungen_je_tag": ["type": ["integer", "null"], "minimum": 1, "maximum": 1000, "deprecated": true,
                                    "description": "Veraltet, entfaellt mit Protokoll 1.0.0: alter Name von umwandlung_je_tag"],
            "sicherung_taeglich": ["type": ["string", "null"], "description": "HH:MM (Ortszeit), z. B. 03:30; null = keine taegliche Sicherung"],
            "zuruecksetzen": ["type": "boolean", "description": "Werte aus der API verwerfen, vor den anderen Feldern"],
            "untertitel_automatisch": ["type": "boolean", "description": "Untertitel nachts von selbst erkennen an oder aus"],
            "standbild_freigabe": ["type": "boolean", "description": "Standbilder erst nach Freigabe zeigen an oder aus (Standard an); aus zeigt der Server sie sofort"],
            "begleitton_automatisch": ["type": "boolean", "description": "Begleitton-Schlange an oder aus (Standard aus); nur auf ausdruecklichen Wunsch des Nutzers einschalten (rechnet tagelang, braucht 200 GB frei)"],
            "untertitel_je_tag": ["type": ["integer", "null"], "minimum": 1, "maximum": 1000, "description": "null = ohne Grenze je Nacht"],
            "sicherung_ordner": ["type": ["string", "null"], "description": "absoluter Pfad auf einem Laufwerk unter /srv, /mnt, /media, /run/media oder im Datenverzeichnis; der Server legt den letzten Teil an und prueft, ob er schreiben darf; null = Ordner aus konfiguration.json"],
            "sicherung_behalten": ["type": ["integer", "null"], "minimum": 3, "maximum": 90, "description": "so viele Staende bleiben; null = Zahl aus konfiguration.json"],
        ], pflicht: []),
        ausgabe: einstellungenAusgabe,
        nurLesend: false, idempotent: true, recht: .verwalten)

    public static let quelleAufraeumen = Beschreibung(
        name: Name.quelleAufraeumen, titel: "Verwaiste Sidecars einer Quelle aufraeumen",
        text: "Sidecars, deren Datei verschoben oder geloescht wurde (wie POST /quellen/{id}/aufraeumen): verschiebt sie in den Ordner .verwaist der Quelle (geloescht wird nichts) und nimmt ihre Titel aus dem Katalog. Titel, an denen Fortschritt oder ein Merklisteneintrag haengt, bleiben mit ihrer Sidecar (bleibt). Kommt die Datei spaeter zurueck, holt der Server die Sidecar aus .verwaist wieder. Zuerst mit probe true zeigen, was passieren wuerde; ohne probe nur, wenn der Nutzer es will. Welche Sidecars verwaist sind, zeigt GET /quellen/{id} (verwaiste_sidecars).",
        eingabe: Schema.objekt([
            "quelle_id": ["type": "string", "description": "Quelle, z. B. qu-mediathek (GET /quellen)"],
            "probe": ["type": "boolean", "description": "Nur zaehlen, nichts verschieben"],
        ], pflicht: ["quelle_id"]),
        ausgabe: Schema.ausgabe([
            "probe": ["type": "boolean"], "quelle_id": ["type": "string"], "ziel": ["type": "string"],
            "verschoben": ["type": "array", "items": ["type": "string"], "description": "Pfade der fehlenden Dateien"],
            "titel_entfernt": ["type": "array", "items": ["type": "string"]],
            "bleibt": ["type": "array", "items": Schema.ausgabe([
                "pfad": ["type": "string"], "titel_ids": ["type": "array", "items": ["type": "string"]], "grund": ["type": "string"],
                "grund_code": ["type": "string"], "grund_werte": ["type": "object"],
            ], pflicht: ["pfad", "titel_ids", "grund"])],
            "fehler": ["type": "array", "items": ["type": "string"]],
            "meldung": ["type": "string"], "meldung_code": ["type": "string"], "meldung_werte": ["type": "object"],
        ], pflicht: ["probe", "quelle_id", "ziel", "verschoben", "titel_entfernt", "bleibt", "meldung"]),
        nurLesend: false, idempotent: true, recht: .pflegen)

    static let auftragsID: JSONWert = ["type": "string", "description": "Auftrag, z. B. auf-12 (Ressource mediathek://auftraege)"]

    public static let auftraegeUebersicht = Beschreibung(
        name: Name.auftraegeUebersicht, titel: "Warteschlange des Umwandlers",
        text: "Wie weit die Auftraege des Umwandlers sind (wie GET /auftraege/uebersicht): Anzahl je Status, wann der naechste video_umwandeln beginnt (naechster_start) und warum nicht sofort (wartet_auf: nachtfenster, gleichzeitig, tagesgrenze), seit wann einer laeuft (laeuft_seit) und wann er fertig ist (naechster_fertig), Restzeit und voraussichtliches Ende der Schlange (fertig_etwa), belegter und freier Platz, welche Umwandler sich melden (umwandler, mit fehlt: [ffmpeg], wenn einem das Werkzeug fehlt) und wie viele Fassungen einen Begleitton haben (begleitton: mit von betroffen, Schlange an/aus, angehalten). Fuer Fragen wie 'wie lange rechnet der Pi noch' oder 'warum wird nichts umgewandelt'. Einzelne Auftraege: Ressource mediathek://auftraege.",
        eingabe: Schema.objekt([:]),
        ausgabe: Schema.ausgabe([
            "anzahl": ["type": "object", "description": "je Status, alle Arten"], "video": ["type": "object", "description": "nur video_umwandeln, je Status"],
            "nachtfenster": ["type": "string"], "nachtfenster_offen": ["type": "boolean"],
            "naechster_start": ["type": "string"], "laeuft_seit": ["type": "string"], "naechster_fertig": ["type": "string"],
            "wartet_auf": ["type": "string", "enum": ["nachtfenster", "gleichzeitig", "tagesgrenze"]],
            "heute_begonnen": ["type": "integer"], "je_tag": ["type": "integer"], "gleichzeitig": ["type": "integer"],
            "film_sekunden": ["type": "number"], "geschwindigkeit": ["type": "number", "description": "Sekunden Film je Sekunde Rechenzeit"],
            "gemessen": ["type": "integer"], "restzeit": ["type": "number", "description": "Rechenzeit der Schlange in Sekunden"],
            "fertig_etwa": ["type": "string"], "belegt": ["type": "integer"], "belegt_video": ["type": "integer"],
            "platz_geschaetzt": ["type": "integer"],
            "frei": ["type": "array", "items": Schema.ausgabe(["quelle_id": ["type": "string"], "frei": ["type": "integer"]], pflicht: ["quelle_id", "frei"])],
            "meldung": ["type": "string"], "meldung_code": ["type": "string"], "meldung_werte": ["type": "object"],
            "umwandler": ["type": "array", "description": "Umwandler der letzten 15 Minuten; fehlt[] nennt fehlende Werkzeuge (ffmpeg)",
                          "items": Schema.ausgabe(["name": ["type": "string"], "umwandler": ["type": "object"], "zuletzt": ["type": "string"],
                                                   "arten": ["type": "array", "items": ["type": "string"]],
                                                   "fehlt": ["type": "array", "items": ["type": "string"]]], pflicht: ["name", "zuletzt", "arten"])],
            "begleitton": Schema.ausgabe([
                "mit": ["type": "integer", "description": "Fassungen mit gueltiger Tondatei"],
                "betroffen": ["type": "integer", "description": "Fassungen, die einen Begleitton brauchen (samt mit)"],
                "ungueltig": ["type": "integer"], "wartet": ["type": "integer"], "laeuft": ["type": "integer"], "fehler": ["type": "integer"],
                "automatisch": ["type": "boolean"],
                "angehalten": ["type": "string", "enum": ["aus", "platz", "wiedergabe"]],
            ], pflicht: ["mit", "betroffen", "ungueltig", "wartet", "laeuft", "fehler", "automatisch"]),
        ], pflicht: ["anzahl", "video", "heute_begonnen", "film_sekunden", "gemessen", "belegt", "belegt_video", "frei", "meldung"]),
        nurLesend: true, idempotent: true, recht: .lesen)

    public static let auftragAbbrechen = Beschreibung(
        name: Name.auftragAbbrechen, titel: "Auftrag abbrechen",
        text: "Bricht einen wartenden oder laufenden Auftrag ab (wie DELETE /auftraege/{id}); ein laufender Umwandler hoert beim naechsten Melden auf, sein Zwischenstand wird verworfen. Ein beendeter Auftrag ist ein Fehler. Nur auf Wunsch des Nutzers; wiederholen geht danach mit auftrag_wiederholen.",
        eingabe: Schema.objekt(["auftrag_id": auftragsID], pflicht: ["auftrag_id"]),
        ausgabe: Schema.ausgabe(["auftrag": Schema.auftrag], pflicht: ["auftrag"]),
        nurLesend: false, idempotent: false, recht: .pflegen)

    public static let auftragWiederholen = Beschreibung(
        name: Name.auftragWiederholen, titel: "Auftrag wiederholen",
        text: "Legt einen Auftrag mit fehler oder abgebrochen neu an (wie POST /auftraege/{id}/wiederholen), mit derselben Art, Datei, Ziel und Parametern; video_umwandeln liest den DVD-Titel neu. Ist ein gleicher Auftrag schon offen, kommt dieser zurueck (neu false). Wartende oder fertige Auftraege lassen sich nicht wiederholen.",
        eingabe: Schema.objekt(["auftrag_id": auftragsID], pflicht: ["auftrag_id"]),
        ausgabe: Schema.ausgabe(["auftrag": Schema.auftrag, "neu": ["type": "boolean"]], pflicht: ["auftrag", "neu"]),
        nurLesend: false, idempotent: true, recht: .pflegen)

    public static let quelleInhalt = Beschreibung(
        name: Name.quelleInhalt, titel: "Dateien einer Quelle",
        text: "Dateien einer Quelle, wie sie auf dem Datentraeger liegen (wie GET /quellen/{id}/inhalt), sortiert nach pfad: Groesse, Medienart, zugeordnete Fassungen (datei_ids), Sidecar-Zustand (sidecar: vorhanden, fehlt, bei einer Sidecar ohne ihre Datei verwaist) und verfuegbar_grund. Fuer Einrichtung und Fehlersuche ('warum fehlt diese Datei im Katalog', 'welche Sidecars sind verwaist'). Filter pfad (Unterordner), medienart, sidecar; Seiten mit nach. Recht verwalten.",
        eingabe: Schema.objekt([
            "quelle_id": ["type": "string", "description": "Quelle, z. B. qu-mediathek (GET /quellen)"],
            "pfad": ["type": "string", "description": "Nur diesen Unterordner, relativ zur Quelle"],
            "medienart": ["type": "array", "items": ["type": "string", "enum": ["video", "abbild", "ton", "untertitel", "sonstige"]]],
            "sidecar": ["type": "string", "enum": ["vorhanden", "fehlt", "verwaist"]],
            "limit": Schema.limit, "nach": Schema.nach,
        ], pflicht: ["quelle_id"]),
        ausgabe: Schema.ausgabe([
            "eintraege": ["type": "array", "items": Schema.ausgabe([
                "pfad": ["type": "string"], "groesse": ["type": "integer"], "geaendert_am": ["type": "string"],
                "medienart": ["type": "string"], "datei_ids": ["type": "array", "items": ["type": "string"]],
                "sidecar": ["type": "string", "enum": ["vorhanden", "fehlt", "verwaist"]],
                "verfuegbar_grund": ["type": "string", "enum": ["abbild_fehlt", "quelle_nicht_erreichbar", "wird_kopiert"]],
            ], pflicht: ["pfad", "groesse", "geaendert_am", "medienart"])],
            "weiter": ["type": "string"],
        ], pflicht: ["eintraege"]),
        nurLesend: true, idempotent: true, recht: .verwalten)

    public static let quelleBefunde = Beschreibung(
        name: Name.quelleBefunde, titel: "Befunde einer Quelle",
        text: "Verwaiste Sidecars einer Quelle als Befunde (wie GET /quellen/{id}/befunde): je Fall der erwartete Pfad der fehlenden Datei, grund (abbild_fehlt: Titel stehen noch im Katalog; sidecar_verwaist: nur die Sidecar), die Titel, ein kandidat (Datei gleichen Namens oder gleicher Groesse in einer der Quellen, passt: name_und_groesse, name, groesse) und ein vorschlag (verschieben, neu_rechnen, behalten, sidecar_verwaisen) mit vorschlag_text. Nur Auskunft, aendert nichts; aufraeumen geht mit quelle_aufraeumen. Recht verwalten.",
        eingabe: Schema.objekt([
            "quelle_id": ["type": "string", "description": "Quelle, z. B. qu-mediathek (GET /quellen)"],
        ], pflicht: ["quelle_id"]),
        ausgabe: Schema.ausgabe([
            "quelle_id": ["type": "string"], "gelesen_am": ["type": "string"],
            "abbild_fehlt": ["type": "integer"], "sidecar_verwaist": ["type": "integer"],
            "titel_im_katalog": ["type": "integer"], "mit_kandidat": ["type": "integer"],
            "vorschlaege": ["type": "object", "additionalProperties": ["type": "integer"]],
            "befunde": ["type": "array", "items": Schema.ausgabe([
                "pfad": ["type": "string"], "grund": ["type": "string", "enum": ["abbild_fehlt", "sidecar_verwaist"]],
                "art": ["type": "string"], "groesse": ["type": "integer"], "fehlt_seit": ["type": "string"],
                "titel": ["type": "array", "items": Schema.ausgabe([
                    "id": ["type": "string"], "titel": ["type": "string"], "jahr": ["type": "integer"], "serie": ["type": "object"],
                    "im_katalog": ["type": "boolean"], "haengt": ["type": "array", "items": ["type": "string"]],
                ], pflicht: ["id", "titel", "im_katalog"])],
                "kandidat": Schema.ausgabe([
                    "quelle_id": ["type": "string"], "pfad": ["type": "string"], "groesse": ["type": "integer"],
                    "passt": ["type": "string", "enum": ["name_und_groesse", "name", "groesse"]],
                    "datei_ids": ["type": "array", "items": ["type": "string"]],
                ], pflicht: ["quelle_id", "pfad", "groesse", "passt"]),
                "kandidaten": ["type": "integer"],
                "vorschlag": ["type": "string", "enum": ["verschieben", "neu_rechnen", "behalten", "sidecar_verwaisen"]],
                "vorschlag_text": ["type": "string"], "vorschlag_code": ["type": "string"], "vorschlag_werte": ["type": "object"],
            ], pflicht: ["pfad", "grund", "titel", "kandidaten", "vorschlag", "vorschlag_text"])],
        ], pflicht: ["quelle_id", "gelesen_am", "abbild_fehlt", "sidecar_verwaist", "titel_im_katalog", "mit_kandidat", "vorschlaege", "befunde"]),
        nurLesend: true, idempotent: true, recht: .verwalten)

    /// Ausgabe der Aktualisierungs-Werkzeuge: `Aktualisierung` (openapi.yaml).
    public static let aktualisierungAusgabe = Schema.ausgabe([
        "version": ["type": "string", "description": "laufende Fassung"],
        "kanal": ["type": ["string", "null"], "description": "Adresse der Freigabeliste; null = aus"],
        "zuletzt_geprueft": ["type": ["string", "null"]],
        "verfuegbar": ["type": ["object", "null"], "description": "neuere Fassung: version, datum, hinweis"],
        "zustand": ["type": "string", "enum": ["keine", "verfuegbar", "laeuft", "fertig", "fehlgeschlagen"]],
        "schritt": ["type": "string"], "prozent": ["type": "integer"],
        "grund": ["type": "string", "description": "warum fehlgeschlagen (kanal_nicht_erreichbar, pruefsumme_falsch, signatur_falsch ...)"],
        "detail": ["type": "string"],
        "weg": ["type": "string", "enum": ["automatisch", "selbst", "von_hand"]],
        "neustart_noetig": ["type": "boolean"], "hinweis": ["type": "string"],
        "wartet_bis": ["type": "string", "description": "Schritt warten: so lange wartet der Server hoechstens auf das Ende der Streams"],
        "neustart_um": ["type": "string", "description": "Schritt ankuendigung: ab dann spielt der Server ein und startet neu"],
    ], pflicht: ["version", "zustand", "weg"])

    static let diagnosePunkt: JSONWert = Schema.objekt([
        "bereich": ["type": "string", "enum": ["system", "dienst", "ordner", "netz", "bonjour", "speicher", "log"]],
        "name": ["type": "string"], "stand": ["type": "string", "enum": ["ok", "hinweis", "problem"]],
        "text": ["type": "string"], "naechster_schritt": ["type": "string", "description": "was zu tun ist (fehlt bei ok)"],
    ], pflicht: ["bereich", "name", "stand", "text"])

    public static let diagnose = Beschreibung(
        name: Name.diagnose, titel: "Server pruefen (Diagnose)",
        text: "Prueft System, Dienst, Ordner und Rechte (Daten, Quellen, Sicherung), Netz, Bonjour, Speicher und die letzten Warnungen im Log; je Punkt stand ok, hinweis oder problem und, wo noetig, naechster_schritt. Enthaelt keine Geheimnisse (keine Tokens, Schluessel, Kopplungscodes). Erster Schritt, wenn ein Nutzer ein Problem mit Installation oder Betrieb schildert; Probleme zuerst angehen, Hinweise danach. Aendert nichts. Braucht das Recht verwalten.",
        eingabe: Schema.objekt([:]),
        ausgabe: Schema.objekt([
            "version": ["type": "string"], "system": ["type": "string"], "zeit": ["type": "string"],
            "probleme": ["type": "integer"], "hinweise": ["type": "integer"],
            "punkte": ["type": "array", "items": diagnosePunkt],
            "warnungen": ["type": "array", "items": ["type": "string"], "description": "letzte Warnungen und Fehler des Logs, geschwaerzt"],
        ], pflicht: ["version", "system", "zeit", "probleme", "hinweise", "punkte", "warnungen"]),
        nurLesend: true, idempotent: true, recht: .verwalten)

    public static let berichtErstellen = Beschreibung(
        name: Name.berichtErstellen, titel: "Fehlerbericht fuer GitHub erstellen",
        text: "Erstellt einen fertigen Fehlerbericht (Markdown) fuer ein GitHub-Issue: Beschreibung, Umgebung, Diagnose als Tabelle, letzte Warnungen. Tokens, Kopplungscodes, Schluesselwerte, Nutzernamen in Pfaden, Rechnername und IP-Adressen sind entfernt. Dem Nutzer den Text zeigen und ihn selbst einreichen lassen (https://github.com/cinevia-app/cinevia/issues); nichts ohne sein Ja senden. Aendert nichts. Braucht das Recht verwalten.",
        eingabe: Schema.objekt(["beschreibung": ["type": "string", "description": "was der Nutzer getan, erwartet und erlebt hat, in seinen Worten"]]),
        ausgabe: Schema.objekt(["titel": ["type": "string", "description": "Vorschlag fuer den Titel des Issues"],
                                "text": ["type": "string", "description": "Inhalt des Issues (Markdown)"]], pflicht: ["titel", "text"]),
        nurLesend: true, idempotent: true, recht: .verwalten)

    public static let zustand = Beschreibung(
        name: Name.zustand, titel: "Zustand des Servers (Einstieg)",
        text: "Kurzer Ueberblick als erster Schritt in jedem Gespraech ueber Cinevia: Version, ob der Server eingerichtet ist, Quellen (erreichbar, Dateien), Zahl der Titel, wie viele Titel noch zu pruefen sind, wie viele Geraete auf die Kopplung warten (ohne Code), Begleitton (an/aus, wie viele Fassungen ihn haben) und offene Hinweise der Diagnose (ohne Log). naechste_schritte nennt, was als Naechstes sinnvoll ist (einrichten, Quelle waehlen, Geraet koppeln, Begleitton, Zuordnungen pruefen). Erklaerungen: Ressourcen cinevia://hilfe/{thema}, Prompt cinevia_einfuehrung. Enthaelt keine Geheimnisse. Aendert nichts. Braucht das Recht lesen.",
        eingabe: Schema.objekt(["sprache": Schema.sprache]),
        ausgabe: Schema.ausgabe([
            "version": ["type": "string"],
            "einrichtung": ["type": "string", "enum": ["fertig", "offen"], "description": "fertig, sobald es einen Zugang mit dem Recht verwalten gibt"],
            "quellen": ["type": "array", "items": Schema.ausgabe([
                "id": ["type": "string"], "name": ["type": "string"], "erreichbar": ["type": "boolean"], "dateien": ["type": "integer"],
            ], pflicht: ["id", "name", "erreichbar"])],
            "titel": ["type": "integer", "description": "Titel im Katalog (Filme, Folgen, Extras)"],
            "zu_pruefen": ["type": "integer", "description": "Titel mit Status offen oder vorschlag"],
            "kopplungen_wartend": ["type": "integer", "description": "Geraete, die gerade auf die Kopplung warten (Code: kopplungen_wartend oder am Server)"],
            "begleitton": Schema.ausgabe([
                "automatisch": ["type": "boolean"], "mit": ["type": "integer"], "betroffen": ["type": "integer"],
            ], pflicht: ["automatisch", "mit", "betroffen"]),
            "hinweise": ["type": "array", "items": diagnosePunkt, "description": "Punkte der Diagnose mit stand problem oder hinweis, Probleme zuerst"],
            "naechste_schritte": ["type": "array", "items": ["type": "string"]],
        ], pflicht: ["version", "einrichtung", "quellen", "titel", "kopplungen_wartend", "hinweise", "naechste_schritte"]),
        nurLesend: true, idempotent: true, recht: .lesen)

    public static let kopplungenWartend = Beschreibung(
        name: Name.kopplungenWartend, titel: "Wartende Kopplungen zeigen",
        text: "Geraete, die sich gerade koppeln wollen, mit ihrem sechsstelligen Code (wie GET /pairing): geraet_name, geraet_art, plattform, code, kennung, gueltig_bis. Dem Nutzer Code und Kennung nennen; er vergleicht die Kennung mit der auf dem Geraet und tippt den Code dort ein. Selbst koppeln oder freigeben kann dieses Werkzeug nicht. Unbekanntes Geraet: nichts tun, die Anfrage verfaellt nach 5 Minuten. Am Server per Vorgabe aus (konfiguration.json mcpKopplung). Braucht das Recht verwalten.",
        eingabe: Schema.objekt([:]),
        ausgabe: Schema.objekt([
            "eintraege": ["type": "array", "items": Schema.objekt([
                "id": ["type": "string"], "geraet_name": ["type": "string"], "geraet_art": ["type": "string"],
                "plattform": ["type": "string"], "code": ["type": "string"], "kennung": ["type": "string"],
                "gueltig_bis": ["type": "string"], "freigegeben": ["type": "boolean"],
            ], pflicht: ["id", "code", "gueltig_bis"])],
        ], pflicht: ["eintraege"]),
        nurLesend: true, idempotent: true, recht: .verwalten)

    public static let aktualisierungPruefen = Beschreibung(
        name: Name.aktualisierungPruefen, titel: "Aktualisierung des Servers pruefen",
        text: "Stand der Selbstaktualisierung (wie GET /aktualisierung): laufende Fassung, Kanal, ob eine neuere Fassung verfuegbar ist, und wie der letzte Lauf ausging (zustand, grund). Mit jetzt true liest der Server die Freigabeliste sofort (sonst taeglich im Nachtfenster). Eingespielt wird nichts. Braucht das Recht verwalten.",
        eingabe: Schema.objekt(["jetzt": ["type": "boolean", "description": "Freigabeliste jetzt lesen"]]),
        ausgabe: aktualisierungAusgabe,
        nurLesend: true, idempotent: true, recht: .verwalten)

    public static let aktualisierungEinspielen = Beschreibung(
        name: Name.aktualisierungEinspielen, titel: "Neue Fassung des Servers einspielen",
        text: "Laedt die verfuegbare Fassung, prueft SHA-256 und Signatur und spielt sie ein (wie POST /aktualisierung/einspielen); der Server startet dabei neu. Laeuft ein Stream, wartet er bis zu zehn Minuten auf dessen Ende (schritt warten, wartet_bis) und spielt sonst nicht ein (grund stream_laeuft); nur mit trotz_stream bricht die Wiedergabe kurz ab, der Neustart wird den Zuschauern vorher angekuendigt. Antwortet sofort mit zustand laeuft; den Ausgang zeigt aktualisierung_pruefen. Nur, wenn der Nutzer es ausdruecklich will, und vorher mit aktualisierung_pruefen die Fassung nennen. Braucht das Recht verwalten.",
        eingabe: Schema.objekt([
            "version": ["type": "string", "description": "erwartete Fassung aus aktualisierung_pruefen (verfuegbar.version)"],
            "trotz_stream": ["type": "boolean", "description": "nicht auf das Ende laufender Streams warten; der Neustart wird den Zuschauern 30 Sekunden vorher angekuendigt. Nur, wenn der Nutzer das ausdruecklich will"],
        ]),
        ausgabe: aktualisierungAusgabe,
        nurLesend: false, idempotent: false, recht: .verwalten)

    static let standbildSchema: JSONWert = Schema.ausgabe([
        "titel_id": ["type": "string"], "titel": ["type": "string"], "jahr": ["type": "integer"],
        "bild": ["type": "string", "description": "Pfad zum Bild (Recht verwalten), auch vor der Freigabe"],
        "breite": ["type": "integer"], "hoehe": ["type": "integer"], "sekunde": ["type": "number"],
        "freigabe": ["type": "string", "enum": ["ungeprueft", "freigegeben"]], "angelegt_am": ["type": "string"],
        "geprueft_am": ["type": "string"], "auftrag_id": ["type": "string"], "verworfen": ["type": "integer"],
    ], pflicht: ["titel_id", "titel", "bild", "freigabe", "angelegt_am", "verworfen"])

    public static let standbilderOffen = Beschreibung(
        name: Name.standbilderOffen, titel: "Offene Standbilder",
        text: "Standbilder aus eigenen Dateien, die noch niemand angesehen hat (wie GET /standbilder): je Titel die Bildadresse (bild, mit dem Token abrufbar), Masse und die Stelle in der Laufzeit. Solange ein Standbild ungeprueft ist, zeigt der Server es nicht als Hintergrund (Einstellung standbild_freigabe, Standard an; freigabe_noetig). Mit alle auch die freigegebenen. Freigeben mit standbild_freigeben, verwerfen mit standbild_verwerfen; beides nur nach Ansicht durch den Nutzer. Recht verwalten.",
        eingabe: Schema.objekt([
            "alle": ["type": "boolean", "description": "auch freigegebene Standbilder (Standard nur ungepruefte)"],
        ]),
        ausgabe: Schema.ausgabe([
            "eintraege": ["type": "array", "items": standbildSchema], "freigabe_noetig": ["type": "boolean"],
        ], pflicht: ["eintraege", "freigabe_noetig"]),
        nurLesend: true, idempotent: true, recht: .verwalten)

    public static let standbildFreigeben = Beschreibung(
        name: Name.standbildFreigeben, titel: "Standbild freigeben",
        text: "Gibt das Standbild eines Titels frei (wie POST /standbilder/{titel_id}/freigeben): danach zeigt der Server es als Hintergrund. Nur, wenn der Nutzer das Bild gesehen hat und es will; das Bild kann jede Szene des Films zeigen. Recht verwalten.",
        eingabe: Schema.objekt(["titel_id": ["type": "string", "description": "Titel, z. B. tit-12 (standbilder_offen)"]], pflicht: ["titel_id"]),
        ausgabe: standbildSchema,
        nurLesend: false, idempotent: true, recht: .verwalten)

    public static let standbildVerwerfen = Beschreibung(
        name: Name.standbildVerwerfen, titel: "Standbild verwerfen",
        text: "Verwirft das Standbild eines Titels (wie POST /standbilder/{titel_id}/verwerfen): das Bild wird geloescht, die Stelle gemerkt, und ein neuer Auftrag hintergrundbild meidet alle verworfenen Stellen (auftrag). Geht keine andere Stelle mehr, fehlt auftrag und grund sagt warum. Nur auf Wunsch des Nutzers. Recht verwalten.",
        eingabe: Schema.objekt(["titel_id": ["type": "string", "description": "Titel, z. B. tit-12 (standbilder_offen)"]], pflicht: ["titel_id"]),
        ausgabe: Schema.ausgabe([
            "titel_id": ["type": "string"], "verworfene_sekunden": ["type": "array", "items": ["type": "number"]],
            "auftrag": Schema.auftrag, "grund": ["type": "string"],
        ], pflicht: ["titel_id", "verworfene_sekunden"]),
        nurLesend: false, idempotent: false, recht: .verwalten)

    public static let gemeinsam = [genresAuflisten, serienAuflisten, serieFolgen, versatzLesen, versatzSetzen, gleicheFilmeEntscheiden,
                                   merklisteLesen, merklisteSetzen, profileAuflisten, auftraegeAnlegen, dvdsEinreihen,
                                   einstellungenLesen, einstellungenSetzen, quelleAufraeumen, auftraegeUebersicht, auftragAbbrechen,
                                   auftragWiederholen, quelleInhalt, quelleBefunde, aktualisierungPruefen, aktualisierungEinspielen,
                                   standbilderOffen, standbildFreigeben, standbildVerwerfen]
}
