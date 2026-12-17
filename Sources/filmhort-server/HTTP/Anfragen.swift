import FilmhortKern
import FilmhortMCP
import FilmhortProtokoll
#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif
import Logging
import NIOCore
import NIOHTTP1
import NIOPosix

/// Was jede Verbindung braucht.
struct Dienste: Sendable {
    /// Fehlversuche beim Profilwechsel mit PIN (Anfragen+Profile.swift).
    var pinSperre = PinSperre()
    let katalog: Katalog
    let zugang: Zugang
    let kopplungen: Kopplungen
    let pool: NIOThreadPool
    let logger: Logger
    let blockgroesse: Int
    let vorauslesen: Int
    /// Anzeigename fuer `/server`.
    let name: String
    /// SHA-256 des Zertifikats, hex mit Doppelpunkten; nil ohne TLS.
    let fingerabdruck: String?
    /// SHA-256 des oeffentlichen Schluessels (SPKI), Base64; das pinnen Clients (docs/offen.md 8).
    let schluesselFingerabdruck: String?
    let pairingOffen: Bool
    let ereignisse: Ereignisse
    /// Long Polling von `POST /auftraege/abholen` in Sekunden (Beschreibung: bis zu 30).
    var abholenWarten: Int = 30
    /// Lebenszeichen im Ereignisstrom (Beschreibung: alle 20 Sekunden).
    var herzschlagSekunden: Int64 = 20
    let pufferstand = Pufferstand()
    let steuerung = Steuerung()
    /// Indizes fuer das HLS-Remux (Cues, Codec-Angaben), zuletzt benutzte zuerst behalten.
    let hls = HLS.Ablage()
    /// Tonspuren der Begleitton-Dateien fuer das HLS-Remux (Auftrag Server 70).
    let begleitablage = HLS.Begleitablage()
    /// Was laufende HLS-Segmentanfragen halten (je Verbindung hoechstens `vorauslesen` plus Lesefenster).
    let hlsSegmente = HLSSegmentstand()
    /// Anlauf je HLS-Stream: Vorrang und Vorlesen fuer die ersten Segmente (HLS/HLS+Anlauf.swift, Server-Sitzung 46).
    let anlauf = Anlauf()
    /// Zuletzt gelesene Untertitelspuren fuer `/untertitel/{spur}`.
    var untertitel = Untertitel.Ablage()
    /// Zuletzt ausgelieferte Untertitelbilder (PNG) fuer `/untertitel/{spur}/bilder/{nummer}`.
    let untertitelbilder = Bilduntertitel.Bilder()
    /// Gelesene Untertiteldateien neben dem Film fuer das HLS-Remux (`s<n>.m3u8`, Server-Sitzung 39).
    let untertitelDateien = Untertiteldateien.Ablage()
    /// `/mcp`; nil = aus.
    var mcp: StreamableHTTPTransport?
    /// Zwischenspeicher fuer Abgleich und Poster; nil = Abgleich aus.
    var ablage: Ablage?
    /// Abgleich (fuer das erste Nachsehen eines Logos bei TMDB, Server-Sitzung 73); nil ohne Abgleich.
    var abgleich: Abgleich?
    /// Ordner des Browser-Clients fuer `/web/`; nil = keiner.
    var webOrdner: String?
    var cors = Cors()
    /// Schluessel der Kommandozeile am Server (`<daten>/ort.schluessel`); nil = keine (Tests, Datei nicht schreibbar).
    var ortsschluessel: String?
    /// Geoeffnete Abbilder fuer `/inhalt` (Dateisystem einmal lesen, nicht je Range-Anfrage).
    let abbilder = Abbildablage()
    /// Grenzen je Client und Leerlauf (Konfiguration `verbindungenJeClient`, `leerlaufSekunden`).
    var verbindungen = Verbindungen()
    /// Fehlversuche und Anfragen je Quelladresse bei der Kopplung.
    var versuchsgrenze = Versuchsgrenze()
    /// Audit-Log (Datei `audit.jsonl` im Datenverzeichnis, `GET /audit`).
    var audit = Audit()
    /// Laufzeit neuer Tokens nach Kopplung und Erneuern (Sekunden); nil = ohne Ablauf.
    var tokenLaufzeit: Int64?
    /// Anfragegrenze je Token und je Verbindung fuer Katalogrouten; nil = aus (Tests).
    var anfragegrenze: Anfragegrenze?
    /// Loadavg, iowait, Dauer der letzten Katalogabfrage und Medienanfragen (`GET /server`, `last`).
    let last = Laststand()
    /// Hohe Last des Rechners (Hintergrund.swift); nil unter macOS und in Tests.
    var lastdruck: Lastdruck?
    /// `GET/PATCH /einstellungen`; nil = Route antwortet 404.
    var einstellungen: Einstellungsablage?
    /// Quellen zur Laufzeit (`POST /quellen`, `DELETE /quellen/{id}`); nil = nur die aus der Konfiguration.
    var quellenverwaltung: Quellenverwaltung?
    /// Weitere Ordner fuer `GET /einrichtung/laufwerke` (Konfiguration `einrichtungSuchorte`).
    var einrichtungSuchorte: [String] = []
    /// Platz im Datenordner und bei den Sicherungen (Selbstschutz); nil in Tests ohne.
    var platzwache: Platzwache?
    /// Selbstaktualisierung (Aktualisierung/Aktualisierer.swift); ohne: Kanal aus.
    var aktualisierer: Aktualisierer?
    /// Der vorige Lauf endete ohne sauberes Ende (Absturzmarke): `GET /gesundheit` nennt es eine Stunde lang.
    var absturzVorher = false
    /// Zaehler fuer `GET /metrics` und Laufzeit fuer `GET /gesundheit`.
    let messwerte = Messwerte()

    /// Laeuft gerade ein Stream (Medienanfrage oder ausgelieferter Block in den letzten 20 s)?
    func streamLaeuft() -> Bool {
        last.streamLaeuft() || Anfragegrenze.uhr() - pufferstand.zuletzt < Laststand.streamNachlauf
    }

    /// Worauf `streamLaeuft` gerade zeigt, fuer das Log: die letzte Medienanfrage, sonst eine laufende Auslieferung.
    func streamWer() -> String? {
        last.streamWer() ?? (Anfragegrenze.uhr() - pufferstand.zuletzt < Laststand.streamNachlauf ? "laufende Auslieferung, \(pufferstand.aktuell) Bytes im Puffer" : nil)
    }
}

/// Pfade der API unter `/api/v1` und wer sie aufrufen darf.
enum FreigabeBezug { case titel(Int64), datei(Int64), serie(String) }

enum Ziel: Equatable {
    case server
    /// `GET /gesundheit` (ohne Token) und `GET /metrics` (Recht `messen`; Server-Sitzung 24)
    case gesundheit
    case metrics
    case pairing
    case pairingVorgang(String)
    case pairingBestaetigen(String)
    case pairingFreigeben(String)
    case tokens
    case token(String)
    case titelListe
    case genres
    case serien
    case serienFolgen(String)
    /// `/serien/{id}/bilder/{art}`
    case serienBild(String, String)
    case titel(String)
    case identitaet(String)
    case fassungen(String)
    case bild(String, String)
    /// `/titel/{id}/kandidaten/{kandidat}/bild` (Server-Sitzung 54)
    case kandidatBild(String, String)
    case pruefberichte(String)
    case datei(String)
    case stream(String)
    /// Datei oder Ordner im Abbild; der innere Pfad dekodiert, Ordner enden auf `/` (oder leer).
    case inhalt(String, String)
    /// `/dateien/{id}/titelstrom`: Clips der Playlist bzw. Zellen des DVD-Titels als eine Datei
    case titelstrom(String)
    case kapitel(String)
    /// `/dateien/{id}/versatz` (Ton- und Untertitel-Versatz)
    case versatz(String)
    case untertitel(String)
    /// `/dateien/{id}/untertitel/{spur}`
    case untertitelSpur(String, String)
    /// `/dateien/{id}/untertitel/{spur}/bilder/{nummer}`
    case untertitelBild(String, String, String)
    case hls(String, String)
    case ereignisse
    case auftraege
    case auftrag(String)
    case abholen
    /// `POST /auftraege/stapel`: ein Auftrag je Titel einer Liste oder Staffel (Server-Sitzung 16)
    case stapel
    /// `POST /auftraege/{id}/wiederholen`: einen beendeten Auftrag (fehler, abgebrochen) neu anlegen
    case auftragWiederholen(String)
    /// `POST /auftraege/einreihen`: video_umwandeln fuer alle DVD-Titel mit umwandlung moeglich (Server-Sitzung 18)
    case einreihen
    case fortschritt(String)
    /// Ausserhalb der Beschreibung: Ergebnis des Umwandlers hochladen (docs/offen.md 20).
    case ergebnis(String)
    case geraete
    case geraet(String)
    case geraetWiedergabe(String)
    case geraetBefehle(String)
    case geraetZustand(String)
    /// `/fortschritt` und `/fortschritt/{titel_id}` (Wiedergabestand; nicht `fortschritt` der Auftraege)
    case weiterschauen
    case titelFortschritt(String)
    /// `/listen/{liste}` und `/listen/{liste}/{titel_id}` (Listen je Konto, `Listen`)
    case liste(String)
    case listenEintrag(String, String)
    case pruefen
    /// `POST /pruefen/gleiche-filme`
    case gleicheFilme
    /// `GET /ich`
    case ich
    /// `POST /ich/erneuern`
    case ichErneuern
    /// `GET`/`POST /profile`
    case profile
    /// `GET`/`PATCH`/`DELETE /profile/{id}`
    case profil(String)
    /// `GET /audit`
    case audit
    case aushandeln
    /// `GET /export`: Katalogzustand fuer Sicherung und Umzug (Katalog+Export.swift)
    case export
    /// `GET /quellen` und `GET /quellen/{id}` (Server-Sitzung 16)
    case quellen
    case quelle(String)
    /// `POST /quellen/{id}/aufraeumen` (Server-Sitzung 20)
    case quelleAufraeumen(String)
    /// `POST /quellen/{id}/scannen` und `GET /quellen/{id}/inhalt` (Server-Sitzung 26)
    case quelleScannen(String)
    case quelleInhalt(String)
    /// `GET /quellen/{id}/befunde` (Server-Sitzung 34)
    case quelleBefunde(String)
    /// `GET/PATCH /einstellungen` und `GET /auftraege/uebersicht` (Server-Sitzung 19)
    case einstellungen
    case auftraegeUebersicht
    /// `POST /einrichtung` und `GET /einrichtung/laufwerke` (Server-Sitzung 31)
    case einrichtung
    case einrichtungLaufwerke
    /// `GET /aktualisierung`, `POST /aktualisierung/pruefen` und `/einspielen` (Server-Sitzung 32)
    case aktualisierung
    case aktualisierungPruefen
    case aktualisierungEinspielen
    /// `GET /aktualisierung/kanal/zertifikat`, `PUT`/`DELETE /aktualisierung/kanal/vertrauen` (Server-Sitzung 53)
    case aktualisierungKanalZertifikat
    case aktualisierungKanalVertrauen
    /// Freigabe der Standbilder (Server-Sitzung 73, Auftrag 68): `GET /standbilder`, `GET /standbilder/{id}/bild`,
    /// `POST /standbilder/{id}/freigeben`, `POST /standbilder/{id}/verwerfen`
    case standbilder
    case standbildBild(String)
    case standbildFreigeben(String)
    case standbildVerwerfen(String)

