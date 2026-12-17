import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_server

@Suite("Aushandeln", .timeLimit(.minutes(3)))
struct AushandelnTests {
    static func fassung(_ id: String, rolle: DateiRolle = .original, container: Container = .mkv, video: VideoCodec = .hevc,
                        hdr: [HDR] = [.hdr10], audio: [AudioSpur], erreichbar: Bool = true, bitrate: Int = 40_000_000) -> Datei {
        Datei(id: id, titelId: "tit-1", art: .mkv, rolle: rolle, abgeleitetVon: rolle == .umwandlung ? "dat-1" : nil,
              speicherorte: [Speicherort(id: "ort-\(id)", quelleId: "qu-filme", pfad: "\(id).mkv", erreichbar: erreichbar)],
              technik: Technik(dauer: 7200, bitrate: bitrate, container: container,
                               video: .init(codec: video, breite: 3840, hoehe: 2160, bildrate: 23.976, hdr: hdr),
                               audio: audio, untertitel: [UntertitelSpur(spur: 5, format: .pgs, sprache: "de")]))
    }

    static let appleTV = Faehigkeiten(container: [.mkv, .mp4], video: [.hevc, .h264], hdr: [.hdr10, .hlg],
                                      audio: [.ac3, .eac3, .aac], untertitel: [.pgs], maxBitrate: 95_000_000,
                                      maxAufloesung: Aufloesung(breite: 3840, hoehe: 2160))

    @Test func originalUndRueckfall() {
        let dv = Self.fassung("dat-1", hdr: [.dv7, .hdr10], audio: [AudioSpur(spur: 2, codec: .dtshd, kern: .dts, sprache: "en"),
                                                                    AudioSpur(spur: 3, codec: .ac3, sprache: "de")])
        let a = Aushandeln.antwort(titelId: "tit-1", fassungen: [dv], Self.appleTV, sprachen: ["de"])
        #expect(a.angebote.count == 1 && a.abgelehnt.isEmpty)
        let o = a.angebote[0]
        #expect(o.rang == 1 && o.art == .original && o.protokoll == .range && o.url == "/api/v1/dateien/dat-1/stream")
        #expect(o.hdrEffektiv == .hdr10 && o.eignung == .eingeschraenkt && o.audio?.map(\.spur) == [3])
        #expect(Set(o.einschraenkungen?.map(\.code) ?? []) == [.hdrRueckfall, .audioCodec])
        #expect(o.untertitel?.first?.weg == .eingebettet)
        // mit DTS-Kern
        var mitDTS = Self.appleTV
        mitDTS.audioDurchreichen = [.dts]
        let k = Aushandeln.antwort(titelId: "tit-1", fassungen: [dv], mitDTS, sprachen: [])
        #expect(k.angebote[0].audio?.first { $0.spur == 2 }?.ueberKern == true)
        #expect(k.angebote[0].einschraenkungen?.contains { $0.code == .audioNurKern } == true)
    }

    /// Nachtrag g: VobSub einer DVD ist darstellbar, wenn der Client `vobsub` meldet (eingebettet);
    /// sonst eingeschraenkt, denn aus einem Abbild gibt es kein WebVTT.
    @Test func speicherortInDerURL() throws {
        var d = Self.fassung("dat-1", audio: [AudioSpur(spur: 1, codec: .eac3, kanaele: 6, sprache: "ger")])
        let a = Aushandeln.antwort(titelId: "tit-1", fassungen: [d], Self.appleTV, sprachen: [])
        #expect(try #require(a.angebote.first).url == "/api/v1/dateien/dat-1/stream")
        // zwei Speicherorte, der erste offline: Angebot und URL nennen den zweiten
        d.speicherorte[0].erreichbar = false
        d.speicherorte.append(Speicherort(id: "ort-9", quelleId: "qu-mediathek", pfad: "Film.mkv", erreichbar: true))
        let b = try #require(Aushandeln.antwort(titelId: "tit-1", fassungen: [d], Self.appleTV, sprachen: []).angebote.first)
        #expect(b.speicherortId == "ort-9" && b.url == "/api/v1/dateien/dat-1/stream?speicherort=ort-9")
    }

