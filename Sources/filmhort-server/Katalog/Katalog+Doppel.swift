import FilmhortProtokoll

/// Hardlinks und Symlinks auf dieselbe Datei (gleiches `dev:ino`, Spalte `knoten`): eine Datei mit
/// mehreren Speicherorten statt zwei Titeln (docs/offen.md, Nachtrag e). Am Pi liegt jedes DVD-Abbild
/// im Archiv und als Link in der Mediathek. Die Hauptdatei traegt Fassungen und Technik; die
/// anderen zeigen mit `doppel_von` auf sie und erscheinen als weitere `speicherorte`.
extension Katalog {
    /// Vor dem Loeschen nicht gesehener Dateien: Fassungen einer Datei, die wegfaellt, deren Doppel aber
    /// bleibt, an das Doppel haengen. Titel, Identitaet und Fortschritt bleiben so erhalten. Ein Doppel hat dieselbe
    /// Groesse und Zeit (ein Hardlink ist dieselbe Datei): eine gleiche Nummer allein reicht nicht, weil das
    /// Dateisystem die Inode-Nummer einer geloeschten Datei neu vergibt (Server-Sitzung 56: am Pi bekam ein neues
    /// Blu-ray-Abbild von 48 GB so die vier Folgen einer geloeschten DVD-ISO von 8,1 GB).
    func doppelUmziehen(lauf: Int64, quelle: String?) throws {
        // Ziel nur eine Mediendatei (Auftrag 52 Punkt 4): eine Pruefsummen- oder Textdatei ist nie Doppel eines Videos,
        // auch nicht bei gleicher Nummer, Groesse und Zeit (am Pi trug `….mkv.sha256` sieben Folgen einer DVD-ISO)
        // Dazu (Server-Sitzung 79, Linux-Befund auf ext4): gleiche Medienart (Video oder Abbild; am Pi heisst der Link auf
        // ein `.img` im Archiv `.iso`), und ist die Kopfsumme der alten Datei
        // bekannt, muss die neue dieselbe haben. ext4 vergibt die Inode einer eben geloeschten Datei sofort neu; eine neue
        // Datei gleicher Groesse in derselben Sekunde (`b.iso` weg, `c.mp4` neu) war sonst ein "Doppel".
        // Dazu (Server-Sitzung 80): die Kopfsumme fehlt bei frischen Dateien (sie kommt erst im Hintergrund). Ein Hardlink
        // war schon da, als die alte Datei zuletzt gesehen wurde: `erstmals` der neuen Zeile hoechstens `gesehen` der
        // alten (NULL: Zeile von vor der Spalte, wie bisher). Eine Datei, die erst danach auftaucht, ist kein Doppel,
        // sondern hoechstens ein Umzug (`umzuegeSuchen`, ueber Kopfsumme oder Namen).
        let s = try db.anweisung("""
            SELECT a.id, b.id, b.pfad, a.pfad, a.kopf, b.quelle FROM datei a JOIN datei b ON b.knoten = a.knoten AND b.id <> a.id
                AND b.gesehen = ? AND b.groesse = a.groesse AND b.geaendert = a.geaendert
                AND (b.erstmals IS NULL OR b.erstmals <= a.gesehen)
            WHERE a.gesehen <> ? AND a.knoten IS NOT NULL AND a.knoten <> '' \(quelle == nil ? "" : "AND a.quelle = ?")
            ORDER BY a.id, b.id
            """)
        s.binde(1, lauf); s.binde(2, lauf)
        if let quelle { s.binde(3, quelle) }
        var paare: [(Int64, Int64)] = []
        while try s.zeile() {
            let neuPfad = s.text(2), altPfad = s.text(3)
            guard Self.istMedium(neuPfad), paare.last?.0 != s.zahl(0), Medienart.art(neuPfad) == Medienart.art(altPfad) else { continue }
            if let kopf = s.textOderNil(4), !kopf.isEmpty, Self.kopfsumme(s.text(5) + "/" + neuPfad) != kopf {
                logger.info("Datei \(s.zahl(0)) weg, \(s.zahl(1)) hat dieselbe Inode-Nummer, aber anderen Inhalt: kein Doppel")
                continue
            }
            paare.append((s.zahl(0), s.zahl(1)))
        }
        let u = try db.anweisung("UPDATE fassung SET ort = ? WHERE ort = ?")
        let t = try db.anweisung("UPDATE datei SET technik_stand = (SELECT technik_stand FROM datei WHERE id = ?), doppel_von = NULL WHERE id = ?")
        for (alt, neu) in paare {
            u.zuruecksetzen(); u.binde(1, neu); u.binde(2, alt); try u.fertig()
            guard db.geaenderteZeilen > 0 else { continue }
            t.zuruecksetzen(); t.binde(1, alt); t.binde(2, neu); try t.fertig()
            logger.info("Datei \(alt) weg, Fassungen ziehen zum Doppel \(neu)")
        }
    }

