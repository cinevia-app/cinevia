import FilmhortProtokoll
import Foundation

/// S41 (`abbild_inhalt`) und S42 (Geraet nach dem letzten Token), protokoll/konformitaet.md 3.4.
extension Pruefung {
    /// Wie viele Titel S41 nach einem Abbild durchsieht.
    static let abbildSuche = 100
    /// DVDs, deren Titelstrom S41 im Aushandeln abruft (Server-Sitzung 28: vorher eine).
    static let dvdsImAushandeln = 3

    /// Profil ohne `iso`/`img`, mit M2TS: ein Abbild kann nur als innere Datei kommen.
    static let profilOhneAbbild = """
    {"container": ["mkv", "mp4", "m2ts", "mpeg_ps"], "video": ["h264", "hevc", "mpeg2", "vc1"], "hdr": ["sdr", "hdr10", "hlg"],
     "audio": ["aac", "ac3", "eac3", "dts", "dtshd", "truehd", "pcm", "flac"], "untertitel": ["pgs", "srt", "webvtt"],
     "max_bitrate": 200000000, "max_aufloesung": {"breite": 3840, "hoehe": 2160}}
    """

    /// Woran S41 dasselbe Abbild erkennt: Quelle und Pfad des ersten Speicherorts, ohne einen die Fassung selbst.
    static func abbildOrt(_ d: Datei) -> String { d.speicherorte.first.map { "\($0.quelleId)/\($0.pfad)" } ?? d.id }

    static func bluray(_ d: Datei) -> Bool { d.technik.playlist?.name.lowercased().hasSuffix(".mpls") == true }

    /// Pfad unter der Basis-URL fuer eine `url` aus einem Angebot (`/api/v1/...`).
    func unterBasis(_ url: String) -> String {
        let p = klient.basis.path
        return !p.isEmpty && url.hasPrefix(p) ? String(url.dropFirst(p.count)) : url
    }

