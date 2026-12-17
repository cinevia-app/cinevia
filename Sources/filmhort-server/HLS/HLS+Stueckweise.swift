import FilmhortKern
import FilmhortProtokoll
import NIOConcurrencyHelpers

/// HLS-Segmente stueckweise (Server-Sitzung 32, Auftrag 26 Punkt 2). Ein fMP4-Segment beginnt mit
/// `moof`, und das nennt die Groesse jeder Probe; die stehen erst fest, wenn alle Proben gelesen sind.
/// Bisher entstand das Segment deshalb ganz im Speicher (Blu-ray 15 bis 25 MB, mit Zwischenschritten
/// das Drei- bis Vierfache). Jetzt in zwei Durchlaeufen mit festem Lesefenster:
///
/// 1. Lesen in Fenstern von `fenster` Bytes, je Probe nur Zeit, Groesse und Flags merken (24 Bytes).
///    Daraus `moof` und der Kopf von `mdat`, also auch die Laenge fuer `Content-Length`.
/// 2. Dieselben Fenster noch einmal lesen und die Proben in Reihenfolge ausgeben (`Segmentstrom.daten`),
///    in Stuecken von hoechstens `stueckAus` Bytes. Die Auslieferung (HTTP/Segmentlieferung.swift)
///    haelt je Verbindung hoechstens `Rohr.grenze` Bytes vorraetig und wartet auf den Client.
///
/// Der zweite Durchlauf liest die Datei ein zweites Mal (meist aus dem Seitencache des Kernels, der
/// nicht zum RSS zaehlt) und wandelt die Proben ein zweites Mal um; das kostet Rechenzeit, aber keinen
/// Speicher. Ton ist klein (AC-3 640 kbit/s: rund 0,5 MB je Segment) und bleibt im ersten Durchlauf
/// im Speicher; gelesen wird er ebenfalls in Fenstern.
extension HLS {
    /// Lesefenster; ein Vielfaches beider Paketgroessen (188 und 192) waere schoen, ist aber nicht noetig,
    /// es wird je Quelle auf ihre Paketgroesse abgerundet.
    static let fenster = 1 << 20
    /// Groesste Einheit, die der zweite Durchlauf auf einmal ausgibt.
    static let stueckAus = 256 << 10

    struct Segmentstrom: Sendable {
        /// `moof` und Kopf von `mdat`.
        var kopf: [UInt8]
        var nutzlast: Int
        var laenge: Int { kopf.count + nutzlast }
        /// Zweiter Durchlauf: die Daten der Proben, genau `nutzlast` Bytes, in Stuecken an `ausgabe`.
        let daten: @Sendable (_ ausgabe: @escaping (_ stueck: [UInt8]) async throws -> Void) async throws -> Void

        /// Ganz im Speicher (Tests, Vergleich mit dem frueheren Bau).
        func ganz() async throws -> [UInt8] {
            var r = kopf
            r.reserveCapacity(laenge)
            try await daten { r += $0 }
            guard r.count == laenge else { throw Fehler.unbekannt(Meldung("segment_unbekannt", ["nummer": .ganz(-1)])) }
            return r
        }
    }

    enum StueckFehler: Error, CustomStringConvertible {
        /// Der zweite Durchlauf ergab andere Proben als der erste (Datei geaendert?).
        case anders(erwartet: Int, erhalten: Int)
        var description: String {
            switch self {
            case let .anders(e, h): "Segment im zweiten Durchlauf anders: \(h) statt \(e) Bytes (Datei geaendert?)"
            }
        }
    }

    /// Zaehlt, was ein Segment gerade an Speicher haelt (Lesefenster, offene Probe, Ton), fuer
    /// `filmhort_speicher_zwischenspeicher_bytes{speicher="hls_segmente"}`; gibt beim Ende frei.
    final class Anteil: Sendable {
        private let stand: Pufferstand?
        private let wert = NIOLockedValueBox(0)
        init(_ stand: Pufferstand?) { self.stand = stand }
        func setze(_ n: Int) {
            guard let stand else { return }
            let alt = wert.withLockedValue { w in defer { w = n }; return w }
            stand.aendere(n - alt)
        }
        deinit { stand?.aendere(-wert.withLockedValue { $0 }) }
    }