    /// Je `knoten` (und Groesse) eine Hauptdatei, die anderen zeigen auf sie. Hauptdatei ist die, deren Titel am
    /// weitesten zugeordnet ist (bestaetigt vor vorschlag vor offen), dann die mit Fortschritt, dann
    /// die aeltere. Die Fassungen der anderen fallen weg (der Aufrufer raeumt leere Titel ab).
    /// Liefert die Zahl der Dateien, die in diesem Lauf neu zum Doppel wurden.
    func doppelZusammenlegen() throws -> Int {
        let s = try db.anweisung("""
            SELECT d.id, d.knoten, d.doppel_von, t.identitaet, (SELECT count(*) FROM fortschritt p WHERE p.titel = t.id), d.groesse, d.pfad,
                   d.gesehen, d.erstmals
            FROM datei d LEFT JOIN fassung f ON f.ort = d.id LEFT JOIN titel t ON t.id = f.titel
            WHERE d.knoten IN (SELECT knoten FROM datei WHERE knoten IS NOT NULL AND knoten <> '' GROUP BY knoten, groesse HAVING count(*) > 1)
               OR d.doppel_von IS NOT NULL
            ORDER BY d.id
            """)
        struct Kandidat {
            var id: Int64; var knoten: String; var doppelVon: Int64?; var gesehen: Int64; var erstmals: Int64?
            var rang = 0; var fortschritt = false
        }
        var je: [Int64: Kandidat] = [:]
        while try s.zeile() {
            let id = s.zahl(0)
            // Gruppe = Knoten und Groesse: Hardlinks und Links haben immer dieselbe Groesse; eine gleiche Nummer bei anderer
            // Groesse ist eine neu vergebene Inode-Nummer (etwa die Zeile einer fehlenden Datei, die wegen ihrer Sidecar bleibt)
            // Datei ohne Medienendung: keine Gruppe (Auftrag 52 Punkt 4). Sonst wuerde ein aelterer Hardlink `x.txt` Hauptdatei
            // und das Video daneben ein Doppel, dessen Technik nie gelesen wird.
            let knoten = Self.istMedium(s.text(6)) ? s.textOderNil(1).map { $0.isEmpty ? "" : $0 + "|" + String(s.zahl(5)) } ?? "" : ""
            var k = je[id] ?? Kandidat(id: id, knoten: knoten, doppelVon: s.zahlOderNil(2), gesehen: s.zahl(7), erstmals: s.zahlOderNil(8))
            if let j = s.textOderNil(3), let i = try? Self.ausJSON(Identitaet.self, j) {
                k.rang = max(k.rang, i.status == .bestaetigt ? 3 : i.status == .vorschlag ? 2 : 1)
            }
            k.fortschritt = k.fortschritt || s.zahl(4) > 0
            je[id] = k
        }
        var gruppen: [String: [Kandidat]] = [:]
        for k in je.values { gruppen[k.knoten, default: []].append(k) }
        let setzen = try db.anweisung("UPDATE datei SET doppel_von = ? WHERE id = ?")
        var neu = 0
        for (knoten, alle) in gruppen {
            // Nur Dateien, die gleichzeitig da waren (Server-Sitzung 80, Linux-Befund auf ext4): die Nummer einer Zeile, die
            // im letzten Lauf ihrer Quelle nicht gesehen wurde (Einlesen nur einer anderen Quelle), ist alt; ext4 kann sie
            // inzwischen an eine neue Datei vergeben haben. Gruppe sind die zuletzt gesehenen Zeilen und die, die zuletzt
            // gesehen wurden, als eine davon schon da war (`erstmals`; NULL bei Zeilen von vor der Spalte: wie bisher).
            let juengst = alle.map(\.gesehen).max() ?? 0
            let seit = alle.filter { $0.gesehen == juengst }.map { $0.erstmals ?? Int64.min }.min() ?? Int64.min
            let g = alle.filter { $0.gesehen == juengst || $0.gesehen >= seit }
            for k in alle where k.gesehen < seit && k.doppelVon != nil {
                try db.ausfuehren("UPDATE datei SET doppel_von = NULL, technik_stand = NULL WHERE id = \(k.id)")
            }
            // Allein (das Doppel ist weg): wieder Hauptdatei, Technik neu lesen
            if g.count == 1 || knoten.isEmpty {
                for k in g where k.doppelVon != nil {
                    try db.ausfuehren("UPDATE datei SET doppel_von = NULL, technik_stand = NULL WHERE id = \(k.id)")
                }
                continue
            }
            // Eine bestehende Hauptdatei bleibt es, solange sie Fassungen hat
            let haupt = g.max { a, b in
                func wert(_ k: Kandidat) -> (Int, Int, Int, Int64) { (k.doppelVon == nil && k.rang > 0 ? 1 : 0, k.rang, k.fortschritt ? 1 : 0, -k.id) }
                return wert(a) < wert(b)
            }!
            for k in g {
                let ziel: Int64? = k.id == haupt.id ? nil : haupt.id
                guard k.doppelVon != ziel else { continue }
                if ziel != nil && k.doppelVon == nil { neu += 1 }
                setzen.zuruecksetzen()
                setzen.binde(1, ziel)
                setzen.binde(2, k.id)
                try setzen.fertig()
            }
        }
        if neu > 0 { logger.notice("\(neu) Dateien sind Hardlinks oder Links auf eine andere und werden als ihr Speicherort gefuehrt") }
        return neu
    }

