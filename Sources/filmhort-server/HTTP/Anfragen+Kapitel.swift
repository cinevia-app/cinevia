import FilmhortKern
import FilmhortProtokoll
import NIOCore
import NIOHTTP1

/// `GET /dateien/{id}/kapitel` und `GET /dateien/{id}/untertitel` (protokoll/abgleich.md R3).
/// Kapitel mit Zeiten aus Matroska (Chapters), Blu-ray (PlayListMarks der Playlist), DVD (PTT_SRPT und
/// Zellzeiten der IFO) und MP4 (Kapitelspur `chap` oder Nero `chpl`). Untertitel: die Spuren
/// aus der Technik mit `angeboten` (Katalog/Untertitel.swift); `/untertitel/{spur}` liefert sie.
extension AnfrageHandler {
    func kapitel(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String) {
        guard let n = Zugang.nummer(id, praefix: "dat-") else {
            return fehler(context, k, .notFound, "nicht_gefunden", Meldung("datei_unbekannt", ["datei_id": .text(id)]))
        }
        let playlist = Abfrage(k.uri).erster("playlist")
        if let playlist, Int(playlist) == nil { return ungueltig(context, k, "playlist", Meldung("ganzzahl")) }
        // Winkel haben dieselben Kapitel; der Wert wird nur geprueft
        let winkel = Winkelwahl.lesen(Abfrage(k.uri))
        let katalog = dienste.katalog
        let p = context.eventLoop.makePromise(of: [Kapitel]?.self)
        p.completeWithTask {
            guard let ort = try katalog.ort(fassung: n), let d = try katalog.datei(n, erreichbar: [:]) else { return nil }
            guard katalog.quelleErreichbar(ort) else { throw AuslieferungsFehler.quelleFehlt(ort.quelle) }
            // Datei verschwunden, Sidecar noch da (verfuegbar_grund abbild_fehlt): 404 wie der Stream
            guard Posix.info(ort.vollerPfad) != nil else { throw katalog.fehltFehler(ort) }
            return try await Self.kapitelLesen(ort.vollerPfad, technik: d.technik, playlist: playlist.flatMap { Int($0) }, winkel: winkel)
        }
        p.futureResult.assumeIsolated().whenComplete { ergebnis in
            switch ergebnis {
            case .success(nil): self.fehler(context, k, .notFound, "nicht_gefunden", Meldung("datei_unbekannt", ["datei_id": .text(id)]))
            case let .success(liste?): self.json(context, k, .ok, JSON.kodieren(Liste(liste)))
            case let .failure(HLS.Fehler.unbekannt(was)): self.fehler(context, k, .notFound, "nicht_gefunden", was)
            case let .failure(w as Winkelwahl): self.ungueltig(context, k, "winkel", w.meldung)
            case let .failure(AuslieferungsFehler.inBewegung(s)):
                self.inBewegung(context, k, id, sekunden: s)
            case .failure(AuslieferungsFehler.dateiFehlt):
                self.fehler(context, k, .notFound, "nicht_gefunden", Meldung("datei_fehlt", ["datei_id": .text(id)]))
            case let .failure(AuslieferungsFehler.quelleFehlt(q)):
                var h = HTTPHeaders()
                h.add(name: "retry-after", value: "60")
                self.fehler(context, k, .serviceUnavailable, "quelle_nicht_erreichbar", Meldung("quelle_nicht_erreichbar", ["quelle_id": .text(q)]), kopf: h)
            case let .failure(f):
                self.dienste.logger.warning("Kapitel \(id): \(f)")
                self.fehler(context, k, .internalServerError, "datei_nicht_lesbar", Meldung("datei_nicht_lesbar", ["datei_id": .text(id)]))
            }
        }
    }

