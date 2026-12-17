/// Rechte-Matrix: jede Operation der Beschreibung mit der Anmeldung, die sie verlangt, und daraus
/// die erwartete Antwort je Recht (401 ohne Token, 403 ohne das Recht). Quelle fuer
/// `protokoll/rechte.md` (`markdown()`), den Server-Test `RechtematrixTests` und Pruefpunkt S50.
public enum Rechtematrix {
    public enum Anmeldung: Sendable, Equatable {
        /// ohne Token (Selbstauskunft, Kopplung)
        case keine
        /// irgendein gueltiges Token
        case token
        case recht(Recht)
        /// Recht, und das Objekt gehoert dem Token (eigenes Geraet, eigenes Token) oder es hat `verwalten`.
        /// Die Beispielpfade nennen ein fremdes Objekt.
        case eigenesOderVerwalten(Recht?)
        /// nur das Geraet selbst (fremdes Objekt: 403 fuer jedes Token)
        case nurEigenes
        /// in der Beschreibung, im Server noch nicht umgesetzt: 404 `pfad_unbekannt` fuer alle
        case nichtUmgesetzt
    }

    public enum Erwartung: Sendable, Equatable {
        /// weder 401 noch 403 (Status sonst egal, etwa 404 fuer ein unbekanntes Beispiel-Objekt)
        case durch
        case status(Int)

        public func passt(_ s: Int) -> Bool {
            switch self {
            case .durch: s != 401 && s != 403
            case let .status(x): s == x
            }
        }

        public var text: String {
            switch self { case .durch: "durch"; case let .status(x): String(x) }
        }
    }

    public struct Zeile: Sendable, Equatable {
        public var methode: String
        /// Pfad wie in openapi.yaml (unter `/api/v1`)
        public var pfad: String
        public var anmeldung: Anmeldung
        public var hinweis: String?

        public init(_ methode: String, _ pfad: String, _ anmeldung: Anmeldung, _ hinweis: String? = nil) {
            self.methode = methode; self.pfad = pfad; self.anmeldung = anmeldung; self.hinweis = hinweis
        }

        /// Beispielpfad: Platzhalter durch Werte ersetzt; `geraet` und `token` nennen fremde Objekte.
        public func beispiel(geraet: String = "ger-fremd", token: String = "tok-fremd") -> String {
            var p = pfad
            for (k, w) in Rechtematrix.beispielwerte { p = p.replacing("{\(k)}", with: w) }
            return p.replacing("{geraet_id}", with: geraet).replacing("{token_id}", with: token)
        }

        /// Wert von `x-recht` an der Operation in openapi.yaml; nil, wo der Server sie nicht umsetzt.
        public var xRecht: String? {
            switch anmeldung {
            case .keine: "keine"
            case .token: "token"
            case let .recht(r): r.rawValue
            case let .eigenesOderVerwalten(r): (r?.rawValue ?? "token") + ", eigenes oder verwalten"
            case .nurEigenes: "token, nur das Geraet selbst"
            case .nichtUmgesetzt: nil
            }
        }

        /// Erwartete Antwort; `rechte` nil heisst ohne Token.
        public func erwartet(_ rechte: Set<Recht>?) -> Erwartung {
            switch anmeldung {
            case .keine: return .durch
            case .nichtUmgesetzt: return .status(404)
            case .token: return rechte == nil ? .status(401) : .durch
            case let .recht(r):
                guard let rechte else { return .status(401) }
                return rechte.contains(r) ? .durch : .status(403)
            case let .eigenesOderVerwalten(r):
                guard let rechte else { return .status(401) }
                if let r, !rechte.contains(r) { return .status(403) }
                return rechte.contains(.verwalten) ? .durch : .status(403)
            case .nurEigenes:
                return rechte == nil ? .status(401) : .status(403)
            }
        }
    }

    static let beispielwerte: [(String, String)] = [
        ("pairing_id", "pair-pruef"), ("profil_id", "pro-pruef"), ("titel_id", "tit-1"), ("serie_id", "ser-pruef"), ("bild_art", "poster"), ("kandidat", "Q1"),
        ("datei_id", "dat-1"), ("innerer_pfad", "BDMV/index.bdmv"), ("hls_pfad", "master.m3u8"), ("spur", "3"),
        ("nummer", "1"), ("quelle_id", "q-1"), ("liste", "merkliste"), ("auftrag_id", "auf-1"),
    ]

    public static let alleRechte: [Recht] = [.lesen, .abspielen, .steuern, .pflegen, .umwandeln, .verwalten, .messen]

