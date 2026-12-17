import FilmhortMCP
#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif
import FilmhortProtokoll

/// Die Werkzeuge aus protokoll/mcp.md gegen den In-Memory-Katalog.
/// Schemas hier sind die Quelle; mcp.md zeigt dieselben (per `mcp-beispielserver --werkzeuge` erzeugt).
public enum Werkzeuge {
    // MARK: Schema-Bausteine

    static let titelID: JSONWert = ["type": "string", "description": "Titel-ID aus titel_suchen, z. B. tit-0001"]
    static let geraetFeld: JSONWert = ["type": "string", "description": "Geraete-ID oder Name, z. B. \"Wohnzimmer\" (Liste: Ressource mediathek://geraete)"]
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
    static let titelKurzSchema = W.Schema.titelKurz
    static let auftragSchema = W.Schema.auftrag
    static let ergebnisEnum: JSONWert = ["type": "string", "enum": ["bestanden", "abweichungen", "nicht_geprueft"]]
    static let pruefberichtSchema: JSONWert = [
        "type": "object",
        "properties": [
            "id": ["type": "string"], "titel_id": ["type": "string"], "datei_id": ["type": "string"],
            "playlists": ["type": "array", "items": ["type": "string"]], "geprueft_am": ["type": "string"],
            "pruefplan": ["type": ["string", "null"]],
            "geraet": ["type": "object", "properties": [
                "geraet_id": ["type": ["string", "null"]], "modell": ["type": "string"], "art": ["type": "string"],
                "ausgabe": ["type": ["string", "null"]],
            ], "required": ["modell"]],
            "software": ["type": "object", "properties": [
                "name": ["type": "string"], "version": ["type": "string"], "system": ["type": ["string", "null"]],
                "engine": ["type": ["string", "null"]],
            ], "required": ["name", "version"]],
            "ebenen": ["type": "array", "items": ["type": "string", "enum": ["innen", "referenzvergleich", "referenz_disc", "aussen"]]],
            "ergebnis": ergebnisEnum,
            "abweichungen": ["type": "array", "items": ["type": "object", "properties": [
                "merkmal": ["type": "string"], "soll": [:], "ist": [:], "schwere": ["type": "string", "enum": ["muss", "soll"]],
                "playlist": ["type": ["string", "null"]], "zeit": ["type": ["number", "null"]],
                "spur": ["type": ["integer", "null"]], "meldung": ["type": ["string", "null"]],
            ], "required": ["merkmal", "soll", "ist"]]],
            "nicht_geprueft": ["type": "array", "items": ["type": "object", "properties": [
                "merkmal": ["type": "string"], "grund": ["type": "string"],
            ], "required": ["merkmal", "grund"]]],
            "menues": ["type": "string", "enum": ["nicht_geprueft"]],
        ],
        "required": ["datei_id", "geprueft_am", "geraet", "software", "ebenen", "ergebnis", "abweichungen", "menues"],
    ]
    static let zustandSchema: JSONWert = [
        "type": "object",
        "properties": [
            "status": ["type": "string", "enum": ["leer", "laedt", "spielt", "pausiert", "beendet", "fehler"]],
            "titel_id": ["type": "string"], "datei_id": ["type": "string"], "position": ["type": "number"],
            "dauer": ["type": "number"], "audio_spur": ["type": "integer"], "untertitel_spur": ["type": "integer"],
            "lautstaerke": ["type": "number"], "zeit": ["type": "string"],
        ],
        "required": ["status", "zeit"],
    ]

    static func objekt(_ eigenschaften: [String: JSONWert], pflicht: [String] = []) -> JSONWert {
        ["type": "object", "properties": .objekt(eigenschaften), "required": .liste(pflicht.map { .text($0) }), "additionalProperties": false]
    }

    static func ausgabe(_ eigenschaften: [String: JSONWert], pflicht: [String]) -> JSONWert {
        ["type": "object", "properties": .objekt(eigenschaften), "required": .liste(pflicht.map { .text($0) })]
    }

