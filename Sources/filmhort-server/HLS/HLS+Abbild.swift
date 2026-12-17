import FilmhortKern
import FilmhortProtokoll

/// HLS-Remux aus Blu-ray-Abbildern (`.iso`/`.img`, docs/offen.md 28 und 43): die Clips der
/// PlayItems einer Playlist nacheinander, mit der EP-Map der CLPI als Index. Die Einstiege der
/// Videospur sind Schluesselbilder mit Lage (SPN) und Zeit (PTS auf 512 Takte genau); die
/// Segmentgrenzen liegen auf ihnen (mindestens 6 s je Segment), `EXTINF` stimmt deshalb bis auf
/// Bruchteile eines Bildes, anders als die Schaetzung nach Bytes bei grossen losen Stroemen.
///
/// Zeit: Jedes PlayItem beginnt in der Playlist bei der Summe der Laengen davor (OUT - IN). Im
/// fMP4 liegt IN eines PlayItems bei dieser Summe plus einem festen Vorlauf, damit die
/// Dekodierzeit des ersten Bildes nicht negativ wird. Ton endet je PlayItem bei OUT.
///
/// Winkel (Server-Sitzung 28, Wahl seit 29): ohne `winkel` der erste, also der Clip des PlayItems; die
/// weiteren Winkel sind eigene Clips mit denselben Zeiten (`BlurayPlayItem.clip(winkel:)`). Nicht dabei: Clips ohne EP-Map, ein Wechsel der Spuren zwischen den
/// Clips (Video und Ton kommen aus dem ersten Clip, die PIDs muessen in allen gleich sein).
extension HLS {
    static func abbildIndex(_ abbild: any Bereichsleser, playlist nummer: Int, winkel: Int = 1) async throws -> Index {
        let fs = try await Abbild.oeffnen(abbild)
        let dateien = try await AbbildDateien.oeffnen(fs)
        guard let disc = try? await BlurayDisc.open(dateien) else { throw Fehler.nichtMoeglich(Meldung("hls_kein_bluray")) }
        guard let p = disc.playlists.first(where: { Int($0.name.prefix { $0 != "." }) == nummer }) else {
            throw Fehler.unbekannt(Meldung("playlist_unbekannt", ["playlist": .ganz(nummer)]))
        }
        guard !p.items.isEmpty else { throw Fehler.nichtMoeglich(Meldung("hls_playlist_leer")) }
        try Winkelwahl.pruefen(winkel, anzahl: p.winkel)
        let ordner = disc.bdmv.isEmpty ? "" : disc.bdmv + "/"

        var sp: TSSpuren?
        var quellen: [TSQuelle] = []
        var abschnitte: [Abschnitt] = []
        var playlistZeit: Int64 = 0     // 90 kHz, Beginn des PlayItems
        var vorlauf: Int64 = 0
        func ns(_ t90: Int64) -> Int64 { t90 * 100_000 / 9 }
        for (k, item) in p.items.enumerated() {
            let name = item.clip(winkel: winkel)
            let pfad = ordner + "STREAM/\(name).m2ts"
            guard let e = dateien.eintrag(pfad) else { throw Fehler.unbekannt(Meldung("im_abbild_unbekannt", ["pfad": .text(pfad)])) }
            let clip = fs.datei(e)
            if sp == nil { sp = try await tsSpuren(clip) }
            let s = sp!
            guard let ci = try await disc.clipInfo(name), let eps = ci.entryPoints[UInt16(s.video.kennung)], !eps.isEmpty else {
                throw Fehler.nichtMoeglich(Meldung("hls_ohne_ep_map", ["clip": .text(name)]))
            }
            let ein = Int64(item.inTime) * 2, aus = Int64(item.outTime) * 2
            let bereich = Titelstrom.bereich(item, ci, clipGroesse: e.groesse)
            // Einstiege ab dem letzten vor IN bis vor OUT, Grenzen ab zielDauer
            let ab = eps.lastIndex { $0.pts <= ein } ?? 0
            var grenzen: [BlurayClipInfo.EntryPoint] = []
            for ep in eps[ab...] where ep.pts < aus {
                if let g = grenzen.last, ns(ep.pts - g.pts) < zielDauer { continue }
                grenzen.append(ep)
            }
            guard !grenzen.isEmpty else { playlistZeit += aus - ein; continue }
            let positionen = grenzen.map { UInt64($0.spn) * 192 }
            var q = TSQuelle(paket: s.paket, start: s.start, groesse: bereich.upperBound, video: s.video.kennung, format: s.video.format,
                             ton: s.arten, null: ein, marken: Marken(bekannt: [:], schaetzung: positionen), anzahl: grenzen.count,
                             versatz: 0, ende: aus, clip: e)
            if k == 0 {
                // Vorlauf: die Dekodierzeit des ersten Schluesselbilds liegt vor IN (B-Bilder, Einstieg vor IN)
                let m = try await q.marken.marke(0, q, clip)
                vorlauf = max(0, HLS.rel(ein, m.dts))
            }
            q.versatz = playlistZeit + vorlauf
            q.parameterImStrom = s.parameterImStrom
            for (j, g) in grenzen.enumerated() {
                let von = j == 0 ? playlistZeit : playlistZeit + max(0, g.pts - ein)
                let bis = j + 1 < grenzen.count ? playlistZeit + max(0, grenzen[j + 1].pts - ein) : playlistZeit + (aus - ein)
                abschnitte.append(Abschnitt(start: ns(von), ende: ns(max(bis, von + 1)), cluster: positionen[j],
                                            lesenBis: j + 1 < positionen.count ? positionen[j + 1] : bereich.upperBound, teil: quellen.count, imTeil: j))
            }
            quellen.append(q)
            playlistZeit += aus - ein
        }
        guard let s = sp, !abschnitte.isEmpty else { throw Fehler.nichtMoeglich(Meldung("hls_keine_einstiege")) }
        var i = Index(tick: 1, video: s.videoSpur, videoEintrag: s.videoEintrag, videoCodecs: s.videoCodecs, ton: s.ton, abschnitte: abschnitte)
        i.teile = quellen
        // Sprachen: die PMT der Clips nennt sie bei Blu-ray meist nicht, die STN-Tabelle der Playlist schon
        let stn = Dictionary(p.items[0].streams.filter { $0.kind == .audio }.compactMap { s in s.language.map { (UInt64(s.pid), $0) } },
                             uniquingKeysWith: { a, _ in a })
        for k in i.ton.indices where ["", "und"].contains(i.ton[k].spur.sprache) {
            if let l = stn[i.ton[k].spur.nummer], !l.isEmpty { i.ton[k].spur.sprache = l }
        }
        return i
    }
}
