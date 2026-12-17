import FilmhortKern
import FilmhortProtokoll

/// `Technik` (Schema der Beschreibung) aus dem Kopf einer Datei: Matroska ueber den Kopfleser,
/// Blu-ray-Abbilder ueber UDF und MPLS (Hauptfilm oder eine bestimmte Playlist). Nichts wird
/// dekodiert; was der Kopf nicht sagt, bleibt leer (docs/offen.md 18).
enum Technikleser {
    struct Ergebnis: Sendable {
        var technik: Technik
        var art: DateiArt
        /// Bei Abbildern: Playlist, aus der `technik` stammt.
        var playlist: String?
        /// Bei Abbildern: was die Disc ueber sich sagt (fuer die Zuordnung).
        var disc: Dischinweis? = nil
    }

    /// Volume-Label, Titel aus `BDMV/META/DL/bdmt_*.xml` und alle Stuecke (Playlists bzw. DVD-Titel)
    /// mit Laufzeit, in Disc-Reihenfolge.
    struct Dischinweis: Sendable, Equatable {
        struct Stueck: Sendable, Equatable {
            var name: String
            var dauer: Double
            /// Inhalt, um Kopien zu erkennen: DVD Bytes, Blu-ray Clips mit Ein- und Ausstieg.
            var inhalt: String? = nil
        }
        var bezeichnung: String
        /// Sprache (ISO 639-2 aus dem Dateinamen) -> Titel.
        var metaTitel: [String: String] = [:]
        var stuecke: [Stueck] = []
        var haupt: String?
    }

    /// `<di:name>` aus einer bdmt-Datei, Entitaeten aufgeloest.
    static func metaName(_ xml: String) -> String? {
        for (auf, zu) in [("<di:name>", "</di:name>"), ("<name>", "</name>")] {
            guard let a = xml.firstRange(of: auf), let b = xml[a.upperBound...].firstRange(of: zu) else { continue }
            let t = String(xml[a.upperBound..<b.lowerBound]).replacing("&amp;", with: "&").replacing("&lt;", with: "<")
                .replacing("&gt;", with: ">").replacing("&quot;", with: "\"").replacing("&apos;", with: "'").ohneRand(" ")
            if !t.isEmpty { return t }
        }
        return nil
    }

    static func metaTitel(_ dateien: AbbildDateien, bdmv: String) async -> [String: String] {
        let ordner = (bdmv.isEmpty ? "" : bdmv + "/") + "META/DL"
        var r: [String: String] = [:]
        for n in (try? await dateien.list(ordner)) ?? [] where n.lowercased().hasPrefix("bdmt_") && n.lowercased().hasSuffix(".xml") {
            guard let b = try? await dateien.contents(of: ordner + "/" + n), let name = metaName(String(decoding: b, as: UTF8.self)) else { continue }
            r[String(n.lowercased().dropFirst(5).dropLast(4))] = name
        }
        return r
    }

    static func dateiArt(_ name: String) -> DateiArt {
        switch Medienart.endung(name) {
        case "mkv", "mk3d", "webm": .mkv
        case "mka": .mka
        case "iso": .iso
        case "img", "udf": .img
        case "mp4", "m4v": .mp4
        case "mov": "mov"
        case "m2ts", "mts", "ts": .m2ts
        case let e: DateiArt(rawValue: e)
        }
    }

    static func container(_ art: DateiArt) -> Container {
        switch art {
        case .mkv: .mkv
        case .iso: .iso
        case .img: .img
        case .mp4: .mp4
        case .m2ts: .m2ts
        case .mka: .mka
        default: Container(rawValue: art.rawValue)
        }
    }

    /// `playlist` nur bei Abbildern: diese statt des Hauptfilms.
    /// `oeffnen`: Leser fuer die Datei (beim Einlesen mit Lesebremse).
    static func lies(pfad: String, groesse: UInt64, playlist: String? = nil, art vorgegeben: DateiArt? = nil,
                     oeffnen: @Sendable (String) throws -> any Bereichsleser = { try LokaleDatei(pfad: $0) }) async throws -> Ergebnis {
        var e = try await liesRoh(pfad: pfad, groesse: groesse, playlist: playlist, art: vorgegeben, oeffnen: oeffnen)
        e.technik = e.technik.sprachenInBForm()
        return e
    }

