#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif
import FilmhortProtokoll

/// Einstellungen des Servers. Reihenfolge: Standardwerte < Datei < Argumente.
/// Die Datei liegt als `konfiguration.json` im Datenverzeichnis
/// (`/var/lib/<kennung>` fuer den Systemdienst, sonst `~/.<kennung>`).
struct Konfiguration: Codable, Equatable, Sendable {
    var quellen: [String] = []
    var adresse: String = "::"
    var port: Int = 8443
    var tls: Bool = true
    var zertifikat: String?
    var schluessel: String?
    /// Lesebloecke fuer die Auslieferung in KiB.
    var blockKiB: Int = 512
    /// So viel haelt der Server je Stream hoechstens (gelesen oder unterwegs ins Netz), in MiB.
    /// 4 MiB in 512-KiB-Bloecken liefern auf dem Mac denselben Durchsatz wie 8 MiB in 1 MiB
    /// (docs/spike-6-pi.md, Speicher).
    var vorauslesenMiB: Int = 4
    /// Abstand zwischen zwei Einlese-Laeufen der Quellen in Sekunden, 0 = nur beim Start.
    var einlesenAlleSekunden: Int = 600
    var logStufe: String = "info"
    /// Anzeigename in `/server` und Bonjour; ohne Angabe der Rechnername.
    var name: String?
    /// Neue Geraete duerfen sich ohne Token melden (`POST /pairing`); der Code steht im Log.
    var pairingOffen: Bool = true
    /// MCP-Werkzeug `kopplungen_wartend` (Weg A, Server-Sitzung 86): zeigt Kopplungscodes einem MCP-Client mit
    /// `verwalten`. Aus, solange man es nicht will: wer den Code hat, kann ein Geraet koppeln.
    var mcpKopplung: Bool = false
    /// Ankuendigung per Bonjour (`_filmhort._tcp`, eigener mDNS-Responder, nur IPv4).
    var bonjour: Bool = true
    /// `bestand.csv` (kurzname;titel;format;...) fuer Vorschlaege. Ohne Angabe: `bestand.csv` in
    /// einer Quelle oder ihrem Elternordner, wenn da.
    var bestandsliste: String?
    /// Titel mit Wikidata abgleichen (und TMDB, wenn `tmdbSchluessel` gesetzt ist).
    var abgleich: Bool = true
    /// API-Schluessel (v3) oder Lese-Token (v4) von TMDB; ohne nur Wikidata.
    var tmdbSchluessel: String?
    /// Kontakt im `User-Agent` der Abrufe bei Wikidata und TMDB (Wikimedia-Richtlinie: E-Mail oder
    /// Adresse des Betreibers). Ohne Angabe die Projektadresse.
    var abgleichKontakt: String?
    /// `<datei>.mediathek.json` neben die Dateien schreiben.
    var sidecars: Bool = true
    /// Einmalige Reparatur falscher Doppel beim Einlesen (Katalog+Doppel, Server-Sitzung 57). Standard aus: ob sie
    /// laeuft, entscheidet der Betreiber.
    var doppelReparatur: Bool = false
    /// Trockenlauf der Reparatur (Server-Sitzung 58): beim ersten vollen Einlesen nach dem Start ins Log schreiben, was
    /// sie taete, ohne etwas zu aendern. Wirkt nur, solange `doppelReparatur` aus ist oder schon gelaufen.
    var doppelReparaturProbe: Bool = false
    /// Links in den Quellen auch dann folgen, wenn ihr Ziel ausserhalb aller Quellen liegt (Linkregel.swift; nie ins
    /// Datenverzeichnis oder einen Systemordner, nur Links von root, dem Server oder dem Eigentuemer der Quelle).
    /// `false`: nur Links, deren Ziel in einer Quelle liegt.
    var linksNachAussen: Bool = true
    /// Ordner mit dem Browser-Client fuer `GET /web/`. Ohne Angabe: `web` im Datenverzeichnis,
    /// neben dem Programm oder `clients/referenz-web` im Arbeitsverzeichnis, der erste vorhandene.
    var webOrdner: String?
    /// Weitere Urspruenge (`https://rechner:port`), die per CORS zugreifen duerfen. Die eigene
    /// Adresse (Origin gleich Schema und Host der Anfrage) gilt immer; `"*"` erlaubt alle.
    var corsUrspruenge: [String] = []
    /// Verbindung ohne Lesen und Schreiben so viele Sekunden offen, dann zu; 0 = ohne Grenze.
    var leerlaufSekunden: Int = 300
    /// Hoechstens so viele offene Verbindungen je Client-Adresse und insgesamt.
    var verbindungenJeClient: Int = 32
    var verbindungenGesamt: Int = 512
    /// Einlesen bei Aenderungen in den Quellen (inotify auf Linux, kqueue auf macOS), nach so vielen
    /// Sekunden Ruhe; 0 = nur nach Zeitplan (`einlesenAlleSekunden`). 60 statt 30 seit Server-Sitzung 17
    /// (Befund am Pi: Sicherungslaeufe auf demselben RAID loesten Neuscan um Neuscan aus).
    var einlesenNachRuheSekunden: Int = 60
    /// Anfragegrenze je Token und je Verbindung fuer Katalogrouten (Medien, Bilder, Ereignisse und
    /// Umwandler ausgenommen): so viele Anfragen je Sekunde, Spitzen bis `anfragenSpitze`; 0 = aus.
    var anfragenJeSekunde: Int = 20
    var anfragenSpitze: Int = 60
    /// Laufzeit neuer Tokens aus Kopplung und `POST /ich/erneuern` in Tagen; nil = ohne Ablauf.
    var tokenLaufzeitTage: Int? = nil
    /// Auftraege `video_umwandeln` nur in diesem Fenster vergeben, Ortszeit des Servers, z. B. "01:00-06:30"
    /// (ueber Mitternacht: "23:00-06:00"); nil = jederzeit. Andere Arten sind nicht betroffen.
    var umwandlungNachtfenster: String? = nil
    /// Reihenfolge wartender `video_umwandeln`: "weiterschauen" (angefangene Titel zuerst, dann nach
    /// Jahr, neuere zuerst) oder "angelegt" (wie die anderen Arten: aelteste zuerst).
    var umwandlungReihenfolge: String = "weiterschauen"
    /// Hoechstens so viele `video_umwandeln` gleichzeitig (ueber alle Umwandler); nil = ohne Grenze.
    var umwandlungGleichzeitig: Int? = nil
    /// Hoechstens so viele `video_umwandeln` beginnen je Tag (mit Nachtfenster je Nacht); nil = ohne Grenze.
    var umwandlungenJeTag: Int? = nil
    /// Untertitel nachts von selbst erkennen (Server-Sitzung 59): Bildspuren (PGS, VobSub) im Nachtfenster an den
    /// Umwandler geben (Standard an), hoechstens so viele je Nacht, nur in diesen Sprachen (ISO 639-2/B). An/aus und die
    /// Grenze auch mit `PATCH /einstellungen` (`untertitel_automatisch`, `untertitel_je_tag`; dort `null` = ohne Grenze).
    var untertitelAutomatisch: Bool = true
    var untertitelJeTag: Int = Katalog.untertitelJeTagStandard
    var untertitelSprachen: [String] = Katalog.untertitelSprachenStandard
    /// Taeglich um diese Uhrzeit (Ortszeit, "03:30") das Datenverzeichnis sichern; nil = aus (Standard).
    /// Laesst sich auch mit `PATCH /einstellungen` (`sicherung_taeglich`) setzen.
    var sicherungTaeglich: String? = nil
    /// Ordner der taeglichen Sicherung (Standard `<daten>/sicherungen`); nur hier, nicht ueber die API
    /// (ein Token mit `verwalten` soll nicht bestimmen, wohin der Server Dateien schreibt).
    var sicherungOrdner: String? = nil
    /// So viele taegliche Staende bleiben.
    var sicherungBehalten: Int = Sicherung.aufbewahrenStandard
    /// Audit-Log (`audit*.jsonl`): Eintraege aelter als so viele Tage fallen weg (0 = keine Frist) ...
    var auditTage: Int = 90
    /// ... und hoechstens so viele Megabyte bleiben auf der Platte (0 = keine Grenze); Server-Sitzung 42.
    var auditMegabyte: Int = 50
    /// Wiedergabestaende (`PUT /fortschritt`) sammelt der Server so viele Sekunden und schreibt sie dann in einem
    /// Zug (Schonung der Karte); 0 = jeden sofort. Lesen sieht immer den neuesten Stand.
    var fortschrittSichernSekunden: Int = 60
    /// Weitere Ordner, die `GET /einrichtung/laufwerke` wie Laufwerke durchsucht (neben den
    /// eingehaengten Platten); Standard keine.
    var einrichtungSuchorte: [String] = []
    /// Unter so viel freiem Platz (MB) im Datenordner oder bei den Sicherungen liest der Server nicht ein,
    /// sichert nicht und nimmt keine Ergebnisse an (Platzwache, Server-Sitzung 31).
    var platzMindestensMb: Int = 1024
    /// Freigabeliste der Selbstaktualisierung (docs/betrieb.md "Aktualisieren ohne Handarbeit"); `""` schaltet
    /// Pruefen und Einspielen ab.
    var aktualisierungKanal: String = Produkt.aktualisierungKanal
    /// Vertrauen nur fuer den Kanal (Server-Sitzung 53, Kanalvertrauen): Fingerabdruck seines Schluessels (SPKI SHA-256,
    /// Base64) oder eine CA-Datei (PEM). Leer: die Wurzeln des Systems, oder was der Web-Client bestaetigt hat.
    var aktualisierungKanalFingerabdruck: String = ""
    var aktualisierungKanalCA: String = ""