    init?(_ t: [String]) {
        switch (t.count, t.first) {
        case (1, "server"): self = .server
        case (1, "gesundheit"): self = .gesundheit
        case (1, "metrics"): self = .metrics
        case (1, "einrichtung"): self = .einrichtung
        case (2, "einrichtung") where t[1] == "laufwerke": self = .einrichtungLaufwerke
        case (1, "aktualisierung"): self = .aktualisierung
        case (2, "aktualisierung") where t[1] == "pruefen": self = .aktualisierungPruefen
        case (2, "aktualisierung") where t[1] == "einspielen": self = .aktualisierungEinspielen
        case (3, "aktualisierung") where t[1] == "kanal" && t[2] == "zertifikat": self = .aktualisierungKanalZertifikat
        case (3, "aktualisierung") where t[1] == "kanal" && t[2] == "vertrauen": self = .aktualisierungKanalVertrauen
        case (1, "standbilder"): self = .standbilder
        case (3, "standbilder") where t[2] == "bild": self = .standbildBild(t[1])
        case (3, "standbilder") where t[2] == "freigeben": self = .standbildFreigeben(t[1])
        case (3, "standbilder") where t[2] == "verwerfen": self = .standbildVerwerfen(t[1])
        case (1, "pairing"): self = .pairing
        case (2, "pairing"): self = .pairingVorgang(t[1])
        case (3, "pairing") where t[2] == "bestaetigen": self = .pairingBestaetigen(t[1])
        case (3, "pairing") where t[2] == "freigeben": self = .pairingFreigeben(t[1])
        case (1, "tokens"): self = .tokens
        case (2, "tokens"): self = .token(t[1])
        case (1, "titel"): self = .titelListe
        case (1, "genres"): self = .genres
        case (1, "export"): self = .export
        case (1, "quellen"): self = .quellen
        case (1, "einstellungen"): self = .einstellungen
        case (2, "quellen"): self = .quelle(t[1])
        case (3, "quellen") where t[2] == "aufraeumen": self = .quelleAufraeumen(t[1])
        case (3, "quellen") where t[2] == "scannen": self = .quelleScannen(t[1])
        case (3, "quellen") where t[2] == "inhalt": self = .quelleInhalt(t[1])
        case (3, "quellen") where t[2] == "befunde": self = .quelleBefunde(t[1])
        case (1, "serien"): self = .serien
        case (3, "serien") where t[2] == "folgen": self = .serienFolgen(t[1])
        case (4, "serien") where t[2] == "bilder": self = .serienBild(t[1], t[3])
        case (2, "titel"): self = .titel(t[1])
        case (3, "titel") where t[2] == "identitaet": self = .identitaet(t[1])
        case (3, "titel") where t[2] == "fassungen": self = .fassungen(t[1])
        case (4, "titel") where t[2] == "bilder": self = .bild(t[1], t[3])
        case (5, "titel") where t[2] == "kandidaten" && t[4] == "bild": self = .kandidatBild(t[1], t[3])
        case (3, "titel") where t[2] == "pruefberichte": self = .pruefberichte(t[1])
        case (2, "dateien"): self = .datei(t[1])
        case (3, "dateien") where t[2] == "stream": self = .stream(t[1])
        case (3, "dateien") where t[2] == "kapitel": self = .kapitel(t[1])
        case (3, "dateien") where t[2] == "versatz": self = .versatz(t[1])
        case (3, "dateien") where t[2] == "titelstrom": self = .titelstrom(t[1])
        case (3, "dateien") where t[2] == "untertitel": self = .untertitel(t[1])
        case (4, "dateien") where t[2] == "untertitel": self = .untertitelSpur(t[1], t[3])
        case (6, "dateien") where t[2] == "untertitel" && t[4] == "bilder": self = .untertitelBild(t[1], t[3], t[5])
        case (4, "dateien") where t[2] == "hls": self = .hls(t[1], t[3])
        case (1, "ereignisse"): self = .ereignisse
        case (1, "auftraege"): self = .auftraege
        case (2, "auftraege") where t[1] == "abholen": self = .abholen
        case (2, "auftraege") where t[1] == "stapel": self = .stapel
        case (2, "auftraege") where t[1] == "einreihen": self = .einreihen
        case (2, "auftraege") where t[1] == "uebersicht": self = .auftraegeUebersicht
        case (2, "auftraege"): self = .auftrag(t[1])
        case (3, "auftraege") where t[2] == "fortschritt": self = .fortschritt(t[1])
        case (3, "auftraege") where t[2] == "ergebnis": self = .ergebnis(t[1])
        case (3, "auftraege") where t[2] == "wiederholen": self = .auftragWiederholen(t[1])
        case (1, "geraete"): self = .geraete
        case (2, "geraete"): self = .geraet(t[1])
        case (3, "geraete") where t[2] == "wiedergabe": self = .geraetWiedergabe(t[1])
        case (3, "geraete") where t[2] == "befehle": self = .geraetBefehle(t[1])
        case (3, "geraete") where t[2] == "zustand": self = .geraetZustand(t[1])
        case (1, "fortschritt"): self = .weiterschauen
        case (2, "fortschritt"): self = .titelFortschritt(t[1])
        case (2, "listen"): self = .liste(t[1])
        case (3, "listen"): self = .listenEintrag(t[1], t[2])
        case (1, "pruefen"): self = .pruefen
        case (2, "pruefen") where t[1] == "gleiche-filme": self = .gleicheFilme
        case (1, "ich"): self = .ich
        case (2, "ich") where t[1] == "erneuern": self = .ichErneuern
        case (1, "profile"): self = .profile
        case (2, "profile"): self = .profil(t[1])
        case (1, "audit"): self = .audit
        case (2, "wiedergabe") where t[1] == "aushandeln": self = .aushandeln
        default: return nil
        }
    }

    /// Ziel aus der URI (`/api/v1/...?...`).
    init?(uri: String) {
        let pfad = uri.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        let roh = pfad.split(separator: "/").map(String.init)
        // Jedes Stueck einzeln dekodiert (RFC 3986 6.2.2.2: `dat%2D25` ist `dat-25`); ein `%2F` darin
        // trennt keine Stuecke
        let teile = roh.map { Self.pfadDekodiert(Substring($0)) }
        guard teile.count >= 2, teile[0] == "api", teile[1] == Produkt.apiVersion else { return nil }
        // `/dateien/{id}/inhalt/{innerer_pfad}`: ein Stueck mit `%2F` oder mehrere Stuecke
        if teile.count >= 5, teile[2] == "dateien", teile[4] == "inhalt" {
            let kopf = "/" + roh[0..<5].joined(separator: "/")
            guard pfad.hasPrefix(kopf), pfad.count == kopf.count || pfad.dropFirst(kopf.count).hasPrefix("/") else { return nil }
            let rest = pfad.dropFirst(kopf.count + 1)
            self = .inhalt(teile[3], Self.pfadDekodiert(rest))
            return
        }
        self.init(Array(teile.dropFirst(2)))
    }

    /// Prozent-Dekodierung eines Pfads (`+` bleibt `+`).
    static func pfadDekodiert(_ s: Substring) -> String {
        Abfrage.dekodiere(Substring(s.split(separator: "+", omittingEmptySubsequences: false).joined(separator: "%2B")))
    }

    /// Pfadvorlage wie in openapi.yaml (Label `route` in `GET /metrics`, begrenzte Zahl von Werten).
    var vorlage: String {
        switch self {
        case .server: "/server"
        case .gesundheit: "/gesundheit"
        case .metrics: "/metrics"
        case .einrichtung: "/einrichtung"
        case .einrichtungLaufwerke: "/einrichtung/laufwerke"
        case .aktualisierung: "/aktualisierung"
        case .aktualisierungPruefen: "/aktualisierung/pruefen"
        case .aktualisierungEinspielen: "/aktualisierung/einspielen"
        case .aktualisierungKanalZertifikat: "/aktualisierung/kanal/zertifikat"
        case .aktualisierungKanalVertrauen: "/aktualisierung/kanal/vertrauen"
        case .pairing: "/pairing"
        case .pairingVorgang: "/pairing/{pairing_id}"
        case .pairingBestaetigen: "/pairing/{pairing_id}/bestaetigen"
        case .pairingFreigeben: "/pairing/{pairing_id}/freigeben"
        case .tokens: "/tokens"
        case .token: "/tokens/{token_id}"
        case .titelListe: "/titel"
        case .genres: "/genres"
        case .serien: "/serien"
        case .serienFolgen: "/serien/{serie_id}/folgen"
        case .serienBild: "/serien/{serie_id}/bilder/{bild_art}"
        case .titel: "/titel/{titel_id}"
        case .identitaet: "/titel/{titel_id}/identitaet"
        case .fassungen: "/titel/{titel_id}/fassungen"
        case .bild: "/titel/{titel_id}/bilder/{bild_art}"
        case .kandidatBild: "/titel/{titel_id}/kandidaten/{kandidat}/bild"
        case .pruefberichte: "/titel/{titel_id}/pruefberichte"
        case .datei: "/dateien/{datei_id}"
        case .stream: "/dateien/{datei_id}/stream"
        case .inhalt: "/dateien/{datei_id}/inhalt/{innerer_pfad}"
        case .titelstrom: "/dateien/{datei_id}/titelstrom"
        case .kapitel: "/dateien/{datei_id}/kapitel"
        case .versatz: "/dateien/{datei_id}/versatz"
        case .untertitel: "/dateien/{datei_id}/untertitel"
        case .untertitelSpur: "/dateien/{datei_id}/untertitel/{spur}"
        case .untertitelBild: "/dateien/{datei_id}/untertitel/{spur}/bilder/{nummer}"
        case .hls: "/dateien/{datei_id}/hls/{hls_pfad}"
        case .ereignisse: "/ereignisse"
        case .auftraege: "/auftraege"
        case .auftrag: "/auftraege/{auftrag_id}"
        case .abholen: "/auftraege/abholen"
        case .stapel: "/auftraege/stapel"
        case .auftragWiederholen: "/auftraege/{auftrag_id}/wiederholen"
        case .einreihen: "/auftraege/einreihen"
        case .fortschritt: "/auftraege/{auftrag_id}/fortschritt"
        case .ergebnis: "/auftraege/{auftrag_id}/ergebnis"
        case .geraete: "/geraete"
        case .geraet: "/geraete/{geraet_id}"
        case .geraetWiedergabe: "/geraete/{geraet_id}/wiedergabe"
        case .geraetBefehle: "/geraete/{geraet_id}/befehle"
        case .geraetZustand: "/geraete/{geraet_id}/zustand"
        case .weiterschauen: "/fortschritt"
        case .titelFortschritt: "/fortschritt/{titel_id}"
        case .liste: "/listen/{liste}"
        case .listenEintrag: "/listen/{liste}/{titel_id}"
        case .pruefen: "/pruefen"
        case .gleicheFilme: "/pruefen/gleiche-filme"
        case .ich: "/ich"
        case .ichErneuern: "/ich/erneuern"
        case .profile: "/profile"
        case .profil: "/profile/{profil_id}"
        case .audit: "/audit"
        case .aushandeln: "/wiedergabe/aushandeln"
        case .export: "/export"
        case .quellen: "/quellen"
        case .quelle: "/quellen/{quelle_id}"
        case .quelleAufraeumen: "/quellen/{quelle_id}/aufraeumen"
        case .quelleScannen: "/quellen/{quelle_id}/scannen"
        case .quelleInhalt: "/quellen/{quelle_id}/inhalt"
        case .quelleBefunde: "/quellen/{quelle_id}/befunde"
        case .standbilder: "/standbilder"
        case .standbildBild: "/standbilder/{titel_id}/bild"
        case .standbildFreigeben: "/standbilder/{titel_id}/freigeben"
        case .standbildVerwerfen: "/standbilder/{titel_id}/verwerfen"
        case .einstellungen: "/einstellungen"
        case .auftraegeUebersicht: "/auftraege/uebersicht"
        }
    }