    /// `winkel` (ab 1) wird gegen die Winkel der Playlist bzw. des Titels geprueft (`Winkelwahl`).
    static func kapitelLesen(_ pfad: String, technik: Technik, playlist: Int?, winkel: Int = 1) async throws -> [Kapitel] {
        func liste(_ c: [Chapter]) -> [Kapitel] {
            c.filter { !$0.isHidden && $0.isEnabled }.enumerated().map { i, c in
                Kapitel(nummer: i + 1, start: (c.start.seconds * 1000).rounded() / 1000, titel: c.title)
            }
        }
        switch Technikleser.dateiArt(pfad) {
        case .mkv:
            try Winkelwahl.pruefen(winkel, anzahl: 1)
            return liste(try await Matroska.kopf(try LokaleDatei(pfad: pfad)).kapitel)
        case .iso, .img:
            let fs = try await Abbild.oeffnen(try LokaleDatei(pfad: pfad))
            let dateien = try await AbbildDateien.oeffnen(fs)
            guard let disc = try? await BlurayDisc.open(dateien) else {
                // DVD: Titel der Fassung (`titel-<n>`), sonst der Hauptfilm; `playlist` ist die Titelnummer
                guard let dvd = try? await DVDDisc.open(dateien) else { try Winkelwahl.pruefen(winkel, anzahl: 1); return [] }
                let name = playlist.map { "titel-\($0)" } ?? technik.playlist?.name
                guard let t = name.flatMap({ n in dvd.titel.first { $0.name == n } }) ?? (playlist == nil ? dvd.hauptTitel : nil) else {
                    throw HLS.Fehler.unbekannt(Meldung("dvd_titel_unbekannt", ["titel": .text(playlist.map(String.init) ?? "")]))
                }
                try Winkelwahl.pruefen(winkel, anzahl: t.winkel)
                return t.kapitelStarts.enumerated().map { i, s in Kapitel(nummer: i + 1, start: (s * 1000).rounded() / 1000, titel: nil) }
            }
            let nummer = playlist ?? technik.playlist?.nummer
            let p = nummer.flatMap { n in disc.playlists.first { Int($0.name.prefix { $0 != "." }) == n } } ?? (playlist == nil ? disc.mainPlaylist : nil)
            guard let p else { throw HLS.Fehler.unbekannt(Meldung("playlist_unbekannt", ["playlist": playlist.map { .ganz($0) } ?? .text("")])) }
            try Winkelwahl.pruefen(winkel, anzahl: p.winkel)
            return liste(p.chapters)
        case .mp4, "mov":
            try Winkelwahl.pruefen(winkel, anzahl: 1)
            return liste(try await MP4.kapitel(try LokaleDatei(pfad: pfad)))
        default:
            try Winkelwahl.pruefen(winkel, anzahl: 1)
            return []
        }
    }

    func untertitel(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String) {
        guard let n = Zugang.nummer(id, praefix: "dat-") else {
            return fehler(context, k, .notFound, "nicht_gefunden", Meldung("datei_unbekannt", ["datei_id": .text(id)]))
        }
        let katalog = dienste.katalog
        imPool(context, k, { () throws -> [UntertitelSpur]? in
            guard let d = try katalog.datei(n, erreichbar: [:]) else { return nil }
            let spuren = d.technik.untertitel.map { s -> UntertitelSpur in
                var s = s
                s.angeboten = Untertitel.angeboten(s.format, container: d.technik.container)
                return s
            }
            // Untertiteldateien neben dem Film (Server-Sitzung 40): Spuren ab 10001, wie s<n> im HLS
            let dateien = try katalog.ort(fassung: n).map { Untertiteldateien.finden(video: $0.vollerPfad) } ?? []
            return spuren + Untertiteldateien.spuren(dateien)
        }) { spuren in
            guard let spuren else { return self.fehler(context, k, .notFound, "nicht_gefunden", Meldung("datei_unbekannt", ["datei_id": .text(id)])) }
            self.json(context, k, .ok, JSON.kodieren(Liste(spuren)))
        }
    }

