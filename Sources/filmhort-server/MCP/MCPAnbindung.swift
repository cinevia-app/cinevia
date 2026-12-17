import FilmhortMCP
import FilmhortProtokoll
import Logging
import NIOCore
import NIOHTTP1
import NIOPosix

#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

/// MCP am Server: `/mcp` (Streamable HTTP, Revision 2026-07-28 und die alten mit Sitzung) ueber
/// FilmhortMCP, gegen den echten Katalog. Anmeldung wie bei REST; jedes Werkzeug prueft das Recht
/// aus protokoll/mcp.md, Abschnitt 2.
enum MCPAnbindung {
    static let pfad = "/mcp"

    static func istPfad(_ uri: String) -> Bool {
        let p = uri.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
        return p == pfad
    }

    static let anweisungen = """
        Mediathek: Katalog aller Filme und Serienfolgen ueber alle Quellen dieses Servers. Zuordnungen werden nie \
        stillschweigend geraten: jeder Titel hat den Status bestaetigt, vorschlag oder offen und sichtbare Belege. Ablauf \
        zum Pflegen: offene_zuordnungen oder titel_suchen -> titel_pruefen -> zuordnung_setzen (ergibt vorschlag) -> \
        Belege ansehen -> zuordnung_bestaetigen. Bestaetigen nur, wenn der Nutzer es will. Der Server transkodiert nie; \
        fuer fluessigere Bewegung (60 Bilder/s) oder Ton, den Geraete nicht koennen (DTS, TrueHD), auftrag_anlegen mit \
        art glaetten bzw. ton_umwandeln; ein Umwandler auf einem anderen Rechner erledigt das. Wiedergabe gibt es hier \
        noch nicht. Einstieg in jedes Gespraech: zustand (Version, Einrichtung, Quellen, naechste Schritte); Erklaerungen \
        in den Ressourcen cinevia://hilfe/{thema} (koppeln, quellen, begleitton, sicherung, aktualisierung, datenschutz), \
        gefuehrt mit den Prompts cinevia_einfuehrung und cinevia_fehlersuche.
        """

    static func transport(katalog: Katalog, zugang: Zugang? = nil, pool: NIOThreadPool, ereignisse: Ereignisse, logger: Logger,
                          erlaubteOrigins: [String]? = nil, einstellungen: Einstellungsablage? = nil, audit: Audit? = nil,
                          aktualisierer: Aktualisierer? = nil,
                          diagnoseLage: (@Sendable () async -> Diagnose.Lage)? = nil, kopplungen: Kopplungen? = nil,
                          fingerabdruck: String? = nil) -> StreamableHTTPTransport {
        let w = MCPWerkzeuge(katalog: katalog, pool: pool, zugang: zugang, einstellungen: einstellungen, audit: audit, logger: logger,
                             aktualisierer: aktualisierer, diagnoseLage: diagnoseLage, kopplungen: kopplungen, fingerabdruck: fingerabdruck)
        let server = MCPServer(
            info: ServerInfo(name: Produkt.kennung, titel: Produkt.name, version: Produkt.version),
            anweisungen: anweisungen, werkzeuge: werkzeuge(w), ressourcen: MCPRessourcen(w), prompts: MCPPrompts(w),
            protokoll: { logger.debug("MCP \($0)") })
        // Aenderungen im Katalog als notifications/resources/updated.
        ereignisse.beobachten { typ, daten in
            var uris: [String] = []
            let titel = daten["titel_id"]?.text
            switch typ {
            case Ereignistyp.titelNeu.rawValue, Ereignistyp.titelEntfernt.rawValue:
                uris = ["mediathek://katalog", "mediathek://pruefliste", "mediathek://quellen"]
            case Ereignistyp.titelGeaendert.rawValue, Ereignistyp.zuordnungGeaendert.rawValue:
                uris = ["mediathek://katalog", "mediathek://pruefliste"]
            case Ereignistyp.auftragGeaendert.rawValue:
                uris = ["mediathek://auftraege"]
            default: break
            }
            if let titel { uris.append("mediathek://titel/\(titel)") }
            for u in uris { server.ressourceGeaendert(u) }
        }
        return StreamableHTTPTransport(server: server, pfad: pfad, token: nil, erlaubteOrigins: erlaubteOrigins)
    }

    // MARK: Werkzeuge

    static let titelID: JSONWert = ["type": "string", "description": "Titel-ID aus titel_suchen, z. B. tit-12"]
    static let statusEnum: JSONWert = ["type": "string", "enum": ["bestaetigt", "vorschlag", "offen"]]
    static let identitaetSchema: JSONWert = [
        "type": "object",
        "description": "Identitaet wie in openapi.yaml (Schema Identitaet)",
        "properties": [
            "tmdb_id": ["type": "integer"], "wikidata_id": ["type": "string"], "titel": ["type": "string"],
            "originaltitel": ["type": "string"], "jahr": ["type": "integer"], "laufzeit_soll": ["type": "number"],
            "status": statusEnum, "gesperrt": ["type": "boolean"], "gesperrt_am": ["type": "string"],
            "gesperrt_von": ["type": "string"], "herkunft": ["type": "string"],
            "serie": ["type": "object"], "belege": ["type": "array", "items": ["type": "object"]],
        ],
        "required": ["titel", "status", "belege", "gesperrt"],
    ]
    static let titelKurzSchema = Werkzeugdaten.Schema.titelKurz
    static let auftragSchema = Werkzeugdaten.Schema.auftrag

