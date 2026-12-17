import FilmhortKern
import FilmhortProtokoll
import NIOCore
import NIOHTTP1

/// `GET /dateien/{id}/hls/{name}` (Recht `abspielen` oder `?zugang=`): Playlists und fMP4-Segmente
/// aus einer MKV-Datei, ohne Umkodieren (HLS/HLS.swift). Kommt die Anfrage mit `zugang`, tragen alle
/// URIs in den Playlists ihn weiter; Player ohne eigene Kopfzeilen brauchen das.
extension AnfrageHandler {
    enum HLSAntwort: Sendable {
        case fertig(String, [UInt8])
        /// Medien-Segment: Kopf und Laenge stehen fest, die Daten kommen beim Ausliefern.
        case strom(HLS.Segmentstrom)
    }

    /// Medien-Segment mit `Content-Length` und Rueckdruck (HTTP/Segmentlieferung.swift); HEAD nur der Kopf.
    func segmentAusliefern(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ s: HLS.Segmentstrom,
                           geliefert: (() -> Void)? = nil) {
        var h = HTTPHeaders()
        h.add(name: "content-type", value: "video/mp4")
        h.add(name: "cache-control", value: "private, max-age=3600")
        h.add(name: "content-length", value: String(s.laenge))
        schreibeKopf(context, k, .ok, h)
        if k.method == .HEAD { return beende(context, k, status: .ok, bytes: 0) }
        let a = Segmentlieferung(kontext: context, strom: s, grenze: dienste.vorauslesen, zaehler: dienste.hlsSegmente,
                                 messwerte: dienste.messwerte) { ergebnis in
            self.auslieferung = nil
            switch ergebnis {
            case let .success(n):
                geliefert?()
                self.beende(context, k, status: .ok, bytes: n)
            case let .failure(f):
                // Kopf mit Content-Length ist schon draussen: nur Abbruch der Verbindung zeigt den Fehler
                self.dienste.logger.warning("HLS-Segment \(k.uri) abgebrochen: \(f)")
                context.close(promise: nil)
            }
        }
        auslieferung = a
        a.start()
    }