    static let dateiname = "konfiguration.json"

    static var systemverzeichnis: String { "/var/lib/" + Produkt.kennung }
    static var benutzerverzeichnis: String { Posix.heimat + "/." + Produkt.kennung }

    /// `/etc/cinevia/konfiguration.json` fehlt, `/etc/filmhort/konfiguration.json` gibt es (Paket vor der Umbenennung,
    /// /etc noch nicht umgezogen; der Dienst darf dort nicht schreiben): dann die alte lesen (Server-Sitzung 77).
    static func mitAltemOrt(_ pfad: String) -> String {
        let neu = "/etc/\(Produkt.kennung)/", alt = "/etc/\(Produkt.alteKennung)/"
        guard pfad.hasPrefix(neu), Posix.info(pfad) == nil else { return pfad }
        let anders = alt + pfad.dropFirst(neu.count)
        return Posix.info(anders) != nil ? anders : pfad
    }

    /// Datenverzeichnis und Konfigurationsdatei fuer Befehle neben dem laufenden Dienst (`diagnose`, `kopplung`, `web-link`).
    /// Ohne root und ohne `--daten` waere der Standard ~/.cinevia, obwohl der Dienst /var/lib/cinevia nutzt: dann das
    /// Verzeichnis des Dienstes nehmen und `ohneRecht` melden (Linux-Befund Server-Sitzung 78).
    static func ortFuerBefehl(daten: String?, konfiguration: String?) -> (daten: String, datei: String, ohneRecht: Bool) {
        let ohneRecht = daten == nil && !Posix.istRoot && Posix.info(systemverzeichnis) != nil && !Posix.beschreibbar(systemverzeichnis)
        let v = Posix.absolut(daten ?? (ohneRecht ? systemverzeichnis : standardDatenverzeichnis()))
        let etc = "/etc/\(Produkt.kennung)/\(dateiname)"
        let datei = mitAltemOrt(konfiguration.map(Posix.absolut)
            ?? (Posix.info(etc) != nil || v == systemverzeichnis ? etc : v + "/" + dateiname))
        return (v, datei, ohneRecht)
    }

