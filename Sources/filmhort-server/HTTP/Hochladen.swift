#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif
import FilmhortProtokoll
import NIOCore
import NIOHTTP1
import NIOPosix

/// `PUT /auftraege/{id}/ergebnis`: der Umwandler laedt die fertige Datei hoch. Der Koerper geht als
/// Strom auf die Platte (`<Quelle>/.umwandlungen/<Name>.teil`), mit Rueckstau ueber `autoRead`;
/// nichts davon liegt laenger im Speicher als der Puffer (hoechstens `obergrenze`). Danach liest der
/// Server den Kopf, prueft ihn gegen den Auftrag und traegt die Datei als neue Fassung ein.
final class Hochladen {
    static let obergrenze = 8 * 1024 * 1024
    static let untergrenze = 2 * 1024 * 1024

    enum Zustand { case pruefen, schreiben, abschliessen, vorbei }

    private unowned let handler: AnfrageHandler
    private let context: ChannelHandlerContext
    private let kopf: HTTPRequestHead
    private let erwartet: UInt64
    private var zustand = Zustand.pruefen
    private var warteschlange: [ByteBuffer] = []
    private var wartend = 0
    private var schreibtGerade = false
    private var endeGesehen = false
    private var liestNicht = false
    private var fd: CInt = -1
    private var geschrieben: UInt64 = 0
    private var ziel: ErgebnisZiel?

    init(handler: AnfrageHandler, context: ChannelHandlerContext, kopf: HTTPRequestHead, erwartet: UInt64) {
        self.handler = handler; self.context = context; self.kopf = kopf; self.erwartet = erwartet
    }

    private var dienste: Dienste { handler.dienste }

    func lesenAn(_ an: Bool) {
        guard an == liestNicht else { return }
        liestNicht = !an
        context.channel.setOption(ChannelOptions.autoRead, value: an).whenComplete { _ in }
        if an { context.read() }
    }

    /// Token und Auftrag pruefen, Datei anlegen. Bis dahin puffern (hoechstens `obergrenze`).
    func start(_ geheimnis: String, auftrag n: Int64) {
        lesenAn(false)
        let zugang = dienste.zugang
        dienste.pool.runIfActive(eventLoop: context.eventLoop) { try zugang.pruefen(geheimnis, jetzt: Posix.jetzt) }
            .assumeIsolated().whenComplete { e in
                switch e {
                case let .success(t?) where t.darf(.umwandeln):
                    self.vorbereiten(n, t)
                case .success(_?):
                    self.scheitern { self.handler.fehler(self.context, self.kopf, .forbidden, "recht_fehlt", Meldung("recht_noetig", ["recht": .text("umwandeln")])) }
                case .success(nil):
                    self.scheitern { self.handler.nichtAngemeldet(self.context, self.kopf, Meldung("token_ungueltig")) }
                case let .failure(f):
                    self.scheitern { self.handler.auftragsfehler(self.context, self.kopf, f) }
                }
            }
    }