    /// Datei eines Medienpfads (`/dateien/{id}/stream`), fuer `?zugang=`.
    var medienDatei: Int64? {
        switch self {
        case let .stream(id), let .hls(id, _), let .inhalt(id, _), let .titelstrom(id), let .untertitel(id), let .kapitel(id), let .untertitelSpur(id, _),
             let .untertitelBild(id, _, _):
            Zugang.nummer(id, praefix: "dat-")
        default: nil
        }
    }

    /// Bezug fuer die Altersfreigabe des Profils (Titel oder Datei), sonst nil.
    var freigabeBezug: FreigabeBezug? {
        switch self {
        case let .fassungen(id), let .bild(id, _), let .kandidatBild(id, _): Zugang.nummer(id, praefix: "tit-").map(FreigabeBezug.titel)
        case let .datei(id): Zugang.nummer(id, praefix: "dat-").map(FreigabeBezug.datei)
        case let .serienBild(id, _), let .serienFolgen(id): .serie(id)
        default: medienDatei.map(FreigabeBezug.datei)
        }
    }

    /// Zaehlt nicht zur Anfragegrenze: Medien (ein Player holt viele Bereiche und HLS-Segmente),
    /// Bilder (zwischengespeichert, ein Raster laedt viele auf einmal), der Ereignisstrom und die
    /// Wege des Umwandlers (Long Polling, Fortschritt, Hochladen).
    var ohneAnfragegrenze: Bool {
        switch self {
        case .ereignisse, .abholen, .fortschritt, .ergebnis, .bild, .kandidatBild, .serienBild, .standbildBild: true
        default: medienDatei != nil
        }
    }

    var methoden: [HTTPMethod] {
        switch self {
        case .server, .pairingVorgang, .titelListe, .genres, .serien, .serienFolgen, .serienBild, .titel, .fassungen, .bild, .kandidatBild, .datei, .stream, .hls, .geraete: [.GET, .HEAD]
        case .inhalt, .titelstrom, .kapitel, .untertitel, .untertitelSpur, .untertitelBild: [.GET, .HEAD]
        case .pairingBestaetigen, .pairingFreigeben, .abholen, .stapel, .einreihen, .quelleAufraeumen, .quelleScannen, .auftragWiederholen, .geraetWiedergabe, .geraetBefehle, .aushandeln, .gleicheFilme, .ichErneuern, .einrichtung, .aktualisierungPruefen, .aktualisierungEinspielen: [.POST]
        case .pairing, .quellen: [.GET, .HEAD, .POST]
        case .quelle: [.GET, .HEAD, .DELETE]
        case .geraet: [.GET, .HEAD, .PATCH, .DELETE]
        case .geraetZustand: [.PUT]
        case .aktualisierungKanalZertifikat: [.GET, .HEAD]
        case .aktualisierungKanalVertrauen: [.PUT, .DELETE]
        case .weiterschauen, .pruefen, .export, .audit, .quelleInhalt, .quelleBefunde, .auftraegeUebersicht, .gesundheit, .metrics, .einrichtungLaufwerke, .aktualisierung: [.GET, .HEAD]
        case .standbilder, .standbildBild: [.GET, .HEAD]
        case .standbildFreigeben, .standbildVerwerfen: [.POST]
        case .einstellungen: [.GET, .HEAD, .PATCH]
        case .ich: [.GET, .HEAD, .PATCH]
        case .profile: [.GET, .HEAD, .POST]
        case .profil: [.GET, .HEAD, .PATCH, .DELETE]
        case .titelFortschritt, .listenEintrag: [.GET, .HEAD, .PUT, .DELETE]
        case .liste: [.GET, .HEAD]
        case .versatz: [.GET, .HEAD, .PUT]
        case .tokens, .auftraege: [.GET, .HEAD, .POST]
        case .token: [.DELETE]
        case .identitaet, .pruefberichte: [.GET, .HEAD, .PUT]
        case .ereignisse: [.GET]
        case .auftrag: [.GET, .HEAD, .DELETE]
        case .fortschritt, .ergebnis: [.PUT]
        }
    }

    enum Anmeldung: Equatable {
        /// Ohne Token (Selbstauskunft, Kopplung).
        case keine
        /// Gueltiges Token, Recht prueft der Endpunkt selbst.
        case token
        case recht(Recht)
    }

    func anmeldung(_ m: HTTPMethod) -> Anmeldung {
        switch self {
        case .server, .gesundheit, .pairingVorgang, .pairingBestaetigen, .einrichtung: .keine
        case .pairing: m == .POST ? .keine : .recht(.verwalten)
        case .pairingFreigeben: .recht(.verwalten)
        case .einrichtungLaufwerke, .aktualisierung, .aktualisierungPruefen, .aktualisierungEinspielen, .aktualisierungKanalZertifikat,
             .aktualisierungKanalVertrauen: .recht(.verwalten)
        case .metrics: .recht(.messen)
        case .tokens, .export, .audit, .einstellungen, .quelleInhalt, .quelleBefunde: .recht(.verwalten)
        case .standbilder, .standbildBild, .standbildFreigeben, .standbildVerwerfen: .recht(.verwalten)
        case .auftraegeUebersicht: .recht(.lesen)
        case .token: .token
        case .titelListe, .genres, .serien, .serienFolgen, .serienBild, .titel, .fassungen, .bild, .kandidatBild, .datei, .ereignisse: .recht(.lesen)
        case .identitaet, .pruefberichte: m == .PUT ? .recht(.pflegen) : .recht(.lesen)
        case .stream, .hls, .aushandeln, .inhalt, .titelstrom, .kapitel, .untertitel, .untertitelSpur, .untertitelBild: .recht(.abspielen)
        case .auftraege, .auftrag: m == .GET || m == .HEAD ? .recht(.lesen) : .recht(.pflegen)
        case .stapel, .einreihen, .quelleAufraeumen, .quelleScannen, .auftragWiederholen: .recht(.pflegen)
        case .abholen, .fortschritt, .ergebnis: .recht(.umwandeln)
        // PATCH und DELETE: eigenes Geraet oder `verwalten`, prueft der Endpunkt
        case .geraete, .geraet: .recht(.lesen)
        case .geraetWiedergabe, .geraetBefehle: .recht(.steuern)
        // nur das Geraet selbst, prueft der Endpunkt
        case .geraetZustand, .ichErneuern: .token
        case .ich: m == .PATCH ? .recht(.steuern) : .token
        case .profile, .profil: m == .GET || m == .HEAD ? .recht(.lesen) : .recht(.pflegen)
        case .weiterschauen, .pruefen: .recht(.lesen)
        case .quellen, .quelle: m == .GET || m == .HEAD ? .recht(.lesen) : .recht(.verwalten)
        case .gleicheFilme: .recht(.pflegen)
        case .titelFortschritt, .versatz, .listenEintrag: m == .GET || m == .HEAD ? .recht(.lesen) : .recht(.abspielen)
        case .liste: .recht(.lesen)
        }
    }
}

/// Werte aus dem Query-Teil der URI, Prozent-dekodiert, `+` als Leerzeichen.
struct Abfrage {
    var werte: [(String, String)] = []

    init(_ uri: String) {
        guard let q = uri.firstIndex(of: "?") else { return }
        for teil in uri[uri.index(after: q)...].split(separator: "&") where !teil.isEmpty {
            let kv = teil.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            werte.append((Self.dekodiere(kv[0]), kv.count > 1 ? Self.dekodiere(kv[1]) : ""))
        }
    }

    func erster(_ k: String) -> String? { werte.first { $0.0 == k }?.1 }
    /// Mehrfach (`status=a&status=b`) und kommagetrennt (`typen=a,b`).
    func alle(_ k: String) -> [String] {
        werte.filter { $0.0 == k }.flatMap { $0.1.split(separator: ",").map(String.init) }.filter { !$0.isEmpty }
    }

    static func dekodiere(_ s: Substring) -> String {
        var b: [UInt8] = []
        var i = s.utf8.startIndex
        let u = s.utf8
        while i < u.endIndex {
            let c = u[i]
            if c == UInt8(ascii: "+") { b.append(0x20) } else if c == UInt8(ascii: "%"), let j = u.index(i, offsetBy: 2, limitedBy: u.endIndex),
                      j < u.endIndex, let h = UInt8(String(decoding: u[u.index(after: i)...j], as: UTF8.self), radix: 16) {
                b.append(h); i = j
            } else { b.append(c) }
            i = u.index(after: i)
        }
        return String(decoding: b, as: UTF8.self)
    }
}

/// Router und Antworten fuer eine HTTP/1.1-Verbindung. Mit Pipelining-Unterstuetzung von NIO:
/// die naechste Anfrage kommt erst, wenn die Antwort auf die vorige mit `.end` abgeschlossen ist.
final class AnfrageHandler: ChannelInboundHandler, RemovableChannelHandler {
    typealias InboundIn = HTTPServerRequestPart
    typealias OutboundOut = HTTPServerResponsePart

    /// Groesster angenommener Anfragekoerper (JSON der Kopplung und Token-Anlage).
    static let hoechstensKoerper = 64 * 1024
    /// Fuer ein Vorschaubild (`PUT /auftraege/{id}/ergebnis` mit `image/jpeg`).
    static let hoechstensBild = 2 << 20

    let dienste: Dienste
    private var kopf: HTTPRequestHead?
    private var koerper: ByteBuffer?
    private var zuGross = false
    private var grenze = AnfrageHandler.hoechstensKoerper
    var auslieferung: (any Lieferung)?
    /// Laufendes Hochladen eines Ergebnisses (PUT /auftraege/{id}/ergebnis).
    var hochladen: Hochladen?
    /// Offener Ereignisstrom dieser Verbindung.
    var abo: UInt64?
    var herzschlag: RepeatedTask?

    /// Gewicht der laufenden Anfrage fuer die Anfragegrenze; nil = zaehlt nicht (Medien, Ereignisse).
    private var gewicht: Double?
    /// Pfadvorlage der laufenden Anfrage fuer `GET /metrics` (`Ziel.vorlage`, sonst mcp, web, unbekannt).
    var route = "unbekannt"

