import FilmhortProtokoll
import Foundation

extension Pruefung {
    /// S71 (Server-Sitzung 39): Textuntertitel im HLS-Remux, wie Apple-Geraete sie erwarten. Eine Datei mit
    /// Textuntertiteln (`--datei`, eine MKV mit Textspur oder ein Film mit Untertiteldatei daneben): jede
    /// `EXT-X-MEDIA:TYPE=SUBTITLES` mit `GROUP-ID`, eindeutigem `NAME`, `URI`, `AUTOSELECT=YES`, `LANGUAGE` als BCP 47;
    /// jede `EXT-X-STREAM-INF` nennt die Gruppe; jede Untertitel-Playlist ohne `EXT-X-MAP` mit denselben `EXTINF`
    /// wie das Video und `.vtt`-Segmenten; Segmente (Anfang, Mitte, Ende) als `text/vtt` mit `WEBVTT`,
    /// `X-TIMESTAMP-MAP=MPEGTS:...`, Cues aufsteigend und jeder im Zeitraum des Segments. Nur lesend.
    func s71() async throws {
        // allein (`--nur S71`) ohne S01: Auskunft selbst lesen
        var auskunft = k.auskunft
        if auskunft == nil { auskunft = try dekodiere(ServerAuskunft.self, try await klient.anfrage("GET", "/server"), "GET /server") }
        guard auskunft?.erweiterungen.contains(.hlsRemux) == true else { throw Ueberspringen(grund: "Server nennt hls_remux nicht") }
        let t = try token()
        var kandidaten: [String] = einstellungen.datei.map { [$0] } ?? []
        var mitDatei: Set<String> = []
        var mkv: [String] = []
        if let quellen = try? dekodiere(Liste<Quelle>.self, try await klient.anfrage("GET", "/quellen", token: t), "GET /quellen").eintraege {
            for q in quellen where q.erreichbar {
                // Untertiteldateien und die Filme daneben (gleicher Ordner, Name des Films davor)
                let a = try await klient.anfrage("GET", "/quellen/\(q.id)/inhalt?limit=500", token: t)
                guard a.status == 200, let l = try? Protokoll.decoder.decode(Quelleninhalt.self, from: a.daten) else { continue }
                let videos = l.eintraege.filter { ($0.medienart == .video || $0.medienart == .abbild) && $0.verfuegbarGrund == nil && $0.dateiIds?.isEmpty == false }
                for u in l.eintraege where u.medienart == .untertitel && [".srt", ".ass", ".ssa", ".vtt"].contains(where: { u.pfad.lowercased().hasSuffix($0) }) {
                    for v in videos {
                        let basis = v.pfad.lastIndex(of: ".").map { String(v.pfad[..<$0]) } ?? v.pfad
                        if u.pfad.hasPrefix(basis + "."), let id = v.dateiIds?.first { mitDatei.insert(id) }
                    }
                }
                mkv += videos.filter { $0.pfad.lowercased().hasSuffix(".mkv") }.compactMap { $0.dateiIds?.first }
            }
        }
        kandidaten += mitDatei.sorted()
        // MKV mit Textspur: erst nachsehen (hoechstens 40), dann nehmen
        var gesehen = 0
        for id in mkv.prefix(40) where !kandidaten.contains(id) {
            let a = try await klient.anfrage("GET", "/dateien/\(id)/untertitel", token: t)
            gesehen += 1
            guard a.status == 200, let spuren = try? Protokoll.decoder.decode(Liste<UntertitelSpur>.self, from: a.daten).eintraege else { continue }
            if spuren.contains(where: { $0.angeboten == [.webvtt] }) { kandidaten.append(id); break }
        }
        var gefunden: (id: String, basis: String, master: String)?
        for id in kandidaten.prefix(20) {
            let basis = "/dateien/\(id)/hls/"
            let a = try await klient.anfrage("GET", basis + "master.m3u8", token: t)
            guard a.status == 200, a.text.contains("TYPE=SUBTITLES") else { continue }
            gefunden = (id, basis, a.text)
            break
        }
        guard let (id, basis, master) = gefunden else {
            throw Ueberspringen(grund: "keine Datei mit Textuntertiteln im HLS (\(mitDatei.count) mit Untertiteldatei, \(gesehen) MKV angesehen; --datei nennt eine)")
        }
        let zeilen = master.split(separator: "\n").map(String.init)
        let medien = zeilen.filter { $0.hasPrefix("#EXT-X-MEDIA:") }.map(Self.attribute).filter { $0["TYPE"] == "SUBTITLES" }
        let gruppen = Set(medien.compactMap { $0["GROUP-ID"] })
        pruefe(!medien.isEmpty && medien.allSatisfy { $0["GROUP-ID"] != nil && $0["NAME"] != nil && $0["URI"] != nil }, "\(id): SUBTITLES ohne GROUP-ID, NAME oder URI")
        for g in gruppen {
            let namen = medien.filter { $0["GROUP-ID"] == g }.compactMap { $0["NAME"] }
            pruefe(Set(namen).count == namen.count, "\(id): NAME in Gruppe \(g) doppelt: \(namen)")
        }
        for m in medien {
            pruefe(m["AUTOSELECT"] == "YES", "\(id): \(m["NAME"] ?? "?") ohne AUTOSELECT=YES")
            if let l = m["LANGUAGE"] { pruefe(Self.istBCP47(l), "\(id): LANGUAGE \(l) ist kein BCP-47-Tag") }
            if let f = m["FORCED"] { pruefe(f == "YES" || f == "NO", "\(id): FORCED=\(f)") }
            if m["DEFAULT"] == "YES" { pruefe(m["AUTOSELECT"] == "YES", "\(id): DEFAULT=YES ohne AUTOSELECT=YES") }
        }
        let varianten = zeilen.filter { $0.hasPrefix("#EXT-X-STREAM-INF:") }.map(Self.attribute)
        pruefe(!varianten.isEmpty && varianten.allSatisfy { $0["SUBTITLES"].map(gruppen.contains) == true }, "\(id): nicht jede EXT-X-STREAM-INF nennt die Untertitelgruppe")
        // Video-Playlist: die Segmentdauern sind die Vorlage
        guard let vUri = zeilen.first(where: { !$0.hasPrefix("#") && !$0.isEmpty }) else { throw Abbruch(grund: "\(id): keine Variante") }
        let v = try await klient.anfrage("GET", Self.aufloesen(basis, vUri), token: t)
        guard pruefe(v.status == 200, "\(id): \(vUri) Status \(v.status)") else { return }
        let vDauern = v.text.split(separator: "\n").filter { $0.hasPrefix("#EXTINF:") }
        var segmente = 0, cues = 0
        for m in medien {
            guard let uri = m["URI"] else { continue }
            let p = try await klient.anfrage("GET", Self.aufloesen(basis, uri), token: t)
            guard pruefe(p.status == 200, "\(id): \(uri) Status \(p.status)") else { continue }
            pruefe(p.inhaltstyp == "application/vnd.apple.mpegurl", "\(id): \(uri) als \(p.inhaltstyp)")
            let pz = p.text.split(separator: "\n").map(String.init)
            pruefe(!pz.contains { $0.hasPrefix("#EXT-X-MAP") }, "\(id): \(uri) mit EXT-X-MAP (WebVTT hat kein Init-Segment)")
            let dauern = pz.filter { $0.hasPrefix("#EXTINF:") }
            pruefe(dauern == vDauern.map(String.init), "\(id): \(uri) mit anderen Segmentdauern als das Video (\(dauern.count) statt \(vDauern.count))")
            pruefe(pz.contains("#EXT-X-ENDLIST"), "\(id): \(uri) ohne EXT-X-ENDLIST")
            let segs = pz.filter { !$0.hasPrefix("#") && !$0.isEmpty }
            pruefe(segs.allSatisfy { $0.split(separator: "?").first?.hasSuffix(".vtt") == true }, "\(id): \(uri) mit Segmenten ausser .vtt")
            let werte = dauern.compactMap { Double($0.dropFirst(8).split(separator: ",").first ?? "") }
            guard werte.count == segs.count, !segs.isEmpty else { continue }
            var anfang = [0.0]
            for w in werte { anfang.append(anfang.last! + w) }
            for n in Array(Set([0, 1, 2, segs.count / 2, segs.count - 1])).sorted() where n < segs.count {
                let s = try await klient.anfrage("GET", Self.aufloesen(Self.aufloesen(basis, uri), segs[n]), token: t)
                segmente += 1
                guard pruefe(s.status == 200, "\(id): \(segs[n]) Status \(s.status)") else { continue }
                pruefe(s.inhaltstyp == "text/vtt", "\(id): \(segs[n]) als \(s.inhaltstyp)")
                let text = s.text
                pruefe(text.hasPrefix("WEBVTT"), "\(id): \(segs[n]) beginnt nicht mit WEBVTT")
                pruefe(text.contains("X-TIMESTAMP-MAP=MPEGTS:"), "\(id): \(segs[n]) ohne X-TIMESTAMP-MAP (Apple braucht sie fuer die Zuordnung zum Video)")
                var vorher = -1.0
                for z in text.split(separator: "\n") where z.contains("-->") {
                    let teile = z.components(separatedBy: "-->")
                    guard let a = Self.vttSekunden(teile[0]), let b = Self.vttSekunden(String(teile[1].split(separator: " ").first ?? "")) else {
                        pruefe(false, "\(id): \(segs[n]) Zeile \(z) nicht lesbar"); continue
                    }
                    cues += 1
                    pruefe(a >= vorher, "\(id): \(segs[n]) Cues nicht aufsteigend (\(a) nach \(vorher))")
                    pruefe(b > a, "\(id): \(segs[n]) Cue endet vor dem Anfang (\(z))")
                    // ein Cue gehoert in jedes Segment, in das er hineinreicht; EXTINF kann um eine GOP geschaetzt sein
                    pruefe(b > anfang[n] - 10 && a < anfang[n + 1] + 10, "\(id): \(segs[n]) (\(anfang[n]) bis \(anfang[n + 1]) s) mit Cue \(a) bis \(b) s")
                    vorher = a
                }
            }
        }
        k.hinweise.append("S71: \(id), \(medien.count) Untertitel (\(medien.compactMap { $0["LANGUAGE"] }.joined(separator: ","))), "
            + "\(medien.filter { $0["FORCED"] == "YES" }.count) erzwungen, \(segmente) Segmente mit \(cues) Cues gelesen")
    }

