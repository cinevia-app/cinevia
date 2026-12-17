import FilmhortProtokoll
import Foundation
import Testing

/// Auswertung von `Faehigkeiten.regeln` (openapi.yaml, POST /wiedergabe/aushandeln, Schritte 1 bis 3).
@Suite("Faehigkeitsregeln")
struct FaehigkeitsregelTests {
    static let uhd = Aufloesung(breite: 3840, hoehe: 2160)

    /// LG webOS 26 wie im Beispiel `AushandelnWebOS`.
    static let webos = Faehigkeiten(
        container: [.mkv, .m2ts, .mpegPs, .mp4, .hls], video: [.hevc, .h264, .mpeg2, .av1],
        hdr: [.sdr, .hdr10, .hlg, .dv5, .dv8], audio: [.ac3, .eac3, .aac, .pcm, .opus, .mp2, .dts, .dtshd],
        untertitel: [.webvtt], maxBitrate: 60_000_000, maxAufloesung: uhd,
        regeln: [
            Faehigkeitsregel(wenn: .init(container: [.mkv, .m2ts, .mp4], abAufloesung: uhd),
                             nur: .init(video: [.hevc, .h264], audio: [.ac3, .eac3, .aac]), hinweis: "UHD nur DD, DD+, AAC"),
            Faehigkeitsregel(wenn: .init(container: [.mkv, .m2ts, .mpegPs]), nur: .init(hdr: [.sdr, .hdr10, .hlg]),
                             hinweis: "DV nur aus MP4 und HLS"),
        ])

    @Test func uhdMkvSchraenktAudioUndHDREin() {
        let w = Self.webos.wirksam(fuer: .init(container: .mkv, video: .hevc, breite: 3840, hoehe: 2160))
        #expect(w.angewandt == [0, 1])
        #expect(w.faehigkeiten.audio == [.ac3, .eac3, .aac])
        #expect(w.faehigkeiten.hdr == [.sdr, .hdr10, .hlg])
        #expect(w.faehigkeiten.regeln == nil)
        #expect(w.regel(audio: .dtshd) == 0)
        #expect(w.regel(audio: .truehd) == nil, "nie gemeldet: kein Regelgrund")
        #expect(w.regel(hdr: .dv8) == 1)
        #expect(w.regel(hdr: .hdr10) == nil)
        #expect(w.grund(.audioCodec, "Spur 1 nicht abspielbar", regel: 0).text == "Spur 1 nicht abspielbar (UHD nur DD, DD+, AAC)")
    }

    @Test func fhdMkvNurHDRRegel() {
        let w = Self.webos.wirksam(fuer: .init(container: .mkv, video: .h264, breite: 1920, hoehe: 1080))
        #expect(w.angewandt == [1])
        #expect(w.faehigkeiten.audio == Self.webos.audio)
    }

    @Test func breiteOderHoeheReicht() {
        // 3840x1600 (Scope) ist UHD, obwohl die Hoehe kleiner ist
        let w = Self.webos.wirksam(fuer: .init(container: .mp4, video: .hevc, breite: 3840, hoehe: 1600))
        #expect(w.angewandt == [0])
        #expect(w.faehigkeiten.hdr == Self.webos.hdr, "MP4 behaelt Dolby Vision")
    }

    @Test func hlsBleibtUnberuehrt() {
        let w = Self.webos.wirksam(fuer: .init(container: .hls, video: .hevc, breite: 3840, hoehe: 2160))
        #expect(w.angewandt.isEmpty)
        #expect(w.faehigkeiten.regeln == nil)
        var ohneRegeln = Self.webos
        ohneRegeln.regeln = nil
        #expect(w.faehigkeiten == ohneRegeln)
    }

    @Test func leeresWennGiltImmerUndBitrateWirdMinimum() {
        let f = Faehigkeiten(container: [.mkv], video: [.h264], audio: [.aac], audioDurchreichen: [.dts], maxBitrate: 50_000_000,
                             regeln: [Faehigkeitsregel(wenn: .init(), nur: .init(audio: [.aac], maxBitrate: 20_000_000)),
                                      Faehigkeitsregel(wenn: .init(video: [.h264]), nur: .init(maxBitrate: 30_000_000))])
        let w = f.wirksam(fuer: .init(container: .mkv, video: .h264))
        #expect(w.angewandt == [0, 1])
        #expect(w.faehigkeiten.maxBitrate == 20_000_000)
        #expect(w.faehigkeiten.audioDurchreichen == [], "audio gilt auch fuer audio_durchreichen")
        #expect(w.regel(audio: .dts) == 0)
        #expect(w.regelBitrate() == 0)
    }

    @Test func videoBedingungOhneCodecTrifftNicht() {
        let r = Regelbedingung(video: [.mpeg2])
        #expect(!r.trifftZu(.init(container: .mkv)))
        #expect(r.trifftZu(.init(container: .mkv, video: .mpeg2)))
    }

    @Test func unbekannteFelderInWennMachenDieRegelBreiter() throws {
        let w = try JSONWert.lies(Data(#"{"wenn":{"container":["mkv"],"bildrate_ab":50},"nur":{"hdr":["sdr"],"neu":[1]}}"#.utf8))
        let r = try w.als(Faehigkeitsregel.self)
        #expect(r.wenn == Regelbedingung(container: [.mkv]))
        #expect(r.nur == Regelfolge(hdr: [.sdr]))
    }
}

/// Deutscher Text einer Meldung: Kommazahlen mit Komma, ganze Zahlen ohne (Liste 54 Punkt 5).
@Suite("Meldungstext")
struct MeldungstextTests {
    @Test func kommazahlMitKomma() {
        let m = Meldung("platz_knapp", ["ordner": .text("/srv/filme"), "frei_gb": .zahl(12.5), "mindestens_gb": .zahl(20)])
        #expect(m.text == "Platz knapp in /srv/filme: 12,5 GB frei, mindestens 20 GB")
    }
}
