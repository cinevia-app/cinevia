import FilmhortProtokoll
import Foundation
import Logging
import NIOConcurrencyHelpers
import NIOCore

/// Selbstaktualisierung (Auftrag 26 Punkt 3; docs/betrieb.md "Aktualisieren ohne Handarbeit"): Freigabeliste
/// taeglich im Nachtfenster lesen, eine neuere Fassung melden, auf Anfrage laden, Groesse, SHA-256 und
/// Ed25519-Signatur pruefen und einspielen. Drei Wege (`AktualisierungWeg`):
///
/// - `automatisch`: Systemdienst mit Helfer (`filmhort-aktualisieren.path`, als root). Der Server legt
///   Archiv und `auftrag.json` in `<daten>/aktualisierung` ab; der Helfer prueft das Archiv mit dem
///   installierten Binary (`filmhort-server aktualisierung pruefen`), spielt es mit `aktualisieren.sh` ein
///   (Tausch, Web-Client, Neustart, Rueckfall) und schreibt `ergebnis.json`.
/// - `selbst`: Binary beschreibbar (Installation im eigenen Ordner): Tausch hier, mit `.alt` als Rueckfall,
///   Probe der neuen Fassung (`--version`) vor und nach dem Tausch. Unter systemd endet der Server danach
///   mit Status 75 (Neustart durch `Restart=on-failure`), sonst `neustart_noetig`.
/// - `von_hand`: laden und pruefen, `hinweis` nennt den Befehl.
///
/// Ruecksicht auf Zuschauer (Server-Sitzung 42): fuehrt der Weg zu einem Neustart (`automatisch`, `selbst` unter
/// systemd), wartet der Lauf nach Laden und Pruefen, solange ein Stream laeuft (Schritt `warten`, hoechstens
/// `wartenHoechstens`), und endet danach mit `stream_laeuft`, statt einen Film zu unterbrechen. Mit `trotzStream`
/// wartet er nicht. Vor jedem Neustart kuendigt er ihn an (`ankuendigen`, Ereignis `server.neustart_angekuendigt`,
/// Schritt `ankuendigung`): 10 s, mit laufendem Stream 30 s. Kommt der Neustart doch nicht (Helfer meldet einen
/// Fehler), sagt er ihn ab (`absagen`).
final class Aktualisierer: Sendable {
    struct Umgebung: Sendable {
        /// Adresse der Freigabeliste; leer: aus.
        var kanal: String
        /// `<daten>/aktualisierung`
        var ordner: String
        var version: String = Produkt.version
        var plattform: String = Freigabeliste.plattform
        var schluessel: [[UInt8]] = Freigabeliste.schluessel
        /// Das laufende Binary (absolut).
        var programm: String
        var webOrdner: String?
        var helferUnit = "/etc/systemd/system/\(Produkt.kennung)-aktualisieren.path"
        var unterSystemd = ProcessInfo.processInfo.environment["INVOCATION_ID"] != nil
        /// Nach dem Tausch im Weg `selbst` unter systemd (Standard: Ende mit 75 nach zwei Sekunden).
        var neustarten: @Sendable () -> Void = {
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) { exit(75) }
        }
        /// Vertrauen nur fuer den Kanal aus der Konfiguration (Kanalvertrauen); leer: System bzw. vom Web-Client bestaetigt.
        var kanalFingerabdruck = ""
        var kanalCA = ""
        /// Festgenagelte Fingerabdruecke je Kanaladresse (Vorgabe-Kanal, Server-Sitzung 59); Tests setzen eigene.
        var kanalVorgaben = Kanalvertrauen.vorgaben
        var holen: @Sendable (String, Kanalvertrauen?) async throws -> [UInt8] = Aktualisierer.standardHolen
        var laden: @Sendable (String, Abruf.Senke, Kanalvertrauen?) async throws -> Void = Aktualisierer.standardLaden
        /// Stunden (Ortszeit), in denen der Takt nachsieht.
        var nachtfenster: ClosedRange<Int> = 3...4
        /// So lange wartet ein Lauf im Weg `automatisch` auf `ergebnis.json`.
        var helferWarten: Int64 = 45 * 60
        /// Laeuft gerade ein Stream (Medienanfrage in den letzten 20 s, `Dienste.streamLaeuft`)?
        var streamLaeuft: @Sendable () -> Bool = { false }
        /// So lange wartet ein Lauf vor dem Einspielen hoechstens auf das Ende der Streams (Sekunden).
        var wartenHoechstens: Int64 = Probe.wert("FILMHORT_PROBE_WARTEN").flatMap(Int64.init) ?? 10 * 60
        /// Abstand der Nachfragen waehrend des Wartens (Sekunden).
        var wartenTakt: Double = 2
        /// Ankuendigung vor dem Neustart in Sekunden, ohne und mit laufendem Stream.
        var ankuendigungOhneStream = Probe.wert("FILMHORT_PROBE_ANKUENDIGUNG").flatMap(Int.init) ?? 10
        var ankuendigungMitStream = Probe.wert("FILMHORT_PROBE_ANKUENDIGUNG").flatMap(Int.init) ?? 30
        /// Neustart ankuendigen (Ereignis `server.neustart_angekuendigt` an alle Stroeme) und absagen.
        var ankuendigen: @Sendable (NeustartAnkuendigung) -> Void = { _ in }
        var absagen: @Sendable () -> Void = {}
        var schlafen: @Sendable (Double) async -> Void = { try? await Task.sleep(for: .seconds($0)) }
        /// Uhr fuer die Wartefrist und die Ankuendigung (Tests stellen sie vor).
        var uhr: @Sendable () -> Int64 = { Posix.jetzt }
    }

    /// Was zwischen zwei Starts bleibt (`stand.json`).
    struct Gespeichert: Codable {
        var stand: Aktualisierung
        var archiv: Freigabeliste.Archiv?
        /// Fassung des laufenden oder letzten Laufs.
        var ziel: String?
        var seit: Int64?
    }

    /// `ergebnis.json` des Helfers (dist/aktualisieren.sh `--auftrag`).
    struct HelferErgebnis: Codable {
        var version: String
        var ok: Bool
        var grund: String?
        var detail: String?
    }

    /// `auftrag.json` fuer den Helfer.
    struct Auftrag: Codable {
        var version: String
        var plattform: String
        var archiv: String
        var sha256: String
        var groesse: Int
        var signatur: String
    }

    /// Der Kanal hat geantwortet, aber nicht mit 200. Eigener Typ, damit `pruefen` ein 404 (noch keine Freigabe)
    /// von Netz- und TLS-Fehlern unterscheiden kann; der Text ist der bisherige (`detail` bleibt gleich).
    struct KanalStatus: Error, CustomStringConvertible, Equatable {
        var url: String
        var status: Int
        var description: String { "\(Abruf.Fehler.adresse("\(url): HTTP \(status)"))" }
    }

    enum Ablehnung: Error, Equatable {
        case keine, laeuft, kanalAus
        /// Schon vergeblich auf das Ende der Streams gewartet, und es laeuft noch einer (ohne `trotzStream`).
        case streamLaeuft
    }

    let umgebung: Umgebung
    let weg: AktualisierungWeg
    private let innen: NIOLockedValueBox<Gespeichert>
    private let letzterVersuch = NIOLockedValueBox<Int64>(0)
    /// Ein Neustart ist angekuendigt und noch nicht geschehen (fuer die Absage, wenn der Lauf doch scheitert).
    private let angekuendigt = NIOLockedValueBox(false)
    /// "noch keine Freigabe veroeffentlicht" steht seit dem Start schon im Log (`pruefen`).
    private let nochKeineFreigabeGemeldet = NIOLockedValueBox(false)
    private let melden: @Sendable (Aktualisierung) -> Void
    private let protokoll: @Sendable (String, String, String) -> Void
    private let logger: Logger

    var standPfad: String { umgebung.ordner + "/stand.json" }
    var auftragPfad: String { umgebung.ordner + "/auftrag.json" }
    var ergebnisPfad: String { umgebung.ordner + "/ergebnis.json" }

    /// `melden`: nach jeder Aenderung (Ereignis); `protokoll(art, von, text)`: Audit.
    init(_ u: Umgebung, logger: Logger, melden: @escaping @Sendable (Aktualisierung) -> Void = { _ in },
         protokoll: @escaping @Sendable (String, String, String) -> Void = { _, _, _ in }) {
        umgebung = u
        weg = Self.erkenneWeg(u)
        self.melden = melden
        self.protokoll = protokoll
        self.logger = logger
        try? FileManager.default.createDirectory(atPath: u.ordner, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var g = Gespeichert(stand: Aktualisierung(version: u.version, kanal: u.kanal.isEmpty ? nil : u.kanal, weg: weg))
        var abgebrochen = false
        if let b = Posix.lesen(u.ordner + "/stand.json", hoechstens: 1 << 20), let alt = try? JSONDecoder().decode(Gespeichert.self, from: Data(b)) {
            g.stand.zuletztGeprueft = alt.stand.zuletztGeprueft
            if let v = alt.stand.verfuegbar, Version.neuer(v.version, als: u.version) {
                g.stand.verfuegbar = v
                g.archiv = alt.archiv
                g.stand.zustand = .verfuegbar
            }
            g.ziel = alt.ziel
            g.seit = alt.seit
            switch alt.stand.zustand {
            case .laeuft where alt.ziel == u.version, .fertig where alt.ziel == u.version:
                // neu gestartet mit der Zielfassung (Helfer oder Neustart nach `selbst`)
                g.stand.zustand = .fertig
                if alt.stand.zustand == .laeuft || alt.stand.neustartNoetig == true {
                    protokoll("aktualisierung_fertig", "server", "\(u.version) laeuft")
                }
            case .laeuft where alt.stand.schritt == "warten" || alt.stand.schritt == "ankuendigung":
                // im Warten auf Streams oder in der Ankuendigung beendet: nichts ist eingespielt, der Lauf ist vorbei
                abgebrochen = true
            case .laeuft:
                g.stand.zustand = .laeuft
                g.stand.schritt = alt.stand.schritt
            case .fertig where alt.stand.neustartNoetig == true:
                // eingesetzt, aber noch die alte Fassung im Speicher
                g.stand.zustand = .fertig
                g.stand.neustartNoetig = true
                g.stand.hinweis = alt.stand.hinweis
            case .fehlgeschlagen where g.stand.verfuegbar != nil:
                g.stand.zustand = .fehlgeschlagen
                g.stand.grund = alt.stand.grund
                g.stand.detail = alt.stand.detail
                g.stand.hinweis = alt.stand.hinweis
            default: break
            }
        }
        innen = NIOLockedValueBox(g)
        speichern(g)
        if abgebrochen { archiveLoeschen() }
        helferErgebnisPruefen(jetzt: Posix.jetzt)
    }

    var stand: Aktualisierung { mitVertrauen(innen.withLockedValue { $0.stand }) }

    /// Vertrauen fuer den Kanal (Konfiguration vor Web-Client vor Vorgabe); nil: Wurzeln des Systems.
    var kanalvertrauen: Kanalvertrauen? {
        Kanalvertrauen.fuer(kanal: umgebung.kanal, fingerabdruck: umgebung.kanalFingerabdruck, caDatei: umgebung.kanalCA, ordner: umgebung.ordner,
                            vorgaben: umgebung.kanalVorgaben)
    }

    private func mitVertrauen(_ a: Aktualisierung) -> Aktualisierung {
        var a = a
        a.kanalVertrauen = umgebung.kanal.isEmpty ? nil : (kanalvertrauen?.stand ?? Kanalvertrauen.systemStand)
        return a
    }

    /// Fuer `/server` und `/gesundheit`.
    var verfuegbar: String? {
        innen.withLockedValue { g in g.stand.zustand == .verfuegbar || g.stand.zustand == .fehlgeschlagen ? g.stand.verfuegbar?.version : nil }
    }

    // MARK: Pruefen

    /// Liest die Freigabeliste. Ohne Kanal oder waehrend eines Laufs unveraendert.
    @discardableResult
    func pruefen(jetzt: Int64 = Posix.jetzt) async -> Aktualisierung {
        let u = umgebung
        guard !u.kanal.isEmpty, stand.zustand != .laeuft else { return stand }
        letzterVersuch.withLockedValue { $0 = jetzt }
        let gefunden: Result<(Freigabeliste.Eintrag, Freigabeliste.Archiv)?, Error>
        let vertrauen = kanalvertrauen
        var meldung: Meldung?
        do {
            let daten = try await u.holen(u.kanal, vertrauen)
            gefunden = .success(try Freigabeliste.neueste(daten, aktuell: u.version, plattform: u.plattform))
        } catch {
            gefunden = .failure(error)
            // Zertifikat: was zeigt der Kanal, und was ist zu tun? (statt nur handshakeFailed, Server-Sitzung 53)
            if Kanalvertrauen.istTLSFehler(error) {
                let z = try? await Kanalvertrauen.lesen(u.kanal, vertrauen: vertrauen)
                meldung = Kanalvertrauen.meldung(fuer: error, zertifikat: z, vertrauen: vertrauen)
            }
        }
        return mitVertrauen(aendern { g in
            guard g.stand.zustand != .laeuft else { return }
            switch gefunden {
            case let .failure(f):
                g.stand.grund = f is Freigabeliste.Fehler ? .freigabeUngueltig : .kanalNichtErreichbar
                g.stand.detail = meldung?.text ?? Self.ohnePfade("\(f)")
                g.stand.detailCode = meldung?.code
                g.stand.detailWerte = meldung?.werteOderNil
                // Noch nie eine Liste gelesen und der Kanal antwortet 404: es gibt noch keine Freigabe. Das ist kein
                // Stoerfall und jede Nacht dasselbe (Woche 17. bis 24.11.: die einzige Warnung am Pi), also einmal je
                // Start als Hinweis, danach still. Alles andere (Netz, TLS, 5xx, Signatur) und ein 404, nachdem es
                // schon eine Liste gab, bleibt eine Warnung. Der Stand (`grund`, `detail`) ist in beiden Faellen gleich.
                if (f as? KanalStatus)?.status == 404, g.stand.zuletztGeprueft == nil, g.stand.zustand == .keine {
                    if !nochKeineFreigabeGemeldet.withLockedValue({ let war = $0; $0 = true; return war }) {
                        logger.notice("Aktualisierung: noch keine Freigabe veroeffentlicht (Freigabeliste \(u.kanal): HTTP 404); bis zur ersten Freigabe ohne weitere Meldung")
                    }
                    return
                }
                // ohne Quelltextpfade des Baus (Lauf 35); mit Code, damit das Log den Weg nennt
                logger.warning("Aktualisierung: Freigabeliste \(u.kanal): \(meldung.map { "\($0.code): " } ?? "")\(g.stand.detail ?? "")")
            case let .success(neu):
                g.stand.zuletztGeprueft = Zeitformat.iso(jetzt)
                let vorher = g.stand.verfuegbar?.version
                g.stand.verfuegbar = neu.map { Freigabe(version: $0.0.version, datum: $0.0.datum, hinweis: $0.0.hinweis) }
                g.archiv = neu?.1
                if neu == nil {
                    if g.stand.zustand != .fertig { g.stand.zustand = .keine; g.stand.grund = nil; g.stand.detail = nil }
                } else if neu?.0.version != vorher || g.stand.zustand == .keine || g.stand.zustand == .fertig && g.stand.neustartNoetig != true {
                    g.stand.zustand = .verfuegbar
                    g.stand.grund = nil
                    g.stand.detail = nil
                    g.stand.hinweis = nil
                } else if g.stand.grund == .kanalNichtErreichbar || g.stand.grund == .freigabeUngueltig {
                    g.stand.grund = nil
                    g.stand.detail = nil
                }
                if let n = neu, n.0.version != vorher { logger.notice("Aktualisierung: \(n.0.version) verfuegbar (laufend \(u.version))") }
                if g.stand.detail == nil { g.stand.detailCode = nil; g.stand.detailWerte = nil }
            }
        })
    }

    /// Jede Minute: im Nachtfenster einmal am Tag pruefen; Ergebnis des Helfers abholen.
    func takt(jetzt: Int64 = Posix.jetzt, stunde: Int = Aktualisierer.ortsstunde()) async {
        helferErgebnisPruefen(jetzt: jetzt)
        guard !umgebung.kanal.isEmpty, umgebung.nachtfenster.contains(stunde) else { return }
        let zuletzt = max(letzterVersuch.withLockedValue { $0 }, stand.zuletztGeprueft.flatMap(Zeitformat.ausISO) ?? 0)
        guard jetzt - zuletzt >= 20 * 3600 else { return }
        await pruefen(jetzt: jetzt)
    }

    static func ortsstunde(_ t: Int64 = Posix.jetzt) -> Int {
        var z = time_t(t)
        var tm = tm()
        localtime_r(&z, &tm)
        return Int(tm.tm_hour)
    }

    // MARK: Einspielen

    /// Beginnt einen Lauf; das Ergebnis meldet der Stand. `von`: fuer das Audit (`token:...`, `mcp:...`).
    /// `trotzStream`: nicht auf das Ende laufender Streams warten (der Neustart wird trotzdem angekuendigt). Ohne:
    /// der Lauf wartet hoechstens `wartenHoechstens`; war das schon vergeblich und laeuft noch ein Stream, lehnt
    /// der naechste Versuch sofort ab (`streamLaeuft`), statt noch einmal so lange zu warten.
    func einspielen(version: String?, von: String, trotzStream: Bool = false) throws(Ablehnung) -> (Aktualisierung, Task<Void, Never>) {
        guard !umgebung.kanal.isEmpty else { throw .kanalAus }
        let stream = neustartFolgt && !trotzStream && umgebung.streamLaeuft()
        let r: Result<(Aktualisierung, Freigabeliste.Archiv, String), Ablehnung> = innen.withLockedValue { g in
            if g.stand.zustand == .laeuft { return .failure(.laeuft) }
            guard let v = g.stand.verfuegbar, let a = g.archiv, version == nil || version == v.version else { return .failure(.keine) }
            if stream, g.stand.zustand == .fehlgeschlagen, g.stand.grund == .streamLaeuft { return .failure(.streamLaeuft) }
            g.stand.zustand = .laeuft
            g.stand.schritt = "laden"
            g.stand.prozent = 0
            g.stand.grund = nil
            g.stand.detail = nil
            g.stand.hinweis = nil
            g.stand.neustartNoetig = nil
            g.stand.wartetBis = nil
            g.stand.neustartUm = nil
            g.ziel = v.version
            g.seit = Posix.jetzt
            return .success((g.stand, a, v.version))
        }
        let (s, archiv, ziel) = try r.get()
        speichern(innen.withLockedValue { $0 })
        melden(s)
        protokoll("aktualisierung", von, "\(umgebung.version) -> \(ziel) (\(weg.rawValue)\(trotzStream ? ", trotz Stream" : ""))")
        logger.notice("Aktualisierung: \(ziel) einspielen (\(weg.rawValue)\(trotzStream ? ", trotz Stream" : "")), angefordert von \(von)")
        let t = Task { await self.lauf(ziel, archiv, trotzStream: trotzStream) }
        return (s, t)
    }

    /// Endet dieser Weg mit einem Neustart des Servers? (`selbst` ohne systemd: `neustart_noetig`, `von_hand`: Befehl.)
    var neustartFolgt: Bool { weg == .automatisch || weg == .selbst && umgebung.unterSystemd }

    /// Schritt `warten`: solange ein Stream laeuft, hoechstens `wartenHoechstens`. false: lief danach noch einer.
    private func aufStreamsWarten(_ ziel: String) async -> Bool {
        let u = umgebung
        guard u.streamLaeuft() else { return true }
        let bis = u.uhr() + u.wartenHoechstens
        aendern { $0.stand.schritt = "warten"; $0.stand.prozent = nil; $0.stand.wartetBis = Zeitformat.iso(bis) }
        logger.notice("Aktualisierung: \(ziel) wartet, ein Stream laeuft (hoechstens \(u.wartenHoechstens / 60) min)")
        while u.streamLaeuft() {
            guard u.uhr() < bis else { return false }
            await u.schlafen(u.wartenTakt)
        }
        aendern { $0.stand.wartetBis = nil }
        return true
    }

    /// Schritt `ankuendigung`: Ereignis an alle Clients, dann so lange warten. Mit laufendem Stream laenger.
    private func neustartAnkuendigen(_ ziel: String) async {
        let u = umgebung
        let sekunden = u.streamLaeuft() ? u.ankuendigungMitStream : u.ankuendigungOhneStream
        guard sekunden > 0 else { return }
        let um = Zeitformat.iso(u.uhr() + Int64(sekunden))
        angekuendigt.withLockedValue { $0 = true }
        aendern { $0.stand.schritt = "ankuendigung"; $0.stand.prozent = nil; $0.stand.neustartUm = um }
        u.ankuendigen(NeustartAnkuendigung(sekunden: sekunden, um: um, grund: "aktualisierung", version: ziel))
        logger.notice("Aktualisierung: Neustart in \(sekunden) s angekuendigt (\(ziel))")
        await u.schlafen(Double(sekunden))
    }

    private func lauf(_ ziel: String, _ a: Freigabeliste.Archiv, trotzStream: Bool) async {
        let u = umgebung
        let archivPfad = u.ordner + "/\(Produkt.kennung)-\(ziel)-\(a.plattform).tar.gz"
        // Signatur zuerst: eine unsignierte Freigabe wird gar nicht erst geladen
        guard Freigabeliste.signaturGueltig(a, version: ziel, schluessel: u.schluessel) else {
            return scheitern(.signaturFalsch, "Signatur des Archivs passt zu keinem Schluessel dieses Servers")
        }
        if let frei = Posix.frei(u.ordner), frei < Int64(a.groesse) * 4 + (64 << 20) {
            return scheitern(.platzKnapp, "\(frei >> 20) MB frei in \(u.ordner), noetig \((Int64(a.groesse) * 4 + (64 << 20)) >> 20) MB")
        }
        let senke = Abruf.Senke(pfad: archivPfad)
        let groesse = a.groesse
        senke.hoechstens = groesse
        senke.fortschritt = { [weak self] n in
            self?.aendern { $0.stand.prozent = min(99, Int(Int64(n) * 100 / Int64(max(1, groesse)))) }
        }
        do {
            try await u.laden(a.url, senke, kanalvertrauen)
        } catch {
            _ = senke.abschliessen()
            Posix.loeschen(archivPfad)
            return scheitern(.ladenAbgebrochen, "\(error)")
        }
        let summe = hex(senke.abschliessen()).lowercased()
        aendern { $0.stand.schritt = "pruefen"; $0.stand.prozent = 100 }
        guard senke.groesse == a.groesse, summe == a.sha256.lowercased() else {
            Posix.loeschen(archivPfad)
            return scheitern(.pruefsummeFalsch, Meldung("pruefsumme_falsch", ["erwartet": .text("\(a.sha256.lowercased()) (\(a.groesse) Bytes)"),
                                                                               "erhalten": .text("\(summe) (\(senke.groesse) Bytes)")]).text)
        }
        // Zuschauer zuerst: vor allem, was zum Neustart fuehrt, das Ende der Streams abwarten
        if neustartFolgt, !trotzStream, !(await aufStreamsWarten(ziel)) {
            Posix.loeschen(archivPfad)
            return scheitern(.streamLaeuft, Meldung("aktualisierung_stream_laeuft", ["minuten": .ganz(Int(max(1, u.wartenHoechstens / 60)))]).text)
        }
        // Helfer: er tauscht und startet neu, sobald der Auftrag liegt; darum vorher ankuendigen
        if weg == .automatisch { await neustartAnkuendigen(ziel) }
        aendern { $0.stand.schritt = "einspielen"; $0.stand.prozent = nil; $0.stand.wartetBis = nil }
        switch weg {
        case .automatisch:
            let auftrag = Auftrag(version: ziel, plattform: a.plattform, archiv: archivPfad, sha256: a.sha256.lowercased(),
                                  groesse: a.groesse, signatur: a.signatur)
            do {
                Posix.loeschen(ergebnisPfad)
                try Posix.schreibeAtomar(auftragPfad, Array(try JSONEncoder().encode(auftrag)))
                logger.notice("Aktualisierung: Auftrag fuer den Helfer geschrieben, \(auftragPfad)")
            } catch { return scheitern(.einspielenFehlgeschlagen, "auftrag.json: \(error)") }
        case .selbst:
            do {
                try await Self.imHintergrund { try Selbsttausch(umgebung: u, ziel: ziel, plattform: a.plattform, archiv: archivPfad).ausfuehren() }
            } catch let f as Selbsttausch.Fehler {
                Posix.loeschen(archivPfad)
                return scheitern(f.grund, f.text)
            } catch {
                Posix.loeschen(archivPfad)
                return scheitern(.einspielenFehlgeschlagen, "\(error)")
            }
            Posix.loeschen(archivPfad)
            if u.unterSystemd {
                // getauscht ist schon (stoert niemanden); der Neustart kommt nach der Ankuendigung
                await neustartAnkuendigen(ziel)
                aendern { $0.stand.schritt = "neustart" }
                logger.notice("Aktualisierung: \(ziel) eingesetzt, Neustart durch systemd")
                u.neustarten()
            } else {
                aendern { g in
                    g.stand.zustand = .fertig
                    g.stand.schritt = nil
                    g.stand.neustartNoetig = true
                    g.stand.hinweis = Meldung("aktualisierung_neustart_noetig", ["version": .text(ziel)]).text
                }
                protokoll("aktualisierung_fertig", "server", "\(ziel) eingesetzt, Neustart noetig")
                logger.notice("Aktualisierung: \(ziel) eingesetzt; laeuft nach dem naechsten Neustart")
            }
        default:
            let ordner = "/tmp/\(Produkt.kennung)-\(ziel)-\(a.plattform)"
            let befehl = "sudo tar -xzf \(archivPfad) -C /tmp && sudo \(ordner)/aktualisieren.sh --von \(ordner)"
            scheitern(.einspielenNichtMoeglich, "Dieser Server darf sein Programm nicht ersetzen (kein Helfer, Binary nicht beschreibbar)",
                      hinweis: Meldung("aktualisierung_von_hand", ["pfad": .text(archivPfad), "befehl": .text(befehl)]).text)
        }
    }

    /// Fehlertext fuer `detail` ohne Quelltextpfade: TLS-Fehler von NIO nennen die Datei, in der sie entstanden
    /// (" at /Users/.../.build/checkouts/swift-nio-ssl/...handshake.cc:320"); der Text geht an Clients, der Pfad nur
    /// ins Log (Server-Sitzung 37).
    static func ohnePfade(_ text: String) -> String {
        text.replacing(#/ at /[^ \]\)]+/#, with: "")
    }

    private func scheitern(_ grund: AktualisierungGrund, _ detail: String, hinweis: String? = nil) {
        let ziel = innen.withLockedValue { $0.ziel } ?? "?"
        aendern { g in
            g.stand.zustand = .fehlgeschlagen
            g.stand.schritt = nil
            g.stand.prozent = nil
            g.stand.grund = grund
            g.stand.detail = detail
            g.stand.hinweis = hinweis
            g.stand.detailCode = nil
            g.stand.detailWerte = nil
            g.stand.wartetBis = nil
            g.stand.neustartUm = nil
        }
        // angekuendigt, aber der Neustart kommt nicht (Helfer meldet einen Fehler): Clients nehmen den Hinweis weg
        if angekuendigt.withLockedValue({ let w = $0; $0 = false; return w }) { umgebung.absagen() }
        protokoll("aktualisierung_fehlgeschlagen", "server", "\(ziel): \(grund.rawValue): \(detail)")
        // Ruecksicht auf einen Zuschauer ist kein Fehler des Servers
        if grund == .streamLaeuft { logger.notice("Aktualisierung \(ziel) nicht eingespielt: \(detail)") }
        else { logger.error("Aktualisierung \(ziel) gescheitert: \(grund.rawValue): \(detail)") }
    }

    /// Im Weg `automatisch`: `ergebnis.json` des Helfers abholen, sonst nach `helferWarten` aufgeben.
    func helferErgebnisPruefen(jetzt: Int64) {
        let (laeuft, ziel, seit) = innen.withLockedValue { ($0.stand.zustand == .laeuft, $0.ziel, $0.seit) }
        guard laeuft else {
            // nach dem Neustart durch den Helfer meldet die neue Fassung schon beim Start `fertig`
            if Posix.info(ergebnisPfad) != nil { Posix.loeschen(ergebnisPfad); archiveLoeschen() }
            return
        }
        if let b = Posix.lesen(ergebnisPfad, hoechstens: 64 << 10), let e = try? JSONDecoder().decode(HelferErgebnis.self, from: Data(b)) {
            Posix.loeschen(ergebnisPfad)
            archiveLoeschen()
            if e.ok, e.version == umgebung.version {
                aendern { g in g.stand.zustand = .fertig; g.stand.schritt = nil; g.stand.verfuegbar = nil; g.archiv = nil }
                protokoll("aktualisierung_fertig", "server", "\(e.version) laeuft")
            } else {
                scheitern(e.grund.map(AktualisierungGrund.init(rawValue:)) ?? .einspielenFehlgeschlagen,
                          e.detail ?? "Helfer meldet einen Fehler (\(e.version))")
            }
            return
        }
        if weg == .automatisch || ziel != umgebung.version, let seit, jetzt - seit > umgebung.helferWarten {
            Posix.loeschen(auftragPfad)
            archiveLoeschen()
            scheitern(.einspielenFehlgeschlagen, "kein Ergebnis nach \(umgebung.helferWarten / 60) Minuten")
        }
    }

    /// Geladene Archive (nach dem Lauf des Helfers; im Weg `von_hand` bleiben sie fuer den Befehl).
    private func archiveLoeschen() {
        for n in Posix.eintraege(umgebung.ordner) where n.hasSuffix(".tar.gz") { Posix.loeschen(umgebung.ordner + "/" + n) }
    }

    // MARK: Zustand

    @discardableResult
    private func aendern(_ f: (inout Gespeichert) -> Void) -> Aktualisierung {
        let (vorher, nachher, g) = innen.withLockedValue { g in
            let v = g.stand
            f(&g)
            return (v, g.stand, g)
        }
        if vorher != nachher {
            speichern(g)
            // Fortschritt beim Laden nur in Zehnern melden
            if vorher.prozent.map({ $0 / 10 }) != nachher.prozent.map({ $0 / 10 }) || vorher.zustand != nachher.zustand
                || vorher.schritt != nachher.schritt || vorher.verfuegbar != nachher.verfuegbar || vorher.grund != nachher.grund
                || vorher.wartetBis != nachher.wartetBis {
                melden(nachher)
            }
        }
        return nachher
    }

    private func speichern(_ g: Gespeichert) {
        guard let b = try? JSONEncoder().encode(g) else { return }
        do { try Posix.schreibeAtomar(standPfad, Array(b)) } catch { logger.warning("Aktualisierung: \(standPfad): \(error)") }
    }

    // MARK: Umgebung

    static func erkenneWeg(_ u: Umgebung) -> AktualisierungWeg {
        if u.unterSystemd, let b = Posix.lesen(u.helferUnit, hoechstens: 64 << 10),
           String(decoding: b, as: UTF8.self).contains(u.ordner + "/auftrag.json") {
            return .automatisch
        }
        let ordner = Posix.elternordner(u.programm)
        if !u.programm.isEmpty, Posix.beschreibbar(u.programm), Posix.beschreibbar(ordner) { return .selbst }
        return .vonHand
    }

    @Sendable static func standardHolen(_ url: String, _ vertrauen: Kanalvertrauen?) async throws -> [UInt8] {
        let a = try await Abruf.holen(url, kopf: [("Accept", "application/json")], hoechstens: Freigabeliste.listeHoechstens, zeitlimit: .seconds(60),
                                      vertrauen: vertrauen)
        guard a.status == 200 else { throw KanalStatus(url: url, status: a.status) }
        return a.koerper
    }

    @Sendable static func standardLaden(_ url: String, _ senke: Abruf.Senke, _ vertrauen: Kanalvertrauen?) async throws {
        let a = try await Abruf.holen(url, hoechstens: Freigabeliste.archivHoechstens, zeitlimit: .minutes(30), senke: senke, vertrauen: vertrauen)
        guard a.status == 200 else { throw Abruf.Fehler.adresse("\(url): HTTP \(a.status)") }
    }

    /// Blockierende Arbeit (Prozesse, Dateien) ausserhalb des kooperativen Pools.
    static func imHintergrund<T: Sendable>(_ f: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { k in
            DispatchQueue.global().async { k.resume(with: Result { try f() }) }
        }
    }

    /// Fuehrt ein Programm aus und liefert Status und Ausgabe (stdout und stderr); nach `zeitlimit` beendet.
    static func ausfuehren(_ programm: String, _ argumente: [String], zeitlimit: Double = 60) throws -> (status: Int32, ausgabe: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: programm)
        p.arguments = argumente
        let aus = Pipe()
        p.standardOutput = aus
        p.standardError = aus
        p.standardInput = FileHandle.nullDevice
        try p.run()
        let uhr = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + zeitlimit, execute: uhr)
        let daten = aus.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        uhr.cancel()
        return (p.terminationStatus, String(decoding: daten, as: UTF8.self))
    }
}