    /// Argumente in den Eingabetyp aus FilmhortProtokoll; Fehler als Werkzeugfehler mit Feldpfad.
    static func lies<T: Decodable>(_ a: JSONWert, _ typ: T.Type) throws -> T {
        do { return try a.als(T.self) } catch let f as DecodingError {
            switch f {
            case .keyNotFound(let k, let c): throw WerkzeugFehler("Argument \(pfad(c.codingPath + [k])) fehlt.")
            case .typeMismatch(_, let c), .valueNotFound(_, let c), .dataCorrupted(let c):
                throw WerkzeugFehler("Argument \(pfad(c.codingPath)) passt nicht: \(c.debugDescription)")
            @unknown default: throw WerkzeugFehler("Argumente passen nicht: \(f)")
            }
        }
    }

    static func pfad(_ p: [CodingKey]) -> String { p.isEmpty ? "(Wurzel)" : p.map(\.stringValue).joined(separator: ".") }

    static func ergebnis<T: Encodable>(_ wert: T, _ text: String) throws -> WerkzeugErgebnis {
        WerkzeugErgebnis(struktur: try JSONWert.aus(wert), text: text)
    }

    static func uhrzeit(_ s: Int) -> String { "\(s / 3600):\(Katalog.ziffern(s / 60 % 60, 2)):\(Katalog.ziffern(s % 60, 2))" }

    // MARK: Werkzeuge