    private static func liesRoh(pfad: String, groesse: UInt64, playlist: String?, art vorgegeben: DateiArt?,
                                oeffnen: @Sendable (String) throws -> any Bereichsleser) async throws -> Ergebnis {
        let art = vorgegeben ?? dateiArt(pfad)
        switch art {
        case .mkv, .mka:
            let k = try await Matroska.kopf(try oeffnen(pfad))
            var t = technik(k, groesse: groesse)
            if art == .mka { t.container = .mka }
            return Ergebnis(technik: t, art: art)
        case .iso, .img:
            let fs = try await Abbild.oeffnen(try oeffnen(pfad))
            let dateien = try await AbbildDateien.oeffnen(fs)
            guard let disc = try? await BlurayDisc.open(dateien) else {
                // DVD ueber VIDEO_TS (IFO), sonst nur der Container
                var hinweis = Dischinweis(bezeichnung: fs.bezeichnung)
                guard let dvd = try? await DVDDisc.open(dateien),
                      let t = playlist.flatMap({ n in dvd.titel.first { $0.name == n } }) ?? dvd.hauptTitel else {
                    return Ergebnis(technik: Technik(container: container(art)), art: art, disc: hinweis)
                }
                hinweis.stuecke = dvd.titel.map { .init(name: $0.name, dauer: $0.dauer, inhalt: "\($0.titelsatz):\($0.bytes)") }
                hinweis.haupt = dvd.hauptTitel?.name
                var x = technik(t, disc: dvd, container: container(art))
                // Zeilensprung und Pulldown aus dem ersten VOB des Titelsatzes (offen.md 44)
                let vob = "VTS_" + (t.titelsatz < 10 ? "0\(t.titelsatz)" : "\(t.titelsatz)") + "_1.VOB"
                for p in ["VIDEO_TS/" + vob, vob] {
                    guard let q = try? dateien.source(p), let k = try? await Strom.kopf(q) else { continue }
                    abtastung(&x.video, k.spuren.first { $0.art == .video }?.video)
                    break
                }
                return Ergebnis(technik: x, art: art, playlist: t.name, disc: hinweis)
            }
            var hinweis = Dischinweis(bezeichnung: fs.bezeichnung, metaTitel: await metaTitel(dateien, bdmv: disc.bdmv))
            hinweis.stuecke = disc.playlists.filter { !$0.items.isEmpty }.sorted { $0.name < $1.name }
                .map { .init(name: $0.name, dauer: Double($0.duration) / 1e9, inhalt: $0.items.map { "\($0.clip)@\($0.inTime)-\($0.outTime)" }.joined(separator: ",")) }
            hinweis.haupt = disc.mainPlaylist?.name
            let p = playlist.flatMap { n in disc.playlists.first { $0.name == n } } ?? disc.mainPlaylist
            guard let p else { return Ergebnis(technik: Technik(container: container(art)), art: art, disc: hinweis) }
            var t = technik(p, disc: disc, container: container(art), groesse: groesse)
            // Kanalzahl steht in der CLPI nur fuer Mono und Stereo; der Strom des ersten Clips sagt sie (offen.md 44).
            // Anzeige: aus dem Strom (SPS-VUI, MPEG-2-Sequenzkopf), sonst aspect_ratio der CLPI (Server-Sitzung 17)
            if let clip = p.items.first?.clip {
                if let k = try? await Strom.kopf(disc.streamSource(clip)) {
                    t.audio = kanaele(t.audio, aus: k)
                    anzeige(&t.video, k.spuren.first { $0.art == .video }?.video)
                }
                if t.video?.anzeigeBreite == nil, let ci = try? await disc.clipInfo(clip),
                   let a = ci.streams.first(where: { $0.kind == .video })?.aspectRatio, let h = t.video?.hoehe, h > 0 {
                    let d: Double? = a == 2 ? 4.0 / 3 : a == 3 ? 16.0 / 9 : nil
                    if let d { t.video?.anzeige(breite: Int((Double(h) * d).rounded()), hoehe: h) }
                }
            }
            return Ergebnis(technik: t, art: art, playlist: p.name,
                            disc: hinweis)
        case .mp4, "mov":
            let k = try await MP4.kopf(try oeffnen(pfad))
            return Ergebnis(technik: technik(k, groesse: groesse, container: container(art)), art: art)
        case .m2ts, "vob", "mpg", "mpeg", "m2p":
            guard let k = try await Strom.kopf(try oeffnen(pfad)) else {
                return Ergebnis(technik: Technik(container: container(art)), art: art)
            }
            let c: Container = if case .programmstrom = k.format { .mpegPs } else { .m2ts }
            return Ergebnis(technik: technik(k, groesse: groesse, container: c), art: art)
        default:
            return Ergebnis(technik: Technik(container: container(art)), art: art)
        }
    }

