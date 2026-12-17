/// Eingaben (`arguments`) und Ausgaben (`structuredContent`) der MCP-Werkzeuge aus protokoll/mcp.md,
/// dazu die Inhalte der Ressourcen. Ausgaben benutzen die REST-Typen, wo es sie gibt.
public enum Werkzeugdaten {
    /// Namen der Werkzeuge (produktneutral).
    public enum Name {
        public static let titelSuchen = "titel_suchen"
        public static let titelPruefen = "titel_pruefen"
        public static let zuordnungSetzen = "zuordnung_setzen"
        public static let zuordnungBestaetigen = "zuordnung_bestaetigen"
        public static let quelleScannen = "quelle_scannen"
        public static let wiedergabeStarten = "wiedergabe_starten"
        public static let wiedergabeSteuern = "wiedergabe_steuern"
        public static let offeneZuordnungen = "offene_zuordnungen"
        public static let auftragAnlegen = "auftrag_anlegen"
        /// Stapel fuer Folgen-DVDs (`POST /auftraege/stapel`).
        public static let auftraegeAnlegen = "auftraege_anlegen"
        public static let pruefberichtLesen = "pruefbericht_lesen"
        public static let genresAuflisten = "genres_auflisten"
        public static let serienAuflisten = "serien_auflisten"
        public static let serieFolgen = "serie_folgen"
        public static let versatzLesen = "versatz_lesen"
        public static let versatzSetzen = "versatz_setzen"
        public static let gleicheFilmeEntscheiden = "gleiche_filme_entscheiden"
        public static let merklisteLesen = "merkliste_lesen"
        public static let merklisteSetzen = "merkliste_setzen"
        public static let profileAuflisten = "profile_auflisten"
        /// Alle DVD-Titel mit `umwandlung: moeglich` einreihen (`POST /auftraege/einreihen`).
        public static let dvdsEinreihen = "dvds_einreihen"
        /// `GET/PATCH /einstellungen` (Server-Sitzung 19).
        public static let einstellungenLesen = "einstellungen_lesen"
        public static let einstellungenSetzen = "einstellungen_setzen"
        /// Verwaiste Sidecars einer Quelle aufraeumen (`POST /quellen/{id}/aufraeumen`, Server-Sitzung 20).
        public static let quelleAufraeumen = "quelle_aufraeumen"
        /// Warteschlange des Umwandlers (`GET /auftraege/uebersicht`), Abbrechen und Wiederholen eines
        /// Auftrags (`DELETE /auftraege/{id}`, `POST /auftraege/{id}/wiederholen`); Server-Sitzung 25.
        public static let auftraegeUebersicht = "auftraege_uebersicht"
        public static let auftragAbbrechen = "auftrag_abbrechen"
        public static let auftragWiederholen = "auftrag_wiederholen"
        /// Dateien einer Quelle, wie sie auf dem Datentraeger liegen (`GET /quellen/{id}/inhalt`, Server-Sitzung 26).
        public static let quelleInhalt = "quelle_inhalt"
        /// Befunde einer Quelle: verwaiste Sidecars mit Kandidat und Vorschlag (`GET /quellen/{id}/befunde`, Server-Sitzung 34).
        public static let quelleBefunde = "quelle_befunde"
        /// Selbstaktualisierung (`GET /aktualisierung`, `POST /aktualisierung/pruefen`, `/einspielen`; Server-Sitzung 32).
        public static let aktualisierungPruefen = "aktualisierung_pruefen"
        public static let aktualisierungEinspielen = "aktualisierung_einspielen"
        /// Freigabe der Standbilder (`GET /standbilder`, `POST /standbilder/{id}/freigeben`, `/verwerfen`; Server-Sitzung 73).
        public static let standbilderOffen = "standbilder_offen"
        public static let standbildFreigeben = "standbild_freigeben"
        public static let standbildVerwerfen = "standbild_verwerfen"

        /// Hilfe fuer den Betrieb (Auftrag 77): nur am echten Server, nicht im Beispielkatalog (nicht in `alle`).
        public static let diagnose = "diagnose"
        public static let berichtErstellen = "bericht_erstellen"
        /// Wartende Kopplungen mit Code (`GET /pairing`, Weg A, Owner-Ja 26.11., Server-Sitzung 86); am Server per Vorgabe aus.
        public static let kopplungenWartend = "kopplungen_wartend"
        /// Einstieg (Auftrag 87): Version, Einrichtung, Quellen, Titelzahl, wartende Kopplungen, offene Hinweise; Recht lesen.
        public static let zustand = "zustand"
        public static let nurServer = [diagnose, berichtErstellen, kopplungenWartend, zustand]