    public static func alle(_ k: Katalog) -> [Werkzeug] {
        [
            Werkzeug(
                name: "titel_suchen", titel: "Titel suchen",
                beschreibung: Werkzeugtexte.titelSuchen,
                eingabe: W.Schema.titelSuchenEingabe,
                ausgabe: W.Schema.suchergebnis,
                hinweise: .lesend
            ) { a, _ in
                let e = try await k.suche(try lies(a, W.TitelSuchenEingabe.self))
                let n = e.gesamt ?? e.eintraege.count
                let namen = e.eintraege.prefix(5).map { t in "\(t.titel)\(t.jahr.map { " (\($0))" } ?? "") [\(t.id), \(t.status)]" }
                return try ergebnis(e, n == 0 ? "Keine Treffer." : "\(n) Treffer: " + namen.joined(separator: "; "))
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
                let e = try await k.pruefe(try lies(a, W.TitelPruefenEingabe.self))
                let i = e.titel.identitaet
                return try ergebnis(e, "\(i.titel) (\(i.status)): \(e.bewertung.hinweise.joined(separator: " "))")
            },

            Werkzeug(
                name: "zuordnung_setzen", titel: "Zuordnung setzen",
                beschreibung: "Setzt die Identitaet eines Titels (TMDB-ID, Wikidata-ID, Titel, Jahr, bei Folgen serie mit staffel/folge). Der Server holt die Daten nach und erneuert die Belege. Ergebnis ist immer Status vorschlag, nie bestaetigt: danach Belege pruefen und zuordnung_bestaetigen aufrufen. Gesperrte Titel nur mit entsperren: true.",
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
                let e = try await k.setzeZuordnung(try lies(a, W.ZuordnungSetzenEingabe.self), von: "MCP (\(ktx.clientName ?? "unbekannt"))")
                let belege = e.identitaet.belege.map { b in "\(b.feld) \(b.passt.map { $0 ? "passt" : "passt NICHT" } ?? "ohne Vergleich")" }
                return try ergebnis(e, "\(e.identitaet.titel) ist jetzt Vorschlag. Belege: \(belege.joined(separator: ", ")).")
            },

            Werkzeug(
                name: "zuordnung_bestaetigen", titel: "Zuordnung bestaetigen",
                beschreibung: "Bestaetigt die vorgeschlagene Identitaet eines Titels und sperrt sie (Standard), damit Scans und Anreicherung sie nicht mehr aendern. Lehnt ab, wenn der Status offen ist oder Belege nicht passen (dann trotz_widerspruch: true, nur nach Rueckfrage beim Nutzer).",
                eingabe: objekt([
                    "titel_id": titelID,
                    "sperren": ["type": "boolean", "default": true],
                    "trotz_widerspruch": ["type": "boolean", "default": false, "description": "Auch bestaetigen, wenn Belege nicht passen"],
                ], pflicht: ["titel_id"]),
                ausgabe: ausgabe(["titel_id": ["type": "string"], "identitaet": identitaetSchema], pflicht: ["titel_id", "identitaet"]),
                hinweise: WerkzeugHinweise(idempotent: true)
            ) { a, ktx in
                let e = try await k.bestaetige(try lies(a, W.ZuordnungBestaetigenEingabe.self), von: "MCP (\(ktx.clientName ?? "unbekannt"))")
                return try ergebnis(e, "\(e.identitaet.titel) ist bestaetigt\(e.identitaet.gesperrt ? " und gesperrt" : "").")
            },

            Werkzeug(
                name: "quelle_scannen", titel: "Quelle scannen",
                beschreibung: "Liest eine Quelle (oder einen Unterordner) neu ein und legt einen Scan-Auftrag an. Wartet auf das Ende und meldet unterwegs Fortschritt (notifications/progress), wenn der Client ein progressToken schickt. Quellen: Ressource mediathek://quellen.",
                eingabe: objekt([
                    "quelle_id": ["type": "string", "description": "z. B. qu-raid-zuhause oder qu-ferienhaus"],
                    "pfad": ["type": "string", "description": "Nur diesen Unterordner, relativ zur Quelle"],
                    "pruefsummen": ["type": "boolean", "default": false, "description": "SHA-256 neu berechnen (langsam)"],
                ], pflicht: ["quelle_id"]),
                ausgabe: ausgabe(["auftrag": auftragSchema], pflicht: ["auftrag"]),
                hinweise: WerkzeugHinweise(idempotent: true)
            ) { a, ktx in
                let auftrag = try await k.legeScanAn(try lies(a, W.QuelleScannenEingabe.self))
                let fertig = await k.scanne(auftrag.id, melde: ktx.fortschritt) ?? auftrag
                return try ergebnis(W.AuftragAusgabe(auftrag: fertig), "Scan \(fertig.id): \(fertig.meldung ?? fertig.status.rawValue).")
            },

            Werkzeug(
                name: "wiedergabe_starten", titel: "Wiedergabe starten",
                beschreibung: "Startet einen Titel auf einem Geraet (z. B. \"Wohnzimmer\"). Der Server handelt die passende Fassung mit den Faehigkeiten des Geraets aus (Original zuerst, nie Transkodieren) und schickt den Befehl. Fehler, wenn das Geraet nicht verbunden ist oder keine Fassung passt; dann steht im Ergebnis, warum, und ob eine Umwandlung helfen wuerde.",
                eingabe: objekt([
                    "titel_id": titelID,
                    "geraet": geraetFeld,
                    "position": ["type": ["number", "null"], "minimum": 0, "description": "Sekunden; weglassen = gespeicherter Stand, 0 = von vorn"],
                    "datei_id": ["type": "string", "description": "Bestimmte Fassung erzwingen"],
                    "audio_sprache": ["type": "string", "description": "Jede Form: de, ger, deu oder de-DE; Antworten nennen ISO 639-2/B (ger)"],
                    "untertitel_sprache": ["type": "string", "description": "Wie audio_sprache"],
                ], pflicht: ["titel_id", "geraet"]),
                ausgabe: ausgabe([
                    "befehl_id": ["type": "string"], "geraet_id": ["type": "string"], "titel": ["type": "string"],
                    "angebot": ["type": "object", "description": "Gewaehltes Angebot aus dem Faehigkeitsabgleich (openapi.yaml, Schema Angebot)"],
                    "zustand": zustandSchema,
                ], pflicht: ["befehl_id", "geraet_id", "angebot", "zustand"]),
                hinweise: WerkzeugHinweise()
            ) { a, _ in
                do {
                    let e = try await k.starteWiedergabe(try lies(a, W.WiedergabeStartenEingabe.self))
                    let an = e.angebot
                    let einschr = (an.einschraenkungen ?? []).map(\.text)
                    let pos = Int(e.zustand.position ?? 0)
                    return try ergebnis(e, "\(e.titel ?? "?") laeuft auf \(e.geraetId) ab \(uhrzeit(pos)) (\(an.art), \(an.dateiId))."
                        + (einschr.isEmpty ? "" : " Einschraenkungen: " + einschr.joined(separator: "; ")))
                } catch let f as WerkzeugFehler {
                    return WerkzeugErgebnis(struktur: nil, text: f.meldung + (f.daten.map { "\nAushandlung: " + $0.jsonText() } ?? ""), istFehler: true)
                }
            },

            Werkzeug(
                name: "wiedergabe_steuern", titel: "Wiedergabe steuern",
                beschreibung: "Steuert die laufende Wiedergabe auf einem Geraet: pause, weiter, stopp, springen (position in s), relativ (sekunden, negativ = zurueck), kapitel (Nummer), audio_spur (spur), untertitel (spur, null = aus), lautstaerke (wert 0..1).",
                eingabe: objekt([
                    "geraet": geraetFeld,
                    "befehl": ["type": "string", "enum": ["pause", "weiter", "stopp", "springen", "relativ", "kapitel", "audio_spur", "untertitel", "lautstaerke"]],
                    "position": ["type": "number", "minimum": 0],
                    "sekunden": ["type": "number"],
                    "kapitel": ["type": "integer", "minimum": 1],
                    "spur": ["type": ["integer", "null"], "minimum": 0],
                    "wert": ["type": "number", "minimum": 0, "maximum": 1],
                ], pflicht: ["geraet", "befehl"]),
                ausgabe: ausgabe(["befehl_id": ["type": "string"], "geraet_id": ["type": "string"], "zustand": zustandSchema], pflicht: ["befehl_id", "geraet_id", "zustand"]),
                hinweise: WerkzeugHinweise()
            ) { a, _ in
                let e = try await k.steuere(try lies(a, W.WiedergabeSteuernEingabe.self))
                return try ergebnis(e, "\(e.geraetId): \(e.zustand.status) bei \(Int(e.zustand.position ?? 0)) s.")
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
                let e = await k.offene(try lies(a, W.OffeneZuordnungenEingabe.self))
                let zeilen = e.eintraege.map { x in "\(x.titel.titel) [\(x.titel.id), \(x.titel.status)]: \(x.grund)" }
                return try ergebnis(e, "\(e.gesamt) zu pruefen.\n" + zeilen.joined(separator: "\n"))
            },

            Werkzeug(
                name: "auftrag_anlegen", titel: "Auftrag anlegen",
                beschreibung: "Legt einen Hintergrundauftrag an: umwandlung (fuer den optionalen Umwandler, z. B. MPEG-2 oder VC-1 nach HEVC/H.264, oder UHD fuer schmale Leitungen; ziel optional), glaetten (Zwischenbilder auf ziel.bildrate, z. B. 59.94, ergibt eine zweite MP4-Fassung neben dem Original; parameter.modus hoheQualitaet|niedrigeLatenz, parameter.erneuern rechnet eine vorhandene Fassung neu), ton_umwandeln (Tonspuren ziel.spuren nach ziel.audio eac3|aac in eine eigene MKA-Datei), video_umwandeln (DVD-Abbild mit MPEG-2 nach H.264 in MKV; parameter.crf 10 bis 30, parameter.nur_sekunden fuer eine Probe), import (parameter.format bestand_csv|nfo|jellyfin, parameter.pfad), anreicherung (Metadaten neu holen), pruefsumme (SHA-256). Ohne datei_id nimmt glaetten, ton_umwandeln, video_umwandeln und umwandlung das Original des Titels. Scans ueber quelle_scannen.",
                eingabe: objekt([
                    "art": ["type": "string", "enum": ["umwandlung", "glaetten", "ton_umwandeln", "video_umwandeln", "import", "anreicherung", "pruefsumme"]],
                    "titel_id": titelID,
                    "datei_id": ["type": "string"],
                    "ziel": ["type": "object", "description": "Bei umwandlung, glaetten (bildrate Pflicht) und ton_umwandeln (audio Pflicht)", "properties": [
                        "container": ["type": "string", "enum": ["mp4", "mkv", "hls"]],
                        "video": ["type": "string", "enum": ["hevc", "h264", "av1"]],
                        "audio": ["type": "string", "enum": ["aac", "ac3", "eac3", "alac", "pcm"], "description": "Ziel-Codec des Tons; bei ton_umwandeln eac3 oder aac"],
                        "bildrate": ["type": "number", "minimum": 1, "maximum": 120, "description": "Ziel-Bildrate fuer glaetten, z. B. 59.94 oder 50"],
                        "spuren": ["type": "array", "items": ["type": "integer", "minimum": 1], "description": "Tonspuren fuer ton_umwandeln, ohne Angabe alle"],
                        "max_bitrate": ["type": "integer", "minimum": 500000],
                    ], "additionalProperties": false],
                    "parameter": ["type": "object", "description": "Artspezifisch"],
                ], pflicht: ["art"]),
                ausgabe: ausgabe(["auftrag": auftragSchema], pflicht: ["auftrag"]),
                hinweise: WerkzeugHinweise()
            ) { a, _ in
                let auftrag = try await k.legeAuftragAn(try lies(a, W.AuftragAnlegenEingabe.self))
                return try ergebnis(W.AuftragAusgabe(auftrag: auftrag), "Auftrag \(auftrag.id) (\(auftrag.art)) angelegt: \(auftrag.meldung ?? auftrag.status.rawValue).")
            },

            Werkzeug(W.auftraegeAnlegen) { a, _ in
                let r = try await k.stapelAnlegen(try lies(a, AuftragsStapel.self))
                return try ergebnis(r, Werkzeugtexte.stapel(r))
            },

            Werkzeug(W.einstellungenLesen) { _, _ in
                let e = await k.einstellungen()
                return try ergebnis(e, Werkzeugtexte.einstellungen(e))
            },
            Werkzeug(W.einstellungenSetzen) { a, _ in
                let aenderung = try lies(a, EinstellungenAenderung.self)
                // wie am Server: der TMDB-Schluessel nicht ueber MCP (Server-Sitzung 65)
                if aenderung.tmdbSchluessel != .bleibt {
                    throw WerkzeugFehler("tmdb_schluessel nicht ueber MCP: den eigenen TMDB-Schluessel im Web-Client unter Einstellungen oder mit PATCH /einstellungen setzen")
                }
                let (e, geaendert) = try await k.einstellungenAendern(aenderung)
                return try ergebnis(e, Werkzeugtexte.einstellungen(e, geaendert: geaendert))
            },
            Werkzeug(W.dvdsEinreihen) { a, _ in
                let r = try await k.einreihen(try lies(a, Einreihen.self))
                return try ergebnis(r, Werkzeugtexte.einreihung(r))
            },
            Werkzeug(W.auftraegeUebersicht) { _, _ in
                let u = await k.auftragsuebersicht()
                return try ergebnis(u, Werkzeugtexte.uebersicht(u))
            },
            Werkzeug(W.auftragAbbrechen) { a, _ in
                let x = try await k.brichAb(try lies(a, W.AuftragIdEingabe.self).auftragId)
                return try ergebnis(W.AuftragAusgabe(auftrag: x), Werkzeugtexte.auftrag(x, "abgebrochen"))
            },
            Werkzeug(W.auftragWiederholen) { a, _ in
                let (x, neu) = try await k.wiederhole(try lies(a, W.AuftragIdEingabe.self).auftragId)
                return try ergebnis(W.AuftragWiederholenAusgabe(auftrag: x, neu: neu), Werkzeugtexte.auftrag(x, neu ? "neu angelegt" : "ist schon offen"))
            },
            Werkzeug(W.quelleInhalt) { a, _ in
                let e = try lies(a, W.QuelleInhaltEingabe.self)
                guard let r = await k.quelleInhalt(e) else { throw WerkzeugFehler("Quelle \(e.quelleId) gibt es nicht.") }
                return try ergebnis(r, "\(r.eintraege.count) Dateien in \(e.quelleId)\(r.weiter == nil ? "" : ", weitere mit nach \(r.weiter!)").")
            },
            Werkzeug(W.quelleBefunde) { a, _ in
                let e = try lies(a, QuelleBefundeEingabe.self)
                guard let r = await k.befunde(e.quelleId) else { throw WerkzeugFehler("Quelle \(e.quelleId) gibt es nicht.") }
                return try ergebnis(r, "\(r.befunde.count) Befunde in \(e.quelleId), \(r.mitKandidat) mit Kandidat.")
            },
            // Freigabe der Standbilder (Server-Sitzung 73): der Beispielserver hat keinen Umwandler, also keine Standbilder
            Werkzeug(W.standbilderOffen) { a, _ in
                _ = try lies(a, StandbilderOffenEingabe.self)
                return try ergebnis(StandbildListe(eintraege: [], freigabeNoetig: true), "Keine Standbilder (der Beispielserver hat keinen Umwandler).")
            },
            Werkzeug(W.standbildFreigeben) { a, _ in
                let e = try lies(a, StandbildEingabe.self)
                throw WerkzeugFehler("Zu \(e.titelId) gibt es kein Standbild (standbilder_offen).")
            },
            Werkzeug(W.standbildVerwerfen) { a, _ in
                let e = try lies(a, StandbildEingabe.self)
                throw WerkzeugFehler("Zu \(e.titelId) gibt es kein Standbild (standbilder_offen).")
            },
            Werkzeug(W.aktualisierungPruefen) { _, _ in
                try ergebnis(Beispielserver.aktualisierung, Werkzeugtexte.aktualisierung(Beispielserver.aktualisierung))
            },
            Werkzeug(W.aktualisierungEinspielen) { _, _ in
                throw WerkzeugFehler("Kein Aktualisierungskanal eingestellt (der Beispielserver aktualisiert sich nicht).")
            },
            Werkzeug(W.quelleAufraeumen) { a, _ in
                let e = try lies(a, QuelleAufraeumenEingabe.self)
                guard let r = await k.aufraeumen(e.quelleId, probe: e.probe ?? false) else { throw WerkzeugFehler("Quelle \(e.quelleId) gibt es nicht.") }
                return try ergebnis(r, Werkzeugtexte.aufraeumen(r))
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
                    "berichte": ["type": "array", "items": pruefberichtSchema],
                    "letzte_pruefung": ["type": ["object", "null"], "properties": [
                        "bericht_id": ["type": "string"], "datei_id": ["type": "string"], "geprueft_am": ["type": "string"],
                        "modell": ["type": "string"], "ergebnis": ergebnisEnum,
                    ]],
                ], pflicht: ["titel_id", "berichte"]),
                hinweise: .lesend
            ) { a, _ in
                let e = try await k.lesePruefberichte(try lies(a, W.PruefberichtLesenEingabe.self))
                let zeilen = e.berichte.map { b in
                    "\(b.geraet.modell), \(b.software.name) \(b.software.version), \(b.dateiId): \(b.ergebnis)"
                        + (b.abweichungen.isEmpty ? "" : " (" + b.abweichungen.map(\.merkmal).joined(separator: ", ") + ")")
                }
                return try ergebnis(e, "\(e.berichte.count) Pruefbericht(e) zu \(e.titelId).\n" + zeilen.joined(separator: "\n"))
            },

