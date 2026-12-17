import FilmhortKern
import FilmhortProtokoll

/// HLS-Remux (`/dateien/{id}/hls/...`, Erweiterung `hls_remux`): MKV, TS und M2TS (HLS+TS.swift) nach fMP4-HLS umpacken, ohne
/// Umkodieren. Video unveraendert (H.264, HEVC), Ton nur AAC, AC-3 und E-AC-3, jede Spur als eigene
/// Wiedergabe (demuxed). Textuntertitel (SRT, ASS, WebVTT) als WebVTT-Segmente (R4).
///
///     master.m3u8                       Video + je Ton-Codec eine Gruppe, Untertitel in Gruppe `ut`
///     v.m3u8, v-init.mp4, v-<n>.m4s     Video
///     a<spur>.m3u8, a<spur>-init.mp4, a<spur>-<n>.m4s   Ton (Spurnummer wie in technik.audio)
///     u<spur>.m3u8, u<spur>-<n>.vtt     Untertitel (Spurnummer wie in technik.untertitel)
///
/// Die Segmentgrenzen kommen aus den Cues der Videospur (Schluesselbilder, mindestens 6 s je
/// Segment). Ein Segment liest die Cluster ab dem Schluesselbild bis hinter das naechste.
enum HLS {
    static let videoCodecs: [String: VideoCodec] = ["V_MPEG4/ISO/AVC": .h264, "V_MPEGH/ISO/HEVC": .hevc]
    static let zielDauer: Int64 = 6_000_000_000   // ns
    static let videoZeitbasis: UInt32 = 90000
    /// Untertitel, die das Remux als WebVTT mitnimmt.
    static let textCodecs: Set<String> = ["S_TEXT/UTF8", "S_TEXT/ASCII", "S_TEXT/ASS", "S_TEXT/SSA", "S_ASS", "S_SSA", "S_TEXT/WEBVTT"]
    static let textFormate: Set<UntertitelFormat> = [.srt, .ass, .webvtt]

    /// Kann der Server diese Datei als HLS umpacken? (aus dem Katalog, ohne die Datei zu lesen)
    static func moeglich(_ d: Datei) -> Bool {
        moeglichOhneTon(d) && d.technik.audio.contains { Aushandeln.hlsTon($0, d.technik.container) != nil }
    }

    /// Ginge das Remux, wenn der Ton passte? (Dann hilft `ton_umwandeln`, offen.md 49.)
    static func moeglichOhneTon(_ d: Datei) -> Bool {
        let t = d.technik
        guard [.mkv, .m2ts].contains(t.container) || abbild(d) != nil, let v = t.video, [.h264, .hevc].contains(v.codec) else { return false }
        // Dolby Vision Profil 5 hat keine HDR10-Basis; DV gibt das Remux (noch) nicht weiter.
        return v.hdr != [.dv5]
    }

    /// Blu-ray-Fassung in einem Abbild: die Nummer ihrer Playlist (DVD-Titel haben MPEG-2, das HLS nicht traegt).
    static func abbild(_ d: Datei) -> Int? {
        guard [.iso, .img].contains(d.technik.container), let p = d.technik.playlist, p.name.lowercased().hasSuffix(".mpls") else { return nil }
        return p.nummer
    }

    enum Fehler: Error, CustomStringConvertible {
        case nichtMoeglich(Meldung), unbekannt(Meldung), keineCues
        var description: String { meldung.text }
        /// Fuer `detail` (protokoll/meldungen.md, `hls_*`).
        var meldung: Meldung {
            switch self {
            case let .nichtMoeglich(m), let .unbekannt(m): m
            case .keineCues: Meldung("hls_keine_cues")
            }
        }
    }

    // MARK: Index

    struct Tonspur: Sendable {
        var spur: MatroskaSpur
        var codec: AudioCodec
        /// Proben je Rahmen (AAC 1024, AC-3 1536, E-AC-3 aus dem Kopf).
        var probenJeRahmen: Int
        var eintrag: [UInt8]
        var codecs: String
        /// Begleitton: die Spur kommt aus der Tondatei (HLS+Begleitton.swift).
        var extern: Extern? = nil
    }

