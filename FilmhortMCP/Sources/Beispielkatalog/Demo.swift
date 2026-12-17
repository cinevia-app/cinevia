import FilmhortProtokoll
import Foundation

/// Demo-Katalog (`mcp-beispielserver --demo <ordner> --testmedien <ordner>`): Titel, Serien und Fortschritt aus
/// `<ordner>/katalog.json` statt der Beispieldaten, Poster aus `<ordner>/poster/<titel-id>.png`. Jede Fassung
/// leiht sich Bytes, Technik und Kapitel von einem Testmedium (`"medium"`), damit sie wirklich abspielbar ist.
/// Gedacht fuer Vorfuehrungen und Store-Bilder der Clients; die Inhalte (frei erfundene Titel) liegen beim Client.
///
/// ```json
/// {"name": "Mediathek", "quelle": "Demo-Mediathek",
///  "titel": [{"id": "tit-2001", "titel": "Der Leuchtturm", "jahr": 2021, "laufzeit": 5940, "medium": "h264-1080p23976-sdr",
///             "status": "bestaetigt", "inhalt": "…", "regie": ["…"], "genres": ["Drama"],
///             "beschreibung": "…", "genre_ids": ["Q130232"], "besetzung": ["…"], "fsk": 12, "erscheinungsdatum": "2021-05-01",
///             "en": {"beschreibung": "…", "inhalt": "…", "genres": ["drama film"], "folgentitel": "…"},
///             "serie": {"titel": "…", "staffel": 1, "folge": 2, "folgentitel": "…"},
///             "belege": [{"feld": "titel", "quelle": "dateiname", "wert": "…", "passt": true}]}],
///  "fortschritte": [{"titel": "tit-2001", "position": 2400, "gesehen": false, "vor_minuten": 30}]}
/// ```
/// Je Titel optional `"bilduntertitel": [{"spur": 3, "format": "pgs", "sprache": "ger"}]` (Server-Sitzung 48): Bildspuren
/// fuer `untertitel_erkennen` mit `--umwandler-demo`. Hintergruende liegen in `<ordner>/hintergrund/<titel-id>.png`
/// (`scripts/demo-hintergrund.py`); `bilder.hintergrund` steht nur bei Titeln, fuer die es die Datei gibt.
///
/// Poster aus dem Kandidatenbild wie am Server (Server-Sitzung 61): ein Titel ohne `poster/<titel-id>.png` mit
/// `"wikidata_id"` oder `"tmdb_id"` und Status `vorschlag` oder `bestaetigt` zeigt das Bild des Kandidaten mit
/// derselben Kennung (`kandidaten/<kandidat>.png`), `bilder.poster_herkunft` ist dann `kandidat`. Den Bildnachweis
/// traegt der Kandidat in `katalog.json`:
/// `{"wikidata_id": "Q1", "titel": "…", "bild_nachweis": {"quelle": "commons", "seite": "https://…", "lizenz": "CC BY-SA 4.0",
///   "lizenz_url": "https://…", "urheber": "…"}}`. Mit `poster/<titel-id>.png` ist die Herkunft `abgleich`.
///
/// Bild aus dem Film (Server-Sitzung 64): `<ordner>/vorschaubild/<titel-id>.png` (Querformat) steht fuer das Poster, wenn es
/// kein `poster/<titel-id>.png` gibt, vor dem Kandidatenbild; `bilder.poster_herkunft` ist `vorschaubild`, der Nachweis
/// `{"quelle": "umwandler"}`. `"poster_grund": "bild_foto"` am Titel erscheint als `bilder.poster_grund`, solange er
/// kein Poster hat (am Server: das Bild des Kandidaten ist ein Foto, kein Plakat).
///
/// Belege nehmen seit Server-Sitzung 68 `vergleich_quelle`, `vergleich_wert`, `toleranz`, `hinweis_code` und
/// `hinweis_werte` (Laufzeit-Hinweise wie am Server); `"nicht_lesbar": n` oben setzt `nicht_lesbar` der Demo-Quelle.
/// ```
/// ```
/// `laufzeit` ersetzt die Dauer des Testmediums in Technik und Fortschritt (Anzeige); abgespielt wird das kurze
/// Testmedium. Ohne `status` gilt `bestaetigt`.
public struct Demo: Sendable {
    public var titel: [Katalog.Eintrag]
    public var dateien: [Datei]
    public var fortschritte: [Fortschritt]
    public var quelle: Quelle
    public var lokal: [String: String]
    public var kapitel: [String: [Kapitel]]
    public var posterOrdner: String
    public var name: String
    public var kandidaten: [String: [PruefEintrag.Kandidat]]
    /// Bildnachweis je Kandidat (Kennung wie im Pfad: Wikidata-ID oder `tmdb-<id>`), aus `bild_nachweis`.
    public var bildNachweise: [String: BildNachweis] = [:]
    /// `poster_grund` je Titel (Server-Sitzung 64): warum ein Titel ohne Poster keins hat.
    public var posterGruende: [String: String] = [:]
    /// `hintergrund_nachweis` je Titel (Server-Sitzung 66): Nachweis des Querformat-Bildes, wenn es die Datei gibt.
    public var hintergrundNachweise: [String: BildNachweis] = [:]
    public var gleiche: [Gleiche]
    public var kopplungRechte: [Recht]?

