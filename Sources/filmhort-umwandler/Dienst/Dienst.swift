import FilmhortProtokoll
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif

/// Wo die Quellen des Servers auf diesem Rechner eingehaengt sind. Ein Pfad ohne Kennung gilt fuer
/// alle Quellen; `qu-...=/pfad` nur fuer diese.
struct Mounts: Sendable, Equatable {
    var alle: String?
    var je: [String: String] = [:]

    init(_ angaben: [String]) throws {
        for a in angaben {
            if let gleich = a.firstIndex(of: "="), a.hasPrefix("qu-") {
                je[String(a[..<gleich])] = Self.ohneSchraegstrich(String(a[a.index(after: gleich)...]))
            } else {
                guard alle == nil else { throw DienstFehler.auftrag("--quelle-mount ohne Kennung nur einmal; sonst qu-...=<pfad>") }
                alle = Self.ohneSchraegstrich(a)
            }
        }
    }

    static func ohneSchraegstrich(_ p: String) -> String {
        var p = p
        while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
        return p
    }

    var leer: Bool { alle == nil && je.isEmpty }

    /// Erster Speicherort, dessen Datei ueber einen Mount zu sehen ist.
    func finde(_ d: Datei) -> (wurzel: String, ort: Speicherort)? {
        for o in d.speicherorte {
            guard let w = je[o.quelleId] ?? alle else { continue }
            if FileManager.default.fileExists(atPath: w + "/" + o.pfad) { return (w, o) }
        }
        return nil
    }
}

/// Stand der laufenden Arbeit, den die Meldeschleife regelmaessig an den Server schickt.
final class Stand: @unchecked Sendable {
    private let sperre = NSLock()
    private var f = 0.0
    private var m = "Beim Umwandler"
    private var weg: [String] = []
    private var arbeit: [String] = []
    private var rest: Int?
    /// Arbeitsordner, der nur bei einem Abbruch des Umwandlers liegen bleibt (Wiederaufnahme).
    func merkeArbeit(_ pfad: String) { sperre.lock(); arbeit.append(pfad); sperre.unlock() }
    func setzeRest(_ r: Int?) { sperre.lock(); rest = r; sperre.unlock() }
    var restzeit: Int? { sperre.lock(); defer { sperre.unlock() }; return rest }
    /// Dateien, die am Ende geloescht werden (Ausgabe, wenn sie nicht angenommen wurde; geladenes Original).
    func merke(_ pfad: String) { sperre.lock(); weg.append(pfad); sperre.unlock() }
    /// Bleibt doch liegen (Ergebnis mit Befund der Selbstpruefung).
    func vergiss(_ pfad: String) { sperre.lock(); weg.removeAll { $0 == pfad }; sperre.unlock() }
    func aufraeumen(arbeitBehalten: Bool = false) {
        sperre.lock(); var w = weg; weg = []; if !arbeitBehalten { w += arbeit }; arbeit = []; sperre.unlock()
        for p in w { try? FileManager.default.removeItem(atPath: p) }
    }
    func setze(_ fortschritt: Double? = nil, _ meldung: String) {
        sperre.lock(); if let fortschritt { f = fortschritt }; m = meldung; sperre.unlock()
    }
    var wert: (Double, String) { sperre.lock(); defer { sperre.unlock() }; return (f, m) }
    /// Begleitton: Kurzfassung der Selbstpruefung fuer die Meldung `fertig`.
    private var pruefung: [String: JSONWert]?
    var begleittonPruefung: [String: JSONWert]? {
        get { sperre.lock(); defer { sperre.unlock() }; return pruefung }
        set { sperre.lock(); pruefung = newValue; sperre.unlock() }
    }
}

