import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_server

/// Hintergrundbilder (Server-Sitzung 12): TMDB-Backdrop und Wikidata P18, wenn querformatig.
@Suite("Hintergrundbilder", .timeLimit(.minutes(3)))
struct HintergrundTests {
    static func png(_ breite: Int, _ hoehe: Int) -> [UInt8] {
        func be32(_ x: Int) -> [UInt8] { [UInt8(x >> 24 & 0xFF), UInt8(x >> 16 & 0xFF), UInt8(x >> 8 & 0xFF), UInt8(x & 0xFF)] }
        return [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13] + Array("IHDR".utf8) + be32(breite) + be32(hoehe) + [8, 2, 0, 0, 0]
    }

    /// SOI, APP0 (JFIF, 16 Bytes), SOF2 (progressiv) mit Hoehe vor Breite.
    static func jpeg(_ breite: Int, _ hoehe: Int) -> [UInt8] {
        [0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10] + Array("JFIF".utf8) + [0, 1, 1, 0, 0, 1, 0, 1, 0, 0]
            + [0xFF, 0xC2, 0x00, 0x11, 0x08, UInt8(hoehe >> 8), UInt8(hoehe & 0xFF), UInt8(breite >> 8), UInt8(breite & 0xFF), 3]
            + [UInt8](repeating: 0, count: 9) + [0xFF, 0xD9]
    }

    @Test func masse() {
        #expect(Bildmasse.masse(Self.png(1920, 1080))! == (1920, 1080))
        #expect(Bildmasse.masse(Self.jpeg(1280, 853))! == (1280, 853))
        // VP8X: Breite-1 und Hoehe-1 als 24 Bit
        let webp: [UInt8] = Array("RIFF".utf8) + [30, 0, 0, 0] + Array("WEBPVP8X".utf8) + [10, 0, 0, 0, 0, 0, 0, 0]
            + [0x7F, 0x07, 0x00, 0x37, 0x04, 0x00] + [0, 0]
        #expect(Bildmasse.masse(webp)! == (1920, 1080))
        #expect(Bildmasse.querformat(Self.png(1600, 900)))
        #expect(Bildmasse.querformat(Self.jpeg(800, 600)))        // 4:3 gerade noch
        #expect(!Bildmasse.querformat(Self.png(1000, 800)))       // 5:4 nicht
        #expect(!Bildmasse.querformat(Self.jpeg(600, 900)))
        #expect(Bildmasse.hochformat(Self.jpeg(600, 900)) && !Bildmasse.hochformat(Self.png(500, 500)) && !Bildmasse.hochformat(Self.jpeg(500, 375)))
        #expect(Bildmasse.masse([0x89, 0x50, 0x4E, 0x47]) == nil)
        #expect(Bildmasse.masse(Array("<svg/>".utf8)) == nil)
    }

    @Test func kandidaten() throws {
        let json = #"{"results":{"bindings":[{"item":{"value":"http://www.wikidata.org/entity/Q1"},"itemLabel":{"value":"Eins"},"typ":{"value":"http://www.wikidata.org/entity/Q11424"},"plakat":{"value":"http://commons.wikimedia.org/wiki/Special:FilePath/Plakat.jpg"},"bild":{"value":"http://commons.wikimedia.org/wiki/Special:FilePath/Szene.jpg"}}]}}"#
        let k = try #require(try Abgleich.kandidaten(sparql: json).first)
        #expect(k.poster == "https://commons.wikimedia.org/wiki/Special:FilePath/Plakat.jpg?width=500")
        #expect(k.hintergrund == "https://commons.wikimedia.org/wiki/Special:FilePath/Szene.jpg?width=1280")
        let t = Abgleich.TMDBTreffer(id: 603, title: "Matrix", poster_path: "/p.jpg", backdrop_path: "/b.jpg")
        #expect(Abgleich.tmdbKandidat(t, serie: false).hintergrund == "https://image.tmdb.org/t/p/w1280/b.jpg")
    }

