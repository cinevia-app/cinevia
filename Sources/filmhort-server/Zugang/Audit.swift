import FilmhortProtokoll
import Foundation
import NIOConcurrencyHelpers

/// Audit-Log: Kopplung, Token, Widerruf, Zuordnungsaenderungen, Export. Eine JSON-Zeile je Eintrag.
///
/// Auf der Platte (Server-Sitzung 42, docs/betrieb.md "Was der Pi schreibt"): der Server haengt nur an
/// `<daten>/audit.jsonl` an und schreibt nie um. Ist der Abschnitt gross (ein Sechzehntel der Grenze) oder alt
/// (ein Zwoelftel der Frist) genug, benennt er ihn in `audit-<Zeit des letzten Eintrags>-<Zeilen>.jsonl` um und
/// beginnt einen neuen. Weg faellt immer ein ganzer, der aelteste Abschnitt: wenn sein letzter Eintrag aelter ist
/// als `tage`, oder solange alles zusammen mehr als `bytes` belegt. So kostet die Grenze die Karte keinen
/// einzigen zusaetzlichen Schreibvorgang (frueher: alle 1000 Eintraege die ganze Datei neu), und tausend
/// Fehlversuche verdraengen nicht mehr die Vorgeschichte.
///
/// Im Speicher liegen die neuesten `behalten` Eintraege; aeltere Seiten von `GET /audit` liest er aus den
/// Abschnitten. Ohne Pfad nur im Speicher (Tests).
final class Audit: Sendable {
    struct Grenzen: Sendable, Equatable {
        /// Abschnitte, deren letzter Eintrag aelter ist, fallen weg; 0 = keine Frist.
        var tage = 90
        /// Hoechstens so viele Bytes auf der Platte; 0 = keine Grenze.
        var bytes: Int64 = 50 << 20

        /// Ein Abschnitt wird abgeschlossen, wenn er so gross ist ...
        var abschnittBytes: Int64 { bytes > 0 ? max(64 << 10, bytes / 16) : 4 << 20 }
        /// ... oder sein erster Eintrag so alt.
        var abschnittSekunden: Int64 { tage > 0 ? max(86400, Int64(tage) * 86400 / 12) : 30 * 86400 }
    }

    /// Abgeschlossener Abschnitt; Zeit des letzten Eintrags und Zeilenzahl stehen im Namen.
    struct Abschnitt: Sendable, Equatable {
        var name: String
        var bis: Int64
        var zeilen: Int
        var bytes: Int64
    }

    let pfad: String?
    let behalten: Int
    let grenzen: Grenzen
    /// `geschrieben`: laufende Nummer hinter dem neuesten Eintrag (alle auf der Platte beim Start, dazu die seither),
    /// fuer einen Cursor, der beim Schreiben nicht verrutscht. `unten`: Nummer des aeltesten, den es noch gibt.
    private struct Stand {
        var eintraege: [AuditEintrag] = []
        var geschrieben = 0
        var unten = 0
        var abschnitte: [Abschnitt] = []
        var aktivZeilen = 0
        var aktivBytes: Int64 = 0
        /// Zeit des ersten Eintrags im laufenden Abschnitt.
        var aktivSeit: Int64?
        var aktivBis: Int64 = 0
    }
    private let stand = NIOLockedValueBox(Stand())

    private var ordner: String { pfad.map { Posix.elternordner($0) } ?? "." }