    @Test func vobsubDarstellbar() {
        var dvd = Self.fassung("dat-157", container: .iso, video: .mpeg2, hdr: [.sdr], audio: [AudioSpur(spur: 128, codec: .ac3, sprache: "en")],
                               bitrate: 8_000_000)
        dvd.technik.video?.breite = 720
        dvd.technik.video?.hoehe = 576
        dvd.technik.untertitel = [UntertitelSpur(spur: 32, format: .vobsub, sprache: "en"), UntertitelSpur(spur: 33, format: .vobsub, sprache: "de")]
        var app = Self.appleTV
        app.container = [.iso, .mkv]
        app.video = [.mpeg2, .hevc]
        app.hdr = [.sdr]
        app.untertitel = [.vobsub, .pgs, .webvtt]
        let a = Aushandeln.antwort(titelId: "tit-1", fassungen: [dvd], app, sprachen: ["en"])
        #expect(a.angebote.count == 1 && a.angebote[0].eignung == .voll, "\(a.angebote.first?.einschraenkungen ?? [])")
        #expect(a.angebote[0].untertitel?.map(\.weg) == [.eingebettet, .eingebettet])
        app.untertitel = [.pgs, .webvtt]
        let b = Aushandeln.antwort(titelId: "tit-1", fassungen: [dvd], app, sprachen: ["en"])
        #expect(b.angebote[0].eignung == .eingeschraenkt && b.angebote[0].untertitel?.isEmpty != false)
        #expect(b.angebote[0].einschraenkungen?.contains { $0.code == .untertitel } == true)
    }

    @Test func ablehnenUndVorschlag() {
        let nurDTS = Self.fassung("dat-1", audio: [AudioSpur(spur: 2, codec: .dts, sprache: "de")])
        var tv = Self.appleTV
        let a = Aushandeln.antwort(titelId: "tit-1", fassungen: [nurDTS], tv, sprachen: ["de"])
        #expect(a.angebote.isEmpty && a.abgelehnt.first?.gruende.map(\.code) == [.audioCodec])
        #expect(a.vorschlag?.aktion == .umwandlungAnfordern && a.vorschlag?.auftrag?.art == .tonUmwandeln)
        #expect(a.vorschlag?.auftrag?.ziel?.audio == .eac3 && a.vorschlag?.auftrag?.dateiId == "dat-1")

        // Umwandlung mit E-AC-3 vorhanden: sie kommt, voll, kein Vorschlag
        let ton = Self.fassung("dat-2", rolle: .umwandlung, audio: [AudioSpur(spur: 2, codec: .eac3, sprache: "de")])
        let b = Aushandeln.antwort(titelId: "tit-1", fassungen: [nurDTS, ton], tv, sprachen: ["de"])
        #expect(b.angebote.map(\.dateiId) == ["dat-2"] && b.angebote[0].art == .umwandlung && b.angebote[0].eignung == .voll)
        #expect(b.vorschlag == nil)

        // Video, Container, Bitrate, Quelle
        tv.video = [.h264]
        tv.container = [.mp4]
        tv.maxBitrate = 20_000_000
        let c = Aushandeln.antwort(titelId: "tit-1", fassungen: [Self.fassung("dat-3", audio: [], erreichbar: false)], tv, sprachen: [])
        #expect(Set(c.abgelehnt[0].gruende.map(\.code)) == [.quelleOffline, .container, .videoCodec, .bitrate])
        #expect(c.vorschlag?.aktion == .quellePruefen)
    }

    @Test func reihenfolge() {
        let de = Self.fassung("dat-1", audio: [AudioSpur(spur: 2, codec: .ac3, sprache: "en")])
        let en = Self.fassung("dat-2", audio: [AudioSpur(spur: 2, codec: .ac3, sprache: "de")])
        let a = Aushandeln.antwort(titelId: "tit-1", fassungen: [de, en], Self.appleTV, sprachen: ["de"])
        #expect(a.angebote.map(\.dateiId) == ["dat-2", "dat-1"] && a.angebote.map(\.rang) == [1, 2])
        #expect(a.angebote[1].einschraenkungen?.map(\.code) == [.sprache])
    }
}