        public static let alle = [titelSuchen, titelPruefen, zuordnungSetzen, zuordnungBestaetigen, quelleScannen,
                                  wiedergabeStarten, wiedergabeSteuern, offeneZuordnungen, auftragAnlegen,
                                  auftraegeAnlegen, pruefberichtLesen, genresAuflisten, serienAuflisten, serieFolgen, versatzLesen,
                                  versatzSetzen, gleicheFilmeEntscheiden, merklisteLesen, merklisteSetzen, profileAuflisten, dvdsEinreihen,
                                  einstellungenLesen, einstellungenSetzen, quelleAufraeumen, auftraegeUebersicht, auftragAbbrechen,
                                  auftragWiederholen, quelleInhalt, quelleBefunde, aktualisierungPruefen, aktualisierungEinspielen,
                                  standbilderOffen, standbildFreigeben, standbildVerwerfen]
    }

    /// `aktualisierung_pruefen`: ohne `jetzt` der Stand, mit `jetzt: true` erst die Freigabeliste lesen.
    public struct AktualisierungPruefenEingabe: Codable, Sendable, Equatable {
        public var jetzt: Bool?
        public init(jetzt: Bool? = nil) { self.jetzt = jetzt }
        enum CodingKeys: String, CodingKey, CaseIterable { case jetzt }
    }

    // MARK: titel_suchen

    /// Wie `GET /titel` (Filter `genre`, `jahr_von`, `jahr_bis`, `fsk`, `sortierung`, `sprache`).
    public struct TitelSuchenEingabe: Codable, Sendable, Equatable, Seitenweise {
        public var suche: String?
        public var status: [Zuordnungsstatus]?
        public var art: TitelArt?
        /// Q-ID oder Name aus `genres_auflisten`.
        public var genre: String?
        public var jahrVon: Int?
        public var jahrBis: Int?
        /// Nur Titel mit bekannter FSK bis einschliesslich.
        public var fsk: Int?
        /// `name`, `jahr`, `hinzugefuegt`, `laufzeit`; ohne: mit suche nach Relevanz, sonst nach Name.
        public var sortierung: String?
        public var absteigend: Bool?
        /// `de` oder `en` fuer Genre-Namen.
        public var sprache: String?
        /// 1...100, Standard 20.
        public var limit: Int?
        /// Veraltet seit 1.0.0-rc.1 (faellt mit 1.0.0 weg): ab dem wievielten Treffer. Neu: `nach`.
        public var ab: Int?
        /// Cursor `weiter` der vorigen Seite (wie `nach` bei `GET /titel`).
        public var nach: String?
        /// Nur DVD-Titel in diesem Stand der Umwandlung (`moeglich`, `wartet`, `laeuft`, `fertig`).
        public var umwandlung: [Umwandlungsstand]?
        /// `true`: nur abspielbare Titel, `false`: nur die anderen (mit `verfuegbar_grund`), wie `GET /titel?verfuegbar=`.
        public var verfuegbar: Bool?
        /// Nur Titel mit einer Fassung in einem dieser Formate (`uhd`, `bluray`, `dvd`), wie `GET /titel?format=`.
        public var format: [String]?
        /// `true`: nur Titel mit HDR-Fassung, `false`: nur ohne, wie `GET /titel?hdr=`.
        public var hdr: Bool?

        public init(suche: String? = nil, status: [Zuordnungsstatus]? = nil, art: TitelArt? = nil, genre: String? = nil,
                    jahrVon: Int? = nil, jahrBis: Int? = nil, fsk: Int? = nil, sortierung: String? = nil, absteigend: Bool? = nil,
                    sprache: String? = nil, limit: Int? = nil, ab: Int? = nil, umwandlung: [Umwandlungsstand]? = nil,
                    nach: String? = nil, verfuegbar: Bool? = nil) {
            self.umwandlung = umwandlung
            self.nach = nach
            self.verfuegbar = verfuegbar
            self.suche = suche
            self.status = status
            self.art = art
            self.genre = genre
            self.jahrVon = jahrVon
            self.jahrBis = jahrBis
            self.fsk = fsk
            self.sortierung = sortierung
            self.absteigend = absteigend
            self.sprache = sprache
            self.limit = limit
            self.ab = ab
        }

