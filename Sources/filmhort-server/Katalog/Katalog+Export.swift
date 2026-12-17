#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif
import FilmhortProtokoll

/// Zustand des Katalogs, den ein neues Einlesen nicht wiederherstellt: Zuordnungen und
/// Bestaetigungen (Identitaet), getrennte Paare, Profile, Fortschritt, Versatz und Merkliste je
/// Profil, Pruefberichte, Fassungen aus dem Umwandler und Auftraege; optional
/// Geraete und Tokens (`Zugang`). Fuer Sicherung und Umzug (`filmhort-server exportieren` /
/// `importieren`, `GET /export`). Technik, Dateien und Metadaten entstehen beim Einlesen und im
/// Abgleich neu und stehen nicht darin.
///
/// Ein Titel wird beim Import ueber die Orte seiner Originalfassungen wiedererkannt: Pfad relativ
/// zur Quelle und Playlist, sonst Dateiname, Groesse und Playlist (Quellen an anderer Stelle
/// eingehaengt, Ordner umbenannt).
struct Katalogexport: Codable, Sendable, Equatable {
    static let formatName = "filmhort-export"
    /// 2: Profile; Fortschritt, Versatz und Listen je Profil. Version 1 landet im Standardprofil.
    /// 3: Fassungen aus dem Umwandler (`ableitungen` je Titel) und Auftraege (`auftraege`).
    /// 4: Quelle je Ort, Technik und Kopfsumme je Fassung (`fassungen`), Abgleich und Metadaten je Titel,
    /// Serienabgleich; Teilexport einer Quelle (`quelle`). Fuer den Umzug einer Quelle auf einen zweiten
    /// Server (Server-Sitzung 21): dort kommt alles an, ohne Wikidata oder TMDB neu zu fragen.
    static let aktuelleVersion = 4

    struct Ort: Codable, Sendable, Hashable {
        /// Relativ zur Quelle
        var pfad: String
        /// Leer ohne Playlist (einzelne Datei)
        var playlist: String
        var groesse: Int64
        /// Ab Version 4: Kennung der Quelle (`qu-<name>`), zu der `pfad` relativ ist
        var quelle: String? = nil

        /// Ohne Quelle (Wiedererkennen wie vor Version 4)
        var ohneQuelle: Ort { Ort(pfad: pfad, playlist: playlist, groesse: groesse) }
    }

    /// Ab Version 4: eine Fassung mit ihrer Technik, damit der neue Server den Kopf nicht neu lesen muss
    /// (Abbilder auf einem Netzlaufwerk); `kopf` wie `datei.kopf` (Umzug erkennen).
    struct Fassungseintrag: Codable, Sendable, Equatable {
        var ort: Ort
        var rolle: String
        var art: String
        var technik: Technik
        var kopf: String?
        /// SHA-256 der ganzen Datei aus einem Scan mit `pruefsummen` (Server-Sitzung 27), wie `datei.sha256`.
        var sha256: String? = nil
    }

    /// Ab Version 4: Stand des Abgleichs je Titel (Kandidaten, Bilder); mit gleichem `stand` fragt der
    /// neue Server Wikidata und TMDB nicht neu.
    struct Abgleichseintrag: Codable, Sendable, Equatable {
        var stand: String
        var kandidaten: JSONWert
        var poster: String?
        var geprueft: Int64
        var hintergrund: String?
    }

    /// Ab Version 4: Metadaten je Titel (Genres, Beschreibung, Besetzung ...), wie geholt.
    struct Metadateneintrag: Codable, Sendable, Equatable {
        var stand: String
        var daten: JSONWert
        var geholt: Int64
    }

    /// Ab Version 4: Abgleich je Serie (Schluessel wie in `serienabgleich.serie`).
    struct Serienabgleichseintrag: Codable, Sendable, Equatable {
        var serie: String
        var stand: String
        var kandidat: JSONWert?
        var poster: String?
        var geprueft: Int64
        var hintergrund: String?
    }

    struct Fortschritt: Codable, Sendable, Equatable {
        var ort: Ort?
        var position: Double
        var dauer: Double?
        var gesehen: Bool
        var geaendert: Int64
        var geraet: Int64?
        /// Profilnummer im alten Katalog; fehlt in Version 1
        var profil: Int64?
    }

    struct Versatz: Codable, Sendable, Equatable {
        var ort: Ort
        var tonMs: Int64
        var untertitelMs: Int64
        var geaendert: Int64
        var geraet: Int64?
        var profil: Int64?
        enum CodingKeys: String, CodingKey { case ort, tonMs = "ton_ms", untertitelMs = "untertitel_ms", geaendert, geraet, profil }
    }

    struct Pruefbericht: Codable, Sendable, Equatable {
        var schluessel: String
        var geprueft: String
        /// Gepruefte Fassung
        var ort: Ort?
        var bericht: JSONWert
    }

    struct Titel: Codable, Sendable, Equatable {
        /// Nummer im alten Katalog (fuer `getrennt`)
        var nr: Int64
        var art: String
        var orte: [Ort]
        var identitaet: Identitaet
        /// Version 1: der eine Fortschritt (je Titel)
        var fortschritt: Fortschritt?
        /// Ab Version 2: je Profil
        var fortschritte: [Fortschritt]?
        var versatz: [Versatz]
        var pruefberichte: [Pruefbericht]
        /// Listen je Konto (Merkliste); fehlt in Dateien vor der Merkliste.
        var listen: [Listeneintrag]?
        /// Ab Version 3: Fassungen, die nicht Original sind (Ergebnisse des Umwandlers). Ein neues
        /// Einlesen haengt sie als eigene Titel ohne Bezug zum Original an.
        var ableitungen: [Ableitung]?
        /// Ab Version 4: alle Fassungen mit Technik (Originale und Ableitungen)
        var fassungen: [Fassungseintrag]? = nil
        var abgleich: Abgleichseintrag? = nil
        var metadaten: Metadateneintrag? = nil
    }