    static func objekt(_ eigenschaften: [String: JSONWert], pflicht: [String] = []) -> JSONWert {
        ["type": "object", "properties": .objekt(eigenschaften), "required": .liste(pflicht.map { .text($0) }), "additionalProperties": false]
    }

    static func ausgabe(_ eigenschaften: [String: JSONWert], pflicht: [String]) -> JSONWert {
        ["type": "object", "properties": .objekt(eigenschaften), "required": .liste(pflicht.map { .text($0) })]
    }

    typealias W = Werkzeugdaten
    static let metadatenSchema: JSONWert = ["type": "object", "description": "Metadaten wie in openapi.yaml (Schema Metadaten): beschreibung, genres, laufzeit, regie, besetzung, fsk, quellen ..."]

    /// Gemeinsame Werkzeuge (Werkzeugdaten.gemeinsam) mit Rechtepruefung.
    static func gemeinsam(_ b: Werkzeugdaten.Beschreibung, _ aktion: @escaping @Sendable (JSONWert, Zugang.Token) async throws -> WerkzeugErgebnis) -> Werkzeug {
        Werkzeug(b) { a, _ in try await aktion(a, try MCPWerkzeuge.recht(b.recht, fuer: b.name)) }
    }

    static func werkzeuge(_ k: MCPWerkzeuge) -> [Werkzeug] {
        [
            Werkzeug(
                name: "titel_suchen", titel: "Titel suchen",
                beschreibung: Werkzeugtexte.titelSuchen,
                eingabe: W.Schema.titelSuchenEingabe,
                ausgabe: W.Schema.suchergebnis,
                hinweise: .lesend
            ) { a, _ in
                let t = try MCPWerkzeuge.recht(.lesen, fuer: "titel_suchen")
                let e = try await k.suchen(try MCPWerkzeuge.lies(a, W.TitelSuchenEingabe.self), profil: try await k.profil(t))
                let n = e.gesamt ?? e.eintraege.count
                let namen = e.eintraege.prefix(5).map { t in "\(t.titel)\(t.jahr.map { " (\($0))" } ?? "") [\(t.id), \(t.status)]" }
                return try MCPWerkzeuge.ergebnis(e, n == 0 ? "Keine Treffer." : "\(n) Treffer: " + namen.joined(separator: "; "))
            },

            Werkzeug(
                name: "titel_pruefen", titel: "Titel pruefen",
                beschreibung: Werkzeugtexte.titelPruefen,
                eingabe: objekt(["titel_id": titelID, "sprache": W.Schema.sprache], pflicht: ["titel_id"]),
                ausgabe: ausgabe([
                    "titel": ["type": "object", "properties": ["id": ["type": "string"], "art": ["type": "string"], "identitaet": identitaetSchema, "fassungen": ["type": "array", "items": ["type": "object"]], "metadaten": metadatenSchema], "required": ["id", "art", "identitaet", "fassungen"]],
                    "fortschritt": ["type": "object", "description": "Gespeicherter Wiedergabestand (openapi.yaml, Schema Fortschritt)", "properties": [
                        "titel_id": ["type": "string"], "position": ["type": "number"], "dauer": ["type": "number"], "gesehen": ["type": "boolean"],
                        "geaendert_am": ["type": "string"], "geraet_id": ["type": "string"], "datei_id": ["type": "string"],
                    ], "required": ["titel_id", "position", "gesehen", "geaendert_am"]],
                    "bewertung": ["type": "object", "properties": [
                        "status": statusEnum, "passende_belege": ["type": "integer"], "unpassende_belege": ["type": "integer"],
                        "belege_ohne_vergleich": ["type": "integer"], "hinweise": ["type": "array", "items": ["type": "string"]],
                    ], "required": ["status", "hinweise"]],
                ], pflicht: ["titel", "bewertung"]),
                hinweise: .lesend
            ) { a, _ in
                let t = try MCPWerkzeuge.recht(.lesen, fuer: "titel_pruefen")
                let e = try await k.pruefen(try MCPWerkzeuge.lies(a, W.TitelPruefenEingabe.self), profil: try await k.profil(t))
                let i = e.titel.identitaet
                return try MCPWerkzeuge.ergebnis(e, "\(i.titel) (\(i.status), \(e.titel.fassungen.count) Fassungen): \(e.bewertung.hinweise.joined(separator: " "))")
            },

            Werkzeug(
                name: "offene_zuordnungen", titel: "Offene Zuordnungen",
                beschreibung: "Liste der Titel, die noch zu pruefen sind (Status offen und/oder vorschlag), offen zuerst, darin unpassende Belege zuerst. Mit Grund je Titel. Dazu gleiche_filme: Titel, die moeglicherweise derselbe Film sind (gleiche ID, anderer Dateiname), fuer gleiche_filme_entscheiden.",
                eingabe: objekt([
                    "status": ["type": "array", "items": ["type": "string", "enum": ["offen", "vorschlag"]], "default": ["offen", "vorschlag"]],
                    "limit": ["type": "integer", "minimum": 1, "maximum": 200, "default": 50],
                ]),
                ausgabe: ausgabe([
                    "eintraege": ["type": "array", "items": ["type": "object", "properties": [
                        "titel": titelKurzSchema, "grund": ["type": "string"], "unpassende_belege": ["type": "integer"],
                    ], "required": ["titel", "grund"]]],
                    "gesamt": ["type": "integer"],
                    "je_status": ["type": "object", "properties": ["offen": ["type": "integer"], "vorschlag": ["type": "integer"]]],
                    "gleiche_filme": W.Schema.gleicheFilme,
                ], pflicht: ["eintraege", "gesamt", "je_status"]),
                hinweise: .lesend
            ) { a, _ in
                _ = try MCPWerkzeuge.recht(.lesen, fuer: "offene_zuordnungen")
                let e = try await k.offene(try MCPWerkzeuge.lies(a, W.OffeneZuordnungenEingabe.self))
                let zeilen = e.eintraege.map { x in "\(x.titel.titel)\(x.titel.jahr.map { " (\($0))" } ?? "") [\(x.titel.id), \(x.titel.status)]: \(x.grund)" }
                return try MCPWerkzeuge.ergebnis(e, "\(e.gesamt) zu pruefen.\n" + zeilen.joined(separator: "\n"))
            },

            Werkzeug(
                name: "zuordnung_setzen", titel: "Zuordnung setzen",
                beschreibung: "Setzt die Identitaet eines Titels (TMDB-ID, Wikidata-ID, Titel, Jahr, bei Folgen serie mit staffel/folge) und schreibt die Sidecar-Datei neben die Dateien. Ergebnis ist immer Status vorschlag, nie bestaetigt: danach Belege pruefen und zuordnung_bestaetigen aufrufen. Gesperrte Titel nur mit entsperren: true. Der Server holt zur TMDB-ID noch keine Daten.",
                eingabe: objekt([
                    "titel_id": titelID,
                    "tmdb_id": ["type": "integer", "minimum": 1, "description": "TMDB-ID des Films bzw. der Serie"],
                    "wikidata_id": ["type": "string", "description": "z. B. Q12345"],
                    "titel": ["type": "string"],
                    "originaltitel": ["type": "string"],
                    "jahr": ["type": "integer", "minimum": 1880, "maximum": 2100],
                    "serie": ["type": "object", "description": "Nur bei Serienfolgen", "properties": [
                        "titel": ["type": "string"], "staffel": ["type": "integer", "minimum": 0], "folge": ["type": "integer", "minimum": 0],
                        "folgentitel": ["type": "string"], "tmdb_id": ["type": "integer"],
                    ], "required": ["titel", "staffel", "folge"]],
                    "entsperren": ["type": "boolean", "default": false, "description": "Noetig, wenn der Titel bestaetigt und gesperrt ist"],
                    "notiz": ["type": "string", "description": "Begruendung, erscheint als Beleg"],
                ], pflicht: ["titel_id"]),
                ausgabe: ausgabe(["titel_id": ["type": "string"], "identitaet": identitaetSchema, "hinweis": ["type": "string"]], pflicht: ["titel_id", "identitaet"]),
                hinweise: WerkzeugHinweise(idempotent: true)
            ) { a, ktx in
                let t = try MCPWerkzeuge.recht(.pflegen, fuer: "zuordnung_setzen")
                let e = try await k.setzen(try MCPWerkzeuge.lies(a, W.ZuordnungSetzenEingabe.self), von: MCPWerkzeuge.von(ktx, t))
                let i = e.identitaet
                return try MCPWerkzeuge.ergebnis(e, "\(i.titel)\(i.jahr.map { " (\($0))" } ?? "") ist jetzt Vorschlag\(i.tmdbId.map { ", TMDB \($0)" } ?? ""). Bestaetigen mit zuordnung_bestaetigen.")
            },

            Werkzeug(
                name: "zuordnung_bestaetigen", titel: "Zuordnung bestaetigen",
                beschreibung: "Bestaetigt die vorgeschlagene Identitaet eines Titels und sperrt sie (Standard), damit Scans sie nicht mehr aendern. Lehnt ab, wenn der Status offen ist oder Belege nicht passen (dann trotz_widerspruch: true, nur nach Rueckfrage beim Nutzer).",
                eingabe: objekt([
                    "titel_id": titelID,
                    "sperren": ["type": "boolean", "default": true],
                    "trotz_widerspruch": ["type": "boolean", "default": false, "description": "Auch bestaetigen, wenn Belege nicht passen"],
                ], pflicht: ["titel_id"]),
                ausgabe: ausgabe(["titel_id": ["type": "string"], "identitaet": identitaetSchema, "hinweis": ["type": "string"]], pflicht: ["titel_id", "identitaet"]),
                hinweise: WerkzeugHinweise(idempotent: true)
            ) { a, ktx in
                let t = try MCPWerkzeuge.recht(.pflegen, fuer: "zuordnung_bestaetigen")
                let e = try await k.bestaetigen(try MCPWerkzeuge.lies(a, W.ZuordnungBestaetigenEingabe.self), von: MCPWerkzeuge.von(ktx, t))
                return try MCPWerkzeuge.ergebnis(e, "\(e.identitaet.titel) ist bestaetigt\(e.identitaet.gesperrt ? " und gesperrt" : "").")
            },

            Werkzeug(
                name: "quelle_scannen", titel: "Quelle scannen",
                beschreibung: "Liest eine Quelle sofort neu ein (neue, geaenderte, entfernte Dateien, Technik, Titel), als Auftrag art scan wie POST /quellen/{id}/scannen, und wartet auf das Ende; laeuft fuer die Quelle schon ein Scan, ist das ein Fehler mit dessen Kennung. Meldet Fortschritt (notifications/progress), wenn der Client ein progressToken schickt. Quellen: Ressource mediathek://quellen.",
                eingabe: objekt([
                    "quelle_id": ["type": "string", "description": "z. B. qu-filme (Ressource mediathek://quellen)"],
                    "pfad": ["type": "string", "description": "Nur diesen Unterordner, relativ zur Quelle; Dateien ausserhalb bleiben unberuehrt"],
                    "pruefsummen": ["type": "boolean", "default": false, "description": "Danach SHA-256 fuer Dateien ohne Pruefsumme rechnen (Stunden; im Nachtfenster, abbrechbar). Das Werkzeug kehrt nach dem Einlesen zurueck, den Stand zeigt mediathek://auftraege"],
                ], pflicht: ["quelle_id"]),
                ausgabe: ausgabe(["auftrag": auftragSchema], pflicht: ["auftrag"]),
                hinweise: WerkzeugHinweise(idempotent: true)
            ) { a, ktx in
                _ = try MCPWerkzeuge.recht(.pflegen, fuer: "quelle_scannen")
                let auftrag = try await k.scannen(try MCPWerkzeuge.lies(a, W.QuelleScannenEingabe.self), melde: ktx.fortschritt)
                return try MCPWerkzeuge.ergebnis(W.AuftragAusgabe(auftrag: auftrag), "Scan \(auftrag.quelleId ?? "?"): \(auftrag.meldung ?? "fertig").")
            },

            Werkzeug(
                name: "auftrag_anlegen", titel: "Auftrag anlegen",
                beschreibung: "Legt einen Auftrag fuer den Umwandler an (ein Programm auf einem anderen Rechner; der Server selbst wandelt nie um). glaetten: Bewegung glaetten auf parameter.bildrate (Standard 60 Bilder/s), Ergebnis ist eine zweite Fassung mit Bezeichnung \"60 fps\". ton_umwandeln: DTS, DTS-HD und TrueHD nach ziel.audio (z. B. eac3), Video und uebrige Spuren bleiben; parameter.spuren waehlt Spuren aus technik.audio. video_umwandeln: DVD-Titel (MPEG-2, Hauptfilm oder Folge) nach H.264 in MKV fuer Geraete ohne MPEG-2 (Apple TV), Ton kopiert, Untertitel und Kapitel aus der DVD, Fassung \"umgewandelt\"; Vergabe im Nachtfenster des Servers, angefangene Titel zuerst. untertitel_erkennen: eine Bildspur (PGS, VobSub) einer Datei per OCR (tesseract am Umwandler) als WebVTT-Datei neben der Datei, danach eine Textspur ab 10001; datei_id und parameter.spur noetig. Ein gleicher offener Auftrag wird nicht doppelt angelegt.",
                eingabe: objekt([
                    "art": ["type": "string", "enum": ["glaetten", "ton_umwandeln", "video_umwandeln", "untertitel_erkennen"]],
                    "titel_id": titelID,
                    "datei_id": ["type": "string", "description": "Fassung (dat-...), sonst die Original-Fassung des Titels"],
                    "ziel": ["type": "object", "properties": [
                        "container": ["type": "string", "enum": ["mkv", "mp4"]],
                        "video": ["type": "string", "enum": ["hevc", "h264"], "description": "Nur glaetten"],
                        "audio": ["type": "string", "enum": ["eac3", "ac3", "aac", "flac", "pcm"], "description": "Pflicht bei ton_umwandeln"],
                    ], "additionalProperties": false],
                    "parameter": ["type": "object", "description": "glaetten: bildrate (24 bis 120). ton_umwandeln: spuren (Liste von Spurnummern), kanaele (1 bis 8). video_umwandeln (DVD-Titel nach H.264): crf (10 bis 30, Standard 18), preset (libx264), nur_sekunden (Probe). untertitel_erkennen: spur (Nummer in technik.untertitel), sprache (ISO 639-2/B, sonst die der Spur)"],
                ], pflicht: ["art"]),
                ausgabe: ausgabe(["auftrag": auftragSchema], pflicht: ["auftrag"]),
                hinweise: WerkzeugHinweise(idempotent: true)
            ) { a, _ in
                _ = try MCPWerkzeuge.recht(.pflegen, fuer: "auftrag_anlegen")
                let (auftrag, neu) = try await k.auftragAnlegen(try MCPWerkzeuge.lies(a, W.AuftragAnlegenEingabe.self))
                return try MCPWerkzeuge.ergebnis(W.AuftragAusgabe(auftrag: auftrag),
                                                 "Auftrag \(auftrag.id) (\(auftrag.art.rawValue)) \(neu ? "angelegt" : "gab es schon"): \(auftrag.meldung ?? auftrag.status.rawValue).")
            },

            gemeinsam(W.auftraegeAnlegen) { a, _ in
                let r = try await k.stapelAnlegen(try MCPWerkzeuge.lies(a, AuftragsStapel.self))
                return try MCPWerkzeuge.ergebnis(r, Werkzeugtexte.stapel(r))
            },

            gemeinsam(W.dvdsEinreihen) { a, _ in
                let r = try await k.einreihen(try MCPWerkzeuge.lies(a, Einreihen.self))
                return try MCPWerkzeuge.ergebnis(r, Werkzeugtexte.einreihung(r))
            },

            gemeinsam(W.quelleInhalt) { a, _ in
                let r = try await k.quelleInhalt(try MCPWerkzeuge.lies(a, W.QuelleInhaltEingabe.self))
                return try MCPWerkzeuge.ergebnis(r, "\(r.eintraege.count) Dateien\(r.weiter.map { ", weitere mit nach \($0)" } ?? "").")
            },

            gemeinsam(W.standbilderOffen) { a, _ in
                let r = try await k.standbilderOffen(try MCPWerkzeuge.lies(a, StandbilderOffenEingabe.self))
                let liste = r.eintraege.prefix(10).map { "\($0.titelId) \($0.titel) (\($0.freigabe))" }.joined(separator: ", ")
                return try MCPWerkzeuge.ergebnis(r, "\(r.eintraege.count) Standbilder\(r.freigabeNoetig ? "" : " (Freigabe ausgeschaltet: der Server zeigt sie sofort)")\(liste.isEmpty ? "" : ": " + liste).")
            },

            gemeinsam(W.standbildFreigeben) { a, t in
                let s = try await k.standbildFreigeben(try MCPWerkzeuge.lies(a, StandbildEingabe.self), von: t)
                return try MCPWerkzeuge.ergebnis(s, "Standbild von \(s.titel) (\(s.titelId)) ist freigegeben und wird als Hintergrund gezeigt.")
            },

            gemeinsam(W.standbildVerwerfen) { a, t in
                let r = try await k.standbildVerwerfen(try MCPWerkzeuge.lies(a, StandbildEingabe.self), von: t)
                return try MCPWerkzeuge.ergebnis(r, "Standbild von \(r.titelId) verworfen; " + (r.auftrag.map { "neuer Auftrag \($0.id) meidet \(r.verworfeneSekunden.count) verworfene Stellen." } ?? "kein neuer Auftrag: \(r.grund ?? "?")."))
            },

            gemeinsam(W.quelleBefunde) { a, _ in
                let r = try await k.quelleBefunde(try MCPWerkzeuge.lies(a, QuelleBefundeEingabe.self))
                let v = r.vorschlaege.sorted { $0.key < $1.key }.map { "\($0.value) \($0.key)" }.joined(separator: ", ")
                return try MCPWerkzeuge.ergebnis(r, "\(r.befunde.count) Befunde (\(r.abbildFehlt) abbild_fehlt, \(r.sidecarVerwaist) sidecar_verwaist), \(r.titelImKatalog) Titel im Katalog, \(r.mitKandidat) mit Kandidat\(v.isEmpty ? "" : "; Vorschlaege: " + v).")
            },

            gemeinsam(W.quelleAufraeumen) { a, _ in
                let r = try await k.aufraeumen(try MCPWerkzeuge.lies(a, QuelleAufraeumenEingabe.self))
                return try MCPWerkzeuge.ergebnis(r, Werkzeugtexte.aufraeumen(r))
            },

            gemeinsam(W.auftraegeUebersicht) { _, _ in
                let u = try await k.uebersicht()
                return try MCPWerkzeuge.ergebnis(u, Werkzeugtexte.uebersicht(u))
            },

            gemeinsam(W.auftragAbbrechen) { a, _ in
                let x = try await k.abbrechen(try MCPWerkzeuge.lies(a, W.AuftragIdEingabe.self).auftragId)
                return try MCPWerkzeuge.ergebnis(W.AuftragAusgabe(auftrag: x), Werkzeugtexte.auftrag(x, "abgebrochen"))
            },

            gemeinsam(W.auftragWiederholen) { a, t in
                let (x, neu) = try await k.wiederholen(try MCPWerkzeuge.lies(a, W.AuftragIdEingabe.self).auftragId, von: t)
                return try MCPWerkzeuge.ergebnis(W.AuftragWiederholenAusgabe(auftrag: x, neu: neu),
                                                 Werkzeugtexte.auftrag(x, neu ? "neu angelegt" : "ist schon offen"))
            },

            gemeinsam(W.einstellungenLesen) { _, _ in
                let e = try k.einstellungenLesen()
                return try MCPWerkzeuge.ergebnis(e, Werkzeugtexte.einstellungen(e))
            },

            gemeinsam(W.einstellungenSetzen) { a, t in
                let (e, geaendert) = try k.einstellungenSetzen(try MCPWerkzeuge.lies(a, EinstellungenAenderung.self), von: t)
                return try MCPWerkzeuge.ergebnis(e, Werkzeugtexte.einstellungen(e, geaendert: geaendert))
            },

            Werkzeug(
                name: "pruefbericht_lesen", titel: "Pruefberichte lesen",
                beschreibung: "Pruefberichte eines Titels, neueste zuerst: wie eine Fassung auf einem Geraetemodell mit einer App-Version wiedergegeben wurde (ergebnis bestanden|abweichungen|nicht_geprueft, abweichungen mit merkmal, soll, ist). Disc-Menues werden nie geprueft (menues immer nicht_geprueft). Optional nach modell oder datei_id filtern.",
                eingabe: objekt([
                    "titel_id": titelID,
                    "modell": ["type": "string", "description": "Nur dieses Geraetemodell, z. B. \"Apple TV 4K (3. Generation)\""],
                    "datei_id": ["type": "string", "description": "Nur diese Fassung"],
                ], pflicht: ["titel_id"]),
                ausgabe: ausgabe([
                    "titel_id": ["type": "string"],
                    "berichte": ["type": "array", "items": ["type": "object", "description": "openapi.yaml, Schema Pruefbericht"]],
                    "letzte_pruefung": ["type": ["object", "null"], "properties": [
                        "bericht_id": ["type": "string"], "datei_id": ["type": "string"], "geprueft_am": ["type": "string"],
                        "modell": ["type": "string"], "ergebnis": ["type": "string", "enum": ["bestanden", "abweichungen", "nicht_geprueft"]],
                    ]],
                ], pflicht: ["titel_id", "berichte"]),
                hinweise: .lesend
            ) { a, _ in
                _ = try MCPWerkzeuge.recht(.lesen, fuer: "pruefbericht_lesen")
                let e = try await k.pruefberichteLesen(try MCPWerkzeuge.lies(a, W.PruefberichtLesenEingabe.self))
                let zeilen = e.berichte.map { b in
                    "\(b.geraet.modell), \(b.software.name) \(b.software.version), \(b.dateiId): \(b.ergebnis.rawValue)"
                        + (b.abweichungen.isEmpty ? "" : " (" + b.abweichungen.map(\.merkmal).joined(separator: ", ") + ")")
                }
                return try MCPWerkzeuge.ergebnis(e, "\(e.berichte.count) Pruefbericht(e) zu \(e.titelId).\n" + zeilen.joined(separator: "\n"))
            },

            gemeinsam(W.genresAuflisten) { a, _ in
                let g = try await k.genres(try MCPWerkzeuge.lies(a, W.GenresEingabe.self))
                return try MCPWerkzeuge.ergebnis(g, Werkzeugtexte.genres(g))
            },
            gemeinsam(W.serienAuflisten) { a, t in
                let l = try await k.serien(try MCPWerkzeuge.lies(a, W.SerienEingabe.self), profil: try await k.profil(t))
                return try MCPWerkzeuge.ergebnis(l, Werkzeugtexte.serien(l))
            },
            gemeinsam(W.serieFolgen) { a, t in
                let l = try await k.folgen(try MCPWerkzeuge.lies(a, W.SerieFolgenEingabe.self), profil: try await k.profil(t))
                return try MCPWerkzeuge.ergebnis(l, Werkzeugtexte.folgen(l))
            },
            gemeinsam(W.versatzLesen) { a, t in
                let v = try await k.versatzLesen(try MCPWerkzeuge.lies(a, W.VersatzLesenEingabe.self), profil: try await k.profil(t))
                return try MCPWerkzeuge.ergebnis(v, Werkzeugtexte.versatz(v))
            },
            gemeinsam(W.versatzSetzen) { a, t in
                let v = try await k.versatzSetzen(try MCPWerkzeuge.lies(a, W.VersatzSetzenEingabe.self), geraet: t.geraet, profil: try await k.profil(t))
                return try MCPWerkzeuge.ergebnis(v, "Gesetzt: " + Werkzeugtexte.versatz(v))
            },
            gemeinsam(W.gleicheFilmeEntscheiden) { a, _ in
                let r = try await k.gleicheEntscheiden(try MCPWerkzeuge.lies(a, W.GleicheFilmeEingabe.self))
                return try MCPWerkzeuge.ergebnis(r, Werkzeugtexte.gleiche(r))
            },
            gemeinsam(W.diagnose) { _, _ in
                let e = try await k.diagnose()
                return try MCPWerkzeuge.ergebnis(e, Diagnose.kurz(e) + "\n\n" + Diagnose.schwaerzen(Diagnose.text(e)))
            },
            gemeinsam(W.berichtErstellen) { a, _ in
                let b = try MCPWerkzeuge.lies(a, BerichtEingabe.self)
                let e = try await k.diagnose()
                let erstes = e.punkte.first { $0.stand == .problem } ?? e.punkte.first { $0.stand == .hinweis }
                let titel = Diagnose.schwaerzen("\(Produkt.name) \(e.version): " + (erstes.map { "\($0.name): \($0.text)" } ?? "Problem beim Betrieb"))
                let text = Diagnose.bericht(e, beschreibung: b.beschreibung)
                return try MCPWerkzeuge.ergebnis(Bericht(titel: String(titel.prefix(120)), text: text), text)
            },
            gemeinsam(W.kopplungenWartend) { _, t in
                let l = try k.kopplungenWartend(von: t)
                let jetzt = Posix.jetzt
                let zeilen = l.eintraege.map { e in
                    "\(KopplungBefehl.geraet(e)): Code \(e.code), Kennung \(e.kennung ?? "-"), noch \(KopplungBefehl.restzeit(max(0, (Zeitformat.ausISO(e.gueltigBis) ?? jetzt) - jetzt)))"
                }
                return try MCPWerkzeuge.ergebnis(l, l.eintraege.isEmpty ? "Kein Geraet wartet auf die Kopplung."
                    : "\(l.eintraege.count) Geraet(e) warten auf die Kopplung. Code am Geraet eingeben, vorher die Kennung vergleichen.\n" + zeilen.joined(separator: "\n"))
            },
            gemeinsam(W.zustand) { a, _ in
                let sprache = MCPSprache.waehle(a["sprache"]?.text)
                let z = try await k.zustand(sprache: sprache)
                return try MCPWerkzeuge.ergebnis(z, z.text(sprache))
            },
            gemeinsam(W.aktualisierungPruefen) { a, _ in
                let s = try await k.aktualisierungPruefen(try MCPWerkzeuge.lies(a, W.AktualisierungPruefenEingabe.self).jetzt ?? false)
                return try MCPWerkzeuge.ergebnis(s, Werkzeugtexte.aktualisierung(s))
            },

            gemeinsam(W.aktualisierungEinspielen) { a, t in
                let e = try MCPWerkzeuge.lies(a, AktualisierungEinspielen.self)
                let s = try k.aktualisierungEinspielen(e.version, von: t.id, trotzStream: e.trotzStream ?? false)
                return try MCPWerkzeuge.ergebnis(s, Werkzeugtexte.aktualisierung(s))
            },

            gemeinsam(W.merklisteLesen) { a, t in
                let l = try await k.merklisteLesen(try MCPWerkzeuge.lies(a, W.MerklisteLesenEingabe.self), profil: try await k.profil(t))
                return try MCPWerkzeuge.ergebnis(l, Werkzeugtexte.merkliste(l))
            },
            gemeinsam(W.merklisteSetzen) { a, t in
                let e = try await k.merklisteSetzen(try MCPWerkzeuge.lies(a, W.MerklisteSetzenEingabe.self), konto: try await k.profil(t).konto)
                return try MCPWerkzeuge.ergebnis(e, Werkzeugtexte.merkliste(e))
            },
            gemeinsam(W.profileAuflisten) { _, t in
                let p = try await k.profil(t), kat = k.katalog
                let r = W.ProfileAuflistenAusgabe(eintraege: try await k.imPool { try kat.profile().map(\.protokoll) }, aktiv: p.id)
                return try MCPWerkzeuge.ergebnis(r, Werkzeugtexte.profile(r))
            },
        ]
    }
}