    // MARK: Lose Stroeme (TS, M2TS, VOB)

    /// Kanalzahl je Spur (PID) aus dem Strom, wo er sie kennt.
    /// Zeilensprung und Pulldown aus dem Strom. Weicher Pulldown: progressive Bilder, als Halbbilder
    /// wiederholt; `film_bildrate` nennt die gespeicherte Rate (29.97 * 4/5 = 23.976).
    static func abtastung(_ v: inout Technik.Video?, _ s: StromSpur.Video?) {
        guard v != nil, let s else { return }
        if let z = s.zeilensprung { v?.zeilensprung = z }
        // 3:2 gibt es nur bei NTSC (29.97, 59.94 Halbbilder); 2:2 bei PAL aendert die Rate nicht
        guard s.pulldown == true else { return }
        v?.zeilensprung = false
        if let r = v?.bildrate, abs(r - 29.97) < 0.01 || abs(r - 59.94) < 0.02 { v?.filmBildrate = (r * 0.8 * 1000).rounded() / 1000 }
    }

    /// Anzeigegroesse aus dem Strom (H.264/HEVC: Seitenverhaeltnis der Bildpunkte in der VUI, MPEG-2:
    /// aspect_ratio_information), Server-Sitzung 17; ohne Angabe bleibt sie leer.
    static func anzeige(_ v: inout Technik.Video?, _ s: StromSpur.Video?) {
        guard v != nil, let b = s?.anzeigeBreite, let h = s?.anzeigeHoehe, b > 0, h > 0 else { return }
        v?.anzeige(breite: b, hoehe: h)
    }

    static func kanaele(_ audio: [AudioSpur], aus k: StromKopf) -> [AudioSpur] {
        audio.map { a in
            var a = a
            if let s = k.spuren.first(where: { $0.kennung == a.spur }) {
                if let n = s.kanaele { a.kanaele = n }
                if a.kern == nil, let c = s.kern { a.kern = AudioCodec(rawValue: c) }
            }
            return a
        }
    }

    static func technik(_ k: StromKopf, groesse: UInt64, container: Container) -> Technik {
        var t = Technik(dauer: k.dauer, bitrate: bitrate(groesse, k.dauer), container: container)
        if let v = k.spuren.first(where: { $0.art == .video }) {
            let codec = VideoCodec(rawValue: v.format)
            let vv = v.video
            let profil: String? = switch (codec, vv?.profil) {
            case (.hevc, 1?): "main"
            case (.hevc, 2?): "main10"
            case (.h264, 66?): "baseline"
            case (.h264, 77?): "main"
            case (.h264, 100?): "high"
            case (.h264, 110?): "high10"
            case (.mpeg2, 4?): "main"
            case (.mpeg2, 1?): "high"
            default: nil
            }
            let hdr: [HDR] = switch vv?.transfer { case 16?: [.hdr10]; case 18?: [.hlg]; default: [.sdr] }
            t.video = Technik.Video(codec: codec, profil: profil, breite: vv?.breite ?? 0, hoehe: vv?.hoehe ?? 0,
                                    bildrate: vv?.bildrate, zeilensprung: vv?.zeilensprung, hdr: hdr)
            abtastung(&t.video, vv)
            anzeige(&t.video, vv)
        }
        for s in k.spuren {
            switch s.art {
            case .audio:
                t.audio.append(AudioSpur(spur: s.kennung, codec: AudioCodec(rawValue: s.format), kern: s.kern.map(AudioCodec.init(rawValue:)),
                                         kanaele: s.kanaele, sprache: s.sprache))
            case .untertitel:
                t.untertitel.append(UntertitelSpur(spur: s.kennung, format: UntertitelFormat(rawValue: s.format), sprache: s.sprache))
            default: break
            }
        }
        return t
    }

    // MARK: MP4

