#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif
import FilmhortProtokoll
import NIOConcurrencyHelpers

/// Einstellungen, die `PATCH /einstellungen` (und MCP `einstellungen_setzen`) zur Laufzeit aendert.
///
/// Werte aus der API liegen in `einstellungen.json` im Datenverzeichnis und gehen vor
/// `konfiguration.json`: die Konfiguration liegt beim Systemdienst unter `/etc` und ist dort nur lesbar
/// (`ProtectSystem=strict`), das Datenverzeichnis ist beschreibbar. Ein Schluessel in der Datei heisst
/// "ueber die API gesetzt", `null` heisst "aus" (kein Nachtfenster, keine Grenze). `zuruecksetzen`
/// loescht die Datei; dann gilt wieder konfiguration.json.
final class Einstellungsablage: Sendable {
    /// Werte aus konfiguration.json (und Standard), wie beim Start gelesen.
    struct Werte: Equatable, Sendable {
        var nachtfenster: String?
        var reihenfolge: String
        var gleichzeitig: Int?
        var jeTag: Int?
        var sicherung: String?
        var untertitelAutomatisch = true
        var untertitelJeTag: Int? = Katalog.untertitelJeTagStandard
        /// Ordner der Sicherungen; nil nur ohne Datenverzeichnis (Tests, Beispiele).
        var sicherungOrdner: String?
        var sicherungBehalten = Sicherung.aufbewahrenStandard
        /// Eigener TMDB-Schluessel des Kunden (Server-Sitzung 65); nie in Antworten, Log oder Audit.
        var tmdbSchluessel: String?
        /// Standbilder erst nach Freigabe zeigen (Server-Sitzung 73, Auftrag 68); nur ueber die API.
        var standbildFreigabe = true
        /// Begleitton-Schlange (Auftrag Server 70); nur ueber die API, Vorgabe aus.
        var begleittonAutomatisch = false
    }

    let pfad: String?
    private let basis: Werte
    /// Welche Felder in konfiguration.json standen (sonst Standard).
    private let ausDatei: Set<String>
    private let zustand: NIOLockedValueBox<[String: JSONWert]>
    private let katalog: Katalog
    /// Letzte taegliche Sicherung (Zeit und Ordnername) fuer `sicherung_letzte`.
    let sicherungLetzte = NIOLockedValueBox<String?>(nil)
    /// Vermerk von `wiederherstellen` (`sicherung_wiederhergestellt`), beim Start gelesen.
    let sicherungWiederhergestellt = NIOLockedValueBox<SicherungWiederhergestellt?>(nil)
    /// Trockenlauf der Wiederherstellung des neuesten Standes (`sicherung_geprueft`), beim Start gelesen.
    let sicherungGeprueft = NIOLockedValueBox<SicherungGeprueft?>(nil)
    /// Wann `sicherung_taeglich` seit dem Start ueber die API eingeschaltet oder geaendert wurde: eine schon
    /// vergangene Uhrzeit dieses Tages holt der Server dann nicht nach (`Sicherung.faellig`).
    let sicherungGesetzt = NIOLockedValueBox<Int64?>(nil)
    /// Ordner der taeglichen Sicherung, sobald sie laeuft (`Sicherung.taeglichStarten`); ohne ihn keine
    /// `naechste_sicherung`.
    let sicherungOrdner = NIOLockedValueBox<String?>(nil)
    /// Datenverzeichnis fuer die Pruefung von `sicherung_ordner`; nil: ohne Pruefung (Tests, Beispiele).
    private let daten: String?
    /// Bekommt den TMDB-Schluessel, der jetzt gilt, sobald er sich aendert (der Abgleich, Befehle.swift).
    let beiTmdb = NIOLockedValueBox<(@Sendable (String?) -> Void)?>(nil)