/// `dienen`: Auftraege abholen, ausfuehren, Fortschritt melden, Ergebnis abliefern.
struct Dienst: Sendable {
    var server: Serververbindung
    var ausfuehrer: any Ausfuehrer
    var mounts: Mounts
    var frist = 600
    /// Sekunden zwischen zwei Meldungen (kleiner als die Frist).
    var meldeabstand = 5.0
    /// Wartet vor jeder Meldung (Zaehler ab 0); ohne Angabe `meldeabstand` Sekunden. Tests geben den
    /// Takt an Ereignisse statt an die Uhr (Server-Sitzung 30: unter CI-Last kam die erste Meldung vor dem
    /// ersten Fortschritt der Arbeit).
    var meldetakt: (@Sendable (Int) async throws -> Void)?
    /// Wartezeit nach einem Verbindungsfehler; verdoppelt sich je Fehlversuch bis `pauseHoechstens`
    /// und faellt nach dem ersten Erfolg zurueck (Server-Sitzung 20: Dauerbetrieb, Serverneustart).
    var pause = 10.0
    var pauseHoechstens = 300.0
    /// Unter so viel freiem Platz (Bytes) im Arbeitsordner oder auf einem Mount holt der Umwandler
    /// nichts ab (Meldung `platz_knapp`) und schaut nach `platzPause` Sekunden wieder nach.
    var platzMindestens: Int64 = 20_000_000_000
    var platzPause = 300.0
    /// Freier Platz eines Ordners in Bytes (statvfs); Tests setzen ihn fest.
    var freierPlatz: @Sendable (String) -> Int64? = Dienst.frei
    /// Abstand zwischen zwei Durchgaengen von `arbeitsordnerAufraeumen` (Sekunden).
    var aufraeumenAbstand = 3600.0
    /// Ohne Werkzeug (ffmpeg fehlt, kein Glaetten): Werkzeuge alle `werkzeugPause` Sekunden neu suchen,
    /// statt zu enden (Server-Sitzung 31: unter systemd sonst ein Neustart alle 10 s mit derselben
    /// Meldung). nil: enden wie bisher.
    var neuErmitteln: (@Sendable () -> any Ausfuehrer)?
    /// Begleitton: fertige Tondateien zur Uebernahme (`dienen --tondatei`).
    var tondateien: [String] = []
    var werkzeugPause = 300.0
    var protokoll: @Sendable (String) -> Void = { print($0) }

    struct Abholung: Encodable {
        struct Kann: Encodable { var video: [VideoCodec]; var audio: [AudioCodec]; var arten: [AuftragArt] }
        var kann: Kann
        var frist: Int
        /// Fehlende Werkzeuge (Server-Sitzung 33): mit leeren `arten` antwortet der Server sofort `204` und
        /// zeigt den Umwandler in der Uebersicht und in `/gesundheit`.
        var fehlt: [String]?
        /// Name und Version, fuer die Uebersicht am Server.
        var umwandler = Programm(name: "umwandler", version: Version.nummer)
        /// Empfang bestaetigen (Server-Sitzung 52): die erste Meldung kommt sofort nach dem Abholen, bleibt sie aus
        /// (Umwandler endete, waehrend die Antwort unterwegs war), vergibt der Server den Auftrag nach 5 s neu statt
        /// nach der Frist. Ein Server, der das Feld nicht kennt, uebergeht es.
        var empfangBestaetigen = true

        enum CodingKeys: String, CodingKey { case kann, frist, fehlt, umwandler, empfangBestaetigen = "empfang_bestaetigen" }
    }

    /// Ohne Werkzeug: dem Server sagen, dass ffmpeg (und tesseract) fehlt (kurzer Abruf, Fehler egal).
    func ohneWerkzeugMelden() async {
        let fehlt = ausfuehrer.fehlt.isEmpty ? ["ffmpeg"] : ausfuehrer.fehlt
        let koerper = (try? Protokoll.encoder.encode(Abholung(kann: .init(video: [], audio: [], arten: []), frist: frist, fehlt: fehlt))) ?? Data()
        _ = try? await server.anfrage("POST", "/auftraege/abholen", json: koerper, maxZeit: 30)
    }

    /// `pruefung`: Begleitton, Kurzfassung der Selbstpruefung (Server ab Sitzung 76; aeltere uebergehen das Feld).
    struct Verweis: Encodable { var pfad: String; var pruefung: [String: JSONWert]? = nil }

    /// Ein Long Poll. nil: nichts da (204).
    func abholen() async throws -> Auftrag? {
        let f = ausfuehrer.faehigkeiten
        // mit Arten nennt `fehlt` die Werkzeuge einzelner Arten (tesseract fuer untertitel_erkennen)
        let fehlt = ausfuehrer.fehlt
        let koerper = try Protokoll.encoder.encode(Abholung(kann: .init(video: f.video, audio: f.audio, arten: f.arten), frist: frist,
                                                            fehlt: fehlt.isEmpty ? nil : fehlt))
        let a = try await server.anfrage("POST", "/auftraege/abholen", json: koerper, maxZeit: 120)
        switch a.status {
        case 204: return nil
        case 200:
            do { return try Protokoll.decoder.decode(Auftrag.self, from: a.daten) } catch {
                throw DienstFehler.server(status: 200, "Auftrag unlesbar: \(error)")
            }
        default: throw DienstFehler.server(status: a.status, a.detail)
        }
    }

