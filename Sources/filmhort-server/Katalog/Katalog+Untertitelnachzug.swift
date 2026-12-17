#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif
import FilmhortKern
import FilmhortProtokoll

/// `filmhort-server untertitel nachziehen` (Server-Sitzung 71, Owner 26.11.2026): die Regel der Zwangsuntertitel
/// (Katalog+Untertitelerkennung.swift, weniger als 4 Eintraege je zwei Minuten) auf schon erkannte Dateien anwenden.
/// Ohne `ausfuehren` nur die Liste; mit `ausfuehren` je erzwungener Datei ein Umbenennen nach `….forced.ocr.vtt` (nie
/// ueber eine vorhandene Datei; Rechte und Eigner bleiben, es ist dieselbe Datei) und am Auftrag `ergebnis` und der
/// neue Name in der Meldung. Auftraege, deren `ergebnis` schon gesetzt ist, bleiben unberuehrt.
extension Katalog {
    struct UntertitelNachzug: Sendable, Equatable {
        enum Art: String, Sendable { case umbenennen, unveraendert, fehlt, ungueltig }
        var auftrag: String
        var art: Art
        var pfad: String
        var eintraege: Int?
        var dauer: Double?
        var neu: String?
        var grund: String?

        /// Eine Zeile fuer die Ausgabe des Befehls.
        var zeile: String {
            let zahl: String
            if let eintraege {
                let laufzeit = dauer.map { "\(Int(($0 / 60).rounded())) min" } ?? "Laufzeit unbekannt"
                let je = dauer.flatMap { $0 > 0 ? Double(eintraege) / ($0 / 120) : nil }.map { ", \(Self.zweiStellen($0)) je 2 min" } ?? ""
                zahl = "\(eintraege) \(eintraege == 1 ? "Eintrag" : "Eintraege") in \(laufzeit)\(je)"
            } else {
                zahl = grund ?? ""
            }
            let ziel = neu.map { " -> \(Posix.dateiname($0))" } ?? ""
            let name = art.rawValue + String(repeating: " ", count: max(0, 12 - art.rawValue.count))
            return "\(name) \(auftrag)  \(zahl)  \(pfad)\(ziel)"
        }

        /// `0.70` (zwei Nachkommastellen, ohne Foundation: `String(format:)` fehlt unter Linux).
        static func zweiStellen(_ x: Double) -> String {
            let h = Int((x * 100).rounded())
            let rest = h % 100
            return "\(h / 100).\(rest < 10 ? "0" : "")\(rest)"
        }
    }