    /// Systemverzeichnis, wenn es beschreibbar ist oder der Server als root laeuft, sonst im Heimatverzeichnis.
    static func standardDatenverzeichnis() -> String {
        if Posix.beschreibbar(systemverzeichnis) || Posix.istRoot { return systemverzeichnis }
        return benutzerverzeichnis
    }

    /// Liest die Datei, wenn vorhanden. Unbekannte Felder sind ein Fehler (Tippfehler fallen auf).
    static func lesen(_ pfad: String) throws -> Konfiguration? {
        guard Posix.info(pfad) != nil else { return nil }
        let text = try Zertifikat.liesText(pfad)
        let daten = Data(text.utf8)
        let felder: [String: Beliebig]
        do { felder = try JSONDecoder().decode([String: Beliebig].self, from: daten) } catch {
            throw KonfigurationsFehler.ungueltig(pfad, "kein JSON-Objekt (\(error))")
        }
        // `umwandlungJeTag` ist der neue Name von `umwandlungenJeTag` (wie die API seit 1.0.0-rc.1)
        let bekannt = Set(CodingKeys.allCases.map(\.rawValue)).union(["umwandlungJeTag"])
        if let fremd = felder.keys.sorted().first(where: { !bekannt.contains($0) }) {
            throw KonfigurationsFehler.ungueltig(pfad, "unbekanntes Feld \"\(fremd)\"")
        }
        var k = Konfiguration()
        let teil = try JSONDecoder().decode(Teilkonfiguration.self, from: daten)
        teil.anwenden(auf: &k)
        return k
    }

