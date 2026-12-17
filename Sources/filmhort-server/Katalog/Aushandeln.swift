import FilmhortProtokoll

/// Faehigkeitsabgleich (`POST /wiedergabe/aushandeln`): Faehigkeiten des Clients rein, geordnete
/// Angebote raus. Der Server dekodiert und transkodiert nie. Er bietet jede Fassung so an, wie sie
/// liegt, per Range (`original` bzw. `umwandlung` fuer Ergebnisse des Umwandlers), oder umgepackt als
/// HLS (`remux`), wenn nur der Container nicht passt.
///
/// Dazu `faehigkeiten.regeln`, `bildrate_max`, `bildrate_glaettung` und die Wunsch-`bildrate`.
///
/// `abbild_inhalt`: eine Blu-ray-Fassung in `.iso`/`.img`, deren Playlist ein einziger Clip ist, geht
/// als innere M2TS ueber `/dateien/{id}/inhalt/BDMV/STREAM/<clip>.m2ts` an Clients, die M2TS, aber
/// kein Abbild lesen (`AbbildClip`).
///
/// Noch nicht (docs/offen.md 28): Ton aus einer anderen Datei (`audio[].datei_id`).
enum Aushandeln {
    /// HDR-Formate, bestes zuerst.
    static let hdrVorrang: [HDR] = [.dv5, .dv7, .dv8, .hdr10plus, .hdr10, .hlg, .sdr]
    /// Ziel-Codecs fuer einen Vorschlag `ton_umwandeln`, bevorzugt zuerst.
    static let tonZiele: [AudioCodec] = [.eac3, .ac3, .aac, .flac, .pcm]
    static let bildrateGrund = Grundcode(rawValue: "bildrate")
    static let glaettenVorschlag = VorschlagAktion(rawValue: "umwandlung_anfordern")

    struct Bewertung {
        var angebot: Angebot?
        var gruende: [Grund]
        var einschraenkungen: [Grund]
        /// Abgelehnt nur wegen des Tons (Kandidat fuer `ton_umwandeln`).
        var nurTon: Bool
        var sprachTreffer: Bool
    }

    /// Was eine Pruefung ergibt, ohne Regeln oder mit den durch Regeln verkleinerten Listen.
    private struct Pruefung {
        var gruende: [Grund] = []
        var einschraenkungen: [Grund] = []
        var audio: [Angebot.Audio] = []
        var untertitel: [Angebot.Untertitel] = []
        var hdrEffektiv: HDR?
        var nurTon = false
        var sprachTreffer = true
    }

    // MARK: Regeln

    enum Feld: Hashable { case video, hdr, audio, untertitel, bitrate }

    /// `wenn` trifft zu, wenn jedes angegebene Feld zutrifft (in einer Liste genuegt ein Treffer).
    static func trifft(_ w: Regelbedingung, container: Container, video: Technik.Video?) -> Bool {
        if let c = w.container, !c.contains(container) { return false }
        if let v = w.video, !(video.map { v.contains($0.codec) } ?? false) { return false }
        if let a = w.abAufloesung {
            guard let video, video.breite >= a.breite || video.hoehe >= a.hoehe else { return false }
        }
        return true
    }

    /// Listen nach allen zutreffenden Regeln (Schnittmengen, `max_bitrate` als Minimum) und je Feld
    /// die letzte Regel, die es verkleinert hat.
    static func anwenden(_ regeln: [Faehigkeitsregel], _ f: Faehigkeiten, container: Container,
                         video: Technik.Video?) -> (Faehigkeiten, [Feld: Int]) {
        var g = f, feld: [Feld: Int] = [:]
        for (i, r) in regeln.enumerated() where trifft(r.wenn, container: container, video: video) {
            if let v = r.nur.video { g.video = g.video.filter(v.contains); feld[.video] = i }
            if let h = r.nur.hdr { g.hdr = (g.hdr ?? []).filter(h.contains); feld[.hdr] = i }
            if let a = r.nur.audio {
                g.audio = g.audio.filter(a.contains)
                g.audioDurchreichen = g.audioDurchreichen?.filter(a.contains)
                feld[.audio] = i
            }
            if let u = r.nur.untertitel { g.untertitel = (g.untertitel ?? []).filter(u.contains); feld[.untertitel] = i }
            if let m = r.nur.maxBitrate { g.maxBitrate = min(g.maxBitrate ?? Int.max, m); feld[.bitrate] = i }
        }
        return (g, feld)
    }

