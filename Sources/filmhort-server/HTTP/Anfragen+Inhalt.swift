#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif
import FilmhortKern
import FilmhortProtokoll
import NIOConcurrencyHelpers
import NIOCore
import NIOHTTP1

/// Zuletzt benutzte Abbilder mit gelesenem Dateisystem (UDF/ISO), damit Range-Anfragen auf eine
/// innere Datei nicht jedes Mal Deskriptoren und Verzeichnisse lesen. Schluessel: Pfad, Groesse
/// und Aenderungszeit; eine geaenderte Datei wird neu geoeffnet.
final class Abbildablage: Sendable {
    private let liste = NIOLockedValueBox<[(schluessel: String, fs: any Dateisystem)]>([])
    static let hoechstens = 8
    /// Letzter Abruf (monotone Uhr) der Dateisysteme und der Titelstroeme.
    private let zuletzt = NIOLockedValueBox<(fs: Double, strom: Double)>((Anfragegrenze.uhr(), Anfragegrenze.uhr()))

    func holen(_ pfad: String, stand: String) async throws -> any Dateisystem {
        let s = pfad + "|" + stand
        zuletzt.withLockedValue { $0.fs = Anfragegrenze.uhr() }
        if let fs = liste.withLockedValue({ l in l.first { $0.schluessel == s }?.fs }) { return fs }
        let fs = try await Abbild.oeffnen(try LokaleDatei(pfad: pfad))
        liste.withLockedValue { l in
            l.removeAll { $0.schluessel.hasPrefix(pfad + "|") }
            l.insert((s, fs), at: 0)
            if l.count > Self.hoechstens { l.removeLast() }
        }
        return fs
    }

    private let stroeme = NIOLockedValueBox<[(schluessel: String, strom: Titelstrom)]>([])

    /// Titelstrom einer Fassung (Blu-ray-Playlist oder DVD-Titel) im Winkel `winkel` (ab 1), gemerkt wie
    /// die Dateisysteme.
    func titelstrom(_ pfad: String, stand: String, playlist: Technik.Playlist, winkel: Int = 1) async throws -> Titelstrom {
        let s = pfad + "|" + stand + "|" + playlist.name + "|\(winkel)"
        zuletzt.withLockedValue { $0.strom = Anfragegrenze.uhr() }
        if let t = stroeme.withLockedValue({ l in l.first { $0.schluessel == s }?.strom }) { return t }
        let dateien = try await AbbildDateien.oeffnen(try await holen(pfad, stand: stand))
        let t: Titelstrom
        if playlist.name.lowercased().hasSuffix(".mpls") {
            let disc = try await BlurayDisc.open(dateien)
            guard let p = disc.playlists.first(where: { $0.name.lowercased() == playlist.name.lowercased() }) else {
                throw Titelstrom.Fehler.unbekannt("Playlist \(playlist.name)")
            }
            try Winkelwahl.pruefen(winkel, anzahl: p.winkel)
            t = try await Titelstrom.bluray(dateien, disc, playlist: p, winkel: winkel)
        } else {
            let dvd = try await DVDDisc.open(dateien)
            guard let titel = dvd.titel.first(where: { $0.name == playlist.name }) else { throw Titelstrom.Fehler.unbekannt(playlist.name) }
            try Winkelwahl.pruefen(winkel, anzahl: titel.winkel)
            t = try await Titelstrom.dvd(dateien, dvd, titel: titel, winkel: winkel)
        }
        stroeme.withLockedValue { l in
            l.removeAll { $0.schluessel.hasPrefix(pfad + "|") && !$0.schluessel.hasPrefix(pfad + "|" + stand + "|") }
            l.insert((s, t), at: 0)
            if l.count > Self.hoechstens { l.removeLast() }
        }
        return t
    }
}

extension Abbildablage: Zwischenablage {
    /// Ein Titelstrom: je Teil die Lage und die Bereiche (bei verschachtelten DVD-Zellen je ILVU einer).
    static func bytes(_ t: Titelstrom) -> Int {
        t.teile.reduce(MemoryLayout<Titelstrom>.size) { $0 + MemoryLayout<Titelstrom.Teil>.stride + $1.clip.utf8.count + $1.bereiche.count * 16 + 32 }
    }