    /// Schluessel, die in der Datei stehen (fuer `herkunft` in `GET /einstellungen`).
    static func schluessel(_ pfad: String) -> Set<String> {
        guard Posix.info(pfad) != nil, let text = try? Zertifikat.liesText(pfad),
              let felder = try? JSONDecoder().decode([String: Beliebig].self, from: Data(text.utf8)) else { return [] }
        return Set(felder.keys)
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case quellen, adresse, port, tls, zertifikat, schluessel, blockKiB, vorauslesenMiB, einlesenAlleSekunden, logStufe
        case name, pairingOffen, mcpKopplung, bonjour, bestandsliste, abgleich, tmdbSchluessel, abgleichKontakt, sidecars, doppelReparatur, doppelReparaturProbe, linksNachAussen, webOrdner, corsUrspruenge
        case leerlaufSekunden, verbindungenJeClient, verbindungenGesamt, einlesenNachRuheSekunden
        case tokenLaufzeitTage, umwandlungNachtfenster, umwandlungReihenfolge, anfragenJeSekunde, anfragenSpitze
        case umwandlungGleichzeitig, umwandlungenJeTag, sicherungTaeglich, sicherungOrdner, sicherungBehalten
        case einrichtungSuchorte, platzMindestensMb, aktualisierungKanal, aktualisierungKanalFingerabdruck, aktualisierungKanalCA
        case auditTage, auditMegabyte, fortschrittSichernSekunden
        case untertitelAutomatisch, untertitelJeTag, untertitelSprachen
    }