    /// Gruppe gleicher Filme (`"gleiche": [{"titel": ["tit-2006", "tit-2008"], "tmdb_id": 1, "grund": "…"}]`)
    public struct Gleiche: Sendable, Decodable {
        public var titel: [String]
        public var tmdb_id: Int?
        public var grund: String
    }

    struct Eingabe: Decodable {
        struct T: Decodable {
            var id: String
            var titel: String
            var originaltitel: String?
            var jahr: Int?
            var laufzeit: Double?
            var medium: String
            var status: String?
            var inhalt: String?
            var regie: [String]?
            var genres: [String]?
            var beschreibung: String?
            var genre_ids: [String]?
            var besetzung: [String]?
            var fsk: Int?
            var erscheinungsdatum: String?
            var en: En?
            var serie: S?
            var belege: [B]?
            var kandidaten: [K]?
            /// Kennung des zugeordneten Films; der Kandidat mit derselben leiht dem Titel sein Bild als Poster.
            var wikidata_id: String?
            var tmdb_id: Int?
            /// Wie am Server seit Sitzung 64: der Kandidat fuehrt ein Bild, das kein Poster ist (`bild_foto`,
            /// `bild_ohne_bezug`, `bild_ungeprueft`). Erscheint als `bilder.poster_grund`, solange der Titel kein Poster hat.
            var poster_grund: String?
            /// Nachweis des Hintergrunds (`hintergrund/<titel-id>.png`), wie `bild_nachweis` eines Kandidaten.
            var hintergrund_nachweis: BildNachweis?
            /// Bildspuren (PGS, VobSub) zusaetzlich zur Technik des Testmediums, damit `untertitel_erkennen` im Demo
            /// etwas zu erkennen hat (die MKV-Testmedien haben keine): `[{"spur": 3, "format": "pgs", "sprache": "ger"}]`.
            /// Nur in der Liste der Spuren; Bilder liefert der Beispielserver nicht.
            var bilduntertitel: [U]?
        }
        /// Kandidat wie im Protokoll, dazu `bild_nachweis` (das Protokoll nennt den Nachweis erst am Poster des Titels).
        struct K: Decodable {
            var kandidat: PruefEintrag.Kandidat
            var nachweis: BildNachweis?
            enum Schluessel: String, CodingKey { case nachweis = "bild_nachweis" }
            init(from decoder: Decoder) throws {
                kandidat = try PruefEintrag.Kandidat(from: decoder)
                nachweis = try decoder.container(keyedBy: Schluessel.self).decodeIfPresent(BildNachweis.self, forKey: .nachweis)
            }
        }
        struct U: Decodable { var spur: Int, format: String, sprache: String? }
        struct S: Decodable { var titel: String, staffel: Int, folge: Int, folgentitel: String? }
        struct En: Decodable { var beschreibung: String?, inhalt: String?, genres: [String]?, folgentitel: String? }
        /// Beleg wie im Protokoll; `wert` und `vergleich_wert` als Text oder Zahl. Seit Server-Sitzung 68 auch
        /// `hinweis_code`/`hinweis_werte` (etwa `laufzeit_andere_fassung`, `laufzeit_teile`): der Text kommt aus der
        /// Vorlage des Meldungskatalogs, wie am Server.
        struct B: Decodable {
            var feld: String, quelle: String, wert: JSONWert, passt: Bool?
            var vergleich_quelle: String?, vergleich_wert: JSONWert?, toleranz: Double?
            var hinweis_code: String?, hinweis_werte: [String: JSONWert]?
        }
        struct F: Decodable { var titel: String, position: Double, gesehen: Bool?, vor_minuten: Int? }
        var name: String?
        var quelle: String?
        var titel: [T]
        var fortschritte: [F]?
        var gleiche: [Gleiche]?
        var kopplung_rechte: [String]?
        /// `nicht_lesbar` der Demo-Quelle (Server-Sitzung 68): so viele Dateien darf der Server nicht lesen. Nur fuer
        /// die Anzeige in `GET /quellen`; Stream und HLS der Demo bleiben lesbar.
        var nicht_lesbar: Int?
    }