    /// Schleife bis zum Abbruch; `einmal`: nach dem ersten Auftrag (oder dem ersten leeren Poll) zurueck.
    func lauf(einmal: Bool = false) async throws {
        let f = ausfuehrer.faehigkeiten
        guard !f.arten.isEmpty else {
            let m = "Dieser Rechner kann nichts umwandeln: ffmpeg fehlt (Raspberry Pi und Debian: sudo apt install ffmpeg; "
                + "sonst --ffmpeg mit dem Pfad). Glaetten braucht macOS 15.4."
            guard let neuErmitteln else { throw DienstFehler.auftrag(m) }
            protokoll(m + " Der Umwandler wartet und sucht alle \(Int(werkzeugPause)) s nach ffmpeg; abspielen geht unterdessen alles, "
                      + "was keine Umwandlung braucht.")
            while !Task.isCancelled {
                await ohneWerkzeugMelden()
                try? await Task.sleep(nanoseconds: UInt64(werkzeugPause * 1e9))
                let neu = neuErmitteln()
                guard !neu.faehigkeiten.arten.isEmpty else { continue }
                var d = self
                d.ausfuehrer = neu
                return try await d.lauf(einmal: einmal)
            }
            return
        }
        if let t = ausfuehrer.tesseractMeldung { protokoll(t) }
        protokoll("Umwandler an \(server.basis): \(f.arten.map(\.rawValue).joined(separator: ", "))"
                  + (mounts.leer ? ", ohne Mount (Laden und Hochladen ueber HTTP)" : ", Mount \(mounts.alle ?? mounts.je.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: " "))"))
        var warte = pause
        var knapp = false
        var aufgeraeumt = Date.distantPast
        var geklaert = false
        while !Task.isCancelled {
            // Was ein abgestuerzter Vorgaenger hinterliess (laufend.json): beim Start, bis der Server antwortet,
            // danach mit dem Aufraeumen
            if !geklaert || Date().timeIntervalSince(aufgeraeumt) >= aufraeumenAbstand, await vermerkeKlaeren() != nil { geklaert = true }
            if Date().timeIntervalSince(aufgeraeumt) >= aufraeumenAbstand {
                await arbeitsordnerAufraeumen()
                aufgeraeumt = Date()
            }
            if let (ordner, frei) = platzKnapp() {
                let m = Meldung("platz_knapp", ["ordner": .text(ordner), "frei_gb": .zahl((Double(frei) / 1e8).rounded() / 10),
                                                "mindestens_gb": .zahl(Double(platzMindestens) / 1e9)])
                if !knapp { protokoll(m.text + "; hole nichts ab und schaue alle \(Int(platzPause)) s nach") }
                knapp = true
                if einmal { throw DienstFehler.auftrag(m.text) }
                try? await Task.sleep(nanoseconds: UInt64(platzPause * 1e9))
                continue
            } else if knapp {
                protokoll("Wieder genug Platz, hole Auftraege ab")
                knapp = false
            }
            let auftrag: Auftrag?
            do {
                auftrag = try await abholen()
                if warte > pause { protokoll("Server wieder erreichbar") }
                warte = pause
            } catch let DienstFehler.server(status, m) where [401, 403].contains(status) {
                throw DienstFehler.server(status: status, m + " (Token braucht die Rechte lesen, abspielen, umwandeln)")
            } catch is CancellationError {
                return
            } catch {
                protokoll("Abholen: \(error); neuer Versuch in \(Int(warte)) s")
                if einmal { throw error }
                try? await Task.sleep(nanoseconds: UInt64(warte * 1e9))
                warte = min(warte * 2, pauseHoechstens)
                continue
            }
            if let auftrag { await bearbeite(auftrag) }
            if einmal { return }
        }
    }

    /// Voruebergehend: keine Verbindung, Server ueberlastet oder im Neustart (5xx, 429). Dann weiter
    /// versuchen statt den Auftrag aufzugeben.
    static func voruebergehend(_ f: Error) -> Bool {
        switch f as? DienstFehler {
        case .verbindung?: true
        case let .server(status, _)?: status >= 500 || status == 429
        default: false
        }
    }

    /// `arbeit` so lange wiederholen, wie der Fehler voruebergehend ist, hoechstens `frist` Sekunden
    /// (danach vergibt der Server den Auftrag ohnehin neu), mit wachsender Pause.
    func mitWiederholung<T: Sendable>(_ was: String, _ arbeit: @Sendable () async throws -> T) async throws -> T {
        try await Serververbindung.wiederholt(wiederholung, was, arbeit)
    }

    var wiederholung: Serververbindung.Wiederholung {
        .init(pause: pause, hoechstens: pauseHoechstens, frist: Double(frist), protokoll: protokoll)
    }

    /// Die Verbindung fuer einen Auftrag: Herunterladen und Bereiche laden mit derselben Wiederholung wie Melden und
    /// Hochladen (Server-Sitzung 47). Ein Strom nach ffmpeg (`ton_umwandeln` ohne Mount) laesst sich nicht wiederholen.
    var auftragsServer: Serververbindung {
        var s = server
        s.wiederholung = wiederholung
        return s
    }