    public static let zeilen: [Zeile] = [
        Zeile("GET", "/server", .keine),
        Zeile("GET", "/gesundheit", .keine, "fuer Healthchecks; Anfragegrenze gilt"),
        Zeile("GET", "/metrics", .recht(.messen), "Prometheus-Textformat"),
        Zeile("POST", "/einrichtung", .keine, "nur solange kein Token mit verwalten existiert, nur aus dem eigenen Netz (sonst 409 bzw. 403)"),
        Zeile("GET", "/einrichtung/laufwerke", .recht(.verwalten), "eingehaengte Laufwerke mit Vorschlaegen fuer Quellen"),
        Zeile("GET", "/aktualisierung", .recht(.verwalten), "Kanal, verfuegbare Fassung, letzter Lauf"),
        Zeile("POST", "/aktualisierung/pruefen", .recht(.verwalten), "Freigabeliste jetzt lesen"),
        Zeile("POST", "/aktualisierung/einspielen", .recht(.verwalten), "laden, pruefen (SHA-256, Ed25519), einspielen; 409 ohne passende Fassung"),
        Zeile("GET", "/aktualisierung/kanal/zertifikat", .recht(.verwalten), "Zertifikat des Kanals zum Vergleichen; 409 ohne Kanal, 502 nicht erreichbar"),
        Zeile("PUT", "/aktualisierung/kanal/vertrauen", .recht(.verwalten), "dem Schluessel des Kanals trauen; 409 anderer Schluessel oder Konfiguration"),
        Zeile("DELETE", "/aktualisierung/kanal/vertrauen", .recht(.verwalten), "Vertrauen vom Web-Client entfernen"),
        Zeile("GET", "/pairing", .recht(.verwalten), "wartende Kopplungen mit Code, fuer die Web-Oberflaeche"),
        Zeile("POST", "/pairing", .keine, "Kopplung anfragen; Versuchsgrenze je Quelle"),
        Zeile("GET", "/pairing/{pairing_id}", .keine),
        Zeile("POST", "/pairing/{pairing_id}/bestaetigen", .keine, "Code statt Token"),
        Zeile("POST", "/pairing/{pairing_id}/freigeben", .recht(.verwalten), "Freigabe am Server, das Geraet bestaetigt selbst"),
        Zeile("GET", "/ich", .token),
        Zeile("POST", "/ich/erneuern", .token),
        Zeile("PATCH", "/ich", .recht(.steuern), "aktives Profil waehlen"),
        Zeile("GET", "/profile", .recht(.lesen)),
        Zeile("POST", "/profile", .recht(.pflegen)),
        Zeile("GET", "/profile/{profil_id}", .recht(.lesen)),
        Zeile("PATCH", "/profile/{profil_id}", .recht(.pflegen)),
        Zeile("DELETE", "/profile/{profil_id}", .recht(.pflegen)),
        Zeile("GET", "/audit", .recht(.verwalten)),
        Zeile("GET", "/tokens", .recht(.verwalten)),
        Zeile("POST", "/tokens", .recht(.verwalten)),
        Zeile("DELETE", "/tokens/{token_id}", .eigenesOderVerwalten(nil), "das eigene immer, fremde mit `verwalten`"),
        Zeile("GET", "/titel", .recht(.lesen)),
        Zeile("GET", "/export", .recht(.verwalten)),
        Zeile("GET", "/einstellungen", .recht(.verwalten)),
        Zeile("PATCH", "/einstellungen", .recht(.verwalten), "Nachtfenster, Reihenfolge, Grenzen des Umwandlers"),
        Zeile("GET", "/genres", .recht(.lesen)),
        Zeile("GET", "/serien", .recht(.lesen)),
        Zeile("GET", "/serien/{serie_id}/folgen", .recht(.lesen)),
        Zeile("GET", "/serien/{serie_id}/bilder/{bild_art}", .recht(.lesen)),
        Zeile("GET", "/titel/{titel_id}", .recht(.lesen)),
        Zeile("GET", "/titel/{titel_id}/identitaet", .recht(.lesen)),
        Zeile("PUT", "/titel/{titel_id}/identitaet", .recht(.pflegen)),
        Zeile("GET", "/titel/{titel_id}/pruefberichte", .recht(.lesen)),
        Zeile("PUT", "/titel/{titel_id}/pruefberichte", .recht(.pflegen)),
        Zeile("GET", "/titel/{titel_id}/fassungen", .recht(.lesen)),
        Zeile("GET", "/titel/{titel_id}/bilder/{bild_art}", .recht(.lesen)),
        Zeile("GET", "/titel/{titel_id}/kandidaten/{kandidat}/bild", .recht(.lesen), "Poster eines Kandidaten der Pruefliste"),
        Zeile("GET", "/pruefen", .recht(.lesen)),
        Zeile("POST", "/pruefen/gleiche-filme", .recht(.pflegen)),
        Zeile("GET", "/dateien/{datei_id}", .recht(.lesen)),
        Zeile("GET", "/dateien/{datei_id}/stream", .recht(.abspielen), "auch mit Zugangs-URL (`?zugang=`)"),
        Zeile("HEAD", "/dateien/{datei_id}/stream", .recht(.abspielen)),
        Zeile("GET", "/dateien/{datei_id}/inhalt/{innerer_pfad}", .recht(.abspielen)),
        Zeile("GET", "/dateien/{datei_id}/titelstrom", .recht(.abspielen)),
        Zeile("GET", "/dateien/{datei_id}/hls/{hls_pfad}", .recht(.abspielen)),
        Zeile("GET", "/dateien/{datei_id}/untertitel", .recht(.abspielen)),
        Zeile("GET", "/dateien/{datei_id}/untertitel/{spur}", .recht(.abspielen)),
        Zeile("GET", "/dateien/{datei_id}/untertitel/{spur}/bilder/{nummer}", .recht(.abspielen), "PGS und VobSub aus MKV"),
        Zeile("GET", "/dateien/{datei_id}/kapitel", .recht(.abspielen)),
        Zeile("GET", "/dateien/{datei_id}/versatz", .recht(.lesen)),
        Zeile("PUT", "/dateien/{datei_id}/versatz", .recht(.abspielen)),
        Zeile("GET", "/quellen", .recht(.lesen), "Quellen kommen aus der Konfiguration; wurzel nur mit pflegen oder verwalten"),
        Zeile("POST", "/quellen", .recht(.verwalten), "Ordner als Quelle aufnehmen, ohne Neustart"),
        Zeile("GET", "/quellen/{quelle_id}", .recht(.lesen)),
        Zeile("DELETE", "/quellen/{quelle_id}", .recht(.verwalten), "nur mit POST /quellen aufgenommene (entfernbar), sonst 409"),
        Zeile("GET", "/quellen/{quelle_id}/inhalt", .recht(.verwalten), "Dateien wie auf dem Datentraeger, mit Sidecar-Zustand"),
        Zeile("GET", "/quellen/{quelle_id}/befunde", .recht(.verwalten), "verwaiste Sidecars mit Kandidat und Vorschlag, nur lesend"),
        Zeile("GET", "/standbilder", .recht(.verwalten), "Standbilder aus eigenen Dateien, Standard nur ungepruefte"),
        Zeile("GET", "/standbilder/{titel_id}/bild", .recht(.verwalten), "Standbild auch vor der Freigabe"),
        Zeile("POST", "/standbilder/{titel_id}/freigeben", .recht(.verwalten), "Standbild als Hintergrund zeigen"),
        Zeile("POST", "/standbilder/{titel_id}/verwerfen", .recht(.verwalten), "Standbild loeschen, neuer Auftrag an anderer Stelle"),
        Zeile("POST", "/quellen/{quelle_id}/scannen", .recht(.pflegen), "Einlesen jetzt, 202 mit Auftrag art scan, 409 wenn schon einer laeuft"),
        Zeile("POST", "/quellen/{quelle_id}/aufraeumen", .recht(.pflegen), "verwaiste Sidecars nach .verwaist/, ?probe=1 zaehlt nur"),
        Zeile("POST", "/wiedergabe/aushandeln", .recht(.abspielen)),
        Zeile("GET", "/geraete", .recht(.lesen)),
        Zeile("GET", "/geraete/{geraet_id}", .recht(.lesen)),
        Zeile("PATCH", "/geraete/{geraet_id}", .eigenesOderVerwalten(.lesen)),
        Zeile("DELETE", "/geraete/{geraet_id}", .eigenesOderVerwalten(.lesen)),
        Zeile("POST", "/geraete/{geraet_id}/wiedergabe", .recht(.steuern)),
        Zeile("POST", "/geraete/{geraet_id}/befehle", .recht(.steuern)),
        Zeile("PUT", "/geraete/{geraet_id}/zustand", .nurEigenes, "meldet das Geraet selbst"),
        Zeile("GET", "/fortschritt", .recht(.lesen)),
        Zeile("GET", "/fortschritt/{titel_id}", .recht(.lesen)),
        Zeile("PUT", "/fortschritt/{titel_id}", .recht(.abspielen)),
        Zeile("DELETE", "/fortschritt/{titel_id}", .recht(.abspielen)),
        Zeile("GET", "/listen/{liste}", .recht(.lesen)),
        Zeile("GET", "/listen/{liste}/{titel_id}", .recht(.lesen)),
        Zeile("PUT", "/listen/{liste}/{titel_id}", .recht(.abspielen)),
        Zeile("DELETE", "/listen/{liste}/{titel_id}", .recht(.abspielen)),
        Zeile("GET", "/ereignisse", .recht(.lesen)),
        Zeile("GET", "/auftraege", .recht(.lesen)),
        Zeile("POST", "/auftraege", .recht(.pflegen)),
        Zeile("GET", "/auftraege/{auftrag_id}", .recht(.lesen)),
        Zeile("DELETE", "/auftraege/{auftrag_id}", .recht(.pflegen)),
        Zeile("POST", "/auftraege/{auftrag_id}/wiederholen", .recht(.pflegen), "nach fehler oder abgebrochen neu anlegen"),
        Zeile("POST", "/auftraege/abholen", .recht(.umwandeln)),
        Zeile("POST", "/auftraege/stapel", .recht(.pflegen), "ein Auftrag je Titel oder Folge einer Staffel"),
        Zeile("POST", "/auftraege/einreihen", .recht(.pflegen), "video_umwandeln fuer alle DVD-Titel, ?probe=1 zaehlt nur"),
        Zeile("GET", "/auftraege/uebersicht", .recht(.lesen), "Stand, Restzeit und Platz der Warteschlange"),
        Zeile("PUT", "/auftraege/{auftrag_id}/fortschritt", .recht(.umwandeln)),
        Zeile("PUT", "/auftraege/{auftrag_id}/ergebnis", .recht(.umwandeln)),
    ]

