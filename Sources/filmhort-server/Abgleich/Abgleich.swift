#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif
import FilmhortProtokoll
import NIOConcurrencyHelpers

/// Abgleich mit externen Quellen: Wikidata (SPARQL, ohne Schluessel) immer, TMDB nur mit
/// `tmdbSchluessel`. Liefert Kandidaten mit Punkten; was davon in die Identitaet geht,
/// entscheidet `Katalog.abgleichen` (nie `bestaetigt`).
final class Abgleich: @unchecked Sendable {
    let ablage: Ablage
    private let schluessel: NIOLockedValueBox<String?>

    /// Seit Server-Sitzung 65 zur Laufzeit aenderbar (`PATCH /einstellungen` mit `tmdb_schluessel`): der Stand des
    /// Abgleichs nennt, ob TMDB an ist, also gleicht der naechste Lauf jeden Titel einmal neu ab.
    var tmdbSchluessel: String? { schluessel.withLockedValue { $0 } }

    init(ablage: Ablage, tmdbSchluessel: String?) {
        self.ablage = ablage
        schluessel = NIOLockedValueBox(Self.sauber(tmdbSchluessel))
    }

    func tmdbSetzen(_ s: String?) { schluessel.withLockedValue { $0 = Self.sauber(s) } }

    private static func sauber(_ s: String?) -> String? { s.flatMap { $0.ohneRand(" ").isEmpty ? nil : $0.ohneRand(" ") } }

    struct Kandidat: Codable, Sendable, Equatable {
        var quelle: Herkunft
        var wikidataId: String?
        var tmdbId: Int?
        var tmdbSerie: Int?
        var imdbId: String?
        var titel: String
        var originaltitel: String?
        var jahr: Int?
        /// Sekunden; der erste Wert (Wikidata) bzw. die Laufzeit von TMDB.
        var dauer: Double?
        var serie: Bool
        /// Adresse des Posters (Commons oder TMDB).
        var poster: String?
        /// Logo (Wikidata P154), fuer Serien ohne Poster.
        var logo: String? = nil
        /// Querformat-Bild: TMDB-Backdrop oder Wikidata P18 (ob es quer ist, prueft `hintergrund(_:)`).
        var hintergrund: String? = nil
        /// Weitere Namen (Aliasse de/en), nur zum Vergleichen.
        var namen: [String]? = nil
        var punkte: Double = 0
        /// Nur gesetzt, wenn ein spaeterer, kuerzerer Suchtext ihn fand (0,1 Punkte weniger).
        var suchtext: String? = nil
        /// Warum er so viele Punkte hat (`gruende(_:_:)`), seit Stand 8; die Texte entstehen beim Ausgeben neu.
        var gruende: [PruefEintrag.Kandidat.Grund]? = nil
        /// Alle Laufzeiten aus Wikidata (P2047, Sekunden), nur wenn es mehrere sind (Server-Sitzung 59): Kino- und
        /// laengere Fassung, meist ohne Qualifikator. Verglichen wird mit der naechsten (`naechsteDauer`).
        var dauern: [Double]? = nil
        /// Laufzeit von TMDB (Sekunden) neben der aus Wikidata (Server-Sitzung 65, nur mit Schluessel): eine weitere
        /// Quelle im Vergleich (`naechsteDauer`); passt sie, nennt der Beleg `vergleich_quelle` `tmdb`.
        var tmdbDauer: Double? = nil
        /// Quelle, Urheber und Lizenz von `poster` (sonst `logo`), nur beim Kandidaten der Zuordnung (Server-Sitzung 60,
        /// Abgleich-Stand 12; `bildNachweis(_:)`).
        var bildNachweis: BildNachweis? = nil
        /// `bild`: `poster` stammt aus Wikidata P18 (irgendein Bild zum Objekt), nicht aus P3383 (Filmplakat). Seit
        /// Server-Sitzung 64 (Abgleich-Stand 13) wird ein solches Bild am Kandidaten der Zuordnung bewertet (`bildUrteil`).
        var posterArt: String? = nil
        /// Warum das Bild aus P18 kein Poster wurde (`foto`, `ohne_bezug`, `ungeprueft`); `poster` ist dann leer.
        var bildGrund: String? = nil
    }

    enum Fehler: Error, CustomStringConvertible {
        case dienst(String, Int, String? = nil)
        var description: String {
            switch self { case let .dienst(d, s, anfang): "\(d) antwortet \(s)\(anfang.map { ": " + $0 } ?? "")" }
        }
    }

    // MARK: Wikidata

    /// Film, Spielfilm, Animationsfilm (2), Fernsehfilm, Kurzfilm, animierter Kurzfilm, Anime-Kurzfilm; Fernsehserie, Miniserie.
    /// Die beiden Kurzfilm-Unterklassen seit Server-Sitzung 56: Big Buck Bunny (Q282456) und Sol Levante (Q90691447) sind
    /// nur das, nicht "Kurzfilm" (Lauf 53: kein Kandidat).
    static let wikidataTypen = ["Q11424", "Q24869", "Q29168811", "Q202866", "Q506240", "Q24862", "Q17517379", "Q117209498", "Q5398426", "Q1259759"]
    static let serienTypen: Set<String> = ["Q5398426", "Q1259759"]

    static func sparqlText(_ s: String) -> String {
        "\"" + s.replacing("\\", with: "\\\\").replacing("\"", with: "\\\"").replacing("\n", with: " ") + "\""
    }

    /// Abfrage nach Suchtext (EntitySearch), Wikidata-ID oder TMDB-ID.
    static func sparql(suche: String? = nil, sprache: String = "de", wikidataId: String? = nil, tmdbId: Int? = nil) -> String {
        var auswahl = ""
        if let suche {
            auswahl = """
                SERVICE wikibase:mwapi { bd:serviceParam wikibase:endpoint "www.wikidata.org"; wikibase:api "EntitySearch";
                  mwapi:search \(sparqlText(suche)); mwapi:language "\(sprache)"; mwapi:limit "50". ?item wikibase:apiOutputItem mwapi:item. }
                """
        } else if let wikidataId, wikidataId.allSatisfy({ $0.isLetter || $0.isNumber }) {
            auswahl = "VALUES ?item { wd:\(wikidataId) }"
        } else if let tmdbId {
            auswahl = "{ ?item wdt:P4947 \"\(tmdbId)\" } UNION { ?item wdt:P4983 \"\(tmdbId)\" }"
        }
        // Rueckfall fuer den Originaltitel (Server-Sitzung 57): alle Werte von P1476 und die Codes der Originalsprache,
        // gewaehlt wird in Swift (`originaltitelRueckfall`). Nur bei der Abfrage nach Kennung (ein Objekt): bei der Suche
        // ueber 50 Objekte vervielfachten die Titel je Sprache die Zeilen (Q42051: acht) bis an die Grenze.
        let rueckfall = suche == nil ? """

              OPTIONAL { ?item wdt:P1476 ?jeder }
              OPTIONAL { ?item wdt:P364 ?us . OPTIONAL { ?us wdt:P424 ?uc1 } OPTIONAL { ?us wdt:P218 ?uc2 } }
            """ : ""
        return """
            SELECT ?item ?itemLabel ?typ ?datum ?beginn ?tmdb ?tmdbSerie ?imdb ?dauer ?plakat ?bild ?logo ?original ?alias ?englisch\(suche == nil ? " ?jeder ?uc1 ?uc2" : "") WHERE {
              \(auswahl)
              ?item wdt:P31 ?typ . VALUES ?typ { \(wikidataTypen.map { "wd:" + $0 }.joined(separator: " ")) }
              OPTIONAL { ?item wdt:P577 ?datum }
              OPTIONAL { ?item wdt:P580 ?beginn }
              OPTIONAL { ?item wdt:P4947 ?tmdb } OPTIONAL { ?item wdt:P4983 ?tmdbSerie } OPTIONAL { ?item wdt:P345 ?imdb }
              OPTIONAL { ?item p:P2047/psv:P2047 [ wikibase:quantityAmount ?dauer; wikibase:quantityUnit wd:Q7727 ] }
              OPTIONAL { ?item wdt:P3383 ?plakat }
              OPTIONAL { ?item wdt:P18 ?bild }
              OPTIONAL { ?item wdt:P154 ?logo }
              OPTIONAL { ?item wdt:P1476 ?original . ?item wdt:P364 ?ursprache . OPTIONAL { ?ursprache wdt:P424 ?code1 }
                OPTIONAL { ?ursprache wdt:P218 ?code2 } FILTER(LANGMATCHES(LANG(?original), ?code1) || LANGMATCHES(LANG(?original), ?code2)) }\(rueckfall)
              OPTIONAL { ?item skos:altLabel ?alias FILTER(LANG(?alias) = "\(sprache)" || LANG(?alias) = "en") }
              OPTIONAL { ?item rdfs:label ?en FILTER(LANG(?en) = "en") } OPTIONAL { ?item rdfs:label ?mul FILTER(LANG(?mul) = "mul") }
              BIND(COALESCE(?en, ?mul) AS ?englisch)
              SERVICE wikibase:label { bd:serviceParam wikibase:language "\(sprache),en". }
            } LIMIT 1000
            """
    }