    struct Abschnitt: Sendable, Equatable {
        var start: Int64          // Ticks
        var ende: Int64
        var cluster: UInt64
        /// Hinter dem Cluster des naechsten Abschnitts (dort steht dessen Schluesselbild).
        var lesenBis: UInt64
        /// Blu-ray-Abbild: PlayItem (Index in `Index.teile`) und Nummer des Segments darin.
        var teil = 0, imTeil = 0
    }

    struct Index: Sendable {
        var tick: Int64           // ns je Tick
        var video: MatroskaSpur
        var videoEintrag: [UInt8]
        var videoCodecs: String
        var ton: [Tonspur]
        var abschnitte: [Abschnitt]
        /// Textuntertitel, die als WebVTT mitgehen.
        var texte: [MatroskaSpur] = []
        /// Bei TS und M2TS (HLS+TS.swift); `abschnitte` sind dann in Nanosekunden.
        var ts: TSQuelle?
        /// Bei Blu-ray-Abbildern je PlayItem eine Quelle (HLS+Abbild.swift), `abschnitte` in Nanosekunden.
        var teile: [TSQuelle]?

        func ns(_ ticks: Int64) -> Int64 { ticks &* tick }

        /// Geschaetzter Speicher: Abschnitte, Schaetzungen der Segmentgrenzen und Codec-Angaben (die
        /// gefundenen Schluesselbilder der TS-Quellen zaehlen nicht, je eines 24 Bytes).
        var bytes: Int {
            let quellen = (teile ?? []) + (ts.map { [$0] } ?? [])
            return abschnitte.count * MemoryLayout<Abschnitt>.stride + videoEintrag.count + (video.codecPrivate?.count ?? 0)
                + ton.reduce(0) { $0 + $1.eintrag.count + MemoryLayout<Tonspur>.stride }
                + quellen.reduce(0) { $0 + $1.marken.schaetzung.count * 8 + MemoryLayout<TSQuelle>.stride }
                + texte.count * MemoryLayout<MatroskaSpur>.stride + 1024
        }
    }

    /// Zuletzt gebaute Indizes (je Pfad, Groesse und Aenderungszeit).
    actor Ablage: Zwischenablage {
        static let hoechstens = 8
        private var eintraege: [(schluessel: String, index: Index)] = []
        private var zuletzt = Anfragegrenze.uhr()
        /// `playlist`: Blu-ray-Abbild, die Playlist der Fassung; `winkel` ab 1.
        func index(_ pfad: String, groesse: UInt64, geaendert: Int64, playlist: Int? = nil, winkel: Int = 1) async throws -> Index {
            let s = "\(pfad)|\(groesse)|\(geaendert)|\(playlist ?? -1)|\(winkel)"
            zuletzt = Anfragegrenze.uhr()
            if let i = eintraege.firstIndex(where: { $0.schluessel == s }) {
                let e = eintraege.remove(at: i)
                eintraege.append(e)
                return e.index
            }
            let datei = try LokaleDatei(pfad: pfad)
            let neu: Index
            if let playlist {
                neu = try await HLS.abbildIndex(datei, playlist: playlist, winkel: winkel)
            } else {
                try Winkelwahl.pruefen(winkel, anzahl: 1)
                neu = try await HLS.index(datei)
            }
            eintraege.append((s, neu))
            if eintraege.count > Self.hoechstens { eintraege.removeFirst() }
            return neu
        }

        func speicherstaende(jetzt: Double) -> [Speicherstand] {
            [Speicherstand(name: "hls_index", eintraege: eintraege.count, bytes: eintraege.reduce(0) { $0 + $1.index.bytes },
                           grenzeEintraege: Self.hoechstens, leerlauf: eintraege.isEmpty ? nil : jetzt - zuletzt)]
        }

        /// Bleibt ueber den Leerlauf (Server-Sitzung 45, Auftrag 39 Punkt 3): ein Index braucht rund 40 KB (dat-1025 am Pi
        /// 36,7 KB, acht zusammen unter 0,5 MB), ihn neu zu bauen kostet unter fremder Last Sekunden beim naechsten Start
        /// (Lauf 42: `master.m3u8` kalt 2,29 s bei iowait 38 %, warm 7 ms). Die Grenze von 8 Eintraegen bleibt.
        func leeren(nachLeerlauf sekunden: Double, jetzt: Double) -> Int { 0 }
    }