/// Ressourcen nach protokoll/mcp.md, Abschnitt 3, soweit der Server sie hat (ohne Geraete).
struct MCPRessourcen: RessourcenQuelle {
    let w: MCPWerkzeuge
    init(_ w: MCPWerkzeuge) { self.w = w }

    func ressourcen() async -> [Ressource] {
        [
            Ressource(uri: "mediathek://katalog", name: "katalog", titel: "Katalog", beschreibung: "Alle Titel in Kurzform mit Status und Verfuegbarkeit"),
            Ressource(uri: "mediathek://pruefliste", name: "pruefliste", titel: "Pruefliste", beschreibung: "Titel mit Status offen oder vorschlag"),
            Ressource(uri: "mediathek://quellen", name: "quellen", titel: "Quellen", beschreibung: "Quellen mit Erreichbarkeit und Zahl der Dateien"),
            Ressource(uri: "mediathek://auftraege", name: "auftraege", titel: "Auftraege", beschreibung: "Auftraege fuer den Umwandler, neueste zuerst"),
        ] + Hilfe.themen.map { t in
            let sprache = MCPSprache.waehle(nil)
            return Ressource(uri: Hilfe.uri(t.name), name: "hilfe_\(t.name)", titel: t.titel(sprache), beschreibung: t.kurz(sprache), mimeType: "text/markdown")
        }
    }

