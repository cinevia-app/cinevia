import FilmhortProtokoll
import NIOCore
import NIOHTTP1

extension AnfrageHandler {
    /// `GET /titel/{id}/bilder/poster` und `.../hintergrund`: Bild aus dem Abgleich (Commons oder
    /// TMDB), beim ersten Abruf geholt und in `bilder/` abgelegt. Hat der Abgleich kein Poster oder liefert
    /// dessen Quelle keins, das Vorschaubild des Umwandlers (Auftrag `vorschaubild`, Server-Sitzung 22), sonst das Bild
    /// des Kandidaten der Zuordnung (Server-Sitzung 60, `Titel.Bilder.posterHerkunft` `kandidat`).
    /// `hintergrund` ohne Bild aus dem Abgleich: das Standbild des Umwandlers (Server-Sitzung 73). `logo`: der Schriftzug von
    /// TMDB (nur mit Schluessel, Server-Sitzung 73). Andere Bildarten gibt es nicht (404).
    func bild(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ art: String) {
        guard let n = titelNummer(context, k, id) else { return }
        let katalog = dienste.katalog, ablage = dienste.ablage
        let vorschau: @Sendable () async throws -> (String, String, [UInt8])? = {
            if let v = try katalog.vorschaubild(n) { return ("image/jpeg", v.etag, v.bild) }
            guard let ablage, let url = try katalog.kandidatPosterAdresse(n) else { return nil }
            return try await Self.ausAblage(ablage, url)
        }
        // Standbild aus der eigenen Fassung (Server-Sitzung 73, Auftrag `hintergrundbild`)
        let standbild: @Sendable () async throws -> (String, String, [UInt8])? = {
            try katalog.hintergrundbild(n).map { ("image/jpeg", $0.etag, $0.bild) }
        }
        let rueckfall = art == "poster" ? vorschau : art == "hintergrund" ? standbild : nil
        let abgleich = dienste.abgleich
        // Logo ungeprueft: jetzt bei TMDB nachsehen (Server-Sitzung 73)
        let pruefen: @Sendable () async throws -> Void = {
            if let abgleich, let s = try katalog.db.mitSperre({ try katalog.logoSchluessel(n) }) {
                try await katalog.logoPruefen(abgleich, art: s.art, id: s.id, jetzt: Posix.jetzt)
            }
        }
        bildAusliefern(context, k, id, art, rueckfall: rueckfall, vorher: art == "logo" ? pruefen : nil) {
            switch art {
            case "hintergrund": try katalog.hintergrundAdresse(n)
            case "logo": try katalog.logoAdresse(n)
            default: try katalog.posterAdresse(n)
            }
        }
    }

    /// `GET /titel/{id}/kandidaten/{kandidat}/bild`: Poster eines Kandidaten der Pruefliste, geholt und abgelegt wie
    /// die Titelbilder (Server-Sitzung 54). Clients fragen so nie selbst bei Wikidata, Commons oder TMDB an.
    func kandidatBild(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ kandidat: String) {
        guard let n = titelNummer(context, k, id) else { return }
        let katalog = dienste.katalog
        let p = context.eventLoop.makePromise(of: Katalog.KandidatBild.self)
        p.completeWithTask { try katalog.kandidatBild(n, kandidat) }
        p.futureResult.assumeIsolated().whenComplete { ergebnis in
            switch ergebnis {
            case .success(.unbekannt):
                self.fehler(context, k, .notFound, "nicht_gefunden", Meldung("kandidat_unbekannt", ["titel_id": .text(id), "kandidat": .text(kandidat)]))
            case let .success(wahl):
                self.bildAusliefern(context, k, id, "poster") { if case let .adresse(a) = wahl { a } else { nil } }
            case let .failure(f):
                self.dienste.logger.error("Kandidatenbild \(id) \(kandidat): \(f)")
                self.fehler(context, k, .internalServerError, "intern", Meldung("intern"))
            }
        }
    }

    /// `GET /serien/{id}/bilder/poster` und `.../hintergrund`: Bilder der Serie (Abgleich der Serie selbst).
    func serienBild(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ art: String) {
        let katalog = dienste.katalog, abgleich = dienste.abgleich
        let pruefen: @Sendable () async throws -> Void = {
            if let abgleich, id.hasPrefix("ser-"), let t = Int(id.dropFirst(4)) {
                try await katalog.logoPruefen(abgleich, art: "tv", id: t, jetzt: Posix.jetzt)
            }
        }
        bildAusliefern(context, k, id, art, vorher: art == "logo" ? pruefen : nil) {
            switch art {
            case "hintergrund": try katalog.serienHintergrundAdresse(id)
            case "logo": try katalog.serienLogoAdresse(id)
            default: try katalog.serienPosterAdresse(id)
            }
        }
    }

    /// Bild einer Adresse aus dem Zwischenspeicher (beim ersten Mal geholt): Typ, ETag (Dateiname), Bytes.
    static func ausAblage(_ ablage: Ablage, _ url: String) async throws -> (String, String, [UInt8])? {
        guard let (pfad, typ) = try await ablage.bild(url), let b = Posix.lesen(pfad, hoechstens: 20 << 20) else { return nil }
        return (typ, "\"" + (pfad.split(separator: "/").last.map(String.init) ?? "bild") + "\"", b)
    }

    private func bildAusliefern(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ art: String,
                                rueckfall: (@Sendable () async throws -> (String, String, [UInt8])?)? = nil,
                                vorher: (@Sendable () async throws -> Void)? = nil,
                                _ adresse: @escaping @Sendable () throws -> String?) {
        let ablage = dienste.ablage
        guard ["poster", "hintergrund", "logo"].contains(art), ablage != nil || rueckfall != nil else {
            return fehler(context, k, .notFound, "nicht_gefunden", Meldung("kein_bild", ["art": .text(art), "titel_id": .text(id)]))
        }
        let p = context.eventLoop.makePromise(of: (String, String, [UInt8])?.self)
        p.completeWithTask {
            try await vorher?()
            if let ablage, let url = try adresse() {
                do {
                    if let r = try await Self.ausAblage(ablage, url) { return r }
                } catch {
                    // Quelle nicht erreichbar: mit Vorschaubild (oder Kandidatenbild) dieses, sonst 503
                    if let r = try? await rueckfall?() { return r }
                    throw error
                }
            }
            return try await rueckfall?()
        }
        p.futureResult.assumeIsolated().whenComplete { ergebnis in
            switch ergebnis {
            case let .success((typ, etag, koerper)?):
                if self.nichtGeaendert(context, k, etag) { return }
                var h = HTTPHeaders()
                h.add(name: "content-type", value: typ)
                h.add(name: "etag", value: etag)
                h.add(name: "cache-control", value: "private, max-age=86400")
                self.antworte(context, k, .ok, h, koerper: k.method == .HEAD ? [] : koerper)
            case .success(nil):
                self.fehler(context, k, .notFound, "nicht_gefunden", art == "poster" ? Meldung("kein_poster", ["titel_id": .text(id)])
                            : Meldung("kein_bild", ["art": .text(art), "titel_id": .text(id)]))
            case let .failure(f):
                self.dienste.logger.warning("Bild \(art) \(id): \(f)")
                var h = HTTPHeaders()
                h.add(name: "retry-after", value: "300")
                self.fehler(context, k, .serviceUnavailable, "quelle_nicht_erreichbar", Meldung("poster_nicht_abrufbar", ["grund": .text("\(f)")]), kopf: h)
            }
        }
    }
}