    static func feld(_ c: Grundcode) -> Feld? {
        switch c {
        case .videoCodec: .video
        case .hdr, .hdrRueckfall: .hdr
        case .audioCodec, .audioNurKern, .sprache: .audio
        case .untertitel: .untertitel
        case .bitrate: .bitrate
        default: nil
        }
    }

    // MARK: Bewerten

    /// Audio-Codecs, die das HLS-Remux mitnimmt (docs/server.md, HLS).
    static let hlsAudio: [AudioCodec] = [.aac, .ac3, .eac3]

    /// Codec, als den das HLS-Remux die Spur liefert, oder `nil`. TrueHD auf Blu-ray (M2TS, auch im
    /// Abbild) fuehrt einen AC-3-Kern in eigenen PES-Paketen mit, den das Remux herausloest (offen.md 49);
    /// in MKV gibt es keinen Kern. DTS, DTS-HD und LPCM traegt HLS nicht (Umwandler).
    static func hlsTon(_ s: AudioSpur, _ container: Container) -> AudioCodec? {
        // E-AC-3 mit AC-3-Kern (Blu-ray 0x84): das Remux liefert den Kern (offen.md 51)
        if [.truehd, .eac3].contains(s.codec), s.kern == .ac3, container != .mkv { return .ac3 }
        if hlsAudio.contains(s.codec) { return s.codec }
        return nil
    }

    /// HDR, wie das Remux es liefert: ohne Dolby Vision. Bleibt nichts uebrig (DV 7 oder 8 ohne genannte Basis), gilt
    /// HDR10 (Profil 7 auf UHD-BD und 8.1 haben eine HDR10-Basis); reines DV 5 bleibt, das Remux lehnt es ohnehin ab.
    static func ohneDolbyVision(_ hdr: [HDR]) -> [HDR] {
        let dv: [HDR] = [.dv5, .dv7, .dv8]
        let ohne = hdr.filter { !dv.contains($0) }
        if !ohne.isEmpty { return ohne }
        return hdr.contains(.dv7) || hdr.contains(.dv8) ? [.hdr10] : hdr
    }