    func pruefen() throws {
        guard (1...65535).contains(port) else { throw KonfigurationsFehler.wert("port", "\(port)") }
        guard (16...65536).contains(blockKiB) else { throw KonfigurationsFehler.wert("blockKiB", "\(blockKiB)") }
        guard (1...1024).contains(vorauslesenMiB) else { throw KonfigurationsFehler.wert("vorauslesenMiB", "\(vorauslesenMiB)") }
        if (zertifikat == nil) != (schluessel == nil) {
            throw KonfigurationsFehler.wert("zertifikat/schluessel", "nur beide zusammen")
        }
        guard leerlaufSekunden >= 0 else { throw KonfigurationsFehler.wert("leerlaufSekunden", "\(leerlaufSekunden)") }
        guard verbindungenJeClient >= 1 else { throw KonfigurationsFehler.wert("verbindungenJeClient", "\(verbindungenJeClient)") }
        guard verbindungenGesamt >= verbindungenJeClient else { throw KonfigurationsFehler.wert("verbindungenGesamt", "\(verbindungenGesamt)") }
        if let t = tokenLaufzeitTage, t < 1 || t > 3650 { throw KonfigurationsFehler.wert("tokenLaufzeitTage", "\(t)") }
        if let f = umwandlungNachtfenster, Nachtfenster(f) == nil { throw KonfigurationsFehler.wert("umwandlungNachtfenster", f) }
        guard Einstellungen.reihenfolgen.contains(umwandlungReihenfolge) else {
            throw KonfigurationsFehler.wert("umwandlungReihenfolge", umwandlungReihenfolge)
        }
        if let g = umwandlungGleichzeitig, !(1...Einstellungen.gleichzeitigHoechstens).contains(g) {
            throw KonfigurationsFehler.wert("umwandlungGleichzeitig", "\(g)")
        }
        if let t = umwandlungenJeTag, !(1...Einstellungen.jeTagHoechstens).contains(t) { throw KonfigurationsFehler.wert("umwandlungenJeTag", "\(t)") }
        if let z = sicherungTaeglich, Einstellungen.uhrzeitMinute(z) == nil { throw KonfigurationsFehler.wert("sicherungTaeglich", z) }
        guard (1...Einstellungen.jeTagHoechstens).contains(untertitelJeTag) else { throw KonfigurationsFehler.wert("untertitelJeTag", "\(untertitelJeTag)") }
        if let s = untertitelSprachen.first(where: { Sprachcode.normalisiere($0) == nil }) { throw KonfigurationsFehler.wert("untertitelSprachen", "\"\(s)\"") }
        guard (0...1_000_000).contains(platzMindestensMb) else { throw KonfigurationsFehler.wert("platzMindestensMb", "\(platzMindestensMb)") }
        if !aktualisierungKanal.isEmpty, Abruf.zerlegen(aktualisierungKanal) == nil {
            throw KonfigurationsFehler.wert("aktualisierungKanal", aktualisierungKanal)
        }
        if !aktualisierungKanalFingerabdruck.isEmpty, !Kanalvertrauen.gueltigerFingerabdruck(aktualisierungKanalFingerabdruck) {
            throw KonfigurationsFehler.wert("aktualisierungKanalFingerabdruck", aktualisierungKanalFingerabdruck)
        }
        if !aktualisierungKanalCA.isEmpty, !aktualisierungKanalCA.hasPrefix("/") {
            throw KonfigurationsFehler.wert("aktualisierungKanalCA", aktualisierungKanalCA)
        }
        guard (0...3650).contains(auditTage) else { throw KonfigurationsFehler.wert("auditTage", "\(auditTage)") }
        guard (0...10_000).contains(auditMegabyte) else { throw KonfigurationsFehler.wert("auditMegabyte", "\(auditMegabyte)") }
        guard (0...3600).contains(fortschrittSichernSekunden) else { throw KonfigurationsFehler.wert("fortschrittSichernSekunden", "\(fortschrittSichernSekunden)") }
        guard (1...365).contains(sicherungBehalten) else { throw KonfigurationsFehler.wert("sicherungBehalten", "\(sicherungBehalten)") }
        guard anfragenJeSekunde >= 0 else { throw KonfigurationsFehler.wert("anfragenJeSekunde", "\(anfragenJeSekunde)") }
        guard anfragenSpitze >= 1 else { throw KonfigurationsFehler.wert("anfragenSpitze", "\(anfragenSpitze)") }
        guard einlesenNachRuheSekunden >= 0 else { throw KonfigurationsFehler.wert("einlesenNachRuheSekunden", "\(einlesenNachRuheSekunden)") }
        if let name, name.isEmpty || name.utf8.count > 64 { throw KonfigurationsFehler.wert("name", name) }
        if let bestandsliste, Posix.info(bestandsliste) == nil { throw KonfigurationsFehler.wert("bestandsliste", "\(bestandsliste) fehlt") }
        for q in quellen where Posix.info(q)?.istVerzeichnis != true {
            throw KonfigurationsFehler.wert("quellen", "\(q) ist kein Verzeichnis")
        }
    }
}