            Werkzeug(W.genresAuflisten) { a, _ in
                let e = try lies(a, W.GenresEingabe.self)
                let g = await k.genres(sprache: try Katalog.sprache(e.sprache))
                return try ergebnis(g, Werkzeugtexte.genres(g))
            },

            Werkzeug(W.serienAuflisten) { a, _ in
                let e = try lies(a, W.SerienEingabe.self)
                let alle = await k.serien()
                let ab = try e.erster(), limit = min(max(e.limit ?? 20, 1), 100)
                let l = Serienliste(eintraege: Array(alle.dropFirst(ab).prefix(limit)), weiter: ab + limit < alle.count ? "o\(ab + limit)" : nil, gesamt: alle.count)
                return try ergebnis(l, Werkzeugtexte.serien(l))
            },

            Werkzeug(W.serieFolgen) { a, _ in
                let e = try lies(a, W.SerieFolgenEingabe.self)
                guard var f = await k.serienFolgen(e.serieId) else { throw WerkzeugFehler("Serie \(e.serieId) gibt es nicht (IDs aus serien_auflisten).") }
                if let st = e.staffel { f = f.filter { $0.serie?.staffel == st } }
                let ab = try e.erster(), limit = min(max(e.limit ?? 20, 1), 100)
                let l = Suchergebnis(eintraege: Array(f.dropFirst(ab).prefix(limit)), weiter: ab + limit < f.count ? "o\(ab + limit)" : nil, gesamt: f.count)
                return try ergebnis(l, Werkzeugtexte.folgen(l))
            },