    struct SparqlAntwort: Decodable {
        struct Wert: Decodable {
            var value: String
            var lang: String?
            enum CodingKeys: String, CodingKey { case value, lang = "xml:lang" }
        }
        struct Ergebnisse: Decodable { var bindings: [[String: Wert]] }
        var results: Ergebnisse
    }

    /// Zeilen je Objekt zusammenfassen: fruehestes Jahr, erste Werte sonst.
    static func kandidaten(sparql json: String) throws -> [Kandidat] {
        let a = try JSONDecoder().decode(SparqlAntwort.self, from: Data(json.utf8))
        var reihe: [String] = []
        var nach: [String: Kandidat] = [:]
        // P18 (Bild) nur, wenn es kein P3383 (Filmplakat) gibt: Plakate sind selten frei, auf Commons
        // fehlen sie fast immer (Pi 09.11.2026: 2 von 91 Objekten mit P3383, 23 mit P18)
        var bilder: [String: String] = [:]
        // Serien haben selten ein Erscheinungsdatum (P577), meist nur den Beginn (P580): Jahr daraus
        var beginn: [String: Int] = [:]
        // Rueckfall fuer den Originaltitel: alle Werte von P1476 mit Sprache, Codes der Originalsprache (P364)
        var jeder: [String: [(wert: String, sprache: String?)]] = [:]
        var ursprachen: [String: Set<String>] = [:]
        // Alle Werte von P2047 (Server-Sitzung 59, Owner 13.11.): die Zeilen kamen schon immer, gelesen wurde der erste
        var dauern: [String: [Double]] = [:]
        for b in a.results.bindings {
            guard let item = b["item"]?.value, let q = item.split(separator: "/").last.map(String.init) else { continue }
            let typ = b["typ"]?.value.split(separator: "/").last.map(String.init) ?? ""
            var k = nach[q] ?? Kandidat(quelle: .wikidata, wikidataId: q, titel: b["itemLabel"]?.value ?? q, serie: false)
            if nach[q] == nil { reihe.append(q) }
            if serienTypen.contains(typ) { k.serie = true }
            if let d = b["datum"]?.value, d.count >= 4, let j = Int(d.prefix(4)), j > 1800 { k.jahr = min(k.jahr ?? j, j) }
            if let d = b["beginn"]?.value, d.count >= 4, let j = Int(d.prefix(4)), j > 1800 { beginn[q] = min(beginn[q] ?? j, j) }
            if k.tmdbId == nil, let t = b["tmdb"].flatMap({ Int($0.value) }) { k.tmdbId = t }
            if k.tmdbSerie == nil, let t = b["tmdbSerie"].flatMap({ Int($0.value) }) { k.tmdbSerie = t }
            if k.imdbId == nil { k.imdbId = b["imdb"]?.value }
            if let m = b["dauer"].flatMap({ Double($0.value) }), m > 0 {
                if k.dauer == nil { k.dauer = m * 60 }
                if !(dauern[q] ?? []).contains(m * 60) { dauern[q, default: []].append(m * 60) }
            }
            if k.poster == nil, let p = b["plakat"]?.value { k.poster = commonsBild(p) }
            if bilder[q] == nil, let p = b["bild"]?.value { bilder[q] = commonsBild(p) }
            if k.hintergrund == nil, let p = b["bild"]?.value { k.hintergrund = commonsBild(p, breite: 1280) }
            if k.logo == nil, let p = b["logo"]?.value { k.logo = commonsBild(p) }
            if k.originaltitel == nil, let o = b["original"]?.value, o != k.titel { k.originaltitel = o }
            if let j = b["jeder"], !(jeder[q] ?? []).contains(where: { $0.wert == j.value && $0.sprache == j.lang }) { jeder[q, default: []].append((j.value, j.lang)) }
            for c in ["uc1", "uc2"] { if let w = b[c]?.value { ursprachen[q, default: []].insert(w) } }
            // Englische Bezeichnung (Sitzung 55): gegen eine englische Bestandsliste oder Disc, wenn die deutsche anders heisst.
            // Wikidata fuehrt sie oft nur noch als "mul" (mehrsprachig), etwa "Star Wars: Episode V – The Empire Strikes Back".
            if let en = b["englisch"]?.value, en != k.titel, !(k.namen ?? []).contains(en) { k.namen = [en] + (k.namen ?? []) }
            if let al = b["alias"]?.value, al != k.titel, !(k.namen ?? []).contains(al), (k.namen?.count ?? 0) < 13 { k.namen = (k.namen ?? []) + [al] }
            nach[q] = k
        }
        for (q, b) in bilder where nach[q]?.poster == nil { nach[q]?.poster = b; nach[q]?.posterArt = "bild" }
        for (q, j) in beginn where nach[q]?.jahr == nil { nach[q]?.jahr = j }
        for (q, d) in dauern where d.count > 1 { nach[q]?.dauern = d }
        for (q, werte) in jeder where nach[q]?.originaltitel == nil {
            if let o = originaltitelRueckfall(werte, ursprachen: ursprachen[q] ?? []), o != nach[q]?.titel { nach[q]?.originaltitel = o }
        }
        // Ohne Bezeichnung in de/en liefert der Label-Dienst die Kennung: dann Originaltitel oder Alias
        return reihe.compactMap { q in
            guard var k = nach[q] else { return nil }
            if k.titel == q, let ersatz = k.originaltitel ?? k.namen?.first {
                k.titel = ersatz
                if k.originaltitel == ersatz { k.originaltitel = nil }
            }
            return k
        }
    }

    /// Originaltitel, wenn die Abfrage keinen in der Originalsprache fand (Server-Sitzung 57). Erst der Wert, dessen
    /// Sprache ohne Region zur Originalsprache passt (P364 "amerikanisches Englisch" `en-us` gegen den Titel in `en`:
    /// `LANGMATCHES` verlangt den ganzen Code), dann der einzige Wert (auch derselbe Text in mehreren Sprachen; so war
    /// es vor Sitzung 56 fuer Filme ohne P364). Bei mehreren verschiedenen ohne passende Sprache keiner: ein beliebiger
    /// war bei tit-222 der koreanische.
    static func originaltitelRueckfall(_ werte: [(wert: String, sprache: String?)], ursprachen: Set<String>) -> String? {
        func stamm(_ s: String) -> String { String(s.lowercased().prefix { $0 != "-" && $0 != "_" }) }
        let codes = Set(ursprachen.map(stamm))
        if let w = werte.first(where: { w in w.sprache.map { s in codes.contains { $0 == stamm(s) || Sprachcode.gleich($0, stamm(s)) } } ?? false }) {
            return w.wert
        }
        let texte = Set(werte.map(\.wert))
        return texte.count == 1 ? texte.first : nil
    }

    /// `http://commons.wikimedia.org/wiki/Special:FilePath/X.jpg` -> https, 500 Pixel breit.
    static func commonsBild(_ s: String, breite: Int = 500) -> String {
        var u = s.hasPrefix("http://") ? "https://" + s.dropFirst(7) : s
        if !u.contains("?") { u += "?width=\(breite)" }
        return u
    }

