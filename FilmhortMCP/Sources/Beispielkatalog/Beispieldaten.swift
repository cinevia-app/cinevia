import FilmhortProtokoll

/// Sechs Titel nach docs/analyse.md und docs/plattformen-analyse.md:
///
/// - The Divide (2011), TMDB 38541: der Pilot aus Abschnitt 11, bestaetigt, MKV zuhause und Abbild in Ferienhaus.
/// - Game of Thrones S01E01 und S01E02: Serienfolgen aus einem Blu-ray-Abbild mit Playlists je Folge
///   (Abschnitt 11), als Vorschlag ueber Disc-Reihenfolge und Laufzeit.
/// - DVD_0173: DVD-Abbild aus dem DVD-Umzug, nur Dateiname bekannt (Status offen), MPEG-2 (Abschnitt 6.1).
/// - UHD_0007: UHD-Abbild mit mehreren langen Playlists und DV Profil 7 in Ferienhaus (Spike 2, Abschnitt 5:
///   UHD ueber die Ferienhaus- Leitung nur als Umwandlung). Platzhaltername, kein Bestandseintrag.
/// - UHD_0012: UHD-MKV zuhause mit HDR10 und DV Profil 8, DTS-HD MA und E-AC-3: zeigt die Regeln in
///   `Faehigkeiten` (webOS: UHD nur mit DD/DD+/AAC, Dolby Vision nicht aus MKV).
///
/// Dazu zwei Ergebnisse des Umwandlers (docs/umwandler.md auf Zweig `umwandler`) fuer The Divide: eine
/// auf 59,94 Bilder/s geglaettete MP4 (nur der AC-3-Ton liess sich kopieren) und eine E-AC-3-Tondatei
/// aus der englischen DTS-HD-Spur, mit den beiden fertigen Auftraegen.
///
/// Die Platzhalter stehen fuer Faelle aus den Dokumenten, nicht fuer echte Discs.
enum Beispieldaten {
    static let stand = "2026-11-08T03:00:00Z"

    static let quellen: [Quelle] = [
        Quelle(id: "qu-raid-zuhause", name: "RAID zuhause", art: .lokal, wurzel: "/srv/raid", erreichbar: true,
               zuletztGescannt: stand, dateien: 7,
               bandbreite: [.init(standort: "zuhause", bitProS: 94_000_000, gemessenAm: stand)]),
        Quelle(id: "qu-ferienhaus", name: "RAID Ferienhaus", art: .serverFoederation, wurzel: "https://ferien.example:8443",
               erreichbar: true, zuletztGescannt: stand, dateien: 2,
               bandbreite: [.init(standort: "zuhause", bitProS: 40_000_000, gemessenAm: stand)]),
    ]

    static let uhd = Aufloesung(breite: 3840, hoehe: 2160)
    static let bildraten: [Double] = [23.976, 24, 25, 29.97, 50, 59.94]

    // Profile wie die Beispiele AushandelnAppleTV, -WebOS, -Tizen, -AndroidTV in openapi.yaml.
    // Apple TV: Bildratenwandlung gibt es auf tvOS nicht (docs/umwandler.md 6.7), also vorab.
    static let appleTV = Faehigkeiten(
        container: ["mkv", "m2ts", "iso", "img", "mp4", "hls"], video: ["hevc", "h264"],
        hdr: ["sdr", "hdr10", "hlg", "dv5", "dv8"], audio: ["ac3", "eac3", "pcm", "aac", "alac", "flac"], audioDurchreichen: [],
        untertitel: ["pgs", "vobsub", "webvtt", "tx3g"], maxBitrate: 90_000_000, maxAufloesung: uhd, bildraten: bildraten,
        bildrateMax: 60, bildrateGlaettung: .vorab,
        regeln: [Faehigkeitsregel(wenn: .init(container: ["hls", "mp4"]), nur: .init(untertitel: ["webvtt", "tx3g"]),
                                  hinweis: "AVPlayer zeigt in HLS und MP4 nur WebVTT und tx3g")])

