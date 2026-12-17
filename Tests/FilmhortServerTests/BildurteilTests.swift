import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_server

private typealias H = HTTPTests

/// Bewertung eines Bildes aus Wikidata P18 (Server-Sitzung 64, Auftrag 58 Punkt 2, Befund 19 der App): am Apple TV
/// stand bei Shaun of the Dead ein Messefoto als Plakat. P3383 (Plakat) vor P154 (Logo) vor P18, und P18 nur, wenn
/// Commons es als Plakat oder Schriftzug ausweist; sonst kein Poster und `poster_grund`.
@Suite("Bild aus P18 bewerten", .timeLimit(.minutes(3)))
struct BildurteilTests {
    /// Die 21 Bilder aus P18, die der Pi am 15.11.2026 als Poster zeigte: Dateiname, Kategorien und Anfang der
    /// Beschreibung, wie Commons sie nennt (gekuerzt).
    static let vomPi: [(datei: String, kategorien: String, beschreibung: String, urteil: Abgleich.Bildurteil)] = [
        ("WonderCon%202012%20-%20Ed%20and%20Shaun%20of%20the%20Dead%20%287019312491%29.jpg",
         "Taken with Sony DSC-T900|Flickr images reviewed by FlickreviewR|Cosplay at WonderCon 2012|2 cosplayers|Cosplay of Shaun of the Dead",
         "photo 2012 Pop Culture Geek taken by Doug Kline", .unpassend("foto")),
        ("Avatar%20Flight%20of%20Passage%20%2833825582954%29.jpg",
         "Taken with Canon EOS 700D|Avatar Flight of Passage|Na'vi|Animatronics|May 2017 in Florida", "Avatar Flight of Passage.", .unpassend("foto")),
        ("Deadpool,_Georgia_Viaduct,_Vancouver,_April_6_2015_-_3.jpg",
         "Flickr images reviewed by FlickreviewR|With costume|Deadpool Vancouver film set|Cosplay of Deadpool|Actors in character",
         "Deadpool, Georgia Viaduct, Vancouver, April 6 2015", .unpassend("foto")),
        ("Movie advertisement on bus in Brisbane, Australia.jpg",
         "Deadpool 2|Self-published work|Buses in Australia photographed in 2018|Advertisements on buses in Australia",
         "Movie advertisement on bus in Brisbane, Australia", .unpassend("foto")),
        ("Warner Brothers studio tour (13084977233).jpg",
         "Gravity (film)|Taken with Canon Digital IXUS 300 HS|Film costumes|Warner Bros. Studio Tour Hollywood|Warner Bros. Museum",
         "Sokol spacesuit worn by Sandra Bullock as Dr. Ryan Stone", .unpassend("foto")),
        ("InceptionCast2July10.jpg", "Ken Watanabe|Cillian Murphy|Self-published work|Flickr images reviewed by trusted users|Film premieres",
         "The cast of Inception at a premiere in July 2010", .unpassend("foto")),
        ("World War Z in Glasgow 030 (9194785674).jpg",
         "World War Z|Flickr images reviewed by FlickreviewR|Photographs by Mark Harkin|August 2011 in Glasgow|Location shooting in Scotland",
         "In August 2011 George Square and surrounding streets in Glasgow were transformed", .unpassend("foto")),
        ("Cannes 2014 (2).jpg", "Qu'est-ce qu'on a fait au Bon Dieu ?|Christian Clavier|Ary Abittan|Unidentified people",
         "L'équipe de \"Qu'est-ce qu'on a fait au bon Dieu ?\" au festival de Cannes", .unpassend("ohne_bezug")),
        ("The.Matrix.glmatrix.1.png", "XScreenSaver|Matrix digital rain|Attribution only license",
         "The Matrix - Screenshot of the famous GLMatrix screensaver", .unpassend("ohne_bezug")),
        ("The.Matrix.glmatrix.2.png", "XScreenSaver|Screensavers|Matrix digital rain|Attribution only license|Cyberspace in art",
         "The Matrix - Screenshot of the famous GLMatrix screensaver", .unpassend("ohne_bezug")),
        ("Dunkirk-Teaser-Poster-640x949.jpg", "Dunkirk (2017 film)|Film posters|Self-published work", "Dunkirk 2017", .plakat),
        ("Batman Begins logo.png", "Text logos|With trademark|PD textlogo|Batman Begins logos|2005 film logos", "Logo of Batman Begins", .logo),
        ("Batman 3.JPG", "Text logos|The Dark Knight Rises|With trademark|PD textlogo|Movie logos in English language", "Batman 3", .logo),
        ("Dune (Logo).png", "Text logos|Dune (1984 film)|PD textlogo|Movie logos in English language|Dune logos", "Logo del film Dune.", .logo),
        ("The hangover - Part II.svg", "PD textlogo|SVG text logos|SVG logos of films|The Hangover Part II",
         "Logo original du film Very Bad Trip 2", .logo),
        ("Prometheus.svg", "Prometheus (film)|PD textlogo|SVG text logos|SVG logos of films|Alien and Predator logos",
         "Logo du film Prometheus réalisé par Ridley Scott", .logo),
    ]

