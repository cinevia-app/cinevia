import FilmhortProtokoll

/// Beschreibungen, Antworttexte und Pruefungen der Werkzeuge, die Server und Beispielkatalog gleich
/// haben (Schemas: `Werkzeugdaten.Schema` in FilmhortProtokoll).
public enum Werkzeugtexte {
    public static let titelSuchen = "Sucht Filme und Serienfolgen ueber alle Quellen, tolerant (Gross/Klein, Umlaute und Akzente, Satzzeichen und Artikel egal, Wortanfaenge, Teilwoerter, ein Tippfehler ab vier Zeichen, auch zusammengeschrieben wie \"bladerunner2049\"). Durchsucht Titel, Originaltitel, Serie, Folgentitel, Besetzung, Regie und Beschreibung; ein Jahr in suche filtert (\"Running Man 1987\"), s01e02 filtert Folgen. Treffer nach Guete geordnet, treffer_grund je Eintrag (titel, titel_anfang, titel_woerter, titel_teilwort, originaltitel, serie, besetzung, regie, tippfehler, inhalt). Ohne suche: alle Titel. Filter genre (aus genres_auflisten), jahr_von, jahr_bis, fsk, sortierung, umwandlung und verfuegbar wie GET /titel; weitere Seiten mit nach (der Wert weiter der Antwort). Liefert Kurzform mit id, Status der Zuordnung, Verfuegbarkeit, Genres und Laufzeit."

    public static let titelPruefen = "Zeigt einen Titel vollstaendig: Identitaet mit Status und Belegen (z. B. Jahr Bestand gegen TMDB, Laufzeit Playlist gegen TMDB), Metadaten (Beschreibung, Genres, Regie, Besetzung, FSK) in sprache, alle Fassungen mit Speicherorten und Technik, Wiedergabestand. Dazu eine Bewertung mit Hinweisen, was zu tun ist."

    public static func merkliste(_ l: Liste<ListenEintrag>) -> String {
        l.eintraege.isEmpty ? "Merkliste leer."
            : "\(l.eintraege.count) auf der Merkliste: " + l.eintraege.prefix(20).map { "\($0.titel?.titel ?? $0.titelId) (\($0.titelId))" }.joined(separator: "; ")
            + (l.weiter.map { "; weitere mit nach: \($0)" } ?? "")
    }

    public static func profile(_ p: Werkzeugdaten.ProfileAuflistenAusgabe) -> String {
        "\(p.eintraege.count) Profil(e): " + p.eintraege.map { x in
            x.name + " (\(x.id)" + (x.standard ? ", Standard" : "") + (x.fsk.map { ", bis FSK \($0)" } ?? "") + (x.pinGesetzt ? ", PIN" : "")
                + (x.id == p.aktiv ? ", aktiv" : "") + ")"
        }.joined(separator: "; ")
    }

    public static func merkliste(_ e: Werkzeugdaten.MerklisteSetzenAusgabe) -> String {
        e.gemerkt ? "\(e.titelId) steht auf der Merkliste." : "\(e.titelId) steht nicht (mehr) auf der Merkliste."
    }

    public static func genres(_ g: GenreListe) -> String {
        g.eintraege.isEmpty ? "Keine Genres (noch keine Metadaten geholt)."
            : "\(g.eintraege.count) Genre-Familien: " + g.eintraege.prefix(12).map { "\($0.name) (\($0.anzahl), \($0.id))" }.joined(separator: "; ")
    }

    public static func serien(_ l: Serienliste) -> String {
        l.eintraege.isEmpty ? "Keine Serien im Katalog."
            : "\(l.gesamt ?? l.eintraege.count) Serien: " + l.eintraege.map { s in
                "\(s.titel) [\(s.id)]: \(s.folgen) Folgen in \(s.staffeln.count) Staffel(n)" + (s.naechsteFolge.map { ", weiter mit \($0)" } ?? "")
            }.joined(separator: "; ")
    }