    /// Prueft eine Fassung gegen `f` fuer die Lieferung im Container `container`.
    private static func pruefe(_ d: Datei, _ f: Faehigkeiten, container: Container,
                               remux: Bool, sprachen: [String], dateien: [UntertitelSpur] = []) -> Pruefung {
        var p = Pruefung()
        let t = d.technik
        if !f.container.contains(container) {
            p.gruende.append(.init(code: .container, Meldung("container_nicht_lesbar", ["container": .text(t.container.rawValue)])))
        }
        if let v = t.video {
            if !f.video.contains(v.codec) {
                p.gruende.append(.init(code: .videoCodec, Meldung("video_nicht_dekodierbar", ["codec": .text(v.codec.rawValue)])))
            }
            if let m = f.maxAufloesung, v.breite > m.breite || v.hoehe > m.hoehe {
                p.gruende.append(.init(code: .aufloesung, Meldung("aufloesung_zu_hoch", ["breite": .ganz(v.breite), "hoehe": .ganz(v.hoehe), "max_breite": .ganz(m.breite), "max_hoehe": .ganz(m.hoehe)])))
            }
            if let max = f.bildrateMax, let b = v.bildrate, b > max + 0.01 {
                p.gruende.append(.init(code: bildrateGrund, Meldung("bildrate_zu_hoch", ["bildrate": .zahl(b), "max": .zahl(max)])))
            }
            let hdr = v.hdr.isEmpty ? [HDR.sdr] : v.hdr
            let kann = f.hdr ?? []
            // Das Remux gibt Dolby Vision nicht weiter (HEVC als `hvc1` ohne RPU-Signal, bei Profil 7 nur die
            // Basisebene): geliefert wird die Basis, auch wenn der Client DV kann (Auftrag Server 69, Vorgabe 1).
            let lieferbar = remux ? Self.ohneDolbyVision(hdr) : hdr
            if let passend = hdrVorrang.first(where: { lieferbar.contains($0) && (kann.contains($0) || $0 == .sdr) }) {
                p.hdrEffektiv = passend
                if let besser = hdrVorrang.prefix(while: { $0 != passend }).first(where: hdr.contains) {
                    p.einschraenkungen.append(.init(code: .hdrRueckfall, Meldung("hdr_rueckfall", ["hdr": .text(besser.rawValue), "als": .text(passend.rawValue)])))
                }
            } else {
                p.gruende.append(.init(code: .hdr, Meldung("hdr_nicht_darstellbar", ["hdr": .text(hdr.map(\.rawValue).joined(separator: "/"))])))
            }
        }
        if let max = f.maxBitrate, let b = t.bitrate, b > max {
            p.gruende.append(.init(code: .bitrate, Meldung("bitrate_zu_hoch", ["mbit": .ganz(Int(b / 1_000_000)), "max_mbit": .ganz(Int(max / 1_000_000))])))
        }
        let kannTon = (f.audio + (f.audioDurchreichen ?? [])).filter { !remux || hlsAudio.contains($0) }
        // Begleitton (Auftrag Server 70): Spuren ab 20001 aus der Tondatei ersetzen ihre Quellspur, wenn der Client diese
        // nicht voll kann (gar nicht, nur im Remux nicht oder nach `audio_eingeschraenkt` nur eingeschraenkt)
        let eingeschraenkt = f.audioEingeschraenkt ?? []
        let begleit = Dictionary(t.audio.filter { $0.dateiId != nil }.compactMap { b in b.abgeleitetVon.map { ($0, b) } }, uniquingKeysWith: { a, _ in a })
        func voll(_ s: AudioSpur) -> Bool {
            kannTon.contains(s.codec) && (!remux || hlsTon(s, t.container) == s.codec) && !eingeschraenkt.contains(s.codec)
        }
        for s in t.audio where s.dateiId == nil {
            let spurWerte: [String: JSONWert] = ["spur": .ganz(s.spur), "codec": .text(s.codec.rawValue), "sprache": .text(s.sprache ?? "?")]
            if let b = begleit[s.spur], let id = b.dateiId, kannTon.contains(b.codec), !voll(s) {
                // im Remux ist sie eine Rendition der Master-Playlist, sonst kommt sie per Range aus der Tondatei
                p.audio.append(.init(spur: b.spur, codec: b.codec, sprache: b.sprache, ueberKern: false, dateiId: remux ? nil : id,
                                     url: remux ? nil : "/api/\(Produkt.apiVersion)/dateien/\(id)/stream"))
            } else if kannTon.contains(s.codec), !remux || hlsTon(s, t.container) == s.codec {
                p.audio.append(.init(spur: s.spur, codec: s.codec, sprache: s.sprache, ueberKern: false))
                if eingeschraenkt.contains(s.codec) {
                    p.einschraenkungen.append(.init(code: .audioCodec, Meldung("ton_eingeschraenkt", spurWerte)))
                }
            } else if let k = s.kern, kannTon.contains(k), !remux || hlsTon(s, t.container) == k {
                p.audio.append(.init(spur: s.spur, codec: k, sprache: s.sprache, ueberKern: true))
                p.einschraenkungen.append(.init(code: .audioNurKern, Meldung("ton_nur_kern", spurWerte.merging(["kern": .text(k.rawValue)]) { a, _ in a })))
            } else {
                p.einschraenkungen.append(.init(code: .audioCodec, Meldung("ton_nicht_abspielbar", spurWerte)))
            }
        }
        if remux {
            // Sprachen, die im HLS ganz fehlen, weil sie nur Spuren tragen, die HLS nicht kennt (DTS, DTS-HD, LPCM, TrueHD
            // ohne Kern): je Sprache einmal nennen (Auftrag Server 69, Vorgabe 2). Umrechnen waere ein eigener Schritt.
            let geliefert = Set(p.audio.compactMap { $0.sprache.flatMap(Sprachcode.normalisiere) })
            var genannt = Set<String>()
            for s in t.audio where s.dateiId == nil {
                guard let roh = s.sprache, let sprache = Sprachcode.normalisiere(roh), !geliefert.contains(sprache),
                      genannt.insert(sprache).inserted else { continue }
                let codecs = Set(t.audio.filter { $0.sprache.flatMap(Sprachcode.normalisiere) == sprache }.map(\.codec.rawValue)).sorted()
                p.einschraenkungen.append(.init(code: .audioCodec, Meldung("ton_fehlt_hls", ["sprache": .text(roh),
                                                                                             "codecs": .liste(codecs.map { .text($0) })])))
            }
        }
        if !t.audio.isEmpty, p.audio.isEmpty {
            p.nurTon = p.gruende.isEmpty
            p.gruende.append(.init(code: .audioCodec, Meldung("kein_ton_abspielbar", ["codecs": .liste(Set(t.audio.map(\.codec.rawValue)).sorted().map { .text($0) })])))
        }
        let gewuenscht = sprachen.compactMap(Sprachcode.normalisiere)
        p.sprachTreffer = gewuenscht.isEmpty || p.audio.contains { a in a.sprache.flatMap(Sprachcode.normalisiere).map { gewuenscht.contains($0) } ?? false }
        if !p.sprachTreffer, !p.audio.isEmpty {
            p.einschraenkungen.append(.init(code: .sprache, Meldung("keine_wunschsprache", ["sprachen": .liste(sprachen.map { .text($0) })])))
        }
        if remux {
            // Das Remux nimmt Textuntertitel als WebVTT mit (R4), Bilduntertitel nicht.
            p.untertitel = t.untertitel.filter { HLS.textFormate.contains($0.format) }
                .map { angebot($0, weg: .webvtt) }
            // Untertiteldateien neben dem Film stehen als s<n> in derselben Gruppe (Server-Sitzung 39)
            p.untertitel += dateien.map { angebot($0, weg: .webvtt) }
            let ohne = t.untertitel.filter { !HLS.textFormate.contains($0.format) }
            if !ohne.isEmpty {
                p.einschraenkungen.append(.init(code: .untertitel, Meldung("untertitel_nicht_im_remux", ["anzahl": .ganz(ohne.count)])))
            }
        } else {
            // Was der Client nicht selbst kann, geht als WebVTT ueber /untertitel/{spur}, wenn er WebVTT kann
            let kannUT = f.untertitel ?? []
            let alsVTT = { (u: UntertitelSpur) in
                !kannUT.contains(u.format) && kannUT.contains(.webvtt) && Untertitel.angeboten(u.format, container: t.container).contains(.webvtt)
            }
            p.untertitel = t.untertitel.filter { kannUT.contains($0.format) || alsVTT($0) }
                .map { angebot($0, weg: kannUT.contains($0.format) ? .eingebettet : .webvtt) }
            // Untertiteldateien (Server-Sitzung 40): als WebVTT, sonst im Original, wenn der Client das Format kann
            let dateiWeg = { (u: UntertitelSpur) -> UntertitelWeg? in kannUT.contains(.webvtt) ? .webvtt : kannUT.contains(u.format) ? .datei : nil }
            p.untertitel += dateien.compactMap { u in dateiWeg(u).map { angebot(u, weg: $0) } }
            // Dateien, die der Client nicht kann, fehlen nur im Angebot: keine Einschraenkung, sonst wuerde eine
            // Untertiteldatei neben dem Film die Eignung und damit die Reihenfolge der Angebote aendern
            let ohne = t.untertitel.filter { !kannUT.contains($0.format) && !alsVTT($0) }
            if !ohne.isEmpty {
                p.einschraenkungen.append(.init(code: .untertitel, Meldung("untertitel_nicht_darstellbar", [
                    "anzahl": .ganz(ohne.count), "formate": .liste(Set(ohne.map(\.format.rawValue)).sorted().map { .text($0) })])))
            }
        }
        return p
    }