    /// Video oder Abbild nach der Endung (wie `technikOffen`); nur solche Dateien tragen Fassungen.
    static func istMedium(_ pfad: String) -> Bool {
        ["video", "abbild"].contains(Medienart.art(pfad)) && !pfad.hasSuffix(".teil")
    }

    // MARK: Reparatur falscher Doppel (Server-Sitzung 57; vorbereitet, Standard aus)
    //
    // Vor d17988e machte eine neu vergebene Inode-Nummer eine fremde Datei zum "Doppel" einer fehlenden: die Fassungen
    // der fehlenden Datei haengen seitdem an der fremden (am Pi: vier Folgen einer DVD-ISO an einem Blu-ray-Abbild,
    // vier weitere an einer Textdatei), die Titel gelten als verfuegbar und lassen sich nicht abspielen. Die Reparatur
    // haengt sie zurueck an die fehlende Datei: die Titel bleiben mit Fortschritt und Merkliste, `verfuegbar: false`,
    // `abbild_fehlt`, und lassen sich wie jede fehlende Datei ueber `aufraeumen` entfernen. Sie laeuft einmal
    // (`meta` `doppel_reparatur`), nur mit `doppelReparatur: true` in der Konfiguration.

    static let doppelReparaturMeta = "doppel_reparatur"
    static let doppelReparaturStand = "1"

    /// Fassungen an einer fremden Datei und wohin sie gehoeren.
    struct FalschesDoppel: Sendable, Equatable {
        /// Die fremde Datei, an der die Fassungen haengen
        var datei: Int64
        var quelle: String, pfad: String
        var titel: [Int64]
        /// `keine_medienendung`, `andere_art` (Abbild gegen Video) oder `sidecar_andere_groesse`
        var grund: String
        /// Die fehlende Datei: Quelle, Pfad und Groesse aus ihrer Sidecar
        var zielQuelle: String, zielPfad: String, zielGroesse: Int64
        /// Die Sidecar der fehlenden Datei liegt neben der fremden (keine am alten Ort): sie zieht an den Zielpfad
        /// und haelt dort die fehlende Datei fest.
        var anker = false
        /// Playlist je Titel aus der Sidecar der fehlenden Datei: an der fremden Datei hat das Lesen der Technik die
        /// Playlists inzwischen umgestellt (am Pi stand bei den DVD-Folgen `00804.mpls` des Blu-ray-Abbilds)
        var playlists: [Int64: String] = [:]
    }