/// Nimmt jeden JSON-Wert an, nur um die Schluessel eines Objekts zu sehen.
struct Beliebig: Decodable { init(from decoder: Decoder) throws {} }

/// Alle Felder optional, damit die Datei nur setzt, was drinsteht.
struct Teilkonfiguration: Codable {
    var quellen: [String]?
    var adresse: String?
    var port: Int?
    var tls: Bool?
    var zertifikat: String?
    var schluessel: String?
    var blockKiB: Int?
    var vorauslesenMiB: Int?
    var einlesenAlleSekunden: Int?
    var logStufe: String?
    var name: String?
    var pairingOffen: Bool?
    var mcpKopplung: Bool?
    var bonjour: Bool?
    var bestandsliste: String?
    var abgleich: Bool?
    var tmdbSchluessel: String?
    var abgleichKontakt: String?
    var sidecars: Bool?
    var doppelReparatur: Bool?
    var doppelReparaturProbe: Bool?
    var linksNachAussen: Bool?
    var webOrdner: String?
    var corsUrspruenge: [String]?
    var leerlaufSekunden: Int?
    var verbindungenJeClient: Int?
    var verbindungenGesamt: Int?
    var einlesenNachRuheSekunden: Int?
    var tokenLaufzeitTage: Int?
    var umwandlungNachtfenster: String?
    var umwandlungReihenfolge: String?
    var umwandlungGleichzeitig: Int?
    /// Neuer Name (wie `umwandlung_je_tag` der API); `umwandlungenJeTag` bleibt gueltig.
    var umwandlungJeTag: Int?
    var umwandlungenJeTag: Int?
    var sicherungTaeglich: String?
    var sicherungOrdner: String?
    var sicherungBehalten: Int?
    var anfragenJeSekunde: Int?
    var anfragenSpitze: Int?
    var einrichtungSuchorte: [String]?
    var platzMindestensMb: Int?
    var aktualisierungKanal: String?
    var aktualisierungKanalFingerabdruck: String?
    var aktualisierungKanalCA: String?
    var auditTage: Int?
    var auditMegabyte: Int?
    var fortschrittSichernSekunden: Int?
    var untertitelAutomatisch: Bool?
    var untertitelJeTag: Int?
    var untertitelSprachen: [String]?

