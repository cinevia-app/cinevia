import FilmhortKern
import FilmhortProtokoll

/// HLS-Remux aus TS und M2TS (docs/offen.md 43). Ein Transportstrom hat keinen Schluesselbild-Index
/// wie die Cues einer MKV:
///
/// - Bis `ganzBis` Byte liest der Index die Datei einmal ganz und setzt die Segmentgrenzen auf
///   Schluesselbilder (mindestens 6 s je Segment), die Dauern stimmen genau.
/// - Groessere Dateien teilt er nach Bytes in gleich lange Stuecke (Zeit linear geschaetzt); das
///   Schluesselbild an einer Grenze sucht erst der Abruf eines Segments, ab der geschaetzten Stelle
///   vorwaerts (und merkt es sich). Die Zeitstempel in den Segmenten (`tfdt`) stimmen trotzdem, nur
///   `EXTINF` weicht um bis zu eine GOP ab.
///
/// Zeit 0 im fMP4 ist die Dekodierzeit des ersten Schluesselbilds. Ton: Frames mit PTS ab der
/// Grenze des Segments bis vor die naechste (beide aus den Schluesselbildern des Videos).
extension HLS {
    static let ganzBis: UInt64 = 256 << 20
    static let stueck = 16 << 20, ueberlapp = 4 << 20

    struct Marke: Sendable, Equatable {
        var position: UInt64
        var dts: Int64
        var pts: Int64
    }

    /// `kern`: AC-3 aus einer TrueHD-Spur (nur PES-Pakete, die mit dem AC-3-Sync beginnen).
    enum TonArt: Sendable { case dolby, aac, kern }

    /// Schluesselbilder an den Segmentgrenzen: bekannt (ganz gelesen) oder bei Bedarf gesucht.
    actor Marken {
        private var bekannt: [Int: Marke]
        let schaetzung: [UInt64]
        init(bekannt: [Int: Marke], schaetzung: [UInt64]) { self.bekannt = bekannt; self.schaetzung = schaetzung }

        func marke(_ n: Int, _ q: TSQuelle, _ l: any Bereichsleser) async throws -> Marke {
            if let m = bekannt[n] { return m }
            guard n < schaetzung.count, let m = try await HLS.naechstesSchluesselbild(ab: schaetzung[n], q, l) else {
                throw Fehler.unbekannt(Meldung("schluesselbild_fehlt", ["nummer": .ganz(n)]))
            }
            bekannt[n] = m
            return m
        }

        /// Lage des Schluesselbilds `n`, wenn bekannt, sonst die Schaetzung (ohne zu lesen; fuer das Vorlesen).
        func ungefaehr(_ n: Int) -> UInt64? { bekannt[n]?.position ?? (n < schaetzung.count ? schaetzung[n] : nil) }
    }

    struct TSQuelle: Sendable {
        var paket: Int
        var start: Int
        /// Bis hierher wird gelesen (Dateiende oder bei Blu-ray der Einstieg hinter OUT).
        var groesse: UInt64
        var video: Int
        var format: String
        var ton: [Int: TonArt]
        /// 90-kHz-Zeit, die im fMP4 `versatz` ist.
        var null: Int64
        var marken: Marken
        /// Segmente dieser Quelle.
        var anzahl: Int
        /// Blu-ray-Abbild: Zeit des PlayItems in der Playlist (90 kHz), OUT des PlayItems (Ton endet
        /// dort) und der Clip im Abbild (der Leser des Segments ist dann das Abbild).
        var versatz: Int64 = 0
        var ende: Int64?
        var clip: Abbildeintrag?
        /// SPS und PPS bleiben in den Proben (`TSSpuren.parameterImStrom`).
        var parameterImStrom = false

        /// Abstand zu `null` mit Ueberlauf der 33 Bit, plus `versatz`.
        func rel(_ t: Int64) -> Int64 { HLS.rel(t, null) + versatz }
        func leser(_ l: any Bereichsleser) -> any Bereichsleser { clip.map { DateiImAbbild(leser: l, eintrag: $0) } ?? l }
    }

    static func rel(_ t: Int64, _ null: Int64) -> Int64 {
        let d = (t - null) & ((1 << 33) - 1)
        return d >= 1 << 32 ? d - (1 << 33) : d
    }

    static func istTransportstrom(_ l: any Bereichsleser) async throws -> Bool {
        let n = min(l.groesse, 4096)
        guard n >= 1000 else { return false }
        let b = try await l.lies(0..<n)
        return TSDemux.paketlage(b) != nil
    }

    // MARK: Index