    func speicherstaende(jetzt: Double) -> [Speicherstand] {
        let z = zuletzt.withLockedValue { $0 }
        let fs = liste.withLockedValue { $0.count }
        let st = stroeme.withLockedValue { l in (l.count, l.reduce(0) { $0 + Self.bytes($1.strom) }) }
        // Ein Dateisystem haelt Deskriptoren und Verzeichnisse (wenige hundert KB); gezaehlt wird es nicht
        return [Speicherstand(name: "abbilder", eintraege: fs, grenzeEintraege: Self.hoechstens, leerlauf: fs == 0 ? nil : jetzt - z.fs),
                Speicherstand(name: "titelstroeme", eintraege: st.0, bytes: st.1, grenzeEintraege: Self.hoechstens,
                              leerlauf: st.0 == 0 ? nil : jetzt - z.strom)]
    }

    func leeren(nachLeerlauf sekunden: Double, jetzt: Double) -> Int {
        let z = zuletzt.withLockedValue { $0 }
        var r = 0
        if jetzt - z.fs >= sekunden { liste.withLockedValue { $0 = [] } }
        if jetzt - z.strom >= sekunden {
            r = stroeme.withLockedValue { l in
                let b = l.reduce(0) { $0 + Self.bytes($1.strom) }
                l = []
                return b
            }
        }
        return r
    }
}

extension AnfrageHandler {
    enum InhaltErgebnis: Sendable {
        case fehlt(Meldung)
        case nichtMoeglich(Meldung)
        case ungueltig(String, Meldung)
        case ordner(AbbildOrdner)
        case datei(Geoeffnet)
    }