    static func technik(_ k: MP4Kopf, groesse: UInt64, container: Container) -> Technik {
        var t = Technik(dauer: k.dauer, bitrate: bitrate(groesse, k.dauer), container: container,
                        kapitelAnzahl: k.kapitel > 0 ? k.kapitel : nil)
        if let v = k.spuren.first(where: { $0.art == .video && $0.aktiv }) ?? k.spuren.first(where: { $0.art == .video }), let vv = v.video {
            let codec = mp4VideoCodec(v.format)
            var hdr: [HDR] = []
            switch vv.transfer {
            case 16?: hdr.append(.hdr10)
            case 18?: hdr.append(.hlg)
            default: break
            }
            switch vv.doviProfil ?? (["dvh1", "dvhe", "dva1", "dvav"].contains(v.format) ? 5 : nil) {
            case 5?: hdr = [.dv5]
            case 7?: hdr.append(.dv7)
            case 8?: hdr.append(.dv8)
            case let p?: hdr.append(HDR(rawValue: "dv\(p)"))
            case nil: break
            }
            let profil: String? = switch (codec, vv.profil) {
            case (.hevc, 1?): "main"
            case (.hevc, 2?): "main10"
            case (.h264, 66?): "baseline"
            case (.h264, 77?): "main"
            case (.h264, 100?): "high"
            case (.h264, 110?): "high10"
            default: nil
            }
            t.video = Technik.Video(codec: codec, profil: profil, breite: vv.breite, hoehe: vv.hoehe, bildrate: v.bildrate,
                                    hdr: hdr.isEmpty ? [.sdr] : hdr)
            // Anzeige aus tkhd (Breite mit Seitenverhaeltnis der Pixel), sonst wie gespeichert
            if v.anzeigeBreite > 0, v.anzeigeHoehe > 0 { t.video?.anzeige(breite: v.anzeigeBreite, hoehe: v.anzeigeHoehe) }
            else { t.video?.anzeige(breite: vv.breite, hoehe: vv.hoehe) }
        }
        for s in k.spuren {
            let sprache = s.sprache == "und" ? nil : s.sprache
            switch s.art {
            case .audio:
                t.audio.append(AudioSpur(spur: Int(s.nummer), codec: mp4AudioCodec(s.format, s.audio?.objektTyp),
                                         kanaele: s.audio.flatMap { $0.kanaele > 0 ? $0.kanaele : nil }, sprache: sprache,
                                         standard: s.aktiv))
            case .untertitel:
                let format: UntertitelFormat = switch s.format {
                case "wvtt": .webvtt
                case "stpp": "ttml"
                case "c608": "cea608"
                default: UntertitelFormat(rawValue: s.format.lowercased())
                }
                t.untertitel.append(UntertitelSpur(spur: Int(s.nummer), format: format, sprache: sprache))
            default: break
            }
        }
        return t
    }

    static func mp4VideoCodec(_ f: String) -> VideoCodec {
        switch f {
        case "hvc1", "hev1", "dvh1", "dvhe": .hevc
        case "avc1", "avc3", "dva1", "dvav": .h264
        case "av01": .av1
        case "mp4v", "xd5b", "mx5p", "hdv6", "m2v1", "xdvc": .mpeg2
        case "vp09": "vp9"
        case "apch", "apcn", "apcs", "apco", "ap4h", "ap4x": "prores"
        default: VideoCodec(rawValue: f.lowercased())
        }
    }

    static func mp4AudioCodec(_ f: String, _ objektTyp: Int?) -> AudioCodec {
        switch f {
        case "mp4a":
            switch objektTyp {
            case 0x6B?, 0x69?: return "mp3"
            case 0xA5?: return .ac3
            case 0xA6?: return .eac3
            case 0xA9?: return .dts
            default: return .aac
            }
        case "ac-3": return .ac3
        case "ec-3": return .eac3
        case "alac": return .alac
        case "fLaC": return .flac
        case "Opus": return .opus
        case "mlpa": return .truehd
        case "dtsc", "dtse": return .dts
        case "dtsh", "dtsl": return .dtshd
        case "ipcm", "lpcm", "sowt", "twos", "in24", "in32", "fl32", "fl64", "raw ": return .pcm
        default: return AudioCodec(rawValue: f.lowercased())
        }
    }

    // MARK: Matroska

