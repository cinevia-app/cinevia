#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif
import FilmhortKern
import FilmhortProtokoll

/// Ergebnis von `untertitel_erkennen` (Server-Sitzung 46, docs/untertitel-ocr.md): der Umwandler liefert WebVTT
/// (`PUT /auftraege/{id}/ergebnis`, `Content-Type: text/vtt`), der Server prueft es und legt es als Untertiteldatei neben
/// die Datei der Fassung (`Film (2001).de.ocr.vtt`). Dort findet ihn `Untertiteldateien` wie jede andere Datei: als Spur ab
/// 10001 in `/untertitel`, im Aushandeln und im HLS-Remux, mit "(erkannt)" im Namen. Das Original bleibt unveraendert.
extension Katalog {
    /// Groesster angenommener Text (ein Spielfilm mit 1500 Zeilen hat rund 100 KB).
    static let erkanntHoechstens = 4 << 20

    /// Prueft WebVTT: UTF-8, Kopf `WEBVTT`, Zeitmarken je Cue (Beginn nicht vor dem vorigen, Ende nach dem Beginn,
    /// innerhalb der Laufzeit plus einer Minute, wenn sie bekannt ist), mindestens ein Cue. Gibt den Text ohne BOM zurueck.
    static func webvttPruefen(_ b: [UInt8], dauer: Double?) throws -> String { try webvttGeprueft(b, dauer: dauer).text }