    init(dienste: Dienste) { self.dienste = dienste }

    static func verbindungsSchluessel(_ h: AnfrageHandler) -> String { "verbindung:\(UInt(bitPattern: ObjectIdentifier(h).hashValue))" }

    /// Anfragegrenze (Anfragegrenze.swift): bei Ueberschreitung `429` mit `Retry-After`, Log und Audit
    /// einmal je Ueberschreitung. true = abgewiesen, die Antwort ist geschrieben.
    func begrenzt(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ schluessel: String, gewicht: Double,
                  token: Zugang.Token? = nil) -> Bool {
        guard let grenze = dienste.anfragegrenze,
              case let .abgewiesen(warten, melden, zuvor) = grenze.pruefen(schluessel, gewicht: gewicht) else { return false }
        dienste.messwerte.abgewiesen()
        if melden {
            let wer = token.map { "\($0.id) (\($0.name))" } ?? "Verbindung von \(Self.quelle(context))"
            let pfad = k.uri.split(separator: "?", maxSplits: 1).first.map(String.init) ?? k.uri
            dienste.logger.warning("Anfragegrenze: \(wer) ueber \(Int(grenze.jeSekunde)) je Sekunde (\(k.method.rawValue) \(pfad))\(zuvor > 0 ? ", zuvor \(zuvor) abgewiesen" : "")")
            dienste.audit.schreiben("anfragegrenze", von: token.map { "token:" + $0.id } ?? "adresse:" + Self.quelle(context),
                                    "\(k.method.rawValue) \(pfad): ueber \(Int(grenze.jeSekunde)) Anfragen je Sekunde\(zuvor > 0 ? ", zuvor \(zuvor) abgewiesen" : "")")
        }
        var h = HTTPHeaders()
        h.add(name: "retry-after", value: String(warten))
        fehler(context, k, .tooManyRequests, "zu_viele_anfragen",
               Meldung("anfragegrenze", ["je_sekunde": .ganz(Int(grenze.jeSekunde)), "sekunden": .ganz(warten)]), kopf: h)
        return true
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        // Auf einem Ereignisstrom zaehlt nur noch, ob der Client die Verbindung schliesst.
        guard abo == nil else { return }
        switch unwrapInboundIn(data) {
        case let .head(h):
            kopf = h; koerper = nil; zuGross = false; grenze = Self.hoechstensKoerper
            // Ergebnis als Strom, ausser als JSON-Verweis auf eine Datei, die der Umwandler selbst in die Quelle
            // geschrieben hat, oder als Vorschaubild (JPEG, im Speicher bis 2 MiB)
            if h.method == .PUT, case let .ergebnis(id)? = Ziel(uri: h.uri) {
                if Self.istJPEG(h.headers) { grenze = Self.hoechstensBild }
                else if Self.istWebVTT(h.headers) { grenze = Katalog.erkanntHoechstens }
                else if !Self.istJSON(h.headers) { beginneHochladen(context, h, id) }
            }
        case var .body(b):
            if let hl = hochladen { return hl.daten(b) }
            guard !zuGross else { return }
            if (koerper?.readableBytes ?? 0) + b.readableBytes > grenze {
                zuGross = true; koerper = nil
            } else if koerper == nil {
                koerper = b
            } else {
                koerper!.writeBuffer(&b)
            }
        case .end:
            if let hl = hochladen { kopf = nil; return hl.ende() }
            guard let k = kopf else { return }
            let inhalt = koerper
            kopf = nil; koerper = nil
            if zuGross {
                return fehler(context, k, .payloadTooLarge, "ungueltige_anfrage", Meldung("anfrage_zu_gross", ["bytes": .ganz(grenze)]))
            }
            bearbeite(context, k, inhalt.map { Array($0.readableBytesView) } ?? [])
        }
    }

    func channelWritabilityChanged(context: ChannelHandlerContext) {
        auslieferung?.weiter()
        context.fireChannelWritabilityChanged()
    }

    func channelInactive(context: ChannelHandlerContext) {
        dienste.anfragegrenze?.vergessen(Self.verbindungsSchluessel(self))
        auslieferung?.abbrechen()
        auslieferung = nil
        hochladen?.abbrechen()
        hochladen = nil
        if let abo, let g = dienste.ereignisse.abbestellen(abo) { geraetVerbindung(g, verbunden: false) }
        abo = nil
        herzschlag?.cancel()
        herzschlag = nil
        context.fireChannelInactive()
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        dienste.logger.debug("Verbindung: \(error)")
        context.close(promise: nil)
    }

    // MARK: Router

    private func bearbeite(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ inhalt: [UInt8]) {
        gewicht = nil
        route = "unbekannt"
        if k.method == .OPTIONS { route = "vorab"; return vorabanfrage(context, k) }
        if MCPAnbindung.istPfad(k.uri) {
            route = MCPAnbindung.pfad
            if begrenzt(context, k, Self.verbindungsSchluessel(self), gewicht: 1) { return }
            return mcp(context, k, inhalt)
        }
        if let rest = Web.rest(k.uri) { route = "/web"; return web(context, k, rest) }
        guard let ziel = Ziel(uri: k.uri) else {
            let pfad = k.uri.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
            return fehler(context, k, .notFound, "nicht_gefunden", Meldung("pfad_unbekannt", ["pfad": .text(pfad)]))
        }
        route = ziel.vorlage
        guard ziel.methoden.contains(k.method) else {
            var h = HTTPHeaders()
            h.add(name: "allow", value: ziel.methoden.map(\.rawValue).joined(separator: ", "))
            return fehler(context, k, .methodNotAllowed, "methode_nicht_erlaubt",
                          Meldung("methode_nicht_erlaubt", ["methode": .text(k.method.rawValue)]), kopf: h)
        }
        if ziel.ohneAnfragegrenze {
            if let datei = ziel.medienDatei {
                dienste.last.medien(wer: "\(k.method.rawValue) \(ziel.vorlage) dat-\(datei) von \(context.remoteAddress?.ipAddress ?? "unbekannt")")
            }
        } else {
            gewicht = Anfragegrenze.gewicht(limit: Abfrage(k.uri).erster("limit").flatMap { Int($0) })
            if begrenzt(context, k, Self.verbindungsSchluessel(self), gewicht: gewicht!) { return }
        }
        if ziel.anmeldung(k.method) == .keine { return fuehreAus(context, k, ziel, inhalt, token: nil) }

        guard let geheimnis = Self.bearer(k.headers) else {
            if let z = Abfrage(k.uri).erster("zugang"), let datei = ziel.medienDatei {
                return medienAnmelden(context, k, ziel, z, datei: datei) { token in
                    self.freigegeben(context, k, .datei(datei), token) { self.fuehreAus(context, k, ziel, inhalt, token: token) }
                }
            }
            return nichtAngemeldet(context, k, Meldung("token_fehlt"))
        }
        if geheimnis.hasPrefix(Ortsschluessel.praefix) { return ortAnmelden(context, k, ziel, geheimnis, inhalt) }
        anmelden(context, k, ziel, geheimnis) { token in
            guard let bezug = ziel.freigabeBezug else { return self.fuehreAus(context, k, ziel, inhalt, token: token) }
            self.freigegeben(context, k, bezug, token) { self.fuehreAus(context, k, ziel, inhalt, token: token) }
        }
    }

    /// Sieht das aktive Profil des Tokens den Titel oder die Datei nicht (Altersfreigabe): `403 altersfreigabe`.
    /// Unbekannte IDs laufen weiter (der Handler antwortet 404).
    func freigegeben(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ bezug: FreigabeBezug, _ t: Zugang.Token, _ weiter: @escaping () -> Void) {
        let katalog = dienste.katalog, d = dienste
        imPool(context, k, { () throws -> ProfilZeile? in
            let p = try Self.profil(t, d)
            guard !p.siehtAlles else { return nil }
            switch bezug {
            case let .titel(n): return try katalog.sieht(p, titel: n) ? nil : p
            case let .datei(n): return try katalog.sieht(p, fassung: n) ? nil : p
            case let .serie(id): return try katalog.sieht(p, serie: id) ? nil : p
            }
        }) { gesperrt in
            guard let p = gesperrt else { return weiter() }
            self.fehler(context, k, .forbidden, "altersfreigabe", Meldung("altersfreigabe", ["profil": .text(p.name)]))
        }
    }

    /// Token pruefen (im Pool), Recht fuer Ziel und Methode; bei Fehler ist die Antwort geschrieben.
    func anmelden(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ ziel: Ziel, _ geheimnis: String,
                  _ weiter: @escaping (Zugang.Token) -> Void) {
        let zugang = dienste.zugang
        imPool(context, k, { try zugang.pruefen(geheimnis, jetzt: Posix.jetzt) }) { token in
            guard let token else { return self.nichtAngemeldet(context, k, Meldung("token_ungueltig")) }
            if case let .recht(r) = ziel.anmeldung(k.method), !token.darf(r) {
                return self.fehler(context, k, .forbidden, "recht_fehlt", Meldung("recht_noetig", ["recht": .text(r.rawValue)]))
            }
            if let g = self.gewicht, self.begrenzt(context, k, token.id, gewicht: g, token: token) { return }
            weiter(token)
        }
    }

    /// Schluessel der Kommandozeile am Server (Ortsschluessel.swift): nur vom selben Rechner, ohne Proxy davor, nur fuer
    /// die erlaubten Endpunkte. Alles andere wie ein ungueltiges Token.
    private func ortAnmelden(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ ziel: Ziel, _ geheimnis: String, _ inhalt: [UInt8]) {
        guard let s = dienste.ortsschluessel, Kopplungen.gleich(s, geheimnis),
              Ortsschluessel.vomSelbenRechner(gegenstelle: context.remoteAddress?.ipAddress, eigene: context.localAddress?.ipAddress),
              !k.headers.contains(name: "forwarded"), !k.headers.contains(name: "x-forwarded-for"),
              Ortsschluessel.erlaubt(ziel, k.method.rawValue) else {
            return nichtAngemeldet(context, k, Meldung("token_ungueltig"))
        }
        fuehreAus(context, k, ziel, inhalt, token: Ortsschluessel.token)
    }

    /// Anmeldung ueber `?zugang=` (nur Medienpfade einer Datei): gilt der Zugang fuer diese Datei,
    /// laeuft die Anfrage mit dem ausstellenden Token, solange es gilt und `abspielen` hat.
    func medienAnmelden(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ ziel: Ziel, _ z: String, datei: Int64,
                        _ weiter: @escaping (Zugang.Token) -> Void) {
        let zugang = dienste.zugang
        guard let nummer = zugang.medien.pruefen(z, datei: datei, jetzt: Posix.jetzt) else {
            return nichtAngemeldet(context, k, Meldung("zugang_ungueltig"))
        }
        imPool(context, k, { try zugang.token(nummer: nummer) }) { token in
            guard let token, token.gueltigBis.map({ $0 > Posix.jetzt }) ?? true, token.darf(.abspielen) else {
                return self.nichtAngemeldet(context, k, Meldung("zugang_widerrufen"))
            }
            weiter(token)
        }
    }