    static func index(_ l: any Bereichsleser) async throws -> Index {
        if try await istTransportstrom(l) { return try await tsIndex(l) }
        let kopf = try await Matroska.kopf(l)
        guard let video = kopf.spuren.first(where: { $0.art == .video }), let vc = videoCodecs[video.codecID],
              let konf = video.codecPrivate, let vv = video.video else {
            throw Fehler.nichtMoeglich(Meldung("hls_video_codec"))
        }
        let marken = try await Matroska.marken(l, spur: video.nummer)
        guard !marken.isEmpty else { throw Fehler.keineCues }
        let tick = Int64(clamping: kopf.timestampScale)
        let dauer = kopf.dauer.map { Int64($0) / tick } ?? marken.last!.zeit
        let seg = try await Matroska.segment(l)

        // Abschnitte: ab jeder Marke, die mindestens zielDauer nach dem Anfang des laufenden liegt
        var starts: [MatroskaMarke] = []
        for m in marken where starts.last.map({ (m.zeit &- $0.zeit) &* tick >= zielDauer }) ?? true { starts.append(m) }
        func hinter(_ c: UInt64) -> UInt64 { marken.first { $0.cluster > c }?.cluster ?? seg.ende }
        var abschnitte: [Abschnitt] = []
        for (i, m) in starts.enumerated() {
            let naechste = i + 1 < starts.count ? starts[i + 1] : nil
            abschnitte.append(Abschnitt(start: m.zeit, ende: naechste?.zeit ?? max(dauer, m.zeit + 1), cluster: m.cluster,
                                        lesenBis: naechste.map { hinter($0.cluster) } ?? seg.ende))
        }

        let breite = vv.breite, hoehe = vv.hoehe
        let videoEintrag = FMP4.videoEintrag(vc == .h264 ? "avc1" : "hvc1", breite: breite, hoehe: hoehe,
                                             konfiguration: FMP4.box(vc == .h264 ? "avcC" : "hvcC", konf))
        let videoCodecs = vc == .h264 ? avcCodecs(konf) : hevcCodecs(konf)

        // Ton: erste Bloecke fuer dac3/dec3 und die Rahmenlaenge
        let tonSpuren = kopf.spuren.filter { $0.art == .audio && tonCodec($0.codecID) != nil }
        var erste: [UInt64: [UInt8]] = [:]
        if !tonSpuren.isEmpty {
            let bis = abschnitte.count > 1 ? abschnitte[1].lesenBis : seg.ende
            for b in try await Matroska.bloecke(l, ab: marken[0].cluster, bis: bis, spuren: Set(tonSpuren.map(\.nummer)))
            where erste[b.spur] == nil { erste[b.spur] = b.bilder.first }
        }
        var ton: [Tonspur] = []
        for s in tonSpuren {
            guard let codec = tonCodec(s.codecID), let a = s.audio, let rahmen = erste[s.nummer] else { continue }
            let rate = Int(a.abtastrate.rounded())
            switch codec {
            case .ac3:
                guard let dac3 = AC3.dac3(rahmen) else { continue }
                ton.append(Tonspur(spur: s, codec: codec, probenJeRahmen: 1536,
                                   eintrag: FMP4.audioEintrag("ac-3", kanaele: a.kanaele, abtastrate: rate, konfiguration: FMP4.box("dac3", dac3)),
                                   codecs: "ac-3"))
            case .eac3:
                guard let (dec3, bloecke) = AC3.dec3(rahmen) else { continue }
                ton.append(Tonspur(spur: s, codec: codec, probenJeRahmen: 256 * bloecke,
                                   eintrag: FMP4.audioEintrag("ec-3", kanaele: a.kanaele, abtastrate: rate, konfiguration: FMP4.box("dec3", dec3)),
                                   codecs: "ec-3"))
            default:   // AAC
                let asc = s.codecPrivate ?? AC3.asc(abtastrate: rate, kanaele: a.kanaele)
                guard let erstes = asc.first else { continue }
                ton.append(Tonspur(spur: s, codec: codec, probenJeRahmen: 1024,
                                   eintrag: FMP4.audioEintrag("mp4a", kanaele: a.kanaele, abtastrate: rate,
                                                              konfiguration: FMP4.esds(asc, bitrate: 0)),
                                   codecs: "mp4a.40.\(erstes >> 3)"))
            }
        }
        let texte = kopf.spuren.filter { $0.art == .untertitel && textCodecs.contains($0.codecID) }
        return Index(tick: tick, video: video, videoEintrag: videoEintrag, videoCodecs: videoCodecs, ton: ton, abschnitte: abschnitte,
                     texte: texte)
    }