    struct Ableitung: Codable, Sendable, Equatable {
        /// Die abgeleitete Datei
        var ort: Ort
        /// Das Original, aus dem sie entstand
        var von: Ort?
        var rolle: String
        var bezeichnung: String?
    }

    /// Ab Version 3. Ein laufender Auftrag kommt als wartend zurueck (der Umwandler am alten Server
    /// kennt den neuen nicht).
    struct Auftragseintrag: Codable, Sendable, Equatable {
        var nr: Int64
        var art: String
        var status: String
        /// Titelnummer im alten Katalog
        var titel: Int64?
        /// Fassung, aus der umgewandelt wird
        var ort: Ort?
        /// `AuftragAnlage` wie gespeichert (titel_id und datei_id des alten Katalogs)
        var anlage: JSONWert
        var fortschritt: Double?
        var meldung: String?
        var angelegt: Int64
        var begonnen: Int64?
        var beendet: Int64?
        var bearbeiter: String?
        /// Ergebnisfassung
        var ergebnis: Ort?
    }

    struct Listeneintrag: Codable, Sendable, Equatable {
        var liste: String
        /// `pro-<n>` (Profil im alten Katalog); in Version 1 `ger-<n>` oder `tok-<n>`
        var konto: String
        var hinzugefuegt: Int64
    }

    struct Profil: Codable, Sendable, Equatable {
        var nr: Int64
        var name: String
        var farbe: String?
        var symbol: String?
        var fsk: Int?
        var ohneFskZeigen: Bool
        /// Gesalzener Hash der PIN (`salz:hash`), nie die PIN
        var pin: String?
        var standard: Bool
        var angelegt: Int64
        var geaendert: Int64?
        enum CodingKeys: String, CodingKey { case nr, name, farbe, symbol, fsk, ohneFskZeigen = "ohne_fsk_zeigen", pin, standard, angelegt, geaendert }
    }

    struct Zugangsdaten: Codable, Sendable, Equatable {
        struct Geraet: Codable, Sendable, Equatable {
            var id: Int64, name: String, art: String, plattform: String, client: String, angelegt: Int64
            var faehigkeiten: String?, zuletzt: Int64?
            /// Gewaehltes Profil (Nummer im alten Katalog)
            var profil: Int64?
        }
        struct Token: Codable, Sendable, Equatable {
            var id: Int64, name: String, geraet: Int64?, rechte: String
            /// SHA-256 des Geheimnisses; das Geheimnis selbst kennt der Server nicht
            var hash: String
            var angelegt: Int64, zuletzt: Int64?, bis: Int64?
            var profil: Int64?
        }
        /// Server-ID (`GET /server`), damit die Clients den Server nach dem Umzug wiedererkennen
        var serverId: String?
        var geraete: [Geraet]
        var tokens: [Token]
    }

    var format = formatName
    var version = aktuelleVersion
    var erstellt: String
    var programm: String
    var titel: [Titel]
    /// Paare alter Titelnummern, die verschiedene Filme sind
    var getrennt: [[Int64]]
    /// Fehlt in Version 1
    var profile: [Profil]?
    var zugang: Zugangsdaten?
    /// Fehlt vor Version 3
    var auftraege: [Auftragseintrag]?
    /// Ab Version 4: Teilexport nur dieser Quelle (`qu-<name>`), sonst nil
    var quelle: String? = nil
    var serienabgleich: [Serienabgleichseintrag]? = nil
}

/// Was ein Import getan hat (oder mit `probe` getan haette).
struct Importbericht: Codable, Sendable, Equatable {
    var titel = 0
    var wiedererkannt = 0
    /// Ueber Dateiname und Groesse statt Pfad
    var ueberName = 0
    var nichtGefunden: [String] = []
    var identitaeten = 0
    var fortschritte = 0
    var versaetze = 0
    var pruefberichte = 0
    var listen = 0
    var profile = 0
    var getrennt = 0
    /// Fassungen aus dem Umwandler wieder an ihrem Titel
    var ableitungen = 0
    var auftraege = 0
    /// Version 4: Abgleich und Metadaten je Titel, Abgleich je Serie (neu hier)
    var abgleiche = 0
    var metadaten = 0
    var serien = 0
    /// Fortschritt, Listen und Profile uebernommen (beim Teilexport nur mit `--mit-fortschritt`)
    var mitFortschritt = true
    /// Alte Titel, deren Fassungen jetzt in mehreren Titeln liegen
    var zusammengelegt = 0
    var probe = false
    /// Alte Profilnummer -> neue (fuer `Zugang.importieren`)
    var profilNummern: [Int64: Int64] = [:]

    enum CodingKeys: String, CodingKey {
        case titel, wiedererkannt, ueberName, nichtGefunden, identitaeten, fortschritte, versaetze, pruefberichte, listen, profile, getrennt, ableitungen, auftraege, zusammengelegt, probe
        case abgleiche, metadaten, serien, mitFortschritt
    }

    var zeilen: [String] {
        var r = ["\(titel) Titel in der Datei, \(wiedererkannt) wiedererkannt (\(ueberName) ueber Dateiname und Groesse)",
                 "\(identitaeten) Identitaeten, \(fortschritte) Fortschritte, \(versaetze) Versaetze, \(pruefberichte) Pruefberichte, \(listen) Listeneintraege, \(profile) Profile, \(getrennt) getrennte Paare, \(zusammengelegt) zusammengelegt",
                 "\(ableitungen) Fassungen aus dem Umwandler, \(auftraege) Auftraege",
                 "\(abgleiche) Abgleiche, \(metadaten) Metadaten, \(serien) Serien (ohne neue Anfrage an Wikidata und TMDB)"]
        if !mitFortschritt { r.append("ohne Fortschritt, Listen und Profile (Teilexport; mit --mit-fortschritt uebernehmen)") }
        if !nichtGefunden.isEmpty { r.append("nicht gefunden (\(nichtGefunden.count)): " + nichtGefunden.prefix(20).joined(separator: "; ")) }
        if probe { r.append("Probelauf: nichts geschrieben") }
        return r
    }
}