@Suite("Aushandeln mit Regeln, Bildrate, Zugang", .timeLimit(.minutes(3)))
struct AushandelnRegelnTests {
    static let webOSRegeln = [
        Faehigkeitsregel(wenn: Regelbedingung(container: [.mkv, .m2ts, .mp4], abAufloesung: Aufloesung(breite: 3840, hoehe: 2160)),
                         nur: Regelfolge(video: [.hevc, .h264], audio: [.ac3, .eac3, .aac]),
                         hinweis: "webOS - bei UHD in MKV, MP4 und TS nur H.264/HEVC mit DD, DD+ oder AAC"),
        Faehigkeitsregel(wenn: Regelbedingung(container: [.mkv, .m2ts, .mpegPs]), nur: Regelfolge(hdr: [.sdr, .hdr10, .hlg]),
                         hinweis: "webOS - Dolby Vision nur aus MP4 und HLS"),
    ]
    static func webOS(_ regeln: [Faehigkeitsregel]? = nil) -> Faehigkeiten {
        Faehigkeiten(container: [.mkv, .m2ts, .mpegPs, .mp4, .hls], video: [.hevc, .h264, .mpeg2, .av1],
                     hdr: [.sdr, .hdr10, .hlg, .dv5, .dv8], audio: [.ac3, .eac3, .aac, .pcm, .opus, .dts, .dtshd],
                     untertitel: [.webvtt], maxBitrate: 60_000_000, maxAufloesung: Aufloesung(breite: 3840, hoehe: 2160), regeln: regeln)
    }

    /// Beispiel AushandelnRegelnWebOS aus protokoll-3: beide Regeln greifen.
    @Test func regelnWebOS() throws {
        let d = AushandelnTests.fassung("dat-7", hdr: [.hdr10, .dv8], audio: [AudioSpur(spur: 1, codec: .dtshd, kern: .dts, sprache: "en"),
                                                                           AudioSpur(spur: 2, codec: .eac3, sprache: "de")],
                                        bitrate: 52_000_000)
        let ohne = Aushandeln.antwort(titelId: "tit-1", fassungen: [d], Self.webOS(), sprachen: ["de", "en"])
        #expect(ohne.angebote[0].hdrEffektiv == .dv8 && ohne.angebote[0].audio?.count == 2)

        let e = Aushandeln.antwort(titelId: "tit-1", fassungen: [d], Self.webOS(Self.webOSRegeln), sprachen: ["de", "en"])
        let a = try #require(e.angebote.first)
        #expect(a.art == .original && a.eignung == .eingeschraenkt && a.hdrEffektiv == .hdr10)
        #expect(a.audio?.map(\.spur) == [2])
        let gruende = a.einschraenkungen ?? []
        let hdr = try #require(gruende.first { $0.code == .hdrRueckfall })
        let ton = try #require(gruende.first { $0.code == .audioCodec })
        #expect(hdr.text == "dv8 wird als hdr10 gezeigt (webOS - Dolby Vision nur aus MP4 und HLS)" && hdr.regel == 1)
        #expect(ton.text.hasSuffix("(webOS - bei UHD in MKV, MP4 und TS nur H.264/HEVC mit DD, DD+ oder AAC)") && ton.regel == 0)
        // Untertitel PGS ohne Regel nicht darstellbar: kein Index
        #expect(gruende.first { $0.code == .untertitel }?.regel == nil)
        // im JSON
        let j = try JSONWert.aus(e)
        #expect(j["angebote"]?.liste?.first?["einschraenkungen"]?.liste?.compactMap { $0["regel"]?.ganz }.sorted() == [0, 1])

        // HD-Fassung: Regel 0 trifft nicht (unter 3840x2160)
        var hd = d
        hd.technik.video?.breite = 1920
        hd.technik.video?.hoehe = 1080
        let h = Aushandeln.antwort(titelId: "tit-1", fassungen: [hd], Self.webOS(Self.webOSRegeln), sprachen: [])
        #expect(h.angebote[0].audio?.count == 2 && h.angebote[0].einschraenkungen?.compactMap(\.regel) == [1])

        // Regel verkleinert so weit, dass abgelehnt wird: Grund mit Index
        let streng = [Faehigkeitsregel(wenn: Regelbedingung(video: [.hevc]), nur: Regelfolge(audio: [.aac]))]
        let s = Aushandeln.antwort(titelId: "tit-1", fassungen: [d], Self.webOS(streng), sprachen: [])
        #expect(s.angebote.isEmpty && s.abgelehnt[0].gruende.map(\.code) == [.audioCodec] && s.abgelehnt[0].gruende[0].regel == 0)

        // max_bitrate als Minimum
        let bit = [Faehigkeitsregel(wenn: Regelbedingung(), nur: Regelfolge(maxBitrate: 40_000_000), hinweis: "WLAN")]
        let b = Aushandeln.antwort(titelId: "tit-1", fassungen: [d], Self.webOS(bit), sprachen: [])
        #expect(b.abgelehnt[0].gruende.first?.text == "52 Mbit/s ueber 40 Mbit/s (WLAN)" && b.abgelehnt[0].gruende.first?.regel == 0)
    }