    /// Ordner mit zu wenig Platz (Arbeitsordner, Mounts), sonst nil.
    func platzKnapp() -> (String, Int64)? {
        for o in [server.arbeitsordner] + [mounts.alle].compactMap({ $0 }) + mounts.je.values.sorted() {
            if let f = freierPlatz(o), f < platzMindestens { return (o, f) }
        }
        return nil
    }

    static func frei(_ pfad: String) -> Int64? {
        var s = statvfs()
        guard statvfs(pfad, &s) == 0 else { return nil }
        return Int64(s.f_bavail) * Int64(s.f_frsize)
    }

    /// Reste beendeter Auftraege im Arbeitsordner loeschen: `auf-<n>.video/` (Abschnitte),
    /// `auf-<n>.quelle.*`, `auf-<n>.*.teil`. Nur, wenn der Server den Auftrag als fertig, fehler oder
    /// abgebrochen kennt oder gar nicht (404); was `wartet` oder `laeuft`, bleibt fuer die Wiederaufnahme.
    /// Andere Eintraege (etwa von Hand aufgehobene) bleiben unberuehrt. Liefert die geloeschten Namen.
    @discardableResult
    func arbeitsordnerAufraeumen() async -> [String] {
        let ordner = server.arbeitsordner
        guard let namen = try? FileManager.default.contentsOfDirectory(atPath: ordner) else { return [] }
        var je: [String: [String]] = [:]
        for n in namen where n.hasPrefix("auf-") {
            let id = String(n.prefix { $0 != "." })
            guard id.count > 4, id.dropFirst(4).allSatisfy(\.isNumber) else { continue }
            je[id, default: []].append(n)
        }
        var weg: [String] = []
        for (id, eintraege) in je.sorted(by: { $0.key < $1.key }) {
            let status: AuftragStatus?
            do {
                let a = try await server.anfrage("GET", "/auftraege/\(id)", maxZeit: 30)
                if a.status == 404 { status = .abgebrochen } else if a.status == 200, let x = try? Protokoll.decoder.decode(Auftrag.self, from: a.daten) {
                    status = x.status
                } else { status = nil }
            } catch { return weg }   // Server nicht erreichbar: beim naechsten Mal
            guard let status, [.fertig, .fehler, .abgebrochen].contains(status) else { continue }
            for n in eintraege.sorted() {
                let p = ordner + "/" + n
                // Begleitton mit gescheiterter Pruefung: die Tondatei bleibt 14 Tage, ein neuer Auftrag zum selben Plan
                // uebernimmt sie und prueft nur neu (Server-Sitzung 84)
                if status == .fehler, n.hasSuffix(".mka.teil") || n.hasSuffix(".mka.teil.pruefung.json") || n.hasSuffix(".mka.teil.plan.json"),
                   let t = (try? FileManager.default.attributesOfItem(atPath: p))?[.modificationDate] as? Date,
                   Date().timeIntervalSince(t) < Self.tondateiAufheben { continue }
                let groesse = Self.groesse(p)
                do {
                    try FileManager.default.removeItem(atPath: p)
                    weg.append(n)
                    protokoll("Arbeitsordner: \(n) geloescht (\(id) ist \(status.rawValue), \(Werkzeuge.bytes(groesse)))")
                } catch { protokoll("Arbeitsordner: \(n) nicht geloescht: \(error)") }
            }
        }
        return weg
    }

    /// Bytes einer Datei oder eines Ordners samt Inhalt.
    static func entzogen(_ e: Error) -> Bool {
        if case DienstFehler.entzogen = e { return true }
        return false
    }

    /// So lange bleibt die Tondatei eines Begleittons mit gescheiterter Pruefung im Arbeitsordner (zur Uebernahme).
    static let tondateiAufheben: TimeInterval = 14 * 86_400

    static func groesse(_ p: String) -> Int64 {
        let fm = FileManager.default
        var ordner: ObjCBool = false
        guard fm.fileExists(atPath: p, isDirectory: &ordner) else { return 0 }
        guard ordner.boolValue else { return (try? fm.attributesOfItem(atPath: p))?[.size] as? Int64 ?? 0 }
        return (fm.subpaths(atPath: p) ?? []).reduce(0) { $0 + ((try? fm.attributesOfItem(atPath: p + "/" + $1))?[.size] as? Int64 ?? 0) }
    }

