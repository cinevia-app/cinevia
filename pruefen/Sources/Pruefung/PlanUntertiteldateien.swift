import FilmhortProtokoll
import Foundation

extension Pruefung {
    /// S72 (Server-Sitzung 40): Untertiteldateien neben dem Film als eigene Spuren fuer Clients ohne HLS. Eine Datei mit
    /// Untertiteldatei (`--datei` oder aus den Quellen): `GET /dateien/{id}/untertitel` nennt sie mit `datei` und Nummern
    /// ab 10001 der Reihe nach (nach Namen), ausserhalb der Nummern der Technik, `angeboten` webvtt und roh; Abruf als
    /// WebVTT und im Original mit dem Medientyp des Formats; `bilder` 406, die Nummer nach der letzten 404; das
    /// Aushandeln fuer die Direktwiedergabe mit WebVTT nennt sie mit Weg `webvtt` und `datei`; im HLS dieselbe Anzahl
    /// `s<n>.m3u8` mit derselben Sprache. Nur lesend (das Aushandeln legt nichts an).
    func s72() async throws {
        let t = try token()
        // Kandidaten: --datei, Filme mit Untertiteldatei laut Quelleninhalt, sonst die ersten Fassungen der Titelliste
        var kandidaten: [String] = einstellungen.datei.map { [$0] } ?? []
        if let quellen = try? dekodiere(Liste<Quelle>.self, try await klient.anfrage("GET", "/quellen", token: t), "GET /quellen").eintraege {
            for q in quellen where q.erreichbar {
                let a = try await klient.anfrage("GET", "/quellen/\(q.id)/inhalt?limit=500", token: t)
                guard a.status == 200, let l = try? Protokoll.decoder.decode(Quelleninhalt.self, from: a.daten) else { continue }
                let videos = l.eintraege.filter { ($0.medienart == .video || $0.medienart == .abbild) && $0.verfuegbarGrund == nil && $0.dateiIds?.isEmpty == false }
                for u in l.eintraege where u.medienart == .untertitel && [".srt", ".ass", ".ssa", ".vtt"].contains(where: { u.pfad.lowercased().hasSuffix($0) }) {
                    for v in videos {
                        let basis = v.pfad.lastIndex(of: ".").map { String(v.pfad[..<$0]) } ?? v.pfad
                        if u.pfad.hasPrefix(basis + "."), let id = v.dateiIds?.first, !kandidaten.contains(id) { kandidaten.append(id) }
                    }
                }
            }
        }
        if kandidaten.isEmpty, let titel = try? dekodiere(Liste<TitelKurz>.self, try await klient.anfrage("GET", "/titel?limit=20", token: t), "GET /titel").eintraege {
            for tk in titel {
                guard let v = try? dekodiere(Titel.self, try await klient.anfrage("GET", "/titel/\(tk.id)", token: t), "GET /titel/{id}") else { continue }
                kandidaten += v.fassungen.map(\.id).filter { !kandidaten.contains($0) }
                if kandidaten.count >= 40 { break }
            }
        }
        var gefunden: (id: String, spuren: [UntertitelSpur])?
        var gesehen = 0
        for id in kandidaten.prefix(40) {
            let a = try await klient.anfrage("GET", "/dateien/\(id)/untertitel", token: t)
            gesehen += 1
            guard a.status == 200, let s = try? Protokoll.decoder.decode(Liste<UntertitelSpur>.self, from: a.daten).eintraege else { continue }
            if s.contains(where: { $0.datei != nil }) { gefunden = (id, s); break }
        }
        guard let (id, spuren) = gefunden else {
            throw Ueberspringen(grund: "keine Datei mit Untertiteldatei (\(gesehen) Dateien angesehen; --datei nennt eine)")
        }
        let pfad = "/dateien/\(id)/untertitel"
        let dateien = spuren.filter { $0.datei != nil }, technik = spuren.filter { $0.datei == nil }
        let erste = UntertitelSpur.ersteDateiSpur
        pruefe(dateien.map(\.spur) == Array(erste..<(erste + dateien.count)), "\(id): Dateispuren \(dateien.map(\.spur)) statt ab \(erste) der Reihe nach")
        pruefe(technik.allSatisfy { $0.spur < erste }, "\(id): Spur der Technik ab \(erste): \(technik.map(\.spur))")
        let namen = dateien.compactMap(\.datei)
        pruefe(namen == namen.sorted(), "\(id): Dateien nicht nach Namen: \(namen)")
        for s in dateien {
            let wo = "\(id) Spur \(s.spur) (\(s.datei ?? ""))"
            pruefe([UntertitelFormat.srt, .ass, .webvtt].contains(s.format), "\(wo): Format \(s.format.rawValue)")
            pruefe(Set(s.angeboten ?? []) == [.webvtt, .roh], "\(wo): angeboten \((s.angeboten ?? []).map(\.rawValue))")
            if let l = s.sprache { pruefe(l.count == 3 && l.allSatisfy(\.isLowercase), "\(wo): Sprache \(l) nicht ISO 639-2/B") }
            pruefe(s.standard != true, "\(wo): standard ist gesetzt")
        }
        // Abruf: die ersten vier Dateien als WebVTT und im Original
        var cues = 0
        for s in dateien.prefix(4) {
            let wo = "\(id) Spur \(s.spur)"
            let v = try await klient.anfrage("GET", "\(pfad)/\(s.spur)?format=webvtt", token: t)
            if pruefe(v.status == 200, "\(wo) webvtt: Status \(v.status)") {
                pruefe(v.inhaltstyp == "text/vtt", "\(wo) webvtt als \(v.inhaltstyp)")
                pruefe(v.text.hasPrefix("WEBVTT"), "\(wo) webvtt beginnt nicht mit WEBVTT")
                var vorher = -1.0
                for z in v.text.split(separator: "\n") where z.contains("-->") {
                    let teile = z.components(separatedBy: "-->")
                    guard let a = Self.vttSekunden(teile[0]), let b = Self.vttSekunden(String(teile[1].split(separator: " ").first ?? "")) else {
                        pruefe(false, "\(wo): Zeile \(z) nicht lesbar"); continue
                    }
                    cues += 1
                    pruefe(a >= vorher && b > a, "\(wo): Cue \(z) nicht aufsteigend oder leer")
                    vorher = a
                }
            }
            let r = try await klient.anfrage("GET", "\(pfad)/\(s.spur)?format=roh", token: t)
            if pruefe(r.status == 200, "\(wo) roh: Status \(r.status)") {
                let soll = s.format == .ass ? "text/x-ssa" : s.format == .webvtt ? "text/vtt" : "application/x-subrip"
                pruefe(r.inhaltstyp == soll, "\(wo) roh als \(r.inhaltstyp) statt \(soll)")
                pruefe(r.kopfzeile("content-type")?.lowercased().contains("utf-8") == true, "\(wo) roh ohne charset=utf-8")
                pruefe(r.text.utf8.elementsEqual(r.daten), "\(wo) roh nicht in UTF-8")
                pruefe(r.kopfzeile("content-disposition") != nil, "\(wo) roh ohne Content-Disposition")
                if s.format != .ass { pruefe(r.text.contains("-->"), "\(wo) roh ohne Zeitangaben") }
            }
        }
        let b = try await klient.anfrage("GET", "\(pfad)/\(erste)?format=bilder", token: t)
        problem(b, 406, "format_nicht_verfuegbar", "Untertiteldatei als bilder")
        let n = try await klient.anfrage("GET", "\(pfad)/\(erste + dateien.count)", token: t)
        problem(n, 404, "nicht_gefunden", "Spur nach der letzten Untertiteldatei")

        // Aushandeln: Direktwiedergabe der Fassung mit WebVTT
        var hinweisAushandeln = "Aushandeln ohne Angebot fuer \(id)"
        let d = try dekodiere(Datei.self, try await klient.anfrage("GET", "/dateien/\(id)", token: t), "GET /dateien/{id}")
        var f: [String: Any] = ["container": [d.technik.container.rawValue], "audio": Array(Set(d.technik.audio.map(\.codec.rawValue))),
                                "untertitel": ["webvtt"]]
        if let v = d.technik.video { f["video"] = [v.codec.rawValue]; f["hdr"] = Array(Set(v.hdr.map(\.rawValue) + ["sdr"])) } else { f["video"] = [] as [String] }
        let fk = String(decoding: try JSONSerialization.data(withJSONObject: f, options: [.sortedKeys]), as: UTF8.self)
        let (_, antwort) = try await handle(d.titelId, fk)
        if let a = antwort?.angebote.first(where: { $0.dateiId == id && $0.protokoll == .range }) {
            let im = (a.untertitel ?? []).filter { $0.spur >= erste }
            pruefe(im.map(\.spur) == dateien.map(\.spur), "\(id): Angebot nennt Dateispuren \(im.map(\.spur)) statt \(dateien.map(\.spur))")
            pruefe(im.allSatisfy { $0.weg == .webvtt }, "\(id): Dateispuren im Angebot nicht als webvtt: \(im.map(\.weg.rawValue))")
            pruefe(im.map { $0.datei ?? "" } == namen, "\(id): datei im Angebot \(im.map { $0.datei ?? "-" }) statt \(namen)")
            hinweisAushandeln = "Angebot \(a.rang) (\(a.art.rawValue)) mit \(im.count) Dateispuren"
        }
        // HLS: dieselben Dateien als s<n> mit derselben Sprache
        var hinweisHLS = "kein HLS"
        let m = try await klient.anfrage("GET", "/dateien/\(id)/hls/master.m3u8", token: t)
        if m.status == 200 {
            let medien = m.text.split(separator: "\n").map(String.init).filter { $0.hasPrefix("#EXT-X-MEDIA:") }.map(Self.attribute)
            let s = medien.filter { $0["TYPE"] == "SUBTITLES" && ($0["URI"] ?? "").hasPrefix("s") }
            pruefe(s.count == dateien.count, "\(id): \(s.count) s<n>.m3u8 im HLS statt \(dateien.count)")
            for (i, x) in s.enumerated() where i < dateien.count {
                pruefe((x["URI"] ?? "").hasPrefix("s\(i + 1).m3u8"), "\(id): \(x["URI"] ?? "?") an Stelle \(i + 1)")
                pruefe(Sprachcode.gleich(x["LANGUAGE"], dateien[i].sprache) || (x["LANGUAGE"] == nil && dateien[i].sprache == nil),
                       "\(id): s\(i + 1) Sprache \(x["LANGUAGE"] ?? "-") statt \(dateien[i].sprache ?? "-")")
                pruefe((x["FORCED"] == "YES") == (dateien[i].erzwungen == true), "\(id): s\(i + 1) FORCED passt nicht zu erzwungen")
            }
            hinweisHLS = "HLS \(s.count) s<n>"
        }
        k.hinweise.append("S72: \(id), \(dateien.count) Untertiteldateien (\(dateien.map { "\($0.spur) \($0.sprache ?? "?")\($0.erzwungen == true ? " erzwungen" : "")\($0.sdh == true ? " sdh" : "")" }.joined(separator: ", "))), "
            + "\(technik.count) Spuren der Technik, \(cues) Cues gelesen; \(hinweisAushandeln); \(hinweisHLS)")
    }
}