    /// `pfad` nil: nur im Speicher (Tests, Beispiele).
    init(konfiguration k: Konfiguration, ausDatei: Set<String>, pfad: String?, katalog: Katalog, daten: String? = nil) {
        self.pfad = pfad
        self.daten = daten
        basis = Werte(nachtfenster: k.umwandlungNachtfenster, reihenfolge: k.umwandlungReihenfolge, gleichzeitig: k.umwandlungGleichzeitig,
                      jeTag: k.umwandlungenJeTag, sicherung: k.sicherungTaeglich, untertitelAutomatisch: k.untertitelAutomatisch,
                      untertitelJeTag: k.untertitelJeTag,
                      sicherungOrdner: k.sicherungOrdner.map(Posix.absolut) ?? daten.map { Posix.absolut($0) + "/sicherungen" },
                      sicherungBehalten: k.sicherungBehalten, tmdbSchluessel: k.tmdbSchluessel)
        self.ausDatei = ausDatei
        self.katalog = katalog
        var gelesen: [String: JSONWert] = [:]
        if let pfad, Posix.info(pfad) != nil, let text = try? Zertifikat.liesText(pfad),
           case let .objekt(o)? = try? JSONDecoder().decode(JSONWert.self, from: Data(text.utf8)) {
            // Alte Namen (vor 1.0.0-rc.1 gespeichert) unter dem neuen Namen weiterfuehren
            var o = o
            for (alt, neu) in Veraltet.felder { if let w = o.removeValue(forKey: alt), o[neu] == nil { o[neu] = w } }
            gelesen = o.filter { Einstellungen.aenderbar.contains($0.key) }
        }
        zustand = NIOLockedValueBox(gelesen)
        anwenden(werte(gelesen))
    }

    /// Schluessel der Konfiguration (camelCase) zum Feld der API.
    static let konfigurationsnamen: [String: String] = [
        "umwandlungNachtfenster": Einstellungen.CodingKeys.umwandlungNachtfenster.rawValue,
        "umwandlungReihenfolge": Einstellungen.CodingKeys.umwandlungReihenfolge.rawValue,
        "umwandlungGleichzeitig": Einstellungen.CodingKeys.umwandlungGleichzeitig.rawValue,
        "umwandlungJeTag": Einstellungen.CodingKeys.umwandlungenJeTag.rawValue,
        "umwandlungenJeTag": Einstellungen.CodingKeys.umwandlungenJeTag.rawValue,
        "sicherungTaeglich": Einstellungen.CodingKeys.sicherungTaeglich.rawValue,
        "untertitelAutomatisch": Einstellungen.CodingKeys.untertitelAutomatisch.rawValue,
        "untertitelJeTag": Einstellungen.CodingKeys.untertitelJeTag.rawValue,
        "sicherungOrdner": Einstellungen.CodingKeys.sicherungOrdner.rawValue,
        "sicherungBehalten": Einstellungen.CodingKeys.sicherungBehalten.rawValue,
        "tmdbSchluessel": EinstellungenAenderung.CodingKeys.tmdbSchluessel.rawValue,
        "standbildFreigabe": Einstellungen.CodingKeys.standbildFreigabe.rawValue,
        "begleittonAutomatisch": Einstellungen.CodingKeys.begleittonAutomatisch.rawValue,
    ]

    private func werte(_ api: [String: JSONWert]) -> Werte {
        var w = basis
        typealias K = Einstellungen.CodingKeys
        if let v = api[K.umwandlungNachtfenster.rawValue] { w.nachtfenster = v.text }
        if let v = api[K.umwandlungReihenfolge.rawValue]?.text { w.reihenfolge = v }
        if let v = api[K.umwandlungGleichzeitig.rawValue] { w.gleichzeitig = v.ganz }
        if let v = api[K.umwandlungenJeTag.rawValue] { w.jeTag = v.ganz }
        if let v = api[K.sicherungTaeglich.rawValue] { w.sicherung = v.text }
        if case let .bool(b)? = api[K.untertitelAutomatisch.rawValue] { w.untertitelAutomatisch = b }
        if let v = api[K.untertitelJeTag.rawValue] { w.untertitelJeTag = v.ganz }
        if let v = api[K.sicherungOrdner.rawValue]?.text { w.sicherungOrdner = v }
        if let v = api[K.sicherungBehalten.rawValue]?.ganz { w.sicherungBehalten = v }
        if let v = api[EinstellungenAenderung.CodingKeys.tmdbSchluessel.rawValue] { w.tmdbSchluessel = v.text }
        if w.tmdbSchluessel?.ohneRand(" ").isEmpty == true { w.tmdbSchluessel = nil }
        if case let .bool(b)? = api[K.standbildFreigabe.rawValue] { w.standbildFreigabe = b }
        if case let .bool(b)? = api[K.begleittonAutomatisch.rawValue] { w.begleittonAutomatisch = b }
        return w
    }

    private func anwenden(_ w: Werte) {
        katalog.umwandlungEinstellen(nachtfenster: w.nachtfenster.flatMap(Nachtfenster.init), reihenfolge: w.reihenfolge,
                                     gleichzeitig: w.gleichzeitig, jeTag: w.jeTag)
        katalog.untertitelEinstellen(automatisch: w.untertitelAutomatisch, jeTag: w.untertitelJeTag)
        katalog.standbildEinstellen(freigabe: w.standbildFreigabe)
        katalog.begleittonEinstellen(automatisch: w.begleittonAutomatisch)
        beiTmdb.withLockedValue { $0 }?(w.tmdbSchluessel)
    }