    /// Adresse eines Hintergrunds, der als solcher taugt: ein TMDB-Backdrop ist immer quer, ein Bild aus
    /// Commons (P18) nur, wenn es mindestens 4:3 breit ist. Dazu holt der Server es einmal in den
    /// Zwischenspeicher (`bilder/`), aus dem es spaeter auch ausgeliefert wird. `nil` ohne Bild, bei
    /// Hochformat oder wenn Commons gerade nicht antwortet (der naechste Abgleich versucht es wieder).
    func hintergrund(_ k: Kandidat?) async -> String? {
        guard let u = k?.hintergrund else { return nil }
        if u.hasPrefix("https://image.tmdb.org/") { return u }
        guard let (pfad, _) = try? await ablage.bild(u), let b = Posix.lesen(pfad, hoechstens: 20 << 20) else { return nil }
        return Bildmasse.querformat(b) ? u : nil
    }

    /// Adresse eines Posters, das als solches taugt (Liste 15 Punkt 5): TMDB-Poster sind immer hochkant;
    /// ein Bild aus Commons (P3383, Rueckfall P18, Logo P154) nur, wenn es hoeher als breit ist. Ein queres
    /// P18 wird so nur noch Hintergrund (`hintergrund(_:)`). Antwortet Commons gerade nicht, bleibt das Bild
    /// ungeprueft stehen (wie vor der Pruefung; ein Poster ist besser als keins).
    func poster(_ u: String?) async -> String? {
        guard let u else { return nil }
        if u.hasPrefix("https://image.tmdb.org/") { return u }
        guard let (pfad, _) = try? await ablage.bild(u), let b = Posix.lesen(pfad, hoechstens: 20 << 20) else { return u }
        return Bildmasse.masse(b) == nil || Bildmasse.hochformat(b) ? u : nil
    }

    /// Nachweis eines Bildes (Server-Sitzung 60): bei Commons Dateiseite, Lizenz und Urheber aus `imageinfo`
    /// (`extmetadata`), ueber den Zwischenspeicher wie die Wikidata-Antworten (30 Tage); bei TMDB nur die Quelle.
    /// Antwortet Commons nicht, bleiben Quelle und Seite (die Seite nennt die Lizenz auch).
    func bildNachweis(_ u: String?) async -> BildNachweis? { await bildAngaben(u)?.nachweis }

    /// Was Commons zu einem Bild sagt: der Nachweis und, fuer die Bewertung eines Bildes aus P18, Kategorien und
    /// Beschreibung. Eine Abfrage je Bild (Stand 13: dieselbe wie fuer den Nachweis, mit zwei Feldern mehr).
    struct BildAngaben: Sendable, Equatable {
        var nachweis: BildNachweis
        /// Kategorien der Dateiseite, wie Commons sie nennt (`A|B|C`); nil, wenn Commons nicht geantwortet hat.
        var kategorien: String?
        var beschreibung: String?
    }

    func bildAngaben(_ u: String?) async -> BildAngaben? {
        guard let u else { return nil }
        if u.hasPrefix("https://image.tmdb.org/") { return BildAngaben(nachweis: .tmdb) }
        guard let name = Self.commonsDatei(u) else { return nil }
        var a = BildAngaben(nachweis: BildNachweis(quelle: "commons", seite: "https://commons.wikimedia.org/wiki/File:" + name))
        let api = "https://commons.wikimedia.org/w/api.php?action=query&format=json&prop=imageinfo&iiprop=extmetadata"
            + "&iiextmetadatafilter=LicenseShortName%7CLicenseUrl%7CArtist%7CCategories%7CImageDescription&titles=File%3A" + name
        if let (status, text, _) = try? await ablage.text(api, abstand: .milliseconds(200), gueltig: Self.istJSON), status == 200, let text {
            if let m = Self.commonsLizenz(text) { a.nachweis.lizenz = m.lizenz; a.nachweis.lizenzUrl = m.url; a.nachweis.urheber = m.urheber }
            if let m = Self.commonsMetadaten(text) {
                a.kategorien = m["Categories"] ?? ""
                a.beschreibung = m["ImageDescription"].map(Self.klartext)
            }
        }
        return a
    }

    // MARK: Bewertung eines Bildes aus P18 (Server-Sitzung 64, Befund 19 der App)

    /// Passt ein Bild aus Wikidata P18 als Poster zum Werk? P18 ist "irgendein Bild zum Objekt": am Pi waren von 21
    /// solchen Bildern 11 Fotos (Messe-Cosplay bei Shaun of the Dead, Premiere, Festival, Drehort, Buswerbung,
    /// Freizeitpark, Museum) oder sachfremd (ein Bildschirmschoner bei Matrix), 10 Plakate oder Schriftzuege.
    enum Bildurteil: Equatable, Sendable {
        /// Ein Plakat: zaehlt wie P3383.
        case plakat
        /// Schriftzug oder Titelbild: zaehlt wie P154, nach einem Logo aus P154.
        case logo
        /// Kein Poster. `foto`: Aufnahme von Veranstaltung, Drehort, Personen oder Werbung; `ohne_bezug`: weder Plakat noch
        /// Schriftzug erkennbar; `ungeprueft`: Commons hat nicht geantwortet.
        case unpassend(String)
    }

    /// Woerter, die ein Plakat bzw. einen Schriftzug nennen (Kategorien, Dateiname, Beschreibung; klein geschrieben).
    static let plakatWoerter = ["poster", "plakat", "affiche", "locandina"]
    static let logoWoerter = ["logo", "title card", "titelkarte", "wordmark", "schriftzug"]
    /// Kategorien, die Commons an Fotos haengt: Kamera, Flickr, Veranstaltungen, Drehorte, Ausstellungen, Werbung.
    static let fotoWoerter = ["taken with", "flickr", "cosplay", "premiere", "festival", "convention", "wondercon", "comic-con", "comic con",
                              "location shooting", "film set", "studio tour", "museum", "advertisement", "photographed in",
                              "photographs taken on"]

    /// Urteil aus dem, was Commons zur Datei sagt. Ein Foto bleibt ein Foto, auch wenn sein Name "Poster" enthaelt (das
    /// fotografierte Plakat an der Bushaltestelle); ohne Foto-Merkmal genuegt ein Plakat- oder Logo-Wort in den
    /// Kategorien, im Dateinamen oder in der Beschreibung. Das Seitenverhaeltnis entscheidet danach wie bisher, ob ein
    /// Plakat hochkant als `abgleich` oder eingepasst als `kandidat` gezeigt wird (`poster(_:)`), es macht aus einem Foto
    /// kein Poster: das Messefoto war 3:4 hochkant.
    static func bildUrteil(kategorien: String?, beschreibung: String?, datei: String) -> Bildurteil {
        guard let kategorien else { return .unpassend("ungeprueft") }
        let k = kategorien.lowercased()
        if fotoWoerter.contains(where: { k.contains($0) }) { return .unpassend("foto") }
        let name = Abfrage.dekodiere(Substring(datei)).lowercased().replacing("_", with: " ")
        let texte = [k, name, (beschreibung ?? "").lowercased()]
        if texte.contains(where: { t in plakatWoerter.contains { t.contains($0) } }) { return .plakat }
        if texte.contains(where: { t in logoWoerter.contains { t.contains($0) } }) { return .logo }
        return .unpassend("ohne_bezug")
    }

    /// Den Kandidaten der Zuordnung mit bewertetem Bild (Reihenfolge P3383 Plakat, P154 Logo, P18 nur wenn es passt):
    /// - `poster` aus P3383 oder TMDB: unveraendert.
    /// - `poster` aus P18, Urteil Plakat: bleibt.
    /// - Urteil Logo: bleibt nur ohne Logo aus P154 (sonst gilt das Logo).
    /// - unpassend: `poster` leer, `bildGrund` gesetzt; mit Logo aus P154 zeigt der Titel das Logo, sonst nichts.
    /// Dazu die Angaben zum Bild, das danach gilt (fuer den Nachweis).
    func bewertet(_ k: Kandidat) async -> (kandidat: Kandidat, nachweis: BildNachweis?) {
        var k = k
        guard k.posterArt == "bild", let p = k.poster, let datei = Self.commonsDatei(p) else {
            return (k, await bildNachweis(k.poster ?? k.logo))
        }
        let a = await bildAngaben(p)
        switch Self.bildUrteil(kategorien: a?.kategorien, beschreibung: a?.beschreibung, datei: datei) {
        case .plakat: return (k, a?.nachweis)
        case .logo:
            if k.logo == nil { return (k, a?.nachweis) }
            k.poster = nil
        case .unpassend(let grund):
            k.poster = nil; k.bildGrund = grund
        }
        return (k, await bildNachweis(k.logo))
    }