    private static func klasse(_ art: String) -> String {
        Medienart.abbild.contains(art) || art == DateiArt.bdmvOrdner.rawValue || art == DateiArt.videoTsOrdner.rawValue ? "abbild" : "video"
    }

    /// Ohne Sperre, liest Sidecars. Falsch ist ein Doppel, wenn die Datei keine Medienendung hat, wenn die Fassung
    /// eine andere Art hat als die Datei (Abbild gegen Video), oder wenn die verwaiste Sidecar einer fehlenden Datei
    /// anderer Groesse genau diese Titel nennt. Ein Ziel gibt es nur mit Sidecar: die verwaiste am alten Ort, sonst
    /// die neben der fremden Datei, wenn sie eine andere Groesse und einen anderen Pfad nennt. Ohne Ziel bleibt
    /// alles, wie es ist (Warnung im Log).
    func falscheDoppelSuchen(_ verwaist: [(Quelle, [String])]) throws -> [FalschesDoppel] {
        struct Gruppe { var id: Int64; var quelle: String; var pfad: String; var groesse: Int64; var titel: [Int64] = []; var arten: Set<String> = [] }
        let gruppen = try db.mitSperre { () throws -> [Gruppe] in
            let s = try db.anweisung("""
                SELECT d.id, d.quelle, d.pfad, d.groesse, f.titel, f.art, d.fehlt, f.rolle FROM fassung f JOIN datei d ON d.id = f.ort
                ORDER BY d.id, f.id
                """)
            var r: [Gruppe] = []
            var orte: [Int64: Set<Int64>] = [:]
            while try s.zeile() {
                orte[s.zahl(4), default: []].insert(s.zahl(0))
                guard s.zahlOderNil(6) == nil, s.text(7) == DateiRolle.original.rawValue else { continue }
                if r.last?.id != s.zahl(0) { r.append(Gruppe(id: s.zahl(0), quelle: s.text(1), pfad: s.text(2), groesse: s.zahl(3))) }
                if !r[r.count - 1].titel.contains(s.zahl(4)) { r[r.count - 1].titel.append(s.zahl(4)) }
                r[r.count - 1].arten.insert(s.text(5))
            }
            // Nur Titel, die allein an dieser Datei haengen: hat ein Titel noch eine Fassung an der fehlenden Datei
            // (gleicher Film neu abgelegt und zusammengefuehrt), ist die vorhandene Datei kein falsches Doppel
            return r.filter { g in g.titel.allSatisfy { orte[$0] == [g.id] } }
        }
        guard !gruppen.isEmpty else { return [] }
        // Verwaiste Sidecars: welche fehlende Datei nennt welche Titel
        struct Waise { var quelle: String; var pfad: String; var groesse: Int64; var titel: Set<String>; var playlists: [Int64: String] }
        func playlists(_ sc: SidecarJeDatei) -> [Int64: String] {
            var r: [Int64: String] = [:]
            for t in sc.titel { if let n = Zugang.nummer(t.titelId, praefix: "tit-") { r[n] = t.playlist ?? "" } }
            return r
        }
        var waisen: [Waise] = []
        for (q, pfade) in verwaist {
            for p in pfade {
                let voll = q.pfad + "/" + p
                guard Posix.info(voll) == nil, let sc = try? SidecarJeDatei.lesen(zu: voll), sc.datei.groesse > 0, !sc.titel.isEmpty else { continue }
                waisen.append(Waise(quelle: q.pfad, pfad: p, groesse: sc.datei.groesse, titel: Set(sc.titel.map(\.titelId)), playlists: playlists(sc)))
            }
        }
        var r: [FalschesDoppel] = []
        for g in gruppen {
            let kennungen = Set(g.titel.map(Self.titelKennung))
            let dateiKlasse = Medienart.art(g.pfad)
            var grund: String?
            if !["video", "abbild"].contains(dateiKlasse) { grund = "keine_medienendung" }
            else if g.arten.contains(where: { Self.klasse($0) != dateiKlasse }) { grund = "andere_art" }
            let treffer = waisen.filter { $0.groesse != g.groesse && kennungen.isSubset(of: $0.titel) && !($0.quelle == g.quelle && $0.pfad == g.pfad) }
            if let w = treffer.first, treffer.count == 1 {
                r.append(FalschesDoppel(datei: g.id, quelle: g.quelle, pfad: g.pfad, titel: g.titel, grund: grund ?? "sidecar_andere_groesse",
                                        zielQuelle: w.quelle, zielPfad: w.pfad, zielGroesse: w.groesse, playlists: w.playlists))
                continue
            }
            guard let grund else { continue }
            // Keine verwaiste Sidecar: die neben der fremden Datei beschreibt die fehlende (andere Groesse, anderer Pfad)
            let voll = g.quelle + "/" + g.pfad
            if treffer.isEmpty, let sc = try? SidecarJeDatei.lesen(zu: voll), sc.datei.groesse > 0, sc.datei.groesse != g.groesse,
               kennungen.isSubset(of: Set(sc.titel.map(\.titelId))),
               let alt = sc.datei.pfade.first(where: { $0 != g.pfad }), let name = alt.split(separator: "/").last.map(String.init) {
                let ordner = g.pfad.split(separator: "/").dropLast().joined(separator: "/")
                let ziel = ordner.isEmpty ? name : ordner + "/" + name
                if ziel != g.pfad, Posix.info(g.quelle + "/" + ziel) == nil, Posix.info(SidecarJeDatei.pfad(zu: g.quelle + "/" + ziel)) == nil {
                    r.append(FalschesDoppel(datei: g.id, quelle: g.quelle, pfad: g.pfad, titel: g.titel, grund: grund,
                                            zielQuelle: g.quelle, zielPfad: ziel, zielGroesse: sc.datei.groesse, anker: true, playlists: playlists(sc)))
                    continue
                }
            }
            logger.warning("\(g.pfad): Fassungen von \(g.titel.map(Self.titelKennung).joined(separator: ", ")) haengen an einer fremden Datei (\(grund)), ohne Sidecar der fehlenden Datei bleibt es dabei")
        }
        return r
    }