    static func technik(_ k: MatroskaKopf, groesse: UInt64) -> Technik {
        let dauer = k.dauer.map { ($0.seconds * 1000).rounded() / 1000 }
        var t = Technik(dauer: dauer, bitrate: bitrate(groesse, dauer), container: .mkv,
                        kapitelAnzahl: k.kapitel.isEmpty ? nil : k.kapitel.count)
        if let v = k.spuren.first(where: { $0.art == .video }), let vv = v.video {
            t.video = Technik.Video(codec: videoCodec(v.codecID, v.codecPrivate), profil: profil(v),
                                    breite: Int(vv.breite), hoehe: Int(vv.hoehe), bildrate: v.bildrate,
                                    zeilensprung: vv.zeilensprung == 1 ? true : vv.zeilensprung == 2 ? false : nil, hdr: hdr(v))
            // Anzeige: DisplayWidth/Height in Pixeln, bei DisplayUnit 1 bis 3 nur als Verhaeltnis (dann zur Hoehe gerechnet)
            let (b, h) = (Int(vv.breite), Int(vv.hoehe))
            if let dw = vv.anzeigeBreite, let dh = vv.anzeigeHoehe, dw > 0, dh > 0 {
                if vv.anzeigeEinheit == 0 { t.video?.anzeige(breite: dw, hoehe: dh) }
                else { t.video?.anzeige(breite: Int((Double(h) * Double(dw) / Double(dh)).rounded()), hoehe: h) }
            } else {
                t.video?.anzeige(breite: b, hoehe: h)
            }
        }
        for s in k.spuren {
            let sprache = s.spracheBCP47 ?? (s.sprache == "und" ? nil : s.sprache)
            switch s.art {
            case .audio:
                t.audio.append(AudioSpur(spur: Int(s.nummer), codec: audioCodec(s.codecID),
                                         kanaele: s.audio.map { Int($0.kanaele) }, sprache: sprache,
                                         bezeichnung: s.name, standard: s.standard))
            case .untertitel:
                t.untertitel.append(UntertitelSpur(spur: Int(s.nummer), format: untertitelFormat(s.codecID), sprache: sprache,
                                                   erzwungen: s.erzwungen ? true : nil, standard: s.standard))
            default: break
            }
        }
        return t
    }

    static func videoCodec(_ id: String, _ cp: [UInt8]?) -> VideoCodec {
        switch id {
        case "V_MPEGH/ISO/HEVC": return .hevc
        case "V_MPEG4/ISO/AVC": return .h264
        case "V_MPEG2", "V_MPEG1": return .mpeg2
        case "V_AV1": return .av1
        case "V_MS/VFW/FOURCC":
            // BITMAPINFOHEADER: biCompression an Byte 16
            if let cp, cp.count >= 20, Array(cp[16..<20]) == Array("WVC1".utf8) { return .vc1 }
            return "vfw"
        default:
            return VideoCodec(rawValue: id.hasPrefix("V_") ? String(id.dropFirst(2)).lowercased() : id.lowercased())
        }
    }

    static func profil(_ s: MatroskaSpur) -> String? {
        guard let n = s.profilNummer else { return nil }
        switch (s.codecID, n) {
        case ("V_MPEGH/ISO/HEVC", 1): return "main"
        case ("V_MPEGH/ISO/HEVC", 2): return "main10"
        case ("V_MPEG4/ISO/AVC", 66): return "baseline"
        case ("V_MPEG4/ISO/AVC", 77): return "main"
        case ("V_MPEG4/ISO/AVC", 100): return "high"
        case ("V_MPEG4/ISO/AVC", 110): return "high10"
        default: return nil
        }
    }

    /// PQ = hdr10, HLG = hlg, Dolby Vision aus dem Konfigurationsblock. HDR10+ steht nur im Bitstrom (SEI).
    static func hdr(_ s: MatroskaSpur) -> [HDR] {
        var r: [HDR] = []
        switch s.video?.farbe?.transfer {
        case 16?: r.append(.hdr10)
        case 18?: r.append(.hlg)
        default: break
        }
        switch s.doviProfil {
        case 5?: r = [.dv5]          // ohne HDR10-Basis
        case 7?: r.append(.dv7)
        case 8?: r.append(.dv8)
        case let p?: r.append(HDR(rawValue: "dv\(p)"))
        case nil: break
        }
        return r.isEmpty ? [.sdr] : r
    }