enum ImportFehler: Error, CustomStringConvertible {
    case format(String), zugangNichtLeer(Int)
    var description: String {
        switch self {
        case let .format(f): "keine Exportdatei von Filmhort (\(f))"
        case let .zugangNichtLeer(n): "Tokens nur in einen Server ohne Tokens uebernehmen (hier \(n)); ohne --mit-tokens importieren"
        }
    }
}

extension Katalog {
    /// Orte der Fassungen (alle Rollen), je Fassung.
    private func exportOrte() throws -> [Int64: (titel: Int64, ort: Katalogexport.Ort, rolle: String, quellpfad: String)] {
        let namen = try quellenNamen()
        let s = try db.anweisung("SELECT f.id, f.titel, d.pfad, f.playlist, d.groesse, f.rolle, d.quelle FROM fassung f JOIN datei d ON d.id = f.ort")
        var r: [Int64: (Int64, Katalogexport.Ort, String, String)] = [:]
        while try s.zeile() {
            r[s.zahl(0)] = (s.zahl(1), .init(pfad: s.text(2), playlist: s.text(3), groesse: s.zahl(4), quelle: namen[s.text(6)].map { "qu-" + $0 }),
                            s.text(5), s.text(6))
        }
        return r
    }

    /// Ohne Sperre: Name je Quellpfad. Die eingestellten Quellen; ohne (CLI `exportieren` neben dem Server)
    /// aus den Pfaden im Katalog wie beim Start (letzter Pfadteil).
    func quellenNamen() throws -> [String: String] {
        if !quellen.isEmpty { return Dictionary(quellen.map { ($0.pfad, $0.name) }, uniquingKeysWith: { a, _ in a }) }
        var pfade: [String] = []
        let s = try db.anweisung("SELECT DISTINCT quelle FROM datei ORDER BY quelle")
        while try s.zeile() { pfade.append(s.text(0)) }
        return Dictionary(Self.quellen(aus: pfade).map { ($0.pfad, $0.name) }, uniquingKeysWith: { a, _ in a })
    }

