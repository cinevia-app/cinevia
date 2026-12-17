import FilmhortKern
import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_server

/// `hls_abbild` (Auftrag Server 69, Weg 2): Blu-ray- und UHD-Abbilder auch als HLS-Remux anbieten, neben der inneren
/// Datei bzw. dem Titelstrom; Dolby Vision im Remux nur als HDR10-Basis; Sprachen ohne HLS-tauglichen Ton nennen;
/// `BANDWIDTH` als Spitze.
@Suite("Aushandeln hls_abbild", .timeLimit(.minutes(3)))
struct HLSAbbildAngebotTests {
    /// UHD-Blu-ray wie auf der Disc: HEVC Main10, HDR10 mit DV 7, TrueHD mit AC-3-Kern (eng), DTS (ger), PGS.
    static func uhd() -> Datei {
        var d = AushandelnTests.fassung("dat-9", container: .img, hdr: [.hdr10, .dv7], audio: [
            AudioSpur(spur: 4352, codec: .truehd, kern: .ac3, sprache: "eng"),
            AudioSpur(spur: 4353, codec: .dts, sprache: "ger"),
        ], bitrate: 74_000_000)
        d.technik.playlist = .init(nummer: 800, name: "00800.mpls")
        return d
    }

    /// Engine-Client wie die App: liest M2TS selbst (Titelstrom) und kann HLS ueber den System-Player.
    static let app = Faehigkeiten(container: [.mkv, .mp4, .m2ts, .hls], video: [.hevc, .h264], hdr: [.hdr10, .dv7, .hlg],
                                  audio: [.ac3, .eac3, .aac], untertitel: [.pgs, .webvtt], maxBitrate: 150_000_000,
                                  maxAufloesung: Aufloesung(breite: 3840, hoehe: 2160))

    static func antwort(_ d: Datei, _ f: Faehigkeiten) -> AushandelnAntwort {
        Aushandeln.antwort(titelId: "tit-1", fassungen: [d], f, sprachen: ["de"], hls: HLS.moeglich, hlsOhneTon: HLS.moeglichOhneTon,
                           innen: { _ in .init(pfad: "titelstrom", container: .m2ts) })
    }

    @Test func titelstromUndRemux() throws {
        let d = Self.uhd()
        #expect(HLS.moeglich(d))
        let a = Self.antwort(d, Self.app)
        #expect(a.abgelehnt.isEmpty)
        #expect(a.angebote.map(\.art) == [.abbildInhalt, .remux] && a.angebote.map(\.rang) == [1, 2])
        let titelstrom = a.angebote[0], remux = a.angebote[1]
        #expect(titelstrom.url.hasPrefix("/api/v1/dateien/dat-9/titelstrom") && titelstrom.hdrEffektiv == .dv7)
        #expect(remux.url.hasPrefix("/api/v1/dateien/dat-9/hls/master.m3u8") && remux.url.contains("sprachen=de"))
        #expect(remux.protokoll == .hls && remux.container == .hls && remux.playlist == 800 && remux.videoCodec == .hevc)
        // DV 7: im Remux nur die HDR10-Basis, auch wenn der Client DV kann, und das steht da
        #expect(remux.hdrEffektiv == .hdr10)
        let rueckfall = try #require(remux.einschraenkungen?.first { $0.code == .hdrRueckfall })
        #expect(rueckfall.textCode == "hdr_rueckfall" && rueckfall.textWerte?["hdr"] == .text("dv7") && rueckfall.textWerte?["als"] == .text("hdr10"))
        // Ton: TrueHD ueber den AC-3-Kern; Deutsch hat nur DTS und fehlt im HLS (ton_fehlt_hls)
        #expect(remux.audio?.map(\.spur) == [4352] && remux.audio?.first?.ueberKern == true)
        let fehlt = remux.einschraenkungen?.filter { $0.textCode == "ton_fehlt_hls" } ?? []
        #expect(fehlt.count == 1 && fehlt.first?.textWerte?["sprache"] == .text("ger") && fehlt.first?.textWerte?["codecs"] == .liste([.text("dts")]))
        #expect(fehlt.first?.code == .audioCodec)
        // PGS geht nicht ins HLS: genannt wie bei M2TS
        #expect(remux.einschraenkungen?.contains { $0.textCode == "untertitel_nicht_im_remux" } == true)
        // Die innere Datei kennt ton_fehlt_hls nicht
        #expect(titelstrom.einschraenkungen?.contains { $0.textCode == "ton_fehlt_hls" } != true)
    }

    /// Per Regel waehlt der Client fuer UHD aus dem Abbild nur HLS (etwa ein altes Apple TV, dessen Engine UHD nicht schafft).
    @Test func regelNurHLSFuerUHD() throws {
        var f = Self.app
        f.regeln = [Faehigkeitsregel(wenn: Regelbedingung(container: [.m2ts], abAufloesung: Aufloesung(breite: 3840, hoehe: 2160)),
                                     nur: Regelfolge(video: []), hinweis: "UHD nur ueber HLS")]
        let a = Self.antwort(Self.uhd(), f)
        #expect(a.angebote.map(\.art) == [.remux] && a.angebote.first?.rang == 1 && a.abgelehnt.isEmpty)
        // Blu-ray (1080p) aus demselben Abbild-Weg bleibt beim Titelstrom zuerst
        var bd = Self.uhd()
        bd.technik.video = .init(codec: .h264, breite: 1920, hoehe: 1080, bildrate: 23.976, hdr: [])
        #expect(Self.antwort(bd, f).angebote.map(\.art) == [.abbildInhalt, .remux])
    }

