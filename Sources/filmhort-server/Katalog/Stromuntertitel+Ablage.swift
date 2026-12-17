#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif
import FilmhortKern
import NIOConcurrencyHelpers

/// Auszug und Ablage der Bilduntertitel aus Strom-Containern (Server-Sitzung 27).
///
/// Ein Durchlauf liest den ganzen Titelstrom einmal (DVD 4 bis 8 GB, Blu-ray bis 50 GB) und zieht alle
/// Bildspuren zugleich aus. Er laeuft im Hintergrund, einer nach dem anderen; die Anfrage wartet bis zu
/// zwei Sekunden und bekommt sonst `503 untertitel_wird_gelesen` mit `Retry-After`. Das Ergebnis liegt
/// je Titel in `<daten>/untertitel/<schluessel>/` (je Spur `<kennung>.index` und `<kennung>.daten`) und
/// uebersteht Neustarts; hoechstens `grenze` Bytes, die am laengsten nicht gelesenen fliegen zuerst.
extension Stromuntertitel {
    struct Spurangabe: Sendable, Equatable {
        var kennung: Int
        var codecID: String
        var codecPrivate: [UInt8]?
        var sprache: String?
    }

    struct Auftrag: Sendable {
        var leser: any Bereichsleser
        var art: Art
        var abschnitte: [Abschnitt]
        var spuren: [Spurangabe]
    }

    enum Fehler: Error, Equatable {
        /// Der Durchlauf laeuft (`anteil` 0...1) oder wartet hinter `vor` anderen.
        case wirdGelesen(anteil: Double, vor: Int)
        case fehlgeschlagen(String)
    }

    /// Gelesene Bytes des laufenden Durchlaufs.
    final class Stand: Sendable {
        private let werte = NIOLockedValueBox<(gelesen: UInt64, gesamt: UInt64)>((0, 0))
        func setze(_ gelesen: UInt64, _ gesamt: UInt64) { werte.withLockedValue { $0 = (gelesen, gesamt) } }
        var anteil: Double { werte.withLockedValue { $0.gesamt > 0 ? Double($0.gelesen) / Double($0.gesamt) : 0 } }
    }

    /// Hoechstens so viele Funde je Durchlauf (alle Spuren): im Speicher bleibt je Fund gut 100 Bytes. Eine
    /// Blu-ray mit 30 Spuren zu je 3000 Display Sets liegt weit darunter (Server-Sitzung 28).
    static let hoechstensFunde = 250_000

    /// Ein ganzer Durchlauf: Daten je Spur gleich in die Datei, im Speicher nur die Lage je Fund. Je Spur
    /// hoechstens `Untertitel.hoechstensSpur`, zusammen hoechstens `hoechstens` Bytes auf der Platte;
    /// darueber schlaegt der Durchlauf fehl, statt das Datenverzeichnis zu fuellen.
    static func ausziehen(_ a: Auftrag, nach ordner: String, stueck: Int = 1 << 20, stand: Stand? = nil,
                          hoechstens: UInt64 = 512 << 20) async throws {
        var z = Zerleger(art: a.art, spuren: Set(a.spuren.map(\.kennung)), abschnitte: a.abschnitte)
        var dateien: [Int: UnsafeMutablePointer<FILE>] = [:]
        defer { for f in dateien.values { fclose(f) } }
        for s in a.spuren {
            guard let f = fopen(ordner + "/\(s.kennung).daten", "wb") else { throw PosixFehler.datei(ordner, errno) }
            dateien[s.kennung] = f
        }
        var lage: [Int: UInt64] = [:]
        // Je Fund: Spur, PTS, Abschnitt, Anfang (fuer leerende PGS-Saetze), Lage in der Datei
        var funde: [(fund: Fund, ab: UInt64, laenge: Int)] = []
        var summe: UInt64 = 0
        func ablegen(_ neu: [Fund]) throws {
            for f in neu {
                guard let datei = dateien[f.spur] else { continue }
                let bisher = lage[f.spur, default: 0]
                guard bisher + UInt64(f.daten.count) <= UInt64(Untertitel.hoechstensSpur) else {
                    throw Fehler.fehlgeschlagen("Spur \(f.spur) groesser als \(Untertitel.hoechstensSpur >> 20) MB")
                }
                guard summe + UInt64(f.daten.count) <= hoechstens else {
                    throw Fehler.fehlgeschlagen("Bilduntertitel groesser als \(hoechstens >> 20) MB")
                }
                guard funde.count < hoechstensFunde else { throw Fehler.fehlgeschlagen("mehr als \(hoechstensFunde) Untertitel") }
                summe += UInt64(f.daten.count)
                let n = f.daten.withUnsafeBytes { fwrite($0.baseAddress, 1, f.daten.count, datei) }
                guard n == f.daten.count else { throw PosixFehler.datei(ordner + "/\(f.spur).daten", errno) }
                let ab = lage[f.spur, default: 0]
                lage[f.spur] = ab + UInt64(n)
                var kurz = f
                kurz.daten = Array(f.daten.prefix(16))
                funde.append((kurz, ab, f.daten.count))
            }
        }
        let gesamt = a.leser.groesse
        var pos: UInt64 = 0
        while pos < gesamt {
            try Task.checkCancellation()
            let bis = min(gesamt, pos + UInt64(stueck))
            let b = try await a.leser.lies(pos..<bis)
            try ablegen(z.futter(b, ab: pos))
            pos = bis
            stand?.setze(pos, gesamt)
            await Task.yield()
        }
        try ablegen(z.ende())
        // Zeiten je Abschnitt, Ende je Spur, dann der Index
        var ersatz: [Int: Int64] = [:]
        for f in funde where ersatz[f.fund.abschnitt] == nil { ersatz[f.fund.abschnitt] = f.fund.pts }
        var je: [Int: [(start: Int64, ab: UInt64, laenge: Int)]] = [:]
        for f in funde {
            guard let t = zeit(f.fund, a.abschnitte, anker: z.anker, ersatz: ersatz[f.fund.abschnitt]) else { continue }
            je[f.fund.spur, default: []].append((t, f.ab, f.laenge))
        }
        for s in a.spuren {
            let liste = (je[s.kennung] ?? []).enumerated().sorted { ($0.element.start, $0.offset) < ($1.element.start, $1.offset) }.map(\.element)
            let mitEnde = liste.enumerated().map { i, e in
                let naechster = i + 1 < liste.count ? liste[i + 1].start : Int64.max
                return (e.start, max(e.start, min(naechster, e.start + Untertitel.standardDauer)), e.ab, e.laenge)
            }
            try Posix.schreibeAtomar(ordner + "/\(s.kennung).index", index(codecID: s.codecID, codecPrivate: s.codecPrivate, sprache: s.sprache, mitEnde))
        }
    }