    /// Sammelt kleine Proben zu Stuecken bis `stueckAus` und teilt grosse; prueft die Summe.
    struct Ausgabe {
        let ziel: (_ stueck: [UInt8]) async throws -> Void
        let erwartet: Int
        private(set) var gesamt = 0
        private var puffer: [UInt8] = []

        init(_ ziel: @escaping (_ stueck: [UInt8]) async throws -> Void, erwartet: Int) {
            self.ziel = ziel
            self.erwartet = erwartet
        }

        mutating func gib(_ daten: [UInt8]) async throws {
            gesamt += daten.count
            guard gesamt <= erwartet else { throw StueckFehler.anders(erwartet: erwartet, erhalten: gesamt) }
            if puffer.count + daten.count <= stueckAus {
                puffer += daten
                if puffer.count == stueckAus { try await leeren() }
                return
            }
            try await leeren()
            var i = 0
            while daten.count - i > stueckAus {
                try await ziel(Array(daten[i..<(i + stueckAus)]))
                i += stueckAus
            }
            puffer = Array(daten[i...])
        }

        mutating func leeren() async throws {
            guard !puffer.isEmpty else { return }
            let p = puffer
            puffer = []
            try await ziel(p)
        }

        mutating func ende() async throws {
            try await leeren()
            guard gesamt == erwartet else { throw StueckFehler.anders(erwartet: erwartet, erhalten: gesamt) }
        }
    }

    /// Segment ganz im Speicher (Tests und Vergleich); der Server liefert `segmentStrom` aus.
    static func segment(_ i: Index, _ praefix: String, _ n: Int, _ l: any Bereichsleser) async throws -> [UInt8] {
        try await segmentStrom(i, praefix, n, l).ganz()
    }

    /// `vorrat` (Anlauf eines Streams, HLS+Anlauf.swift): auch den Bereich des naechsten Segments im Voraus anfordern.
    /// Den eigenen Bereich fordert jedes Segment vor dem ersten Durchlauf an (`Vorlesbar`): unter fremder Last wartet
    /// so nicht jedes Lesefenster einzeln in der Warteschlange der Platte.
    static func segmentStrom(_ i: Index, _ praefix: String, _ n: Int, _ l: any Bereichsleser, stand: Pufferstand? = nil,
                             vorrat: Bool = false) async throws -> Segmentstrom {
        guard n < i.abschnitte.count else { throw Fehler.unbekannt(Meldung("segment_unbekannt", ["nummer": .ganz(n)])) }
        if let t = tonspur(i, praefix), let x = t.extern { return try await begleittonSegment(i, t, x, n, stand: stand) }
        if let q = i.ts { return try await tsSegment(i, q, praefix, n, nummer: n, l, stand: stand, vorrat: vorrat) }
        if let teile = i.teile {
            let a = i.abschnitte[n]
            return try await tsSegment(i, teile[a.teil], praefix, a.imTeil, nummer: n, l, stand: stand, vorrat: vorrat)
        }
        let a = i.abschnitte[n]
        if let v = l as? any Vorlesbar {
            v.vorlesen(a.cluster..<a.lesenBis)
            if vorrat, n + 1 < i.abschnitte.count { v.vorlesen(i.abschnitte[n + 1].cluster..<i.abschnitte[n + 1].lesenBis) }
        }
        if praefix == "v" { return try await mkvVideo(i, a, n, l, stand: stand) }
        guard let t = tonspur(i, praefix), let au = t.spur.audio else { throw Fehler.unbekannt(Meldung("hls_teil_unbekannt", ["name": .text(praefix)])) }
        let rate = Int64(au.abtastrate.rounded())
        let bloecke = try await Matroska.bloecke(l, ab: a.cluster, bis: a.lesenBis, spuren: [t.spur.nummer])
            .filter { $0.zeit >= a.start && $0.zeit < a.ende }
        let rahmen = bloecke.flatMap(\.bilder)
        let beginn = bloecke.first.map { i.ns($0.zeit) * rate / 1_000_000_000 } ?? i.ns(a.start) * rate / 1_000_000_000
        let proben = rahmen.map { r in
            FMP4.Probe(daten: r, dauer: UInt32(t.codec == .eac3 ? (AC3.dec3(r)?.1 ?? t.probenJeRahmen / 256) * 256 : t.probenJeRahmen),
                       versatz: 0, schluessel: true)
        }
        return imSpeicher(nummer: UInt32(n + 1), beginn: UInt64(max(0, beginn)), proben: proben, stand: stand)
    }