    /// Attribute einer Tag-Zeile (`#EXT-X-MEDIA:A=B,C="D,E"`), Werte ohne Anfuehrungszeichen.
    public static func attribute(_ zeile: String) -> [String: String] {
        guard let d = zeile.firstIndex(of: ":") else { return [:] }
        var r: [String: String] = [:]
        var schluessel = "", wert = "", imWert = false, inZitat = false
        for c in zeile[zeile.index(after: d)...] {
            if inZitat { if c == "\"" { inZitat = false } else { wert.append(c) }; continue }
            switch c {
            case "=" where !imWert: imWert = true
            case "\"" where imWert: inZitat = true
            case ",":
                r[schluessel] = wert; schluessel = ""; wert = ""; imWert = false
            default: if imWert { wert.append(c) } else { schluessel.append(c) }
            }
        }
        if !schluessel.isEmpty { r[schluessel] = wert }
        return r
    }

    /// `de`, `en-US`, `pt-BR`, `zh-Hant`, `und`
    public static func istBCP47(_ s: String) -> Bool {
        let t = s.split(separator: "-", omittingEmptySubsequences: false)
        guard let e = t.first, (2...3).contains(e.count), e.allSatisfy({ $0.isASCII && $0.isLowercase }) else { return false }
        return t.dropFirst().allSatisfy { (1...8).contains($0.count) && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) } }
    }

    /// `hh:mm:ss.mmm` oder `mm:ss.mmm` in Sekunden.
    public static func vttSekunden(_ s: String) -> Double? {
        let t = s.trimmingCharacters(in: .whitespaces).split(separator: ":")
        guard (2...3).contains(t.count), let sek = Double(t.last!) else { return nil }
        let h = t.count == 3 ? Double(t[0]) : 0, m = Double(t[t.count - 2])
        guard let h, let m else { return nil }
        return h * 3600 + m * 60 + sek
    }

    /// Relative URI einer Playlist gegen ihren Ort (`/dateien/x/hls/` + `u3.m3u8?zugang=...`).
    public static func aufloesen(_ basis: String, _ uri: String) -> String {
        if uri.hasPrefix("/") { return uri.hasPrefix("/api/v1") ? String(uri.dropFirst(7)) : uri }
        let ordner = basis.hasSuffix("/") ? basis : String(basis[...(basis.lastIndex(of: "/") ?? basis.startIndex)])
        return ordner + uri
    }
}