    /// Kopf und je Eintrag Start, Ende (ns), Lage und Laenge in `<kennung>.daten`.
    static func index(codecID: String, codecPrivate: [UInt8]?, sprache: String?, _ liste: [(Int64, Int64, UInt64, Int)]) -> [UInt8] {
        var b: [UInt8] = Array("FHU1".utf8)
        func zahl<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.bigEndian) { b += $0 } }
        func text(_ t: [UInt8]) { zahl(UInt32(t.count)); b += t }
        text(Array(codecID.utf8))
        text(codecPrivate ?? [])
        text(Array((sprache ?? "").utf8))
        zahl(UInt32(liste.count))
        for e in liste {
            zahl(e.0)
            zahl(e.1)
            zahl(e.2)
            zahl(UInt32(e.3))
        }
        return b
    }

    /// Eine schon gelesene Spur (MKV) in `ordner` schreiben: `<kennung>.daten` und `<kennung>.index`.
    static func schreiben(_ s: Untertitel.Spur, nach ordner: String, kennung: Int) throws {
        var daten: [UInt8] = []
        daten.reserveCapacity(s.eintraege.reduce(0) { $0 + $1.daten.count })
        var liste: [(Int64, Int64, UInt64, Int)] = []
        for e in s.eintraege {
            liste.append((e.start, e.ende, UInt64(daten.count), e.daten.count))
            daten += e.daten
        }
        try Posix.schreibeAtomar(ordner + "/\(kennung).daten", daten)
        try Posix.schreibeAtomar(ordner + "/\(kennung).index", index(codecID: s.codecID, codecPrivate: s.codecPrivate, sprache: s.sprache, liste))
    }

    /// Eine Spur aus der Ablage; nil, wenn es sie dort nicht gibt.
    static func laden(_ ordner: String, kennung: Int) -> Untertitel.Spur? {
        guard let b = Posix.lesen(ordner + "/\(kennung).index", hoechstens: 64 << 20), b.count >= 4, b.prefix(4).elementsEqual("FHU1".utf8) else { return nil }
        var i = 4
        func zahl<T: FixedWidthInteger>(_: T.Type) -> T? {
            let n = MemoryLayout<T>.size
            guard i + n <= b.count else { return nil }
            var v: T = 0
            for k in 0..<n { v = v << 8 | T(b[i + k]) }
            i += n
            return v
        }
        func text() -> [UInt8]? {
            guard let n = zahl(UInt32.self), i + Int(n) <= b.count else { return nil }
            defer { i += Int(n) }
            return Array(b[i..<(i + Int(n))])
        }
        guard let codec = text(), let privat = text(), let sprache = text(), let anzahl = zahl(UInt32.self) else { return nil }
        let daten = Posix.lesen(ordner + "/\(kennung).daten", hoechstens: Untertitel.hoechstensSpur) ?? []
        var eintraege: [Untertitel.Eintrag] = []
        // Der Index stammt vom Server selbst; trotzdem nie mehr Bytes als die Datei hat (ueberlappende Eintraege)
        var summe: UInt64 = 0
        for _ in 0..<anzahl {
            guard let s = zahl(Int64.self), let e = zahl(Int64.self), let ab = zahl(UInt64.self), let n = zahl(UInt32.self),
                  ab <= UInt64(daten.count), UInt64(n) <= UInt64(daten.count) - ab else { return nil }
            summe += UInt64(n)
            guard summe <= UInt64(daten.count) else { return nil }
            eintraege.append(Untertitel.Eintrag(start: s, ende: e, daten: Array(daten[Int(ab)..<Int(ab + UInt64(n))])))
        }
        return Untertitel.Spur(codecID: String(decoding: codec, as: UTF8.self), codecPrivate: privat.isEmpty ? nil : privat,
                               sprache: sprache.isEmpty ? nil : String(decoding: sprache, as: UTF8.self), eintraege: eintraege)
    }

    actor Ablage {
        let ordner: String
        let grenze: UInt64
        /// So lange wartet eine Anfrage auf einen frischen Durchlauf, bevor sie 503 bekommt.
        let warten: Duration
        /// Was ein Eintrag der Schlange tut: ein Durchlauf ueber den Strom (alle Bildspuren eines Titels) oder
        /// eine Spur, die ein anderer Leser liefert (Bildspuren aus MKV ueber die Cues, Server-Sitzung 30).
        enum Arbeit: Sendable {
            case durchlauf(@Sendable () async throws -> Auftrag)
            case spur(kennung: Int, @Sendable (Stand) async throws -> Untertitel.Spur)
        }

        private var schlange: [(schluessel: String, arbeit: Arbeit)] = []
        private var laufend: String?
        private let stand = Stand()
        private var fehler: [String: (zeit: Int64, text: String)] = [:]
        private var arbeiter: Task<Void, Never>?

        init(ordner: String, grenze: UInt64 = 512 << 20, warten: Duration = .seconds(2)) {
            self.ordner = ordner
            self.grenze = grenze
            self.warten = warten
        }

        static func name(_ schluessel: String) -> String {
            SHA256.hash(Array(schluessel.utf8)).prefix(16).map { b in
                let s = String(b, radix: 16)
                return s.count == 1 ? "0" + s : s
            }.joined()
        }

        nonisolated func verzeichnis(_ schluessel: String) -> String { ordner + "/" + Self.name(schluessel) }

        /// Belegt auf der Platte (Bytes aller Dateien unter `ordner`, auch ein laufender Durchlauf).
        nonisolated func belegt() -> UInt64 {
            Posix.eintraege(ordner).reduce(UInt64(0)) { summe, n in
                let d = ordner + "/" + n
                return summe + Posix.eintraege(d).reduce(UInt64(0)) { $0 + (Posix.info(d + "/" + $1)?.groesse ?? 0) }
            }
        }

        /// Spur `kennung` des Titels `schluessel`; liest den Titel beim ersten Mal (siehe oben).
        func spur(_ schluessel: String, kennung: Int, auftrag: @escaping @Sendable () async throws -> Auftrag) async throws -> Untertitel.Spur {
            try await spur(schluessel, kennung: kennung, arbeit: .durchlauf(auftrag))
        }

        /// Eine einzelne Spur im Hintergrund lesen und ablegen (`lesen` meldet seinen Fortschritt an den
        /// `Stand`); bis dahin wie beim Durchlauf `wirdGelesen` nach `warten`.
        func spur(_ schluessel: String, kennung: Int, lesen: @escaping @Sendable (Stand) async throws -> Untertitel.Spur) async throws -> Untertitel.Spur {
            try await spur(schluessel, kennung: kennung, arbeit: .spur(kennung: kennung, lesen))
        }

        private func spur(_ schluessel: String, kennung: Int, arbeit: Arbeit) async throws -> Untertitel.Spur {
            let d = verzeichnis(schluessel)
            if let s = fertig(d, kennung) { return s }
            if let f = fehler[schluessel], Posix.jetzt - f.zeit < 600 { throw Fehler.fehlgeschlagen(f.text) }
            if laufend != schluessel, !schlange.contains(where: { $0.schluessel == schluessel }) {
                fehler[schluessel] = nil
                schlange.append((schluessel, arbeit))
                if arbeiter == nil { arbeiter = Task { await self.arbeiten() } }
            }
            let ende = ContinuousClock.now + warten
            while ContinuousClock.now < ende {
                try await Task.sleep(for: .milliseconds(20))
                if let s = fertig(d, kennung) { return s }
                if let f = fehler[schluessel] { throw Fehler.fehlgeschlagen(f.text) }
            }
            if laufend == schluessel { throw Fehler.wirdGelesen(anteil: stand.anteil, vor: 0) }
            throw Fehler.wirdGelesen(anteil: 0, vor: (schlange.firstIndex { $0.schluessel == schluessel } ?? 0) + (laufend == nil ? 0 : 1))
        }

        /// Eine schon gelesene Spur ablegen (Bildspuren aus MKV, Server-Sitzung 29): verdraengt der Server sie
        /// aus dem Arbeitsspeicher oder startet er neu, laedt er sie von hier statt die Datei noch einmal
        /// ueber die Cues zu lesen. Faellt unter dieselbe Grenze wie die Durchlaeufe.
        func ablegen(_ schluessel: String, kennung: Int, _ spur: Untertitel.Spur) {
            let d = verzeichnis(schluessel), tmp = d + ".neu"
            do {
                try Posix.ordnerAnlegen(ordner)
                Self.entfernen(tmp)
                try Posix.ordnerAnlegen(tmp)
                try Stromuntertitel.schreiben(spur, nach: tmp, kennung: kennung)
                try Posix.schreibeAtomar(tmp + "/fertig", Array(schluessel.utf8))
                Self.entfernen(d)
                try Posix.umbenennen(tmp, d)
                aufraeumen(behalten: d)
            } catch {
                Self.entfernen(tmp)   // ohne Ablage geht es weiter wie bisher (nur im Arbeitsspeicher)
            }
        }

        /// Eine abgelegte Spur, sonst nil (ohne Durchlauf).
        nonisolated func abgelegt(_ schluessel: String, kennung: Int) -> Untertitel.Spur? { fertig(verzeichnis(schluessel), kennung) }

        private nonisolated func fertig(_ d: String, _ kennung: Int) -> Untertitel.Spur? {
            guard Posix.info(d + "/fertig") != nil else { return nil }
            utimes(d + "/fertig", nil)
            return Stromuntertitel.laden(d, kennung: kennung)
                ?? Untertitel.Spur(codecID: "", codecPrivate: nil, sprache: nil, eintraege: [])
        }

        private func arbeiten() async {
            while !schlange.isEmpty {
                let j = schlange.removeFirst()
                laufend = j.schluessel
                stand.setze(0, 0)
                let d = verzeichnis(j.schluessel), tmp = d + ".neu"
                do {
                    try Posix.ordnerAnlegen(ordner)
                    Self.entfernen(tmp)
                    try Posix.ordnerAnlegen(tmp)
                    switch j.arbeit {
                    case let .durchlauf(machen):
                        let a = try await machen()
                        try await Stromuntertitel.ausziehen(a, nach: tmp, stand: stand, hoechstens: max(grenze, UInt64(Untertitel.hoechstensSpur)))
                    case let .spur(kennung, lesen):
                        try Stromuntertitel.schreiben(try await lesen(stand), nach: tmp, kennung: kennung)
                    }
                    try Posix.schreibeAtomar(tmp + "/fertig", Array(j.schluessel.utf8))
                    Self.entfernen(d)
                    try Posix.umbenennen(tmp, d)
                    aufraeumen(behalten: d)
                } catch {
                    Self.entfernen(tmp)
                    fehler[j.schluessel] = (Posix.jetzt, "\(error)")
                }
                laufend = nil
            }
            arbeiter = nil
        }

        static func entfernen(_ d: String) {
            for n in Posix.eintraege(d) { unlink(d + "/" + n) }
            rmdir(d)
        }

        /// Hoechstens `grenze` Bytes; zuerst fliegen die am laengsten nicht gelesenen Titel.
        private func aufraeumen(behalten: String) {
            var titel: [(pfad: String, zuletzt: Int64, bytes: UInt64)] = []
            for n in Posix.eintraege(ordner) {
                let d = ordner + "/" + n
                guard let f = Posix.info(d + "/fertig") else { continue }
                let bytes = Posix.eintraege(d).reduce(UInt64(0)) { $0 + (Posix.info(d + "/" + $1)?.groesse ?? 0) }
                titel.append((d, f.geaendert, bytes))
            }
            var summe = titel.reduce(UInt64(0)) { $0 + $1.bytes }
            for t in titel.sorted(by: { $0.zuletzt < $1.zuletzt }) where summe > grenze && t.pfad != behalten {
                Self.entfernen(t.pfad)
                summe -= t.bytes
            }
        }
    }
}
