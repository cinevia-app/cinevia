import FilmhortProtokoll

#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif

// MARK: Umzug von Abbildern (Server-Sitzung 21, Auftrag 15 Schritt 1)
//
// Verschiebt oder benennt der Owner ein Abbild um, innerhalb einer Quelle oder in eine andere, erkennt
// das Einlesen es an Groesse und Kopfsumme (SHA-256 ueber Groesse, erstes und letztes MiB) und zieht die
// Zeile in `datei` an den neuen Pfad: Kennung, Fassungen, Titel, Fortschritt, Merkliste und umgewandelte
// Fassungen bleiben, die Sidecar zieht mit. Ohne das entstand am neuen Ort ein neuer Titel und der alte
// blieb `abbild_fehlt` (offen.md 65 (10)) oder verschwand samt Fortschritt.
//
// Hardlinks (gleiches `knoten`) bleiben wie bisher ein Titel (Katalog+Doppel): ein Umzug wird nur fuer eine
// Datei erkannt, deren alter Pfad weg ist; ein neuer Link auf eine noch vorhandene Datei ist kein Umzug.

extension Katalog {
    /// Je Ende gelesene Bytes fuer die Kopfsumme.
    static let kopfBytes = 1 << 20

    /// SHA-256 ueber die Groesse (dezimal, Zeilenende), das erste MiB und das letzte MiB (ohne Ueberlappung;
    /// kleine Dateien ganz). nil, wenn die Datei nicht lesbar ist.
    static func kopfsumme(_ pfad: String) -> String? {
        let fd = open(pfad, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0 else { return nil }
        let groesse = Int64(st.st_size)
        var h = SHA256()
        h.update(Array("\(groesse)\n".utf8))
        func teil(_ ab: Int64, _ n: Int) -> Bool {
            guard n > 0 else { return true }
            var puffer = [UInt8](repeating: 0, count: n)
            var gelesen = 0
            while gelesen < n {
                let r = puffer.withUnsafeMutableBytes { pread(fd, $0.baseAddress! + gelesen, n - gelesen, off_t(ab) + off_t(gelesen)) }
                if r <= 0 { return false }
                gelesen += r
            }
            h.update(puffer)
            return true
        }
        let vorn = Int(min(groesse, Int64(kopfBytes)))
        guard teil(0, vorn) else { return nil }
        let hintenAb = max(Int64(vorn), groesse - Int64(kopfBytes))
        guard teil(hintenAb, Int(groesse - hintenAb)) else { return nil }
        return hex(h.finalize()).lowercased()
    }

    /// Ein erkannter Umzug.
    struct Umzug: Sendable, Equatable {
        var datei: Int64
        var vonQuelle: String, vonPfad: String
        var nachQuelle: String, nachPfad: String
        var groesse: Int64, geaendert: Int64, knoten: String
        var kopf: String?
        /// `kopf` (Groesse und Kopfsumme) oder `name` (alte Zeile ohne Kopfsumme: Groesse und Dateiname)
        var ueber: String
        /// Nur die Sidecar zieht mit (die alte Zeile war ein Doppel: Hardlink, der auf eine andere Platte kopiert wurde)
        var nurSidecar = false
    }

    /// Vor dem Einlesen: neue Dateien (Video, Abbild), deren Groesse zu einer verschwundenen Datei mit
    /// Fassungen passt, bekommen ihre Kopfsumme; passt sie (oder bei alten Zeilen ohne Kopfsumme der
    /// Dateiname), ist es ein Umzug. Verschwunden heisst: die Quelle der alten Zeile ist erreichbar und
    /// der alte Pfad nicht mehr da, oder die Quelle der alten Zeile ist keine Quelle mehr (`quellen`). Jede alte Zeile hoechstens einmal; mehrdeutige Treffer zaehlen nicht.
    func umzuegeSuchen(_ gelesen: [(Quelle, [(pfad: String, info: Posix.Dateiinfo)]?)], quellen: [Quelle]? = nil) throws -> [Umzug] {
        struct Alt { var id: Int64; var quelle: String; var pfad: String; var kopf: String?; var doppelVon: Int64? }
        let neueDateien = gelesen.flatMap { q, dateien in (dateien ?? []).map { (q, $0) } }
            .filter { ["video", "abbild"].contains(Medienart.art($0.1.pfad)) && !$0.1.pfad.hasSuffix(".teil") }
        guard !neueDateien.isEmpty else { return [] }
        let (bekannt, alt) = try db.mitSperre { () throws -> (Set<String>, [Int64: [Alt]]) in
            var bekannt = Set<String>()
            let b = try db.anweisung("SELECT quelle, pfad FROM datei")
            while try b.zeile() { bekannt.insert(b.text(0) + "\u{0}" + b.text(1)) }
            // Je Groesse einer neuen Datei: Hauptdateien mit Fassungen, dazu Doppel (Kopfsumme der Hauptdatei)
            let groessen = Set(neueDateien.filter { !bekannt.contains($0.0.pfad + "\u{0}" + $0.1.pfad) }.map { Int64($0.1.info.groesse) })
            var alt: [Int64: [Alt]] = [:]
            let s = try db.anweisung("""
                SELECT d.id, d.quelle, d.pfad, coalesce(d.kopf, h.kopf), d.doppel_von FROM datei d
                LEFT JOIN datei h ON h.id = d.doppel_von
                WHERE d.groesse = ? AND (d.doppel_von IS NOT NULL OR EXISTS (SELECT 1 FROM fassung f WHERE f.ort = d.id))
                """)
            for g in groessen {
                s.zuruecksetzen(); s.binde(1, g)
                while try s.zeile() {
                    alt[g, default: []].append(Alt(id: s.zahl(0), quelle: s.text(1), pfad: s.text(2), kopf: s.textOderNil(3),
                                                   doppelVon: s.zahlOderNil(4)))
                }
            }
            return (bekannt, alt)
        }
        guard !alt.isEmpty else { return [] }
        var vergeben = Set<Int64>()
        var r: [Umzug] = []
        var erreichbar: [String: Bool] = [:]
        let konfiguriert = quellen.map { Set($0.map(\.pfad)) }
        func weg(_ a: Alt) -> Bool {
            // Die Quelle der alten Zeile gibt es nicht mehr (in der Konfiguration durch die neue Platte ersetzt): ihre
            // Zeilen fallen in diesem Lauf weg, die Datei ist also verschwunden (Server-Sitzung 62)
            if let konfiguriert, !konfiguriert.contains(a.quelle) { return true }
            let da = erreichbar[a.quelle] ?? (Posix.info(a.quelle)?.istVerzeichnis == true)
            erreichbar[a.quelle] = da
            return da && Posix.info(a.quelle + "/" + a.pfad, folgeLinks: false) == nil
        }
        for (q, d) in neueDateien where !bekannt.contains(q.pfad + "\u{0}" + d.pfad) {
            guard let kandidaten = alt[Int64(d.info.groesse)] else { continue }
            let verschwunden = kandidaten.filter { !vergeben.contains($0.id) && weg($0) }
            guard !verschwunden.isEmpty else { continue }
            let name = d.pfad.split(separator: "/").last.map(String.init) ?? d.pfad
            let kopf = Self.kopfsumme(q.pfad + "/" + d.pfad)
            var treffer = verschwunden.filter { $0.kopf != nil && $0.kopf == kopf }
            var ueber = "kopf"
            if treffer.isEmpty {
                treffer = verschwunden.filter { $0.kopf == nil && ($0.pfad.split(separator: "/").last.map(String.init) ?? $0.pfad) == name }
                ueber = "name"
            }
            // Hauptdatei vor Doppel; mehrere Hauptdateien gleichen Inhalts: nicht raten
            let haupt = treffer.filter { $0.doppelVon == nil }
            let wahl: Alt
            if haupt.count == 1 { wahl = haupt[0] } else if haupt.isEmpty, let erster = treffer.first { wahl = erster } else {
                if haupt.count > 1 {
                    logger.info("\(q.name)/\(d.pfad): \(haupt.count) verschwundene Dateien gleicher Groesse und Kopfsumme, kein Umzug")
                }
                continue
            }
            vergeben.insert(wahl.id)
            r.append(Umzug(datei: wahl.id, vonQuelle: wahl.quelle, vonPfad: wahl.pfad, nachQuelle: q.pfad, nachPfad: d.pfad,
                           groesse: Int64(d.info.groesse), geaendert: d.info.geaendert, knoten: d.info.knoten, kopf: kopf,
                           ueber: ueber, nurSidecar: wahl.doppelVon != nil))
        }
        return r
    }

    /// In der Transaktion des Einlesens: die alte Zeile an den neuen Pfad ziehen (vor der Schleife ueber
    /// die gefundenen Dateien, die sie dann als bekannt sieht). Stimmte die Technik zur alten Datei, gilt
    /// sie fuer die neue (gleicher Inhalt, nur die Zeit kann sich beim Kopieren aendern).
    func umzuegeAnwenden(_ umzuege: [Umzug]) throws {
        let u = try db.anweisung("""
            UPDATE datei SET quelle = ?1, pfad = ?2,
                technik_stand = CASE WHEN technik_stand = (groesse || '-' || geaendert) THEN (?3 || '-' || ?4) ELSE technik_stand END,
                groesse = ?3, geaendert = ?4, knoten = ?5, kopf = ?6, fehlt = NULL
            WHERE id = ?7
            """)
        for z in umzuege where !z.nurSidecar {
            u.zuruecksetzen()
            u.binde(1, z.nachQuelle); u.binde(2, z.nachPfad); u.binde(3, z.groesse); u.binde(4, z.geaendert)
            u.binde(5, z.knoten); u.binde(6, z.kopf); u.binde(7, z.datei)
            try u.fertig()
        }
    }

    /// Nach dem Einlesen, ohne Sperre: Sidecar mitnehmen, Log, Audit `datei_umgezogen`, Ereignis.
    /// Liegt am neuen Ort noch keine Sidecar, wird die alte dorthin verschoben; danach schreibt der Server
    /// sie fuer die Titel neu (Pfade). Bleibt am alten Ort eine (andere Platte, oder am neuen Ort lag schon
    /// eine), kommt sie nach `.verwaist/` der alten Quelle: geloescht wird nichts.
    func umzuegeAbschliessen(_ umzuege: [Umzug]) {
        for z in umzuege {
            let von = z.vonQuelle + "/" + z.vonPfad, nach = z.nachQuelle + "/" + z.nachPfad
            let alteSidecar = SidecarJeDatei.pfad(zu: von), neueSidecar = SidecarJeDatei.pfad(zu: nach)
            var sidecar = "keine Sidecar"
            if sidecarsAn, Posix.info(alteSidecar)?.istDatei == true {
                if Posix.info(neueSidecar) == nil, (try? Posix.umbenennen(alteSidecar, neueSidecar)) != nil {
                    sidecar = "Sidecar mitgenommen"
                } else if Posix.info(neueSidecar) == nil, let b = Posix.lesen(alteSidecar, hoechstens: 1 << 20),
                          (try? Posix.schreibeAtomar(neueSidecar, b, wie: nach)) != nil {
                    sidecar = "Sidecar kopiert"
                } else {
                    sidecar = "Sidecar am Ziel schon da"
                }
                if Posix.info(alteSidecar) != nil {
                    let ablage = SidecarJeDatei.pfad(zu: z.vonQuelle + "/" + Self.verwaistOrdner + "/" + z.vonPfad)
                    if Posix.info(ablage) == nil, (try? Self.ordnerKette(z.vonQuelle, Self.verwaistOrdner + "/" + z.vonPfad)) != nil,
                       (try? Posix.umbenennen(alteSidecar, ablage)) != nil {
                        sidecar += ", alte nach \(Self.verwaistOrdner)"
                    } else {
                        sidecar += ", alte bleibt liegen"
                    }
                }
            }
            if Posix.info(alteSidecar) == nil {
                db.mitSperre { verwaisteSidecars[z.vonQuelle] = verwaisteSidecars[z.vonQuelle]?.filter { $0 != z.vonPfad } }
            }
            let kurzVon = (quelleName(z.vonQuelle) ?? z.vonQuelle) + "/" + z.vonPfad
            let kurzNach = (quelleName(z.nachQuelle) ?? z.nachQuelle) + "/" + z.nachPfad
            let wie = z.ueber == "kopf" ? "Groesse und Kopfsumme" : "Groesse und Name"
            if z.nurSidecar {
                logger.notice("\(kurzVon) -> \(kurzNach): Link auf eine andere Platte kopiert (\(wie)), \(sidecar)")
                audit?.schreiben("datei_umgezogen", von: "server", ziel: nil, "\(kurzVon) -> \(kurzNach) (\(wie), Doppel, \(sidecar))")
                continue
            }
            let titel = (try? db.mitSperre { () throws -> [Int64] in
                var r: [Int64] = []
                let s = try db.anweisung("SELECT DISTINCT titel FROM fassung WHERE ort = ? ORDER BY titel")
                s.binde(1, z.datei)
                while try s.zeile() { r.append(s.zahl(0)) }
                return r
            }) ?? []
            for t in titel { sidecarsSchreiben(titel: t) }
            let kennungen = titel.map(Self.titelKennung).joined(separator: ",")
            logger.notice("\(kurzVon) -> \(kurzNach): umgezogen (\(wie)), Titel \(kennungen.isEmpty ? "-" : kennungen) bleiben, \(sidecar)")
            audit?.schreiben("datei_umgezogen", von: "server", ziel: kennungen.isEmpty ? Self.ortKennung(z.datei) : kennungen,
                             "\(kurzVon) -> \(kurzNach) (\(wie), \(sidecar))")
            for t in titel { ereignisse?.senden(.titelGeaendert, ["titel_id": .text(Self.titelKennung(t))]) }
        }
    }

    /// Name der Quelle zu einem Pfad (fuer Log und Audit).
    func quelleName(_ pfad: String) -> String? { db.mitSperre { quellen.first { $0.pfad == pfad }?.name } }

    /// Nach dem Lesen der Technik: Kopfsummen fuer Dateien, die noch keine haben (neu, geaendert, oder aus
    /// der Zeit vor Server-Sitzung 21). Liest je Datei 2 MiB; waehrend eines Streams gedrosselt wie das
    /// Lesen der Technik. Liefert die Zahl der neu berechneten.
    func kopfsummenNachtragen() async throws -> Int {
        let offen = try db.mitSperre {
            try orte("""
                SELECT id, quelle, pfad, groesse, geaendert FROM datei
                WHERE kopf IS NULL AND doppel_von IS NULL AND fehlt IS NULL ORDER BY quelle, pfad
                """, nil).filter { ["video", "abbild"].contains(Medienart.art($0.pfad)) && !$0.pfad.hasSuffix(".teil") }
        }
        var n = 0
        let u = "UPDATE datei SET kopf = ? WHERE id = ? AND groesse = ? AND geaendert = ?"
        for o in offen {
            guard let i = Posix.info(o.vollerPfad), i.groesse == o.groesse, i.geaendert == o.geaendert,
                  Posix.jetzt - i.geaendert >= 60 || zweiterBlickSekunden == 0 else { continue }
            // auf einem Thread mit niedriger Prioritaet, wenn die Bremse welche hat (Hintergrund.swift)
            let pfad = o.vollerPfad
            let summe: String?? = if let b = lesebremse { try? await b.imHintergrund { Self.kopfsumme(pfad) } } else { Self.kopfsumme(pfad) }
            guard let k = summe ?? nil else { continue }
            try db.mitSperre {
                let s = try db.anweisung(u)
                s.binde(1, k); s.binde(2, o.id); s.binde(3, Int64(o.groesse)); s.binde(4, o.geaendert)
                try s.fertig()
            }
            n += 1
            // Vorn und hinten je ein Zugriff (Lesebremse.swift)
            let vorn = Int(min(o.groesse, UInt64(Self.kopfBytes)))
            await lesebremse?.gelesen(vorn, .kopfsumme)
            await lesebremse?.gelesen(Int(o.groesse) - vorn > 0 ? min(Int(o.groesse) - vorn, Self.kopfBytes) : 0, .kopfsumme)
        }
        if n > 0 { logger.info("Kopfsummen fuer \(n) Dateien berechnet (Umzug erkennen)") }
        return n
    }
}