    init(pfad: String? = nil, behalten: Int = 1000, grenzen: Grenzen = Grenzen(), jetzt: Int64 = Posix.jetzt) {
        self.pfad = pfad
        self.behalten = max(1, behalten)
        self.grenzen = grenzen
        guard let pfad else { return }
        var s = Stand()
        s.abschnitte = Self.abschnitte(in: Posix.elternordner(pfad))
        let aktiv = Self.zeilen(pfad)
        s.aktivZeilen = aktiv.count
        s.aktivBytes = Posix.info(pfad).map { Int64($0.groesse) } ?? 0
        var neueste = aktiv.compactMap(Self.eintrag)
        s.aktivSeit = neueste.first.flatMap { Zeitformat.ausISO($0.zeit) }
        s.aktivBis = neueste.last.flatMap { Zeitformat.ausISO($0.zeit) } ?? 0
        // Speicher mit den neuesten fuellen: reicht der laufende Abschnitt nicht, die abgeschlossenen von hinten
        for a in s.abschnitte.reversed() where neueste.count < self.behalten {
            neueste = Self.zeilen(Posix.elternordner(pfad) + "/" + a.name).compactMap(Self.eintrag) + neueste
        }
        s.eintraege = Array(neueste.suffix(self.behalten))
        s.geschrieben = s.abschnitte.reduce(0) { $0 + $1.zeilen } + s.aktivZeilen
        stand.withLockedValue { $0 = s }
        aufraeumen(jetzt: jetzt)
    }

    private static func zeilen(_ pfad: String) -> [Substring] {
        guard let text = try? String(contentsOfFile: pfad, encoding: .utf8) else { return [] }
        return text.split(separator: "\n")
    }

    private static func eintrag(_ zeile: Substring) -> AuditEintrag? { try? JSONDecoder().decode(AuditEintrag.self, from: Data(zeile.utf8)) }

    /// `audit-20261111T093000Z-412.jsonl` -> Zeit des letzten Eintrags und Zeilen.
    static func abschnitt(_ name: String, bytes: Int64) -> Abschnitt? {
        guard name.hasPrefix("audit-"), name.hasSuffix(".jsonl") else { return nil }
        let teile = name.dropFirst(6).dropLast(6).split(separator: "-")
        guard teile.count == 2, let zeilen = Int(teile[1]), zeilen >= 0, teile[0].utf8.count == 16 else { return nil }
        let z = teile[0]   // JJJJMMTTTHHMMSSZ
        let iso = "\(z.prefix(4))-\(z.dropFirst(4).prefix(2))-\(z.dropFirst(6).prefix(2))T\(z.dropFirst(9).prefix(2)):\(z.dropFirst(11).prefix(2)):\(z.dropFirst(13).prefix(2))Z"
        guard let bis = Zeitformat.ausISO(iso) else { return nil }
        return Abschnitt(name: name, bis: bis, zeilen: zeilen, bytes: bytes)
    }

    static func abschnittName(bis: Int64, zeilen: Int) -> String {
        let iso = Zeitformat.iso(bis)   // 2026-11-11T09:30:00Z
        return "audit-" + iso.filter { $0 != "-" && $0 != ":" } + "-\(zeilen).jsonl"
    }

    /// Abgeschlossene Abschnitte im Ordner, aelteste zuerst (der Name ordnet sie).
    static func abschnitte(in ordner: String) -> [Abschnitt] {
        Posix.eintraege(ordner).sorted().compactMap { n in abschnitt(n, bytes: Posix.info(ordner + "/" + n).map { Int64($0.groesse) } ?? 0) }
    }

    func schreiben(_ art: String, von: String, ziel: String? = nil, _ text: String, jetzt: Int64 = Posix.jetzt) {
        let e = AuditEintrag(zeit: Zeitformat.iso(jetzt), art: art, von: von, ziel: ziel, text: text)
        stand.withLockedValue { s in
            s.eintraege.append(e)
            s.geschrieben += 1
            if s.eintraege.count > behalten { s.eintraege.removeFirst(s.eintraege.count - behalten) }
            guard let pfad else { s.unten = s.geschrieben - s.eintraege.count; return }
            let zeile = Data((String(decoding: JSON.kodieren(e), as: UTF8.self) + "\n").utf8)
            if !FileManager.default.fileExists(atPath: pfad) {
                _ = FileManager.default.createFile(atPath: pfad, contents: nil, attributes: [.posixPermissions: 0o600])
            }
            if let h = FileHandle(forWritingAtPath: pfad) {
                h.seekToEndOfFile(); h.write(zeile); try? h.close()
                s.aktivZeilen += 1
                s.aktivBytes += Int64(zeile.count)
                s.aktivSeit = s.aktivSeit ?? jetzt
                s.aktivBis = max(s.aktivBis, jetzt)
                Schreibzaehler.gemeinsam.zaehlen(.audit, bytes: zeile.count)
            }
            Self.drehen(&s, pfad: pfad, grenzen: grenzen, jetzt: jetzt)
        }
    }