    @Test func bildrateUndGlaettung() throws {
        let o = AushandelnTests.fassung("dat-1", hdr: [.hdr10, .dv8], audio: [AudioSpur(spur: 2, codec: .eac3, sprache: "de")])
        var g = AushandelnTests.fassung("dat-2", rolle: .umwandlung, hdr: [.hdr10], audio: [AudioSpur(spur: 2, codec: .eac3, sprache: "de")])
        g.technik.video?.bildrate = 59.94
        g.herkunft = .umwandler
        var f = AushandelnTests.appleTV
        f.hdr = [.hdr10, .dv8]
        f.bildrateMax = 60

        f.bildrateGlaettung = .vorab
        let v = Aushandeln.antwort(titelId: "tit-1", fassungen: [o, g], f, sprachen: ["de"])
        #expect(v.angebote.map(\.dateiId) == ["dat-2", "dat-1"] && v.vorschlag == nil)
        #expect(v.angebote[0].einschraenkungen?.contains { $0.code == .hdrRueckfall && $0.text == "Dolby Vision nur im Original" } == true)

        f.bildrateGlaettung = .keine
        #expect(Aushandeln.antwort(titelId: "tit-1", fassungen: [o, g], f, sprachen: ["de"]).angebote.map(\.dateiId) == ["dat-1", "dat-2"])

        // Wunsch 50: die 59.94-Fassung liegt darueber und kommt nicht nach vorn; ueber bildrate_max abgelehnt
        f.bildrateGlaettung = .vorab
        f.bildrateMax = 50
        let w = Aushandeln.antwort(titelId: "tit-1", fassungen: [o, g], f, sprachen: ["de"])
        #expect(w.angebote.map(\.dateiId) == ["dat-1"] && w.abgelehnt.first?.gruende.map(\.code.rawValue) == ["bildrate"])
        // ... und weil keine passende geglaettete Fassung da ist: Vorschlag glaetten mit 50
        #expect(w.vorschlag?.auftrag?.art == .glaetten && w.vorschlag?.auftrag?.parameter?["bildrate"]?.zahl == 50)
        // Wunsch aus der Anfrage geht vor bildrate_max
        f.bildrateMax = 60
        let x = Aushandeln.antwort(titelId: "tit-1", fassungen: [o, g], f, sprachen: ["de"], bildrate: 30)
        #expect(x.angebote.first?.dateiId == "dat-1" && x.vorschlag?.auftrag?.parameter?["bildrate"]?.zahl == 30)
    }