    static func tonCodec(_ id: String) -> AudioCodec? {
        switch id {
        case "A_AC3": .ac3
        case "A_EAC3": .eac3
        case _ where id.hasPrefix("A_AAC"): .aac
        default: nil
        }
    }

    // MARK: Codec-Angaben fuer CODECS

    static func avcCodecs(_ c: [UInt8]) -> String {
        guard c.count >= 4 else { return "avc1" }
        return "avc1." + hex(Array(c[1...3])).lowercased()
    }

    /// ISO/IEC 14496-15 Anhang E: hvc1.<Profil>.<Kompatibilitaet umgekehrt>.<L|H><Level>.<Einschraenkungen>
    static func hevcCodecs(_ c: [UInt8]) -> String {
        guard c.count >= 13 else { return "hvc1" }
        let raum = ["", "A", "B", "C"][Int(c[1] >> 6)]
        let stufe = c[1] & 0x20 != 0 ? "H" : "L"
        let profil = c[1] & 0x1F
        var kompat: UInt32 = 0
        for i in 0..<4 { kompat = kompat << 8 | UInt32(c[2 + i]) }
        var umgekehrt: UInt32 = 0
        for i in 0..<32 where kompat & (1 << i) != 0 { umgekehrt |= 1 << (31 - i) }
        var einschr = Array(c[6...11])
        while einschr.last == 0 { einschr.removeLast() }
        let teile = ["hvc1", raum + String(profil), String(umgekehrt, radix: 16).uppercased(), stufe + String(c[12])]
            + einschr.map { String($0, radix: 16).uppercased() }
        return teile.joined(separator: ".")
    }

    // MARK: Playlists

    /// Abfrage, die jede URI in den Playlists weitertraegt: `zugang`, die gewaehlte Playlist eines Abbilds
    /// und der Winkel (ab dem zweiten).
    static func anhang(_ zugang: String?, _ playlist: Int? = nil, _ winkel: Int = 1) -> String {
        let teile = [zugang.map { "zugang=\($0)" }, playlist.map { "playlist=\($0)" }, winkel == 1 ? nil : "winkel=\(winkel)"].compactMap { $0 }
        return teile.isEmpty ? "" : "?" + teile.joined(separator: "&")
    }

    /// Je Gruppe die Tonspur mit `DEFAULT=YES`: die erste in der ersten Wunschsprache (`sprachen` aus
    /// dem Aushandeln, Reihenfolge zaehlt), sonst die als Standard markierte, sonst die erste.
    static func standardTon(_ liste: [Tonspur], sprachen: [String]) -> Int {
        for s in sprachen {
            if let i = liste.firstIndex(where: { Sprachcode.gleich($0.spur.spracheBCP47 ?? $0.spur.sprache, s) }) { return i }
        }
        return liste.firstIndex { $0.spur.standard } ?? 0
    }