        enum CodingKeys: String, CodingKey, CaseIterable {
            case suche, status, art, genre, jahrVon = "jahr_von", jahrBis = "jahr_bis", fsk, sortierung, absteigend, sprache, limit, ab, nach, umwandlung, verfuegbar, format, hdr
        }
    }

    /// Wie `GET /titel`.
    public typealias TitelSuchenAusgabe = Suchergebnis

    // MARK: titel_pruefen

    public struct TitelPruefenEingabe: Codable, Sendable, Equatable {
        public var titelId: String
        /// `de` oder `en` fuer die Metadaten-Texte (Standard de).
        public var sprache: String?

        public init(titelId: String, sprache: String? = nil) {
            self.titelId = titelId
            self.sprache = sprache
        }

        enum CodingKeys: String, CodingKey, CaseIterable { case titelId = "titel_id", sprache }
    }

    public struct Bewertung: Codable, Sendable, Equatable {
        public var status: Zuordnungsstatus
        public var passendeBelege: Int?
        public var unpassendeBelege: Int?
        public var belegeOhneVergleich: Int?
        /// Was zu tun ist, fuer Menschen und Modelle.
        public var hinweise: [String]

        public init(status: Zuordnungsstatus, passendeBelege: Int? = nil, unpassendeBelege: Int? = nil,
                    belegeOhneVergleich: Int? = nil, hinweise: [String]) {
            self.status = status
            self.passendeBelege = passendeBelege
            self.unpassendeBelege = unpassendeBelege
            self.belegeOhneVergleich = belegeOhneVergleich
            self.hinweise = hinweise
        }

        enum CodingKeys: String, CodingKey, CaseIterable {
            case status, passendeBelege = "passende_belege", unpassendeBelege = "unpassende_belege"
            case belegeOhneVergleich = "belege_ohne_vergleich", hinweise
        }
    }

    public struct TitelPruefenAusgabe: Codable, Sendable, Equatable {
        public var titel: Titel
        public var fortschritt: Fortschritt?
        public var bewertung: Bewertung

        public init(titel: Titel, fortschritt: Fortschritt? = nil, bewertung: Bewertung) {
            self.titel = titel
            self.fortschritt = fortschritt
            self.bewertung = bewertung
        }

        enum CodingKeys: String, CodingKey, CaseIterable { case titel, fortschritt, bewertung }
    }

    // MARK: zuordnung_setzen, zuordnung_bestaetigen

    public struct ZuordnungSetzenEingabe: Codable, Sendable, Equatable {
        public var titelId: String
        public var tmdbId: Int?
        public var wikidataId: String?
        public var titel: String?
        public var originaltitel: String?
        public var jahr: Int?
        /// Nur bei Serienfolgen.
        public var serie: SerienBezug?
        /// Noetig, wenn der Titel bestaetigt und gesperrt ist.
        public var entsperren: Bool?
        /// Begruendung, erscheint als Beleg.
        public var notiz: String?

        public init(titelId: String, tmdbId: Int? = nil, wikidataId: String? = nil, titel: String? = nil,
                    originaltitel: String? = nil, jahr: Int? = nil, serie: SerienBezug? = nil, entsperren: Bool? = nil,
                    notiz: String? = nil) {
            self.titelId = titelId
            self.tmdbId = tmdbId
            self.wikidataId = wikidataId
            self.titel = titel
            self.originaltitel = originaltitel
            self.jahr = jahr
            self.serie = serie
            self.entsperren = entsperren
            self.notiz = notiz
        }

        enum CodingKeys: String, CodingKey, CaseIterable {
            case titelId = "titel_id", tmdbId = "tmdb_id", wikidataId = "wikidata_id", titel, originaltitel, jahr, serie
            case entsperren, notiz
        }
    }

    public struct ZuordnungBestaetigenEingabe: Codable, Sendable, Equatable {
        public var titelId: String
        /// Standard `true`.
        public var sperren: Bool?
        /// Auch bestaetigen, wenn Belege nicht passen (nur nach Rueckfrage beim Nutzer).
        public var trotzWiderspruch: Bool?