    public enum Fehler: Error, CustomStringConvertible {
        case mediumFehlt(titel: String, medium: String)
        public var description: String {
            switch self {
            case .mediumFehlt(let t, let m): "\(t): Testmedium \(m) fehlt (pruefen/testmedien.sh, --testmedien)"
            }
        }
    }

    public static let quelleId = "qu-demo"

    public static func lade(ordner: String, testmedien: [Testmedium]) throws -> Demo {
        let url = URL(fileURLWithPath: ordner)
        let e = try JSONDecoder().decode(Eingabe.self, from: Data(contentsOf: url.appendingPathComponent("katalog.json")))
        let medien = Dictionary(testmedien.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        var titel: [Katalog.Eintrag] = [], dateien: [Datei] = []
        var lokal: [String: String] = [:], kapitel: [String: [Kapitel]] = [:]
        var kandidaten: [String: [PruefEintrag.Kandidat]] = [:]
        var bildNachweise: [String: BildNachweis] = [:]
        var posterGruende: [String: String] = [:]
        var hintergrundNachweise: [String: BildNachweis] = [:]
        for t in e.titel {
            guard let m = medien[t.medium] else { throw Fehler.mediumFehlt(titel: t.id, medium: t.medium) }
            let did = t.id.replacingOccurrences(of: "tit-", with: "dat-")
            var d = m.datei
            d.id = did
            d.titelId = t.id
            d.bezeichnung = m.datei.technik.video.map { "\($0.hoehe)\($0.zeilensprung == true ? "i" : "p") \(m.datei.art.rawValue.uppercased())" }
            d.speicherorte = d.speicherorte.map { o in
                var o = o
                o.id = t.id.replacingOccurrences(of: "tit-", with: "so-")
                o.quelleId = quelleId
                o.pfad = t.titel + "." + Pfad.endung(m.pfad)
                return o
            }
            if let l = t.laufzeit { d.technik.dauer = l }
            // Bezeichnungen der Testmedien ("AC3 Pruefton") nicht zeigen
            d.technik.audio = d.technik.audio.map { var a = $0; a.bezeichnung = nil; return a }
            for u in t.bilduntertitel ?? [] where !d.technik.untertitel.contains(where: { $0.spur == u.spur }) {
                d.technik.untertitel.append(UntertitelSpur(spur: u.spur, format: UntertitelFormat(rawValue: u.format), sprache: u.sprache,
                                                           erzwungen: false, angeboten: ["roh"]))
            }
            dateien.append(d)
            lokal[did] = m.pfad
            kapitel[did] = m.kapitel
            if let g = t.poster_grund { posterGruende[t.id] = g }
            if let h = t.hintergrund_nachweis { hintergrundNachweise[t.id] = h }
            if let k = t.kandidaten {
                kandidaten[t.id] = k.map(\.kandidat)
                for x in k { if let n = x.nachweis, let kennung = Katalog.kandidatKennung(x.kandidat) { bildNachweise[kennung] = n } }
            }
            let belege = (t.belege ?? []).map { b in
                Beleg(feld: BelegFeld(rawValue: b.feld), quelle: Herkunft(rawValue: b.quelle), wert: b.wert,
                      vergleichQuelle: b.vergleich_quelle.map { Herkunft(rawValue: $0) }, vergleichWert: b.vergleich_wert,
                      toleranz: b.toleranz, passt: b.passt, hinweis: b.hinweis_code.map { Meldung($0, b.hinweis_werte ?? [:]) })
            }
            let serie = t.serie.map { SerienBezug(titel: $0.titel, staffel: $0.staffel, folge: $0.folge, folgentitel: $0.folgentitel) }
            // Folgen heissen wie beim Server "Serie S01E02"
            func zwei(_ n: Int) -> String { n < 10 ? "0\(n)" : "\(n)" }
            let name = t.serie.map { "\($0.titel) S\(zwei($0.staffel))E\(zwei($0.folge))" } ?? t.titel
            // Folgen ohne Jahr in der Identitaet (wie beim Server); das Jahr der Staffel steht nur im Katalog
            let identitaet = Identitaet(tmdbId: t.tmdb_id, wikidataId: t.wikidata_id, titel: name, originaltitel: t.originaltitel, jahr: t.serie == nil ? t.jahr : nil, laufzeitSoll: t.laufzeit,
                                        serie: serie, status: Zuordnungsstatus(rawValue: t.status ?? "bestaetigt"),
                                        belege: belege, herkunft: belege.first?.quelle ?? .dateiname)
            let hat = t.inhalt != nil || t.regie != nil || t.genres != nil || t.beschreibung != nil || t.besetzung != nil || t.fsk != nil
            func satz(_ en: Bool) -> Titel.Metadaten {
                Titel.Metadaten(regie: t.regie, genres: en ? (t.en?.genres ?? t.genres) : t.genres, inhalt: en ? (t.en?.inhalt ?? t.inhalt) : t.inhalt,
                                textsprache: en ? "eng" : "ger", beschreibung: en ? (t.en?.beschreibung ?? t.beschreibung) : t.beschreibung,
                                genreIds: t.genre_ids, laufzeit: t.laufzeit, erscheinungsdatum: t.erscheinungsdatum ?? t.jahr.map(String.init),
                                besetzung: t.besetzung.map { Array($0.prefix(10)) }, originaltitel: t.originaltitel, fsk: t.fsk,
                                folgentitel: en ? (t.en?.folgentitel ?? t.serie?.folgentitel) : t.serie?.folgentitel, quellen: ["demo"])
            }
            titel.append(Katalog.Eintrag(id: t.id, art: serie == nil ? .film : .folge, identitaet: identitaet,
                                         fassungen: [did], metadaten: hat ? satz(false) : nil, metadatenEn: hat && t.en != nil ? satz(true) : nil))
        }
        let jetzt = Date()
        let fortschritte = (e.fortschritte ?? []).compactMap { f -> Fortschritt? in
            guard let d = dateien.first(where: { $0.titelId == f.titel }) else { return nil }
            let zeit = jetzt.addingTimeInterval(-60 * Double(f.vor_minuten ?? 60)).formatted(.iso8601)
            return Fortschritt(titelId: f.titel, dateiId: d.id, position: f.position, dauer: d.technik.dauer,
                               gesehen: f.gesehen ?? false, geaendertAm: zeit, geraetId: nil)
        }
        var quelle = Quelle(id: quelleId, name: e.quelle ?? "Demo", art: .lokal, wurzel: ordner, erreichbar: true,
                            zuletztGescannt: Beispieldaten.stand, dateien: dateien.count)
        if let n = e.nicht_lesbar, n > 0 { quelle.nichtLesbar = n }
        return Demo(titel: titel, dateien: dateien, fortschritte: fortschritte, quelle: quelle, lokal: lokal, kapitel: kapitel,
                    posterOrdner: url.appendingPathComponent("poster").path, name: e.name ?? "Demo",
                    kandidaten: kandidaten, bildNachweise: bildNachweise, posterGruende: posterGruende, hintergrundNachweise: hintergrundNachweise, gleiche: e.gleiche ?? [], kopplungRechte: e.kopplung_rechte?.map { Recht(rawValue: $0) })
    }
}