    /// Mit `quelle` ein Teilexport (Server-Sitzung 21): nur Titel mit einer Originalfassung in dieser Quelle,
    /// je Titel nur die Orte und Fassungen dort, Auftraege und getrennte Paare dieser Titel. Dateien, die
    /// fehlen (`datei.fehlt`, nach Ferienhaus verschoben und die Sidecar liegt noch da), gehoeren dazu.
    func exportieren(zugang: Katalogexport.Zugangsdaten? = nil, quelle: Quelle? = nil, jetzt: Int64 = Posix.jetzt) throws -> Katalogexport {
        try db.mitSperre {
            var orte = try exportOrte()
            if let quelle { orte = orte.filter { $0.value.quellpfad == quelle.pfad } }
            var titel: [Int64: Katalogexport.Titel] = [:]
            let t = try db.anweisung("SELECT id, art, identitaet FROM titel ORDER BY id")
            while try t.zeile() {
                titel[t.zahl(0)] = .init(nr: t.zahl(0), art: t.text(1), orte: [], identitaet: try Self.ausJSON(Identitaet.self, t.text(2)),
                                         fortschritt: nil, fortschritte: nil, versatz: [], pruefberichte: [])
            }
            for (_, o) in orte.sorted(by: { $0.key < $1.key }) where o.rolle == DateiRolle.original.rawValue {
                titel[o.titel]?.orte.append(o.ort)
            }
            if quelle != nil { titel = titel.filter { !$0.value.orte.isEmpty } }
            let fa = try db.anweisung("SELECT f.id, f.art, f.technik, d.kopf, d.sha256 FROM fassung f JOIN datei d ON d.id = f.ort ORDER BY f.id")
            while try fa.zeile() {
                guard let o = orte[fa.zahl(0)], titel[o.titel] != nil else { continue }
                let x = Katalogexport.Fassungseintrag(ort: o.ort, rolle: o.rolle, art: fa.text(1), technik: try Self.ausJSON(Technik.self, fa.text(2)),
                                                      kopf: fa.textOderNil(3), sha256: fa.textOderNil(4))
                titel[o.titel]!.fassungen = (titel[o.titel]!.fassungen ?? []) + [x]
            }
            let ab = try db.anweisung("SELECT titel, stand, kandidaten, poster, geprueft, hintergrund FROM abgleich")
            while try ab.zeile() {
                guard titel[ab.zahl(0)] != nil else { continue }
                titel[ab.zahl(0)]!.abgleich = .init(stand: ab.text(1), kandidaten: try Self.ausJSON(JSONWert.self, ab.text(2)), poster: ab.textOderNil(3),
                                                    geprueft: ab.zahl(4), hintergrund: ab.textOderNil(5))
            }
            let me = try db.anweisung("SELECT titel, stand, daten, geholt FROM metadaten")
            while try me.zeile() {
                guard titel[me.zahl(0)] != nil else { continue }
                titel[me.zahl(0)]!.metadaten = .init(stand: me.text(1), daten: try Self.ausJSON(JSONWert.self, me.text(2)), geholt: me.zahl(3))
            }
            var serien: [Katalogexport.Serienabgleichseintrag] = []
            let se = try db.anweisung("SELECT serie, stand, kandidat, poster, geprueft, hintergrund FROM serienabgleich ORDER BY serie")
            while try se.zeile() {
                serien.append(.init(serie: se.text(0), stand: se.text(1), kandidat: try se.textOderNil(2).map { try Self.ausJSON(JSONWert.self, $0) },
                                    poster: se.textOderNil(3), geprueft: se.zahl(4), hintergrund: se.textOderNil(5)))
            }
            let f = try db.anweisung("SELECT titel, fassung, position, dauer, gesehen, geaendert, geraet, profil FROM fortschritt ORDER BY titel, profil")
            while try f.zeile() {
                guard titel[f.zahl(0)] != nil else { continue }
                let x = Katalogexport.Fortschritt(ort: f.zahlOderNil(1).flatMap { orte[$0]?.ort }, position: f.kommazahlOderNil(2) ?? 0,
                                                  dauer: f.kommazahlOderNil(3), gesehen: f.zahl(4) != 0, geaendert: f.zahl(5), geraet: f.zahlOderNil(6),
                                                  profil: f.zahl(7))
                titel[f.zahl(0)]!.fortschritte = (titel[f.zahl(0)]!.fortschritte ?? []) + [x]
            }
            let l = try db.anweisung("SELECT titel, liste, konto, hinzugefuegt FROM liste_eintrag ORDER BY titel, liste, konto")
            while try l.zeile() {
                let x = Katalogexport.Listeneintrag(liste: l.text(1), konto: l.text(2), hinzugefuegt: l.zahl(3))
                if titel[l.zahl(0)] != nil { titel[l.zahl(0)]!.listen = (titel[l.zahl(0)]!.listen ?? []) + [x] }
            }
            let v = try db.anweisung("SELECT fassung, ton_ms, untertitel_ms, geaendert, geraet, profil FROM versatz ORDER BY fassung, profil")
            while try v.zeile() {
                guard let o = orte[v.zahl(0)] else { continue }
                titel[o.titel]?.versatz.append(.init(ort: o.ort, tonMs: v.zahl(1), untertitelMs: v.zahl(2), geaendert: v.zahl(3), geraet: v.zahlOderNil(4),
                                                     profil: v.zahl(5)))
            }
            let profile = try profileRoh().map {
                Katalogexport.Profil(nr: $0.nummer, name: $0.name, farbe: $0.farbe, symbol: $0.symbol, fsk: $0.fsk, ohneFskZeigen: $0.ohneFskZeigen,
                                     pin: $0.pin, standard: $0.standard, angelegt: $0.angelegt, geaendert: $0.geaendert)
            }
            let p = try db.anweisung("SELECT titel, schluessel, geprueft_am, bericht FROM pruefbericht ORDER BY id")
            while try p.zeile() {
                let b = try Self.ausJSON(JSONWert.self, p.text(3))
                let fassung = b["datei_id"]?.text.flatMap { Zugang.nummer($0, praefix: "dat-") }
                titel[p.zahl(0)]?.pruefberichte.append(.init(schluessel: p.text(1), geprueft: p.text(2), ort: fassung.flatMap { orte[$0]?.ort }, bericht: b))
            }
            let a = try db.anweisung("SELECT id, titel, rolle, bezeichnung, abgeleitet_von FROM fassung WHERE rolle <> ? ORDER BY id")
            a.binde(1, DateiRolle.original.rawValue)
            while try a.zeile() {
                guard titel[a.zahl(1)] != nil, let o = orte[a.zahl(0)] else { continue }
                let x = Katalogexport.Ableitung(ort: o.ort, von: a.zahlOderNil(4).flatMap { orte[$0]?.ort }, rolle: a.text(2), bezeichnung: a.textOderNil(3))
                titel[a.zahl(1)]!.ableitungen = (titel[a.zahl(1)]!.ableitungen ?? []) + [x]
            }
            var auftraege: [Katalogexport.Auftragseintrag] = []
            let au = try db.anweisung("""
                SELECT id, art, status, titel, fassung, anlage, fortschritt, meldung, angelegt, begonnen, beendet, bearbeiter, ergebnis
                FROM auftrag ORDER BY id
                """)
            while try au.zeile() {
                if quelle != nil, au.zahlOderNil(3).map({ titel[$0] == nil }) ?? true { continue }
                auftraege.append(.init(nr: au.zahl(0), art: au.text(1), status: au.text(2), titel: au.zahlOderNil(3),
                                       ort: au.zahlOderNil(4).flatMap { orte[$0]?.ort }, anlage: try Self.ausJSON(JSONWert.self, au.text(5)),
                                       fortschritt: au.kommazahlOderNil(6), meldung: au.textOderNil(7), angelegt: au.zahl(8),
                                       begonnen: au.zahlOderNil(9), beendet: au.zahlOderNil(10), bearbeiter: au.textOderNil(11),
                                       ergebnis: au.zahlOderNil(12).flatMap { orte[$0]?.ort }))
            }
            return Katalogexport(erstellt: Zeitformat.iso(jetzt), programm: "\(Produkt.name) \(Produkt.version)",
                                 titel: titel.values.sorted { $0.nr < $1.nr },
                                 getrennt: try getrenntePaare().filter { titel[$0.a] != nil && titel[$0.b] != nil }.map { [$0.a, $0.b] }
                                    .sorted { $0.lexicographicallyPrecedes($1) },
                                 profile: profile, zugang: zugang, auftraege: auftraege, quelle: quelle?.id,
                                 serienabgleich: serien.isEmpty ? nil : serien)
        }
    }

    struct ImportProbe: Error {}