        public init(titelId: String, sperren: Bool? = nil, trotzWiderspruch: Bool? = nil) {
            self.titelId = titelId
            self.sperren = sperren
            self.trotzWiderspruch = trotzWiderspruch
        }

        enum CodingKeys: String, CodingKey, CaseIterable { case titelId = "titel_id", sperren, trotzWiderspruch = "trotz_widerspruch" }
    }

    /// Ausgabe von `zuordnung_setzen` und `zuordnung_bestaetigen`.
    public struct ZuordnungAusgabe: Codable, Sendable, Equatable {
        public var titelId: String
        public var identitaet: Identitaet
        public var hinweis: String?

        public init(titelId: String, identitaet: Identitaet, hinweis: String? = nil) {
            self.titelId = titelId
            self.identitaet = identitaet
            self.hinweis = hinweis
        }

        enum CodingKeys: String, CodingKey, CaseIterable { case titelId = "titel_id", identitaet, hinweis }
    }

    // MARK: quelle_scannen, auftrag_anlegen

    public struct QuelleScannenEingabe: Codable, Sendable, Equatable {
        public var quelleId: String
        public var pfad: String?
        public var pruefsummen: Bool?

        public init(quelleId: String, pfad: String? = nil, pruefsummen: Bool? = nil) {
            self.quelleId = quelleId
            self.pfad = pfad
            self.pruefsummen = pruefsummen
        }

        enum CodingKeys: String, CodingKey, CaseIterable { case quelleId = "quelle_id", pfad, pruefsummen }
    }

    /// `quelle_inhalt`: wie `GET /quellen/{id}/inhalt` (Filter `pfad`, `medienart`, `sidecar`; Seiten mit `nach`).
    public struct QuelleInhaltEingabe: Codable, Sendable, Equatable {
        public var quelleId: String
        public var pfad: String?
        public var medienart: [Medienart]?
        public var sidecar: String?
        public var limit: Int?
        public var nach: String?

        public init(quelleId: String, pfad: String? = nil, medienart: [Medienart]? = nil, sidecar: String? = nil,
                    limit: Int? = nil, nach: String? = nil) {
            self.quelleId = quelleId
            self.pfad = pfad
            self.medienart = medienart
            self.sidecar = sidecar
            self.limit = limit
            self.nach = nach
        }

        enum CodingKeys: String, CodingKey, CaseIterable { case quelleId = "quelle_id", pfad, medienart, sidecar, limit, nach }
    }

    public struct AuftragAnlegenEingabe: Codable, Sendable, Equatable {
        public var art: AuftragArt
        public var titelId: String?
        public var dateiId: String?
        public var ziel: Umwandlungsziel?
        public var parameter: [String: JSONWert]?

        public init(art: AuftragArt, titelId: String? = nil, dateiId: String? = nil, ziel: Umwandlungsziel? = nil,
                    parameter: [String: JSONWert]? = nil) {
            self.art = art
            self.titelId = titelId
            self.dateiId = dateiId
            self.ziel = ziel
            self.parameter = parameter
        }

        enum CodingKeys: String, CodingKey, CaseIterable { case art, titelId = "titel_id", dateiId = "datei_id", ziel, parameter }
    }

    /// Ausgabe von `quelle_scannen` und `auftrag_anlegen`.
    public struct AuftragAusgabe: Codable, Sendable, Equatable {
        public var auftrag: Auftrag

        public init(auftrag: Auftrag) { self.auftrag = auftrag }

        enum CodingKeys: String, CodingKey, CaseIterable { case auftrag }
    }

    /// `auftrag_abbrechen`, `auftrag_wiederholen`.
    public struct AuftragIdEingabe: Codable, Sendable, Equatable {
        public var auftragId: String
        public init(auftragId: String) { self.auftragId = auftragId }
        enum CodingKeys: String, CodingKey, CaseIterable { case auftragId = "auftrag_id" }
    }

    /// `auftrag_wiederholen`: der neue Auftrag oder der schon offene gleiche (`neu: false`).
    public struct AuftragWiederholenAusgabe: Codable, Sendable, Equatable {
        public var auftrag: Auftrag
        public var neu: Bool
        public init(auftrag: Auftrag, neu: Bool) {
            self.auftrag = auftrag
            self.neu = neu
        }
        enum CodingKeys: String, CodingKey, CaseIterable { case auftrag, neu }
    }

    // MARK: wiedergabe_starten, wiedergabe_steuern

