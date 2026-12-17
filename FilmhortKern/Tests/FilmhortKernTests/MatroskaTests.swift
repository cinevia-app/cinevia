import Foundation
import Testing
@testable import FilmhortKern

/// Matroska-Kopf gegen ffprobe (unabhaengiger Leser) fuer jede MKV in den Testdaten der App und in
/// ~/Testdaten/filme. Filme erst, wenn kopie.log sie als fertig meldet.
@Suite("Matroska-Kopf")
struct MatroskaTests {
    static let heim = FileManager.default.homeDirectoryForCurrentUser.path
    static let appDaten = heim + "/Projekte/filmhort-app/Testdaten"
    static let filme = heim + "/Testdaten/filme"
    static let ffprobe = ["/opt/homebrew/bin/ffprobe", "/usr/local/bin/ffprobe", "/usr/bin/ffprobe"]
        .first { FileManager.default.isExecutableFile(atPath: $0) }

    static let dateien: [String] = {
        let fm = FileManager.default
        var r = ((try? fm.contentsOfDirectory(atPath: appDaten)) ?? []).filter { $0.hasSuffix(".mkv") }.map { appDaten + "/" + $0 }
        let log = (try? String(contentsOfFile: filme + "/kopie.log", encoding: .utf8)) ?? ""
        r += ((try? fm.contentsOfDirectory(atPath: filme)) ?? []).filter { $0.hasSuffix(".mkv") && log.contains("fertig: \($0)") }
            .map { filme + "/" + $0 }
        return r.sorted()
    }()