    @Test func remux() throws {
        let d = AushandelnTests.fassung("dat-1", video: .h264, hdr: [], audio: [AudioSpur(spur: 2, codec: .dtshd, kern: .dts, sprache: "en"),
                                                                         AudioSpur(spur: 3, codec: .ac3, sprache: "de")])
        #expect(HLS.moeglich(d))
        var f = Faehigkeiten(container: [.mp4, .hls], video: [.h264], audio: [.ac3, .eac3, .aac], audioDurchreichen: [.dts], untertitel: [.webvtt])
        let a = try #require(Aushandeln.antwort(titelId: "tit-1", fassungen: [d], f, sprachen: ["de"], hls: HLS.moeglich,
                                                zugang: { _ in "z1_t" }).angebote.first)
        #expect(a.art == .remux && a.protokoll == .hls && a.container == .hls && a.url == "/api/v1/dateien/dat-1/hls/master.m3u8?zugang=z1_t&sprachen=de")
        // DTS-Kern geht im Remux nicht: nur AC-3, und die Untertitel fehlen (noch)
        #expect(a.audio?.map(\.spur) == [3] && a.audio?.allSatisfy { $0.ueberKern == false } == true)
        #expect(Set(a.einschraenkungen?.map(\.code) ?? []) == [.audioCodec, .untertitel])
        // Ohne hls in den Faehigkeiten: abgelehnt wegen des Containers; ohne Remux am Server ebenso
        f.container = [.mp4]
        #expect(Aushandeln.antwort(titelId: "tit-1", fassungen: [d], f, sprachen: [], hls: HLS.moeglich).abgelehnt.first?.gruende.first?.code == .container)
        f.container = [.mp4, .hls]
        #expect(Aushandeln.antwort(titelId: "tit-1", fassungen: [d], f, sprachen: []).abgelehnt.first?.gruende.first?.code == .container)
        // Container passt: Original, kein Remux
        f.container = [.mkv, .hls]
        #expect(Aushandeln.antwort(titelId: "tit-1", fassungen: [d], f, sprachen: [], hls: HLS.moeglich).angebote.first?.art == .original)
        // Nur DTS: kein Remux moeglich
        let nurDTS = AushandelnTests.fassung("dat-2", video: .h264, hdr: [], audio: [AudioSpur(spur: 2, codec: .dts, sprache: "de")])
        #expect(!HLS.moeglich(nurDTS))
    }

    /// Nur DTS-HD (Arbitrage, `dat-296`) bzw. nur LPCM: kein Remux mit Ton, Vorschlag `ton_umwandeln` (offen.md 49).
    @Test(arguments: [AudioCodec.dtshd, .pcm, .dts])
    func nurTonOhneHLS(_ codec: AudioCodec) throws {
        var d = AushandelnTests.fassung("dat-1", container: .m2ts, video: .h264, hdr: [], audio: [AudioSpur(spur: 4352, codec: codec, kern: codec == .dtshd ? .dts : nil, sprache: "en")])
        d.art = .m2ts
        let f = Faehigkeiten(container: [.mp4, .hls], video: [.h264], audio: [.ac3, .eac3, .aac], untertitel: [.webvtt])
        let antwort = Aushandeln.antwort(titelId: "tit-1", fassungen: [d], f, sprachen: ["en"], hls: HLS.moeglich, hlsOhneTon: HLS.moeglichOhneTon)
        #expect(antwort.angebote.isEmpty)
        #expect(antwort.vorschlag?.auftrag?.art == .tonUmwandeln && antwort.vorschlag?.auftrag?.ziel?.audio == .eac3,
                "\(String(describing: antwort.vorschlag)) \(antwort.abgelehnt)")
        // VC-1 (Blade Runner, dat-301) kann HLS nicht tragen: kein Vorschlag fuer den Ton
        var vc1 = d
        vc1.technik.video?.codec = .vc1
        #expect(Aushandeln.antwort(titelId: "tit-1", fassungen: [vc1], f, sprachen: [], hls: HLS.moeglich, hlsOhneTon: HLS.moeglichOhneTon).vorschlag == nil)
    }

    /// TrueHD auf Blu-ray (M2TS, auch im Abbild): das Remux liefert den AC-3-Kern (offen.md 49); in MKV
    /// gibt es keinen. DTS-HD bleibt draussen, und es gibt den Vorschlag `ton_umwandeln`.
    @Test func trueHDKernImRemux() throws {
        let spuren = [AudioSpur(spur: 4352, codec: .truehd, kern: .ac3, sprache: "en"), AudioSpur(spur: 4353, codec: .dtshd, kern: .dts, sprache: "de")]
        let m2ts = AushandelnTests.fassung("dat-1", container: .m2ts, video: .h264, hdr: [], audio: spuren)
        #expect(HLS.moeglich(m2ts))
        let f = Faehigkeiten(container: [.mp4, .hls], video: [.h264], audio: [.ac3, .aac], untertitel: [.webvtt])
        let antwort = Aushandeln.antwort(titelId: "tit-1", fassungen: [m2ts], f, sprachen: ["en"], hls: HLS.moeglich)
        let a = try #require(antwort.angebote.first)
        #expect(a.art == .remux && a.audio?.map(\.spur) == [4352] && a.audio?.first?.codec == .ac3 && a.audio?.first?.ueberKern == true)
        let codes = Set(a.einschraenkungen?.map(\.code) ?? [])
        #expect(codes.contains(.audioNurKern) && codes.contains(.audioCodec))
        #expect(antwort.vorschlag?.auftrag?.art == .tonUmwandeln && antwort.vorschlag?.textCode == "vorschlag_ton_umwandeln")
        // E-AC-3 mit AC-3-Kern (Blu-ray 0x84, dat-456): im Remux der Kern, im Original E-AC-3
        let dd = AushandelnTests.fassung("dat-3", container: .m2ts, video: .h264, hdr: [], audio: [AudioSpur(spur: 4353, codec: .eac3, kern: .ac3, sprache: "de")])
        let g = Faehigkeiten(container: [.mp4, .hls], video: [.h264], audio: [.ac3, .eac3], untertitel: [.webvtt])
        let r = try #require(Aushandeln.antwort(titelId: "tit-1", fassungen: [dd], g, sprachen: ["de"], hls: HLS.moeglich).angebote.first)
        #expect(r.art == .remux && r.audio?.first?.codec == .ac3 && r.audio?.first?.ueberKern == true)
        var mitMKV = g
        mitMKV.container.append(.m2ts)
        let o = try #require(Aushandeln.antwort(titelId: "tit-1", fassungen: [dd], mitMKV, sprachen: ["de"], hls: HLS.moeglich).angebote.first)
        #expect(o.art == .original && o.audio?.first?.codec == .eac3 && o.audio?.first?.ueberKern == false)
        // MKV: TrueHD ohne Kern, nur DTS-HD daneben: kein Remux
        var mkv = m2ts
        mkv.technik.container = .mkv
        mkv.technik.audio[0].kern = nil
        #expect(!HLS.moeglich(mkv))
        mkv.technik.audio[0].kern = .ac3
        #expect(!HLS.moeglich(mkv))
    }

    @Test func zugang() {
        let m = Medienzugang(schluessel: Array("geheim".utf8))
        let z = m.ausstellen(datei: 7, token: 3, jetzt: 1000)
        #expect(z.hasPrefix("z1_7.3.22600."))
        #expect(m.pruefen(z, datei: 7, jetzt: 1001) == 3)
        #expect(m.pruefen(z, datei: 8, jetzt: 1001) == nil)
        #expect(m.pruefen(z, datei: 7, jetzt: 22600) == nil)
        #expect(m.pruefen(z.replacingOccurrences(of: "z1_7.3.22600", with: "z1_7.3.99999"), datei: 7, jetzt: 1001) == nil)
        #expect(Medienzugang(schluessel: Array("anders".utf8)).pruefen(z, datei: 7, jetzt: 1001) == nil)
        // RFC 4231, Fall 2
        let h = Medienzugang.hmac(Array("Jefe".utf8), Array("what do ya want for nothing?".utf8))
        #expect(hex(h).lowercased() == "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843")
    }
}