    /// Unter Sperre: welche dieser Titel (Kennungen) eine Fassung an einer fehlenden Datei haben, deren Groesse nicht
    /// `groesse` ist.
    func titelAnFehlenderDatei(_ kennungen: [String], andereGroesseAls groesse: UInt64) throws -> [String] {
        let s = try db.anweisung("""
            SELECT 1 FROM fassung f JOIN datei d ON d.id = f.ort WHERE f.titel = ? AND d.fehlt IS NOT NULL AND d.groesse <> ? LIMIT 1
            """)
        return try kennungen.filter { k in
            guard let n = Zugang.nummer(k, praefix: "tit-") else { return false }
            s.zuruecksetzen(); s.binde(1, n); s.binde(2, Int64(groesse))
            return try s.zeile()
        }
    }

    /// Trockenlauf (`doppelReparaturProbe`): je Fund eine Zeile, was die Reparatur taete; aendert nichts.
    func falscheDoppelProbe(_ r: [FalschesDoppel]) {
        for f in r {
            let kennungen = f.titel.map(Self.titelKennung).sorted()
            var sidecar = "keine Sidecar daneben"
            if let sc = try? SidecarJeDatei.lesen(zu: f.quelle + "/" + f.pfad) {
                let nennt = sc.titel.contains { kennungen.contains($0.titelId) }
                sidecar = f.anker ? "ihre Sidecar (\(sc.datei.groesse) Bytes) zoege als Anker an \(f.zielPfad)"
                    : nennt ? "ihre Sidecar (\(sc.datei.groesse) Bytes) nennt die Titel und kaeme nach \(Self.verwaistOrdner)/"
                    : "ihre Sidecar nennt andere Titel und bleibt"
                if f.anker && !sidecarsAn { sidecar += " (Sidecars aus: diese Datei bliebe, wie sie ist)" }
                else if nennt && !f.anker && !sidecarsAn { sidecar += " (Sidecars aus: bliebe liegen)" }
            }
            logger.notice("Probe Reparatur: \(f.pfad): \(kennungen.joined(separator: ", ")) (\(f.grund)) gingen zurueck an die fehlende \((quelleName(f.zielQuelle) ?? f.zielQuelle) + "/" + f.zielPfad) (\(f.zielGroesse) Bytes); \(sidecar)")
        }
        logger.notice("Probe Reparatur: \(r.count) fremde Dateien, \(r.reduce(0) { $0 + $1.titel.count }) Titel; nichts geaendert (doppelReparaturProbe)")
    }