    static func probe(_ pfad: String) throws -> [String: Any] {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: ffprobe!)
        p.arguments = ["-v", "error", "-print_format", "json", "-show_format", "-show_streams", "-show_chapters", pfad]
        let rohr = Pipe()
        p.standardOutput = rohr
        try p.run()
        let d = rohr.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return try JSONSerialization.jsonObject(with: d) as? [String: Any] ?? [:]
    }

    static let codecs: [String: @Sendable (String) -> Bool] = [
        "h264": { $0 == "V_MPEG4/ISO/AVC" }, "hevc": { $0 == "V_MPEGH/ISO/HEVC" }, "mpeg2video": { $0 == "V_MPEG2" },
        "av1": { $0 == "V_AV1" }, "vc1": { $0.hasPrefix("V_MS/VFW") || $0 == "V_VC1" },
        "ac3": { $0 == "A_AC3" }, "eac3": { $0 == "A_EAC3" }, "aac": { $0.hasPrefix("A_AAC") }, "dts": { $0.hasPrefix("A_DTS") },
        "truehd": { $0 == "A_TRUEHD" }, "flac": { $0 == "A_FLAC" }, "opus": { $0 == "A_OPUS" },
        "subrip": { $0 == "S_TEXT/UTF8" }, "hdmv_pgs_subtitle": { $0 == "S_HDMV/PGS" }, "ass": { $0 == "S_TEXT/ASS" || $0 == "S_TEXT/SSA" },
        "dvd_subtitle": { $0 == "S_VOBSUB" }, "webvtt": { $0.hasPrefix("S_TEXT/WEBVTT") },
    ]

    @Test(.enabled(if: ffprobe != nil && !dateien.isEmpty), arguments: dateien)
    func gegenFFprobe(pfad: String) async throws {
        let start = Date()
        let k = try await Matroska.kopf(try LokaleDatei(pfad: pfad))
        let ms = Date().timeIntervalSince(start) * 1000
        let soll = try Self.probe(pfad)
        let name = (pfad as NSString).lastPathComponent
        let streams = soll["streams"] as? [[String: Any]] ?? []
        // ffprobe zaehlt auch Anhaenge (Schriften) als Streams; die stehen nicht in Tracks.
        let spurStreams = streams.filter { ($0["codec_type"] as? String) != "attachment" }
        #expect(k.spuren.count == spurStreams.count, "\(name): \(k.spuren.count) Spuren, ffprobe \(spurStreams.count)")

        for (s, f) in zip(k.spuren, spurStreams) {
            let wo = "\(name) Spur \(s.nummer)"
            let codec = f["codec_name"] as? String ?? "?"
            if let passt = Self.codecs[codec] { #expect(passt(s.codecID), "\(wo): \(s.codecID) gegen \(codec)") }
            if let tags = f["tags"] as? [String: Any], let l = tags["language"] as? String {
                #expect(s.sprache == l || s.spracheBCP47 == l, "\(wo): Sprache \(s.sprache) gegen \(l)")
            }
            switch f["codec_type"] as? String {
            case "video":
                #expect(s.art == .video, "\(wo)")
                #expect(s.video?.breite == f["width"] as? Int && s.video?.hoehe == f["height"] as? Int, "\(wo): Aufloesung")
                if let r = f["r_frame_rate"] as? String, let bild = s.bildrate {
                    let t = r.split(separator: "/").compactMap { Double($0) }
                    if t.count == 2, t[1] > 0 { #expect(abs(bild - t[0] / t[1]) < 0.01, "\(wo): Bildrate \(bild) gegen \(r)") }
                }
                let transfer = f["color_transfer"] as? String
                if transfer == "smpte2084" { #expect(s.video?.farbe?.transfer == 16, "\(wo): PQ fehlt") }
                if transfer == "arib-std-b67" { #expect(s.video?.farbe?.transfer == 18, "\(wo): HLG fehlt") }
                if transfer == "bt709" { #expect(s.video?.farbe?.transfer == 1 || s.video?.farbe?.transfer == nil, "\(wo)") }
                let dovi = (f["side_data_list"] as? [[String: Any]] ?? []).first { ($0["side_data_type"] as? String)?.contains("DOVI") == true }
                #expect(s.doviProfil == dovi?["dv_profile"] as? Int, "\(wo): Dolby Vision \(String(describing: s.doviProfil))")
                if let p = f["profile"] as? String, p == "Main 10" { #expect(s.profilNummer == 2, "\(wo)") }
            case "audio":
                #expect(s.art == .audio, "\(wo)")
                #expect(s.audio?.kanaele == f["channels"] as? Int, "\(wo): Kanaele \(s.audio?.kanaele ?? -1) gegen \(f["channels"] ?? "?")")
            case "subtitle":
                #expect(s.art == .untertitel, "\(wo)")
            default: break
            }
        }

        if let d = (soll["format"] as? [String: Any])?["duration"] as? String, let sek = Double(d) {
            #expect(abs((k.dauer ?? 0).seconds - sek) < 0.05, "\(name): Dauer \((k.dauer ?? 0).seconds) gegen \(sek)")
        }
        let kap = (soll["chapters"] as? [[String: Any]] ?? []).compactMap { ($0["start_time"] as? String).flatMap(Double.init) }
        #expect(k.kapitel.count == kap.count, "\(name): \(k.kapitel.count) Kapitel, ffprobe \(kap.count)")
        for (c, s) in zip(k.kapitel, kap) { #expect(abs(c.start.seconds - s) < 0.002, "\(name): Kapitel \(c.start.seconds) gegen \(s)") }
        print("\(name): \(k.spuren.count) Spuren, \(k.kapitel.count) Kapitel, Kopf in \(Int(ms)) ms")
    }

    /// Farbangaben aus der VUI des HEVC-SPS (Weg fuer Dateien ohne `Colour`) gegen `Colour` im Container.
    /// Die Testdatei "nur_bitstrom" hat trotz des Namens `Colour`: ffmpeg schreibt beim Kopieren die
    /// Angaben aus der VUI zurueck in den Container. Deshalb wird die SPS-Auswertung hier direkt auf
    /// jede HEVC-Spur angewandt, auch auf die echten Filme.
    @Test(.enabled(if: !dateien.isEmpty), arguments: dateien)
    func vuiGleichColour(pfad: String) async throws {
        let k = try await Matroska.kopf(try LokaleDatei(pfad: pfad))
        for s in k.spuren where s.codecID == "V_MPEGH/ISO/HEVC" {
            let colour = try #require(s.video?.farbe, "\(pfad): kein Colour")
            let vui = try #require(HEVC.farbe(hvcC: s.codecPrivate ?? []), "\(pfad): SPS ohne Farbbeschreibung")
            #expect(vui.ausBitstrom && vui.transfer == colour.transfer && vui.primaerfarben == colour.primaerfarben
                    && vui.matrix == colour.matrix, "\(pfad): VUI \(vui) gegen Colour \(colour)")
            #expect(vui.bitsJeKanal == 10 || vui.bitsJeKanal == 8)
        }
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: appDaten + "/hevc10_hdr10_ac3_aac_eac3.mkv")))
    func testdateiMitAllem() async throws {
        let k = try await Matroska.kopf(try LokaleDatei(pfad: Self.appDaten + "/hevc10_hdr10_ac3_aac_eac3.mkv"))
        let v = try #require(k.spuren.first { $0.art == .video })
        #expect(v.profilNummer == 2 && v.bildrate == 23.976 && v.video?.farbe?.transfer == 16)
        #expect(k.spuren.filter { $0.art == .audio }.map(\.codecID) == ["A_AC3", "A_AAC", "A_EAC3"])
        #expect(k.spuren.filter { $0.art == .audio }.map(\.sprache) == ["deu", "eng", "fra"])
        #expect(k.spuren.filter { $0.art == .untertitel }.map(\.codecID) == ["S_TEXT/UTF8"])
        #expect(k.kapitel.map(\.title) == ["Anfang", "Mitte", "Ende"])
        #expect(k.kapitel.map { $0.start.seconds } == [0, 10, 20])
    }

    @Test func keinMatroska() async {
        await #expect(throws: MatroskaFehler.keinEBML) { try await Matroska.kopf(Speicherleser(Array("RIFF....AVI ".utf8))) }
        await #expect(throws: MatroskaFehler.keinEBML) { try await Matroska.kopf(Speicherleser([])) }
    }

    /// Kopf mit Tracks hinter dem ersten Cluster (nur ueber den SeekHead erreichbar) und abgeschnittenem Ende.
    @Test func seekHeadUndAbgeschnitten() async throws {
        func el(_ id: [UInt8], _ inhalt: [UInt8]) -> [UInt8] {
            precondition(inhalt.count < 0x3FFF)
            return id + [0x40 | UInt8(inhalt.count >> 8), UInt8(inhalt.count & 0xFF)] + inhalt
        }
        func u(_ id: [UInt8], _ v: UInt64) -> [UInt8] { el(id, (0..<8).map { UInt8(v >> (56 - 8 * UInt64($0)) & 0xFF) }) }
        let ebml = el([0x1A, 0x45, 0xDF, 0xA3], el([0x42, 0x82], Array("matroska".utf8)))
        let info = el([0x15, 0x49, 0xA9, 0x66], u([0x2A, 0xD7, 0xB1], 1_000_000) + el([0x44, 0x89], [0x40, 0xC3, 0x88, 0, 0, 0, 0, 0]))  // 10000.0 ms
        let tracks = el([0x16, 0x54, 0xAE, 0x6B], el([0xAE], u([0xD7], 1) + u([0x83], 2) + el([0x86], Array("A_AC3".utf8))
            + el([0xE1], u([0x9F], 6))))
        let cluster = el([0x1F, 0x43, 0xB6, 0x75], [UInt8](repeating: 0xEE, count: 100))
        // SeekHead mit fester Laenge, Positionen relativ zum Segmentinhalt
        func seek(_ id: [UInt8], _ pos: UInt64) -> [UInt8] { el([0x4D, 0xBB], el([0x53, 0xAB], id) + u([0x53, 0xAC], pos)) }
        let probe = el([0x11, 0x4D, 0x9B, 0x74], seek([0x15, 0x49, 0xA9, 0x66], 0) + seek([0x16, 0x54, 0xAE, 0x6B], 0))
        let tracksPos = UInt64(probe.count + info.count + cluster.count)
        let seekHead = el([0x11, 0x4D, 0x9B, 0x74], seek([0x15, 0x49, 0xA9, 0x66], UInt64(probe.count))
            + seek([0x16, 0x54, 0xAE, 0x6B], tracksPos))
        let inhalt = seekHead + info + cluster + tracks
        let segment = [0x18, 0x53, 0x80, 0x67, 0x01, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF] + inhalt   // Groesse unbekannt
        let k = try await Matroska.kopf(Speicherleser(ebml + segment))
        #expect(k.dauer == 10_000_000_000)
        #expect(k.spuren.count == 1 && k.spuren[0].codecID == "A_AC3" && k.spuren[0].audio?.kanaele == 6)

        // Kopie bricht vor den Tracks ab: Fehler statt Absturz
        await #expect(throws: MatroskaFehler.fehlt("Tracks")) {
            try await Matroska.kopf(Speicherleser(ebml + segment.dropLast(tracks.count)))
        }
    }
}

/// Grenzen der Untertitel-Leser im Kern (Server-Sitzung 28, Sicherheitsdurchsicht).
@Suite("Matroska-Grenzen")
struct MatroskaGrenzenTests {
    @Test func spurSummeBegrenzt() throws {
        var s = Matroska.Summe()
        let klein = MatroskaBlock(spur: 3, zeit: 0, schluessel: true, bilder: [[1]], dauer: nil, position: 0)
        for _ in 0..<Matroska.hoechstensBloecke { try s.zaehle(klein) }
        #expect(throws: MatroskaFehler.self) { try s.zaehle(klein) }
        var b = Matroska.Summe()
        b.bytes = Matroska.hoechstensSpur
        #expect(throws: MatroskaFehler.zuGross("Spur", Matroska.hoechstensSpur + 1)) { try b.zaehle(klein) }
    }
}