    /// Frist und Grenze anwenden, auch ohne neuen Eintrag (beim Start und stuendlich).
    func aufraeumen(jetzt: Int64 = Posix.jetzt) {
        guard let pfad else { return }
        stand.withLockedValue { Self.drehen(&$0, pfad: pfad, grenzen: grenzen, jetzt: jetzt) }
    }

    /// Laufenden Abschnitt abschliessen, wenn er gross oder alt genug ist; dann die aeltesten Abschnitte entfernen.
    private static func drehen(_ s: inout Stand, pfad: String, grenzen g: Grenzen, jetzt: Int64) {
        let ordner = Posix.elternordner(pfad)
        if s.aktivZeilen > 0, s.aktivBytes >= g.abschnittBytes || (s.aktivSeit.map { jetzt - $0 >= g.abschnittSekunden } ?? false) {
            // zwei Abschnitte mit derselben letzten Sekunde: der Name muss trotzdem neu sein und spaeter ordnen
            var bis = max(s.aktivBis, (s.abschnitte.last?.bis ?? 0) + 1)
            var name = abschnittName(bis: bis, zeilen: s.aktivZeilen)
            while Posix.info(ordner + "/" + name) != nil { bis += 1; name = abschnittName(bis: bis, zeilen: s.aktivZeilen) }
            if rename(pfad, ordner + "/" + name) == 0 {
                s.abschnitte.append(Abschnitt(name: name, bis: bis, zeilen: s.aktivZeilen, bytes: s.aktivBytes))
                s.aktivZeilen = 0; s.aktivBytes = 0; s.aktivSeit = nil; s.aktivBis = 0
            }
        }
        // Eine Uhr vor 2020 ist nicht gestellt (Pi ohne Netz nach dem Einschalten): dann nichts nach Alter entfernen
        let frist = g.tage > 0 && jetzt > 1_577_836_800 ? jetzt - Int64(g.tage) * 86400 : Int64.min
        func belegt() -> Int64 { s.abschnitte.reduce(s.aktivBytes) { $0 + $1.bytes } }
        while let a = s.abschnitte.first, a.bis < frist || (g.bytes > 0 && belegt() > g.bytes) {
            guard unlink(ordner + "/" + a.name) == 0 || errno == ENOENT else { break }
            s.abschnitte.removeFirst()
            s.unten += a.zeilen
        }
    }

    /// Eintraege und Bytes auf der Platte, Zeit des aeltesten Abschnitts (fuer `GET /metrics`).
    var belegung: (eintraege: Int, bytes: Int64, abschnitte: Int) {
        stand.withLockedValue { s in
            (pfad == nil ? s.eintraege.count : s.geschrieben - s.unten, s.abschnitte.reduce(s.aktivBytes) { $0 + $1.bytes }, s.abschnitte.count + (s.aktivZeilen > 0 ? 1 : 0))
        }
    }

    /// Neueste zuerst.
    func eintraege(limit: Int) -> [AuditEintrag] { seite(limit: limit, vor: nil).eintraege }