    static func master(_ i: Index, _ d: Datei, zugang: String?, playlist: Int? = nil, winkel: Int = 1, sprachen: [String] = [],
                       dateien: [Untertiteldateien.Datei] = []) -> String {
        var z = ["#EXTM3U", "#EXT-X-VERSION:7", "#EXT-X-INDEPENDENT-SEGMENTS"]
        let gruppen = Dictionary(grouping: i.ton, by: \.codecs)
        let sortiert = gruppen.keys.sorted { a, b in
            let r = ["ec-3": 0, "ac-3": 1]
            return (r[a] ?? 2, a) < (r[b] ?? 2, b)
        }
        for g in sortiert {
            // NAME muss in der Gruppe eindeutig sein (sonst verwirft AVPlayer die Wiedergabe, -12642)
            var vergeben = Set<String>()
            let standard = standardTon(gruppen[g]!, sprachen: sprachen)
            for (n, t) in gruppen[g]!.enumerated() {
                let sprache = t.spur.spracheBCP47 ?? Sprachcode.zweiBuchstaben(t.spur.sprache) ?? t.spur.sprache.lowercased()
                var name = (t.spur.name.flatMap { $0.isEmpty ? nil : $0 } ?? sprache) + " (\(t.codec.rawValue))"
                if !vergeben.insert(name).inserted { name += " Spur \(t.spur.nummer)"; vergeben.insert(name) }
                z.append("#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"ton-\(g)\",NAME=\"\(name.replacing("\"", with: "'"))\",LANGUAGE=\"\(sprache)\","
                         + "DEFAULT=\(n == standard ? "YES" : "NO"),AUTOSELECT=YES,CHANNELS=\"\(t.spur.audio?.kanaele ?? 2)\","
                         + "URI=\"a\(t.spur.nummer).m3u8\(anhang(zugang, playlist, winkel))\"")
            }
        }
        // Untertitel: eine Gruppe, keiner vorausgewaehlt; erzwungene mit FORCED=YES
        var vergeben = Set<String>()
        for t in i.texte {
            let sprache = t.spracheBCP47 ?? Sprachcode.zweiBuchstaben(t.sprache) ?? t.sprache.lowercased()
            var name = t.name.flatMap { $0.isEmpty ? nil : $0 } ?? sprache
            if !vergeben.insert(name).inserted { name += " Spur \(t.nummer)"; vergeben.insert(name) }
            z.append("#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID=\"ut\",NAME=\"\(name.replacing("\"", with: "'"))\",LANGUAGE=\"\(sprache)\","
                     + "DEFAULT=NO,AUTOSELECT=YES" + (t.erzwungen ? ",FORCED=YES" : "") + ",URI=\"u\(t.nummer).m3u8\(anhang(zugang, playlist, winkel))\"")
        }
        // Untertiteldateien neben dem Film (Untertiteldateien.swift): s1, s2, ... in der Reihenfolge der Namen
        for (n, f) in dateien.enumerated() {
            let sprache = f.sprache.map { Sprachcode.zweiBuchstaben($0) ?? $0 }
            var name = (sprache ?? "und") + (f.sdh ? " SDH" : "") + (f.erzwungen ? " erzwungen" : "") + (f.erkannt ? " (erkannt)" : " (Datei)")
            if !vergeben.insert(name).inserted { name += " \(n + 1)"; vergeben.insert(name) }
            z.append("#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID=\"ut\",NAME=\"\(name.replacing("\"", with: "'"))\""
                     + (sprache.map { ",LANGUAGE=\"\($0)\"" } ?? "") + ",DEFAULT=NO,AUTOSELECT=YES" + (f.erzwungen ? ",FORCED=YES" : "")
                     + (f.sdh ? ",CHARACTERISTICS=\"public.accessibility.transcribes-spoken-dialog,public.accessibility.describes-music-and-sound\"" : "")
                     + ",URI=\"s\(n + 1).m3u8\(anhang(zugang, playlist, winkel))\"")
        }
        let v = d.technik.video
        // BANDWIDTH ist nach RFC 8216 die Spitze eines Segments, nicht das Mittel (Auftrag Server 69, Vorgabe 1)
        var attr: String
        if let b = bandbreite(i) {
            attr = "BANDWIDTH=\(b.spitze),AVERAGE-BANDWIDTH=\(b.mittel)"
        } else {
            attr = "BANDWIDTH=\(Int(Double(d.technik.bitrate ?? 20_000_000) * 1.1))"
        }
        if let v { attr += ",RESOLUTION=\(v.breite)x\(v.hoehe)" }
        if let r = v?.bildrate { attr += ",FRAME-RATE=\(String(format3: r))" }
        if !i.texte.isEmpty || !dateien.isEmpty { attr += ",SUBTITLES=\"ut\"" }
        let hdr = v?.hdr ?? []
        attr += ",VIDEO-RANGE=" + (hdr.contains(.hlg) && !hdr.contains(.hdr10) ? "HLG" : hdr.contains { $0 != .sdr } ? "PQ" : "SDR")
        if sortiert.isEmpty {
            z.append("#EXT-X-STREAM-INF:\(attr),CODECS=\"\(i.videoCodecs)\"")
            z.append("v.m3u8\(anhang(zugang, playlist, winkel))")
        }
        for g in sortiert {
            z.append("#EXT-X-STREAM-INF:\(attr),CODECS=\"\(i.videoCodecs),\(g)\",AUDIO=\"ton-\(g)\"")
            z.append("v.m3u8\(anhang(zugang, playlist, winkel))")
        }
        return z.joined(separator: "\n") + "\n"
    }

    /// Bitrate je Segment aus dem Index (Bytes von einem Schluesselbild zum naechsten, Ton und alles andere im
    /// Container eingeschlossen, also eher zu hoch): die hoechste eines Segments ab 2 s und das Mittel, in Bit/s.
    /// Bei grossen losen TS sind die Grenzen nach Bytes geschaetzt, die Spitze ist dann kaum mehr als das Mittel.
    static func bandbreite(_ i: Index) -> (spitze: Int, mittel: Int)? {
        var spitze = 0.0, bytes = 0.0, dauer = 0.0
        let a = i.abschnitte
        for n in a.indices {
            let folgt = n + 1 < a.count && a[n + 1].teil == a[n].teil && a[n + 1].cluster > a[n].cluster
            let ende = folgt ? a[n + 1].cluster : a[n].lesenBis
            guard ende > a[n].cluster else { continue }
            let b = Double(ende - a[n].cluster), d = Double(i.ns(a[n].ende - a[n].start)) / 1e9
            guard d > 0 else { continue }
            bytes += b
            dauer += d
            if d >= 2 { spitze = max(spitze, b * 8 / d) }
        }
        guard dauer > 0, bytes > 0 else { return nil }
        let mittel = bytes * 8 / dauer
        return (Int(max(spitze, mittel).rounded(.up)), Int(mittel.rounded()))
    }

    /// Medien-Playlist; `praefix` ist `v`, `a<spur>`, `u<spur>` oder `s<n>` (WebVTT, ohne Init-Segment).
    static func playlist(_ i: Index, praefix: String, zugang: String?, playlist: Int? = nil, winkel: Int = 1) -> String {
        let dauern = i.abschnitte.map { Double(i.ns($0.ende - $0.start)) / 1e9 }
        let text = praefix.hasPrefix("u") || praefix.hasPrefix("s")
        var z = ["#EXTM3U", "#EXT-X-VERSION:7", "#EXT-X-TARGETDURATION:\(Int((dauern.max() ?? 1).rounded(.up)))",
                 "#EXT-X-PLAYLIST-TYPE:VOD", "#EXT-X-MEDIA-SEQUENCE:0", "#EXT-X-INDEPENDENT-SEGMENTS"]
        if !text { z.append("#EXT-X-MAP:URI=\"\(praefix)-init.mp4\(anhang(zugang, playlist, winkel))\"") }
        for (n, d) in dauern.enumerated() {
            z.append("#EXTINF:\(String(format3: d)),")
            z.append("\(praefix)-\(n).\(text ? "vtt" : "m4s")\(anhang(zugang, playlist, winkel))")
        }
        z.append("#EXT-X-ENDLIST")
        return z.joined(separator: "\n") + "\n"
    }

    // MARK: Segmente

    /// Was ein Name unter `/hls/` meint.
    enum Teil: Equatable {
        case master, playlist(String), initSegment(String), segment(String, Int), text(String, Int)
    }

    static func teil(_ name: String) -> Teil? {
        if name == "master.m3u8" { return .master }
        if name.hasSuffix(".m3u8") { return .playlist(String(name.dropLast(5))) }
        if name.hasSuffix("-init.mp4") { return .initSegment(String(name.dropLast(9))) }
        guard name.hasSuffix(".m4s") || name.hasSuffix(".vtt"), let strich = name.lastIndex(of: "-"),
              let n = Int(name[name.index(after: strich)..<name.index(name.endIndex, offsetBy: -4)]), n >= 0 else { return nil }
        if name.hasSuffix(".vtt") { return name.hasPrefix("u") || name.hasPrefix("s") ? .text(String(name[..<strich]), n) : nil }
        if name.hasPrefix("u") || name.hasPrefix("s") { return nil }
        return .segment(String(name[..<strich]), n)
    }

    static func tonspur(_ i: Index, _ praefix: String) -> Tonspur? {
        guard praefix.hasPrefix("a"), let n = UInt64(praefix.dropFirst()) else { return nil }
        return i.ton.first { $0.spur.nummer == n }
    }

    static func gueltig(_ i: Index, _ praefix: String) -> Bool { praefix == "v" || tonspur(i, praefix) != nil || textspur(i, praefix) != nil }

    /// `s<n>`: die n-te Untertiteldatei (ab 1) aus `Untertiteldateien.finden`.
    static func untertiteldatei(_ dateien: [Untertiteldateien.Datei], _ praefix: String) -> Untertiteldateien.Datei? {
        guard praefix.hasPrefix("s"), let n = Int(praefix.dropFirst()), n >= 1, n <= dateien.count else { return nil }
        return dateien[n - 1]
    }

    static func textspur(_ i: Index, _ praefix: String) -> MatroskaSpur? {
        guard praefix.hasPrefix("u"), let n = UInt64(praefix.dropFirst()) else { return nil }
        return i.texte.first { $0.nummer == n }
    }

    /// WebVTT-Segment `n`: alle Texte, die in den Abschnitt hineinreichen (ueber Grenzen hinweg in
    /// beiden). Zeiten absolut; das fMP4-Video beginnt bei MKV-Zeit 0 = 90-kHz-Zeit 0.
    static func textSegment(_ i: Index, _ s: Untertitel.Spur, _ n: Int) throws -> String {
        guard n < i.abschnitte.count else { throw Fehler.unbekannt(Meldung("segment_unbekannt", ["nummer": .ganz(n)])) }
        let a = i.abschnitte[n]
        let von = i.ns(a.start), bis = n + 1 == i.abschnitte.count ? Int64.max : i.ns(a.ende)
        return Untertitel.webvtt(s, von: von, bis: bis, kopf: ["X-TIMESTAMP-MAP=MPEGTS:0,LOCAL:00:00:00.000"])
    }

    static func initSegment(_ i: Index, _ praefix: String) throws -> [UInt8] {
        if praefix == "v" {
            let v = i.video.video!
            return FMP4.initSegment(FMP4.Spur(art: .video(breite: v.breite, hoehe: v.hoehe), zeitbasis: videoZeitbasis,
                                              eintrag: i.videoEintrag, sprache: "und"))
        }
        guard let t = tonspur(i, praefix), let a = t.spur.audio else { throw Fehler.unbekannt(Meldung("hls_teil_unbekannt", ["name": .text(praefix)])) }
        return FMP4.initSegment(FMP4.Spur(art: .audio(abtastrate: Int(a.abtastrate.rounded()), kanaele: a.kanaele),
                                          zeitbasis: UInt32(a.abtastrate.rounded()), eintrag: t.eintrag, sprache: t.spur.sprache))
    }
}

extension String {
    /// Hoechstens drei Nachkommastellen, ohne Foundation.
    init(format3 d: Double) {
        let tausendstel = Int64((d * 1000).rounded())
        let ganz = tausendstel / 1000, rest = tausendstel % 1000
        var nach = String(String(rest + 1000).dropFirst())
        while nach.hasSuffix("0") { nach.removeLast() }
        self = nach.isEmpty ? "\(ganz)" : "\(ganz).\(nach)"
    }
}