    @Test func regelAnDenBildernDesPi() {
        for b in Self.vomPi {
            #expect(Abgleich.bildUrteil(kategorien: b.kategorien, beschreibung: b.beschreibung, datei: b.datei) == b.urteil, "\(b.datei)")
        }
        // Commons hat nicht geantwortet: nicht bewertet, also kein Poster
        #expect(Abgleich.bildUrteil(kategorien: nil, beschreibung: nil, datei: "Film%20poster.jpg") == .unpassend("ungeprueft"))
        // Ein fotografiertes Plakat bleibt ein Foto, auch wenn Name und Kategorie "Poster" sagen
        #expect(Abgleich.bildUrteil(kategorien: "Film posters|Taken with Canon EOS 5D", beschreibung: nil, datei: "Poster.jpg") == .unpassend("foto"))
        // Ohne Kategorien genuegt der Dateiname oder die Beschreibung
        #expect(Abgleich.bildUrteil(kategorien: "", beschreibung: nil, datei: "Metropolis_Plakat_1927.jpg") == .plakat)
        #expect(Abgleich.bildUrteil(kategorien: "", beschreibung: "Title card of the film", datei: "X.png") == .logo)
        #expect(Abgleich.bildUrteil(kategorien: "", beschreibung: nil, datei: "X.png") == .unpassend("ohne_bezug"))
    }