    static func tsIndex(_ l: any Bereichsleser, ganzBis: UInt64 = HLS.ganzBis) async throws -> Index {
        let sp = try await tsSpuren(l)
        let kopf = sp.kopf, paket = sp.paket, start = sp.start, v = sp.video, erste = sp.erste, einheiten = sp.einheiten
        let videoSpur = sp.videoSpur, videoEintrag = sp.videoEintrag, ton = sp.ton, arten = sp.arten
        let groesse = l.groesse
        let dauer = kopf.dauer ?? 0
        var abschnitte: [Abschnitt] = []
        var bekannt: [Int: Marke] = [:], schaetzung: [UInt64] = []
        let null = erste.dts
        func ns(_ t90: Int64) -> Int64 { t90 * 100_000 / 9 }
        func rel(_ t: Int64) -> Int64 { HLS.rel(t, null) }
        if groesse <= ganzBis {
            // Alle Schluesselbilder, Grenzen ab zielDauer
            var alle: [Marke] = []
            var ab = UInt64(start)
            while ab < groesse {
                let bis = min(groesse, ab + UInt64(stueck + ueberlapp))
                let b = try await l.lies(ab..<bis)
                for e in TSDemux.einheiten(b, basis: ab, paket: paket, pids: [v.kennung], bisEnde: bis == groesse)
                where e.position < ab + UInt64(stueck) && e.position >= erste.position {
                    if let p = e.pts, TSDemux.schluesselbild(e.daten, format: v.format) { alle.append(Marke(position: e.position, dts: e.dts ?? p, pts: p)) }
                }
                ab += UInt64(stueck)
            }
            var grenzen: [Marke] = []
            for m in alle where grenzen.last.map({ ns(rel(m.pts) - rel($0.pts)) >= zielDauer }) ?? true { grenzen.append(m) }
            let dauerNs = Int64(dauer * 1e9)
            for (n, m) in grenzen.enumerated() {
                bekannt[n] = m
                let naechste = n + 1 < grenzen.count ? grenzen[n + 1] : nil
                // Zeiten der Playlist ab der Darstellung des ersten Schluesselbilds
                func zeit(_ x: Marke) -> Int64 { ns(HLS.rel(x.pts, erste.pts)) }
                abschnitte.append(Abschnitt(start: n == 0 ? 0 : zeit(m), ende: naechste.map(zeit) ?? max(dauerNs, zeit(m) + 1),
                                            cluster: m.position, lesenBis: naechste?.position ?? groesse))
            }
        } else {
            // Grob nach Bytes; das Segment sucht sein Schluesselbild selbst
            let gop = gopLaenge(einheiten, v.kennung, v.format)
            let segment = max(Double(zielDauer) / 1e9, gop.map { $0 * 2.5 } ?? 20)
            let anzahl = max(1, Int((dauer / segment).rounded()))
            let spanne = groesse - erste.position
            for n in 0..<anzahl {
                let p = n == 0 ? erste.position
                    : TSDemux.ausrichten(erste.position + spanne / UInt64(anzahl) * UInt64(n), paket: paket, start: start)
                schaetzung.append(p)
            }
            bekannt[0] = erste
            for n in 0..<anzahl {
                let von = Int64(dauer * 1e9 * Double(n) / Double(anzahl)), bis = Int64(dauer * 1e9 * Double(n + 1) / Double(anzahl))
                abschnitte.append(Abschnitt(start: von, ende: bis, cluster: schaetzung[n], lesenBis: n + 1 < anzahl ? schaetzung[n + 1] : groesse))
            }
        }
        guard !abschnitte.isEmpty else { throw Fehler.nichtMoeglich(Meldung("hls_keine_schluesselbilder")) }
        var q = TSQuelle(paket: paket, start: start, groesse: groesse, video: v.kennung, format: v.format, ton: arten, null: null,
                         marken: Marken(bekannt: bekannt, schaetzung: schaetzung), anzahl: abschnitte.count)
        q.parameterImStrom = sp.parameterImStrom
        var i = Index(tick: 1, video: videoSpur, videoEintrag: videoEintrag, videoCodecs: sp.videoCodecs, ton: ton, abschnitte: abschnitte)
        i.ts = q
        return i
    }