            Werkzeug(W.versatzLesen) { a, _ in
                let e = try lies(a, W.VersatzLesenEingabe.self)
                guard let v = await k.versatz(e.dateiId) else { throw WerkzeugFehler("Fassung \(e.dateiId) gibt es nicht (IDs aus titel_pruefen).") }
                return try ergebnis(v, Werkzeugtexte.versatz(v))
            },

            Werkzeug(W.versatzSetzen) { a, _ in
                let e = try lies(a, W.VersatzSetzenEingabe.self)
                try Werkzeugtexte.pruefeVersatz(e)
                guard let v = await k.setzeVersatz(e.dateiId, VersatzMeldung(tonMs: e.tonMs, untertitelMs: e.untertitelMs), geraet: nil) else {
                    throw WerkzeugFehler("Fassung \(e.dateiId) gibt es nicht (IDs aus titel_pruefen).")
                }
                return try ergebnis(v, "Gesetzt: " + Werkzeugtexte.versatz(v))
            },

            Werkzeug(W.gleicheFilmeEntscheiden) { a, _ in
                let e = try lies(a, W.GleicheFilmeEingabe.self)
                let r = try await k.entscheideGleiche(GleicheFilmeEntscheidung(titel: e.titelIds, entscheidung: e.entscheidung))
                return try ergebnis(r, Werkzeugtexte.gleiche(r))
            },