    /// Ton: Proben schon im Speicher (klein), der zweite Durchlauf gibt sie nur aus.
    static func imSpeicher(nummer: UInt32, beginn: UInt64, proben: [FMP4.Probe], stand: Pufferstand?) -> Segmentstrom {
        let koepfe = proben.map { FMP4.Probenkopf(dauer: $0.dauer, groesse: $0.daten.count, versatz: $0.versatz, schluessel: $0.schluessel) }
        let nutzlast = koepfe.reduce(0) { $0 + $1.groesse }
        let anteil = Anteil(stand)
        anteil.setze(nutzlast)
        return Segmentstrom(kopf: FMP4.segmentKopf(nummer: nummer, beginn: beginn, proben: koepfe), nutzlast: nutzlast) { ziel in
            var aus = Ausgabe(ziel, erwartet: nutzlast)
            for p in proben { try await aus.gib(p.daten) }
            try await aus.ende()
            _ = anteil
        }
    }

    // MARK: MKV

    /// Video aus einer MKV: Dekodierreihenfolge ab dem Schluesselbild am Anfang bis vor das des naechsten
    /// Abschnitts. Erster Durchlauf merkt sich je Block Zeit, Schluessel und Groesse.
    static func mkvVideo(_ i: Index, _ a: Abschnitt, _ n: Int, _ l: any Bereichsleser, stand: Pufferstand?) async throws -> Segmentstrom {
        let istLetzter = n + 1 == i.abschnitte.count
        struct Kopf { var zeit: Int64; var schluessel: Bool; var groesse: Int }
        var koepfe: [Kopf] = []
        var von: Int?, bis: Int?
        let anteil = Anteil(stand)
        try await Matroska.bloecke(l, ab: a.cluster, bis: a.lesenBis, spuren: [i.video.nummer]) { b in
            let k = koepfe.count
            if von == nil, b.schluessel, b.zeit >= a.start { von = k }
            if let v = von, k > v, !istLetzter, b.schluessel, b.zeit >= a.ende { bis = k; return false }
            koepfe.append(Kopf(zeit: b.zeit, schluessel: b.schluessel, groesse: b.bilder.first?.count ?? 0))
            anteil.setze(koepfe.count * MemoryLayout<Kopf>.stride + (b.bilder.first?.count ?? 0))
            return true
        }
        guard let von else { throw Fehler.unbekannt(Meldung("schluesselbild_fehlt", ["nummer": .ganz(n)])) }
        let ende = bis ?? koepfe.endIndex
        let teil = koepfe[von..<ende]
        func z90(_ ticks: Int64) -> Int64 { i.ns(ticks) * 9 / 100_000 }
        let pts = teil.map { z90($0.zeit) }
        let dts = pts.sorted()
        let bild = i.video.bilddauer.map { Int64($0) * 9 / 100_000 } ?? 3754
        var proben: [FMP4.Probenkopf] = []
        for (k, b) in teil.enumerated() {
            let dauer = k + 1 < dts.count ? dts[k + 1] - dts[k] : (istLetzter ? bild : max(1, z90(a.ende) - dts[k]))
            proben.append(FMP4.Probenkopf(dauer: UInt32(clamping: max(1, dauer)), groesse: b.groesse,
                                          versatz: Int32(clamping: pts[k] - dts[k]), schluessel: b.schluessel))
        }
        anteil.setze(proben.count * MemoryLayout<FMP4.Probenkopf>.stride)
        let nutzlast = proben.reduce(0) { $0 + $1.groesse }
        let kopf = FMP4.segmentKopf(nummer: UInt32(n + 1), beginn: UInt64(max(0, dts.first ?? 0)), proben: proben)
        let spur = i.video.nummer
        return Segmentstrom(kopf: kopf, nutzlast: nutzlast) { ziel in
            var aus = Ausgabe(ziel, erwartet: nutzlast)
            var k = 0
            try await Matroska.bloecke(l, ab: a.cluster, bis: a.lesenBis, spuren: [spur]) { b in
                defer { k += 1 }
                guard k >= von else { return true }
                guard k < ende else { return false }
                let d = b.bilder.first ?? []
                anteil.setze(d.count)
                try await aus.gib(d)
                return true
            }
            try await aus.ende()
            anteil.setze(0)
        }
    }