    /// Ohne `ausfuehren` liest es nur (Katalog und Dateien); mit benennt es um und schreibt die Auftraege.
    func untertitelNachziehen(ausfuehren: Bool) throws -> [UntertitelNachzug] {
        struct Kandidat { var n: Int64; var anlage: AuftragAnlage; var datei: String; var video: String; var dauer: Double? }
        let kandidaten = try db.mitSperre { () throws -> [Kandidat] in
            let s = try db.anweisung("""
                SELECT a.id, a.anlage, json_extract(a.meldung_werte, '$.datei'), d.quelle, d.pfad, f.technik
                FROM auftrag a JOIN fassung f ON f.id = a.fassung JOIN datei d ON d.id = f.ort
                WHERE a.art = 'untertitel_erkennen' AND a.status = 'fertig' AND a.ergebnis_info IS NULL ORDER BY a.id
                """)
            var r: [Kandidat] = []
            while try s.zeile() {
                guard let datei = s.textOderNil(2), let anlage = try? Self.ausJSON(AuftragAnlage.self, s.text(1)) else { continue }
                let technik = try? Self.ausJSON(Technik.self, s.text(5))
                r.append(Kandidat(n: s.zahl(0), anlage: anlage, datei: datei, video: s.text(3) + "/" + s.text(4), dauer: technik?.dauer))
            }
            return r
        }
        var r: [UntertitelNachzug] = []
        for k in kandidaten {
            let id = Self.auftragKennung(k.n)
            let pfad = Posix.elternordner(k.video) + "/" + k.datei
            guard Posix.info(pfad, folgeLinks: false) != nil else {
                r.append(.init(auftrag: id, art: .fehlt, pfad: pfad, grund: "Datei fehlt"))
                continue
            }
            let eintraege: Int
            do {
                eintraege = try Self.webvttGeprueft(Array(try Zertifikat.liesText(pfad).utf8), dauer: nil).eintraege
            } catch {
                r.append(.init(auftrag: id, art: .ungueltig, pfad: pfad, grund: "\(error)"))
                continue
            }
            let basis = Posix.dateiname(k.video).split(separator: ".", omittingEmptySubsequences: false).dropLast().joined(separator: ".")
            let schonErzwungen = Untertiteldateien.zuordnen(k.datei, basis: basis)?.erzwungen == true
            let erzwungen = Self.nurEinblendungen(eintraege: eintraege, dauer: k.dauer)
            var zeile = UntertitelNachzug(auftrag: id, art: .unveraendert, pfad: pfad, eintraege: eintraege, dauer: k.dauer)
            if erzwungen && !schonErzwungen {
                let sprache = k.anlage.parameter?["sprache"]?.text ?? "und"
                guard let ziel = Self.erkanntPfad(video: k.video, sprache: sprache, erzwungen: true) else {
                    r.append(.init(auftrag: id, art: .ungueltig, pfad: pfad, eintraege: eintraege, dauer: k.dauer, grund: "kein freier Name"))
                    continue
                }
                zeile.art = .umbenennen
                zeile.neu = ziel
            }
            if ausfuehren {
                if let ziel = zeile.neu { try Self.umbenennenOhneUeberschreiben(pfad, ziel) }
                do {
                    try schreibeNachzug(k.n, ergebnis: Auftrag.Ergebnis(erzwungen: erzwungen, eintraege: eintraege), datei: zeile.neu.map(Posix.dateiname))
                } catch {
                    // der Auftrag blieb, wie er war: die Datei zurueck auf ihren Namen
                    if let ziel = zeile.neu { try? Self.umbenennenOhneUeberschreiben(ziel, pfad) }
                    throw error
                }
            }
            r.append(zeile)
        }
        return r
    }

    private func schreibeNachzug(_ n: Int64, ergebnis: Auftrag.Ergebnis, datei: String?) throws {
        try db.mitSperre {
            if let datei {
                let m = Meldung("untertitel_erkannt", ["datei": .text(datei)])
                let u = try db.anweisung("UPDATE auftrag SET ergebnis_info = ?, meldung = ?, meldung_code = ?, meldung_werte = ? WHERE id = ?")
                u.binde(1, try Self.json(ergebnis)); u.binde(2, m.text); u.binde(3, m.code); u.binde(4, try Self.json(m.werte)); u.binde(5, n)
                try u.fertig()
            } else {
                let u = try db.anweisung("UPDATE auftrag SET ergebnis_info = ? WHERE id = ?")
                u.binde(1, try Self.json(ergebnis)); u.binde(2, n)
                try u.fertig()
            }
        }
    }

    /// `rename` ohne je eine vorhandene Datei zu ersetzen: per `link` (scheitert, wenn das Ziel da ist) und `unlink`;
    /// kann das Dateisystem keine harten Links, mit Pruefung davor und `rename`. Eigner und Rechte bleiben.
    static func umbenennenOhneUeberschreiben(_ von: String, _ nach: String) throws {
        if link(von, nach) == 0 {
            guard unlink(von) == 0 else { let e = errno; unlink(nach); throw PosixFehler.datei(von, e) }
            return
        }
        let e = errno
        guard e != EEXIST, Posix.info(nach, folgeLinks: false) == nil else { throw PosixFehler.datei(nach, EEXIST) }
        guard [EPERM, ENOTSUP, EOPNOTSUPP, EXDEV, EMLINK].contains(e) else { throw PosixFehler.datei(nach, e) }
        try Posix.umbenennen(von, nach)
    }
}