    /// Was der Anfang eines Transportstroms ueber Video und Ton sagt.
    struct TSSpuren: Sendable {
        var kopf: StromKopf
        var paket: Int, start: Int
        var video: StromSpur, vv: StromSpur.Video
        var konf: [UInt8]
        var erste: Marke
        var einheiten: [PESEinheit]
        var videoSpur: MatroskaSpur, videoEintrag: [UInt8], videoCodecs: String
        var ton: [Tonspur], arten: [Int: TonArt]
        /// H.264 immer (wie `ffmpeg -c copy`; Blu-rays definieren PPS 0 oft neu), HEVC nur, wenn sich
        /// eine ID im gelesenen Anfang widerspricht (`hvc1` will sie sonst nur im Eintrag).
        var parameterImStrom: Bool
    }

    static func tsSpuren(_ l: any Bereichsleser) async throws -> TSSpuren {
        guard let kopf = try await Strom.kopf(l), case let .transportstrom(paket) = kopf.format,
              let (_, start) = TSDemux.paketlage(try await l.lies(0..<min(l.groesse, 4096))) else {
            throw Fehler.nichtMoeglich(Meldung("hls_kein_ts"))
        }
        guard let v = kopf.spuren.first(where: { $0.art == .video && ["h264", "hevc"].contains($0.format) }), let vv = v.video,
              vv.breite > 0 else {
            throw Fehler.nichtMoeglich(Meldung("hls_video_codec"))
        }
        let groesse = l.groesse
        let tonSpuren = kopf.spuren.filter { $0.art == .audio && (["ac3", "eac3", "aac"].contains($0.format) || $0.format == "truehd" && $0.kern == "ac3") }
        let vorn = try await l.lies(UInt64(start)..<min(groesse, UInt64(start + stueck)))
        let einheiten = TSDemux.einheiten(vorn, basis: UInt64(start), paket: paket, pids: Set([v.kennung] + tonSpuren.map(\.kennung)),
                                          bisEnde: groesse <= UInt64(start + stueck))

        // Video: Parametersaetze und erstes Schluesselbild
        // Alle Parametersaetze im gelesenen Anfang (mehrere PPS sind auf Blu-ray ueblich)
        let ps = TSDemux.alleParametersaetze(einheiten.filter { $0.pid == v.kennung }.map(\.daten), format: v.format)
        let konf = v.format == "hevc" ? TSDemux.hvcC(vps: ps.vps, sps: ps.sps, pps: ps.pps) : TSDemux.avcC(sps: ps.sps, pps: ps.pps)
        let erste = einheiten.first { $0.pid == v.kennung && $0.pts != nil && TSDemux.schluesselbild($0.daten, format: v.format) }
            .map { Marke(position: $0.position, dts: $0.dts ?? $0.pts!, pts: $0.pts!) }
        guard let konf, let erste else { throw Fehler.nichtMoeglich(Meldung("hls_kein_anfang")) }
        let hevc = v.format == "hevc"
        var videoSpur = MatroskaSpur()
        videoSpur.nummer = UInt64(v.kennung)
        videoSpur.art = .video
        videoSpur.codecID = hevc ? "V_MPEGH/ISO/HEVC" : "V_MPEG4/ISO/AVC"
        videoSpur.codecPrivate = konf
        videoSpur.sprache = "und"
        var mv = MatroskaSpur.Video()
        mv.breite = vv.breite
        mv.hoehe = vv.hoehe
        videoSpur.video = mv
        videoSpur.bilddauer = vv.bildrate.map { Nanoseconds(1e9 / $0) }
        let videoEintrag = FMP4.videoEintrag(hevc ? "hvc1" : "avc1", breite: vv.breite, hoehe: vv.hoehe,
                                             konfiguration: FMP4.box(hevc ? "hvcC" : "avcC", konf))

        // Ton: erster Rahmen je Spur fuer dac3/dec3/ASC
        var ton: [Tonspur] = []
        var arten: [Int: TonArt] = [:]
        for s in tonSpuren {
            // TrueHD immer, E-AC-3 auf Blu-ray, wenn sein erster Rahmen AC-3 ist: nur den AC-3-Kern
            let erster = einheiten.first { $0.pid == s.kennung && !$0.daten.isEmpty }
            let kern = s.format == "truehd" || s.format == "eac3" && erster.map(TSDemux.ac3Kern) == true
            guard let e = einheiten.first(where: { $0.pid == s.kennung && !$0.daten.isEmpty && (!kern || TSDemux.ac3Kern($0)) }) else { continue }
            var spur = MatroskaSpur()
            spur.nummer = UInt64(s.kennung)
            spur.art = .audio
            spur.sprache = s.sprache ?? "und"
            spur.standard = ton.isEmpty
            var a = MatroskaSpur.Audio()
            if s.format == "aac" {
                guard let r = TSDemux.adts(e.daten).first, r.rateIndex < TSDemux.aacRaten.count else { continue }
                let rate = TSDemux.aacRaten[r.rateIndex], kanaele = s.kanaele ?? max(1, r.kanaele)
                a.abtastrate = Double(rate); a.kanaele = kanaele; spur.audio = a; spur.codecID = "A_AAC"
                let asc = AC3.asc(abtastrate: rate, kanaele: kanaele)
                ton.append(Tonspur(spur: spur, codec: .aac, probenJeRahmen: 1024,
                                   eintrag: FMP4.audioEintrag("mp4a", kanaele: kanaele, abtastrate: rate, konfiguration: FMP4.esds(asc, bitrate: 0)),
                                   codecs: "mp4a.40.\(asc[0] >> 3)"))
                arten[s.kennung] = .aac
                continue
            }
            guard let r = TSDemux.dolbyRahmen(e.daten).first else { continue }
            a.abtastrate = Double(r.abtastrate); a.kanaele = s.kanaele ?? 2; spur.audio = a
            if s.format == "ac3" || kern, let dac3 = AC3.dac3(r.daten) {
                spur.codecID = "A_AC3"
                ton.append(Tonspur(spur: spur, codec: .ac3, probenJeRahmen: 1536,
                                   eintrag: FMP4.audioEintrag("ac-3", kanaele: a.kanaele, abtastrate: r.abtastrate, konfiguration: FMP4.box("dac3", dac3)),
                                   codecs: "ac-3"))
            } else if s.format == "eac3", let (dec3, bloecke) = AC3.dec3(r.daten) {
                spur.codecID = "A_EAC3"
                ton.append(Tonspur(spur: spur, codec: .eac3, probenJeRahmen: 256 * bloecke,
                                   eintrag: FMP4.audioEintrag("ec-3", kanaele: a.kanaele, abtastrate: r.abtastrate, konfiguration: FMP4.box("dec3", dec3)),
                                   codecs: "ec-3"))
            } else { continue }
            arten[s.kennung] = kern ? .kern : .dolby
        }
        return TSSpuren(kopf: kopf, paket: paket, start: start, video: v, vv: vv, konf: konf, erste: erste, einheiten: einheiten,
                        videoSpur: videoSpur, videoEintrag: videoEintrag, videoCodecs: hevc ? hevcCodecs(konf) : avcCodecs(konf),
                        ton: ton, arten: arten, parameterImStrom: v.format == "h264" || ps.neuDefiniert)
    }