    /// DTS und DTS-HD tragen in Matroska dieselbe CodecID; ob ein DTS-HD-Teil folgt, steht erst in den Bloecken.
    static func audioCodec(_ id: String) -> AudioCodec {
        switch id {
        case "A_AC3", "A_AC3/BSID9", "A_AC3/BSID10": return .ac3
        case "A_EAC3": return .eac3
        case "A_DTS", "A_DTS/EXPRESS", "A_DTS/LOSSLESS": return id == "A_DTS/LOSSLESS" ? .dtshd : .dts
        case "A_TRUEHD", "A_MLP": return .truehd
        case "A_PCM/INT/LIT", "A_PCM/INT/BIG", "A_PCM/FLOAT/IEEE": return .pcm
        case "A_FLAC": return .flac
        case "A_OPUS": return .opus
        case "A_ALAC": return .alac
        case "A_MPEG/L2": return .mp2
        case "A_MPEG/L3": return "mp3"
        case "A_VORBIS": return "vorbis"
        case _ where id.hasPrefix("A_AAC"): return .aac
        default: return AudioCodec(rawValue: id.hasPrefix("A_") ? String(id.dropFirst(2)).lowercased() : id.lowercased())
        }
    }

    static func untertitelFormat(_ id: String) -> UntertitelFormat {
        switch id {
        case "S_TEXT/UTF8", "S_TEXT/ASCII": .srt
        case "S_TEXT/ASS", "S_TEXT/SSA", "S_ASS", "S_SSA": .ass
        case "S_HDMV/PGS": .pgs
        case "S_VOBSUB": .vobsub
        case "S_TEXT/WEBVTT": .webvtt
        default: UntertitelFormat(rawValue: id.hasPrefix("S_") ? String(id.dropFirst(2)).lowercased() : id.lowercased())
        }
    }

    // MARK: Blu-ray

    static func technik(_ p: BlurayPlaylist, disc: BlurayDisc, container: Container, groesse: UInt64) -> Technik {
        let dauer = (p.duration.seconds * 1000).rounded() / 1000
        let nummer = Int(p.name.prefix { $0 != "." }) ?? 0
        let lang = disc.playlists.filter { $0.name != p.name && $0.duration.seconds > 20 * 60 }.count
        // Bitrate der Playlist: Groesse der Clips, nicht des ganzen Abbilds
        var clipBytes: UInt64 = 0
        for c in Set(p.items.map(\.clip)) { clipBytes += (try? disc.streamSource(c).groesse) ?? 0 }
        var t = Technik(dauer: dauer, bitrate: bitrate(clipBytes > 0 ? clipBytes : groesse, dauer), container: container,
                        playlist: Technik.Playlist(nummer: nummer, name: p.name, weitere: lang, winkel: p.winkel > 1 ? p.winkel : nil),
                        kapitelAnzahl: p.chapters.isEmpty ? nil : p.chapters.count)
        let streams = p.items.first?.streams ?? []
        if let v = streams.first(where: { $0.kind == .video }) {
            let (b, h, i) = aufloesung(v.videoFormat)
            t.video = Technik.Video(codec: blurayVideo(v.codingType), breite: b, hoehe: h, bildrate: bildrate(v.frameRate),
                                    zeilensprung: i, hdr: blurayHDR(v))
        }
        for s in streams {
            switch s.kind {
            case .audio:
                let (codec, kern) = blurayAudio(s.codingType)
                // audio_presentation_type 6 heisst nur "mehrkanal"; die Zahl steht erst im Strom.
                let kanaele = s.audioPresentation.flatMap { $0 == 1 ? 1 : $0 == 3 ? 2 : nil }
                t.audio.append(AudioSpur(spur: Int(s.pid), codec: codec, kern: kern, kanaele: kanaele, sprache: s.language))
            case .pg:
                t.untertitel.append(UntertitelSpur(spur: Int(s.pid), format: .pgs, sprache: s.language))
            case .text:
                t.untertitel.append(UntertitelSpur(spur: Int(s.pid), format: "textst", sprache: s.language))
            default: break
            }
        }
        return t
    }

    // MARK: DVD