    /// Dateiname (wie in der Adresse kodiert) aus `.../wiki/Special:FilePath/<name>?width=500`.
    static func commonsDatei(_ u: String) -> String? {
        guard u.hasPrefix("https://commons.wikimedia.org/"), let r = u.range(of: "/Special:FilePath/") else { return nil }
        let name = u[r.upperBound...].prefix { $0 != "?" && $0 != "#" }
        return name.isEmpty ? nil : String(name)
    }

    /// `extmetadata` der ersten Seite aus der Antwort von `imageinfo` (Rohwerte); `nil` ohne Seite oder Angaben.
    static func commonsMetadaten(_ text: String) -> [String: String]? {
        struct Wert: Decodable { var value: String? }
        struct Info: Decodable { var extmetadata: [String: Wert]? }
        struct Seite: Decodable { var imageinfo: [Info]? }
        struct Abfrage: Decodable { var pages: [String: Seite]? }
        struct Antwort: Decodable { var query: Abfrage? }
        guard let a = try? JSONDecoder().decode(Antwort.self, from: Data(text.utf8)),
              let m = a.query?.pages?.values.first?.imageinfo?.first?.extmetadata else { return nil }
        return m.compactMapValues(\.value)
    }

    /// Lizenz, Adresse der Lizenz und Urheber aus der Antwort von `imageinfo`; `nil` ohne Seite oder Angaben.
    static func commonsLizenz(_ text: String) -> (lizenz: String?, url: String?, urheber: String?)? {
        guard let m = commonsMetadaten(text) else { return nil }
        func wert(_ k: String) -> String? {
            m[k].map(klartext).flatMap { $0.isEmpty ? nil : $0 }
        }
        let r = (lizenz: wert("LicenseShortName"), url: wert("LicenseUrl"), urheber: wert("Artist"))
        return r.lizenz == nil && r.url == nil && r.urheber == nil ? nil : r
    }

    /// HTML (Commons liefert `Artist` als Verweis) als eine Zeile Text: Tags weg, die ueblichen Entitaeten aufgeloest.
    static func klartext(_ html: String) -> String {
        var r = "", inTag = false
        for z in html {
            if z == "<" { inTag = true } else if z == ">" { inTag = false } else if !inTag { r.append(z.isNewline ? " " : z) }
        }
        for (e, z) in [("&quot;", "\""), ("&#039;", "'"), ("&#39;", "'"), ("&lt;", "<"), ("&gt;", ">"), ("&nbsp;", " "), ("&amp;", "&")] {
            r = r.replacing(e, with: z)
        }
        return r.split(whereSeparator: { $0 == " " }).joined(separator: " ")
    }

    /// Vollstaendiges JSON (nicht abgeschnitten, kein HTML)?
    @Sendable static func istJSON(_ t: String) -> Bool {
        (try? JSONDecoder().decode(JSONWert.self, from: Data(t.utf8))) != nil
    }

    func wikidata(_ sparql: String) async throws -> [Kandidat] {
        let url = "https://query.wikidata.org/sparql?format=json&query=" + Abruf.kodiert(sparql)
        // Wikidata bricht Abfragen nach 60 s selbst ab
        let (status, text, anfang) = try await ablage.text(url, kopf: [("Accept", "application/sparql-results+json")], zeitlimit: 65,
                                                           gueltig: Self.istJSON)
        guard status == 200, let text else {
            if status == 400 || status == 404 { return [] }
            throw Fehler.dienst("Wikidata", status, anfang)
        }
        return try Self.kandidaten(sparql: text)
    }

    // MARK: TMDB

    struct TMDBTreffer: Decodable {
        var id: Int
        var title: String?
        var name: String?
        var original_title: String?
        var original_name: String?
        var release_date: String?
        var first_air_date: String?
        var runtime: Int?
        var poster_path: String?
        var backdrop_path: String? = nil
    }

    struct TMDBSuche: Decodable { var results: [TMDBTreffer] }

    /// v3-Schluessel (32 Hex-Zeichen) als `api_key`, sonst als Lese-Token (v4, Bearer).
    func tmdb(_ pfad: String, _ abfrage: [(String, String)]) async throws -> String? {
        guard let s = tmdbSchluessel else { return nil }
        let teile = abfrage.map { "\($0.0)=\(Abruf.kodiert($0.1))" }
        let ohne = "https://api.themoviedb.org/3" + pfad + (teile.isEmpty ? "" : "?" + teile.joined(separator: "&"))
        let v3 = s.count == 32 && s.allSatisfy(\.isHexDigit)
        let url = v3 ? ohne + (teile.isEmpty ? "?" : "&") + "api_key=" + Abruf.kodiert(s) : ohne
        let (status, text, anfang) = try await ablage.text(url, schluessel: ohne, kopf: v3 ? [] : [("Authorization", "Bearer " + s)],
                                                           abstand: .milliseconds(100), gueltig: Self.istJSON)
        if status == 404 { return nil }
        guard status == 200 else { throw Fehler.dienst("TMDB", status, anfang) }
        return text
    }

    static func tmdbKandidat(_ t: TMDBTreffer, serie: Bool) -> Kandidat {
        let datum = serie ? t.first_air_date : t.release_date
        let titel = (serie ? t.name : t.title) ?? ""
        let original = serie ? t.original_name : t.original_title
        return Kandidat(quelle: .tmdb, tmdbId: serie ? nil : t.id, tmdbSerie: serie ? t.id : nil, titel: titel,
                        originaltitel: original == titel ? nil : original, jahr: datum.flatMap { Int($0.prefix(4)) },
                        dauer: t.runtime.flatMap { $0 > 0 ? Double($0 * 60) : nil }, serie: serie,
                        poster: t.poster_path.map { "https://image.tmdb.org/t/p/w500" + $0 },
                        hintergrund: t.backdrop_path.map { "https://image.tmdb.org/t/p/w1280" + $0 })
    }

    /// Details zu einer TMDB-ID ergaenzen (deutscher Titel, Laufzeit, Poster).
    func tmdbErgaenzen(_ k: Kandidat) async throws -> Kandidat {
        guard tmdbSchluessel != nil, let id = k.serie ? k.tmdbSerie : k.tmdbId else { return k }
        guard let text = try await tmdb(k.serie ? "/tv/\(id)" : "/movie/\(id)", [("language", "de-DE")]) else { return k }
        let d = Self.tmdbKandidat(try JSONDecoder().decode(TMDBTreffer.self, from: Data(text.utf8)), serie: k.serie)
        var r = k
        // Bei einem Kandidaten aus Wikidata bleibt dessen Laufzeit; die von TMDB kommt dazu (Server-Sitzung 65)
        if k.quelle == .tmdb || k.dauer == nil { r.dauer = d.dauer ?? k.dauer }
        else if let t = d.dauer, t != k.dauer, !(k.dauern ?? []).contains(t) { r.tmdbDauer = t }
        // Ein TMDB-Poster ist ein Filmplakat: die Bewertung eines Bildes aus Wikidata P18 entfaellt
        if d.poster != nil { r.posterArt = nil; r.bildGrund = nil }
        r.poster = d.poster ?? k.poster
        r.hintergrund = d.hintergrund ?? k.hintergrund
        r.jahr = k.jahr ?? d.jahr
        if r.originaltitel == nil, let o = d.originaltitel { r.originaltitel = o }
        return r
    }

    // MARK: Kandidaten

    struct Anfrage: Sendable, Equatable {
        var titel: String
        var jahr: Int?
        var serie: Bool
        /// Sekunden, aus der Datei.
        var dauer: Double?
        var wikidataId: String?
        var tmdbId: Int?
        /// PAL-DVD (25 Bilder/s): Filme laufen 4 % schneller als im Kino.
        var pal: Bool = false
        /// Teil einer Fassung auf mehreren Discs (Server-Sitzung 65): alle Teile zusammen.
        var teile: Teile?
    }