    /// Laengster Abstand zweier Schluesselbilder im gelesenen Anfang, in Sekunden.
    static func gopLaenge(_ e: [PESEinheit], _ pid: Int, _ format: String) -> Double? {
        let pts = e.filter { $0.pid == pid && $0.pts != nil && TSDemux.schluesselbild($0.daten, format: format) }.map { $0.pts! }
        guard pts.count >= 2 else { return nil }
        return Double(zip(pts, pts.dropFirst()).map { $1 - $0 }.max()!) / 90000
    }

    /// Erstes Schluesselbild ab `p` (vorwaerts, in wachsenden Stuecken bis 64 MiB).
    static func naechstesSchluesselbild(ab p: UInt64, _ q: TSQuelle, _ l: any Bereichsleser) async throws -> Marke? {
        var laenge: UInt64 = 1 << 20
        while true {
            let bis = min(q.groesse, p + laenge)
            let b = try await l.lies(p..<bis)
            for e in TSDemux.einheiten(b, basis: p, paket: q.paket, pids: [q.video], bisEnde: bis == q.groesse) {
                if let t = e.pts, TSDemux.schluesselbild(e.daten, format: q.format) { return Marke(position: e.position, dts: e.dts ?? t, pts: t) }
            }
            if bis == q.groesse || laenge >= 64 << 20 { return nil }
            laenge *= 4
        }
    }

    // MARK: Segmente