    // MARK: Transportstrom

    /// Liest `von..<bis` in Fenstern und gibt die vollstaendigen PES-Einheiten der `pid` weiter
    /// (`bisEnde`: die letzte offene Einheit zaehlt mit).
    static func tsEinheiten(_ l: any Bereichsleser, _ q: TSQuelle, von: UInt64, bis: UInt64, pid: Int, bisEnde: Bool,
                            anteil: Anteil?, jeEinheit: (PESEinheit) async throws -> Void) async throws {
        var f = TSDemux.Fortlaufend(paket: q.paket, pids: [pid])
        let schritt = UInt64(max(q.paket, fenster / q.paket * q.paket))
        var pos = von
        while pos < bis {
            let ende = min(bis, pos + schritt)
            let b = try await l.lies(pos..<ende)
            anteil?.setze(b.count + f.gehalten)
            for e in f.fuettern(b, basis: pos) { try await jeEinheit(e) }
            pos = ende
        }
        if bisEnde { for e in f.ende() { try await jeEinheit(e) } }
        anteil?.setze(0)
    }

    /// Video eines Transportstroms von Schluesselbild `k` bis vor `naechste`: Einheiten ohne PTS
    /// gehoeren zur Probe davor. `jeProbe` bekommt Kopf, Daten (nur mit `mitDaten`) und DTS.
    static func tsVideoProben(_ i: Index, _ q: TSQuelle, _ k: Marke, _ naechste: Marke?, _ l: any Bereichsleser, mitDaten: Bool,
                              anteil: Anteil?, jeProbe: (FMP4.Probenkopf, [UInt8], Int64) async throws -> Void) async throws {
        let bis = naechste.map { min(q.groesse, $0.position + UInt64(q.paket)) } ?? q.groesse
        let bild = i.video.bilddauer.map { $0 * 9 / 100_000 } ?? 3754
        var offen: PESEinheit?
        func abschliessen(_ e: PESEinheit, folgend: Int64?) async throws {
            let dts = q.rel(e.dts ?? e.pts!), pts = q.rel(e.pts!)
            let daten = TSDemux.probe(e.daten, format: q.format, parameter: q.parameterImStrom)
            let kopf = FMP4.Probenkopf(dauer: UInt32(clamping: max(1, (folgend ?? dts + bild) - dts)), groesse: daten.count,
                                       versatz: Int32(clamping: pts - dts), schluessel: TSDemux.schluesselbild(e.daten, format: q.format))
            try await jeProbe(kopf, mitDaten ? daten : [], dts)
        }
        try await tsEinheiten(l, q, von: k.position, bis: bis, pid: q.video, bisEnde: naechste == nil, anteil: anteil) { e in
            if e.pts == nil {
                offen?.daten += e.daten
                return
            }
            if let o = offen { try await abschliessen(o, folgend: q.rel(e.dts ?? e.pts!)) }
            offen = e
        }
        if let o = offen { try await abschliessen(o, folgend: naechste.map { q.rel($0.dts) }) }
    }
}