            // Merkliste des Standardprofils (pro-1): MCP und REST mit dem festen Token teilen sie, solange es kein anderes Profil waehlt
            Werkzeug(W.merklisteLesen) { a, _ in
                let e = try lies(a, W.MerklisteLesenEingabe.self)
                let alle = await k.listenEintraege(Listen.merkliste, konto: Profilbestand.demo.standard.id, sprache: try Katalog.sprache(e.sprache))
                let limit = min(max(e.limit ?? 20, 1), 100), ab = try e.erster()
                let l = Liste(Array(alle.dropFirst(ab).prefix(limit)), weiter: ab + limit < alle.count ? "o\(ab + limit)" : nil)
                return try ergebnis(l, Werkzeugtexte.merkliste(l))
            },

            Werkzeug(W.merklisteSetzen) { a, _ in
                let e = try lies(a, W.MerklisteSetzenEingabe.self)
                var r = W.MerklisteSetzenAusgabe(titelId: e.titelId, gemerkt: e.gemerkt)
                if e.gemerkt {
                    guard case let .gespeichert(x, _) = await k.listeAufnehmen(Listen.merkliste, konto: Profilbestand.demo.standard.id, titel: e.titelId) else {
                        throw WerkzeugFehler("Titel \(e.titelId) gibt es nicht (IDs aus titel_suchen).")
                    }
                    r.hinzugefuegtAm = x.hinzugefuegtAm
                } else {
                    await k.listeEntfernen(Listen.merkliste, konto: Profilbestand.demo.standard.id, titel: e.titelId)
                }
                return try ergebnis(r, Werkzeugtexte.merkliste(r))
            },
            // Die Demo-Profile des REST-Teils; der MCP-Teil nutzt das Standardprofil
            Werkzeug(W.profileAuflisten) { _, _ in
                let p = Profilbestand.demo
                let r = W.ProfileAuflistenAusgabe(eintraege: p.profile, aktiv: p.standard.id)
                return try ergebnis(r, Werkzeugtexte.profile(r))
            },
        ]
    }
}