    static func technik(_ t: DVDTitel, disc: DVDDisc, container: Container) -> Technik {
        let dauer = (t.dauer * 1000).rounded() / 1000
        let lang = disc.titel.filter { $0.nummer != t.nummer && $0.dauer > 20 * 60 }.count
        var x = Technik(dauer: dauer, bitrate: bitrate(t.bytes, dauer), container: container,
                        playlist: Technik.Playlist(nummer: t.nummer, name: t.name, weitere: lang, winkel: t.winkel > 1 ? t.winkel : nil),
                        kapitelAnzahl: t.kapitel > 0 ? t.kapitel : nil)
        let v = t.video
        // Zeilensprung und Pulldown stehen erst im Strom; die Norm gibt die Bildrate des Signals.
        x.video = Technik.Video(codec: v.mpeg == 1 ? "mpeg1" : .mpeg2, breite: v.breite, hoehe: v.hoehe, bildrate: v.bildrate,
                                hdr: [.sdr])
        // Anzeige aus dem IFO (4:3 oder 16:9), Hoehe wie gespeichert
        x.video?.anzeige(breite: Int((Double(v.hoehe) * (v.seitenverhaeltnis == "16:9" ? 16.0 / 9 : 4.0 / 3)).rounded()), hoehe: v.hoehe)
        for a in t.audio {
            let codec: AudioCodec = switch a.format {
            case .ac3: .ac3
            case .dts: .dts
            case .lpcm: .pcm
            case .mpeg1, .mpeg2: .mp2
            case .sdds: "sdds"
            case .unbekannt: "unbekannt"
            }
            let bezeichnung: String? = switch a.zusatz { case 2: "Fuer Sehbehinderte"; case 3, 4: "Kommentar"; default: nil }
            x.audio.append(AudioSpur(spur: a.kennung, codec: codec, kanaele: a.kanaele, sprache: a.sprache, bezeichnung: bezeichnung))
        }
        for u in t.untertitel {
            x.untertitel.append(UntertitelSpur(spur: u.kennung, format: .vobsub, sprache: u.sprache, erzwungen: u.zusatz == 9 ? true : nil))
        }
        return x
    }

    static func blurayVideo(_ c: UInt8) -> VideoCodec {
        switch c {
        case 0x01, 0x02: .mpeg2
        case 0x1B: .h264
        case 0x24: .hevc
        case 0xEA: .vc1
        default: VideoCodec(rawValue: "0x" + String(c, radix: 16))
        }
    }

    static func blurayAudio(_ c: UInt8) -> (AudioCodec, AudioCodec?) {
        switch c {
        case 0x80: (.pcm, nil)
        case 0x81: (.ac3, nil)
        case 0x82: (.dts, nil)
        case 0x83: (.truehd, .ac3)      // auf Blu-ray immer mit AC-3-Kern
        case 0x84, 0xA1: (.eac3, nil)
        case 0x85, 0x86, 0xA2: (.dtshd, .dts)
        default: (AudioCodec(rawValue: "0x" + String(c, radix: 16)), nil)
        }
    }

    /// BD-ROM video_format: Breite, Hoehe, Zeilensprung.
    static func aufloesung(_ f: Int?) -> (Int, Int, Bool?) {
        switch f {
        case 1?: (720, 480, true)
        case 2?: (720, 576, true)
        case 3?: (720, 480, false)
        case 4?: (1920, 1080, true)
        case 5?: (1280, 720, false)
        case 6?: (1920, 1080, false)
        case 7?: (720, 576, false)
        case 8?: (3840, 2160, false)
        default: (0, 0, nil)
        }
    }

    static func bildrate(_ f: Int?) -> Double? {
        switch f {
        case 1?: 23.976
        case 2?: 24
        case 3?: 25
        case 4?: 29.97
        case 6?: 50
        case 7?: 59.94
        default: nil
        }
    }

    /// UHD: dynamic_range_type aus der STN. Dolby Vision auf Blu-ray ist Profil 7 mit HDR10-Basis.
    static func blurayHDR(_ s: BlurayStream) -> [HDR] {
        var r: [HDR]
        switch s.dynamicRange {
        case 1?: r = [.hdr10]
        case 2?: r = [.hdr10, .dv7]
        default: r = [.sdr]
        }
        if s.hdrPlus == true { r.append(.hdr10plus) }
        return r
    }

    static func bitrate(_ groesse: UInt64, _ dauer: Double?) -> Int? {
        guard let dauer, dauer > 1 else { return nil }
        return Int((Double(groesse) * 8 / dauer).rounded())
    }
}