    func s41() async throws {
        let t = try token()
        guard k.auskunft?.erweiterungen.contains(.abbildInhalt) == true else {
            throw Ueberspringen(grund: "Server nennt die Erweiterung abbild_inhalt nicht")
        }
        // Abbild-Fassungen suchen (Blu-ray zuerst)
        var abbilder: [(titel: String, datei: Datei)] = []
        for x in try await alleTitel().prefix(Self.abbildSuche) {
            let a = try await klient.anfrage("GET", "/titel/\(x.id)", token: t)
            guard a.status == 200, let v = try? Protokoll.decoder.decode(Titel.self, from: a.daten) else { continue }
            // jedes Abbild einmal: die Folgen einer Disc sind eigene Fassungen an derselben Datei (am Pi fuellten 12
            // Folgen aus drei Abbildern die Stichprobe, und S45 fand kein passendes mehr; Lauf 63)
            for d in v.fassungen where [.iso, .img].contains(d.technik.container) {
                let ort = Self.abbildOrt(d)
                if !abbilder.contains(where: { Self.abbildOrt($0.datei) == ort }) { abbilder.append((v.id, d)) }
            }
            if abbilder.filter({ Self.bluray($0.datei) }).count >= 8, abbilder.contains(where: { !Self.bluray($0.datei) }) { break }
        }
        // Blu-rays zuerst (innere M2TS oder Titelstrom), dann DVDs (Titelstrom MPEG-PS)
        abbilder = abbilder.filter { Self.bluray($0.datei) } + abbilder.filter { !Self.bluray($0.datei) }
        k.abbilder = abbilder
        guard let erstes = abbilder.first else {
            throw Ueberspringen(grund: "kein .iso/.img unter den ersten \(Self.abbildSuche) Titeln")
        }

        // Ordnerliste: Wurzel und ein Unterordner
        let id = erstes.datei.id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? erstes.datei.id
        let w = try await klient.anfrage("GET", "/dateien/\(id)/inhalt/", token: t)
        if pruefe(w.status == 200, "GET /dateien/\(erstes.datei.id)/inhalt/: Status \(w.status) statt 200 (AbbildOrdner)") {
            json(w, "GET /dateien/{id}/inhalt/")
            let o = try dekodiere(AbbildOrdner.self, w, "AbbildOrdner (Wurzel)")
            pruefe(o.pfad.isEmpty, "Wurzel: pfad \"\(o.pfad)\" statt leer")
            let ordner = o.eintraege.first { $0.verzeichnis && ["BDMV", "VIDEO_TS"].contains($0.name.uppercased()) }
            if pruefe(ordner != nil, "Wurzel ohne BDMV oder VIDEO_TS: \(o.eintraege.map(\.name))"), let ordner {
                let u = try await klient.anfrage("GET", "/dateien/\(id)/inhalt/\(ordner.name)%2F", token: t)
                if pruefe(u.status == 200, "GET /inhalt/\(ordner.name)%2F: Status \(u.status) statt 200") {
                    let p = try dekodiere(AbbildOrdner.self, u, "AbbildOrdner (\(ordner.name))")
                    pruefe(p.pfad == ordner.name + "/", "pfad \"\(p.pfad)\" statt \"\(ordner.name)/\"")
                    pruefe(p.eintraege.allSatisfy { $0.verzeichnis == ($0.groesse == nil) }, "groesse genau bei Dateien")
                    pruefe(p.eintraege.map(\.name) == p.eintraege.map(\.name).sorted(), "Eintraege nicht nach Namen sortiert")
                }
            }
        }

        // Aushandeln ohne iso/img: jedes Angebot fuer ein Abbild ist abbild_inhalt (innere M2TS oder Titelstrom)
        var gefunden = 0, dvds = 0, stroeme = 0
        for (titel, d) in abbilder {
            let bd = Self.bluray(d)
            // Bis zu drei DVDs: auch Titel mit Winkeln oder verschachtelten Zellen liefern einen Titelstrom
            if !bd, dvds >= Self.dvdsImAushandeln { continue }
            let (_, antwort) = try await handle(titel, Self.profilOhneAbbild)
            guard let antwort else { continue }
            for x in antwort.angebote where x.dateiId == d.id {
                let wo = "Angebot \(x.rang) fuer \(d.id)"
                guard pruefe(x.art == .abbildInhalt, "\(wo): art \(x.art.rawValue) statt abbild_inhalt (Client kann kein iso/img)") else { continue }
                let soll: Container = bd ? .m2ts : .mpegPs
                pruefe(x.container == soll && x.protokoll == .range, "\(wo): container \(x.container?.rawValue ?? "-") statt \(soll.rawValue), protokoll \(x.protokoll.rawValue)")
                let titelstrom = x.url.contains("/titelstrom")
                pruefe(x.url.contains("/inhalt/") || titelstrom, "\(wo): url \(x.url) zeigt weder auf /inhalt/ noch auf /titelstrom")
                if titelstrom { stroeme += 1 }
                let r = try await klient.anfrage("GET", unterBasis(x.url), kopf: ["Range": "bytes=0-1919"], token: t)
                if pruefe(r.status == 206, "\(wo): GET \(x.url) mit Range: Status \(r.status) statt 206") {
                    let b = [UInt8](r.daten)
                    if bd {
                        // M2TS: 192-Byte-Pakete, Sync-Byte 0x47 nach dem 4-Byte-Zeitstempel
                        pruefe(b.count == 1920 && stride(from: 4, to: b.count, by: 192).allSatisfy { b[$0] == 0x47 },
                               "\(wo): Strom beginnt nicht mit M2TS-Paketen (0x47 alle 192 Bytes)")
                    } else {
                        // MPEG-PS: Pack-Kopf 00 00 01 BA am Anfang
                        pruefe(b.count == 1920 && b.prefix(4) == [0, 0, 1, 0xBA], "\(wo): Titelstrom beginnt nicht mit einem MPEG-PS-Pack (00 00 01 BA)")
                    }
                }
                gefunden += 1
                if !bd { dvds += 1 }
            }
            if gefunden >= 3 && dvds >= Self.dvdsImAushandeln { break }
        }
        if gefunden == 0 {
            k.hinweise.append("S41: kein Angebot abbild_inhalt fuer \(abbilder.count) Abbild(er).")
        } else {
            k.hinweise.append("S41: \(gefunden) Angebot(e) abbild_inhalt, davon \(stroeme) als Titelstrom und \(dvds) fuer DVD.")
        }
    }

    /// Profil nur mit HLS (wie AVPlayer ohne Abbilder): Blu-ray-Fassungen mit H.264/HEVC kommen als `remux`.
    static let profilNurHLS = """
    {"container": ["hls", "mp4"], "video": ["h264", "hevc"], "hdr": ["sdr", "hdr10", "hlg"],
     "audio": ["aac", "ac3", "eac3"], "untertitel": ["webvtt"],
     "max_bitrate": 200000000, "max_aufloesung": {"breite": 3840, "hoehe": 2160}}
    """