    static let webos = Faehigkeiten(
        container: ["mkv", "m2ts", "mpeg_ps", "mp4", "hls"], video: ["hevc", "h264", "mpeg2", "av1"],
        hdr: ["sdr", "hdr10", "hlg", "dv5", "dv8"], audio: ["ac3", "eac3", "aac", "pcm", "opus", "mp2", "dts", "dtshd"],
        untertitel: ["webvtt"], maxBitrate: 60_000_000, maxAufloesung: uhd, bildraten: bildraten,
        regeln: [Faehigkeitsregel(wenn: .init(container: ["mkv", "m2ts", "mp4"], abAufloesung: uhd),
                                  nur: .init(video: ["hevc", "h264"], audio: ["ac3", "eac3", "aac"]),
                                  hinweis: "webOS - bei UHD in MKV, MP4 und TS nur H.264/HEVC mit DD, DD+ oder AAC"),
                 Faehigkeitsregel(wenn: .init(container: ["mkv", "m2ts", "mpeg_ps"]), nur: .init(hdr: ["sdr", "hdr10", "hlg"]),
                                  hinweis: "webOS - Dolby Vision nur aus MP4 und HLS")])

    static let tizen = Faehigkeiten(
        container: ["mkv", "m2ts", "mpeg_ps", "mp4", "hls"], video: ["hevc", "h264", "mpeg2", "av1"],
        hdr: ["sdr", "hdr10", "hdr10plus", "hlg"], audio: ["ac3", "eac3", "aac", "pcm", "opus"],
        untertitel: ["webvtt"], maxBitrate: 80_000_000, maxAufloesung: uhd, bildraten: bildraten,
        regeln: [Faehigkeitsregel(wenn: .init(container: ["mkv", "m2ts", "mpeg_ps", "mp4"]), nur: .init(untertitel: []),
                                  hinweis: "AVPlay zeigt eingebettete Untertitel nicht, nur externe")])

    static let mac = Faehigkeiten(
        container: ["mkv", "m2ts", "iso", "img", "mp4", "hls"], video: ["hevc", "h264", "mpeg2"],
        hdr: ["sdr", "hdr10", "hlg", "dv5", "dv8"], audio: ["ac3", "eac3", "pcm", "aac"], audioDurchreichen: [],
        untertitel: ["pgs", "vobsub", "webvtt"], maxBitrate: 400_000_000)

    static let shield = Faehigkeiten(
        container: ["mkv", "m2ts", "mpeg_ps", "mp4", "hls"], video: ["hevc", "h264", "mpeg2", "vc1"],
        hdr: ["sdr", "hdr10", "hlg", "dv5", "dv8"], audio: ["ac3", "eac3", "pcm", "aac", "flac", "opus"],
        audioDurchreichen: ["dts", "dtshd", "truehd"], untertitel: ["pgs", "vobsub", "srt", "ass", "webvtt"],
        maxBitrate: 90_000_000, maxAufloesung: uhd, bildraten: bildraten,
        regeln: [Faehigkeitsregel(wenn: .init(container: ["mkv"]), nur: .init(hdr: ["sdr", "hdr10", "hlg"]),
                                  hinweis: "Media3 - Dolby Vision aus MKV nicht verlaesslich")])

    static let geraete: [Geraet] = [
        Geraet(id: "ger-wohnzimmer", name: "Wohnzimmer", art: .tv, plattform: "tvos", status: .gekoppelt, verbunden: true,
               zuletztVerbunden: stand, steuerbar: true, faehigkeiten: appleTV,
               zustand: Wiedergabezustand(status: "leer", zeit: stand)),
        Geraet(id: "ger-arbeitszimmer", name: "Arbeitszimmer", art: .rechner, plattform: "macos", status: .gekoppelt, verbunden: false,
               zuletztVerbunden: "2026-11-07T22:40:00Z", steuerbar: true, faehigkeiten: mac, zustand: nil),
        Geraet(id: "ger-shield", name: "Shield", art: .tv, plattform: "androidtv", status: .gekoppelt, verbunden: true,
               zuletztVerbunden: stand, steuerbar: true, faehigkeiten: shield,
               zustand: Wiedergabezustand(status: "leer", zeit: stand)),
        Geraet(id: "ger-schlafzimmer", name: "Schlafzimmer", art: .tv, plattform: "webos", status: .gekoppelt, verbunden: true,
               zuletztVerbunden: stand, steuerbar: true, faehigkeiten: webos,
               zustand: Wiedergabezustand(status: "leer", zeit: stand)),
        Geraet(id: "ger-kueche", name: "Kueche", art: .tv, plattform: "tizen", status: .gekoppelt, verbunden: true,
               zuletztVerbunden: stand, steuerbar: true, faehigkeiten: tizen,
               zustand: Wiedergabezustand(status: "leer", zeit: stand)),
    ]

    static func ort(_ id: String, _ quelle: String, _ pfad: String, _ groesse: Int64) -> Speicherort {
        Speicherort(id: id, quelleId: quelle, pfad: pfad, groesse: groesse, zuletztGesehen: stand, erreichbar: true)
    }