extension Werkzeuge {
    static let metadatenSchema: JSONWert = ["type": "object", "description": "Metadaten wie in openapi.yaml (Schema Metadaten): beschreibung, genres, laufzeit, regie, besetzung, fsk, quellen ..."]
}


/// Ressourcen des Beispielkatalogs.
public struct KatalogRessourcen: RessourcenQuelle {
    let k: Katalog
    public init(_ k: Katalog) { self.k = k }

    public func ressourcen() async -> [Ressource] {
        var r = [
            Ressource(uri: "mediathek://katalog", name: "katalog", titel: "Katalog", beschreibung: "Alle Titel in Kurzform mit Status und Verfuegbarkeit"),
            Ressource(uri: "mediathek://pruefliste", name: "pruefliste", titel: "Pruefliste", beschreibung: "Titel mit Status offen oder vorschlag"),
            Ressource(uri: "mediathek://geraete", name: "geraete", titel: "Geraete", beschreibung: "Gekoppelte Geraete, Erreichbarkeit, Wiedergabezustand"),
            Ressource(uri: "mediathek://quellen", name: "quellen", titel: "Quellen", beschreibung: "Speicherorte mit Erreichbarkeit und Bandbreite"),
            Ressource(uri: "mediathek://auftraege", name: "auftraege", titel: "Auftraege", beschreibung: "Scans, Importe, Umwandlungen"),
        ]
        for (id, pfad) in await k.sidecarDateien {
            let name = pfad.split(separator: "/").last.map(String.init) ?? pfad
            r.append(Ressource(uri: "mediathek://dateien/\(id)/sidecar", name: "sidecar-\(id)", titel: "\(name).mediathek.json",
                               beschreibung: "Portable Zuordnung, die neben der Datei liegt (alle Titel der Datei)"))
        }
        return r
    }