    public struct WiedergabeStartenEingabe: Codable, Sendable, Equatable {
        public var titelId: String
        /// Geraete-ID oder Name, z. B. "Wohnzimmer".
        public var geraet: String
        /// Sekunden; fehlt = gespeicherter Stand, 0 = von vorn.
        public var position: Double?
        public var dateiId: String?
        public var audioSprache: String?
        public var untertitelSprache: String?

        public init(titelId: String, geraet: String, position: Double? = nil, dateiId: String? = nil,
                    audioSprache: String? = nil, untertitelSprache: String? = nil) {
            self.titelId = titelId
            self.geraet = geraet
            self.position = position
            self.dateiId = dateiId
            self.audioSprache = audioSprache
            self.untertitelSprache = untertitelSprache
        }

        enum CodingKeys: String, CodingKey, CaseIterable {
            case titelId = "titel_id", geraet, position, dateiId = "datei_id", audioSprache = "audio_sprache"
            case untertitelSprache = "untertitel_sprache"
        }
    }

    public struct WiedergabeStartenAusgabe: Codable, Sendable, Equatable {
        public var befehlId: String
        public var geraetId: String
        /// Titel in Klartext.
        public var titel: String?
        public var angebot: Angebot
        public var zustand: Wiedergabezustand

        public init(befehlId: String, geraetId: String, titel: String? = nil, angebot: Angebot, zustand: Wiedergabezustand) {
            self.befehlId = befehlId
            self.geraetId = geraetId
            self.titel = titel
            self.angebot = angebot
            self.zustand = zustand
        }

        enum CodingKeys: String, CodingKey, CaseIterable { case befehlId = "befehl_id", geraetId = "geraet_id", titel, angebot, zustand }
    }

    public struct WiedergabeSteuernEingabe: Codable, Sendable, Equatable {
        public var geraet: String
        public var befehl: Befehl
        public var position: Double?
        public var sekunden: Double?
        public var kapitel: Int?
        /// Bei `untertitel` ohne Spur: aus.
        public var spur: Int?
        public var wert: Double?

        public init(geraet: String, befehl: Befehl, position: Double? = nil, sekunden: Double? = nil, kapitel: Int? = nil,
                    spur: Int? = nil, wert: Double? = nil) {
            self.geraet = geraet
            self.befehl = befehl
            self.position = position
            self.sekunden = sekunden
            self.kapitel = kapitel
            self.spur = spur
            self.wert = wert
        }

        /// Der Befehl ohne Geraet, wie bei `POST /geraete/{id}/befehle`.
        public var steuerbefehl: Steuerbefehl {
            Steuerbefehl(befehl: befehl, position: position, sekunden: sekunden, kapitel: kapitel, spur: spur, wert: wert)
        }

        enum CodingKeys: String, CodingKey, CaseIterable { case geraet, befehl, position, sekunden, kapitel, spur, wert }
    }

    public struct WiedergabeSteuernAusgabe: Codable, Sendable, Equatable {
        public var befehlId: String
        public var geraetId: String
        public var zustand: Wiedergabezustand

        public init(befehlId: String, geraetId: String, zustand: Wiedergabezustand) {
            self.befehlId = befehlId
            self.geraetId = geraetId
            self.zustand = zustand
        }

        enum CodingKeys: String, CodingKey, CaseIterable { case befehlId = "befehl_id", geraetId = "geraet_id", zustand }
    }

    // MARK: offene_zuordnungen

    public struct OffeneZuordnungenEingabe: Codable, Sendable, Equatable {
        /// Standard `[offen, vorschlag]`.
        public var status: [Zuordnungsstatus]?
        /// 1...200, Standard 50.
        public var limit: Int?

        public init(status: [Zuordnungsstatus]? = nil, limit: Int? = nil) {
            self.status = status
            self.limit = limit
        }

        enum CodingKeys: String, CodingKey, CaseIterable { case status, limit }
    }

    /// Wie `GET /pruefen`.
    public typealias OffeneZuordnungenAusgabe = Pruefliste

    // MARK: pruefbericht_lesen

    public struct PruefberichtLesenEingabe: Codable, Sendable, Equatable {
        public var titelId: String
        /// Nur Berichte dieses Geraetemodells.
        public var modell: String?
        /// Nur Berichte zu dieser Fassung.
        public var dateiId: String?