    static let dateien: [Datei] = [
        // The Divide: MKV zuhause
        Datei(id: "dat-0001", titelId: "tit-0001", art: "mkv", bezeichnung: "Blu-ray MKV",
              groesse: 24_614_813_696, speicherorte: [ort("so-0001", "qu-raid-zuhause", "Filme/The Divide (2011)/The Divide (2011).mkv", 24_614_813_696)],
              technik: Technik(dauer: 6721, bitrate: 29_300_000, container: "mkv", playlist: nil,
                               video: Technik.Video(codec: "h264", profil: "high", breite: 1920, hoehe: 1080, bildrate: 23.976, zeilensprung: false, hdr: ["sdr"]),
                               audio: [AudioSpur(spur: 1, codec: "dtshd", kern: "dts", kanaele: 6, sprache: "eng", standard: true),
                                       AudioSpur(spur: 2, codec: "ac3", kanaele: 6, sprache: "ger", standard: false)],
                               untertitel: [UntertitelSpur(spur: 3, format: "pgs", sprache: "ger", erzwungen: false, angeboten: ["bilder", "roh"])],
                               kapitelAnzahl: 16)),
        // The Divide: Blu-ray-Abbild in Ferienhaus
        Datei(id: "dat-0002", titelId: "tit-0001", art: "img", bezeichnung: "Blu-ray-Abbild",
              groesse: 41_203_449_856, speicherorte: [ort("so-0002", "qu-ferienhaus", "Sicherung/BD_0031.img", 41_203_449_856)],
              technik: Technik(dauer: 6721, bitrate: 34_800_000, container: "img",
                               playlist: Technik.Playlist(nummer: 800, name: "00800.mpls", weitere: 0),
                               video: Technik.Video(codec: "h264", profil: "high", breite: 1920, hoehe: 1080, bildrate: 23.976, zeilensprung: false, hdr: ["sdr"]),
                               audio: [AudioSpur(spur: 1, codec: "dtshd", kern: "dts", kanaele: 6, sprache: "eng", standard: true),
                                       AudioSpur(spur: 2, codec: "ac3", kanaele: 6, sprache: "ger", standard: false)],
                               untertitel: [UntertitelSpur(spur: 3, format: "pgs", sprache: "ger", erzwungen: false, angeboten: ["bilder", "roh"])],
                               kapitelAnzahl: 16)),
        // Game of Thrones S01, Disc 1: ein Abbild, eine Playlist je Folge
        Datei(id: "dat-0003", titelId: "tit-0002", art: "img", bezeichnung: "Blu-ray-Abbild, Folge 1",
              groesse: 46_871_150_592, speicherorte: [ort("so-0003", "qu-raid-zuhause", "Serien/Game of Thrones/S01_D1.img", 46_871_150_592)],
              technik: Technik(dauer: 3711, bitrate: 31_000_000, container: "img",
                               playlist: Technik.Playlist(nummer: 1, name: "00001.mpls", weitere: 1),
                               video: Technik.Video(codec: "h264", profil: "high", breite: 1920, hoehe: 1080, bildrate: 23.976, zeilensprung: false, hdr: ["sdr"]),
                               audio: [AudioSpur(spur: 1, codec: "dtshd", kern: "dts", kanaele: 6, sprache: "eng", standard: true),
                                       AudioSpur(spur: 2, codec: "dts", kanaele: 6, sprache: "ger", standard: false)],
                               untertitel: [UntertitelSpur(spur: 3, format: "pgs", sprache: "ger", erzwungen: false, angeboten: ["bilder", "roh"])],
                               kapitelAnzahl: 9)),
        Datei(id: "dat-0004", titelId: "tit-0003", art: "img", bezeichnung: "Blu-ray-Abbild, Folge 2",
              groesse: 46_871_150_592, speicherorte: [ort("so-0004", "qu-raid-zuhause", "Serien/Game of Thrones/S01_D1.img", 46_871_150_592)],
              technik: Technik(dauer: 3358, bitrate: 30_500_000, container: "img",
                               playlist: Technik.Playlist(nummer: 2, name: "00002.mpls", weitere: 1),
                               video: Technik.Video(codec: "h264", profil: "high", breite: 1920, hoehe: 1080, bildrate: 23.976, zeilensprung: false, hdr: ["sdr"]),
                               audio: [AudioSpur(spur: 1, codec: "dtshd", kern: "dts", kanaele: 6, sprache: "eng", standard: true),
                                       AudioSpur(spur: 2, codec: "dts", kanaele: 6, sprache: "ger", standard: false)],
                               untertitel: [UntertitelSpur(spur: 3, format: "pgs", sprache: "ger", erzwungen: false, angeboten: ["bilder", "roh"])],
                               kapitelAnzahl: 8)),
        // DVD aus dem DVD-Umzug
        Datei(id: "dat-0005", titelId: "tit-0004", art: "iso", bezeichnung: "DVD-Abbild",
              groesse: 7_412_350_976, speicherorte: [ort("so-0005", "qu-raid-zuhause", "DVD/DVD_0173.iso", 7_412_350_976)],
              technik: Technik(dauer: 5932, bitrate: 7_800_000, container: "iso",
                               playlist: Technik.Playlist(nummer: 1, name: "PGC 1 (VTS_01)", weitere: 0),
                               video: Technik.Video(codec: "mpeg2", profil: "main", breite: 720, hoehe: 576, bildrate: 25, zeilensprung: true, hdr: ["sdr"]),
                               audio: [AudioSpur(spur: 1, codec: "ac3", kanaele: 2, sprache: "ger", standard: true)],
                               untertitel: [UntertitelSpur(spur: 2, format: "vobsub", sprache: "ger", erzwungen: false, angeboten: ["bilder", "roh"])],
                               kapitelAnzahl: 12)),
        // UHD-Abbild in Ferienhaus
        Datei(id: "dat-0006", titelId: "tit-0005", art: "img", bezeichnung: "UHD-Abbild",
              groesse: 88_046_829_568, speicherorte: [ort("so-0006", "qu-ferienhaus", "Sicherung/UHD_0007.img", 88_046_829_568)],
              technik: Technik(dauer: 7845, bitrate: 68_000_000, container: "img",
                               playlist: Technik.Playlist(nummer: 800, name: "00800.mpls", weitere: 3),
                               video: Technik.Video(codec: "hevc", profil: "main10", breite: 3840, hoehe: 2160, bildrate: 23.976, zeilensprung: false, hdr: ["hdr10", "dv7"]),
                               audio: [AudioSpur(spur: 1, codec: "truehd", kern: "ac3", kanaele: 8, atmos: true, sprache: "eng", standard: true),
                                       AudioSpur(spur: 2, codec: "eac3", kanaele: 6, sprache: "ger", standard: false)],
                               untertitel: [UntertitelSpur(spur: 3, format: "pgs", sprache: "ger", erzwungen: false, angeboten: ["bilder", "roh"]),
                                            UntertitelSpur(spur: 4, format: "pgs", sprache: "ger", erzwungen: true, angeboten: ["bilder", "roh"])],
                               kapitelAnzahl: 24)),
        // UHD-MKV zuhause
        Datei(id: "dat-0007", titelId: "tit-0006", art: "mkv", bezeichnung: "UHD MKV",
              groesse: 58_211_467_264, speicherorte: [ort("so-0007", "qu-raid-zuhause", "Filme/UHD_0012/UHD_0012.mkv", 58_211_467_264)],
              technik: Technik(dauer: 7020, bitrate: 52_000_000, container: "mkv", playlist: nil,
                               video: Technik.Video(codec: "hevc", profil: "main10", breite: 3840, hoehe: 2160, bildrate: 23.976, zeilensprung: false, hdr: ["hdr10", "dv8"]),
                               audio: [AudioSpur(spur: 1, codec: "dtshd", kern: "dts", kanaele: 8, sprache: "eng", standard: true),
                                       AudioSpur(spur: 2, codec: "eac3", kanaele: 6, sprache: "ger", standard: false)],
                               untertitel: [UntertitelSpur(spur: 3, format: "pgs", sprache: "ger", erzwungen: false, angeboten: ["bilder", "roh"])],
                               kapitelAnzahl: 20)),
        // The Divide: vom Umwandler auf 59,94 Bilder/s geglaettet (Auftrag auf-0001). HEVC Main (8-Bit-Quelle),
        // nur AC-3 kopiert; DTS-HD kann MP4 nicht tragen.
        Datei(id: "dat-0008", titelId: "tit-0001", art: "mp4", rolle: .umwandlung, abgeleitetVon: "dat-0001", herkunft: .umwandler,
              bezeichnung: "60p geglaettet", groesse: 13_946_075_328,
              speicherorte: [ort("so-0008", "qu-raid-zuhause", "Filme/The Divide (2011)/The Divide (2011).60p.mp4", 13_946_075_328)],
              technik: Technik(dauer: 6721, bitrate: 16_600_000, container: "mp4", playlist: nil,
                               video: Technik.Video(codec: "hevc", profil: "main", breite: 1920, hoehe: 1080, bildrate: 59.94, zeilensprung: false, hdr: ["sdr"]),
                               audio: [AudioSpur(spur: 1, codec: "ac3", kanaele: 6, sprache: "ger", standard: true)],
                               untertitel: [], kapitelAnzahl: 0)),
        // The Divide: E-AC-3 aus der englischen DTS-HD-Spur (Auftrag auf-0002), reine Tondatei.
        Datei(id: "dat-0009", titelId: "tit-0001", art: "mka", rolle: .umwandlung, abgeleitetVon: "dat-0001", herkunft: .umwandler,
              bezeichnung: "Ton en E-AC-3", groesse: 645_216_000,
              speicherorte: [ort("so-0009", "qu-raid-zuhause", "Filme/The Divide (2011)/The Divide (2011).en.eac3.mka", 645_216_000)],
              technik: Technik(dauer: 6721, bitrate: 768_000, container: "mka", playlist: nil, video: nil,
                               audio: [AudioSpur(spur: 1, codec: "eac3", kanaele: 6, sprache: "eng", standard: true)],
                               untertitel: [], kapitelAnzahl: 0)),
    ]