    public static func folgen(_ l: Suchergebnis) -> String {
        l.eintraege.isEmpty ? "Keine Folgen."
            : "\(l.gesamt ?? l.eintraege.count) Folgen: " + l.eintraege.prefix(12).map { t in
                let nr = t.serie.map { "S\($0.staffel ?? 0)E\($0.folge ?? 0) " } ?? ""
                return "\(nr)\(t.titel) [\(t.id)]"
            }.joined(separator: "; ")
    }

    public static func stapel(_ r: StapelErgebnis) -> String {
        "\(r.neu) Auftraege angelegt, \(r.eintraege.count - r.neu) gab es schon, \(r.abgelehnt.count) abgelehnt"
            + (r.abgelehnt.isEmpty ? "." : ": " + r.abgelehnt.prefix(5).map { "\($0.titelId) \($0.grund)" }.joined(separator: "; "))
    }

    /// "Nachtfenster 23:00-06:30 (zu), Reihenfolge weiterschauen, gleichzeitig 1, je Tag ohne Grenze; aus der API: ..."
    public static func einstellungen(_ e: Einstellungen, geaendert: [String]? = nil) -> String {
        var z = "Nachtfenster " + (e.umwandlungNachtfenster.map { "\($0) (\(e.nachtfensterOffen == true ? "offen" : "zu"))" } ?? "keins (jederzeit)")
        z += ", Reihenfolge \(e.umwandlungReihenfolge), gleichzeitig \(e.umwandlungGleichzeitig.map(String.init) ?? "ohne Grenze")"
        z += ", je Tag \(e.umwandlungenJeTag.map(String.init) ?? "ohne Grenze")."
        let api = e.herkunft.filter { $0.value == "api" }.keys.sorted()
        if !api.isEmpty { z += " Ueber die API gesetzt: \(api.joined(separator: ", "))." }
        if let geaendert { z = (geaendert.isEmpty ? "Nichts geaendert. " : "Geaendert: \(geaendert.joined(separator: ", ")). ") + z }
        return z
    }

    public static func einreihung(_ e: Einreihung) -> String {
        var z = [e.meldung + "."]
        if let f = e.nachtfenster { z.append("Abgeholt wird nur im Nachtfenster \(f)" + (e.nachtfensterOffen == true ? " (jetzt offen)." : ".")) }
        if !e.abgelehnt.isEmpty { z.append("Abgelehnt: " + e.abgelehnt.prefix(5).map { "\($0.titelId) \($0.grund)" }.joined(separator: "; ")) }
        if let u = e.uebersprungen, !u.isEmpty {
            // Je Grund die Zahl (Abbilder mit Folgen zaehlen ihre Folgen), haeufigster zuerst
            var je: [String: Int] = [:]
            for x in u { je[x.grundCode ?? x.grund, default: 0] += max(1, x.folgen ?? 1) }
            z.append("Nicht dabei: " + je.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.map { "\($0.value) \($0.key)" }.joined(separator: ", ") + ".")
        }
        z += e.titel.prefix(20).map { t in
            "\(t.titelId) \(t.titel)" + (t.staffel.map { s in " S\(s)E\(t.folge ?? 0)" } ?? t.jahr.map { " (\($0))" } ?? "") + (t.auftragId.map { " -> \($0)" } ?? "")
        }
        if e.titel.count > 20 { z.append("... und \(e.titel.count - 20) weitere") }
        return z.joined(separator: "\n")
    }

    /// `auftraege_uebersicht`: die Meldung der Uebersicht, dazu Wartegrund und naechster Beginn.
    public static func uebersicht(_ u: Auftragsuebersicht) -> String {
        var z = u.meldung
        if let w = u.wartetAuf { z += "; wartet auf \(w)" }
        if let s = u.naechsterStart { z += ", naechster Beginn \(s)" }
        if let f = u.fertigEtwa { z += ", fertig etwa \(f)" }
        return z + "."
    }

    /// `auftrag_abbrechen`, `auftrag_wiederholen`.
    public static func auftrag(_ a: Auftrag, _ was: String) -> String {
        "Auftrag \(a.id) (\(a.art.rawValue)) \(was): \(a.status.rawValue)\(a.meldung.map { ", \($0)" } ?? "")."
    }