    /// `GET /dateien/{id}/titelstrom`: der Strom der Fassung eines Abbilds als eine Datei (Range, ETag),
    /// bei Blu-ray die Clips der Playlist von IN bis OUT nacheinander (M2TS), bei DVD die Zellen des
    /// Titels (MPEG-PS). Nur fuer Fassungen in `.iso`/`.img` mit Playlist bzw. Titel. `?winkel=` waehlt
    /// den Winkel (ab 1; Blu-ray: die Clips des Winkels, DVD: die Zelle des Winkels in jedem Winkelblock).
    func titelstrom(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, id: Int64) {
        let katalog = dienste.katalog, abbilder = dienste.abbilder
        let versprochen = context.eventLoop.makePromise(of: InhaltErgebnis.self)
        let speicherort = Abfrage(k.uri).erster("speicherort")
        let winkel = Winkelwahl.lesen(Abfrage(k.uri))
        versprochen.completeWithTask {
            guard let d = try katalog.ort(fassung: id, speicherort: speicherort), let datei = try katalog.datei(id, erreichbar: [:]) else {
                return .fehlt(speicherort.map { Meldung("speicherort_unbekannt", ["datei_id": .text("dat-\(id)"), "speicherort_id": .text($0)]) } ?? Meldung("datei_unbekannt", ["datei_id": .text("dat-\(id)")]))
            }
            guard [.iso, .img].contains(datei.technik.container), let playlist = datei.technik.playlist else {
                return .fehlt(Meldung("keine_abbild_fassung", ["datei_id": .text("dat-\(id)")]))
            }
            guard let info = Posix.info(d.vollerPfad) else {
                if !katalog.quelleErreichbar(d) { throw AuslieferungsFehler.quelleFehlt(d.quelle) }
                throw katalog.fehltFehler(d)
            }
            let t: Titelstrom
            do {
                try Winkelwahl.pruefen(winkel, anzahl: playlist.winkel)
                t = try await abbilder.titelstrom(d.vollerPfad, stand: "\(info.groesse)-\(info.geaendert)", playlist: playlist, winkel: winkel)
            } catch let w as Winkelwahl {
                return .ungueltig("winkel", w.meldung)
            } catch let f as Titelstrom.Fehler {
                switch f {
                case let .unbekannt(w): return .fehlt(Meldung("im_abbild_unbekannt", ["pfad": .text(w)]))
                case let .nichtMoeglich(g): return .nichtMoeglich(Meldung("titelstrom_" + g.rawValue))
                }
            }
            let (fd, oeffnenFehler) = Posix.oeffneInnerhalb(d.vollerPfad, katalog.erlaubteWurzeln)
            guard fd >= 0 else { throw AuslieferungsFehler.lesen(oeffnenFehler) }
            return .datei(Geoeffnet(fd: fd, info: Posix.Dateiinfo(groesse: t.groesse, geaendert: info.geaendert, istVerzeichnis: false, istDatei: true),
                                    name: t.art == .m2ts ? "titel.m2ts" : "titel.vob", karte: t.abschnitte,
                                    kennung: "-t" + playlist.name + (winkel == 1 ? "" : "-w\(winkel)")))
        }
        versprochen.futureResult.assumeIsolated().whenComplete { ergebnis in
            switch ergebnis {
            case let .success(.fehlt(text)):
                self.fehler(context, k, .notFound, "nicht_gefunden", text)
            case let .success(.nichtMoeglich(text)):
                self.fehler(context, k, .notImplemented, "nicht_unterstuetzt", text)
            case let .success(.ungueltig(feld, grund)):
                self.ungueltig(context, k, feld, grund)
            case .success(.ordner):
                self.fehler(context, k, .notFound, "nicht_gefunden", Meldung("datei_unbekannt", ["datei_id": .text("dat-\(id)")]))
            case let .success(.datei(g)):
                guard context.channel.isActive else { close(g.fd); return }
                self.liefere(context, k, g)
            case let .failure(AuslieferungsFehler.inBewegung(s)):
                self.inBewegung(context, k, "dat-\(id)", sekunden: s)
            case .failure(AuslieferungsFehler.dateiFehlt):
                self.fehler(context, k, .notFound, "nicht_gefunden", Meldung("datei_fehlt", ["datei_id": .text("dat-\(id)")]))
            case let .failure(AuslieferungsFehler.quelleFehlt(q)):
                var h = HTTPHeaders()
                h.add(name: "retry-after", value: "60")
                self.fehler(context, k, .serviceUnavailable, "quelle_nicht_erreichbar", Meldung("quelle_nicht_erreichbar", ["quelle_id": .text(q)]), kopf: h)
            case let .failure(f):
                self.dienste.logger.warning("Titelstrom dat-\(id): \(f)")
                self.fehler(context, k, .internalServerError, "datei_nicht_lesbar", Meldung("datei_nicht_lesbar", ["datei_id": .text("dat-\(id)")]))
            }
        }
    }