    /// Teile einer Fassung (Disc 1/2, Teil A/B, Extended ueber zwei Discs): Zahl und Summe der Laufzeiten in Sekunden.
    struct Teile: Sendable, Equatable {
        var anzahl: Int
        var summe: Double
    }

    static func anfrage(_ i: Identitaet, art: TitelArt, dauer: Double?, pal: Bool = false, teile: Teile? = nil) -> Anfrage {
        let serie = art == .folge || i.serie != nil
        return Anfrage(titel: i.serie?.titel ?? i.titel, jahr: serie ? nil : i.jahr, serie: serie, dauer: serie ? nil : dauer,
                       wikidataId: serie ? i.serie?.wikidataId : i.wikidataId, tmdbId: serie ? i.serie?.tmdbId : i.tmdbId, pal: pal,
                       teile: serie ? nil : teile)
    }

    /// Die Laufzeiten, die Punkte und Gruende vergleichen: die der Datei, und wenn sie nicht passt, aber alle Teile
    /// zusammen passen, die Summe (Server-Sitzung 65).
    static func dauerZumVergleich(_ k: Kandidat, _ a: Anfrage) -> (ist: Double, soll: Double)? {
        guard !a.serie, let d = a.dauer, let kd = naechsteDauer(k, ist: d, pal: a.pal) else { return nil }
        if !laufzeitPasst(ist: d, soll: kd, pal: a.pal), let t = a.teile, let s = naechsteDauer(k, ist: t.summe, pal: a.pal),
           laufzeitPasst(ist: t.summe, soll: s, pal: a.pal) {
            return (t.summe, s)
        }
        return (d, kd)
    }

    /// Teil-Angabe am Ende eines Dateinamens ("… (2001) - disc1.iso", "… Teil 2.mkv", "… CD-B"): Stamm ohne die Angabe
    /// (normalisiert, mit Titel und Jahr) und der Teil (1 bis 9 oder a bis d). Sonst nil.
    static func teilAngabe(_ name: String) -> (stamm: String, teil: String)? {
        var stamm = name
        if let p = stamm.lastIndex(of: "."), stamm.distance(from: p, to: stamm.endIndex) <= 5 { stamm = String(stamm[..<p]) }
        var w = Zuordnung.normal(stamm).split(separator: " ").map(String.init)
        guard let letzt = w.last else { return nil }
        let woerter = ["disc", "disk", "cd", "dvd", "teil", "part", "pt"]
        func wert(_ x: String) -> String? {
            if let n = Int(x), (1...9).contains(n), x.count <= 2 { return String(n) }
            return x.count == 1 && "abcd".contains(x) ? x : nil
        }
        if let wort = woerter.first(where: { letzt.hasPrefix($0) && letzt.count > $0.count }), let t = wert(String(letzt.dropFirst(wort.count))) {
            w.removeLast()
            return w.isEmpty ? nil : (w.joined(separator: " "), t)
        }
        if w.count >= 3, woerter.contains(w[w.count - 2]), let t = wert(letzt) {
            w.removeLast(2)
            return (w.joined(separator: " "), t)
        }
        return nil
    }

    /// Woerter im Namen, die eine laengere Fassung nennen (Server-Sitzung 65, Owner 16.11.2026).
    static let fassungsWoerter = ["extended", "director s cut", "directors cut", "director cut", "super duper cut", "langfassung",
                                  "unrated", "uncut", "final cut", "ultimate cut", "ultimate edition", "special edition",
                                  "erweiterte fassung", "lange fassung", "redux"]

    /// Das erste Fassungswort in einem der Texte (Titel, Dateiname), sonst nil.
    static func fassungswort(_ texte: [String]) -> String? {
        for t in texte {
            let n = " " + Zuordnung.normal(t).split(separator: " ").joined(separator: " ") + " "
            if let w = fassungsWoerter.first(where: { n.contains(" " + $0 + " ") }) { return w }
        }
        return nil
    }

    /// Kinolaufzeit gegen die Datei: gleich innerhalb 3 Minuten, bei PAL auch nach 24/25.
    static func laufzeitPasst(ist: Double, soll: Double, pal: Bool) -> Bool {
        abs(ist - soll) <= 180 || (pal && abs(ist - soll * 24_000 / 1001 / 25) <= 180)
    }

    /// Die Laufzeit des Kandidaten, mit der die Datei verglichen wird (Server-Sitzung 59, (a)): die erste, die passt,
    /// sonst die naechste. Wikidata fuehrt oft Kino- und laengere Fassung (Return of the Jedi 130 und 134 min, Disc 134,8).
    static func naechsteDauer(_ k: Kandidat, ist: Double, pal: Bool) -> Double? {
        var alle = k.dauer.map { [$0] } ?? []
        for d in (k.dauern ?? []) + (k.tmdbDauer.map { [$0] } ?? []) where !alle.contains(d) { alle.append(d) }
        if let p = alle.first(where: { laufzeitPasst(ist: ist, soll: $0, pal: pal) }) { return p }
        return alle.min { abs(ist - $0) < abs(ist - $1) }
    }

    /// Woher die Laufzeit `soll` stammt: TMDB, wenn nur die zweite Laufzeit von dort sie nennt, sonst die Quelle des Kandidaten.
    static func dauerQuelle(_ k: Kandidat, _ soll: Double) -> Herkunft {
        soll == k.tmdbDauer && soll != k.dauer && !(k.dauern ?? []).contains(soll) ? .tmdb : k.quelle
    }

    /// Bis zu diesem Anteil laenger als Wikidata/TMDB ist die Datei vielleicht eine andere Fassung (Server-Sitzung 59, (b)).
    static let andereFassungAnteil = 0.08
    /// Mit einem Fassungswort im Namen (Extended, Director's Cut, Super Duper Cut ...) bis zu diesem Anteil
    /// (Server-Sitzung 65, Owner 16.11.2026; am Pi Deadpool 2 Super Duper Cut mit 12,6 %).
    static let fassungswortAnteil = 0.25

    /// Laeuft die Datei mehr als 3 Minuten, aber hoechstens 8 % laenger als der Kandidat, und stuetzt ein zweiter Beleg
    /// das Werk, ist die Laufzeit kein Gegenbeleg, sondern ein Hinweis (Server-Sitzung 59, Owner 13.11.: Special Edition
    /// gegen Kinofassung, am Pi 10 Titel). Zweiter Beleg: der Titel des Kandidaten passt, und dazu die Pruefsumme der
    /// Bestandsliste, Titel und Jahr der Bestandsliste oder die Bezeichnung der Disc. Kuerzer oder weiter daneben bleibt
    /// es `passt: false`; ohne zweiten Beleg auch (sonst sagte die Laufzeit gegen Namensvettern nichts mehr).
    static func andereFassung(ist: Double, soll: Double, belege: [Beleg], kandidat k: Kandidat, fassungswort wort: String? = nil) -> Meldung? {
        guard ist > soll + 180, ist <= soll * (1 + (wort == nil ? andereFassungAnteil : fassungswortAnteil)) else { return nil }
        let q = k.quelle
        guard let titel = belege.last(where: { $0.feld == .titel && $0.quelle == q }), titel.passt == true else { return nil }
        if belege.contains(where: { $0.feld == .jahr && $0.quelle == q && $0.passt == false }) { return nil }
        let pruefsumme = belege.contains { $0.feld == .discId && $0.quelle == .bestand && $0.passt == true }
        let jahr = k.jahr.map { kj in belege.contains { $0.feld == .jahr && $0.quelle == .bestand && $0.wert.zahl.map { abs($0 - Double(kj)) <= 1 } == true } } ?? false
        let titelUndJahr = titel.vergleichQuelle == .bestand && jahr
        let bezeichnung = belege.contains { $0.feld == .discTitel && $0.quelle == .disc && $0.passt == true }
        guard pruefsumme || titelUndJahr || bezeichnung else { return nil }
        var werte: [String: JSONWert] = ["minuten": .ganz(Int(((ist - soll) / 60).rounded())), "prozent": .ganz(Int((100 * (ist / soll - 1)).rounded()))]
        // Das Wort nur, wenn es den Hinweis traegt (mehr als 8 %): sonst gilt die Regel wie bisher
        if let wort, ist > soll * (1 + andereFassungAnteil) { werte["fassung"] = .text(wort) }
        return Meldung("laufzeit_andere_fassung", werte)
    }

