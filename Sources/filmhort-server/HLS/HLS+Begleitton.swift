import FilmhortKern
import FilmhortProtokoll

/// Begleitton im HLS-Remux (Auftrag Server 70): die Spuren der Tondatei (`.mka`, E-AC-3, Zeit 0 = Zeit 0 der Fassung)
/// als Renditions `a20001` usw. in derselben Gruppe wie die Spuren des Originals. Die Segmente nehmen je Video-Segment
/// die E-AC-3-Rahmen, deren Beginn im Zeitraum des Segments liegt (Rahmen je 32 ms, nichts doppelt, nichts fehlt);
/// `tfdt` ist der Beginn des ersten Rahmens plus der Vorlauf, den das Video im fMP4 hat (Blu-ray-Abbilder).
extension HLS {
    /// Woher eine Begleitton-Spur kommt.
    struct Extern: Sendable {
        var pfad: String
        /// Spur in der Tondatei, Zeitbasis (ns je Tick) und Cues.
        var spur: UInt64
        var tick: Int64
        var marken: [MatroskaMarke]
        var segEnde: UInt64
    }

    struct Begleitquelle: Sendable {
        var nummer: Int
        var sprache: String?
        var name: String?
        var pfad: String
        var groesse: UInt64
        var geaendert: Int64
        /// Stelle der Spur in der Tondatei (0 = erste Tonspur).
        var stelle: Int
    }

    /// Tonspuren der Tondateien, je Datei (Pfad, Groesse, Zeit) einmal gelesen.
    actor Begleitablage {
        private var eintraege: [String: [Tonspur]] = [:]
        private var reihe: [String] = []

        func spuren(_ pfad: String, groesse: UInt64, geaendert: Int64) async throws -> [Tonspur] {
            let schluessel = "\(pfad)|\(groesse)|\(geaendert)"
            if let e = eintraege[schluessel] { return e }
            let l = try LokaleDatei(pfad: pfad)
            let kopf = try await Matroska.kopf(l)
            let seg = try await Matroska.segment(l)
            let tick = Int64(clamping: kopf.timestampScale)
            var r: [Tonspur] = []
            for s in kopf.spuren where s.art == .audio && HLS.tonCodec(s.codecID) == .eac3 {
                let marken = try await Matroska.marken(l, spur: s.nummer)
                guard let m0 = marken.first, let a = s.audio else { continue }
                var erstes: [UInt8]?
                try await Matroska.bloecke(l, ab: m0.cluster, bis: seg.ende, spuren: [s.nummer]) { b in erstes = b.bilder.first; return false }
                guard let rahmen = erstes, let (dec3, bloecke) = AC3.dec3(rahmen) else { continue }
                r.append(Tonspur(spur: s, codec: .eac3, probenJeRahmen: 256 * bloecke,
                                 eintrag: FMP4.audioEintrag("ec-3", kanaele: a.kanaele, abtastrate: Int(a.abtastrate.rounded()),
                                                            konfiguration: FMP4.box("dec3", dec3)),
                                 codecs: "ec-3", extern: Extern(pfad: pfad, spur: s.nummer, tick: tick, marken: marken, segEnde: seg.ende)))
            }
            eintraege[schluessel] = r
            reihe.append(schluessel)
            if reihe.count > 16 { eintraege[reihe.removeFirst()] = nil }
            return r
        }
    }

    /// Index mit den Begleitton-Spuren der Fassung (aus `technik.audio`, Spuren ab 20001 mit `datei_id`).
    static func mitBegleitton(_ i: Index, _ quellen: [Begleitquelle], ablage: Begleitablage) async -> Index {
        var r = i
        for q in quellen {
            guard let alle = try? await ablage.spuren(q.pfad, groesse: q.groesse, geaendert: q.geaendert), q.stelle < alle.count else { continue }
            var t = alle[q.stelle]
            t.spur.nummer = UInt64(q.nummer)
            if let s = q.sprache, !s.isEmpty { t.spur.sprache = s; t.spur.spracheBCP47 = nil }
            if let n = q.name { t.spur.name = n }
            r.ton.removeAll { $0.spur.nummer == t.spur.nummer }
            r.ton.append(t)
        }
        return r
    }

    /// Vorlauf des Videos im fMP4 (ns): bei Abbildern beginnt das erste PlayItem bei `versatz` (90 kHz), sonst 0.
    static func vorlaufNs(_ i: Index) -> Int64 {
        guard let q = i.teile?.first ?? i.ts else { return 0 }
        return q.versatz * 100_000 / 9
    }

    /// Segment `n` einer Begleitton-Spur.
    static func begleittonSegment(_ i: Index, _ t: Tonspur, _ x: Extern, _ n: Int, stand: Pufferstand?) async throws -> Segmentstrom {
        let a = i.abschnitte[n]
        let von = i.ns(a.start), bis = n + 1 == i.abschnitte.count ? Int64.max : i.ns(a.ende)
        // Cluster: ab der letzten Marke 1 s vor dem Beginn bis zur ersten 1 s nach dem Ende
        let ab = x.marken.last { $0.zeit &* x.tick <= von - 1_000_000_000 }?.cluster ?? x.marken.first?.cluster ?? 0
        let ende = bis == .max ? x.segEnde : (x.marken.first { $0.zeit &* x.tick > bis &+ 1_000_000_000 }?.cluster ?? x.segEnde)
        let rate = Int64((t.spur.audio?.abtastrate ?? 48_000).rounded())
        var proben: [FMP4.Probe] = []
        var erster: Int64?
        let l = try LokaleDatei(pfad: x.pfad)
        try await Matroska.bloecke(l, ab: ab, bis: ende, spuren: [x.spur]) { b in
            let zeit = b.zeit &* x.tick
            guard zeit >= von else { return true }
            guard zeit < bis else { return false }
            if erster == nil { erster = zeit }
            for r in b.bilder {
                proben.append(FMP4.Probe(daten: r, dauer: UInt32((AC3.dec3(r)?.1 ?? t.probenJeRahmen / 256) * 256), versatz: 0, schluessel: true))
            }
            return true
        }
        let beginn = ((erster ?? von) + vorlaufNs(i)) * rate / 1_000_000_000
        return imSpeicher(nummer: UInt32(n + 1), beginn: UInt64(max(0, beginn)), proben: proben, stand: stand)
    }
}