    /// `GET /dateien/{id}/untertitel/{spur}`: `format` (webvtt, roh, bilder) oder `Accept: text/vtt`,
    /// sonst das erste angebotene. VobSub: `roh` ist die `.sub`, `roh&teil=idx` die `.idx` dazu.
    /// Mit `bild` die PNG-Anzeige `/untertitel/{spur}/bilder/{nummer}` (Server-Sitzung 26).
    func untertitelLesen(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ spurText: String, bild: String? = nil) {
        guard let n = Zugang.nummer(id, praefix: "dat-") else {
            return fehler(context, k, .notFound, "nicht_gefunden", Meldung("datei_unbekannt", ["datei_id": .text(id)]))
        }
        let abfrage = Abfrage(k.uri)
        let gewuenscht = bild != nil ? "bilder" : abfrage.erster("format")
        let bildNummer = bild.flatMap { Int($0) }
        if let bild, bildNummer == nil || bildNummer! < 0 {
            return fehler(context, k, .notFound, "nicht_gefunden", Meldung("untertitelbild_unbekannt", ["nummer": .text(bild), "spur": .text(spurText), "datei_id": .text(id)]))
        }
        if let gewuenscht, !["webvtt", "roh", "bilder"].contains(gewuenscht) {
            return ungueltig(context, k, "format", Meldung("eins_von", ["werte": .liste([.text("webvtt"), .text("roh"), .text("bilder")])]))
        }
        let teil = abfrage.erster("teil")
        if let teil, teil != "idx" { return ungueltig(context, k, "teil", Meldung("nur_idx")) }
        // `darstellung=ocr` (nur Bilder, Server-Sitzung 46): dunkle Schrift auf Weiss, doppelt so gross, fuer `untertitel_erkennen`
        let darstellung = abfrage.erster("darstellung")
        if let darstellung, darstellung != "ocr" || bild == nil {
            return ungueltig(context, k, "darstellung", Meldung("eins_von", ["werte": .liste([.text("ocr")])]))
        }
        let ocr = darstellung == "ocr"
        // `rand` (Server-Sitzung 51, nur mit `darstellung=ocr`): weisser Rand in Bildpunkten um das doppelt so grosse Bild.
        // tesseract verliert Zeichen, die den Bildrand beruehren (Blu-ray: "here do" statt "Where do", docs/umwandler.md 11)
        let randText = abfrage.erster("rand")
        let rand = randText.flatMap(Int.init) ?? 0
        if randText != nil, !ocr || Int(randText!) == nil || !(0...PNG.hoechstensRand).contains(rand) {
            return ungueltig(context, k, "rand", Meldung("bereich", ["von": .ganz(0), "bis": .ganz(PNG.hoechstensRand)]))
        }
        let winkel = Winkelwahl.lesen(abfrage)
        let katalog = dienste.katalog, ablage = dienste.untertitel, bilder = dienste.untertitelbilder, dateiablage = dienste.untertitelDateien
        let akzeptiert = k.headers["accept"].joined(separator: ",")
        struct Antwort: Sendable { var typ: String; var name: String; var koerper: [UInt8] }
        enum Ergebnis: Sendable { case keineDatei, keineSpur, keinBild, nicht([String]), fertig(Antwort), wirdGelesen(Double, Int), winkel(Winkelwahl) }
        let p = context.eventLoop.makePromise(of: Ergebnis.self)
        p.completeWithTask {
            guard let ort = try katalog.ort(fassung: n), let d = try katalog.datei(n, erreichbar: [:]) else { return .keineDatei }
            guard katalog.quelleErreichbar(ort) else { throw AuslieferungsFehler.quelleFehlt(ort.quelle) }
            // Datei verschwunden, Sidecar noch da (verfuegbar_grund abbild_fehlt): 404 wie der Stream,
            // und zwar vor Spur und Formatpruefung (406)
            guard Posix.info(ort.vollerPfad) != nil else { throw katalog.fehltFehler(ort) }
            // Winkel: nur bei Spuren aus dem Titelstrom eines Abbilds von Bedeutung, sonst nur 1
            do { try Winkelwahl.pruefen(winkel, anzahl: d.technik.playlist?.winkel) } catch let w as Winkelwahl { return .winkel(w) }
            guard let nummer = Int(spurText) else { return .keineSpur }
            if nummer >= UntertitelSpur.ersteDateiSpur {
                // Untertiteldatei neben dem Film: WebVTT oder das Original (nach UTF-8), keine Bilder
                guard let datei = Untertiteldateien.datei(spur: nummer, in: Untertiteldateien.finden(video: ort.vollerPfad)) else {
                    return .keineSpur
                }
                let angeboten = ["webvtt", "roh"]
                // ohne Angabe WebVTT (wie bei Textspuren aus MKV), `bilder` gibt es nicht (406 wie dort)
                let format = gewuenscht ?? "webvtt"
                guard angeboten.contains(format) else { return .nicht(angeboten) }
                let basis = "\(id)-spur\(nummer)"
                if format == "roh" {
                    guard let b = Posix.lesen(datei.pfad, hoechstens: Untertiteldateien.hoechstensBytes) else {
                        throw Untertiteldateien.Fehler.nichtLesbar(datei.name)
                    }
                    let endung = datei.name.lastIndex(of: ".").map { String(datei.name[datei.name.index(after: $0)...]).lowercased() } ?? "srt"
                    return .fertig(Antwort(typ: Untertiteldateien.medientyp(datei.format), name: basis + "." + endung,
                                           koerper: Array(Untertiteldateien.text(b).utf8)))
                }
                let s = try await dateiablage.spur(datei)
                return .fertig(Antwort(typ: "text/vtt; charset=utf-8", name: basis + ".vtt", koerper: Array(Untertitel.webvtt(s).utf8)))
            }
            guard let spur = d.technik.untertitel.first(where: { $0.spur == nummer }) else { return .keineSpur }
            let angeboten = Untertitel.angeboten(spur.format, container: d.technik.container).map(\.rawValue)
            let format = gewuenscht ?? (akzeptiert.contains("text/vtt") ? "webvtt"
                : akzeptiert.contains("application/json") && angeboten.contains("bilder") ? "bilder" : angeboten.first)
            guard let format, angeboten.contains(format) else { return .nicht(angeboten) }
            let s: Untertitel.Spur
            do {
                s = try await ablage.spur(ort.vollerPfad, groesse: ort.groesse, geaendert: ort.geaendert, nummer: nummer, technik: d.technik, winkel: winkel)
            } catch let Stromuntertitel.Fehler.wirdGelesen(anteil, vor) {
                return .wirdGelesen(anteil, vor)
            }
            let basis = "\(id)-spur\(nummer)"
            if format == "webvtt" { return .fertig(Antwort(typ: "text/vtt; charset=utf-8", name: basis + ".vtt", koerper: Array(Untertitel.webvtt(s).utf8))) }
            if format == "bilder" {
                guard let bildNummer else {
                    let plan = Bilduntertitel.zeitplan(s, spur: nummer, basis: "/api/v1/dateien/\(id)/untertitel/\(nummer)/bilder",
                                                       anhang: winkel == 1 ? "" : "?winkel=\(winkel)")
                    return .fertig(Antwort(typ: "application/json", name: basis + ".json", koerper: Array(try Protokoll.encoder.encode(plan))))
                }
                let schluessel = "\(ort.vollerPfad)|\(ort.groesse)|\(ort.geaendert)|\(d.technik.playlist?.name ?? "")|\(winkel)|\(nummer)|\(bildNummer)|\(ocr)|\(rand)"
                let png = await bilder.png(schluessel) { Bilduntertitel.png(s, nummer: bildNummer, ocr: ocr, rand: rand) }
                guard let png else { return .keinBild }
                return .fertig(Antwort(typ: "image/png", name: "\(basis)-\(bildNummer)\(ocr ? "-ocr" : "").png", koerper: png))
            }
            switch spur.format {
            case .pgs: return .fertig(Antwort(typ: "application/x-pgs", name: basis + ".sup", koerper: try Untertitel.sup(s)))
            default:
                let v = try Untertitel.vobsub(s)
                return teil == "idx" ? .fertig(Antwort(typ: "text/plain; charset=utf-8", name: basis + ".idx", koerper: Array(v.idx.utf8)))
                    : .fertig(Antwort(typ: "application/x-vobsub", name: basis + ".sub", koerper: v.sub))
            }
        }
        p.futureResult.assumeIsolated().whenComplete { ergebnis in
            switch ergebnis {
            case .success(.keineDatei): self.fehler(context, k, .notFound, "nicht_gefunden", Meldung("datei_unbekannt", ["datei_id": .text(id)]))
            case let .success(.winkel(w)): self.ungueltig(context, k, "winkel", w.meldung)
            case .success(.keinBild):
                self.fehler(context, k, .notFound, "nicht_gefunden", Meldung("untertitelbild_unbekannt", ["nummer": .text(bild ?? ""), "spur": .text(spurText), "datei_id": .text(id)]))
            case .success(.keineSpur): self.fehler(context, k, .notFound, "nicht_gefunden", Meldung("untertitelspur_unbekannt", ["spur": .text(spurText), "datei_id": .text(id)]))
            case let .success(.wirdGelesen(anteil, vor)):
                // Bildspuren aus Abbildern und Transportstroemen: der Durchlauf laeuft noch (Stromuntertitel)
                var h = HTTPHeaders()
                h.add(name: "retry-after", value: vor > 0 ? "30" : "5")
                self.fehler(context, k, .serviceUnavailable, "untertitel_wird_gelesen", Meldung("untertitel_wird_gelesen", [
                    "datei_id": .text(id), "prozent": .ganz(Int((anteil * 100).rounded(.down))), "vor": .ganz(vor),
                ]), kopf: h)
            case let .success(.nicht(angeboten)):
                self.fehler(context, k, .notAcceptable, "format_nicht_verfuegbar", Meldung("format_nicht_verfuegbar", ["angeboten": .liste(angeboten.map { .text($0) })]))
            case let .success(.fertig(a)):
                var h = HTTPHeaders()
                h.add(name: "content-type", value: a.typ)
                h.add(name: "content-disposition", value: "inline; filename=\"\(a.name)\"")
                h.add(name: "cache-control", value: "private, max-age=3600")
                self.antworte(context, k, .ok, h, koerper: k.method == .HEAD ? [] : a.koerper)
            case let .failure(AuslieferungsFehler.inBewegung(s)):
                self.inBewegung(context, k, id, sekunden: s)
            case .failure(AuslieferungsFehler.dateiFehlt):
                self.fehler(context, k, .notFound, "nicht_gefunden", Meldung("datei_fehlt", ["datei_id": .text(id)]))
            case let .failure(AuslieferungsFehler.quelleFehlt(q)):
                var h = HTTPHeaders()
                h.add(name: "retry-after", value: "60")
                self.fehler(context, k, .serviceUnavailable, "quelle_nicht_erreichbar", Meldung("quelle_nicht_erreichbar", ["quelle_id": .text(q)]), kopf: h)
            case let .failure(f):
                self.dienste.logger.warning("Untertitel \(id)/\(spurText): \(f)")
                self.fehler(context, k, .internalServerError, "datei_nicht_lesbar", Meldung("datei_nicht_lesbar", ["datei_id": .text(id)]))
            }
        }
    }
}