    /// Spur im Angebot; `erzwungen`, `sdh` und `datei` nur, wenn gesetzt.
    static func angebot(_ u: UntertitelSpur, weg: UntertitelWeg) -> Angebot.Untertitel {
        Angebot.Untertitel(spur: u.spur, sprache: u.sprache, weg: weg, erzwungen: u.erzwungen == true ? true : nil,
                           sdh: u.sdh == true ? true : nil, datei: u.datei)
    }

    static func zahl(_ d: Double) -> String {
        d.rounded() == d ? String(Int(d)) : String((d * 1000).rounded() / 1000)
    }

    /// Bewertet eine Fassung. `hls`: der Server kann diese Datei als HLS umpacken; `hlsOhneTon`: er
    /// koennte es, wenn der Ton passte (dann zaehlt die Fassung als `nurTon`, wenn nur der Ton fehlt).
    /// `innen`: innere Datei oder Titelstrom, wenn die Fassung in einem Abbild liegt (AbbildClip).
    static func bewerte(_ d: Datei, _ f: Faehigkeiten, sprachen: [String],
                        hls: Bool = false, hlsOhneTon: Bool = false, innen: AbbildClip.Innen? = nil,
                        untertitelDateien: [UntertitelSpur] = []) -> Bewertung {
        let t = d.technik
        let ort = d.speicherorte.first { $0.erreichbar }
        // Innere Datei oder Remux nur, wenn der Container nicht passt (nie, um einer Regel auszuweichen).
        let abbild = innen.map { !f.container.contains(t.container) && f.container.contains($0.container) } ?? false
        let remux = !abbild && hls && !f.container.contains(t.container) && f.container.contains(.hls)
        let container = remux ? Container.hls : abbild ? innen!.container : t.container
        let regeln = f.regeln ?? []
        let (g, feldRegel) = anwenden(regeln, f, container: container, video: t.video)
        let ohne = pruefe(d, f, container: container, remux: remux, sprachen: sprachen, dateien: untertitelDateien)
        var mit = regeln.isEmpty ? ohne : pruefe(d, g, container: container, remux: remux, sprachen: sprachen, dateien: untertitelDateien)
        // Gruende, die erst durch eine Regel entstehen, bekommen ihren Index und deren Hinweis.
        func markiere(_ liste: inout [Grund], _ vorher: [Grund]) {
            for i in liste.indices where !vorher.contains(liste[i]) {
                guard let fe = feld(liste[i].code), let r = feldRegel[fe] else { continue }
                liste[i].regel = r
                if let h = regeln[r].hinweis, !h.isEmpty { liste[i].text += " (\(h))" }
            }
        }
        markiere(&mit.gruende, ohne.gruende)
        markiere(&mit.einschraenkungen, ohne.einschraenkungen)
        var gruende = mit.gruende
        if ort == nil { gruende.insert(.init(code: .quelleOffline, Meldung("kein_speicherort")), at: 0) }
        guard gruende.isEmpty, let ort else {
            var nurTon = mit.nurTon && ort != nil
            // Nur DTS, DTS-HD oder LPCM: das Remux scheitert allein am Ton
            if !nurTon, ort != nil, !remux, !abbild, !hls, hlsOhneTon, f.container.contains(.hls), !f.container.contains(t.container) {
                nurTon = pruefe(d, f, container: .hls, remux: true, sprachen: sprachen).nurTon
            }
            return Bewertung(angebot: nil, gruende: gruende, einschraenkungen: [], nurTon: nurTon, sprachTreffer: mit.sprachTreffer)
        }
        let art: AngebotArt = remux ? .remux : abbild ? .abbildInhalt : d.rolle == .umwandlung ? .umwandlung : .original
        let pfad = remux ? "hls/master.m3u8" : abbild ? innen!.pfad : "stream"
        let e = mit.einschraenkungen
        let a = Angebot(rang: 0, art: art, dateiId: d.id, speicherortId: ort.id,
                        url: "/api/\(Produkt.apiVersion)/dateien/\(d.id)/\(pfad)", protokoll: remux ? .hls : .range,
                        container: container, videoCodec: t.video?.codec, hdrEffektiv: mit.hdrEffektiv, audio: mit.audio,
                        untertitel: mit.untertitel, bitrate: t.bitrate, eignung: e.isEmpty ? .voll : .eingeschraenkt,
                        einschraenkungen: e.isEmpty ? nil : e, playlist: t.playlist?.nummer)
        return Bewertung(angebot: a, gruende: [], einschraenkungen: e, nurTon: false, sprachTreffer: mit.sprachTreffer)
    }