    /// Ohne Sperre, vor der Transaktion: die Sidecar neben der fremden Datei an den Zielpfad ziehen (`anker`). Gelingt
    /// das nicht (Quelle nur lesbar, Sidecars aus), faellt die Reparatur dieser Datei aus.
    func falscheDoppelVorbereiten(_ r: [FalschesDoppel]) -> [FalschesDoppel] {
        r.filter { f in
            guard f.anker else { return true }
            guard sidecarsAn, (try? Posix.umbenennen(SidecarJeDatei.pfad(zu: f.quelle + "/" + f.pfad),
                                                     SidecarJeDatei.pfad(zu: f.zielQuelle + "/" + f.zielPfad))) != nil else {
                logger.warning("\(f.pfad): Sidecar laesst sich nicht an \(f.zielPfad) legen, Fassungen bleiben an der fremden Datei")
                return false
            }
            return true
        }
    }

    /// Ohne Sperre, in der Transaktion des Einlesens (nach den gefundenen Dateien, vor dem Loeschen): Zeile der
    /// fehlenden Datei suchen oder anlegen (`fehlt`), Fassungen dorthin; hat sie schon eine Fassung derselben
    /// Playlist, faellt die an der fremden Datei weg. Die fremde Datei wird neu gelesen. Liefert die Zahl reparierter
    /// Dateien.
    func falscheDoppelAnwenden(_ reparaturen: [FalschesDoppel], lauf: Int64) throws -> Int {
        guard !reparaturen.isEmpty else { return 0 }
        let jetzt = Posix.jetzt
        let suche = try db.anweisung("SELECT id FROM datei WHERE quelle = ? AND pfad = ?")
        let neu = try db.anweisung("INSERT INTO datei (quelle, pfad, groesse, geaendert, gesehen, fehlt) VALUES (?, ?, ?, 0, ?, ?)")
        let halten = try db.anweisung("UPDATE datei SET gesehen = ?, fehlt = coalesce(fehlt, ?), doppel_von = NULL WHERE id = ?")
        let doppelt = try db.anweisung("DELETE FROM fassung WHERE ort = ?1 AND playlist IN (SELECT playlist FROM fassung WHERE ort = ?2)")
        let ziehen = try db.anweisung("UPDATE fassung SET ort = ?2 WHERE ort = ?1")
        let fremd = try db.anweisung("UPDATE datei SET technik_stand = NULL WHERE id = ?")
        let amZiel = try db.anweisung("SELECT id, titel FROM fassung WHERE ort = ? ORDER BY id")
        let setzen = try db.anweisung("UPDATE fassung SET playlist = ? WHERE id = ?")
        var n = 0
        for f in reparaturen {
            suche.zuruecksetzen(); suche.binde(1, f.zielQuelle); suche.binde(2, f.zielPfad)
            var ziel: Int64
            if try suche.zeile() {
                ziel = suche.zahl(0)
                guard ziel != f.datei else { continue }
                halten.zuruecksetzen(); halten.binde(1, lauf); halten.binde(2, jetzt); halten.binde(3, ziel); try halten.fertig()
            } else {
                neu.zuruecksetzen(); neu.binde(1, f.zielQuelle); neu.binde(2, f.zielPfad); neu.binde(3, f.zielGroesse); neu.binde(4, lauf); neu.binde(5, jetzt)
                try neu.fertig()
                suche.zuruecksetzen(); suche.binde(1, f.zielQuelle); suche.binde(2, f.zielPfad)
                guard try suche.zeile() else { continue }
                ziel = suche.zahl(0)
            }
            doppelt.zuruecksetzen(); doppelt.binde(1, f.datei); doppelt.binde(2, ziel); try doppelt.fertig()
            let gezogen = try db.texte("SELECT id FROM fassung WHERE ort = ?", String(f.datei)).compactMap { Int64($0) }
            ziehen.zuruecksetzen(); ziehen.binde(1, f.datei); ziehen.binde(2, ziel); try ziehen.fertig()
            try fremdeTechnikVergessen(fassungen: gezogen)
            // Playlists wie in der Sidecar der fehlenden Datei, wenn sie je Titel eindeutig sind (erst auf einen
            // Zwischenwert: `ort` und `playlist` sind zusammen eindeutig)
            var am: [(id: Int64, titel: Int64)] = []
            amZiel.zuruecksetzen(); amZiel.binde(1, ziel)
            while try amZiel.zeile() { am.append((amZiel.zahl(0), amZiel.zahl(1))) }
            let soll = am.compactMap { z in f.playlists[z.titel].map { (z.id, $0) } }
            if soll.count == am.count, Set(soll.map(\.1)).count == soll.count, Set(am.map(\.titel)).count == am.count {
                for (id, _) in soll { setzen.zuruecksetzen(); setzen.binde(1, "reparatur-\(id)"); setzen.binde(2, id); try setzen.fertig() }
                for (id, p) in soll { setzen.zuruecksetzen(); setzen.binde(1, p); setzen.binde(2, id); try setzen.fertig() }
            }
            fremd.zuruecksetzen(); fremd.binde(1, f.datei); try fremd.fertig()
            technikFehlversuch[f.datei] = nil   // auch wenn ihr Kopf zuletzt nicht lesbar war: jetzt ohne die fremden Playlists
            n += 1
        }
        return n
    }