        public init(titelId: String, modell: String? = nil, dateiId: String? = nil) {
            self.titelId = titelId
            self.modell = modell
            self.dateiId = dateiId
        }

        enum CodingKeys: String, CodingKey, CaseIterable { case titelId = "titel_id", modell, dateiId = "datei_id" }
    }

    /// Berichte wie `GET /titel/{id}/pruefberichte`, dazu `letzte_pruefung` des Titels.
    public struct PruefberichtLesenAusgabe: Codable, Sendable, Equatable {
        public var titelId: String
        /// Neueste zuerst.
        public var berichte: [Pruefbericht]
        public var letztePruefung: PruefungKurz?

        public init(titelId: String, berichte: [Pruefbericht], letztePruefung: PruefungKurz? = nil) {
            self.titelId = titelId
            self.berichte = berichte
            self.letztePruefung = letztePruefung
        }

        enum CodingKeys: String, CodingKey, CaseIterable {
            case titelId = "titel_id", berichte, letztePruefung = "letzte_pruefung"
        }
    }

    // MARK: Ressourcen

    /// `mediathek://katalog`: alle Titel in Kurzform.
    public struct Katalog: Codable, Sendable, Equatable {
        public var stand: Zeitpunkt
        public var titel: [TitelKurz]

        public init(stand: Zeitpunkt, titel: [TitelKurz]) {
            self.stand = stand
            self.titel = titel
        }

        enum CodingKeys: String, CodingKey, CaseIterable { case stand, titel }
    }

    // `mediathek://pruefliste` ist `Pruefliste`, `mediathek://geraete` `Liste<Geraet>`,
    // `mediathek://quellen` `Liste<Quelle>`, `mediathek://auftraege` `Liste<Auftrag>`,
    // `mediathek://titel/{id}` `Titel`, `mediathek://titel/{id}/sidecar` `Sidecar`.

    // MARK: genres_auflisten, serien_auflisten, serie_folgen

    public struct GenresEingabe: Codable, Sendable, Equatable {
        public var sprache: String?
        public init(sprache: String? = nil) { self.sprache = sprache }
        enum CodingKeys: String, CodingKey, CaseIterable { case sprache }
    }

    /// Wie `GET /genres`.
    public typealias GenresAusgabe = GenreListe

    public struct SerienEingabe: Codable, Sendable, Equatable, Seitenweise {
        public var limit: Int?
        public var ab: Int?
        public var nach: String?
        public init(limit: Int? = nil, ab: Int? = nil, nach: String? = nil) {
            self.limit = limit
            self.ab = ab
            self.nach = nach
        }
        enum CodingKeys: String, CodingKey, CaseIterable { case limit, ab, nach }
    }

    /// Wie `GET /serien`.
    public typealias SerienAusgabe = Serienliste

    public struct SerieFolgenEingabe: Codable, Sendable, Equatable, Seitenweise {
        public var serieId: String
        public var staffel: Int?
        public var limit: Int?
        public var ab: Int?
        public var nach: String?
        public init(serieId: String, staffel: Int? = nil, limit: Int? = nil, ab: Int? = nil, nach: String? = nil) {
            self.serieId = serieId
            self.staffel = staffel
            self.limit = limit
            self.ab = ab
            self.nach = nach
        }
        enum CodingKeys: String, CodingKey, CaseIterable { case serieId = "serie_id", staffel, limit, ab, nach }
    }

    /// Wie `GET /serien/{id}/folgen`.
    public typealias SerieFolgenAusgabe = Suchergebnis

    // MARK: versatz_lesen, versatz_setzen

    public struct VersatzLesenEingabe: Codable, Sendable, Equatable {
        public var dateiId: String
        public init(dateiId: String) { self.dateiId = dateiId }
        enum CodingKeys: String, CodingKey, CaseIterable { case dateiId = "datei_id" }
    }

    public struct VersatzSetzenEingabe: Codable, Sendable, Equatable {
        public var dateiId: String
        public var tonMs: Int?
        public var untertitelMs: Int?
        public init(dateiId: String, tonMs: Int? = nil, untertitelMs: Int? = nil) {
            self.dateiId = dateiId
            self.tonMs = tonMs
            self.untertitelMs = untertitelMs
        }
        enum CodingKeys: String, CodingKey, CaseIterable { case dateiId = "datei_id", tonMs = "ton_ms", untertitelMs = "untertitel_ms" }
    }