    /// P18 traegt das Merkmal `bild`, P3383 nicht; Kategorien und Beschreibung kommen aus derselben Antwort wie die Lizenz.
    @Test func herkunftUndAngaben() throws {
        let k = try Abgleich.kandidaten(sparql: KandidatenBildTests.sparql([
            KandidatenBildTests.zeile("Q1", "Foto", extra: #","bild":{"value":"http://commons.wikimedia.org/wiki/Special:FilePath/Foto.jpg"}"#),
            KandidatenBildTests.zeile("Q2", "Plakat", extra: #","plakat":{"value":"http://commons.wikimedia.org/wiki/Special:FilePath/Plakat.jpg"},"bild":{"value":"http://commons.wikimedia.org/wiki/Special:FilePath/Foto.jpg"}"#),
        ]))
        #expect(k.map(\.posterArt) == ["bild", nil])
        #expect(k[1].poster?.contains("Plakat.jpg") == true)
        let m = try #require(Abgleich.commonsMetadaten(Self.angaben("Cosplay at WonderCon 2012|Taken with Sony", "<p>Zwei <b>Besucher</b></p>")))
        #expect(m["Categories"] == "Cosplay at WonderCon 2012|Taken with Sony" && Abgleich.klartext(m["ImageDescription"] ?? "") == "Zwei Besucher")
    }

    static func angaben(_ kategorien: String, _ beschreibung: String) -> String {
        #"""
        {"query":{"pages":{"-1":{"title":"File:X.jpg","imageinfo":[{"extmetadata":{
        "Categories":{"value":"\#(kategorien)","source":"commons-categories","hidden":""},
        "ImageDescription":{"value":"\#(beschreibung)","source":"commons-desc-page"},
        "Artist":{"value":"Beispiel","source":"commons-desc-page"},
        "LicenseShortName":{"value":"CC BY 2.0","source":"commons-desc-page","hidden":""}}}]}}}}
        """#
    }

    /// Ganzer Weg mit dem Fall der App: der Kandidat hat nur ein Messefoto (P18, hochkant). Vorher wurde es das Plakat
    /// (`abgleich`); jetzt hat der Titel kein Poster und nennt den Grund. Der Hintergrund ist nicht Teil der Regel.
    @Test func messefotoWirdKeinPoster() async throws {
        let hoch = HintergrundTests.png(1200, 1600)
        let antwort = KandidatenBildTests.sparql([
            KandidatenBildTests.zeile("Q501", "klein", extra: #","tmdb":{"value":"501"},"bild":{"value":"http://commons.wikimedia.org/wiki/Special:FilePath/WonderCon%202012%20-%20Klein.jpg"}"#),
        ])
        let netz = Netzersatz([("FilePath/WonderCon", .init(status: 200, typ: "image/png", koerper: hoch)),
                               ("w/api.php", .init(status: 200, typ: "application/json",
                                                   koerper: Array(Self.angaben("Cosplay at WonderCon 2012|Flickr images reviewed by FlickreviewR", "photo 2012").utf8))),
                               ("query.wikidata.org", .init(status: 200, typ: "application/sparql-results+json", koerper: Array(antwort.utf8)))])
        try await H.mitServer(anpassen: { d, v in
            let ablage = try Ablage(verzeichnis: v)
            ablage.abrufer = netz.abrufer()
            d.ablage = ablage
        }) { u in
            let k = u.dienste.katalog
            let t = try #require(try k.titelSuchen(suche: "klein", status: [], art: nil, serie: nil, limit: 1, ab: 0, erreichbar: [:]).eintraege.first)
            _ = await k.abgleichen(Abgleich(ablage: try #require(u.dienste.ablage), tmdbSchluessel: nil))
            let n = try #require(Zugang.nummer(t.id, praefix: "tit-"))
            #expect(try k.posterAdresse(n) == nil)
            #expect(netz.adressen.contains { $0.contains("iiextmetadatafilter=LicenseShortName%7CLicenseUrl%7CArtist%7CCategories%7CImageDescription") })
            let roh = try #require(try k.abgleichKandidaten(n)?.first { $0.wikidataId == "Q501" })
            #expect(roh.poster == nil && roh.bildGrund == "foto" && roh.bildNachweis == nil)

            let a = try await H.curl(u, "/api/v1/titel/\(t.id)")
            let titel = try Protokoll.decoder.decode(Titel.self, from: Data(a.koerper))
            #expect(titel.identitaet.status == .vorschlag && titel.identitaet.wikidataId == "Q501")
            #expect(titel.bilder?.poster == nil && titel.bilder?.posterHerkunft == nil && titel.bilder?.posterNachweis == nil)
            #expect(titel.bilder?.posterGrund == "bild_foto")
            #expect(String(decoding: a.koerper, as: UTF8.self).contains(#""poster_grund":"bild_foto""#))
            #expect(try await H.curl(u, "/api/v1/titel/\(t.id)/bilder/poster").status == 404)
            let l = try await H.curl(u, "/api/v1/titel?suche=klein")
            let e = try #require(try Protokoll.decoder.decode(Liste<TitelKurz>.self, from: Data(l.koerper)).eintraege.first { $0.id == t.id })
            #expect(e.poster == nil && e.posterHerkunft == nil)
            #expect(try await H.curl(u, "/api/v1/titel/\(t.id)/kandidaten/Q501/bild").status == 404)
        }
    }

    /// Reihenfolge Plakat, Logo, Bild: ein Foto in P18 neben einem Logo in P154 zeigt das Logo (`kandidat`), ohne Grund;
    /// ein Plakat in P18 (Kategorie "Film posters", hochkant) bleibt das Plakat aus dem Abgleich.
    @Test func logoVorFotoUndPlakatAusP18() async throws {
        let hoch = HintergrundTests.png(640, 949), quer = HintergrundTests.png(500, 194)
        func lauf(_ zeile: String, _ kategorien: String, _ pruefe: @Sendable @escaping (Titel.Bilder?, Abgleich.Kandidat) -> Void) async throws {
            let netz = Netzersatz([("FilePath/Klein%20Logo.png", .init(status: 200, typ: "image/png", koerper: quer)),
                                   ("FilePath/", .init(status: 200, typ: "image/png", koerper: hoch)),
                                   ("w/api.php", .init(status: 200, typ: "application/json", koerper: Array(Self.angaben(kategorien, "x").utf8))),
                                   ("query.wikidata.org", .init(status: 200, typ: "application/sparql-results+json",
                                                                koerper: Array(KandidatenBildTests.sparql([zeile]).utf8)))])
            try await H.mitServer(anpassen: { d, v in
                let ablage = try Ablage(verzeichnis: v)
                ablage.abrufer = netz.abrufer()
                d.ablage = ablage
            }) { u in
                let k = u.dienste.katalog
                let t = try #require(try k.titelSuchen(suche: "klein", status: [], art: nil, serie: nil, limit: 1, ab: 0, erreichbar: [:]).eintraege.first)
                _ = await k.abgleichen(Abgleich(ablage: try #require(u.dienste.ablage), tmdbSchluessel: nil))
                let n = try #require(Zugang.nummer(t.id, praefix: "tit-"))
                let a = try await H.curl(u, "/api/v1/titel/\(t.id)")
                pruefe(try Protokoll.decoder.decode(Titel.self, from: Data(a.koerper)).bilder, try #require(try k.abgleichKandidaten(n)?.first))
            }
        }
        try await lauf(KandidatenBildTests.zeile("Q501", "klein", extra: #","tmdb":{"value":"501"},"bild":{"value":"http://commons.wikimedia.org/wiki/Special:FilePath/Premiere.jpg"},"logo":{"value":"http://commons.wikimedia.org/wiki/Special:FilePath/Klein%20Logo.png"}"#),
                       "Film premieres|Flickr images") { b, k in
            #expect(b?.posterHerkunft == "kandidat" && b?.posterGrund == nil)
            #expect(b?.posterNachweis?.seite == "https://commons.wikimedia.org/wiki/File:Klein%20Logo.png")
            #expect(k.poster == nil && k.logo != nil && k.bildGrund == "foto")
        }
        try await lauf(KandidatenBildTests.zeile("Q501", "klein", extra: #","tmdb":{"value":"501"},"bild":{"value":"http://commons.wikimedia.org/wiki/Special:FilePath/Klein-Teaser.jpg"}"#),
                       "Klein (film)|Film posters") { b, k in
            #expect(b?.posterHerkunft == "abgleich" && b?.posterGrund == nil)
            #expect(b?.posterNachweis?.seite == "https://commons.wikimedia.org/wiki/File:Klein-Teaser.jpg")
            #expect(k.poster != nil && k.bildGrund == nil)
        }
    }
}
