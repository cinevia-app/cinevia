import FilmhortProtokoll

/// Synthetischer Katalog fuer den Lasttest (offen.md 56): zu den Beispieldaten `filme` Filme und
/// `serien` Serien mit je `folgen` Folgen, mit Metadaten (zwei Genres, FSK, Laufzeit, Besetzung).
/// Die Titel zeigen auf die erste Beispieldatei; fuer Listen, Suche und Filter reicht das.
/// `mcp-beispielserver --synthetisch 10000` (9.000 Filme, 50 Serien zu 20 Folgen).
public enum Synthetisch {
    static let genres = [("Q130232", "Filmdrama", "drama film"), ("Q471839", "Science-Fiction-Film", "science fiction film"),
                         ("Q157443", "Filmkomoedie", "comedy film"), ("Q2484376", "Thriller", "thriller film"),
                         ("Q200092", "Horrorfilm", "horror film"), ("Q188473", "Actionfilm", "action film"),
                         ("Q959790", "Kriminalfilm", "crime film"), ("Q93204", "Dokumentarfilm", "documentary film")]
    static let woerter = ["Schatten", "Nacht", "Stadt", "Reise", "Meer", "Licht", "Winter", "Feuer", "Spiegel", "Garten",
                          "Zeit", "Traum", "Wolf", "Stern", "Brücke", "Insel"]

    static func metadaten(_ n: Int, en: Bool) -> Titel.Metadaten {
        let g = [genres[n % genres.count], genres[(n / 3) % genres.count]]
        var ids: [String] = [], namen: [String] = []
        for x in g where !ids.contains(x.0) { ids.append(x.0); namen.append(en ? x.2 : x.1) }
        return Titel.Metadaten(regie: ["Regie \(n % 120)"], genres: namen, textsprache: en ? "eng" : "ger",
                               beschreibung: en ? "A film about things." : "Ein Film ueber \(woerter[n % woerter.count]) und \(woerter[(n + 3) % woerter.count]).",
                               genreIds: ids, laufzeit: Double(4800 + (n * 37) % 4000), besetzung: ["Darsteller \(n % 300)", "Darstellerin \((n * 7) % 300)"],
                               fsk: [0, 6, 12, 16, 18][n % 5], quellen: ["synthetisch"])
    }

    /// `gesamt` Titel, davon `serien * folgen` Folgen.
    public static func eintraege(gesamt: Int, serien: Int = 50, folgen: Int = 20, datei: String) -> [Katalog.Eintrag] {
        let filme = max(gesamt - serien * folgen, 0)
        var r: [Katalog.Eintrag] = []
        r.reserveCapacity(gesamt)
        let status: [Zuordnungsstatus] = [.bestaetigt, .bestaetigt, .vorschlag, .offen]
        for i in 0..<filme {
            let titel = "\(woerter[i % woerter.count]) \(woerter[(i / 7) % woerter.count]) \(i)"
            r.append(Katalog.Eintrag(id: "tit-s\(i)", art: .film,
                                     identitaet: Identitaet(titel: titel, jahr: 1950 + i % 75, status: status[i % status.count], herkunft: .dateiname),
                                     fassungen: [datei], metadaten: metadaten(i, en: false), metadatenEn: metadaten(i, en: true)))
        }
        for s in 0..<serien {
            for f in 0..<folgen {
                let n = filme + s * folgen + f
                let bezug = SerienBezug(tmdbId: 900_000 + s, titel: "Serie \(s)", staffel: f / 10 + 1, folge: f % 10 + 1, folgentitel: "Folge \(f + 1)")
                r.append(Katalog.Eintrag(id: "tit-s\(n)", art: .folge,
                                         identitaet: Identitaet(titel: "Folge \(f + 1)", jahr: 2000 + s % 25, serie: bezug, status: .vorschlag, herkunft: .dateiname),
                                         fassungen: [datei], metadaten: metadaten(n, en: false), metadatenEn: metadaten(n, en: true)))
            }
        }
        return r
    }
}

extension Katalog {
    /// Beispieldaten plus synthetische Titel (Synthetisch.eintraege).
    public static func synthetisch(_ gesamt: Int, serien: Int = 50, folgen: Int = 20) -> Katalog {
        let datei = Beispieldaten.dateien.first?.id ?? "dat-0001"
        return Katalog(scanSchritt: .zero, zusaetzlich: Synthetisch.eintraege(gesamt: gesamt, serien: serien, folgen: folgen, datei: datei))
    }
}