    /// Technik und Laufzeit der Fassungen, die an einer fremden Datei hingen, stammen aus dieser (Lauf 60 am Pi: Fight
    /// Club mit 52 min und den Spuren einer Pacific-Folge, deshalb weiter `vorschlag_unpassend`; die Sidecar neben der
    /// fehlenden ISO bekam sie auch). Die fehlende Datei laesst sich nicht lesen: es bleiben Art und Container nach
    /// ihrer Endung (Lauf 61: die Art war noch die der fremden Datei, Sex and the City `mkv` an einer `.iso`), und die
    /// Laufzeit-Belege der Disc fallen weg. Kommt die Datei wieder, liest das Einlesen sie neu.
    /// Ohne Sperre, in der Transaktion des Aufrufers; liefert die Titel, an denen sich etwas geaendert hat.
    @discardableResult
    func fremdeTechnikVergessen(fassungen: [Int64]) throws -> Set<Int64> {
        let lesen = try db.anweisung("SELECT f.titel, f.art, f.technik, d.pfad FROM fassung f JOIN datei d ON d.id = f.ort WHERE f.id = ?")
        let schreiben = try db.anweisung("UPDATE fassung SET art = ?, technik = ? WHERE id = ?")
        var titel = Set<Int64>(), geaendert = Set<Int64>()
        for id in fassungen {
            lesen.zuruecksetzen(); lesen.binde(1, id)
            guard try lesen.zeile() else { continue }
            let n = lesen.zahl(0)
            titel.insert(n)
            let art = Technikleser.dateiArt(lesen.text(3))
            let leer = try Self.json(Technik(container: Technikleser.container(art)))
            guard art.rawValue != lesen.text(1) || leer != lesen.text(2) else { continue }
            schreiben.zuruecksetzen(); schreiben.binde(1, art.rawValue); schreiben.binde(2, leer); schreiben.binde(3, id); try schreiben.fertig()
            geaendert.insert(n)
        }
        let setzen = try db.anweisung("UPDATE titel SET identitaet = ?, version = version + 1, geaendert = ? WHERE id = ?")
        for n in titel {
            guard let (i, _, _) = try titelRoh(n) else { continue }
            var neu = i
            neu.belege.removeAll { $0.feld == .laufzeit && $0.quelle == .disc }
            guard neu != i || geaendert.contains(n) else { continue }
            setzen.zuruecksetzen(); setzen.binde(1, try Self.json(neu)); setzen.binde(2, Posix.jetzt); setzen.binde(3, n); try setzen.fertig()
            geaendert.insert(n)
        }
        return geaendert
    }