    private func vorbereiten(_ n: Int64, _ token: Zugang.Token) {
        guard zustand == .pruefen else { return }
        let katalog = dienste.katalog, platz = dienste.platzwache, bytes = Int64(clamping: erwartet)
        dienste.pool.runIfActive(eventLoop: context.eventLoop) { () throws -> (ErgebnisZiel, CInt) in
            let z = try katalog.ergebnisZiel(n, token: token.nummer)
            // Platte der Quelle voll: ablehnen, bevor geschrieben wird (der Umwandler versucht es spaeter neu)
            try platz?.reicht(z.quellpfad, bytes: bytes)
            // `.umwandlungen/` nur, wenn das Ergebnis dorthin kommt (ein Begleitton liegt neben dem Original; Server-Sitzung
            // 85: der Ordner wurde immer angelegt, und in einer Archivwurzel ohne Schreibrecht gab das 500)
            let ordner = Katalog.ordnerVon(z.voll)
            if z.pfad.hasPrefix(Posix.umwandlungsordner + "/") {
                do { try Posix.ordnerAnlegen(ordner) } catch let PosixFehler.datei(p, e) where e == EACCES || e == EPERM || e == EROFS {
                    throw AuftragsFehler.ungueltig(feld: "ergebnis", meldung: Meldung("ziel_nicht_beschreibbar", ["pfad": .text(Katalog.ordnerVon(p))]))
                }
            }
            // Wie `.verwaist`: ein Link an Stelle des Ordners (oder der Teildatei) lenkte das Ergebnis aus der Quelle
            guard !Posix.istLink(ordner) else { throw PosixFehler.datei(ordner, ELOOP) }
            unlink(z.teil)
            let fd = open(z.teil, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
            guard fd >= 0 else {
                let e = errno
                if e == EACCES || e == EPERM || e == EROFS {
                    throw AuftragsFehler.ungueltig(feld: "ergebnis", meldung: Meldung("ziel_nicht_beschreibbar", ["pfad": .text(ordner)]))
                }
                throw PosixFehler.datei(z.teil, e)
            }
            return (z, fd)
        }.assumeIsolated().whenComplete { e in
            switch e {
            case let .success((z, fd)):
                guard self.zustand == .pruefen else { close(fd); Posix.loeschen(z.teil); return }
                self.ziel = z; self.fd = fd; self.zustand = .schreiben
                self.dienste.logger.info("Ergebnis fuer \(Katalog.auftragKennung(n)) von \(token.name): \(self.erwartet) Bytes nach \(z.pfad)")
                if self.kopf.headers.first(name: "expect")?.lowercased() == "100-continue" {
                    self.context.writeAndFlush(self.handler.wrapOutboundOut(.head(HTTPResponseHead(version: self.kopf.version, status: .continue))), promise: nil)
                }
                self.lesenAn(true)
                self.pumpe()
            case let .failure(f as Platzwache.Mangel):
                self.dienste.logger.warning("Ergebnis fuer \(Katalog.auftragKennung(n)) abgelehnt: \(f.meldung.text)")
                self.scheitern { self.handler.fehler(self.context, self.kopf, .insufficientStorage, "intern", f.meldung) }
            case let .failure(f):
                self.scheitern { self.handler.auftragsfehler(self.context, self.kopf, f, id: Katalog.auftragKennung(n)) }
            }
        }
    }

    func daten(_ b: ByteBuffer) {
        guard zustand == .pruefen || zustand == .schreiben else { return }
        if geschrieben + UInt64(wartend) + UInt64(b.readableBytes) > erwartet {
            return scheitern { self.handler.fehler(self.context, self.kopf, .badRequest, "ungueltige_anfrage", Meldung("mehr_als_laenge")) }
        }
        warteschlange.append(b)
        wartend += b.readableBytes
        if wartend > Self.obergrenze { lesenAn(false) }
        pumpe()
    }

    func ende() {
        endeGesehen = true
        pumpe()
    }

    private func pumpe() {
        guard zustand == .schreiben, !schreibtGerade else { return }
        if warteschlange.isEmpty {
            if endeGesehen { abschliessen() }
            return
        }
        let teile = warteschlange
        warteschlange.removeAll(keepingCapacity: true)
        let n = wartend
        wartend = 0
        schreibtGerade = true
        let fd = self.fd
        dienste.pool.runIfActive(eventLoop: context.eventLoop) { () throws -> Int in
            for t in teile {
                try t.withUnsafeReadableBytes { p in
                    var ab = 0
                    while ab < p.count {
                        let w = write(fd, p.baseAddress! + ab, p.count - ab)
                        if w < 0 { if errno == EINTR { continue }; throw PosixFehler.datei("Ergebnis", errno) }
                        ab += w
                    }
                }
            }
            return n
        }.assumeIsolated().whenComplete { e in
            self.schreibtGerade = false
            switch e {
            case let .success(n):
                self.geschrieben += UInt64(n)
                if self.wartend < Self.untergrenze { self.lesenAn(true) }
                self.pumpe()
            case let .failure(f):
                self.dienste.logger.error("Ergebnis schreiben: \(f)")
                self.scheitern { self.handler.fehler(self.context, self.kopf, .insufficientStorage, "intern", Meldung("ergebnis_nicht_geschrieben", ["grund": .text("\(f)")])) }
            }
        }
    }

    private func abschliessen() {
        guard let z = ziel else { return }
        zustand = .abschliessen
        close(fd); fd = -1
        guard geschrieben == erwartet else {
            return scheitern { self.handler.fehler(self.context, self.kopf, .badRequest, "ungueltige_anfrage", Meldung("weniger_als_laenge", ["ist": .ganz(Int(self.geschrieben)), "soll": .ganz(Int(self.erwartet))])) }
        }
        let katalog = dienste.katalog
        let erwartet = self.erwartet
        let p = context.eventLoop.makePromise(of: Datei.self)
        p.completeWithTask { try await Self.annehmen(z, groesse: erwartet, katalog: katalog) }
        p.futureResult.assumeIsolated().whenComplete { e in
            self.zustand = .vorbei
            self.handler.hochladen = nil
            switch e {
            case let .success(d):
                self.dienste.logger.notice("Ergebnis \(d.id) fuer \(Katalog.auftragKennung(z.auftrag)) angenommen: \(z.pfad)")
                var h = HTTPHeaders()
                h.add(name: "location", value: "/api/\(Produkt.apiVersion)/dateien/\(d.id)")
                self.handler.json(self.context, self.kopf, .created, JSON.kodieren(d), kopf: h)
            case let .failure(f):
                self.dienste.logger.warning("Ergebnis fuer \(Katalog.auftragKennung(z.auftrag)) abgelehnt: \(f)")
                self.handler.auftragsfehler(self.context, self.kopf, f)
            }
        }
    }

    /// `<ziel>.teil` liegt vollstaendig da: Kopf lesen, gegen den Auftrag pruefen, umbenennen, eintragen.
    /// Bei jedem Fehler ist die halbe Datei danach weg.
    static func annehmen(_ z: ErgebnisZiel, groesse: UInt64, katalog: Katalog) async throws -> Datei {
        do {
            let e = try await Technikleser.lies(pfad: z.teil, groesse: groesse, art: Technikleser.dateiArt(z.voll))
            if let grund = Katalog.ergebnisPruefen(e.technik, z.anlage) { throw AuftragsFehler.ungueltig(feld: "ergebnis", meldung: grund) }
            // Erst das Ziel vermerken, dann umbenennen, dann eintragen: faellt der Server dazwischen aus, findet der
            // naechste Start die Datei ueber den Vermerk (Katalog+Neustart.swift) statt sie als neuen Film einzulesen
            try katalog.ergebnisZielVermerken(z)
            try Posix.umbenennen(z.teil, z.voll)
            guard let info = Posix.info(z.voll) else { throw PosixFehler.datei(z.voll, ENOENT) }
            return try katalog.ergebnisAnnehmen(z, e, info: info, jetzt: Posix.jetzt)
        } catch let f as AuftragsFehler {
            Posix.loeschen(z.teil)
            throw f
        } catch {
            Posix.loeschen(z.teil)
            throw AuftragsFehler.ungueltig(feld: "ergebnis", meldung: Meldung("kopf_nicht_lesbar", ["grund": .text("\(error)")]))
        }
    }

    /// Antwort schreiben und die Verbindung schliessen (der Rest des Koerpers wird nicht gelesen).
    private func scheitern(_ antwort: () -> Void) {
        guard zustand != .vorbei else { return }
        zustand = .vorbei
        aufraeumen()
        handler.hochladen = nil
        antwort()
        context.channel.close(promise: nil)
    }

    private func aufraeumen() {
        if fd >= 0 { close(fd); fd = -1 }
        if let z = ziel { Posix.loeschen(z.teil) }
    }

    func abbrechen() {
        guard zustand != .vorbei else { return }
        zustand = .vorbei
        aufraeumen()
    }
}

extension AnfrageHandler {
    /// Aus `channelRead` beim Kopf von `PUT /auftraege/{id}/ergebnis`.
    func beginneHochladen(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String) {
        guard let n = Zugang.nummer(id, praefix: "auf-") else {
            return schliessendFehler(context, k, .notFound, "nicht_gefunden", "Auftrag \(id) gibt es nicht.")
        }
        guard let laenge = k.headers.first(name: "content-length").flatMap({ UInt64($0) }), laenge > 0 else {
            return schliessendFehler(context, k, .lengthRequired, "ungueltige_anfrage", "Content-Length fehlt")
        }
        guard let geheimnis = Self.bearer(k.headers) else {
            var h = HTTPHeaders()
            h.add(name: "www-authenticate", value: "Bearer")
            h.add(name: "connection", value: "close")
            fehler(context, k, .unauthorized, "nicht_angemeldet", Meldung("token_fehlt"), kopf: h)
            context.channel.close(promise: nil)
            return
        }
        let h = Hochladen(handler: self, context: context, kopf: k, erwartet: laenge)
        hochladen = h
        h.start(geheimnis, auftrag: n)
    }

    func schliessendFehler(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ status: HTTPResponseStatus, _ code: String, _ detail: String) {
        var h = HTTPHeaders()
        h.add(name: "connection", value: "close")
        fehler(context, k, status, code, detail, kopf: h)
        context.channel.close(promise: nil)
    }
}