    /// Segment `n` der Quelle `q` (bei Blu-ray-Abbildern die Nummer im PlayItem), `nummer` in der Playlist.
    static func tsSegment(_ i: Index, _ q: TSQuelle, _ praefix: String, _ n: Int, nummer: Int, _ abbild: any Bereichsleser,
                          stand: Pufferstand? = nil, vorrat: Bool = false) async throws -> Segmentstrom {
        let l = q.leser(abbild)
        let letzter = n + 1 == q.anzahl
        let k = try await q.marken.marke(n, q, l)
        let naechste = letzter ? nil : try await q.marken.marke(n + 1, q, l)
        if let m = naechste, m.position <= k.position { throw Fehler.unbekannt(Meldung("schluesselbilder_zu_weit", ["nummer": .ganz(n)])) }
        // Bereich von Video und Ton (mit dem Rand des Tons) im Voraus anfordern, im Anlauf auch das naechste Segment
        if let v = l as? any Vorlesbar {
            let rand = UInt64(ueberlapp)
            let ende = min(l.groesse, q.groesse + rand)
            v.vorlesen((k.position > rand ? k.position - rand : 0)..<min(ende, (naechste?.position ?? q.groesse) + rand))
            if vorrat, let m = naechste, n + 2 <= q.anzahl {
                let bis = n + 2 < q.anzahl ? await q.marken.ungefaehr(n + 2) ?? q.groesse : q.groesse
                v.vorlesen(m.position..<min(ende, max(bis, m.position) + rand))
            }
        }
        if praefix == "v" {
            let anteil = Anteil(stand)
            var proben: [FMP4.Probenkopf] = []
            var beginn: Int64?
            try await tsVideoProben(i, q, k, naechste, l, mitDaten: false, anteil: anteil) { kopf, _, dts in
                if beginn == nil { beginn = dts }
                proben.append(kopf)
            }
            guard let beginn else { throw Fehler.unbekannt(Meldung("segment_unbekannt", ["nummer": .ganz(n)])) }
            let nutzlast = proben.reduce(0) { $0 + $1.groesse }
            let kopf = FMP4.segmentKopf(nummer: UInt32(nummer + 1), beginn: UInt64(max(0, beginn)), proben: proben)
            return Segmentstrom(kopf: kopf, nutzlast: nutzlast) { ziel in
                var aus = Ausgabe(ziel, erwartet: nutzlast)
                try await tsVideoProben(i, q, k, naechste, l, mitDaten: true, anteil: anteil) { _, daten, _ in try await aus.gib(daten) }
                try await aus.ende()
            }
        }
        guard let t = tonspur(i, praefix), let au = t.spur.audio, let art = q.ton[Int(t.spur.nummer)] else { throw Fehler.unbekannt(Meldung("hls_teil_unbekannt", ["name": .text(praefix)])) }
        let rate = Int64(au.abtastrate.rounded())
        // Ton liegt im Strom etwas vor oder hinter dem Bild derselben Zeit
        let rand = UInt64(ueberlapp)
        let von = k.position > rand + UInt64(q.start) ? TSDemux.ausrichten(k.position - rand, paket: q.paket, start: q.start) : UInt64(q.start)
        let bis = naechste.map { min(q.groesse, $0.position + rand) } ?? min(l.groesse, q.groesse + (q.ende == nil ? 0 : rand))
        let untere: Int64 = n == 0 ? q.versatz : q.rel(k.pts), obere = naechste.map { q.rel($0.pts) } ?? q.ende.map(q.rel) ?? .max
        var proben: [FMP4.Probe] = []
        var beginn: Int64?
        var genommen = false
        let anteil = Anteil(stand)
        try await tsEinheiten(l, q, von: von, bis: bis, pid: Int(t.spur.nummer), bisEnde: bis == l.groesse, anteil: anteil) { e in
            guard let p0 = e.pts else { return }
            var zeit = q.rel(p0)
            switch art {
            case .aac:
                for r in TSDemux.adts(e.daten) {
                    if zeit >= untere, zeit < obere {
                        if beginn == nil { beginn = zeit }
                        proben.append(FMP4.Probe(daten: r.roh, dauer: 1024, versatz: 0, schluessel: true))
                    }
                    zeit += 1024 * 90000 / rate
                }
            case .dolby, .kern:
                // TrueHD und AC-3-Kern teilen die PID; die TrueHD-Einheiten bleiben draussen
                if art == .kern, !TSDemux.ac3Kern(e) { return }
                for r in TSDemux.dolbyRahmen(e.daten) {
                    // ein abhaengiger E-AC-3-Teilstrom gehoert zur Probe davor
                    guard r.unabhaengig else { if genommen { proben[proben.count - 1].daten += r.daten }; continue }
                    genommen = zeit >= untere && zeit < obere
                    if genommen {
                        if beginn == nil { beginn = zeit }
                        proben.append(FMP4.Probe(daten: r.daten, dauer: UInt32(r.proben), versatz: 0, schluessel: true))
                    }
                    zeit += Int64(r.proben) * 90000 / rate
                }
            }
        }
        let start = (beginn ?? untere) * rate / 90000
        return imSpeicher(nummer: UInt32(nummer + 1), beginn: UInt64(max(0, start)), proben: proben, stand: stand)
    }
}