    /// Der TMDB-Schluessel, der jetzt gilt (API vor konfiguration.json); nil = TMDB aus.
    var tmdbSchluessel: String? { werte(zustand.withLockedValue { $0 }).tmdbSchluessel }

    func lesen(jetzt: Int64 = Posix.jetzt) -> Einstellungen {
        let api = zustand.withLockedValue { $0 }
        let w = werte(api)
        var herkunft: [String: String] = [:]
        for (konf, feld) in Self.konfigurationsnamen {
            // zwei Namen in konfiguration.json fuer ein Feld (umwandlungJeTag, alt umwandlungenJeTag)
            let wert = api[feld] != nil ? "api" : ausDatei.contains(konf) ? "konfiguration" : "standard"
            if herkunft[feld] == nil || herkunft[feld] == "standard" { herkunft[feld] = wert }
        }
        return Einstellungen(umwandlungNachtfenster: w.nachtfenster, umwandlungReihenfolge: w.reihenfolge, umwandlungGleichzeitig: w.gleichzeitig,
                             umwandlungenJeTag: w.jeTag, sicherungTaeglich: w.sicherung, sicherungLetzte: sicherungLetzte.withLockedValue { $0 },
                             naechsteSicherung: naechsteSicherung(w, jetzt: jetzt),
                             sicherungWiederhergestellt: sicherungWiederhergestellt.withLockedValue { $0 },
                             herkunft: herkunft,
                             nachtfensterOffen: w.nachtfenster.flatMap(Nachtfenster.init).map { $0.enthaelt(Nachtfenster.minute(jetzt)) },
                             sicherungGeprueft: sicherungGeprueft.withLockedValue { $0 },
                             einlesen: katalog.einlesenStand(), untertitelAutomatisch: w.untertitelAutomatisch,
                             untertitelJeTag: w.untertitelJeTag, sicherungOrdner: w.sicherungOrdner, sicherungBehalten: w.sicherungBehalten,
                             tmdbSchluesselGesetzt: w.tmdbSchluessel != nil, standbildFreigabe: w.standbildFreigabe,
                             begleittonAutomatisch: w.begleittonAutomatisch)
    }

    /// Ordner und Zahl der Staende, die jetzt gelten (API vor konfiguration.json); `Sicherung.taeglichStarten` liest
    /// sie vor jeder Sicherung.
    var sicherungZiel: (ordner: String?, behalten: Int) {
        let w = werte(zustand.withLockedValue { $0 })
        return (w.sicherungOrdner, w.sicherungBehalten)
    }

    private func naechsteSicherung(_ w: Werte, jetzt: Int64) -> String? {
        guard let laeuft = sicherungOrdner.withLockedValue({ $0 }) else { return nil }
        let ordner = w.sicherungOrdner ?? laeuft
        return Sicherung.naechste(minute: w.sicherung.flatMap(Einstellungen.uhrzeitMinute), jetzt: jetzt, letzte: Sicherung.letzte(ordner),
                                  gesetzt: sicherungGesetzt.withLockedValue { $0 }).map(Zeitformat.iso)
    }

    /// Minute des Tages (Ortszeit) der taeglichen Sicherung; nil = aus.
    var sicherungMinute: Int? {
        werte(zustand.withLockedValue { $0 }).sicherung.flatMap(Einstellungen.uhrzeitMinute)
    }

    enum Fehler: Error {
        /// Feld und Meldung fuer `400 ungueltige_anfrage`
        case ungueltig(String, Meldung)
        case nichtGespeichert(String)
    }