    /// Engine-Client mit M2TS und HLS (wie die App): mit `hls_abbild` kommt dieselbe Blu-ray als `abbild_inhalt` und `remux`.
    static let profilM2TSundHLS = """
    {"container": ["mkv", "mp4", "m2ts", "hls"], "video": ["h264", "hevc"], "hdr": ["sdr", "hdr10", "hlg"],
     "audio": ["aac", "ac3", "eac3"], "untertitel": ["pgs", "webvtt"],
     "max_bitrate": 200000000, "max_aufloesung": {"breite": 3840, "hoehe": 2160}}
    """

    /// Wie viele Blu-ray-Abbilder S45 hoechstens versucht.
    static let hlsKandidaten = 4

    /// Blu-ray mit H.264/HEVC und Ton, den ein HLS-Client nimmt (AC-3, E-AC-3, AAC oder AC-3-Kern).
    static func hlsTauglich(_ d: Datei) -> Bool {
        bluray(d) && [.h264, .hevc].contains(d.technik.video?.codec ?? .vc1)
            && d.technik.audio.contains { [.ac3, .eac3, .aac].contains($0.codec) || $0.kern == .ac3 }
    }

    /// S45: HLS aus einem Blu-ray-Abbild (Master, Video-Playlist, Init und erstes Segment).
    func s45() async throws {
        let t = try token()
        guard k.auskunft?.erweiterungen.contains(.hlsRemux) == true else { throw Ueberspringen(grund: "Server nennt hls_remux nicht") }
        var kandidaten = k.abbilder.filter { Self.hlsTauglich($0.datei) }
        // Unter den Abbildern aus S41 (erste 100 Titel) keins: in der Stichprobe suchen (seit Server-Sitzung 72; am Pi
        // standen in Lauf 64 vorn nur Abbilder mit VC-1 oder ohne AC-3-Ton)
        var gesucht = 0
        if kandidaten.isEmpty {
            let schon = Set(k.abbilder.map(\.titel))
            for x in try await stichprobe() where !schon.contains(x.id) {
                if kandidaten.count >= Self.hlsKandidaten { break }
                gesucht += 1
                let a = try await klient.anfrage("GET", "/titel/\(x.id)", token: t)
                guard a.status == 200, let v = try? Protokoll.decoder.decode(Titel.self, from: a.daten) else { continue }
                for d in v.fassungen where [.iso, .img].contains(d.technik.container) && Self.hlsTauglich(d) {
                    if !kandidaten.contains(where: { Self.abbildOrt($0.datei) == Self.abbildOrt(d) }) { kandidaten.append((v.id, d)) }
                }
            }
            if !kandidaten.isEmpty { k.hinweise.append("S45: Kandidaten aus der Stichprobe (\(gesucht) Titel gelesen), nicht aus S41.") }
        }
        guard !kandidaten.isEmpty else {
            throw Ueberspringen(grund: "kein Blu-ray-Abbild mit H.264/HEVC und AC-3/E-AC-3/AAC (S41 und \(gesucht) Titel der Stichprobe)")
        }
        var geprueft = 0
        for (titel, d) in kandidaten.prefix(Self.hlsKandidaten) where geprueft < 2 {
            let (_, antwort) = try await handle(titel, Self.profilNurHLS)
            guard let x = antwort?.angebote.first(where: { $0.dateiId == d.id }) else { continue }
            let wo = "Angebot fuer \(d.id)"
            guard pruefe(x.art == .remux && x.protokoll == .hls, "\(wo): art \(x.art.rawValue), protokoll \(x.protokoll.rawValue) statt remux/hls") else { continue }
            let m = try await klient.anfrage("GET", unterBasis(x.url), token: t)
            guard pruefe(m.status == 200, "\(wo): GET \(x.url): Status \(m.status) statt 200") else { continue }
            let master = String(decoding: m.daten, as: UTF8.self)
            pruefe(master.hasPrefix("#EXTM3U") && master.contains("#EXT-X-STREAM-INF"), "\(wo): master.m3u8 ohne #EXT-X-STREAM-INF")
            let basis = unterBasis(x.url).split(separator: "?").first.map { String($0.dropLast("master.m3u8".count)) } ?? ""
            let v = try await klient.anfrage("GET", basis + "v.m3u8", token: t)
            guard pruefe(v.status == 200, "\(wo): v.m3u8: Status \(v.status)") else { continue }
            let liste = String(decoding: v.daten, as: UTF8.self)
            let dauern = liste.split(separator: "\n").filter { $0.hasPrefix("#EXTINF:") }.compactMap { Double($0.dropFirst(8).split(separator: ",").first ?? "") }
            let summe = dauern.reduce(0, +)
            if let soll = d.technik.dauer {
                pruefe(abs(summe - soll) < 1, "\(wo): Summe EXTINF \(summe) s statt der Dauer \(soll) s")
            }
            let i = try await klient.anfrage("GET", basis + "v-init.mp4", token: t)
            pruefe(i.status == 200 && [UInt8](i.daten.prefix(8)).suffix(4) == Array("ftyp".utf8), "\(wo): v-init.mp4 ohne ftyp")
            let s = try await klient.anfrage("GET", basis + "v-1.m4s", token: t)
            pruefe(s.status == 200 && [UInt8](s.daten).count > 1000 && [UInt8](s.daten.prefix(8)).suffix(4) == Array("moof".utf8),
                   "\(wo): v-1.m4s: Status \(s.status), beginnt nicht mit moof")
            geprueft += 1
            k.hinweise.append("S45: \(d.id) als HLS, \(dauern.count) Segmente, \(Int(summe)) s.")
            // hls_abbild (Server-Sitzung 75, Auftrag 69): mit M2TS und HLS beide Angebote (Reihenfolge nach Eignung)
            if k.auskunft?.erweiterungen.contains(.hlsAbbild) == true, let beide = try await handle(titel, Self.profilM2TSundHLS).1 {
                let arten = beide.angebote.filter { $0.dateiId == d.id }.map(\.art)
                pruefe(arten.count == 2 && Set(arten) == [.abbildInhalt, .remux], "\(wo) mit m2ts und hls (hls_abbild): Angebote \(arten.map(\.rawValue)) statt abbild_inhalt und remux")
            }
        }
        if geprueft == 0 { k.hinweise.append("S45: kein Angebot remux fuer \(kandidaten.count) Blu-ray-Abbild(er).") }
    }