    /// Ein Auftrag von Anfang bis Ende. Fehler gehen als `status: fehler` an den Server.
    func bearbeite(_ a: Auftrag) async {
        protokoll("\(a.id): \(a.art.rawValue) fuer \(a.dateiId ?? "?")")
        let stand = Stand()
        var behalten = false
        // Vermerk fuer einen Absturz mitten im Auftrag; bleibt nur, wenn die Freigabe beim Beenden nicht ankam
        var vermerkBehalten = false
        vermerke(a.id, LaufendVermerk(auftrag: a.id))
        defer {
            stand.aufraeumen(arbeitBehalten: behalten)
            if !vermerkBehalten { vermerke(a.id, nil) }
        }
        // Empfang bestaetigen, bevor die Arbeit beginnt (Server-Sitzung 52). 404 oder 409: der Server hat den Auftrag
        // schon neu vergeben (die Bestaetigung kam zu spaet), also nicht anfangen. Ist der Server gerade nicht
        // erreichbar, beginnt die Arbeit trotzdem; die naechste Meldung zeigt, ob er ihn noch hat.
        if let r = try? await server.anfrage("PUT", "/auftraege/\(a.id)/fortschritt",
                                             json: try Protokoll.encoder.encode(AuftragMeldung(status: .laeuft, fortschritt: 0, meldung: "Angenommen")), maxZeit: 10),
           [404, 409].contains(r.status) {
            protokoll("\(a.id): am Server nicht mehr zugeteilt (\(r.detail)), nicht begonnen")
            return
        }
        do {
            if a.art == .vorschaubild || a.art == .hintergrundbild {
                // Das Bild schliesst den Auftrag am Server ab (kein eigenes `fertig`)
                let fertig = try await mitMeldungen(a, stand) { try await vorschaubild(a, stand) }
                protokoll("\(a.id): fertig, \(fertig.meldung ?? "Vorschaubild") fuer \(fertig.titelId ?? "?")")
                return
            }
            if a.art == .untertitelErkennen {
                // Das WebVTT schliesst den Auftrag am Server ab, wie das Vorschaubild
                let fertig = try await mitMeldungen(a, stand) { try await untertitelErkennen(a, stand) }
                protokoll("\(a.id): fertig, \(fertig.meldung ?? "Untertitel erkannt")")
                return
            }
            let ergebnis = try await mitMeldungen(a, stand) {
                try await ausfuehren(a, stand)
            }
            var m = AuftragMeldung(status: .fertig, meldung: "Fertig", ergebnisDateiId: ergebnis.id)
            if let p = stand.begleittonPruefung {
                m.meldung = "Begleitton fertig, Selbstpruefung bestanden"
                m.meldungCode = "begleitton_geprueft"
                m.meldungWerte = ["pruefung": .objekt(p)]
            }
            let meldungFertig = m
            let server = self.server
            _ = try await mitWiederholung("\(a.id): Fertig melden") { try await server.json(Auftrag.self, "PUT", "/auftraege/\(a.id)/fortschritt", meldungFertig) }
            protokoll("\(a.id): fertig, \(ergebnis.id) \(ergebnis.speicherorte.first?.pfad ?? "")")
        } catch let DienstFehler.entzogen(m) {
            protokoll("\(a.id): am Server beendet (\(m)), Arbeit abgebrochen")
        } catch is CancellationError {
            // Umwandler wird beendet: den Auftrag am Server freigeben (status wartet), damit er sofort
            // wieder vergeben wird statt nach der Frist. Eigene Aufgabe, die der Abbruch nicht erreicht.
            // Fertige Abschnitte von video_umwandeln bleiben fuer die Wiederaufnahme liegen.
            behalten = true
            let server = self.server
            let frei = await Task.detached { () -> Bool in
                let m = AuftragMeldung(status: .wartet, meldung: "Umwandler getrennt, wartet auf Wiederaufnahme")
                guard let r = try? await server.anfrage("PUT", "/auftraege/\(a.id)/fortschritt", json: try Protokoll.encoder.encode(m), maxZeit: 10) else { return false }
                return (200..<300).contains(r.status)
            }.value
            vermerkBehalten = !frei
            protokoll(frei ? "\(a.id): abgebrochen und am Server freigegeben; er wartet auf Wiederaufnahme"
                           : "\(a.id): abgebrochen; Freigabe am Server fehlgeschlagen, er wartet nach Ablauf der Frist wieder")
        } catch {
            protokoll("\(a.id): Fehler: \(error)")
            var m = AuftragMeldung(status: .fehler, meldung: String(String(describing: error).prefix(500)))
            if case let DienstFehler.pruefung(befund) = error { m.meldungCode = befund.code; m.meldungWerte = befund.werteOderNil }
            if case let DienstFehler.quelleFehlt(befund) = error { m.meldung = befund.text; m.meldungCode = befund.code; m.meldungWerte = befund.werteOderNil }
            let server = self.server, meldung = m
            do { _ = try await mitWiederholung("\(a.id): Fehler melden") { try await server.json(Auftrag.self, "PUT", "/auftraege/\(a.id)/fortschritt", meldung) } } catch {
                protokoll("\(a.id): Fehler nicht gemeldet: \(error)")
            }
        }
    }