    private func fuehreAus(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ ziel: Ziel, _ inhalt: [UInt8], token: Zugang.Token?) {
        switch (ziel, k.method) {
        case (.server, _): server(context, k)
        case (.gesundheit, _): gesundheit(context, k)
        case (.metrics, _): metriken(context, k)
        case (.pairing, .POST): pairingAnfragen(context, k, inhalt)
        case (.pairing, _): pairingWartend(context, k)
        case (.einrichtung, _): einrichten(context, k, inhalt)
        case (.einrichtungLaufwerke, _): laufwerkeVorschlagen(context, k)
        case (.aktualisierung, _): aktualisierungLesen(context, k)
        case (.aktualisierungPruefen, _): aktualisierungPruefen(context, k)
        case (.aktualisierungEinspielen, _): aktualisierungEinspielen(context, k, inhalt, token!)
        case (.aktualisierungKanalZertifikat, _): aktualisierungKanalZertifikat(context, k)
        case (.aktualisierungKanalVertrauen, .PUT): aktualisierungKanalVertrauenSetzen(context, k, inhalt, token!)
        case (.aktualisierungKanalVertrauen, _): aktualisierungKanalVertrauenEntfernen(context, k, token!)
        case let (.pairingVorgang(id), _): pairingStatus(context, k, id)
        case let (.pairingBestaetigen(id), _): pairingBestaetigen(context, k, id, inhalt)
        case let (.pairingFreigeben(id), _): pairingFreigeben(context, k, id, token!)
        case (.tokens, .POST): tokenAnlegen(context, k, inhalt, token!)
        case (.tokens, _): tokensAuflisten(context, k)
        case let (.token(id), _): tokenWiderrufen(context, k, id, token!)
        case (.titelListe, _): titelListe(context, k, token!)
        case (.genres, _): genreListe(context, k)
        case (.quellen, .POST): quelleAnlegen(context, k, inhalt, token!)
        case (.quellen, _): quellenListe(context, k, token!, nur: nil)
        case let (.quelle(id), .DELETE): quelleEntfernen(context, k, id, token!)
        case let (.quelle(id), _): quellenListe(context, k, token!, nur: id)
        case let (.quelleAufraeumen(id), _): quelleAufraeumen(context, k, id, token!)
        case let (.quelleScannen(id), _): quelleScannen(context, k, id, inhalt, token!)
        case let (.quelleInhalt(id), _): quelleInhalt(context, k, id)
        case let (.quelleBefunde(id), _): quelleBefunde(context, k, id)
        case (.standbilder, _): standbilderListe(context, k)
        case let (.standbildBild(id), _): standbildBild(context, k, id)
        case let (.standbildFreigeben(id), _): standbildFreigeben(context, k, id, token!)
        case let (.standbildVerwerfen(id), _): standbildVerwerfen(context, k, id, token!)
        case (.serien, _): serienListe(context, k, token!)
        case let (.serienFolgen(id), _): serienFolgen(context, k, id, token!)
        case let (.titel(id), _): titelLesen(context, k, id, token)
        case let (.identitaet(id), .PUT): identitaetSetzen(context, k, id, inhalt, token!)
        case let (.identitaet(id), _): identitaetLesen(context, k, id)
        case let (.fassungen(id), _): fassungenLesen(context, k, id)
        case let (.datei(id), _): dateiLesen(context, k, id)
        case let (.stream(id), _):
            guard let n = Zugang.nummer(id, praefix: "dat-") else {
                return fehler(context, k, .notFound, "nicht_gefunden", Meldung("datei_unbekannt", ["datei_id": .text(id)]))
            }
            stream(context, k, id: n)
        case let (.hls(id, name), _): hls(context, k, id, name, token: token)
        case let (.inhalt(id, innerer), _):
            guard let n = Zugang.nummer(id, praefix: "dat-") else {
                return fehler(context, k, .notFound, "nicht_gefunden", Meldung("datei_unbekannt", ["datei_id": .text(id)]))
            }
            abbildInhalt(context, k, id: n, innerer: innerer)
        case let (.titelstrom(id), _):
            guard let n = Zugang.nummer(id, praefix: "dat-") else {
                return fehler(context, k, .notFound, "nicht_gefunden", Meldung("datei_unbekannt", ["datei_id": .text(id)]))
            }
            titelstrom(context, k, id: n)
        case let (.kapitel(id), _): kapitel(context, k, id)
        case let (.untertitel(id), _): untertitel(context, k, id)
        case let (.untertitelSpur(id, spur), _): untertitelLesen(context, k, id, spur)
        case let (.untertitelBild(id, spur, nummer), _): untertitelLesen(context, k, id, spur, bild: nummer)
        case (.ereignisse, _): ereignisse(context, k, token!)
        case (.auftraege, .POST): auftragAnlegen(context, k, inhalt)
        case (.auftraege, _): auftraegeAuflisten(context, k)
        case let (.auftrag(id), .DELETE): auftragAbbrechen(context, k, id)
        case let (.auftrag(id), _): auftragLesen(context, k, id)
        case (.abholen, _): auftragAbholen(context, k, inhalt, token!)
        case (.stapel, _): auftragsStapel(context, k, inhalt)
        case let (.auftragWiederholen(id), _): auftragWiederholen(context, k, id, token!)
        case (.einreihen, _): einreihen(context, k, inhalt)
        case let (.fortschritt(id), _): auftragMelden(context, k, id, inhalt, token!)
        case let (.ergebnis(id), .PUT) where Self.istJPEG(k.headers): vorschaubildAnnehmen(context, k, id, inhalt, token!)
        case let (.ergebnis(id), .PUT) where Self.istWebVTT(k.headers): untertitelAnnehmen(context, k, id, inhalt, token!)
        case let (.ergebnis(id), .PUT): ergebnisVerweis(context, k, id, inhalt, token!)
        case (.geraete, _): geraeteAuflisten(context, k)
        case let (.geraet(id), .PATCH): geraetAendern(context, k, id, inhalt, token!)
        case let (.geraet(id), .DELETE): geraetEntkoppeln(context, k, id, token!)
        case let (.geraet(id), _): geraetLesen(context, k, id)
        case let (.geraetWiedergabe(id), _): wiedergabeStarten(context, k, id, inhalt)
        case let (.geraetBefehle(id), _): befehlSenden(context, k, id, inhalt)
        case let (.geraetZustand(id), _): zustandMelden(context, k, id, inhalt, token!)
        case (.weiterschauen, _): fortschrittListe(context, k, token!)
        case let (.titelFortschritt(id), .PUT): fortschrittSetzen(context, k, id, inhalt, token!)
        case let (.titelFortschritt(id), .DELETE): fortschrittLoeschen(context, k, id, token!)
        case let (.titelFortschritt(id), _): fortschrittLesen(context, k, id, token!)
        case let (.liste(name), _): listeLesen(context, k, name, token!)
        case let (.listenEintrag(name, id), .PUT): listeAufnehmen(context, k, name, id, token!)
        case let (.listenEintrag(name, id), .DELETE): listeEntfernen(context, k, name, id, token!)
        case let (.listenEintrag(name, id), _): listenEintragLesen(context, k, name, id, token!)
        case let (.versatz(id), .PUT): versatzSetzen(context, k, id, inhalt, token!)
        case let (.versatz(id), _): versatzLesen(context, k, id, token!)
        case (.pruefen, _): pruefliste(context, k, token!)
        case (.gleicheFilme, _): gleicheFilmeEntscheiden(context, k, inhalt, token!)
        case (.export, _): exportLiefern(context, k, token!)
        case (.einstellungen, .PATCH): einstellungenAendern(context, k, inhalt, token!)
        case (.einstellungen, _): einstellungenLesen(context, k)
        case (.auftraegeUebersicht, _): auftragsuebersicht(context, k)
        case (.ichErneuern, _): tokenErneuern(context, k, token!)
        case (.audit, _): auditLesen(context, k)
        case (.ich, .PATCH): ichAendern(context, k, inhalt, token!)
        case (.ich, _): ichLesen(context, k, token!)
        case (.profile, .POST): profilAnlegen(context, k, inhalt, token!)
        case (.profile, _): profileAuflisten(context, k)
        case let (.profil(id), .PATCH): profilAendern(context, k, id, inhalt, token!)
        case let (.profil(id), .DELETE): profilLoeschen(context, k, id, token!)
        case let (.profil(id), _): profilLesen(context, k, id)
        case let (.bild(id, art), _): bild(context, k, id, art)
        case let (.kandidatBild(id, kandidat), _): kandidatBild(context, k, id, kandidat)
        case let (.serienBild(id, art), _): serienBild(context, k, id, art)
        case let (.pruefberichte(id), .PUT): pruefberichtMelden(context, k, id, inhalt)
        case let (.pruefberichte(id), _): pruefberichteLesen(context, k, id)
        case (.aushandeln, _): aushandeln(context, k, inhalt, token!)
        case (.ergebnis, _):
            // Der Strom wird in channelRead behandelt; hier nur, wenn der Kopf nicht als PUT erkannt wurde.
            fehler(context, k, .methodNotAllowed, "methode_nicht_erlaubt", Meldung("nur_methode", ["methode": .text("PUT")]))
        }
    }

    /// `Authorization: Bearer <token>` (Schema ohne Ruecksicht auf Gross- und Kleinschreibung).
    static func istJSON(_ h: HTTPHeaders) -> Bool {
        h.first(name: "content-type")?.lowercased().hasPrefix("application/json") == true
    }

    /// Ergebnis von `untertitel_erkennen` (Server-Sitzung 46).
    static func istWebVTT(_ h: HTTPHeaders) -> Bool {
        h.first(name: "content-type")?.lowercased().hasPrefix("text/vtt") == true
    }

    static func istJPEG(_ h: HTTPHeaders) -> Bool {
        h.first(name: "content-type")?.lowercased().hasPrefix("image/jpeg") == true
    }

    static func bearer(_ h: HTTPHeaders) -> String? {
        guard let wert = h.first(name: "authorization") else { return nil }
        let t = wert.ohneRand(" \t")
        guard t.count > 7, t.prefix(7).lowercased() == "bearer " else { return nil }
        let g = t.dropFirst(7).ohneRand(" \t")
        return g.isEmpty ? nil : g
    }

    /// Arbeit im Thread-Pool (SQLite, Dateisystem), Ergebnis zurueck auf dem Event-Loop.
    func imPool<T: Sendable>(_ context: ChannelHandlerContext, _ k: HTTPRequestHead,
                                     _ arbeit: @escaping @Sendable () throws -> T, _ weiter: @escaping (T) -> Void) {
        dienste.pool.runIfActive(eventLoop: context.eventLoop, arbeit).assumeIsolated().whenComplete { ergebnis in
            switch ergebnis {
            case let .success(wert): weiter(wert)
            case let .failure(f):
                self.dienste.logger.error("\(k.method.rawValue) \(k.uri): \(f)")
                self.fehler(context, k, .internalServerError, "intern", Meldung("intern"))
            }
        }
    }