    public static func aufraeumen(_ a: Aufraeumen) -> String {
        var z = [a.meldung + "."]
        if !a.verschoben.isEmpty { z.append((a.probe ? "Kaemen nach " : "Nach ") + a.ziel + ": " + a.verschoben.prefix(20).joined(separator: "; ") + (a.verschoben.count > 20 ? " ..." : "")) }
        if !a.titelEntfernt.isEmpty { z.append("Titel " + (a.probe ? "fielen weg" : "entfernt") + ": " + a.titelEntfernt.prefix(20).joined(separator: ", ")) }
        z += a.bleibt.prefix(10).map { "\($0.pfad): \($0.grund)" }
        if let f = a.fehler, !f.isEmpty { z.append("Nicht verschoben (siehe Log): " + f.joined(separator: "; ")) }
        return z.joined(separator: "\n")
    }

    public static func versatz(_ v: Versatz) -> String {
        "\(v.dateiId): Ton \(v.tonMs) ms, Untertitel \(v.untertitelMs) ms" + (v.geaendertAm.map { " (geaendert \($0))" } ?? " (nie gesetzt)")
    }

    public static func gleiche(_ r: GleicheFilmeErgebnis) -> String {
        r.entscheidung == .zusammenlegen
            ? "Zusammengelegt: \(r.bleibt ?? "?") bleibt" + ((r.entfernt ?? []).isEmpty ? "." : ", entfernt \((r.entfernt ?? []).joined(separator: ", ")).")
            : "Als verschiedene Filme vermerkt."
    }

    /// Bereich wie `PUT /dateien/{id}/versatz`; mindestens ein Wert.
    public static func pruefeVersatz(_ e: Werkzeugdaten.VersatzSetzenEingabe) throws {
        guard e.tonMs != nil || e.untertitelMs != nil else { throw WerkzeugFehler("ton_ms oder untertitel_ms angeben.") }
        let g = Versatz.grenzeMs
        for (feld, w) in [("ton_ms", e.tonMs), ("untertitel_ms", e.untertitelMs)] {
            if let w, !(-g...g).contains(w) { throw WerkzeugFehler("\(feld): \(-g) bis \(g) Millisekunden, nicht \(w).") }
        }
    }
}

extension Seitenweise {
    /// Erster Eintrag der Seite aus `nach` (Cursor `weiter`) oder dem veralteten `ab`; ein ungueltiges
    /// `nach` ist ein Werkzeugfehler, den das Modell lesen kann.
    public func erster() throws -> Int {
        guard let n = start else { throw WerkzeugFehler("nach: der Wert weiter der vorigen Antwort (z. B. s20), nicht \(nach ?? "").") }
        return n
    }
}

extension Werkzeugtexte {
    /// `aktualisierung_pruefen` und `aktualisierung_einspielen`: Stand in einem Satz.
    public static func aktualisierung(_ s: Aktualisierung) -> String {
        var t = "Laufende Fassung \(s.version)"
        if s.kanal == nil { return t + "; kein Aktualisierungskanal eingestellt." }
        if let v = s.verfuegbar { t += ", verfuegbar \(v.version)\(v.hinweis.map { " (\($0))" } ?? "")" }
        switch s.zustand {
        case .laeuft: t += "; Aktualisierung laeuft (\(s.schritt ?? "-")\(s.prozent.map { ", \($0) %" } ?? ""))"
        case .fertig: t += s.neustartNoetig == true ? "; neue Fassung eingesetzt, Neustart noetig" : "; letzte Aktualisierung fertig"
        case .fehlgeschlagen: t += "; letzte Aktualisierung gescheitert: \(s.grund?.rawValue ?? "-")\(s.detail.map { " (\($0))" } ?? "")"
        case .keine: t += "; nichts Neueres"
        default: break
        }
        t += ", Weg \(s.weg.rawValue)."
        if let h = s.hinweis { t += " " + h }
        return t
    }
}