    static let doppelTechnikMeta = "doppel_reparatur_technik"
    /// Stand des Nachziehens: "1" Technik und Laufzeit (Server-Sitzung 66), "2" dazu die Art nach der Endung (67).
    static let doppelTechnikStand = "2"

    /// Einmal je Stand, wo die Reparatur schon mit einem aelteren Stand gelaufen ist (am Pi seit dem 16.11.2026): ihre
    /// Zeilen sind fehlende Dateien mit `geaendert = 0` (nur die Reparatur legt Zeilen so an). Nimmt die Sperre;
    /// liefert die Titel, an denen sich etwas geaendert hat.
    @discardableResult
    func fremdeTechnikNachziehen() throws -> Set<Int64> {
        let titel = try db.mitSperre { () throws -> Set<Int64> in
            let wert = { (k: String) throws -> String? in try self.db.texte("SELECT wert FROM meta WHERE schluessel = ?", k).first }
            guard try wert(Self.doppelReparaturMeta) != nil, try wert(Self.doppelTechnikMeta) != Self.doppelTechnikStand else { return [] }
            return try db.transaktion {
                let ids = try db.texte("SELECT f.id FROM fassung f JOIN datei d ON d.id = f.ort WHERE d.fehlt IS NOT NULL AND d.geaendert = ? ORDER BY f.id", "0")
                    .compactMap { Int64($0) }
                let titel = try fremdeTechnikVergessen(fassungen: ids)
                try db.ausfuehren("INSERT OR REPLACE INTO meta VALUES ('\(Self.doppelTechnikMeta)', '\(Self.doppelTechnikStand)')")
                return titel
            }
        }
        if !titel.isEmpty {
            logger.notice("Reparatur falscher Doppel: Art, Technik und Laufzeit der fremden Dateien bei \(titel.count) Titeln zurueckgesetzt (die Dateien fehlen)")
        }
        return titel
    }

    /// Nach dem Einlesen, ohne Sperre, vor dem Lesen der Technik: Log, Ereignisse; die Sidecar mit den fremden Titeln
    /// neben der fremden Datei kommt nach `.verwaist/` (geloescht wird nichts), damit sie dort niemand mehr uebernimmt.
    func falscheDoppelAbschliessen(_ reparaturen: [FalschesDoppel]) {
        for f in reparaturen {
            var sidecar = ""
            let neben = SidecarJeDatei.pfad(zu: f.quelle + "/" + f.pfad)
            let kennungen = Set(f.titel.map(Self.titelKennung))
            if sidecarsAn, !f.anker, let sc = try? SidecarJeDatei.lesen(zu: f.quelle + "/" + f.pfad),
               sc.titel.contains(where: { kennungen.contains($0.titelId) }) {
                let ablage = SidecarJeDatei.pfad(zu: f.quelle + "/" + Self.verwaistOrdner + "/" + f.pfad)
                if Posix.info(ablage) == nil, (try? Self.ordnerKette(f.quelle, Self.verwaistOrdner + "/" + f.pfad)) != nil,
                   (try? Posix.umbenennen(neben, ablage)) != nil {
                    sidecar = ", ihre Sidecar nach \(Self.verwaistOrdner)"
                }
            }
            logger.notice("\(f.pfad): Fassungen von \(kennungen.sorted().joined(separator: ", ")) hingen an dieser fremden Datei (\(f.grund)); zurueck an die fehlende \((quelleName(f.zielQuelle) ?? f.zielQuelle) + "/" + f.zielPfad), Titel nicht verfuegbar\(sidecar)")
            vergessen(titel: f.titel)
            for t in f.titel { ereignisse?.senden(.titelGeaendert, ["titel_id": .text(Self.titelKennung(t))]) }
        }
    }
}