    /// `GET /dateien/{id}/inhalt/{innerer_pfad}`: innere Datei wie `/stream` (Range, ETag), oder mit
    /// `/` am Ende (auch leer: Wurzel) die Eintraege des Ordners als JSON.
    func abbildInhalt(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, id: Int64, innerer: String) {
        let katalog = dienste.katalog, abbilder = dienste.abbilder
        let versprochen = context.eventLoop.makePromise(of: InhaltErgebnis.self)
        let speicherort = Abfrage(k.uri).erster("speicherort")
        versprochen.completeWithTask {
            guard let d = try katalog.ort(fassung: id, speicherort: speicherort) else {
                return .fehlt(speicherort.map { Meldung("speicherort_unbekannt", ["datei_id": .text("dat-\(id)"), "speicherort_id": .text($0)]) } ?? Meldung("datei_unbekannt", ["datei_id": .text("dat-\(id)")]))
            }
            guard let info = Posix.info(d.vollerPfad) else {
                if !katalog.quelleErreichbar(d) { throw AuslieferungsFehler.quelleFehlt(d.quelle) }
                throw katalog.fehltFehler(d)
            }
            guard info.istDatei else { return .fehlt(Meldung("kein_abbild", ["datei_id": .text("dat-\(id)")])) }
            let fs: any Dateisystem
            do { fs = try await abbilder.holen(d.vollerPfad, stand: "\(info.groesse)-\(info.geaendert)") } catch AbbildFehler.keinBekanntesDateisystem {
                return .fehlt(Meldung("kein_abbild_format", ["datei_id": .text("dat-\(id)")]))
            }
            let teile = innerer.split(separator: "/", omittingEmptySubsequences: true)
            if teile.contains(where: { $0 == ".." || $0 == "." }) { return .fehlt(Meldung("im_abbild_unbekannt", ["pfad": .text(innerer)])) }
            let e: Abbildeintrag
            do { e = try await fs.eintrag(pfad: "/" + teile.joined(separator: "/")) } catch let f as AbbildFehler {
                switch f {
                case .nichtGefunden, .keinVerzeichnis: return .fehlt(Meldung("im_abbild_unbekannt", ["pfad": .text(innerer)]))
                default: throw f
                }
            }
            if innerer.isEmpty || innerer.hasSuffix("/") || e.istVerzeichnis {
                guard e.istVerzeichnis else { return .fehlt(Meldung("kein_ordner_im_abbild", ["pfad": .text(innerer)])) }
                let kinder = try await fs.inhalt(von: e).sorted { $0.name < $1.name }
                let pfad = teile.isEmpty ? "" : teile.joined(separator: "/") + "/"
                return .ordner(AbbildOrdner(pfad: pfad, eintraege: kinder.map {
                    .init(name: $0.name, verzeichnis: $0.istVerzeichnis, groesse: $0.istVerzeichnis ? nil : $0.groesse)
                }))
            }
            let (fd, oeffnenFehler) = Posix.oeffneInnerhalb(d.vollerPfad, katalog.erlaubteWurzeln)
            guard fd >= 0 else { throw AuslieferungsFehler.lesen(oeffnenFehler) }
            let start = e.abschnitte.first?.position ?? 0
            return .datei(Geoeffnet(fd: fd, info: Posix.Dateiinfo(groesse: e.groesse, geaendert: info.geaendert, istVerzeichnis: false, istDatei: true),
                                    name: e.name, karte: e.abschnitte, kennung: "-" + String(start, radix: 16)))
        }
        versprochen.futureResult.assumeIsolated().whenComplete { ergebnis in
            switch ergebnis {
            case let .success(.fehlt(text)):
                self.fehler(context, k, .notFound, "nicht_gefunden", text)
            case let .success(.nichtMoeglich(text)):
                self.fehler(context, k, .notImplemented, "nicht_unterstuetzt", text)
            case let .success(.ungueltig(feld, grund)):
                self.ungueltig(context, k, feld, grund)
            case let .success(.ordner(o)):
                self.json(context, k, .ok, JSON.kodieren(o))
            case let .success(.datei(g)):
                guard context.channel.isActive else { close(g.fd); return }
                self.liefere(context, k, g)
            case let .failure(AuslieferungsFehler.inBewegung(s)):
                self.inBewegung(context, k, "dat-\(id)", sekunden: s)
            case .failure(AuslieferungsFehler.dateiFehlt):
                self.fehler(context, k, .notFound, "nicht_gefunden", Meldung("datei_fehlt", ["datei_id": .text("dat-\(id)")]))
            case let .failure(AuslieferungsFehler.quelleFehlt(q)):
                var h = HTTPHeaders()
                h.add(name: "retry-after", value: "60")
                self.fehler(context, k, .serviceUnavailable, "quelle_nicht_erreichbar", Meldung("quelle_nicht_erreichbar", ["quelle_id": .text(q)]), kopf: h)
            case let .failure(f):
                self.dienste.logger.warning("Abbild dat-\(id) \(innerer): \(f)")
                self.fehler(context, k, .internalServerError, "datei_nicht_lesbar", Meldung("datei_nicht_lesbar", ["datei_id": .text("dat-\(id)")]))
            }
        }
    }
}