    /// Uebernimmt einen Export in den (frisch eingelesenen) Katalog. `probe`: alles in einer
    /// Transaktion, die am Ende zurueckgerollt wird. Zugang (Tokens) macht `Zugang.importieren`.
    /// `zuordnung`: Quelle des Exports -> Ordner hier (`--quelle-von`). `mitFortschritt` (Standard: ja, beim
    /// Teilexport einer Quelle nur mit `--mit-fortschritt`): Fortschritt, Listen und Profile.
    func importieren(_ e: Katalogexport, probe: Bool = false, mitGeraeten: Bool = false, zuordnung: [String: String] = [:],
                     mitFortschritt: Bool? = nil, jetzt: Int64 = Posix.jetzt) throws -> Importbericht {
        let mitFortschritt = mitFortschritt ?? (e.quelle == nil)
        guard e.format == Katalogexport.formatName, e.version <= Katalogexport.aktuelleVersion else {
            throw ImportFehler.format("\(e.format) \(e.version)")
        }
        var r = Importbericht(titel: e.titel.count, probe: probe)
        r.mitFortschritt = mitFortschritt
        // Zielorte vor der Sperre (zielort liest die Quellen unter der Sperre)
        var ziele: [Katalogexport.Ort: (quelle: String, pfad: String)] = [:]
        for t in e.titel {
            let alle = t.orte + (t.fassungen ?? []).map(\.ort) + (t.ableitungen ?? []).flatMap { [$0.ort] + ($0.von.map { [$0] } ?? []) }
                + t.versatz.map(\.ort) + t.pruefberichte.compactMap(\.ort) + (t.fortschritte ?? []).compactMap(\.ort)
            for o in alle where ziele[o] == nil { if let z = zielort(o, zuordnung: zuordnung) { ziele[o] = z } }
        }
        for a in e.auftraege ?? [] {
            for o in [a.ort, a.ergebnis].compactMap({ $0 }) where ziele[o] == nil { if let z = zielort(o, zuordnung: zuordnung) { ziele[o] = z } }
        }
        var mehrfach: [[Int64]] = []
        var geaendert: [Int64] = []
        do {
            try db.mitSperre {
                try db.transaktion {
                    let orte = try exportOrte()
                    let profile = mitFortschritt ? try profileImportieren(e.profile ?? [], jetzt: jetzt)
                        : (nummern: [Int64: Int64](), standard: try standardNummerRoh() ?? 1)
                    r.profile = mitFortschritt ? e.profile?.count ?? 0 : 0
                    r.profilNummern = profile.nummern
                    /// Neue Profilnummer; unbekannt oder Version 1: das Standardprofil
                    func profil(_ alt: Int64?) -> Int64 { alt.flatMap { profile.nummern[$0] } ?? profile.standard }
                    func konto(_ alt: String) -> String { "pro-\(profil(Zugang.nummer(alt, praefix: "pro-")))" }
                    var nachPfad: [Katalogexport.Ort: Int64] = [:]
                    var nachName: [String: [Int64]] = [:]
                    var nachVoll: [String: Int64] = [:]
                    func name(_ o: Katalogexport.Ort) -> String { "\(o.pfad.split(separator: "/").last ?? "")|\(o.playlist)|\(o.groesse)" }
                    func voll(_ quelle: String, _ pfad: String, _ o: Katalogexport.Ort) -> String { "\(quelle)\u{0}\(pfad)\u{0}\(o.playlist)\u{0}\(o.groesse)" }
                    for (fassung, o) in orte {
                        nachPfad[o.ort.ohneQuelle] = fassung
                        nachName[name(o.ort), default: []].append(fassung)
                        nachVoll[voll(o.quellpfad, o.ort.pfad, o.ort)] = fassung
                    }
                    func finde(_ o: Katalogexport.Ort) -> (Int64, ueberName: Bool)? {
                        // Version 4: Quelle (oder ihre Zuordnung) und Pfad darin
                        if let z = ziele[o], let f = nachVoll[voll(z.quelle, z.pfad, o)] { return (f, false) }
                        if let f = nachPfad[o.ohneQuelle] { return (f, false) }
                        // gleicher relativer Pfad, andere Groesse: nicht dieselbe Datei
                        if let l = nachName[name(o)], l.count == 1 { return (l[0], true) }
                        return nil
                    }
                    var neueNummer: [Int64: Int64] = [:]
                    /// Titel, die eine Ableitung abgegeben haben (beim Einlesen als eigener Titel angelegt)
                    var abgegeben: Set<Int64> = []
                    let ableitung = try db.anweisung("UPDATE fassung SET titel = ?, rolle = ?, abgeleitet_von = ?, bezeichnung = ? WHERE id = ?")
                    let identitaet = try db.anweisung("UPDATE titel SET identitaet = ?, art = ?, version = version + 1, geaendert = ? WHERE id = ?")
                    for t in e.titel {
                        let treffer = t.orte.compactMap(finde)
                        let neu = Array(Set(treffer.compactMap { orte[$0.0]?.titel })).sorted()
                        guard let ziel = neu.first else {
                            r.nichtGefunden.append(t.identitaet.titel + (t.orte.first.map { " (\($0.pfad))" } ?? ""))
                            continue
                        }
                        r.wiedererkannt += 1
                        if treffer.contains(where: \.ueberName) { r.ueberName += 1 }
                        neueNummer[t.nr] = ziel
                        if neu.count > 1 { mehrfach.append(neu) }
                        for n in neu {
                            guard let (alt, altArt, _) = try titelRoh(n), alt != t.identitaet || altArt.rawValue != t.art else { continue }
                            identitaet.zuruecksetzen()
                            identitaet.binde(1, try Self.json(t.identitaet)); identitaet.binde(2, t.art); identitaet.binde(3, jetzt); identitaet.binde(4, n)
                            try identitaet.fertig()
                            r.identitaeten += 1
                            geaendert.append(n)
                        }
                        for f in mitFortschritt ? t.fortschritte ?? t.fortschritt.map { [$0] } ?? [] : [] {
                            let s = try db.anweisung("""
                                INSERT OR REPLACE INTO fortschritt (titel, fassung, position, dauer, gesehen, geaendert, geraet, profil) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                                """)
                            s.binde(1, ziel); s.binde(2, f.ort.flatMap(finde)?.0); s.binde(3, f.position); s.binde(4, f.dauer)
                            s.binde(5, Int64(f.gesehen ? 1 : 0)); s.binde(6, f.geaendert); s.binde(7, mitGeraeten ? f.geraet : nil); s.binde(8, profil(f.profil))
                            try s.fertig()
                            r.fortschritte += 1
                        }
                        // Listen haengen am Profil; Version 1 (Geraet oder Token) landet im Standardprofil
                        for x in mitFortschritt ? t.listen ?? [] : [] {
                            let s = try db.anweisung("INSERT OR IGNORE INTO liste_eintrag (liste, konto, titel, hinzugefuegt) VALUES (?, ?, ?, ?)")
                            s.binde(1, x.liste); s.binde(2, konto(x.konto)); s.binde(3, ziel); s.binde(4, x.hinzugefuegt)
                            try s.fertig()
                            r.listen += 1
                        }
                        for v in t.versatz {
                            guard let (fassung, _) = finde(v.ort) else { continue }
                            let s = try db.anweisung("INSERT OR REPLACE INTO versatz (fassung, ton_ms, untertitel_ms, geaendert, geraet, profil) VALUES (?, ?, ?, ?, ?, ?)")
                            s.binde(1, fassung); s.binde(2, v.tonMs); s.binde(3, v.untertitelMs); s.binde(4, v.geaendert); s.binde(5, mitGeraeten ? v.geraet : nil)
                            s.binde(6, profil(v.profil))
                            try s.fertig()
                            r.versaetze += 1
                        }
                        for a in t.ableitungen ?? [] {
                            guard let (fassung, _) = finde(a.ort) else {
                                r.nichtGefunden.append(t.identitaet.titel + " (\(a.ort.pfad))")
                                continue
                            }
                            if let vorher = orte[fassung]?.titel, vorher != ziel { abgegeben.insert(vorher) }
                            ableitung.zuruecksetzen()
                            ableitung.binde(1, ziel); ableitung.binde(2, a.rolle); ableitung.binde(3, a.von.flatMap(finde)?.0)
                            ableitung.binde(4, a.bezeichnung); ableitung.binde(5, fassung)
                            try ableitung.fertig()
                            r.ableitungen += 1
                            geaendert.append(ziel)
                        }
                        // Abgleich und Metadaten (Version 4): der neue Server fragt Wikidata und TMDB nicht neu
                        if let a = t.abgleich {
                            let s = try db.anweisung("INSERT OR REPLACE INTO abgleich (titel, stand, kandidaten, poster, geprueft, hintergrund) VALUES (?, ?, ?, ?, ?, ?)")
                            s.binde(1, ziel); s.binde(2, a.stand); s.binde(3, a.kandidaten.jsonText()); s.binde(4, a.poster); s.binde(5, a.geprueft)
                            s.binde(6, a.hintergrund)
                            try s.fertig()
                            r.abgleiche += 1
                        }
                        if let m = t.metadaten {
                            let s = try db.anweisung("INSERT OR REPLACE INTO metadaten (titel, stand, daten, geholt) VALUES (?, ?, ?, ?)")
                            s.binde(1, ziel); s.binde(2, m.stand); s.binde(3, m.daten.jsonText()); s.binde(4, m.geholt)
                            try s.fertig()
                            r.metadaten += 1
                        }
                        for p in t.pruefberichte {
                            var b = p.bericht
                            let fassung = p.ort.flatMap(finde)?.0
                            if case .objekt(var o) = b {
                                o["datei_id"] = fassung.map { .text(Self.dateiKennung($0)) } ?? o["datei_id"]
                                o["titel_id"] = nil
                                o["id"] = nil
                                b = .objekt(o)
                            }
                            let s = try db.anweisung("INSERT OR REPLACE INTO pruefbericht (titel, schluessel, geprueft_am, bericht) VALUES (?, ?, ?, ?)")
                            s.binde(1, ziel); s.binde(2, p.schluessel); s.binde(3, p.geprueft); s.binde(4, b.jsonText())
                            try s.fertig()
                            r.pruefberichte += 1
                        }
                    }
                    // Titel, die nur aus einer Ableitung bestanden, fallen weg (wie nach dem Einlesen)
                    for n in abgegeben {
                        let rest = try db.anweisung("SELECT 1 FROM fassung WHERE titel = ? LIMIT 1")
                        rest.binde(1, n)
                        guard try !rest.zeile() else { continue }
                        for tabelle in ["fortschritt", "liste_eintrag", "abgleich", "metadaten", "pruefbericht"] {
                            try db.ausfuehren("DELETE FROM \(tabelle) WHERE titel = \(n)")
                        }
                        try db.ausfuehren("DELETE FROM titel WHERE id = \(n)")
                    }
                    // Auftraege: Titel und Fassungen ueber die Orte; ein zweiter Import legt nichts doppelt an
                    let gleich = try db.anweisung("SELECT 1 FROM auftrag WHERE art = ? AND fassung = ? AND angelegt = ? LIMIT 1")
                    for a in e.auftraege ?? [] {
                        guard let alt = a.titel, let tz = neueNummer[alt], let (fassung, _) = a.ort.flatMap(finde) else { continue }
                        gleich.zuruecksetzen(); gleich.binde(1, a.art); gleich.binde(2, fassung); gleich.binde(3, a.angelegt)
                        guard try !gleich.zeile() else { continue }
                        var anlage = a.anlage
                        if case .objekt(var o) = anlage {
                            o["titel_id"] = .text(Self.titelKennung(tz))
                            o["datei_id"] = .text(Self.dateiKennung(fassung))
                            anlage = .objekt(o)
                        }
                        let laeuft = a.status == AuftragStatus.laeuft.rawValue
                        let s = try db.anweisung("""
                            INSERT INTO auftrag (art, status, titel, fassung, anlage, fortschritt, meldung, angelegt, begonnen, beendet, bearbeiter, ergebnis)
                            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                            """)
                        s.binde(1, a.art); s.binde(2, laeuft ? AuftragStatus.wartet.rawValue : a.status); s.binde(3, tz); s.binde(4, fassung)
                        s.binde(5, anlage.jsonText()); s.binde(6, laeuft ? 0 : a.fortschritt); s.binde(7, laeuft ? Self.warteMeldung.text : a.meldung)
                        s.binde(8, a.angelegt); s.binde(9, laeuft ? nil : a.begonnen); s.binde(10, a.beendet)
                        s.binde(11, laeuft ? nil : a.bearbeiter); s.binde(12, a.ergebnis.flatMap(finde)?.0)
                        try s.fertig()
                        r.auftraege += 1
                    }
                    // Serien: was hier schon abgeglichen ist, bleibt
                    let se = try db.anweisung("INSERT OR IGNORE INTO serienabgleich (serie, stand, kandidat, poster, geprueft, hintergrund) VALUES (?, ?, ?, ?, ?, ?)")
                    for x in e.serienabgleich ?? [] {
                        se.zuruecksetzen()
                        se.binde(1, x.serie); se.binde(2, x.stand); se.binde(3, x.kandidat?.jsonText()); se.binde(4, x.poster); se.binde(5, x.geprueft)
                        se.binde(6, x.hintergrund)
                        try se.fertig()
                        r.serien += db.geaenderteZeilen
                    }
                    let g = try db.anweisung("INSERT OR IGNORE INTO getrennt (a, b) VALUES (?, ?)")
                    for paar in e.getrennt where paar.count == 2 {
                        guard let a = neueNummer[paar[0]], let b = neueNummer[paar[1]], a != b else { continue }
                        g.zuruecksetzen(); g.binde(1, min(a, b)); g.binde(2, max(a, b))
                        try g.fertig()
                        r.getrennt += 1
                    }
                    if probe { throw ImportProbe() }
                }
            }
        } catch is ImportProbe {
            db.mitSperre { profilSpeicher = nil }
            return r
        } catch {
            db.mitSperre { profilSpeicher = nil }   // zurueckgerollte Profile nicht im Speicher behalten
            throw error
        }
        // Fassungen eines alten Titels liegen jetzt in mehreren: wie "gleiche Filme zusammenlegen"
        for ids in mehrfach {
            if case .zusammengelegt = try gleicheFilmeEntscheiden(ids, zusammenlegen: true) { r.zusammengelegt += 1 }
        }
        db.mitSperre { profilSpeicher = nil }
        vergessen()
        for n in Set(geaendert) { sidecarsSchreiben(titel: n) }
        return r
    }
}