    static let auftraege: [Auftrag] = [
        Auftrag(id: "auf-0002", art: .tonUmwandeln, status: .fertig, titelId: "tit-0001", dateiId: "dat-0001",
                ziel: Umwandlungsziel(audio: .eac3, spuren: [1]), fortschritt: 1, meldung: "E-AC-3 5.1, 768 kBit/s",
                angelegtAm: "2026-11-07T22:10:00Z", begonnenAm: "2026-11-07T22:10:04Z", beendetAm: "2026-11-07T22:16:51Z",
                bearbeiter: "pi-umwandler (ffmpeg 7.1)", ergebnisDateiId: "dat-0009"),
        Auftrag(id: "auf-0001", art: .glaetten, status: .fertig, titelId: "tit-0001", dateiId: "dat-0001",
                ziel: Umwandlungsziel(container: .mp4, video: .hevc, bildrate: 59.94), parameter: ["modus": "hoheQualitaet"],
                fortschritt: 1, meldung: "Ton dtshd nicht kopiert (ton_umwandeln)",
                angelegtAm: "2026-11-07T20:00:00Z", begonnenAm: "2026-11-07T20:00:12Z", beendetAm: "2026-11-07T21:01:40Z",
                bearbeiter: "filmhort-umwandler 0.1.0", ergebnisDateiId: "dat-0008"),
    ]