    /// Laufzeit-Beleg der Datei gegen den Kandidaten: mit der naechsten Laufzeit (a), neutral mit Hinweis bei einer
    /// moeglichen anderen Fassung (b).
    static func laufzeitBeleg(ist: Double, kandidat k: Kandidat, pal: Bool, belege: [Beleg], fassungswort wort: String? = nil,
                              teile: Teile? = nil) -> Beleg? {
        guard let soll = naechsteDauer(k, ist: ist, pal: pal) else { return nil }
        let passt = laufzeitPasst(ist: ist, soll: soll, pal: pal)
        // Teil einer Fassung (Server-Sitzung 65, Owner 16.11.2026): alle Teile zusammen gegen die Laufzeit; passt die Summe,
        // passt der Beleg mit Hinweis `laufzeit_teile`; ist sie laenger, gelten die Regeln der anderen Fassung fuer die Summe.
        if !passt, let t = teile, t.anzahl > 1, let s = naechsteDauer(k, ist: t.summe, pal: pal) {
            let minuten = JSONWert.ganz(Int((t.summe / 60).rounded()))
            if laufzeitPasst(ist: t.summe, soll: s, pal: pal) {
                return Beleg(feld: .laufzeit, quelle: .disc, wert: .zahl(ist), vergleichQuelle: dauerQuelle(k, s), vergleichWert: .zahl(s),
                             toleranz: 180, passt: true, hinweis: Meldung("laufzeit_teile", ["teile": .ganz(t.anzahl), "minuten": minuten]))
            }
            if let h = andereFassung(ist: t.summe, soll: s, belege: belege, kandidat: k, fassungswort: wort) {
                return Beleg(feld: .laufzeit, quelle: .disc, wert: .zahl(ist), vergleichQuelle: dauerQuelle(k, s), vergleichWert: .zahl(s),
                             toleranz: 180, passt: nil, hinweis: h)
            }
        }
        let hinweis = passt ? nil : andereFassung(ist: ist, soll: soll, belege: belege, kandidat: k, fassungswort: wort)
        return Beleg(feld: .laufzeit, quelle: .disc, wert: .zahl(ist), vergleichQuelle: dauerQuelle(k, soll), vergleichWert: .zahl(soll),
                     toleranz: 180, passt: hinweis == nil ? passt : nil, hinweis: hinweis)
    }

    /// Traeger am Ende eines Disc-Titels ("Rogue One: A Star Wars Story - Blu-ray™"), Server-Sitzung 55.
    static let traeger = ["blu ray", "bluray", "dvd", "uhd", "4k", "ultra hd", "4k ultra hd"]

    /// Ein Name (des Kandidaten, einer Disc) und ein Titel meinen dasselbe Werk: aehnlich ueber die Suchtexte beider
    /// (ohne Fassung, Disc- und Traeger-Zusatz, Reihen-Vorsatz), oder der Name endet mit dem Titel ohne seinen
    /// Reihen-Vorsatz ("Star Wars Episode VI: Return of the Jedi" zu "Star Wars – Return of the Jedi"; Server-Sitzung 55,
    /// Lauf 52: zwei Discs blieben offen, weil Wikidata die Episode voranstellt).
    static func gleichesWerk(_ name: String, _ titel: String) -> Bool {
        // der Name selbst zuerst: alles, was vor Sitzung 55 passte, passt weiter
        let namen = [name] + suchtexte(name), texte = suchtexte(titel)
        if namen.contains(where: { n in texte.contains { Zuordnung.aehnlich(n, $0) } }) { return true }
        let normal = namen.map(Zuordnung.normal)
        for t in texte.dropFirst() {
            let x = Zuordnung.normal(t)
            guard x.split(separator: " ").count >= 2, x.count >= 8 else { continue }
            if normal.contains(where: { $0.hasSuffix(" " + x) }) { return true }
        }
        return false
    }

    /// Artikel am Anfang, die eine Disc-Bezeichnung oft weglaesst ("EMPIRE_STRIKES_BACK" fuer "The Empire Strikes Back").
    static let artikel: Set<String> = ["the", "a", "an", "der", "die", "das", "ein", "eine"]

    /// Wie `gleichesWerk`, dazu ohne Artikel am Anfang auf beiden Seiten (Server-Sitzung 56). Nur fuer Bezeichnungen und
    /// Titel der Disc gegen einen Titel: dort fehlt der Artikel oft, beim Vergleich von Titeln untereinander zaehlt er.
    /// Der Rest muss mindestens zwei Woerter und acht Zeichen haben ("The Thing" gegen "THING" bleibt ohne Beleg).
    static func gleicheBezeichnung(_ bezeichnung: String, _ titel: String) -> Bool {
        if gleichesWerk(bezeichnung, titel) { return true }
        func ohne(_ s: String) -> String {
            let w = Zuordnung.normal(s).split(separator: " ")
            return (w.count > 1 && artikel.contains(String(w[0])) ? w.dropFirst() : w[...]).joined(separator: " ")
        }
        let b = ohne(bezeichnung)
        guard b.split(separator: " ").count >= 2, b.count >= 8 else { return false }
        return suchtexte(titel).contains { ohne($0) == b }
    }

    static let fassungen = ["kinofassung", "extended", "extended edition", "extended cut", "directors cut", "director s cut",
                            "super duper cut", "special edition", "uncut", "remastered", "unrated", "theatrical cut"]

    /// Suchtexte, bester zuerst: der Titel ohne Fassung/Disc-Zusatz, ohne Reihen-Vorsatz
    /// ("Star Wars – A New Hope" -> "A New Hope"), mit Umlauten statt ae/oe/ue.
    static func suchtexte(_ titel: String) -> [String] {
        var t = titel
        // " - disc1", " - Disc 2", " - Kinofassung" am Ende
        for trenner in [" - ", " – "] {
            if let r = t.ranges(of: trenner).last {
                let rest = Zuordnung.normal(String(t[r.upperBound...]))
                if rest.hasPrefix("disc") || rest.hasPrefix("cd") || fassungen.contains(rest) || traeger.contains(where: { rest == $0 || rest.hasPrefix($0 + " ") }) {
                    t = String(t[..<r.lowerBound])
                }
            }
        }
        let n = Zuordnung.normal(t)
        for f in fassungen where n.hasSuffix(" " + f) {
            let woerter = t.split(separator: " ")
            t = woerter.dropLast(f.split(separator: " ").count).joined(separator: " ")
            break
        }
        var r = [t.ohneRand(" ")]
        for trenner in [" – ", " - ", ": "] {
            if let x = t.firstRange(of: trenner) {
                let nach = String(t[x.upperBound...]).ohneRand(" ")
                if nach.count >= 4 { r.append(nach) }
                break
            }
        }
        if t.contains("oe") || t.contains("ae") || t.contains("ue") {
            r.append(t.replacing("oe", with: "ö").replacing("ae", with: "ä").replacing("ue", with: "ü"))
        }
        var gesehen = Set<String>()
        return r.filter { !$0.isEmpty && gesehen.insert($0).inserted }
    }