extension Katalog {
    /// Ohne Sperre, in der Transaktion des Imports. Das Standardprofil der Datei uebernimmt das
    /// Standardprofil hier (Name, Farbe, Freigabe, PIN); ein anderes Profil mit gleichem Namen wird
    /// wiederverwendet (zweiter Import), sonst neu angelegt.
    func profileImportieren(_ alle: [Katalogexport.Profil], jetzt: Int64) throws -> (nummern: [Int64: Int64], standard: Int64) {
        profilSpeicher = nil
        guard let std = try standardNummerRoh() else { throw KatalogFehler.sqlite("kein Standardprofil") }
        let vorhanden = Dictionary(try profileRoh().filter { !$0.standard }.map { ($0.name, $0.nummer) }, uniquingKeysWith: { a, _ in a })
        var nummern: [Int64: Int64] = [:]
        for p in alle {
            func binde(_ s: Anweisung) {
                s.binde(1, p.name); s.binde(2, p.farbe); s.binde(3, p.symbol); s.binde(4, p.fsk.map(Int64.init))
                s.binde(5, Int64(p.ohneFskZeigen ? 1 : 0)); s.binde(6, p.pin); s.binde(7, p.angelegt); s.binde(8, p.geaendert ?? jetzt)
            }
            if p.standard {
                let s = try db.anweisung("UPDATE profil SET name = ?, farbe = ?, symbol = ?, fsk = ?, ohne_fsk_zeigen = ?, pin = ?, angelegt = ?, geaendert = ? WHERE id = ?")
                binde(s); s.binde(9, std)
                try s.fertig()
                nummern[p.nr] = std
            } else if let n = vorhanden[p.name] {
                nummern[p.nr] = n
            } else {
                let s = try db.anweisung("INSERT INTO profil (name, farbe, symbol, fsk, ohne_fsk_zeigen, pin, angelegt, geaendert) VALUES (?, ?, ?, ?, ?, ?, ?, ?)")
                binde(s)
                try s.fertig()
                nummern[p.nr] = db.letzteZeile
            }
        }
        profilSpeicher = nil
        return (nummern, std)
    }
}