    /// Neueste zuerst, `limit` Eintraege aelter als die laufende Nummer `vor` (nil: ab dem neuesten).
    /// `weiter` ist die Nummer des aeltesten gelieferten; nil, wenn nichts Aelteres mehr da ist.
    /// Die Nummer zaehlt alle Eintraege auf der Platte, neue verschieben die Seiten also nicht. Was nicht mehr im
    /// Speicher liegt, kommt aus den Abschnitten.
    func seite(limit: Int, vor: Int?) -> (eintraege: [AuditEintrag], weiter: Int?) {
        let (teil, von, unten, lesen): ([AuditEintrag], Int, Int, [(datei: String, ab: Int, anzahl: Int)]) = stand.withLockedValue { s in
            let erste = s.geschrieben - s.eintraege.count          // Nummer von eintraege[0]
            let unten = pfad == nil ? erste : s.unten
            let ende = max(min(vor ?? s.geschrieben, s.geschrieben), unten)     // ausschliesslich
            let von = max(ende - max(0, limit), unten)
            let imSpeicher = Array(s.eintraege[max(von - erste, 0)..<max(ende - erste, 0)].reversed())
            guard von < erste, let pfad else { return (imSpeicher, von, unten, []) }
            // Rest [von, min(ende, erste)) aus den Dateien: je Datei der Bereich ihrer Zeilen
            var lesen: [(String, Int, Int)] = []
            var beginn = s.unten
            let bis = min(ende, erste)
            let ordner = Posix.elternordner(pfad)
            for (datei, zeilen) in s.abschnitte.map({ (ordner + "/" + $0.name, $0.zeilen) }) + [(pfad, s.aktivZeilen)] {
                let a = max(von, beginn), b = min(bis, beginn + zeilen)
                if a < b { lesen.append((datei, a - beginn, b - a)) }
                beginn += zeilen
            }
            return (imSpeicher, von, unten, lesen)
        }
        // ausserhalb der Sperre lesen (bis zu einigen Megabyte je Abschnitt); aelteste Datei zuerst
        var aeltere: [AuditEintrag] = []
        for l in lesen {
            aeltere += Self.zeilen(l.datei).dropFirst(l.ab).prefix(l.anzahl).compactMap(Self.eintrag)
        }
        return (teil + aeltere.reversed(), von > unten ? von : nil)
    }
}

/// Fehlversuche und Anfragen je Quelladresse fuer `/pairing`: wer zu oft falsch raet oder zu viele
/// Kopplungen anstoesst, wird fuer `sperre` Sekunden mit 429 abgewiesen.
final class Versuchsgrenze: Sendable {
    let fenster: Int64
    let hoechstensFehler: Int
    let hoechstensAnfragen: Int
    let sperre: Int64
    private struct Quelle { var fehler: [Int64] = []; var anfragen: [Int64] = []; var gesperrtBis: Int64 = 0 }
    private let stand = NIOLockedValueBox<[String: Quelle]>([:])

    init(fenster: Int64 = 900, hoechstensFehler: Int = 10, hoechstensAnfragen: Int = 20, sperre: Int64 = 900) {
        self.fenster = fenster
        self.hoechstensFehler = hoechstensFehler
        self.hoechstensAnfragen = hoechstensAnfragen
        self.sperre = sperre
    }

    /// Restliche Sperrzeit in Sekunden, nil = frei.
    func gesperrt(_ q: String, jetzt: Int64) -> Int64? {
        stand.withLockedValue { s in
            guard let x = s[q], x.gesperrtBis > jetzt else { return nil }
            return x.gesperrtBis - jetzt
        }
    }

    /// Zaehlt einen Fehlversuch (falscher Code, unbekannte Kopplung). true = jetzt gesperrt.
    func fehler(_ q: String, jetzt: Int64) -> Bool { zaehlen(q, jetzt: jetzt, fehler: true) }

    /// Zaehlt eine neue Kopplungsanfrage. true = jetzt gesperrt.
    func anfrage(_ q: String, jetzt: Int64) -> Bool { zaehlen(q, jetzt: jetzt, fehler: false) }

    private func zaehlen(_ q: String, jetzt: Int64, fehler: Bool) -> Bool {
        stand.withLockedValue { s in
            // alte Quellen vergessen, damit die Tabelle nicht waechst
            if s.count > 4096 { s = s.filter { $0.value.gesperrtBis > jetzt || ($0.value.fehler + $0.value.anfragen).contains { $0 > jetzt - fenster } } }
            var x = s[q] ?? Quelle()
            x.fehler.removeAll { $0 <= jetzt - fenster }
            x.anfragen.removeAll { $0 <= jetzt - fenster }
            if fehler { x.fehler.append(jetzt) } else { x.anfragen.append(jetzt) }
            let sperren = x.fehler.count >= hoechstensFehler || x.anfragen.count > hoechstensAnfragen
            if sperren { x.gesperrtBis = jetzt + sperre; x.fehler = []; x.anfragen = [] }
            s[q] = x
            return sperren
        }
    }
}