    /// Prueft und uebernimmt die Aenderung; gibt die geaenderten Felder zurueck (leer: nichts anders).
    @discardableResult
    func aendern(_ a: EinstellungenAenderung, zeit: Int64 = Posix.jetzt) throws -> [String] {
        typealias K = Einstellungen.CodingKeys
        if let (feld, m) = Einstellungen.fehler(a) { throw Fehler.ungueltig(feld, m) }
        // Ordner vor dem Sperren pruefen und anlegen (Dateisystem); nur mit Datenverzeichnis
        if case let .setzen(o) = a.sicherungOrdner, let daten, let standard = basis.sicherungOrdner,
           let m = Sicherung.ordnerTauglich(o, daten: daten, konfiguriert: standard) {
            throw Fehler.ungueltig(K.sicherungOrdner.rawValue, m)
        }
        return try zustand.withLockedValue { api in
            let vorher = api
            var neu = a.zuruecksetzen == true ? [:] : api
            func setze<T>(_ f: Feldaenderung<T>, _ k: K, _ wert: (T) -> JSONWert) {
                switch f {
                case .bleibt: break
                case .loeschen: neu[k.rawValue] = .null
                case let .setzen(w): neu[k.rawValue] = wert(w)
                }
            }
            setze(a.umwandlungNachtfenster, .umwandlungNachtfenster) { .text($0) }
            if let r = a.umwandlungReihenfolge { neu[K.umwandlungReihenfolge.rawValue] = .text(r) }
            setze(a.umwandlungGleichzeitig, .umwandlungGleichzeitig) { .ganz($0) }
            setze(a.umwandlungenJeTag, .umwandlungenJeTag) { .ganz($0) }
            setze(a.sicherungTaeglich, .sicherungTaeglich) { .text($0) }
            if let b = a.untertitelAutomatisch { neu[K.untertitelAutomatisch.rawValue] = .bool(b) }
            if let b = a.standbildFreigabe { neu[K.standbildFreigabe.rawValue] = .bool(b) }
            if let b = a.begleittonAutomatisch { neu[K.begleittonAutomatisch.rawValue] = .bool(b) }
            setze(a.untertitelJeTag, .untertitelJeTag) { .ganz($0) }
            // null: TMDB aus, auch wenn konfiguration.json einen Schluessel hat
            switch a.tmdbSchluessel {
            case .bleibt: break
            case .loeschen: neu[EinstellungenAenderung.CodingKeys.tmdbSchluessel.rawValue] = .null
            case let .setzen(t): neu[EinstellungenAenderung.CodingKeys.tmdbSchluessel.rawValue] = .text(t)
            }
            // null: wieder der Wert aus konfiguration.json (kein "aus")
            switch a.sicherungOrdner {
            case .bleibt: break
            case .loeschen: neu[K.sicherungOrdner.rawValue] = nil
            case let .setzen(o): neu[K.sicherungOrdner.rawValue] = .text(Posix.absolut(o))
            }
            switch a.sicherungBehalten {
            case .bleibt: break
            case .loeschen: neu[K.sicherungBehalten.rawValue] = nil
            case let .setzen(b): neu[K.sicherungBehalten.rawValue] = .ganz(b)
            }
            let alt = werte(vorher), jetzt = werte(neu)
            var geaendert: [String] = []
            if alt.nachtfenster != jetzt.nachtfenster { geaendert.append(K.umwandlungNachtfenster.rawValue) }
            if alt.reihenfolge != jetzt.reihenfolge { geaendert.append(K.umwandlungReihenfolge.rawValue) }
            if alt.gleichzeitig != jetzt.gleichzeitig { geaendert.append(K.umwandlungGleichzeitig.rawValue) }
            if alt.jeTag != jetzt.jeTag { geaendert.append(K.umwandlungenJeTag.rawValue) }
            if alt.untertitelAutomatisch != jetzt.untertitelAutomatisch { geaendert.append(K.untertitelAutomatisch.rawValue) }
            if alt.untertitelJeTag != jetzt.untertitelJeTag { geaendert.append(K.untertitelJeTag.rawValue) }
            if alt.sicherungOrdner != jetzt.sicherungOrdner { geaendert.append(K.sicherungOrdner.rawValue) }
            if alt.sicherungBehalten != jetzt.sicherungBehalten { geaendert.append(K.sicherungBehalten.rawValue) }
            if alt.standbildFreigabe != jetzt.standbildFreigabe { geaendert.append(K.standbildFreigabe.rawValue) }
            if alt.begleittonAutomatisch != jetzt.begleittonAutomatisch { geaendert.append(K.begleittonAutomatisch.rawValue) }
            if alt.tmdbSchluessel != jetzt.tmdbSchluessel { geaendert.append(EinstellungenAenderung.CodingKeys.tmdbSchluessel.rawValue) }
            if alt.sicherung != jetzt.sicherung {
                geaendert.append(K.sicherungTaeglich.rawValue)
                sicherungGesetzt.withLockedValue { $0 = zeit }
            }
            guard neu != vorher else { return geaendert }
            if let pfad {
                do {
                    if neu.isEmpty {
                        try Posix.loeschenPruefen(pfad)
                    } else {
                        try Zertifikat.schreibe(JSONWert.objekt(neu).jsonText(huebsch: true) + "\n", nach: pfad, rechte: 0o600)
                    }
                } catch let f as Fehler { throw f } catch { throw Fehler.nichtGespeichert("\(error)") }
            }
            api = neu
            anwenden(jetzt)
            return geaendert
        }
    }
}