    // MARK: Antwort

    /// Reihenfolge: bei `bildrate_glaettung: vorab` die passende geglaettete Fassung zuerst; dann voll
    /// vor eingeschraenkt, Sprache getroffen, Original vor Remux vor Umwandlung, Reihenfolge der Fassungen.
    ///
    /// - `hls`: Dateien, die der Server als HLS umpacken kann.
    /// - `zugang`: kurzlebiger Zugang je Datei-ID fuer `url` (nil: ohne).
    /// - `untertitelDateien`: Untertiteldateien neben der Fassung als Spuren ab 10001 (Untertiteldateien.spuren).
    /// - `bildrate`: Wunsch aus der Anfrage; ohne gilt bei `vorab` `bildrate_max`.
    static func antwort(titelId: String, fassungen: [Datei], _ f: Faehigkeiten, sprachen: [String], bildrate: Double? = nil,
                        hls: (Datei) -> Bool = { _ in false }, hlsOhneTon: (Datei) -> Bool = { _ in false },
                        innen: (Datei) -> AbbildClip.Innen? = { _ in nil },
                        zugang: (String) -> String? = { _ in nil },
                        untertitelDateien: (Datei) -> [UntertitelSpur] = { _ in [] }) -> AushandelnAntwort {
        var b = fassungen.map { bewerte($0, f, sprachen: sprachen, hls: hls($0), hlsOhneTon: hlsOhneTon($0), innen: innen($0),
                                        untertitelDateien: untertitelDateien($0)) }
        // Blu-ray in einem Abbild (`hls_abbild`, Auftrag Server 69): neben der inneren Datei bzw. dem Titelstrom auch das
        // HLS-Remux anbieten, wenn der Client HLS kann. Dann waehlt er selbst (oder per Regel), ob er das Abbild mit
        // eigener Engine oder ueber den System-Player abspielt; die innere Datei bleibt davor (Rang wie bisher).
        var zusatz: [Int: Bewertung] = [:]
        for n in fassungen.indices where innen(fassungen[n]) != nil && hls(fassungen[n]) && b[n].angebot?.art != .remux {
            let r = bewerte(fassungen[n], f, sprachen: sprachen, hls: true, untertitelDateien: untertitelDateien(fassungen[n]))
            if r.angebot?.art == .remux { zusatz[n] = r }
        }

        // Geglaettete Fassungen: vom Umwandler, mit hoeherer Bildrate als ihr Original.
        func rate(_ d: Datei) -> Double? { d.technik.video?.bildrate }
        func original(_ d: Datei) -> Datei? { d.abgeleitetVon.flatMap { id in fassungen.first { $0.id == id } } }
        let geglaettet = fassungen.indices.filter { i in
            let d = fassungen[i]
            guard d.herkunft == .umwandler || d.rolle == .umwandlung, let r = rate(d), let o = original(d).flatMap(rate) else { return false }
            return r > o + 0.5
        }
        // Dolby Vision gibt es nur im Original (der Umwandler schreibt HEVC ohne RPU).
        for i in geglaettet where b[i].angebot != nil {
            guard let o = original(fassungen[i]), let hdr = o.technik.video?.hdr else { continue }
            let dv = hdr.filter { [.dv5, .dv7, .dv8].contains($0) && (f.hdr ?? []).contains($0) }
            guard !dv.isEmpty else { continue }
            let e = Grund(code: .hdrRueckfall, Meldung("dv_nur_im_original"))
            b[i].einschraenkungen.append(e)
            b[i].angebot!.einschraenkungen = b[i].einschraenkungen
            b[i].angebot!.eignung = .eingeschraenkt
        }
        let glaettung = f.bildrateGlaettung ?? .keine
        let wunsch = bildrate ?? f.bildrateMax
        var vorn: Int?
        if glaettung == .vorab, let wunsch {
            vorn = geglaettet.filter { b[$0].angebot != nil && (rate(fassungen[$0]) ?? .infinity) <= wunsch + 0.01 }
                .min { abs(rate(fassungen[$0])! - wunsch) < abs(rate(fassungen[$1])! - wunsch) }
        }

        func artRang(_ a: AngebotArt) -> Int { a == .original ? 0 : a == .abbildInhalt ? 1 : a == .remux ? 2 : 3 }
        // Je Eintrag die Fassung und ihre Bewertung; ein Abbild kann zwei haben (innere Datei und Remux)
        let eintraege: [(n: Int, b: Bewertung)] = b.indices.flatMap { n in
            [(n, b[n])] + (zusatz[n].map { [(n, $0)] } ?? [])
        }.filter { $0.b.angebot != nil }
        let reihe = eintraege.sorted { x, y in
            let a = x.b.angebot!, c = y.b.angebot!
            let k1 = (x.n == vorn ? 0 : 1, a.eignung == .voll ? 0 : 1, x.b.sprachTreffer ? 0 : 1, artRang(a.art), x.n)
            let k2 = (y.n == vorn ? 0 : 1, c.eignung == .voll ? 0 : 1, y.b.sprachTreffer ? 0 : 1, artRang(c.art), y.n)
            return k1 < k2
        }
        let angebote = reihe.enumerated().map { (i, e) -> Angebot in
            let n = e.n
            var a = e.b.angebot!
            a.rang = i + 1
            var abfrage: [String] = []
            if let z = zugang(a.dateiId) { abfrage.append("zugang=\(z)") }
            // Begleitton per Range: eigene URL mit eigenem Zugang
            if var liste = a.audio {
                for k in liste.indices where liste[k].url != nil {
                    if let id = liste[k].dateiId, let z = zugang(id) { liste[k].url! += "?zugang=\(z)" }
                }
                a.audio = liste
            }
            // Mehrere Speicherorte (Hardlinks, Links): genau den nennen, den `speicherort_id` meint
            if a.protokoll == .range, let o = a.speicherortId, (fassungen[n].speicherorte.count) > 1 { abfrage.append("speicherort=\(o)") }
            // Bei HLS waehlt der Player die Tonspur aus der Master-Playlist: Wunschsprachen mitgeben (R5)
            let s = sprachen.filter { !$0.isEmpty && $0.utf8.allSatisfy { $0 < 0x80 && $0 != 0x26 && $0 != 0x3D && $0 != 0x23 && $0 > 0x20 } }
            if a.protokoll == .hls, !s.isEmpty { abfrage.append("sprachen=" + s.joined(separator: ",")) }
            if !abfrage.isEmpty { a.url += "?" + abfrage.joined(separator: "&") }
            return a
        }
        let abgelehnt = fassungen.indices.filter { b[$0].angebot == nil && zusatz[$0]?.angebot == nil }
        let ablehnungen = abgelehnt.map { AushandelnAntwort.Ablehnung(dateiId: fassungen[$0].id, gruende: b[$0].gruende) }

        var vorschlag: AushandelnAntwort.Vorschlag?
        let tonZiel = tonZiele.first { f.audio.contains($0) }
        let keinVolles = !angebote.contains { $0.eignung == .voll }
        let erstesOriginal = fassungen.indices.first { fassungen[$0].rolle == .original }
        // DVD mit MPEG-2 auf einem Client ohne MPEG-2 (Apple TV): Video umwandeln lassen
        let dvdOriginal = fassungen.indices.first { n in
            fassungen[n].rolle == .original && [.iso, .img].contains(fassungen[n].technik.container) && fassungen[n].technik.video?.codec == .mpeg2
                && b[n].gruende.contains { $0.code == .videoCodec }
        }
        if angebote.isEmpty, let o = dvdOriginal, f.video.contains(.h264) {
            vorschlag = .init(aktion: .umwandlungAnfordern,
                              Meldung("vorschlag_video_umwandeln", ["datei_id": .text(fassungen[o].id), "codec": .text(VideoCodec.h264.rawValue)]),
                              auftrag: AuftragAnlage(art: .videoUmwandeln, dateiId: fassungen[o].id, ziel: Umwandlungsziel(container: .mkv, video: .h264)))
        } else if keinVolles, let tonZiel,
           let o = fassungen.indices.first(where: { fassungen[$0].rolle == .original && (b[$0].nurTon || tonFehlt(b[$0])) }) {
            vorschlag = .init(aktion: .umwandlungAnfordern,
                              Meldung("vorschlag_ton_umwandeln", ["datei_id": .text(fassungen[o].id), "codec": .text(tonZiel.rawValue)]),
                              auftrag: AuftragAnlage(art: .tonUmwandeln, dateiId: fassungen[o].id, ziel: Umwandlungsziel(audio: tonZiel)))
        } else if angebote.isEmpty, !fassungen.isEmpty, b.allSatisfy({ $0.gruende.contains { $0.code == .quelleOffline } }) {
            vorschlag = .init(aktion: .quellePruefen, Meldung("vorschlag_quelle_pruefen"))
        } else if glaettung == .vorab, vorn == nil, let wunsch, let o = erstesOriginal,
                  let r = rate(fassungen[o]), r + 0.5 < wunsch {
            // Bei `vorab` ohne geglaettete Fassung: Auftrag `glaetten` vorschlagen, auch wenn es Angebote gibt.
            vorschlag = .init(aktion: glaettenVorschlag,
                              Meldung("vorschlag_glaetten", ["bildrate": .zahl(wunsch), "datei_id": .text(fassungen[o].id)]),
                              auftrag: AuftragAnlage(art: .glaetten, dateiId: fassungen[o].id, parameter: ["bildrate": .zahl(wunsch)]))
        }
        return AushandelnAntwort(titelId: titelId, angebote: angebote, abgelehnt: ablehnungen, vorschlag: vorschlag)
    }

    /// Angebot ist nur wegen nicht abspielbarer Tonspuren eingeschraenkt.
    private static func tonFehlt(_ b: Bewertung) -> Bool {
        b.einschraenkungen.contains { $0.code == .audioCodec }
    }
}

extension Grund {
    init(_ code: Grundcode, _ text: String) { self.init(code: code, text: text) }
}