    static func anmeldungText(_ a: Anmeldung) -> String {
        switch a {
        case .keine: "ohne Token"
        case .token: "Token"
        case let .recht(r): "`\(r.rawValue)`"
        case let .eigenesOderVerwalten(r): (r.map { "`\($0.rawValue)`, " } ?? "") + "eigenes oder `verwalten`"
        case .nurEigenes: "nur das Geraet selbst"
        case .nichtUmgesetzt: "nicht umgesetzt"
        }
    }

    /// Inhalt von `protokoll/rechte.md`.
    public static func markdown() -> String {
        var z = [
            "# Rechte-Matrix", "",
            "Jede Operation aus `openapi.yaml` mit der Anmeldung, die sie verlangt, und der erwarteten Antwort",
            "ohne Token und mit einem Token, das genau ein Recht hat. \"durch\" heisst: weder 401 noch 403 (der",
            "Status haengt dann vom Beispiel ab, etwa 404 fuer ein unbekanntes Objekt). Die Beispielpfade nennen",
            "bei Geraeten und Tokens ein fremdes Objekt. Rechte schliessen einander nicht ein: auch `verwalten`",
            "darf nur, was es ausdruecklich nennt. In openapi.yaml steht dasselbe je Operation als `x-recht`.", "",
            "Pruefen: `RechtematrixTests` (Server, alle Zeilen mit jedem Recht, dazu Abgleich mit openapi.yaml)",
            "und Pruefpunkt S50 (Pruef-CLI; schickt nur Anfragen, die abgewiesen werden muessen).",
            "Diese Seite schreibt `Rechtematrix.markdown()` (FilmhortProtokoll); `FILMHORT_GOLDEN=schreiben swift test",
            "--filter Rechtematrix` in FilmhortProtokoll erneuert sie.", "",
            "| Methode | Pfad | Anmeldung | ohne Token | " + alleRechte.map(\.rawValue).joined(separator: " | ") + " | Hinweis |",
            "|---|---|---|---|" + String(repeating: "---|", count: alleRechte.count) + "---|",
        ]
        for r in zeilen {
            let spalten = [r.erwartet(nil).text] + alleRechte.map { r.erwartet([$0]).text }
            z.append("| \(r.methode) | `\(r.pfad)` | \(anmeldungText(r.anmeldung)) | " + spalten.joined(separator: " | ") + " | \(r.hinweis ?? "") |")
        }
        return z.joined(separator: "\n") + "\n"
    }
}