/// `abbild_inhalt` (docs/offen.md 28): Blu-ray im Abbild als innere M2TS fuer Clients ohne UDF-Leser.
@Suite("Aushandeln abbild_inhalt", .timeLimit(.minutes(3)))
struct AbbildInhaltTests {
    static func iso() -> Datei {
        var d = AushandelnTests.fassung("dat-7", container: .iso, audio: [AudioSpur(spur: 2, codec: .ac3, sprache: "de")])
        d.technik.playlist = .init(nummer: 21, name: "00021.mpls")
        return d
    }

    @Test func innereDateiStattAbbild() {
        let d = Self.iso()
        var f = AushandelnTests.appleTV
        f.container = [.mkv, .m2ts]
        #expect(AbbildClip.gefragt(d, f))
        let a = Aushandeln.antwort(titelId: "tit-1", fassungen: [d], f, sprachen: [], innen: { _ in .init(pfad: "inhalt/BDMV/STREAM/00021.m2ts", container: .m2ts) })
        let o = try? #require(a.angebote.first)
        #expect(o?.art == .abbildInhalt && o?.protokoll == .range && o?.container == .m2ts && o?.playlist == 21)
        #expect(o?.url == "/api/v1/dateien/dat-7/inhalt/BDMV/STREAM/00021.m2ts")
        #expect(o?.audio?.map(\.spur) == [2] && o?.untertitel?.first?.weg == .eingebettet)
        // ohne einzelnen Clip: abgelehnt wie bisher
        let ohne = Aushandeln.antwort(titelId: "tit-1", fassungen: [d], f, sprachen: [])
        #expect(ohne.angebote.isEmpty && ohne.abgelehnt.first?.gruende.first?.code == .container)
        // Client liest Abbilder selbst: original, nicht gefragt
        f.container = [.iso, .m2ts]
        #expect(!AbbildClip.gefragt(d, f))
        #expect(Aushandeln.antwort(titelId: "tit-1", fassungen: [d], f, sprachen: [], innen: { _ in .init(pfad: "x", container: .m2ts) }).angebote.first?.art == .original)
        // ohne M2TS: nichts
        f.container = [.mkv]
        #expect(!AbbildClip.gefragt(d, f))
        // mehrere Clips: Titelstrom
        f.container = [.mkv, .m2ts]
        let t = Aushandeln.antwort(titelId: "tit-1", fassungen: [d], f, sprachen: [], innen: { _ in .init(pfad: "titelstrom", container: .m2ts) })
        #expect(t.angebote.first?.art == .abbildInhalt && t.angebote.first?.url == "/api/v1/dateien/dat-7/titelstrom")
    }