    @Test func ohneHLSNurTitelstrom() {
        var f = Self.app
        f.container = [.mkv, .mp4, .m2ts]
        #expect(Self.antwort(Self.uhd(), f).angebote.map(\.art) == [.abbildInhalt])
        // Client ohne M2TS: wie bisher nur das Remux (einmal)
        f.container = [.mp4, .hls]
        #expect(Self.antwort(Self.uhd(), f).angebote.map(\.art) == [.remux])
    }

    /// Nur DTS (The Odyssey UHD am Pi): kein Remux, Vorschlag ton_umwandeln; der Titelstrom bleibt fuer eine Engine mit DTS.
    @Test func nurDTS() {
        var d = Self.uhd()
        d.technik.audio = [AudioSpur(spur: 4352, codec: .dtshd, kern: .dts, sprache: "eng"), AudioSpur(spur: 4354, codec: .dts, sprache: "ger")]
        #expect(!HLS.moeglich(d) && HLS.moeglichOhneTon(d))
        var f = Self.app
        f.audio = [.ac3, .eac3, .aac, .dts, .dtshd]
        #expect(Self.antwort(d, f).angebote.map(\.art) == [.abbildInhalt])
        f.audio = [.ac3, .eac3, .aac]
        f.container = [.mp4, .hls]
        let ohne = Self.antwort(d, f)
        #expect(ohne.angebote.isEmpty && ohne.vorschlag?.auftrag?.art == .tonUmwandeln)
    }

    @Test func ohneDolbyVision() {
        #expect(Aushandeln.ohneDolbyVision([.hdr10, .dv7]) == [.hdr10])
        #expect(Aushandeln.ohneDolbyVision([.dv8]) == [.hdr10])
        #expect(Aushandeln.ohneDolbyVision([.dv8, .hlg]) == [.hlg])
        #expect(Aushandeln.ohneDolbyVision([.dv5]) == [.dv5])
        #expect(Aushandeln.ohneDolbyVision([.hdr10, .hdr10plus]) == [.hdr10, .hdr10plus])
        // MKV mit DV 8 im Remux, Client ohne DV: HDR10 mit Rueckfall, wie bisher
        let mkv = AushandelnTests.fassung("dat-2", hdr: [.dv8, .hdr10], audio: [AudioSpur(spur: 2, codec: .eac3, sprache: "de")])
        let f = Faehigkeiten(container: [.mp4, .hls], video: [.hevc], hdr: [.hdr10, .dv8], audio: [.eac3])
        let a = Aushandeln.antwort(titelId: "tit-1", fassungen: [mkv], f, sprachen: [], hls: HLS.moeglich).angebote.first
        #expect(a?.art == .remux && a?.hdrEffektiv == .hdr10 && a?.einschraenkungen?.contains { $0.code == .hdrRueckfall } == true)
    }

    /// BANDWIDTH ist die Spitze eines Segments ab 2 s, AVERAGE-BANDWIDTH das Mittel (aus den Bytes zwischen den Grenzen).
    @Test func bandbreiteAusDemIndex() {
        var v = MatroskaSpur()
        v.art = .video
        let mb: UInt64 = 1_000_000
        let s: Int64 = 1_000_000_000
        let abschnitte = [
            HLS.Abschnitt(start: 0, ende: 6 * s, cluster: 0, lesenBis: 6 * mb),
            HLS.Abschnitt(start: 6 * s, ende: 12 * s, cluster: 6 * mb, lesenBis: 18 * mb),
            HLS.Abschnitt(start: 12 * s, ende: 13 * s, cluster: 18 * mb, lesenBis: 23 * mb),   // kurz: zaehlt nicht zur Spitze
        ]
        let i = HLS.Index(tick: 1, video: v, videoEintrag: [], videoCodecs: "hvc1", ton: [], abschnitte: abschnitte)
        let b = HLS.bandbreite(i)
        #expect(b?.spitze == 16_000_000 && b?.mittel == Int((23e6 * 8 / 13).rounded()), "\(String(describing: b))")
        let d = Self.uhd()
        let m = HLS.master(i, d, zugang: nil)
        #expect(m.contains("BANDWIDTH=16000000,AVERAGE-BANDWIDTH=\(b!.mittel),RESOLUTION=3840x2160,FRAME-RATE=23.976"))
        #expect(m.contains("VIDEO-RANGE=PQ"))
        // Abschnitte zweier PlayItems: die Grenze zum naechsten Clip ist lesenBis, nicht dessen Lage
        var zwei = abschnitte
        zwei[2].teil = 1
        zwei[2].cluster = 0
        zwei[2].lesenBis = 5 * mb
        #expect(HLS.bandbreite(HLS.Index(tick: 1, video: v, videoEintrag: [], videoCodecs: "", ton: [], abschnitte: zwei))?.spitze == 16_000_000)
    }
}