    /// Kandidaten, beste zuerst: ueber bekannte IDs, sonst Suche je Suchtext (de, dann en), bis
    /// einer eindeutig ist, sonst TMDB-Suche. Treffer spaeterer Suchtexte zaehlen 0,1 weniger.
    func kandidaten(_ a: Anfrage) async throws -> [Kandidat] {
        var k: [Kandidat] = []
        if a.wikidataId != nil || a.tmdbId != nil {
            k = try await wikidata(Self.sparql(wikidataId: a.wikidataId, tmdbId: a.wikidataId == nil ? a.tmdbId : nil))
        } else {
            for (n, text) in Self.suchtexte(a.titel).enumerated() {
                var b = a
                b.titel = text
                var neu = try await wikidata(Self.sparql(suche: text))
                if neu.isEmpty { neu = try await wikidata(Self.sparql(suche: text, sprache: "en")) }
                for x in neu.indices {
                    neu[x].punkte = max(0, Self.punkte(neu[x], b) - (n == 0 ? 0 : 0.1))
                    if n > 0 { neu[x].suchtext = text }
                }
                for x in neu where !k.contains(where: { $0.wikidataId == x.wikidataId }) { k.append(x) }
                if Self.eindeutig(k.sorted { $0.punkte > $1.punkte }, a) != nil { break }
            }
        }
        if k.isEmpty, a.wikidataId == nil, tmdbSchluessel != nil {
            var q = [("query", a.titel), ("language", "de-DE")]
            if let j = a.jahr { q.append((a.serie ? "first_air_date_year" : "year", "\(j)")) }
            if let text = try await tmdb(a.serie ? "/search/tv" : "/search/movie", q) {
                k = try JSONDecoder().decode(TMDBSuche.self, from: Data(text.utf8)).results.prefix(10).map { Self.tmdbKandidat($0, serie: a.serie) }
            }
        }
        for n in k.indices {
            let voll = Self.punkte(k[n], a)
            // Traegt der volle Titel ebenso weit, zaehlt der kuerzere Suchtext nicht mehr
            if voll >= k[n].punkte { k[n].suchtext = nil }
            k[n].punkte = max(k[n].punkte, voll)
        }
        k.sort { $0.punkte > $1.punkte }
        k = Array(k.filter { $0.punkte > 0 }.prefix(8))
        if let erster = k.first, erster.punkte >= 0.7 {
            k[0] = try await tmdbErgaenzen(erster)
            k[0].punkte = max(erster.punkte, Self.punkte(k[0], a))
        }
        for n in k.indices { k[n].gruende = Self.gruende(k[n], a).map(PruefEintrag.Kandidat.Grund.init) }
        // Gewinnt der erste nur, weil die anderen bloss aehnlich heissen, steht das als Grund dabei (kein stiller Sieger)
        if let a1 = k.first, a1.punkte >= 0.7 {
            let nah = k.dropFirst().filter { $0.punkte > a1.punkte - 0.15 && $0.wikidataId != a1.wikidataId }
            if !nah.isEmpty, Self.einzigGleich(a1, nah, a) {
                k[0].gruende = (k[0].gruende ?? []) + [PruefEintrag.Kandidat.Grund(Meldung("kandidat_einziger_gleicher", ["anzahl": .ganz(nah.count)]))]
            }
        }
        return k
    }

    /// Die Gruende hinter `punkte(_:_:)` fuer Menschen (Pruefliste), in derselben Reihenfolge; nur, was zaehlt.
    static func gruende(_ k: Kandidat, _ a: Anfrage) -> [Meldung] {
        let ueberId = (a.wikidataId != nil && a.wikidataId == k.wikidataId) || (a.tmdbId != nil && a.tmdbId == (a.serie ? k.tmdbSerie : k.tmdbId))
        let namen = [k.titel, k.originaltitel].compactMap { $0 } + (k.namen ?? [])
        let gesucht = k.suchtext ?? a.titel
        var r: [Meldung] = []
        if ueberId { r.append(Meldung("kandidat_ueber_kennung")) }
        else if namen.contains(where: { Zuordnung.normal($0) == Zuordnung.normal(gesucht) }) { r.append(Meldung("kandidat_titel_gleich")) }
        else if namen.contains(where: { Zuordnung.aehnlich($0, gesucht) }) { r.append(Meldung("kandidat_titel_aehnlich")) }
        if let s = k.suchtext { r.append(Meldung("kandidat_suchtext", ["suchtext": .text(s)])) }
        if let j = a.jahr, let kj = k.jahr {
            let w: [String: JSONWert] = ["jahr": .ganz(kj), "erwartet": .ganz(j)]
            r.append(j == kj ? Meldung("kandidat_jahr_gleich", ["jahr": .ganz(kj)]) : Meldung(abs(j - kj) == 1 ? "kandidat_jahr_nah" : "kandidat_jahr_anders", w))
        }
        if let v = dauerZumVergleich(k, a) {
            let d = v.ist, kd = v.soll, m = Int((kd / 60).rounded())
            r.append(laufzeitPasst(ist: d, soll: kd, pal: a.pal) ? Meldung("kandidat_laufzeit_passt", ["minuten": .ganz(m)])
                     : Meldung("kandidat_laufzeit_anders", ["minuten": .ganz(m), "datei_minuten": .ganz(Int((d / 60).rounded()))]))
        }
        if (a.serie ? k.tmdbSerie : k.tmdbId) != nil { r.append(Meldung("kandidat_tmdb_kennung")) }
        if k.serie != a.serie { r.append(Meldung(k.serie ? "kandidat_ist_serie" : "kandidat_ist_film")) }
        return r
    }

    /// Titel gleich (1, auch ueber eine bekannte Kennung oder einen Alias), aehnlich (0,8) oder nicht (0).
    static func titelStufe(_ k: Kandidat, _ a: Anfrage) -> Double {
        let ueberId = (a.wikidataId != nil && a.wikidataId == k.wikidataId) || (a.tmdbId != nil && a.tmdbId == (a.serie ? k.tmdbSerie : k.tmdbId))
        let namen = [k.titel, k.originaltitel].compactMap { $0 } + (k.namen ?? [])
        return ueberId || namen.contains(where: { Zuordnung.normal($0) == Zuordnung.normal(a.titel) }) ? 1
            : namen.contains(where: { Zuordnung.aehnlich($0, a.titel) }) ? 0.8 : 0
    }

    /// 0...1: Titel 0,6 (gleich, auch Alias) bzw. 0,48 (aehnlich), Jahr +0,25 (gleich) / +0,1 (ein
    /// Jahr) / -0,3, Titel und Jahr genau +0,1, Laufzeit +0,15 (3 Minuten) / -0,15, TMDB-Kennung
    /// +0,1, falsche Art halbiert. Ueber eine
    /// bekannte ID zaehlt der Titel als gleich.
    static func punkte(_ k: Kandidat, _ a: Anfrage) -> Double {
        let ueberId = (a.wikidataId != nil && a.wikidataId == k.wikidataId) || (a.tmdbId != nil && a.tmdbId == (a.serie ? k.tmdbSerie : k.tmdbId))
        let t = titelStufe(k, a)
        guard t > 0 else { return 0 }
        var p = 0.6 * t
        if let j = a.jahr, let kj = k.jahr { p += abs(j - kj) == 0 ? 0.25 : abs(j - kj) == 1 ? 0.1 : -0.3 }
        // Titel und Jahr genau: vor Prologen, Making-ofs und Kurzfilmen gleichen Namens
        if t == 1, !ueberId, let j = a.jahr, j == k.jahr { p += 0.1 }
        if let v = dauerZumVergleich(k, a) { p += laufzeitPasst(ist: v.ist, soll: v.soll, pal: a.pal) ? 0.15 : -0.15 }
        // Mit TMDB-Kennung ist es das Werk selbst, nicht eine Staffel oder ein Nebeneintrag.
        if (a.serie ? k.tmdbSerie : k.tmdbId) != nil { p += 0.1 }
        if k.serie != a.serie { p *= 0.5 }
        return (min(1, max(0, p)) * 100).rounded() / 100
    }

    /// Der beste Kandidat, wenn er eindeutig ist: mindestens 0,7 Punkte und 0,15 vor dem naechsten. Mit der Anfrage
    /// auch, wenn er als einziger der richtigen Art genau so heisst und alle, die ihm naeher als 0,15 kommen, nur
    /// aehnlich heissen ("Misfits" vor "Misfits & Monsters" und "Misfits of Science"; Server-Sitzung 55, Lauf 52:
    /// 37 Folgen blieben deshalb offen). Ein Kandidat mit demselben Titel bleibt ein Gleichstand.
    static func eindeutig(_ k: [Kandidat], _ anfrage: Anfrage? = nil) -> Kandidat? {
        guard let a = k.first, a.punkte >= 0.7 else { return nil }
        let nah = k.dropFirst().filter { $0.punkte > a.punkte - 0.15 && $0.wikidataId != a.wikidataId }
        if nah.isEmpty { return a }
        return einzigGleich(a, nah, anfrage) ? a : nil
    }