    func vorlagen() async -> [RessourcenVorlage] {
        [RessourcenVorlage(uriVorlage: "mediathek://titel/{titel_id}", name: "titel", titel: "Titel", beschreibung: "Titel mit Identitaet, Belegen, Fassungen und Technik"),
         RessourcenVorlage(uriVorlage: Hilfe.praefix + "{thema}", name: "hilfe", titel: "Hilfe",
                           beschreibung: "Hilfe zu Cinevia als Markdown; thema: " + Hilfe.themen.map(\.name).joined(separator: ", ")
                               + ". Sprache nach Accept-Language oder ?sprache=en", mimeType: "text/markdown")]
    }

    func lies(uri: String) async throws -> [RessourcenInhalt] {
        guard MCPAufrufer.token?.darf(.lesen) == true else { throw RPCFehler.ressourceFehlt(uri) }
        if let (thema, sprache) = Hilfe.zerlege(uri) {
            return [RessourcenInhalt(uri: uri, mimeType: "text/markdown", text: thema.text(sprache ?? MCPSprache.waehle(nil)))]
        }
        let wert: JSONWert?
        do {
            switch uri {
            case "mediathek://katalog":
                let k = w.katalog
                let titel = try await w.imPool { try k.titelSuchen(suche: nil, status: [], art: nil, serie: nil, limit: Int.max, ab: 0, erreichbar: k.erreichbarkeit()).eintraege }
                wert = try JSONWert.aus(Werkzeugdaten.Katalog(stand: Zeitformat.iso(Posix.jetzt), titel: titel))
            case "mediathek://pruefliste": wert = try JSONWert.aus(await w.offene(.init(limit: 500)))
            case "mediathek://quellen": wert = try JSONWert.aus(Liste(await w.quellen()))
            case "mediathek://auftraege": wert = try JSONWert.aus(await w.auftraege())
            default:
                let praefix = "mediathek://titel/"
                guard uri.hasPrefix(praefix), !uri.dropFirst(praefix.count).contains("/") else { throw RPCFehler.ressourceFehlt(uri) }
                wert = try await w.titel(String(uri.dropFirst(praefix.count))).map(JSONWert.aus)
            }
        } catch is WerkzeugFehler {
            throw RPCFehler.ressourceFehlt(uri)
        }
        guard let wert else { throw RPCFehler.ressourceFehlt(uri) }
        return [RessourcenInhalt(uri: uri, text: wert.jsonText(huebsch: true))]
    }
}