    /// Ganzer Lauf: Commons-Bild quer wird Hintergrund (nicht mehr Poster), hochkant Poster;
    /// Folgen erben den Hintergrund ihrer Serie, die Serienliste nennt ihn.
    @Test func imKatalog() async throws {
        try await mitTempVerzeichnis { v in
            let q = v + "/filme"
            try schreibe(q + "/Quer (2001).mkv", [1])
            try schreibe(q + "/Hoch (2002).mkv", [2])
            try schreibe(q + "/folge1.mkv", [3])
            let k = try Katalog(pfad: v + "/k.sqlite")
            k.sidecarsAn = false
            try await k.einlesen(Katalog.quellen(aus: [q]))
            func nummer(_ s: String) throws -> Int64 {
                let t = try #require(try k.titelSuchen(suche: s, status: [], art: nil, serie: nil, limit: 1, ab: 0, erreichbar: [:]).eintraege.first)
                return try #require(Zugang.nummer(t.id, praefix: "tit-"))
            }
            let quer = try nummer("quer"), hoch = try nummer("hoch"), folge = try nummer("folge1")
            _ = try k.identitaetAendern(quer, IdentitaetAenderung(wikidataId: .setzen("Q901")), wennGleich: nil, von: "test", jetzt: 1)
            _ = try k.identitaetAendern(hoch, IdentitaetAenderung(wikidataId: .setzen("Q902")), wennGleich: nil, von: "test", jetzt: 1)
            let b = SerienBezug(wikidataId: "Q903", titel: "Serie", staffel: 1, folge: 1)
            _ = try k.identitaetAendern(folge, IdentitaetAenderung(art: .folge, serie: .setzen(b)), wennGleich: nil, von: "test", jetzt: 1)
            func antwort(_ q: String, typ: String = "Q11424", bild: String) -> Abruf.Antwort {
                .init(status: 200, typ: "application/sparql-results+json", koerper: Array("""
                    {"results":{"bindings":[{"item":{"value":"http://www.wikidata.org/entity/\(q)"},"itemLabel":{"value":"\(q)"},
                     "typ":{"value":"http://www.wikidata.org/entity/\(typ)"},"bild":{"value":"http://commons.wikimedia.org/wiki/Special:FilePath/\(bild)"}}]}}
                    """.utf8))
            }
            let ablage = try Ablage(verzeichnis: v)
            let netz = Netzersatz([("FilePath/Quer.png", .init(status: 200, typ: "image/png", koerper: Self.png(1600, 900))),
                                   ("FilePath/Hoch.png", .init(status: 200, typ: "image/png", koerper: Self.png(600, 900))),
                                   ("FilePath/Serie.png", .init(status: 200, typ: "image/png", koerper: Self.png(1280, 720))),
                                   // seit Stand 13 wird ein Bild aus P18 bewertet: Commons nennt die drei ein Plakat
                                   ("w/api.php", .init(status: 200, typ: "application/json", koerper: Array(BildurteilTests.angaben("Film posters", "x").utf8))),
                                   ("wd%3AQ901", antwort("Q901", bild: "Quer.png")), ("wd%3AQ902", antwort("Q902", bild: "Hoch.png")),
                                   ("wd%3AQ903", antwort("Q903", typ: "Q5398426", bild: "Serie.png")),
                                   ("query.wikidata.org", .init(status: 200, koerper: Array(#"{"results":{"bindings":[]}}"#.utf8)))])
            ablage.abrufer = netz.abrufer()
            let erg = await k.abgleichen(Abgleich(ablage: ablage, tmdbSchluessel: nil))
            #expect(erg.fehler == nil)

            let url = "https://commons.wikimedia.org/wiki/Special:FilePath/Quer.png?width=1280"
            #expect(try k.hintergrundAdresse(quer) == url)
            // quer: nur Hintergrund, kein Poster (Liste 15 Punkt 5)
            let bq = try #require(try k.titel(quer, erreichbar: [:])?.0.bilder)
            #expect(bq.poster == nil && bq.hintergrund == "/api/v1/titel/\(Katalog.titelKennung(quer))/bilder/hintergrund")
            // Nachweis des Hintergrunds (Server-Sitzung 66): der des Kandidaten zu derselben Commons-Datei
            #expect(bq.hintergrundNachweis?.quelle == "commons" && bq.hintergrundNachweis?.seite == "https://commons.wikimedia.org/wiki/File:Quer.png")
            #expect(bq.hintergrundNachweis == (try k.abgleichKandidaten(quer)?.first?.bildNachweis))
            #expect(try k.posterAdresse(quer) == nil)
            // hochkant: Poster ja, Hintergrund nein
            #expect(try k.hintergrundAdresse(hoch) == nil)
            #expect(try k.titel(hoch, erreichbar: [:])?.0.bilder?.hintergrund == nil)
            #expect(try k.titel(hoch, erreichbar: [:])?.0.bilder?.poster != nil)
            // Serie und ihre Folge
            #expect(try k.serienHintergrundAdresse("ser-Q903") == "https://commons.wikimedia.org/wiki/Special:FilePath/Serie.png?width=1280")
            #expect(try k.hintergrundAdresse(folge) == k.serienHintergrundAdresse("ser-Q903"))
            // die Folge zeigt das Bild der Serie, mit dem Nachweis ihres Kandidaten (die Serie)
            let nf = try k.titel(folge, erreichbar: [:])?.0.bilder?.hintergrundNachweis
            #expect(nf?.quelle == "commons" && nf?.seite == "https://commons.wikimedia.org/wiki/File:Serie.png" && nf?.lizenz != nil)
            // ohne Kandidaten zur Datei: Quelle und Dateiseite
            #expect(try k.db.mitSperre { try k.hintergrundNachweis(hoch, "https://commons.wikimedia.org/wiki/Special:FilePath/Andere.jpg?width=1280") }
                    == BildNachweis(quelle: "commons", seite: "https://commons.wikimedia.org/wiki/File:Andere.jpg"))
            // TMDB-Backdrop: Quelle mit Nennung; ohne Hintergrund kein Nachweis
            #expect(try k.titel(hoch, erreichbar: [:])?.0.bilder?.hintergrundNachweis == nil)
            try k.db.ausfuehren("UPDATE abgleich SET hintergrund = 'https://image.tmdb.org/t/p/w1280/b.jpg' WHERE titel = \(hoch)")
            #expect(try k.titel(hoch, erreichbar: [:])?.0.bilder?.hintergrundNachweis == .tmdb)
            try k.db.ausfuehren("UPDATE abgleich SET hintergrund = NULL WHERE titel = \(hoch)")
            let s = try #require(try k.serien(limit: 5, ab: 0, erreichbar: [:]).eintraege.first)
            #expect(s.hintergrund == "/api/v1/serien/ser-Q903/bilder/hintergrund")
            #expect(try s.poster == nil && k.serienPosterAdresse("ser-Q903") == nil)   // P18 quer: kein Poster
            // Das Bild liegt schon in der Ablage: Ausliefern holt es nicht erneut
            let vorher = netz.adressen.filter { $0.contains("Quer.png") }.count
            #expect(try await ablage.bild(url)?.typ == "image/png")
            #expect(netz.adressen.filter { $0.contains("Quer.png") }.count == vorher)
        }
    }
}