    /// Wie `GET`/`PUT /dateien/{id}/versatz`.
    public typealias VersatzAusgabe = Versatz

    // MARK: merkliste_lesen, merkliste_setzen

    public struct MerklisteLesenEingabe: Codable, Sendable, Equatable, Seitenweise {
        public var limit: Int?
        public var ab: Int?
        public var nach: String?
        public var sprache: String?
        public init(limit: Int? = nil, ab: Int? = nil, sprache: String? = nil, nach: String? = nil) {
            self.limit = limit
            self.ab = ab
            self.nach = nach
            self.sprache = sprache
        }
        enum CodingKeys: String, CodingKey, CaseIterable { case limit, ab, nach, sprache }
    }

    /// Wie `GET /listen/merkliste`.
    public typealias MerklisteLesenAusgabe = Liste<ListenEintrag>

    public struct MerklisteSetzenEingabe: Codable, Sendable, Equatable {
        public var titelId: String
        public var gemerkt: Bool
        public init(titelId: String, gemerkt: Bool) {
            self.titelId = titelId
            self.gemerkt = gemerkt
        }
        enum CodingKeys: String, CodingKey, CaseIterable { case titelId = "titel_id", gemerkt }
    }

    public struct MerklisteSetzenAusgabe: Codable, Sendable, Equatable {
        public var titelId: String
        public var gemerkt: Bool
        /// Nur, wenn gemerkt.
        public var hinzugefuegtAm: Zeitpunkt?
        public init(titelId: String, gemerkt: Bool, hinzugefuegtAm: Zeitpunkt? = nil) {
            self.titelId = titelId
            self.gemerkt = gemerkt
            self.hinzugefuegtAm = hinzugefuegtAm
        }
        enum CodingKeys: String, CodingKey, CaseIterable { case titelId = "titel_id", gemerkt, hinzugefuegtAm = "hinzugefuegt_am" }
    }

    // MARK: profile_auflisten

    /// Ohne Eingabe.
    public struct ProfileAuflistenEingabe: Codable, Sendable, Equatable {
        public init() {}
    }

    /// Wie `GET /profile`, dazu das aktive Profil der Verbindung (`profil_id` aus `GET /ich`).
    public struct ProfileAuflistenAusgabe: Codable, Sendable, Equatable {
        public var eintraege: [Profil]
        public var aktiv: String
        public init(eintraege: [Profil], aktiv: String) {
            self.eintraege = eintraege
            self.aktiv = aktiv
        }
        enum CodingKeys: String, CodingKey, CaseIterable { case eintraege, aktiv }
    }

    // MARK: gleiche_filme_entscheiden

    public struct GleicheFilmeEingabe: Codable, Sendable, Equatable {
        public var titelIds: [String]
        public var entscheidung: GleicheFilmeEntscheidung.Wahl
        public init(titelIds: [String], entscheidung: GleicheFilmeEntscheidung.Wahl) {
            self.titelIds = titelIds
            self.entscheidung = entscheidung
        }
        enum CodingKeys: String, CodingKey, CaseIterable { case titelIds = "titel_ids", entscheidung }
    }

    /// Wie `POST /pruefen/gleiche-filme`.
    public typealias GleicheFilmeAusgabe = GleicheFilmeErgebnis
}

/// Listenwerkzeuge (`titel_suchen`, `serien_auflisten`, `serie_folgen`, `merkliste_lesen`): Fortsetzung mit
/// `nach` (der Cursor `weiter` der vorigen Seite, wie bei REST). `ab` (Zahl) ist seit 1.0.0-rc.1 veraltet
/// und faellt mit 1.0.0 weg (openapi.yaml, Versionsregel).
public protocol Seitenweise {
    var ab: Int? { get }
    var nach: String? { get }
}

extension Seitenweise {
    /// Erster Eintrag der Seite: aus `nach` (`s<n>` bzw. `o<n>`), sonst aus `ab`, sonst 0; nil bei ungueltigem `nach`.
    /// Sind beide da, gilt `nach`.
    public var start: Int? {
        if let nach, !nach.isEmpty {
            // Cursor sind undurchsichtig; beide Server bilden sie als Buchstabe und Zahl (`s20`, `o20`)
            guard let b = nach.first, b.isLetter, let n = Int(nach.dropFirst()), n >= 0 else { return nil }
            return n
        }
        return max(ab ?? 0, 0)
    }
}