// MARK: - HTTP

/// Schreibt Teile einer SSE-Antwort aus einer Task in den Kanal.
final class KanalSchreiber: StromSchreiber {
    let kanal: Channel
    init(_ kanal: Channel) { self.kanal = kanal }

    func schreibe(_ daten: Data) -> Bool {
        guard kanal.isActive else { return false }
        kanal.writeAndFlush(HTTPServerResponsePart.body(.byteBuffer(kanal.allocator.buffer(bytes: daten))), promise: nil)
        return true
    }
}

extension AnfrageHandler {
    /// `/mcp`: Token pruefen (Recht `lesen`), dann an den Transport. Die Werkzeuge pruefen ihr Recht
    /// selbst (`MCPAufrufer.token`).
    func mcp(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ inhalt: [UInt8]) {
        guard let transport = dienste.mcp else {
            return fehler(context, k, .notFound, "nicht_gefunden", Meldung("mcp_aus"))
        }
        guard let geheimnis = Self.bearer(k.headers) else {
            return nichtAngemeldet(context, k, Meldung("token_fehlt"))
        }
        let zugang = dienste.zugang
        imPool(context, k, { try zugang.pruefen(geheimnis, jetzt: Posix.jetzt) }) { token in
            guard let token else { return self.nichtAngemeldet(context, k, Meldung("token_ungueltig")) }
            guard token.darf(.lesen) else {
                return self.fehler(context, k, .forbidden, "recht_fehlt", Meldung("recht_noetig", ["recht": .text("lesen")]))
            }
            var kopf: [String: String] = [:]
            for (n, v) in k.headers {
                let n = n.lowercased()
                kopf[n] = kopf[n].map { $0 + ", " + v } ?? v
            }
            // Bearer pruefen wir; der Transport soll ihn nicht mit einem festen Wert vergleichen.
            kopf["authorization"] = nil
            let anfrage = HTTPAnfrage(methode: k.method.rawValue, pfad: k.uri, kopf: kopf, koerper: Data(inhalt))
            let p = context.eventLoop.makePromise(of: HTTPAntwort.self)
            let sprache = k.headers.first(name: "accept-language")
            p.completeWithTask {
                await MCPAufrufer.$token.withValue(token) {
                    await MCPAufrufer.$acceptLanguage.withValue(sprache) { await transport.bearbeite(anfrage) }
                }
            }
            p.futureResult.assumeIsolated().whenSuccess { a in self.mcpAntwort(context, k, a, token) }
        }
    }

    private func mcpAntwort(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ a: HTTPAntwort, _ token: Zugang.Token) {
        var h = HTTPHeaders()
        for (n, v) in a.kopf { h.add(name: n, value: v) }
        let status = HTTPResponseStatus(statusCode: a.status)
        switch a.inhalt {
        case let .daten(d):
            antworte(context, k, status, h, koerper: Array(d))
        case let .strom(erzeuger):
            h.replaceOrAdd(name: "cache-control", value: "no-store")
            schreibeKopf(context, k, status, h)
            context.flush()
            let schreiber = KanalSchreiber(context.channel)
            let schleife = context.eventLoop
            let fertig = schleife.makePromise(of: Void.self)
            fertig.completeWithTask { await MCPAufrufer.$token.withValue(token) { await erzeuger(schreiber) } }
            fertig.futureResult.assumeIsolated().whenComplete { _ in
                guard context.channel.isActive else { return }
                self.beende(context, k, status: status, bytes: 0)
            }
        }
    }
}

/// Ein- und Ausgabe von `bericht_erstellen`.
struct BerichtEingabe: Decodable { var beschreibung: String? }
struct Bericht: Codable { var titel: String; var text: String }