    /// Wie `imPool`, misst die Dauer fuer `last.katalog_ms` (Listen des Katalogs).
    func katalogImPool<T: Sendable>(_ context: ChannelHandlerContext, _ k: HTTPRequestHead,
                                    _ arbeit: @escaping @Sendable () throws -> T, _ weiter: @escaping (T) -> Void) {
        let last = dienste.last
        imPool(context, k, { () throws -> T in
            let start = Anfragegrenze.uhr()
            defer { last.katalogAbfrage(sekunden: Anfragegrenze.uhr() - start) }
            return try arbeit()
        }, weiter)
    }

    // MARK: Selbstauskunft

    private func server(_ context: ChannelHandlerContext, _ k: HTTPRequestHead) {
        let a = ServerAuskunft(name: dienste.name, serverId: dienste.zugang.serverId,
                               software: Programm(name: "\(Produkt.kennung)-server", version: Produkt.version),
                               fingerabdruck: dienste.fingerabdruck, erweiterungen: [.hlsRemux, .abbildInhalt, .untertitelBilder] + Erweiterung.seit020,
                               mcpPfad: dienste.mcp == nil ? nil : MCPAnbindung.pfad, pairingOffen: dienste.pairingOffen,
                               last: lastAuskunft(), einrichtung: einrichtungsstand(),
                               aktualisierungVerfuegbar: dienste.aktualisierer?.verfuegbar,
                               sicherungGeprueft: dienste.einstellungen?.sicherungGeprueft.withLockedValue { $0 })
        json(context, k, .ok, JSON.kodieren(mitSchluessel(a)))
    }

    /// `GET /gesundheit`: ohne Token, ohne Katalogzugriff.
    private func gesundheit(_ context: ChannelHandlerContext, _ k: HTTPRequestHead) {
        let m = dienste.messwerte
        let laufzeit = m.laufzeit()
        var gruende = dienste.platzwache?.gruende ?? []
        if dienste.absturzVorher, laufzeit < 3600 { gruende.append(.neustartNachAbsturz) }
        if dienste.katalog.umwandlermeldungen.ohneWerkzeug(jetzt: Posix.jetzt) { gruende.append(.umwandlerOhneWerkzeug) }
        let geprueft = dienste.einstellungen?.sicherungGeprueft.withLockedValue { $0 }
        if let geprueft, geprueft.ergebnis != SicherungGeprueft.ok { gruende.append(.sicherungNichtWiederherstellbar) }
        json(context, k, .ok, JSON.kodieren(Gesundheit(status: gruende.isEmpty ? "ok" : "eingeschraenkt", version: Produkt.version,
                                                       laufzeitSekunden: laufzeit, katalogBereit: m.katalogBereit,
                                                       einrichtung: einrichtungsstand(), gruende: gruende.isEmpty ? nil : gruende,
                                                       aktualisierungVerfuegbar: dienste.aktualisierer?.verfuegbar, sicherungGeprueft: geprueft)))
    }

    /// `GET /metrics`: Prometheus-Textformat; Katalogzahlen im Pool.
    private func metriken(_ context: ChannelHandlerContext, _ k: HTTPRequestHead) {
        let katalog = dienste.katalog, m = dienste.messwerte, l = dienste.last.auskunft()
        let d = dienste, strom = d.untertitel.strom, el = context.eventLoop
        let p = el.makePromise(of: Messwerte.Abruf.self)
        p.completeWithTask {
            let (kennzahlen, ablage) = try await d.pool.runIfActive(eventLoop: el) { () throws -> (Kennzahlen, UInt64) in
                (try katalog.kennzahlen(erreichbar: katalog.erreichbarkeit()), strom.belegt())
            }.get()
            var a = Messwerte.Abruf(version: Produkt.version, laufzeit: m.laufzeit(), kennzahlen: kennzahlen, loadavg: l.loadavg,
                                    iowait: l.iowait, katalogMs: l.katalogMs, rss: Messwerte.rss())
            // Die Kurzformen aller Titel (Liste, Suche) haelt der Katalog immer; sie wachsen mit dem Katalog
            a.speicher = [Speicherstand(name: "titel", eintraege: kennzahlen.titel)] + (await d.speicherstaende())
            a.prozess = Speicher.prozess()
            a.untertitelAblage = (ablage, strom.grenze)
            a.einlesen = katalog.einlesestand.withLockedValue { $0 }
            a.hintergrund = katalog.lesebremse?.momentaufnahme()
            a.anlauf = d.anlauf.momentaufnahme()
            a.lastdruck = d.lastdruck?.momentaufnahme()
            a.hintergrundThreads = katalog.lesebremse?.hintergrund.map { ($0.threads, $0.prioritaet) }
            // Was der Server schreibt: gezaehlte Dateien und Logzeilen, dazu die Seiten der drei Datenbanken
            var schreiben = Schreibzaehler.gemeinsam.momentaufnahme()
            for (ziel, db) in [(Schreibzaehler.Ziel.katalog, katalog.db), (.zugang, d.zugang.db)] + (d.ablage.map { [(.abgleich, $0.db)] } ?? []) {
                let g = db.geschrieben()
                schreiben[ziel] = .init(bytes: g.bytes, vorgaenge: g.seiten)
            }
            a.schreiben = schreiben
            a.schreibenProzess = Schreibzaehler.prozessBytes()
            let au = d.audit.belegung
            a.audit = (au.eintraege, au.bytes, au.abschnitte, d.audit.grenzen.bytes, d.audit.grenzen.tage)
            a.fortschritt = katalog.fortschrittStand
            a.neuVergeben = katalog.empfang.neuVergebenStand
            return a
        }
        p.futureResult.assumeIsolated().whenComplete { ergebnis in
            guard case let .success(a) = ergebnis else {
                if case let .failure(f) = ergebnis { self.dienste.logger.error("\(k.method.rawValue) \(k.uri): \(f)") }
                return self.fehler(context, k, .internalServerError, "intern", Meldung("intern"))
            }
            var h = HTTPHeaders()
            h.add(name: "content-type", value: Messwerte.inhaltstyp)
            h.add(name: "cache-control", value: "no-store")
            self.antworte(context, k, .ok, h, koerper: Array(Messwerte.text(m.momentaufnahme(), a).utf8))
        }
    }

    func lastAuskunft() -> Last {
        let l = dienste.last.auskunft()
        return Last(loadavg: l.loadavg, kerne: NIOCore.System.coreCount, iowaitProzent: l.iowait, katalogMs: l.katalogMs,
                    streamLaeuft: dienste.streamLaeuft())
    }

    // MARK: Kopplung

    private func pairingAnfragen(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ inhalt: [UInt8]) {
        guard dienste.pairingOffen else {
            return fehler(context, k, .forbidden, "recht_fehlt", Meldung("kopplung_aus"))
        }
        let quelle = Self.quelle(context)
        if gesperrt(context, k, quelle) { return }
        guard let a = lies(PairingAnfrage.self, context, k, inhalt) else { return }
        if dienste.versuchsgrenze.anfrage(quelle, jetzt: Posix.jetzt) { return sperren(context, k, quelle, "zu viele Kopplungsanfragen") }
        let name = a.geraetName.ohneRand(" ")
        guard !name.isEmpty, name.count <= 64 else { return ungueltig(context, k, "geraet_name", Meldung("laenge", ["von": .ganz(1), "bis": .ganz(64)])) }
        guard a.geraetArt.istBekannt else {
            return ungueltig(context, k, "geraet_art", Meldung("eins_von", ["werte": .liste(PairingAnfrage.geraetArten.sorted().map { .text($0) })]))
        }
        guard !a.plattform.isEmpty, a.plattform.count <= 32 else { return ungueltig(context, k, "plattform", Meldung("laenge", ["von": .ganz(1), "bis": .ganz(32)])) }
        let client = [a.client?.name, a.client?.version].compactMap { $0 }.joined(separator: " ")
        let v: Kopplungen.Vorgang?
        do {
            v = try dienste.kopplungen.anfragen(geraetName: name, geraetArt: a.geraetArt.rawValue, plattform: a.plattform,
                                                client: String(client.prefix(64)),
                                                faehigkeiten: a.faehigkeiten.map { String(decoding: JSON.kodieren($0), as: UTF8.self) },
                                                quelle: quelle, jetzt: Posix.jetzt)
        } catch {
            return fehler(context, k, .internalServerError, "intern", Meldung("kein_zufall"))
        }
        guard let v else {
            var h = HTTPHeaders()
            h.add(name: "retry-after", value: "60")
            return fehler(context, k, .tooManyRequests, "zu_viele_anfragen",
                          "Es warten schon \(dienste.kopplungen.hoechstensWartend) Kopplungen.", kopf: h)
        }
        // Der Code erscheint nur hier; wer Zugriff auf das Log hat, gibt ihn am Geraet ein.
        dienste.logger.notice("Kopplung \(v.id): Geraet \"\(v.geraetName)\" (\(v.geraetArt), \(v.plattform)\(client.isEmpty ? "" : ", " + client)) meldet sich. Code \(v.code), Kennung \(v.kennung), gueltig bis \(Zeitformat.iso(v.gueltigBis)); anzeigen und freigeben: sudo \(Produkt.kennung)-server kopplung")
        var h = HTTPHeaders()
        h.add(name: "location", value: "/api/\(Produkt.apiVersion)/pairing/\(v.id)")
        json(context, k, .created, JSON.kodieren(vorgang(v)), kopf: h)
    }

    /// Quelladresse fuer Versuchsgrenze und Audit.
    static func quelle(_ context: ChannelHandlerContext) -> String {
        context.remoteAddress?.ipAddress ?? "unbekannt"
    }

    /// 429 mit Retry-After, solange die Quelle gesperrt ist.
    func gesperrt(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ quelle: String) -> Bool {
        guard let rest = dienste.versuchsgrenze.gesperrt(quelle, jetzt: Posix.jetzt) else { return false }
        var h = HTTPHeaders()
        h.add(name: "retry-after", value: String(rest))
        fehler(context, k, .tooManyRequests, "zu_viele_anfragen", "Kopplung von \(quelle) gesperrt, noch \(rest) s.", kopf: h)
        return true
    }

    /// Sperre eben gesetzt: Logzeile, Audit, 429.
    func sperren(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ quelle: String, _ grund: String) {
        let g = dienste.versuchsgrenze
        dienste.logger.warning("Kopplung: \(quelle) fuer \(g.sperre) s gesperrt (\(grund))")
        dienste.audit.schreiben("kopplung_gesperrt", von: "adresse:" + quelle, "\(grund), \(g.sperre) s gesperrt")
        _ = gesperrt(context, k, quelle)
    }

    private func vorgang(_ v: Kopplungen.Vorgang) -> MitZusatz<PairingVorgang> {
        // Den Code nur nach der Freigabe am Server und nur solange die Kopplung wartet (die ID kennt nur das Geraet)
        let frei = v.freigegeben && v.status == .wartet
        return mitSchluessel(PairingVorgang(id: v.id, status: PairingStatus(rawValue: v.status.rawValue), codeLaenge: 6,
                                            gueltigBis: Zeitformat.iso(v.gueltigBis), fingerabdruck: dienste.fingerabdruck,
                                            geraetName: v.geraetName, kennung: v.kennung, freigegeben: frei ? true : nil,
                                            code: frei ? v.code : nil))
    }