    /// Nach dem Widerruf des letzten Tokens bleibt das Geraet `entkoppelt`, `DELETE /geraete/{id}`
    /// entfernt es. Laeuft zuletzt: danach hat das Geraet aus dem Pairing kein Token mehr.
    func s42() async throws {
        let e = try geraeteToken()
        guard beobachterGetrennt, let t = k.token else {
            throw Ueberspringen(grund: "ohne eigenes --token laesst sich das Geraet nach dem Widerruf nicht mehr lesen")
        }
        let w = try await klient.anfrage("DELETE", "/tokens/\(e.tokenId)", token: e.token)
        guard pruefe(w.status == 204 || w.status == 200, "DELETE /tokens/\(e.tokenId) mit dem eigenen Token: Status \(w.status) statt 204") else { return }
        k.pairingWiderrufen = true
        let a = try await klient.anfrage("GET", "/geraete/\(e.geraetId)", token: t)
        guard pruefe(a.status == 200, "GET /geraete/\(e.geraetId) nach dem Widerruf: Status \(a.status) statt 200 (Geraet bleibt stehen)") else { return }
        let g = try dekodiere(Geraet.self, a, "GET /geraete/{id}")
        pruefe(g.status == .entkoppelt, "status \(g.status?.rawValue ?? "fehlt") statt entkoppelt")
        pruefe(g.steuerbar != true, "entkoppeltes Geraet ist steuerbar")
        let l = try await klient.anfrage("GET", "/geraete", token: t)
        if l.status == 200, let liste = try? Protokoll.decoder.decode(Liste<Geraet>.self, from: l.daten) {
            pruefe(liste.eintraege.contains { $0.id == e.geraetId && $0.status == .entkoppelt }, "GET /geraete ohne das entkoppelte Geraet")
        }
        let d = try await klient.anfrage("DELETE", "/geraete/\(e.geraetId)", token: t)
        if d.status == 403 {
            k.hinweise.append("S42: Geraet \(e.geraetId) steht entkoppelt; --token darf es nicht entfernen (Recht verwalten fehlt), bitte am Server entfernen.")
            return
        }
        guard pruefe(d.status == 204 || d.status == 200, "DELETE /geraete/\(e.geraetId): Status \(d.status) statt 204") else { return }
        k.pairingEntfernt = true
        k.hinweise.append("S42: Geraet \(e.geraetId) aus dem Pairing dieser Pruefung entkoppelt und entfernt.")
        let n = try await klient.anfrage("GET", "/geraete/\(e.geraetId)", token: t)
        pruefe(n.status == 404, "GET /geraete/\(e.geraetId) nach DELETE: Status \(n.status) statt 404")
    }
}