    /// `a` heisst als einziger genau wie gesucht, hat die richtige Art, und keiner aus `nah` heisst so.
    static func einzigGleich(_ a: Kandidat, _ nah: [Kandidat], _ anfrage: Anfrage?) -> Bool {
        guard let q = anfrage, a.serie == q.serie, titelStufe(a, q) == 1 else { return false }
        return nah.allSatisfy { titelStufe($0, q) < 1 }
    }

    /// Alle Namen des Kandidaten: Bezeichnung, Originaltitel, Aliase.
    static func namen(_ k: Kandidat) -> [String] {
        [k.titel, k.originaltitel].compactMap { $0 } + (k.namen ?? [])
    }

    /// Disc-Titel, die nicht zum Titel passten, nach dem Abgleich neu (Server-Sitzung 55): ein deutscher Disc-Titel
    /// ("Die Rückkehr der Jedi-Ritter") gegen einen englischen aus der Bestandsliste ist kein Widerspruch, wenn das
    /// Werk, zu dem beide passen, ihn als Namen traegt. Nur nach einem Kandidaten, dessen Titelbeleg passt; der Beleg
    /// vergleicht dann mit dem Kandidaten. Bezeichnungen der Disc ("RETURN_OF_THE_JEDI") ohne Gegenbeleg passen,
    /// wenn sie dasselbe Werk nennen.
    static func discTitelNeu(_ belege: [Beleg], _ k: Kandidat) -> [Beleg] {
        belege.map { b in
            guard b.feld == .discTitel, b.quelle == .disc, b.passt != true, case let .text(roh) = b.wert else { return b }
            let wert = String(roh.map { $0 == "_" ? " " : $0 })
            if case let .text(v)? = b.vergleichWert, gleicheBezeichnung(wert, v) {
                var x = b
                x.passt = true
                return x
            }
            guard let n = namen(k).first(where: { gleicheBezeichnung(wert, $0) }) else { return b }
            return Beleg(feld: .discTitel, quelle: .disc, wert: b.wert, vergleichQuelle: k.quelle, vergleichWert: .text(n), passt: true)
        }
    }

    /// Identitaet mit den Angaben des Kandidaten und Belegen dazu. Nie `bestaetigt`; vorhandene
    /// Angaben (Jahr, IDs) bleiben, Widersprueche werden Belege mit `passt: false`. `dauern`: die Dauern aller
    /// Originalfassungen des Titels (nil, wenn eine fehlt); ein Film behaelt nur Disc-Laufzeiten, die zu einer passen.
    static func anwenden(_ k: Kandidat, auf alt: Identitaet, art: TitelArt, dauer: Double?, pal: Bool = false,
                         dauern: [Double]? = nil, teile: Teile? = nil) -> Identitaet {
        var i = alt
        let q = k.quelle
        let film = !(art == .folge || i.serie != nil)
        // Belege eines frueheren Abgleichs weg, Laufzeit der Datei ohne alten Vergleich (gleiche Stelle)
        i.belege = alt.belege.compactMap { b in
            if b.quelle == .wikidata || b.quelle == .tmdb { return nil }
            if b.feld == .laufzeit, b.quelle == .disc {
                // Veraltet (Server-Sitzung 56): angelegt mit einer frueheren Hauptplaylist (am Pi 21 Filme, etwa 18750,7 s
                // fuer die Schleife 00020 statt 8087,4 s fuer den Film); die Technik der Fassung ist seitdem neu gelesen.
                if film, let dauern, !dauern.isEmpty, let w = b.wert.zahl, !dauern.contains(where: { abs(w - ($0 * 10).rounded() / 10) < 0.05 }) {
                    return nil
                }
                if b.vergleichQuelle != nil { return Beleg(feld: .laufzeit, quelle: .disc, wert: b.wert, passt: nil) }
            }
            return b
        }
        let extern: Set<String> = ["wikidata", "tmdb"]
        let vergleich = i.belege.last { $0.feld == .titel && !extern.contains($0.quelle.rawValue) }?.quelle ?? .dateiname
        if art == .folge || i.serie != nil {
            if var s = i.serie {
                s.wikidataId = s.wikidataId ?? k.wikidataId
                s.tmdbId = s.tmdbId ?? k.tmdbSerie
                i.belege.append(Beleg(feld: .titel, quelle: q, wert: .text(k.titel), vergleichQuelle: vergleich, vergleichWert: .text(s.titel),
                                      passt: namen(k).contains { gleichesWerk($0, s.titel) }))
                i.serie = s
            }
        } else {
            i.wikidataId = i.wikidataId ?? k.wikidataId
            i.tmdbId = i.tmdbId ?? k.tmdbId
            i.belege.append(Beleg(feld: .titel, quelle: q, wert: .text(k.titel), vergleichQuelle: vergleich, vergleichWert: .text(alt.titel),
                                  passt: namen(k).contains { gleichesWerk($0, alt.titel) }))
            if i.belege.last?.passt == true { i.belege = discTitelNeu(i.belege, k) }
            if let kj = k.jahr {
                i.belege.append(Beleg(feld: .jahr, quelle: q, wert: .ganz(kj), vergleichQuelle: alt.jahr == nil ? nil : vergleich,
                                      vergleichWert: alt.jahr.map { .ganz($0) }, passt: alt.jahr.map { abs($0 - kj) <= 1 }))
                if i.jahr == nil { i.jahr = kj }
            }
            if let erste = k.dauer {
                i.laufzeitSoll = erste
                // Verglichen wird die Laufzeit der Hauptfassung (`dauer`): der Disc-Beleg mit genau ihr, ohne `dauer` der erste.
                // Ein Titel mit mehreren Dateien hat mehrere Disc-Belege (Sitzung 55, Lauf 52: 13067 s neben 6404,9 s).
                // .zahl oder .ganz: eine ganze Zahl kommt aus der Datenbank als .ganz zurueck; bis Sitzung 55 fiel ein
                // solcher Beleg durch, und jeder Lauf haengte einen weiteren aus der Fassung an.
                let disc = i.belege.indices.filter { i.belege[$0].feld == .laufzeit && i.belege[$0].quelle == .disc && i.belege[$0].wert.zahl != nil }
                let datei = dauer.map { d in disc.first { abs(i.belege[$0].wert.zahl! - (d * 10).rounded() / 10) < 0.05 } } ?? disc.first
                // Fassungswort im Titel oder Dateinamen (Server-Sitzung 65)
                let wort = fassungswort([alt.titel] + alt.belege.compactMap { b in
                    guard b.feld == .titel, b.quelle == .dateiname, case let .text(t) = b.wert else { return nil }
                    return t
                })
                // Gegen die naechste Laufzeit des Kandidaten, die dann auch `laufzeitSoll` ist (Server-Sitzung 59).
                if let n = datei, let ist = i.belege[n].wert.zahl,
                   let b = laufzeitBeleg(ist: ist, kandidat: k, pal: pal, belege: i.belege, fassungswort: wort, teile: teile) {
                    i.belege[n] = b
                    i.laufzeitSoll = b.vergleichWert?.zahl ?? erste
                } else if let d = dauer, var b = laufzeitBeleg(ist: d, kandidat: k, pal: pal, belege: i.belege, fassungswort: wort, teile: teile) {
                    b.wert = .zahl((d * 10).rounded() / 10)
                    i.belege.append(b)
                    i.laufzeitSoll = b.vergleichWert?.zahl ?? erste
                }
            }
            // Ein Originaltitel aus einem frueheren Abgleich desselben Werks weicht dem neuen, auch keinem (Sprache nach P364,
            // Server-Sitzung 56: tit-222 trug den koreanischen); einen von Hand gesetzten (Herkunft `nutzer`) aendert er nie.
            let selbes = k.wikidataId != nil && i.wikidataId == k.wikidataId || k.tmdbId != nil && i.tmdbId == k.tmdbId
            if selbes && alt.herkunft != .nutzer { i.originaltitel = k.originaltitel } else if i.originaltitel == nil { i.originaltitel = k.originaltitel }
        }
        if !i.gesperrt, i.status != .bestaetigt {
            if alt.herkunft != .nutzer { i.herkunft = q }
            i.status = Zuordnung.vertrauen(i) >= Zuordnung.schwelleVorschlag ? .vorschlag : .offen
        }
        return i
    }
}