    static let titel: [Katalog.Eintrag] = [
        Katalog.Eintrag(id: "tit-0001", art: .film, identitaet: Identitaet(
            tmdbId: 38541, titel: "The Divide", originaltitel: "The Divide", jahr: 2011, laufzeitSoll: 6720, serie: nil,
            status: .bestaetigt,
            belege: [
                Beleg(feld: "titel", quelle: "bestand", wert: "The Divide", vergleichQuelle: "tmdb", vergleichWert: "The Divide", passt: true),
                Beleg(feld: "jahr", quelle: "bestand", wert: 2011, vergleichQuelle: "tmdb", vergleichWert: 2011, passt: true),
                Beleg(feld: "laufzeit", quelle: "disc", wert: 6721, vergleichQuelle: "tmdb", vergleichWert: 6720, toleranz: 180, passt: true),
            ],
            gesperrt: true, gesperrtAm: "2026-11-08T14:12:00Z", gesperrtVon: "Web-Oberflaeche", herkunft: .bestand),
              fassungen: ["dat-0001", "dat-0002", "dat-0008", "dat-0009"], metadaten: DemoMetadaten.divide.0, metadatenEn: DemoMetadaten.divide.1),
        Katalog.Eintrag(id: "tit-0002", art: .folge, identitaet: Identitaet(
            titel: "Winter Is Coming", originaltitel: "Winter Is Coming", jahr: 2011, laufzeitSoll: 3720,
            serie: SerienBezug(tmdbId: 1399, titel: "Game of Thrones", staffel: 1, folge: 1, folgentitel: "Winter Is Coming"),
            status: .vorschlag,
            belege: [
                Beleg(feld: "titel", quelle: "bestand", wert: "Game of Thrones Staffel 1", vergleichQuelle: "tmdb", vergleichWert: "Game of Thrones", passt: true),
                Beleg(feld: "folge", quelle: "disc", wert: "Disc 1, Playlist 00001.mpls (1. lange Playlist)", vergleichQuelle: "tmdb", vergleichWert: "S01E01", passt: true),
                Beleg(feld: "laufzeit", quelle: "disc", wert: 3711, vergleichQuelle: "tmdb", vergleichWert: 3720, toleranz: 180, passt: true),
            ],
            gesperrt: false, herkunft: .disc),
              fassungen: ["dat-0003"], metadaten: DemoMetadaten.gotEins.0, metadatenEn: DemoMetadaten.gotEins.1),
        Katalog.Eintrag(id: "tit-0003", art: .folge, identitaet: Identitaet(
            titel: "The Kingsroad", originaltitel: "The Kingsroad", jahr: 2011, laufzeitSoll: 3360,
            serie: SerienBezug(tmdbId: 1399, titel: "Game of Thrones", staffel: 1, folge: 2, folgentitel: "The Kingsroad"),
            status: .vorschlag,
            belege: [
                Beleg(feld: "titel", quelle: "bestand", wert: "Game of Thrones Staffel 1", vergleichQuelle: "tmdb", vergleichWert: "Game of Thrones", passt: true),
                Beleg(feld: "folge", quelle: "disc", wert: "Disc 1, Playlist 00002.mpls (2. lange Playlist)", vergleichQuelle: "tmdb", vergleichWert: "S01E02", passt: true),
                Beleg(feld: "laufzeit", quelle: "disc", wert: 3358, vergleichQuelle: "tmdb", vergleichWert: 3360, toleranz: 180, passt: true),
            ],
            gesperrt: false, herkunft: .disc),
              fassungen: ["dat-0004"], metadaten: DemoMetadaten.gotZwei.0, metadatenEn: DemoMetadaten.gotZwei.1),
        Katalog.Eintrag(id: "tit-0004", art: .film, identitaet: Identitaet(
            titel: "DVD_0173", status: .offen,
            belege: [
                Beleg(feld: "titel", quelle: "dateiname", wert: "DVD_0173", passt: nil),
                Beleg(feld: "disc_titel", quelle: "disc", wert: "DVD_0173 (Volume-Label)", passt: nil),
            ],
            gesperrt: false, herkunft: .dateiname),
              fassungen: ["dat-0005"]),
        Katalog.Eintrag(id: "tit-0005", art: .film, identitaet: Identitaet(
            titel: "UHD_0007", status: .offen,
            belege: [
                Beleg(feld: "titel", quelle: "dateiname", wert: "UHD_0007", passt: nil),
                Beleg(feld: "disc_titel", quelle: "disc", wert: "kein bdmt_ger.xml", passt: nil),
                Beleg(feld: "laufzeit", quelle: "disc", wert: 7845, passt: nil),
            ],
            gesperrt: false, herkunft: .dateiname),
              fassungen: ["dat-0006"]),
        Katalog.Eintrag(id: "tit-0006", art: .film, identitaet: Identitaet(
            titel: "UHD_0012", status: .offen,
            belege: [
                Beleg(feld: "titel", quelle: "dateiname", wert: "UHD_0012", passt: nil),
                Beleg(feld: "laufzeit", quelle: "disc", wert: 7020, passt: nil),
            ],
            gesperrt: false, herkunft: .dateiname),
              fassungen: ["dat-0007"]),
    ]

    static let fortschritte: [Fortschritt] = [
        Fortschritt(titelId: "tit-0001", dateiId: "dat-0001", position: 2712.4, dauer: 6721, gesehen: false,
                    geaendertAm: "2026-11-07T21:02:11Z", geraetId: "ger-wohnzimmer"),
    ]

    /// Kleiner Ersatz fuer TMDB: was der Beispielserver zu einer ID "nachschlagen" kann.
    struct TMDBEintrag {
        var titel: String
        var originaltitel: String
        var jahr: Int
        var laufzeit: Double?
        var istSerie: Bool
    }

    static let tmdb: [Int: TMDBEintrag] = [
        38541: TMDBEintrag(titel: "The Divide", originaltitel: "The Divide", jahr: 2011, laufzeit: 6720, istSerie: false),
        1399: TMDBEintrag(titel: "Game of Thrones", originaltitel: "Game of Thrones", jahr: 2011, laufzeit: nil, istSerie: true),
    ]
}