    /// Wie `webvttPruefen`, dazu die Zahl der Eintraege (Cues).
    static func webvttGeprueft(_ b: [UInt8], dauer: Double?) throws -> (text: String, eintraege: Int) {
        func falsch(_ grund: String) -> AuftragsFehler { .ungueltig(feld: "ergebnis", meldung: Meldung("untertitel_ungueltig", ["grund": .text(grund)])) }
        guard b.count <= erkanntHoechstens else { throw falsch("groesser als \(erkanntHoechstens) Bytes") }
        var text = String(decoding: b, as: UTF8.self)
        // ungueltige Folgen ersetzt `decoding` durch U+FFFD: dann stimmen die Bytes nicht mehr
        guard text.utf8.elementsEqual(b) else { throw falsch("kein UTF-8") }
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        let zeilen = text.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r\n" }).map {
            $0.hasSuffix("\r") ? String($0.dropLast()) : String($0)
        }
        guard let kopf = zeilen.first, kopf == "WEBVTT" || kopf.hasPrefix("WEBVTT ") || kopf.hasPrefix("WEBVTT\t") else { throw falsch("Kopf WEBVTT fehlt") }
        var vorher = -1.0, cues = 0
        for (i, z) in zeilen.enumerated() where z.contains("-->") {
            let teile = z.split(separator: "-->", omittingEmptySubsequences: false).map(String.init)
            guard teile.count == 2, let von = zeit(teile[0]), let bis = zeit(teile[1].split(separator: " ").first.map(String.init) ?? "") else {
                throw falsch("Zeitmarke in Zeile \(i + 1)")
            }
            guard bis > von else { throw falsch("Ende vor Beginn in Zeile \(i + 1)") }
            guard von >= vorher else { throw falsch("Zeiten nicht aufsteigend in Zeile \(i + 1)") }
            if let dauer, bis > dauer + 60 { throw falsch("hinter dem Ende des Films in Zeile \(i + 1)") }
            vorher = von
            cues += 1
        }
        guard cues > 0 else { throw falsch("keine Zeile") }
        return (text, cues)
    }

    /// Zwangsuntertitel (Server-Sitzung 71, Owner 26.11.2026): weniger als so viele Eintraege je zwei Minuten
    /// Laufzeit heisst "nur Einblendungen". Am Pi (259 Spuren) lag die Luecke zwischen 1,43 und 9,14.
    static let erzwungenSchwelle = 4.0

    /// Sind `eintraege` in `dauer` Sekunden nur Einblendungen? Ohne bekannte Laufzeit nie (lieber eine
    /// Einblendungsspur als "Deutsch" als eine volle Spur als erzwungen).
    static func nurEinblendungen(eintraege: Int, dauer: Double?) -> Bool {
        guard let dauer, dauer.isFinite, dauer > 0 else { return false }
        return Double(eintraege) / (dauer / 120) < erzwungenSchwelle
    }

    /// Fuers Log: "erzwungen: 7 Eintraege in 97 min".
    static func erzwungenText(eintraege: Int, dauer: Double) -> String {
        "erzwungen: \(eintraege) \(eintraege == 1 ? "Eintrag" : "Eintraege") in \(Int((dauer / 60).rounded())) min"
    }

    /// `hh:mm:ss.mmm` oder `mm:ss.mmm` in Sekunden.
    static func zeit(_ t: String) -> Double? {
        let s = t.split(separator: " ").first.map(String.init) ?? ""
        let teile = s.split(separator: ":")
        guard (2...3).contains(teile.count), let sek = Double(teile.last!), sek >= 0, sek < 60 else { return nil }
        var r = sek, faktor = 60.0
        for t in teile.dropLast().reversed() {
            guard let n = Int(t), n >= 0, t.allSatisfy(\.isNumber) else { return nil }
            r += Double(n) * faktor
            faktor *= 60
        }
        return r
    }

    /// Name der Untertiteldatei neben `video`: Sprache als zwei Buchstaben, wenn es sie gibt, bei `erzwungen` dann
    /// `forced`, dann `ocr`; gibt es den Namen schon, `ocr-2` bis `ocr-9` (nie ueber eine vorhandene Datei).
    static func erkanntPfad(video: String, sprache: String, erzwungen: Bool = false) -> String? {
        let ordner = Posix.elternordner(video), name = Posix.dateiname(video)
        let basis = name.lastIndex(of: ".").map { String(name[..<$0]) } ?? name
        let s = (sprache == "und" ? "" : "." + (Sprachcode.zweiBuchstaben(sprache) ?? sprache)) + (erzwungen ? ".forced" : "")
        for n in 1...9 {
            let p = "\(ordner)/\(basis)\(s).\(n == 1 ? "ocr" : "ocr-\(n)").vtt"
            if Posix.info(p, folgeLinks: false) == nil { return p }
        }
        return nil
    }

    /// `PUT /auftraege/{id}/ergebnis` mit `text/vtt`: pruefen, ablegen, Auftrag abschliessen. `zusatz` fuers Log
    /// ("erzwungen: 7 Eintraege in 97 min" oder leer).
    func untertitelAnnehmen(_ n: Int64, text b: [UInt8], token: Int64, jetzt: Int64) throws -> (Auftrag, pfad: String, zusatz: String) {
        let (pfad, zusatz) = try db.mitSperre { () throws -> (String, String) in
            try db.transaktion {
                let s = try db.anweisung("SELECT art, status, bearbeiter_token, anlage FROM auftrag WHERE id = ?")
                s.binde(1, n)
                guard try s.zeile() else { throw AuftragsFehler.nichtGefunden }
                let id = Self.auftragKennung(n)
                guard s.text(1) == AuftragStatus.laeuft.rawValue, s.zahlOderNil(2) == token else {
                    throw nichtZugeteilt(n, id: id, status: s.text(1), token: token)
                }
                guard s.text(0) == AuftragArt.untertitelErkennen.rawValue else {
                    throw AuftragsFehler.ungueltig(feld: "ergebnis", meldung: Meldung("untertitel_nur_erkennen", ["auftrag_id": .text(id)]))
                }
                let anlage = try Self.ausJSON(AuftragAnlage.self, s.text(3))
                let (fassung, _, technik) = try fassungFuer(anlage)
                let (text, eintraege) = try Self.webvttGeprueft(b, dauer: technik.dauer)
                let erzwungen = Self.nurEinblendungen(eintraege: eintraege, dauer: technik.dauer)
                guard let ort = try orte("SELECT d.id, d.quelle, d.pfad, d.groesse, d.geaendert FROM datei d JOIN fassung f ON f.ort = d.id WHERE f.id = ?", fassung).first,
                      Posix.info(ort.vollerPfad) != nil else {
                    throw AuftragsFehler.ungueltig(feld: "ergebnis", meldung: Meldung("untertitel_ablegen", ["grund": .text("Datei der Fassung fehlt")]))
                }
                let sprache = anlage.parameter?["sprache"]?.text ?? "und"
                guard let ziel = Self.erkanntPfad(video: ort.vollerPfad, sprache: sprache, erzwungen: erzwungen) else {
                    throw AuftragsFehler.ungueltig(feld: "ergebnis", meldung: Meldung("untertitel_ablegen", ["grund": .text("schon neun erkannte Dateien")]))
                }
                do { try Posix.schreibeNeu(ziel, Array(text.utf8), wie: ort.vollerPfad) } catch {
                    throw AuftragsFehler.ungueltig(feld: "ergebnis", meldung: Meldung("untertitel_ablegen", ["grund": .text("\(error)")]))
                }
                let u = try db.anweisung("""
                    UPDATE auftrag SET status = 'fertig', fortschritt = 1, meldung = ?, beendet = ?, frist_bis = NULL, restzeit = NULL,
                        meldung_code = ?, meldung_werte = ?, ergebnis_info = ? WHERE id = ?
                    """)
                // mit Code (Server-Sitzung 47): Clients finden die Datei in `meldung_werte.datei` statt im Text
                let m = Meldung("untertitel_erkannt", ["datei": .text(Posix.dateiname(ziel))])
                u.binde(1, m.text); u.binde(2, jetzt); u.binde(3, m.code); u.binde(4, try Self.json(m.werte))
                u.binde(5, try Self.json(Auftrag.Ergebnis(erzwungen: erzwungen, eintraege: eintraege))); u.binde(6, n)
                do { try u.fertig() } catch { Posix.loeschen(ziel); throw error }
                return (ziel, erzwungen ? Self.erzwungenText(eintraege: eintraege, dauer: technik.dauer ?? 0) : "")
            }
        }
        guard let a = try auftrag(n, jetzt: jetzt) else { throw AuftragsFehler.nichtGefunden }
        ereignisse?.senden(.auftragGeaendert, ["auftrag_id": .text(a.id), "status": .text(a.status.rawValue), "fortschritt": .zahl(1)])
        return (a, pfad, zusatz)
    }
}