    func hls(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ name: String, token: Zugang.Token? = nil) {
        guard let n = Zugang.nummer(id, praefix: "dat-") else {
            return fehler(context, k, .notFound, "nicht_gefunden", Meldung("datei_unbekannt", ["datei_id": .text(id)]))
        }
        guard let teil = HLS.teil(name) else { return fehler(context, k, .notFound, "nicht_gefunden", Meldung("hls_teil_unbekannt", ["name": .text(name)])) }
        let zugang = Abfrage(k.uri).erster("zugang"), sprachen = Abfrage(k.uri).alle("sprachen")
        // `?playlist=`: eine andere Playlist desselben Blu-ray-Abbilds (sonst die der Fassung)
        let wahl = Abfrage(k.uri).erster("playlist")
        if let w = wahl, Int(w) == nil || Int(w)! < 0 { return ungueltig(context, k, "playlist", Meldung("ganzzahl_ab", ["von": .ganz(0)])) }
        let winkel = Winkelwahl.lesen(Abfrage(k.uri))
        // Anlauf je Stream (Datei, Playlist, Winkel, Zuschauer): die ersten Segmente gehen vor (HLS/HLS+Anlauf.swift)
        let anlauf = dienste.anlauf, seit = Anfragegrenze.uhr()
        let strom = Anlauf.schluessel(datei: id, playlist: wahl, winkel: "\(winkel)", token: token?.nummer, adresse: Self.quelle(context))
        let praefix: String, imAnlauf: Bool
        switch teil {
        case let .segment(p, nummer): praefix = p; imAnlauf = anlauf.anfrage(strom, praefix: p, nummer: nummer)
        case let .playlist(p), let .initSegment(p), let .text(p, _): praefix = p; imAnlauf = anlauf.anfrage(strom)
        case .master: praefix = ""; imAnlauf = anlauf.anfrage(strom)
        }
        let logger = dienste.logger
        let melden: @Sendable () -> Void = {
            guard let e = anlauf.geliefert(strom, praefix: praefix, name: name, seit: seit), e.sekunden > Anlauf.langsam else { return }
            logger.notice("HLS-Anlauf \(id) langsam: \(Lastdruck.text(e.sekunden)) s bis zum ersten Video- und Tonsegment (laengste Antwort \(e.laengste) mit \(Lastdruck.text(e.laengsteSekunden)) s)")
        }
        let katalog = dienste.katalog, ablage = dienste.hls, untertitel = dienste.untertitel, segmente = dienste.hlsSegmente
        let begleitablage = dienste.begleitablage
        let dateiablage = dienste.untertitelDateien
        let p = context.eventLoop.makePromise(of: HLSAntwort.self)
        p.completeWithTask {
            guard let ort = try katalog.ort(fassung: n), let d = try katalog.datei(n, erreichbar: [:]) else {
                throw HLS.Fehler.unbekannt(Meldung("datei_unbekannt", ["datei_id": .text(id)]))
            }
            guard katalog.quelleErreichbar(ort) else { throw AuslieferungsFehler.quelleFehlt(ort.quelle) }
            // Datei verschwunden, Sidecar noch da (verfuegbar_grund abbild_fehlt): 404 wie der Stream,
            // und zwar vor der Formatpruefung (501), sonst sagt der Server "nicht moeglich" statt "fehlt"
            guard Posix.info(ort.vollerPfad) != nil else { throw katalog.fehltFehler(ort) }
            guard HLS.moeglich(d) else {
                // nur am Ton gescheitert (etwa nur DTS-HD): das sagen, nicht Container und Video
                let codecs = JSONWert.liste(Array(Set(d.technik.audio.map(\.codec.rawValue))).sorted().map { .text($0) })
                throw HLS.Fehler.nichtMoeglich(HLS.moeglichOhneTon(d) ? Meldung("hls_kein_ton", ["codecs": codecs])
                    : Meldung("hls_container_video", ["container": .text(d.technik.container.rawValue), "video": .text(d.technik.video?.codec.rawValue ?? "-")]))
            }
            // nur bei Abbildern; sonst ohne Bedeutung (wie bei `/kapitel`)
            let gewaehlt = HLS.abbild(d) == nil ? nil : wahl.flatMap { Int($0) }
            var i = try await ablage.index(ort.vollerPfad, groesse: ort.groesse, geaendert: ort.geaendert, playlist: gewaehlt ?? HLS.abbild(d), winkel: winkel)
            // Begleitton (Auftrag Server 70): Spuren der gueltigen Tondatei als a20001 ...; nur zur Playlist der Fassung
            if gewaehlt == nil || gewaehlt == HLS.abbild(d) {
                var stellen: [String: Int] = [:]
                let quellen: [HLS.Begleitquelle] = d.technik.audio.compactMap { s in
                    guard let id = s.dateiId, let b = Zugang.nummer(id, praefix: "dat-"), let o = try? katalog.ort(fassung: b) else { return nil }
                    let k = stellen[id, default: 0]
                    stellen[id] = k + 1
                    return HLS.Begleitquelle(nummer: s.spur, sprache: s.sprache, name: s.bezeichnung, pfad: o.vollerPfad, groesse: o.groesse,
                                             geaendert: o.geaendert, stelle: k)
                }
                if !quellen.isEmpty { i = await HLS.mitBegleitton(i, quellen, ablage: begleitablage) }
            }
            switch teil {
            case .master:
                return .fertig("application/vnd.apple.mpegurl", Array(HLS.master(i, d, zugang: zugang, playlist: gewaehlt, winkel: winkel, sprachen: sprachen,
                                                                                         dateien: Untertiteldateien.finden(video: ort.vollerPfad)).utf8))
            case let .playlist(praefix):
                guard HLS.gueltig(i, praefix) || HLS.untertiteldatei(Untertiteldateien.finden(video: ort.vollerPfad), praefix) != nil else {
                    throw HLS.Fehler.unbekannt(Meldung("hls_teil_unbekannt", ["name": .text(name)]))
                }
                return .fertig("application/vnd.apple.mpegurl", Array(HLS.playlist(i, praefix: praefix, zugang: zugang, playlist: gewaehlt, winkel: winkel).utf8))
            case let .initSegment(praefix):
                guard HLS.gueltig(i, praefix) else { throw HLS.Fehler.unbekannt(Meldung("hls_teil_unbekannt", ["name": .text(name)])) }
                return .fertig("video/mp4", try HLS.initSegment(i, praefix))
            case let .segment(praefix, nummer):
                guard HLS.gueltig(i, praefix), nummer < i.abschnitte.count else { throw HLS.Fehler.unbekannt(Meldung("hls_teil_unbekannt", ["name": .text(name)])) }
                // laufende Streams lassen einen anlaufenden zuerst lesen (hoechstens Anlauf.vorrangHoechstens)
                if !imAnlauf { await anlauf.vorrang(strom) }
                // stueckweise (HLS+Stueckweise.swift): hier nur der erste Durchlauf, die Daten beim Ausliefern
                return .strom(try await HLS.segmentStrom(i, praefix, nummer, try LokaleDatei(pfad: ort.vollerPfad), stand: segmente.stand,
                                                         vorrat: imAnlauf))
            case let .text(praefix, nummer) where praefix.hasPrefix("s"):
                guard let f = HLS.untertiteldatei(Untertiteldateien.finden(video: ort.vollerPfad), praefix), nummer < i.abschnitte.count else {
                    throw HLS.Fehler.unbekannt(Meldung("hls_teil_unbekannt", ["name": .text(name)]))
                }
                return .fertig("text/vtt; charset=utf-8", Array(try HLS.textSegment(i, try await dateiablage.spur(f), nummer).utf8))
            case let .text(praefix, nummer):
                guard let t = HLS.textspur(i, praefix), nummer < i.abschnitte.count else { throw HLS.Fehler.unbekannt(Meldung("hls_teil_unbekannt", ["name": .text(name)])) }
                let s = try await untertitel.spur(ort.vollerPfad, groesse: ort.groesse, geaendert: ort.geaendert, nummer: Int(t.nummer))
                return .fertig("text/vtt; charset=utf-8", Array(try HLS.textSegment(i, s, nummer).utf8))
            }
        }
        p.futureResult.assumeIsolated().whenComplete { ergebnis in
            switch ergebnis {
            case let .success(.fertig(typ, koerper)):
                var h = HTTPHeaders()
                h.add(name: "content-type", value: typ)
                h.add(name: "cache-control", value: "private, max-age=3600")
                self.antworte(context, k, .ok, h, koerper: k.method == .HEAD ? [] : koerper)
                melden()
            case let .success(.strom(s)):
                let nachher: (() -> Void)? = k.method == .HEAD ? nil : { melden() }
                self.segmentAusliefern(context, k, s, geliefert: nachher)
            case let .failure(w as Winkelwahl):
                self.ungueltig(context, k, "winkel", w.meldung)
            case let .failure(HLS.Fehler.unbekannt(was)):
                self.fehler(context, k, .notFound, "nicht_gefunden", was)
            case let .failure(f as HLS.Fehler):
                self.fehler(context, k, .notImplemented, "nicht_unterstuetzt", f.meldung)
            case let .failure(AuslieferungsFehler.inBewegung(s)):
                self.inBewegung(context, k, id, sekunden: s)
            case .failure(AuslieferungsFehler.dateiFehlt):
                self.fehler(context, k, .notFound, "nicht_gefunden", Meldung("datei_fehlt", ["datei_id": .text(id)]))
            case let .failure(AuslieferungsFehler.quelleFehlt(q)):
                var h = HTTPHeaders()
                h.add(name: "retry-after", value: "60")
                self.fehler(context, k, .serviceUnavailable, "quelle_nicht_erreichbar", Meldung("quelle_nicht_erreichbar", ["quelle_id": .text(q)]), kopf: h)
            case let .failure(f):
                self.dienste.logger.warning("HLS \(id)/\(name): \(f)")
                self.fehler(context, k, .internalServerError, "datei_nicht_lesbar", Meldung("datei_nicht_lesbar_grund", ["datei_id": .text(id), "grund": .text("\(f)")]))
            }
        }
    }
}