extension Katalogexport {
    /// Eingerueckt und sortiert, damit zwei Sicherungen sich mit diff vergleichen lassen.
    func text() throws -> String {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try e.encode(self), as: UTF8.self) + "\n"
    }

    static func aus(_ text: String) throws -> Katalogexport {
        do { return try JSONDecoder().decode(Katalogexport.self, from: Data(text.utf8)) } catch {
            throw ImportFehler.format("\(error)".prefix(200).description)
        }
    }

    /// Fassungen aus dem Umwandler (stehen je Titel unter `ableitungen`, nicht oben in der Datei).
    var ableitungenAnzahl: Int { titel.reduce(0) { $0 + ($1.ableitungen?.count ?? 0) } }

    /// Eine Zeile fuer CLI, Log und Audit: "512 Titel, 2 Fassungen aus dem Umwandler, 4 Auftraege".
    /// Wer die Datei mit jq prueft, findet die Fassungen unter `.titel[].ableitungen`.
    var zusammenfassung: String {
        "\(titel.count) Titel, \(ableitungenAnzahl) Fassungen aus dem Umwandler, \(auftraege?.count ?? 0) Auftraege"
    }

    /// Dateiname fuer `Content-Disposition` und die Voreinstellung der CLI.
    static func dateiname(_ jetzt: Int64) -> String {
        "\(Produkt.kennung)-export-" + Zeitformat.iso(jetzt).prefix(10) + ".json"
    }
}