    /// Arbeit und Meldeschleife nebeneinander. Entzieht der Server den Auftrag (409, 404), wird
    /// die Arbeit abgebrochen.
    private func mitMeldungen<T: Sendable>(_ a: Auftrag, _ stand: Stand, _ arbeit: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T?.self) { g in
            g.addTask { try await arbeit() }
            g.addTask {
                // Ist der Server weg (Neustart, Netz), rechnet der Umwandler weiter und meldet, sobald er
                // wieder antwortet; ueber die Frist entscheidet der Server (dann 409).
                var weg: Date?
                var takt = 0
                while true {
                    if let meldetakt { try await meldetakt(takt) } else { try await Task.sleep(nanoseconds: UInt64(meldeabstand * 1e9)) }
                    takt += 1
                    let (f, m) = stand.wert
                    do {
                        let r = try await server.anfrage("PUT", "/auftraege/\(a.id)/fortschritt",
                                                         json: try Protokoll.encoder.encode(AuftragMeldung(status: .laeuft, fortschritt: f, meldung: m, restzeit: stand.restzeit)))
                        if [404, 409].contains(r.status) { throw DienstFehler.entzogen(r.detail) }
                        if r.status >= 500 { throw DienstFehler.server(status: r.status, r.detail) }
                        if let w = weg { protokoll("\(a.id): Server wieder erreichbar nach \(Werkzeuge.zeit(Date().timeIntervalSince(w))), melde weiter"); weg = nil }
                        if !(200..<300).contains(r.status) { protokoll("\(a.id): Melden \(r.status): \(r.detail)") }
                    } catch where Self.voruebergehend(error) {
                        if weg == nil { weg = Date(); protokoll("\(a.id): Server nicht erreichbar (\(error)), rechne weiter") }
                    }
                }
            }
            defer { g.cancelAll() }
            while let r = try await g.next() {
                if let r { return r }
            }
            throw CancellationError()
        }
    }

    /// `vorschaubild`: Bild im Arbeitsordner rechnen, als `image/jpeg` abliefern; der Server antwortet mit
    /// dem abgeschlossenen Auftrag.
    private func vorschaubild(_ a: Auftrag, _ stand: Stand) async throws -> Auftrag {
        guard let dateiId = a.dateiId else { throw DienstFehler.auftrag("Auftrag ohne datei_id") }
        let server = auftragsServer
        let datei = try await mitWiederholung("\(a.id): Datei lesen") { try await server.json(Datei.self, "GET", "/dateien/\(dateiId)") }
        let ausgabe = server.arbeitsordner + "/\(a.id).jpg"
        stand.merke(ausgabe)
        try? FileManager.default.removeItem(atPath: ausgabe)
        let gewaehlt = Ablage<Vorschaubild.Wahl>()
        let standbild = Ablage<Hintergrundbild.Wahl>()
        var arbeit = Arbeit(auftrag: a, datei: datei, eingabe: .strom(server, pfad: "/dateien/\(dateiId)/titelstrom"), ausgabe: ausgabe,
                            server: server, hinweis: { [protokoll] in protokoll("\(a.id): \($0)") })
        arbeit.vorschauGewaehlt = { gewaehlt.setze($0) }
        arbeit.hintergrundGewaehlt = { standbild.setze($0) }
        try await ausfuehrer.ausfuehren(arbeit) { f, m in stand.setze(f * 0.9, m) }
        guard FileManager.default.fileExists(atPath: ausgabe) else { throw DienstFehler.programm("kein Bild entstanden") }
        stand.setze(0.95, "Bild abliefern")
        let wahl = gewaehlt.wert
        if let w = wahl, !w.beschreibung.isEmpty { protokoll("\(a.id): \(w.beschreibung)") }
        if let w = standbild.wert { protokoll("\(a.id): \(w.beschreibung)") }
        // die genommene Stelle, damit der Server sie zum Bild ablegt (Server ab Sitzung 23; aeltere ignorieren sie)
        let abfrage = (wahl?.stelle.sekunde ?? standbild.wert?.stelle.sekunde).map { "?sekunde=" + String(format: "%.3f", $0) } ?? ""
        let r = try await mitWiederholung("\(a.id): Bild abliefern") {
            let r = try await server.hochladen("/auftraege/\(a.id)/ergebnis" + abfrage, datei: ausgabe, typ: "image/jpeg")
            if r.status >= 500 { throw DienstFehler.server(status: r.status, r.detail) }
            return r
        }
        guard r.status == 201 else { throw DienstFehler.server(status: r.status, "Bild abgelehnt: \(r.detail)") }
        return try Protokoll.decoder.decode(Auftrag.self, from: r.daten)
    }

    /// Ziel bestimmen, Eingabe besorgen, ausfuehren, abliefern.
    private func ausfuehren(_ a: Auftrag, _ stand: Stand) async throws -> Datei {
        guard let dateiId = a.dateiId else { throw DienstFehler.auftrag("Auftrag ohne datei_id") }
        let server = auftragsServer
        let datei = try await mitWiederholung("\(a.id): Datei lesen") { try await server.json(Datei.self, "GET", "/dateien/\(dateiId)") }
        let begleitton = Arbeit.istBegleitton(a)
        // Begleitton aus einem Abbild: der Titelstrom kommt immer vom Server (der Umwandler liest kein UDF)
        let begleittonAbbild = begleitton && [.iso, .img].contains(datei.technik.container)
        let endung = begleitton ? "mka" : (a.ziel?.container ?? (a.art == .glaetten ? .mp4 : .mkv)) == .mp4 ? "mp4" : "mkv"
        let arbeitsordner = server.arbeitsordner
        // video_umwandeln: Abschnitte in einem eigenen Ordner je Auftrag (Wiederaufnahme)
        let videoOrdner = a.art == .videoUmwandeln ? arbeitsordner + "/\(a.id).video" : nil
        if let videoOrdner {
            stand.merkeArbeit(videoOrdner)
            if FileManager.default.fileExists(atPath: videoOrdner) { protokoll("\(a.id): setze fort (\(videoOrdner))") }
        }
        // Begleitton: Pipes und rohe Spuren je Auftrag (faengt immer neu an; ein Abbild wird einmal ganz gelesen)
        let begleittonOrdner = begleitton ? arbeitsordner + "/\(a.id).begleitton" : nil
        if let begleittonOrdner { stand.merke(begleittonOrdner) }

        let eingabe: Arbeit.Eingabe
        var verweis: String?          // relativ zur Quelle, wenn das Ergebnis ueber den Mount entsteht
        let ausgabe: String
        if let (wurzel, ort) = mounts.finde(datei) {
            eingabe = .datei(wurzel + "/" + ort.pfad)
            let name = begleitton ? Self.begleittonname(ort.pfad, datei, a) { FileManager.default.fileExists(atPath: wurzel + "/" + $0) }
                : Self.ergebnisname(ort.pfad, a, endung: endung) { FileManager.default.fileExists(atPath: wurzel + "/" + $0) }
            verweis = name
            ausgabe = wurzel + "/" + name + ".teil"
            vermerke(a.id, LaufendVermerk(auftrag: a.id, teil: ausgabe))
        } else {
            let stream = a.art == .videoUmwandeln || begleittonAbbild ? "/dateien/\(dateiId)/titelstrom" : "/dateien/\(dateiId)/stream"
            // Begleitton aus einer Datei ohne Mount: erst laden (die Selbstpruefung liest Stellen mitten in der Datei)
            if ausfuehrer.brauchtDatei(a.art) || (begleitton && !begleittonAbbild) {
                let ort = datei.speicherorte.first?.pfad ?? "quelle.mkv"
                let lokal = arbeitsordner + "/\(a.id).quelle." + ((ort as NSString).pathExtension.isEmpty ? "mkv" : (ort as NSString).pathExtension)
                stand.merke(lokal)
                stand.setze(0, "Lade das Original")
                try await server.herunterladen(stream, nach: lokal, groesse: datei.groesse)
                eingabe = .datei(lokal)
            } else {
                eingabe = .strom(server, pfad: stream)
            }
            ausgabe = arbeitsordner + "/\(a.id).\(endung).teil"
        }
        stand.merke(ausgabe)
        // Begleitton: eine liegengebliebene Tondatei unter demselben Namen nicht loeschen, sondern beiseite legen; passt sie
        // zum Plan, uebernimmt der Auftrag sie (Server-Sitzung 84)
        if begleitton, ausgabe.hasSuffix(".mka.teil"), FileManager.default.fileExists(atPath: ausgabe) {
            let beiseite = String(ausgabe.dropLast(".mka.teil".count)) + ".vorher.mka.teil"
            try? FileManager.default.removeItem(atPath: beiseite)
            for x in ["", ".pruefung.json", ".plan.json"] {
                try? FileManager.default.removeItem(atPath: beiseite + x)
                try? FileManager.default.moveItem(atPath: ausgabe + x, toPath: beiseite + x)
            }
        }
        try? FileManager.default.removeItem(atPath: ausgabe)

        let beginn = Date()
        var arbeit = Arbeit(auftrag: a, datei: datei, eingabe: eingabe, ausgabe: ausgabe, server: server, arbeitsordner: videoOrdner ?? begleittonOrdner,
                            restzeit: { stand.setzeRest($0) }, hinweis: { [protokoll] in protokoll("\(a.id): \($0)") })
        let geprueft = Ablage<[String: JSONWert]>()
        arbeit.begleittonGeprueft = { geprueft.setze($0); stand.begleittonPruefung = $0 }
        arbeit.tondateien = tondateien
        do {
            try await ausfuehrer.ausfuehren(arbeit) { f, m in
                stand.setze(f * 0.98, m)
            }
        } catch let DienstFehler.pruefung(m) {
            // Befund der Selbstpruefung: das Ergebnis bleibt zur Ansicht als .teil liegen, kein Sidecar
            stand.vergiss(ausgabe)
            protokoll("\(a.id): Ergebnis bleibt liegen: \(ausgabe)")
            throw DienstFehler.pruefung(m)
        }
        guard FileManager.default.fileExists(atPath: ausgabe) else { throw DienstFehler.programm("keine Ausgabe entstanden") }
        let dauer = Date().timeIntervalSince(beginn)
        protokoll("\(a.id): gerechnet in \(Werkzeuge.zeit(dauer))")

        // Begleitton: scheitert das Abliefern (Server 5xx, Ziel nicht beschreibbar, Verbindung), bleibt die gepruefte
        // Tondatei mit ihrem Plan-Vermerk liegen und wird von einem neuen Auftrag uebernommen (Server-Sitzung 85: am Pi war
        // sie nach einem 500 weg). Nicht bei Abbruch oder entzogenem Auftrag.
        do {
            let antwort: Serververbindung.Antwort
            if let verweis {
                stand.setze(0.99, "Ergebnis liegt in der Quelle")
                let koerper = try Protokoll.encoder.encode(Verweis(pfad: verweis, pruefung: geprueft.wert))
                antwort = try await mitWiederholung("\(a.id): Ergebnis melden") {
                    let r = try await server.anfrage("PUT", "/auftraege/\(a.id)/ergebnis", json: koerper, maxZeit: 600)
                    if r.status >= 500 { throw DienstFehler.server(status: r.status, r.detail) }
                    return r
                }
            } else {
                stand.setze(0.98, "Lade das Ergebnis hoch")
                antwort = try await mitWiederholung("\(a.id): Ergebnis hochladen") {
                    let r = try await server.hochladen("/auftraege/\(a.id)/ergebnis", datei: ausgabe)
                    if r.status >= 500 { throw DienstFehler.server(status: r.status, r.detail) }
                    return r
                }
            }
            guard antwort.status == 201 else { throw DienstFehler.server(status: antwort.status, "Ergebnis abgelehnt: \(antwort.detail)") }
            if begleitton { try? FileManager.default.removeItem(atPath: ausgabe + ".plan.json") }
            return try Protokoll.decoder.decode(Datei.self, from: antwort.daten)
        } catch where begleitton && !(error is CancellationError) && !Task.isCancelled && !Self.entzogen(error) {
            stand.vergiss(ausgabe)
            protokoll("\(a.id): Ergebnis nicht abgeliefert (\(error)); die Tondatei bleibt liegen und wird von einem neuen Auftrag uebernommen: \(ausgabe)")
            throw error
        }
    }

    /// Begleitton: `Film (2020).iso` mit Playlist 800 -> `Film (2020).p800.eac3.mka`, `Film (2020).mkv` ->
    /// `Film (2020).eac3.mka`; gibt es den Namen schon (eine alte Tondatei, deren Original sich geaendert hat), mit der
    /// Auftragskennung.
    static func begleittonname(_ original: String, _ d: Datei, _ a: Auftrag, gibtEs: (String) -> Bool) -> String {
        let ns = original as NSString
        var stamm = ns.pathExtension.isEmpty ? original : ns.deletingPathExtension
        if [.iso, .img].contains(d.technik.container), let p = d.technik.playlist { stamm += ".p\(p.nummer)" }
        let name = "\(stamm).eac3.mka"
        return gibtEs(name) ? "\(stamm).eac3.\(a.id).mka" : name
    }

    /// `Film (2020).mkv` -> `Film (2020).eac3.mkv` (ton_umwandeln) bzw. `Film (2020).60p.mp4` (glaetten),
    /// im Ordner des Originals; gibt es den Namen schon, mit der Auftragskennung.
    static func ergebnisname(_ original: String, _ a: Auftrag, endung: String, gibtEs: (String) -> Bool) -> String {
        let ns = original as NSString
        let stamm = ns.pathExtension.isEmpty ? original : ns.deletingPathExtension
        let zusatz: String = switch a.art {
        case .glaetten: "\(Int((a.parameter?["bildrate"]?.zahl ?? 60).rounded()))p"
        case .tonUmwandeln: a.ziel?.audio?.rawValue ?? "ton"
        case .videoUmwandeln: "titel-\(a.parameter?["dvd_titel"]?.ganz ?? 1).h264"
        default: a.art.rawValue
        }
        let name = "\(stamm).\(zusatz).\(endung)"
        return gibtEs(name) ? "\(stamm).\(zusatz).\(a.id).\(endung)" : name
    }
}