    public func vorlagen() async -> [RessourcenVorlage] {
        [
            RessourcenVorlage(uriVorlage: "mediathek://titel/{titel_id}", name: "titel", titel: "Titel", beschreibung: "Titel mit Identitaet, Belegen, Fassungen"),
            RessourcenVorlage(uriVorlage: "mediathek://dateien/{datei_id}/sidecar", name: "sidecar", titel: "Sidecar je Datei",
                              beschreibung: "Inhalt von <Datei>.mediathek.json: die Datei, in der die Fassung liegt, mit allen Titeln darin"),
        ]
    }

    public func lies(uri: String) async throws -> [RessourcenInhalt] {
        let wert: JSONWert?
        switch uri {
        case "mediathek://katalog": wert = try JSONWert.aus(await k.katalog())
        case "mediathek://pruefliste": wert = try JSONWert.aus(await k.offene(.init(limit: 500)))
        case "mediathek://geraete": wert = try JSONWert.aus(await k.geraeteListe())
        case "mediathek://quellen": wert = try JSONWert.aus(await k.quellenListe())
        case "mediathek://auftraege": wert = try JSONWert.aus(await k.auftragsListe())
        default:
            let teile = uri.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            // mediathek: "" titel|dateien id [sidecar]
            switch (teile.count, teile.count > 2 ? teile[2] : "") {
            case (4, "titel") where uri.hasPrefix("mediathek://"): wert = try await k.titel(teile[3]).map(JSONWert.aus)
            case (5, "dateien") where uri.hasPrefix("mediathek://") && teile[4] == "sidecar":
                wert = try await k.sidecar(datei: teile[3]).map(JSONWert.aus)
            default: throw RPCFehler.ressourceFehlt(uri)
            }
        }
        guard let wert else { throw RPCFehler.ressourceFehlt(uri) }
        return [RessourcenInhalt(uri: uri, text: wert.jsonText(huebsch: true))]
    }
}

public enum Beispielserver {
    /// Version des Beispielservers, gleich der des Repos (`Sources/filmhort-server/Version.swift`);
    /// erscheint in `GET /server`, `/gesundheit`, `/metrics` und im MCP-`serverInfo`.
    public static let version = "1.0.0"
    /// `GET /aktualisierung`, MCP `aktualisierung_pruefen`: ohne Kanal, nichts verfuegbar.
    public static var aktualisierung: Aktualisierung { Aktualisierung(version: version, kanal: nil, zustand: .keine, weg: .vonHand) }

    public static let anweisungen = """
        Mediathek: Katalog aller Filme und Serienfolgen ueber alle Quellen. Zuordnungen werden nie stillschweigend geraten: \
        jeder Titel hat den Status bestaetigt, vorschlag oder offen und sichtbare Belege. Ablauf zum Pflegen: titel_suchen -> \
        titel_pruefen -> zuordnung_setzen (ergibt vorschlag) -> Belege ansehen -> zuordnung_bestaetigen. Bestaetigen nur, \
        wenn der Nutzer es will oder alle Belege passen. Wiedergabe: wiedergabe_starten mit Geraetename (Ressource \
        mediathek://geraete), danach wiedergabe_steuern. Der Server transkodiert nie; passt keine Fassung, auftrag_anlegen \
        mit art umwandlung anbieten, schlaegt das Aushandeln glaetten_anfordern vor, auftrag_anlegen mit art glaetten.
        """

    /// Baut Server und Transport um einen Katalog und verbindet Aenderungen mit Ressourcen-Benachrichtigungen.
    public static func baue(katalog: Katalog, token: String? = nil, erlaubteOrigins: [String]? = nil,
                            protokoll: @escaping @Sendable (String) -> Void = { _ in }) async -> StreamableHTTPTransport {
        let server = MCPServer(
            info: ServerInfo(name: "cinevia", titel: "Cinevia (Beispielkatalog)", version: version),
            anweisungen: anweisungen, werkzeuge: Werkzeuge.alle(katalog), ressourcen: KatalogRessourcen(katalog), protokoll: protokoll)
        await katalog.beobachte { uris in
            for u in uris { server.ressourceGeaendert(u) }
        }
        return StreamableHTTPTransport(server: server, token: token, erlaubteOrigins: erlaubteOrigins)
    }
}