    func anwenden(auf k: inout Konfiguration) {
        if let untertitelAutomatisch { k.untertitelAutomatisch = untertitelAutomatisch }
        if let untertitelJeTag { k.untertitelJeTag = untertitelJeTag }
        if let untertitelSprachen { k.untertitelSprachen = untertitelSprachen }
        if let auditTage { k.auditTage = auditTage }
        if let auditMegabyte { k.auditMegabyte = auditMegabyte }
        if let fortschrittSichernSekunden { k.fortschrittSichernSekunden = fortschrittSichernSekunden }
        if let einrichtungSuchorte { k.einrichtungSuchorte = einrichtungSuchorte }
        if let platzMindestensMb { k.platzMindestensMb = platzMindestensMb }
        if let aktualisierungKanal { k.aktualisierungKanal = aktualisierungKanal.ohneRand(" ") }
        if let aktualisierungKanalFingerabdruck { k.aktualisierungKanalFingerabdruck = aktualisierungKanalFingerabdruck.ohneRand(" ") }
        if let aktualisierungKanalCA { k.aktualisierungKanalCA = aktualisierungKanalCA.ohneRand(" ") }
        if let quellen { k.quellen = quellen }
        if let adresse { k.adresse = adresse }
        if let port { k.port = port }
        if let tls { k.tls = tls }
        if let zertifikat { k.zertifikat = zertifikat }
        if let schluessel { k.schluessel = schluessel }
        if let blockKiB { k.blockKiB = blockKiB }
        if let vorauslesenMiB { k.vorauslesenMiB = vorauslesenMiB }
        if let einlesenAlleSekunden { k.einlesenAlleSekunden = einlesenAlleSekunden }
        if let logStufe { k.logStufe = logStufe }
        if let name { k.name = name }
        if let pairingOffen { k.pairingOffen = pairingOffen }
        if let mcpKopplung { k.mcpKopplung = mcpKopplung }
        if let bonjour { k.bonjour = bonjour }
        if let bestandsliste { k.bestandsliste = bestandsliste }
        if let abgleich { k.abgleich = abgleich }
        if let tmdbSchluessel { k.tmdbSchluessel = tmdbSchluessel }
        if let abgleichKontakt { k.abgleichKontakt = abgleichKontakt }
        if let sidecars { k.sidecars = sidecars }
        if let doppelReparatur { k.doppelReparatur = doppelReparatur }
        if let doppelReparaturProbe { k.doppelReparaturProbe = doppelReparaturProbe }
        if let linksNachAussen { k.linksNachAussen = linksNachAussen }
        if let webOrdner { k.webOrdner = webOrdner }
        if let corsUrspruenge { k.corsUrspruenge = corsUrspruenge }
        if let leerlaufSekunden { k.leerlaufSekunden = leerlaufSekunden }
        if let verbindungenJeClient { k.verbindungenJeClient = verbindungenJeClient }
        if let verbindungenGesamt { k.verbindungenGesamt = verbindungenGesamt }
        if let einlesenNachRuheSekunden { k.einlesenNachRuheSekunden = einlesenNachRuheSekunden }
        if let tokenLaufzeitTage { k.tokenLaufzeitTage = tokenLaufzeitTage }
        if let umwandlungNachtfenster { k.umwandlungNachtfenster = umwandlungNachtfenster }
        if let umwandlungReihenfolge { k.umwandlungReihenfolge = umwandlungReihenfolge }
        if let umwandlungGleichzeitig { k.umwandlungGleichzeitig = umwandlungGleichzeitig }
        if let t = umwandlungJeTag ?? umwandlungenJeTag { k.umwandlungenJeTag = t }
        if let sicherungTaeglich { k.sicherungTaeglich = sicherungTaeglich }
        if let sicherungOrdner { k.sicherungOrdner = sicherungOrdner }
        if let sicherungBehalten { k.sicherungBehalten = sicherungBehalten }
        if let anfragenJeSekunde { k.anfragenJeSekunde = anfragenJeSekunde }
        if let anfragenSpitze { k.anfragenSpitze = anfragenSpitze }
    }

    /// Ausdruecklich gesetzt, sonst die erste `bestand.csv` in einer Quelle oder deren Elternordner.
    static func bestandsliste(_ k: Konfiguration) -> String? {
        if let b = k.bestandsliste { return b }
        for q in k.quellen {
            let eltern = q.split(separator: "/").dropLast().joined(separator: "/")
            for p in [q + "/bestand.csv", "/" + eltern + "/bestand.csv"] where Posix.info(p)?.istVerzeichnis == false { return p }
        }
        return nil
    }
}

enum KonfigurationsFehler: Error, CustomStringConvertible {
    case ungueltig(String, String)
    case wert(String, String)
    var description: String {
        switch self {
        case let .ungueltig(p, g): "Konfiguration \(p): \(g)"
        case let .wert(f, w): "Konfiguration: \(f) = \(w) ist ungueltig"
        }
    }
}