    /// `schluessel_fingerabdruck` als Zusatzfeld (docs/offen.md 8).
    func mitSchluessel<T: Encodable>(_ wert: T) -> MitZusatz<T> {
        MitZusatz(wert: wert, zusatz: ["schluessel_fingerabdruck": dienste.schluesselFingerabdruck])
    }

    private func pairingStatus(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String) {
        guard let v = dienste.kopplungen.vorgang(id, jetzt: Posix.jetzt) else {
            return fehler(context, k, .notFound, "nicht_gefunden", Meldung("kopplung_unbekannt", ["kopplung_id": .text(id)]))
        }
        json(context, k, .ok, JSON.kodieren(vorgang(v)))
    }

    private func pairingBestaetigen(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ inhalt: [UInt8]) {
        let quelle = Self.quelle(context)
        if gesperrt(context, k, quelle) { return }
        guard let b = lies(PairingBestaetigung.self, context, k, inhalt) else { return }
        guard b.code.utf8.count == 6, b.code.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }) else {
            return ungueltig(context, k, "code", Meldung("sechs_ziffern"))
        }
        let ergebnis = dienste.kopplungen.bestaetigen(id, code: b.code, jetzt: Posix.jetzt)
        // Raten ueber viele Kopplungen hinweg: jeder falsche Code und jede unbekannte ID zaehlt je Quelle
        switch ergebnis {
        case .unbekannt, .falsch, .beendet(.verworfen):
            dienste.audit.schreiben("kopplung_code_falsch", von: "adresse:" + quelle, ziel: id, "falscher Code oder unbekannte Kopplung")
            if dienste.versuchsgrenze.fehler(quelle, jetzt: Posix.jetzt) { return sperren(context, k, quelle, "zu viele falsche Codes") }
        default: break
        }
        switch ergebnis {
        case .unbekannt:
            fehler(context, k, .notFound, "nicht_gefunden", Meldung("kopplung_unbekannt", ["kopplung_id": .text(id)]))
        case let .beendet(status):
            let code = switch status {
            case .gekoppelt: "kopplung_abgeschlossen"
            case .verworfen: "kopplung_verworfen"
            default: "kopplung_abgelaufen"
            }
            let m = Meldung(code, ["kopplung_id": .text(id)])
            dienste.logger.info("\(m.text)")
            fehler(context, k, .gone, "pairing_abgelaufen", m)
        case let .falsch(uebrig):
            dienste.logger.warning("Kopplung \(id): falscher Code, noch \(uebrig) Versuche")
            fehler(context, k, .badRequest, "code_falsch", Meldung("code_falsch", ["versuche": .ganz(uebrig)]))
        case let .richtig(v):
            let zugang = dienste.zugang
            let laufzeit = dienste.tokenLaufzeit
            imPool(context, k, { () throws -> (Zugang.Geraet, Zugang.Token, String, Bool) in
                let jetzt = Posix.jetzt
                let g = try zugang.geraetAnlegen(name: v.geraetName, art: v.geraetArt, plattform: v.plattform,
                                                  client: v.client, faehigkeiten: v.faehigkeiten, jetzt: jetzt)
                let (t, geheimnis, erst) = try zugang.anlegenNachKopplung(name: v.geraetName, geraet: g.nummer, gueltigBis: laufzeit.map { jetzt + $0 }, jetzt: jetzt)
                return (g, t, geheimnis, erst)
            }) { (g, t, geheimnis, erst) in
                self.dienste.logger.notice("Kopplung \(v.id): \(g.id) \"\(g.name)\" gekoppelt, \(t.id) mit \(t.rechte.map(\.rawValue).joined(separator: ","))\(erst ? " (Erstkopplung: verwalten)" : "")")
                self.dienste.audit.schreiben("kopplung", von: "adresse:" + quelle, ziel: g.id,
                                             "\"\(g.name)\" gekoppelt, \(t.id) mit \(t.rechte.map(\.rawValue).joined(separator: ","))")
                let e = PairingErgebnis(geraetId: g.id, token: geheimnis, tokenId: t.id, rechte: t.rechte,
                                        fingerabdruck: self.dienste.fingerabdruck)
                self.json(context, k, .ok, JSON.kodieren(self.mitSchluessel(e)))
            }
        }
    }

    // MARK: Tokens

    private func tokensAuflisten(_ context: ChannelHandlerContext, _ k: HTTPRequestHead) {
        let zugang = dienste.zugang
        imPool(context, k, { try zugang.tokens() }) { liste in
            self.json(context, k, .ok, JSON.kodieren(Liste(liste.map { Token($0) })))
        }
    }

    private func tokenAnlegen(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ inhalt: [UInt8], _ von: Zugang.Token) {
        guard let a = lies(TokenAnlage.self, context, k, inhalt) else { return }
        let name = a.name.ohneRand(" ")
        guard !name.isEmpty, name.count <= 64 else { return ungueltig(context, k, "name", Meldung("laenge", ["von": .ganz(1), "bis": .ganz(64)])) }
        guard !a.rechte.isEmpty else { return ungueltig(context, k, "rechte", Meldung("mindestens_ein_recht")) }
        if let x = a.rechte.first(where: { !$0.istBekannt }) { return ungueltig(context, k, "rechte", Meldung("recht_unbekannt", ["recht": .text(x.rawValue)])) }
        var bis: Int64?
        if let text = a.gueltigBis {
            guard let z = Zeitformat.ausISO(text) else { return ungueltig(context, k, "gueltig_bis", Meldung("zeitpunkt")) }
            guard z > Posix.jetzt else { return ungueltig(context, k, "gueltig_bis", Meldung("vergangen")) }
            bis = z
        }
        let zugang = dienste.zugang
        let gueltigBis = bis
        imPool(context, k, { try zugang.anlegen(name: name, rechte: a.rechte, gueltigBis: gueltigBis, jetzt: Posix.jetzt) }) { (t, geheimnis) in
            self.dienste.logger.notice("Token \(t.id) \"\(t.name)\" angelegt mit \(t.rechte.map(\.rawValue).joined(separator: ","))")
            self.dienste.audit.schreiben("token_angelegt", von: von.id, ziel: t.id, "\"\(t.name)\" mit \(t.rechte.map(\.rawValue).joined(separator: ","))")
            self.json(context, k, .created, JSON.kodieren(TokenNeu(Token(t), token: geheimnis)))
        }
    }

    private func tokenWiderrufen(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ eigenes: Zugang.Token) {
        guard let n = Zugang.nummer(id, praefix: "tok-") else {
            return fehler(context, k, .notFound, "nicht_gefunden", Meldung("token_unbekannt", ["token_id": .text(id)]))
        }
        guard n == eigenes.nummer || eigenes.darf(.verwalten) else {
            return fehler(context, k, .forbidden, "recht_fehlt", Meldung("recht_noetig", ["recht": .text("verwalten")]))
        }
        let zugang = dienste.zugang
        imPool(context, k, { try zugang.widerrufen(nummer: n) }) { gab in
            guard gab else { return self.fehler(context, k, .notFound, "nicht_gefunden", Meldung("token_unbekannt", ["token_id": .text(id)])) }
            self.dienste.logger.notice("Token \(id) widerrufen (von \(eigenes.id))")
            self.dienste.audit.schreiben("token_widerrufen", von: eigenes.id, ziel: id, "widerrufen")
            self.dienste.ereignisse.schliessen(token: n)
            self.antworte(context, k, .noContent, HTTPHeaders(), koerper: [])
        }
    }

    /// `POST /ich/erneuern`: neues Token fuer denselben Zweck, das alte laeuft nach 10 Minuten ab.
    private func tokenErneuern(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ alt: Zugang.Token) {
        let zugang = dienste.zugang
        let laufzeit = dienste.tokenLaufzeit
        imPool(context, k, { () throws -> (Zugang.Token, String)? in
            let jetzt = Posix.jetzt
            // ohne konfigurierte Laufzeit uebernimmt das neue Token die des alten (90 Tage, wenn es eine hatte)
            let bis = laufzeit.map { jetzt + $0 } ?? alt.gueltigBis.map { _ in jetzt + 90 * 86400 }
            return try zugang.erneuern(alt, gueltigBis: bis, jetzt: jetzt)
        }) { ergebnis in
            guard let (t, geheimnis) = ergebnis else {
                self.dienste.logger.warning("Token \(alt.id) wurde schon erneuert und versucht es noch einmal")
                self.dienste.audit.schreiben("token_erneuert_abgelehnt", von: alt.id, ziel: alt.id, "schon erneuert")
                return self.fehler(context, k, .conflict, "token_erneuert", Meldung("token_erneuert"))
            }
            self.dienste.logger.notice("Token \(alt.id) erneuert als \(t.id)")
            self.dienste.audit.schreiben("token_erneuert", von: alt.id, ziel: t.id, "\(alt.id) laeuft in 10 Minuten ab")
            self.json(context, k, .created, JSON.kodieren(TokenNeu(Token(t), token: geheimnis)))
        }
    }

    /// `GET /audit?limit=&nach=`: neueste Eintraege zuerst; `weiter` (`a<n>`) holt die aelteren.
    private func auditLesen(_ context: ChannelHandlerContext, _ k: HTTPRequestHead) {
        let q = Abfrage(k.uri)
        let limit = q.erster("limit").flatMap(Int.init) ?? 100
        guard (1...1000).contains(limit) else { return ungueltig(context, k, "limit", Meldung("bereich", ["von": .ganz(1), "bis": .ganz(1000)])) }
        if q.erster("nach") == nil, q.erster("weiter") != nil { return ungueltig(context, k, "weiter", Meldung("cursor_heisst_nach")) }
        var vor: Int?
        if let c = q.erster("nach"), !c.isEmpty {
            guard c.first == "a", let n = Int(c.dropFirst()), n >= 0 else { return ungueltig(context, k, "nach", Meldung("cursor")) }
            vor = n
        }
        // im Pool: aeltere Seiten liest das Audit-Log aus seinen Abschnitten auf der Platte (Server-Sitzung 42)
        let audit = dienste.audit, seitenende = vor
        imPool(context, k, { audit.seite(limit: limit, vor: seitenende) }) { s in
            self.json(context, k, .ok, JSON.kodieren(Liste(s.eintraege, weiter: s.weiter.map { "a\($0)" })))
        }
    }

    // MARK: Stream mit Range

    struct Geoeffnet: Sendable {
        var fd: CInt
        var info: Posix.Dateiinfo
        var name: String
        /// Datei im Abbild: wo ihre Bytes in `fd` liegen; nil = ganze Datei.
        var karte: [Abschnitt]? = nil
        /// Teil des ETags fuer Dateien im Abbild (dieselbe Abbilddatei, andere innere Datei).
        var kennung = ""
    }

    private func stream(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, id: Int64) {
        let katalog = dienste.katalog
        let speicherort = Abfrage(k.uri).erster("speicherort")
        dienste.pool.runIfActive(eventLoop: context.eventLoop) { () throws -> Geoeffnet? in
            guard let d = try katalog.ort(fassung: id, speicherort: speicherort) else { return nil }
            let (fd, e) = Posix.oeffneInnerhalb(d.vollerPfad, katalog.erlaubteWurzeln)
            guard fd >= 0 else {
                if !katalog.quelleErreichbar(d) { throw AuslieferungsFehler.quelleFehlt(d.quelle) }
                if e == ENOENT { throw katalog.fehltFehler(d) }
                throw AuslieferungsFehler.lesen(e)
            }
            var st = stat()
            guard fstat(fd, &st) == 0 else { let e = errno; close(fd); throw AuslieferungsFehler.lesen(e) }
            return Geoeffnet(fd: fd, info: Posix.info(st), name: d.pfad)
        }.assumeIsolated().whenComplete { ergebnis in
            switch ergebnis {
            case .success(nil):
                self.fehler(context, k, .notFound, "nicht_gefunden",
                            speicherort.map { "Datei dat-\(id) hat keinen Speicherort \($0)." } ?? "Datei dat-\(id) gibt es nicht.")
            case let .success(g?):
                guard context.channel.isActive else { close(g.fd); return }
                self.liefere(context, k, g)
            case let .failure(AuslieferungsFehler.quelleFehlt(q)):
                self.dienste.logger.warning("Datei dat-\(id): Quelle \(q) nicht erreichbar")
                var h = HTTPHeaders()
                h.add(name: "retry-after", value: "60")
                self.fehler(context, k, .serviceUnavailable, "quelle_nicht_erreichbar", Meldung("quelle_nicht_erreichbar", ["quelle_id": .text(q)]), kopf: h)
            case let .failure(AuslieferungsFehler.inBewegung(s)):
                self.inBewegung(context, k, "dat-\(id)", sekunden: s)
            case .failure(AuslieferungsFehler.dateiFehlt):
                self.fehler(context, k, .notFound, "nicht_gefunden", Meldung("datei_fehlt", ["datei_id": .text("dat-\(id)")]))
            case let .failure(f):
                self.dienste.logger.warning("Datei dat-\(id) nicht lesbar: \(f)")
                self.fehler(context, k, .internalServerError, "datei_nicht_lesbar", Meldung("datei_nicht_lesbar", ["datei_id": .text("dat-\(id)")]))
            }
        }
    }

    func liefere(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ g: Geoeffnet) {
        let groesse = g.info.groesse
        let etag = "\"\(String(groesse, radix: 16))-\(String(g.info.geaendert, radix: 16))\(g.kennung)\""
        let geaendert = Zeitformat.http(g.info.geaendert)
        var h = HTTPHeaders()
        h.add(name: "accept-ranges", value: "bytes")
        h.add(name: "etag", value: etag)
        h.add(name: "last-modified", value: geaendert)
        h.add(name: "content-type", value: Medienart.inhaltstyp(g.name))

        var range = k.headers.first(name: "range")
        if range != nil, let ifRange = k.headers.first(name: "if-range"), !Self.ifRangePasst(ifRange, etag: etag, geaendert: geaendert) {
            range = nil   // Datei hat sich geaendert: ganze Datei statt Teil
        }
        let status: HTTPResponseStatus
        let bereich: Range<UInt64>
        switch Bereichsanfrage.auswerten(range, groesse: groesse) {
        case .ganz:
            status = .ok
            bereich = 0..<groesse
        case let .teil(r):
            status = .partialContent
            bereich = r.lowerBound..<(r.upperBound + 1)
            h.add(name: "content-range", value: "bytes \(r.lowerBound)-\(r.upperBound)/\(groesse)")
        case .unerfuellbar:
            close(g.fd)
            h.add(name: "content-range", value: "bytes */\(groesse)")
            h.replaceOrAdd(name: "content-type", value: "application/problem+json")
            let p = Fehler(status: 416, code: .bereichUnerfuellbar, detail: "Bereich ausserhalb von \(groesse) Bytes")
            return antworte(context, k, .rangeNotSatisfiable, h, koerper: JSON.kodieren(p))
        }
        h.add(name: "content-length", value: String(bereich.count))
        schreibeKopf(context, k, status, h)
        if k.method == .HEAD || bereich.isEmpty {
            close(g.fd)
            return beende(context, k, status: status, bytes: 0)
        }
        let a = Auslieferung(kontext: context, fd: g.fd, bereich: bereich, karte: g.karte, pool: dienste.pool,
                             blockgroesse: dienste.blockgroesse, vorauslesen: dienste.vorauslesen,
                             stand: dienste.pufferstand, messwerte: dienste.messwerte) { ergebnis in
            self.auslieferung = nil
            switch ergebnis {
            case let .success(n):
                self.beende(context, k, status: status, bytes: n)
            case let .failure(f):
                // Kopf mit Content-Length ist schon draussen: nur Abbruch der Verbindung zeigt den Fehler.
                self.dienste.logger.warning("Auslieferung \(k.uri) abgebrochen: \(f)")
                context.close(promise: nil)
            }
        }
        auslieferung = a
        a.start()
    }

    /// If-Range (RFC 9110 13.1.5): starker ETag-Vergleich oder exakt gleiches Datum.
    static func ifRangePasst(_ wert: String, etag: String, geaendert: String) -> Bool {
        let w = wert.ohneRand(" \t")
        if w.hasPrefix("W/") { return false }
        if w.hasPrefix("\"") { return w == etag }
        return w == geaendert
    }

    /// 503 `datei_in_bewegung` mit `Retry-After`: die Datei fehlt an ihrem Pfad, das Einlesen klaert gleich, ob
    /// sie nur verschoben wurde (Katalog+Bewegung.swift). Danach gilt dieselbe Kennung am neuen Pfad, oder 404.
    func inBewegung(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, sekunden: Int) {
        var h = HTTPHeaders()
        h.add(name: "retry-after", value: String(max(1, sekunden)))
        fehler(context, k, .serviceUnavailable, "datei_in_bewegung", Meldung("datei_in_bewegung", ["datei_id": .text(id), "sekunden": .ganz(max(1, sekunden))]), kopf: h)
    }

    // MARK: Antworten

    func json(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ status: HTTPResponseStatus, _ koerper: [UInt8],
                      kopf: HTTPHeaders = HTTPHeaders()) {
        var h = kopf
        h.add(name: "content-type", value: "application/json; charset=utf-8")
        h.add(name: "cache-control", value: "no-store")
        antworte(context, k, status, h, koerper: koerper)
    }

    /// Fehler mit freiem Text: `detail_code` ist dann der grobe `code`.
    func fehler(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ status: HTTPResponseStatus,
                        _ code: String, _ detail: String, kopf: HTTPHeaders = HTTPHeaders()) {
        fehler(context, k, status, code, detail, detailCode: code, werte: nil, kopf: kopf)
    }

    /// Fehler mit Meldungscode (FilmhortProtokoll/Meldung.swift).
    func fehler(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ status: HTTPResponseStatus,
                        _ code: String, _ m: Meldung, kopf: HTTPHeaders = HTTPHeaders()) {
        fehler(context, k, status, code, m.text, detailCode: m.code, werte: m.werteOderNil, kopf: kopf)
    }

    /// Mit `auftrag_id` im Fehler (`409 scan_laeuft`: der Scan, der schon laeuft).
    func fehler(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ status: HTTPResponseStatus,
                _ code: String, _ m: Meldung, auftragId: String) {
        fehler(context, k, status, code, m.text, detailCode: m.code, werte: m.werteOderNil, kopf: HTTPHeaders(), auftragId: auftragId)
    }

    private func fehler(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ status: HTTPResponseStatus,
                        _ code: String, _ detail: String, detailCode: String, werte: [String: JSONWert]?, kopf: HTTPHeaders,
                        auftragId: String? = nil) {
        var h = kopf
        h.add(name: "content-type", value: "application/problem+json")
        h.add(name: "cache-control", value: "no-store")
        let p = Fehler(status: Int(status.code), code: Fehlercode(rawValue: code), detail: detail, titel: status.reasonPhrase,
                       auftragId: auftragId, detailCode: detailCode, detailWerte: werte)
        antworte(context, k, status, h, koerper: JSON.kodieren(p))
    }

    func nichtAngemeldet(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ detail: Meldung) {
        var h = HTTPHeaders()
        h.add(name: "www-authenticate", value: "Bearer")
        fehler(context, k, .unauthorized, "nicht_angemeldet", detail, kopf: h)
    }

    /// `400` fuer ein Feld; der Grund ist selbst eine Meldung (`detail_werte.meldung_code`, protokoll/meldungen.md).
    func ungueltig(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ feld: String, _ grund: Meldung) {
        fehler(context, k, .badRequest, "ungueltige_anfrage", Meldung("feld_ungueltig", ["feld": .text(feld)]).mitTeil("meldung", grund))
    }

    /// JSON-Koerper lesen; bei Fehlern ist die Antwort (400) schon geschrieben.
    func lies<T: Decodable>(_ typ: T.Type, _ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ inhalt: [UInt8]) -> T? {
        guard !inhalt.isEmpty else {
            fehler(context, k, .badRequest, "ungueltige_anfrage", Meldung("json_fehlt"))
            return nil
        }
        do { return try JSON.dekodieren(typ, inhalt) } catch {
            fehler(context, k, .badRequest, "ungueltige_anfrage", JSON.meldung(error))
            return nil
        }
    }

    func antworte(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ status: HTTPResponseStatus,
                          _ kopfzeilen: HTTPHeaders, koerper: [UInt8]) {
        var h = kopfzeilen
        if status != .noContent { h.replaceOrAdd(name: "content-length", value: String(koerper.count)) }
        schreibeKopf(context, k, status, h)
        if k.method != .HEAD, !koerper.isEmpty {
            dienste.messwerte.gesendet(koerper.count)
            context.write(wrapOutboundOut(.body(.byteBuffer(context.channel.allocator.buffer(bytes: koerper)))), promise: nil)
        }
        beende(context, k, status: status, bytes: UInt64(koerper.count))
    }

    func schreibeKopf(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ status: HTTPResponseStatus, _ kopfzeilen: HTTPHeaders) {
        var h = kopfzeilen
        h.add(name: "server", value: "\(Produkt.name)/\(Produkt.version)")
        h.add(name: "date", value: Zeitformat.http(Posix.jetzt))
        // Bilder (auch Vorschaubilder vom Umwandler) und JSON nie als etwas anderes deuten
        if !h.contains(name: "x-content-type-options") { h.add(name: "x-content-type-options", value: "nosniff") }
        if !k.isKeepAlive { h.add(name: "connection", value: "close") }
        corsKopf(k, &h)
        dienste.messwerte.anfrage(route: route, methode: k.method.rawValue, status: status.code)
        context.write(wrapOutboundOut(.head(HTTPResponseHead(version: k.version, status: status, headers: h))), promise: nil)
    }

    func beende(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, status: HTTPResponseStatus, bytes: UInt64) {
        dienste.logger.debug("\(k.method) \(k.uri) \(status.code) \(bytes)")
        let fertig = context.writeAndFlush(wrapOutboundOut(.end(nil)))
        if !k.isKeepAlive {
            let kanal = context.channel
            fertig.whenComplete { _ in kanal.close(promise: nil) }
        }
    }
}