    /// DVD-Titel als MPEG-PS fuer Clients, die `mpeg_ps` und MPEG-2 melden, aber keine Abbilder.
    @Test func dvdTitelstrom() {
        var d = AushandelnTests.fassung("dat-8", container: .iso, audio: [AudioSpur(spur: 128, codec: .ac3, sprache: "de")])
        d.technik.video = .init(codec: .mpeg2, breite: 720, hoehe: 576)
        d.technik.playlist = .init(nummer: 1, name: "titel-1")
        var f = AushandelnTests.appleTV
        f.container = [.mkv, .m2ts]
        #expect(!AbbildClip.gefragt(d, f))
        f.container = [.mkv, .mpegPs]
        f.video.append(.mpeg2)
        #expect(AbbildClip.gefragt(d, f))
        let a = Aushandeln.antwort(titelId: "tit-1", fassungen: [d], f, sprachen: [], innen: { _ in .init(pfad: "titelstrom", container: .mpegPs) })
        let o = a.angebote.first
        #expect(o?.art == .abbildInhalt && o?.container == .mpegPs && o?.url == "/api/v1/dateien/dat-8/titelstrom", "\(a)")
    }

    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: "/usr/bin/hdiutil")))
    func clipAusDemAbbild() async throws {
        try await mitTempVerzeichnis { v in
            let ordner = v + "/disc"
            try schreibe(ordner + "/BDMV/index.bdmv", Array("INDX0200".utf8))
            try schreibe(ordner + "/BDMV/PLAYLIST/00021.mpls", HauptplaylistTests.mpls([("00021", 0, 6404)]))
            try schreibe(ordner + "/BDMV/PLAYLIST/00030.mpls", HauptplaylistTests.mpls([("00030", 0, 3000), ("00031", 0, 3000)]))
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
            p.arguments = ["makehybrid", "-quiet", "-udf", "-udf-version", "2.50", "-o", v + "/a.iso", "-default-volume-name", "A", ordner]
            try await p.laufenLassen()
            try #require(p.terminationStatus == 0)
            func fassung(_ n: Int) -> Datei {
                var d = Self.iso()
                d.technik.playlist = .init(nummer: n, name: String(100_000 + n).dropFirst() + ".mpls")
                return d
            }
            #expect(await AbbildClip.innen(v + "/a.iso", fassung(21)) == .init(pfad: "inhalt/BDMV/STREAM/00021.m2ts", container: .m2ts))
            #expect(await AbbildClip.innen(v + "/a.iso", fassung(30)) == .init(pfad: "titelstrom", container: .m2ts))    // zwei Clips
            #expect(await AbbildClip.innen(v + "/a.iso", fassung(99)) == nil)
            #expect(await AbbildClip.innen(v + "/fehlt.iso", fassung(21)) == nil)
        }
    }
}