// MARK: Eine Quelle auf einen zweiten Server (Server-Sitzung 21, Auftrag 15 Schritt 2)
//
// `importieren --quelle-von qu-alt=/pfad/neu`: Orte der Quelle `qu-alt` liegen jetzt unter `/pfad/neu`
// (eine Quelle dieses Servers oder ein Ordner darin). Vor dem Einlesen merkt sich der Katalog je Datei die
// Fassungen aus dem Export (`vorgaben`); findet das Einlesen dort eine Datei gleicher Groesse ohne
// Fassungen, legt es Titel und Fassungen mit der Technik aus dem Export an, statt den Kopf zu lesen
// (Abbilder auf einem Netzlaufwerk), und uebernimmt die Kopfsumme.

extension Katalog {
    /// Fassungen einer Datei aus dem Export.
    struct Vorgabe: Sendable {
        var nr: Int64
        var art: TitelArt
        var identitaet: Identitaet
        var playlist: String
        var rolle: DateiRolle
        var dateiArt: DateiArt
        var technik: Technik
        var groesse: Int64
        var kopf: String?
        var sha256: String? = nil
    }

    /// Wo ein Ort aus dem Export hier liegt: Quellpfad und Pfad relativ dazu. Mit Zuordnung (`qu-alt` ->
    /// Ordner) die Quelle, in der der Ordner liegt (laengster Treffer); sonst die Quelle gleichen Namens.
    /// Ohne beides nil (Wiedererkennen nur ueber den relativen Pfad wie vor Version 4).
    func zielort(_ o: Katalogexport.Ort, zuordnung: [String: String]) -> (quelle: String, pfad: String)? {
        guard let q = o.quelle else { return nil }
        let alle = db.mitSperre { quellen }
        if let roh = zuordnung[q] {
            let ordner = roh.hasSuffix("/") ? String(roh.dropLast()) : roh
            guard let s = alle.filter({ ordner == $0.pfad || ordner.hasPrefix($0.pfad + "/") }).max(by: { $0.pfad.count < $1.pfad.count })
            else { return nil }
            let unter = ordner == s.pfad ? "" : String(ordner.dropFirst(s.pfad.count + 1)) + "/"
            // Ergebnisse des Umwandlers liegen in `.umwandlungen` der Wurzel, relativ zum Original darunter
            let u = Posix.umwandlungsordner + "/"
            if o.pfad.hasPrefix(u) { return (s.pfad, u + unter + o.pfad.dropFirst(u.count)) }
            return (s.pfad, unter + o.pfad)
        }
        guard let s = alle.first(where: { $0.id == q }) else { return nil }
        return (s.pfad, o.pfad)
    }

    /// Vor dem Einlesen des Imports: Vorgaben je Datei (voller Pfad) aus den Fassungen des Exports.
    /// Liefert die Zahl der Dateien.
    @discardableResult
    func vorgabenSetzen(_ e: Katalogexport, zuordnung: [String: String]) -> Int {
        var v: [String: [Vorgabe]] = [:]
        for t in e.titel {
            for f in t.fassungen ?? [] {
                guard let z = zielort(f.ort, zuordnung: zuordnung) else { continue }
                v[z.quelle + "/" + z.pfad, default: []].append(Vorgabe(
                    nr: t.nr, art: TitelArt(rawValue: t.art), identitaet: t.identitaet, playlist: f.ort.playlist,
                    rolle: DateiRolle(rawValue: f.rolle), dateiArt: DateiArt(rawValue: f.art), technik: f.technik,
                    groesse: f.ort.groesse, kopf: f.kopf, sha256: f.sha256))
            }
        }
        db.mitSperre { vorgaben = v; vorgabeTitel = [:] }
        return v.count
    }

    /// In `nachziehen`: eine Datei ohne Fassungen mit Vorgabe gleicher Groesse bekommt Titel und Fassungen
    /// aus dem Export (ein Titel des Exports wird hier einmal angelegt, auch wenn seine Fassungen in
    /// mehreren Dateien liegen). nil ohne passende Vorgabe; sonst die Zahl neuer Titel.
    func ausVorgabe(_ o: Ort) throws -> [Int64]? {
        try db.mitSperre { () throws -> [Int64]? in
            guard let v = vorgaben[o.vollerPfad], v.allSatisfy({ $0.groesse == Int64(o.groesse) }) else { return nil }
            let leer = try db.anweisung("SELECT 1 FROM fassung WHERE ort = ? LIMIT 1")
            leer.binde(1, o.id)
            guard try !leer.zeile() else { return nil }
            vorgaben[o.vollerPfad] = nil
            let jetzt = Posix.jetzt
            let neue = try db.transaktion { () throws -> [Int64] in
                var neue: [Int64] = []
                for x in v {
                    let tid: Int64
                    if let t = vorgabeTitel[x.nr] { tid = t } else {
                        tid = try titelAnlegen(art: x.art, x.identitaet, jetzt: jetzt)
                        vorgabeTitel[x.nr] = tid
                        neue.append(tid)
                    }
                    try fassungAnlegen(titel: tid, ort: o.id, playlist: x.playlist, rolle: x.rolle, art: x.dateiArt, technik: x.technik)
                }
                let s = try db.anweisung("UPDATE datei SET technik_stand = (groesse || '-' || geaendert), kopf = coalesce(?, kopf), sha256 = coalesce(?, sha256) WHERE id = ?")
                s.binde(1, v.compactMap(\.kopf).first); s.binde(3, o.id)
                if let h = v.compactMap(\.sha256).first { s.binde(2, h) }
                try s.fertig()
                return neue
            }
            vergessenOhneSperre(titel: neue)
            logger.info("\(o.pfad): Technik und \(v.count) Fassungen aus dem Export, Kopf nicht gelesen")
            return neue
        }
    }
}
