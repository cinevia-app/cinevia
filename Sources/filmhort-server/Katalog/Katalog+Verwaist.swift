import FilmhortProtokoll

#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif

// MARK: Verwaiste Sidecars (Server-Sitzung 20, Auftrag 14 Schritt 2)
//
// Der Owner verschiebt Abbilder, die Sidecar bleibt liegen. Solange sie da ist, haelt der Katalog die
// Datei mit `fehlt` fest (Katalog.fehlendeFesthalten): Titel bleiben mit Fortschritt und Merkliste,
// `verfuegbar: false`, `verfuegbar_grund: abbild_fehlt`. `GET /quellen/{id}` zeigt die Liste,
// `POST /quellen/{id}/aufraeumen` verschiebt die Sidecars nach `.verwaist/` (nie loeschen) und nimmt die
// Titel aus dem Katalog, ausser an einem haengt Fortschritt oder ein Merklisteneintrag. Kommt die Datei
// zurueck, holt das Einlesen ihre Sidecar aus `.verwaist/` (Katalog.sidecarZurueckholen).

extension Katalog {
    /// Ordner in der Wurzel einer Quelle fuer aufgeraeumte Sidecars (versteckt, wird nicht eingelesen).
    static let verwaistOrdner = ".verwaist"

    /// Quelle nach Kennung (`qu-<name>`), unter der Sperre gelesen.
    func quelle(_ id: String) -> Quelle? { try? db.mitSperre { quellen.first { $0.id == id } } }

    /// Eine verwaiste Sidecar mit dem, was der Katalog zu ihr weiss.
    struct Verwaist {
        var pfad: String
        var sidecar: SidecarJeDatei?
        /// Zeile in `datei` mit `fehlt` (nil: die Datei verschwand, bevor der Katalog sie festhielt).
        var datei: Int64?
        var fehltSeit: Int64?
        /// Titel im Katalog: Kennung, Identitaet, haengt (`fortschritt`, `merkliste`), nur auf dieser Datei.
        var titel: [(id: Int64, identitaet: Identitaet, haengt: [String], nurHier: Bool)] = []
    }

    /// Die verwaisten Sidecars einer Quelle (Liste vom letzten Einlesen, jetzt noch einmal geprueft: die
    /// Sidecar ist da, die Datei nicht), mit den Titeln aus Sidecar und Katalog. Liest die Sidecars
    /// ausserhalb der Sperre (wenige KiB je Stueck).
    func verwaiste(_ q: Quelle) throws -> [Verwaist] {
        let pfade = try db.mitSperre { verwaisteSidecars[q.pfad] ?? [] }
        var r: [Verwaist] = []
        for p in pfade {
            let voll = q.pfad + "/" + p
            guard Posix.info(voll) == nil, Posix.info(SidecarJeDatei.pfad(zu: voll))?.istDatei == true else { continue }
            r.append(Verwaist(pfad: p, sidecar: try? SidecarJeDatei.lesen(zu: voll)))
        }
        guard !r.isEmpty else { return r }
        try db.mitSperre {
            let d = try db.anweisung("SELECT id, fehlt FROM datei WHERE quelle = ? AND pfad = ? AND fehlt IS NOT NULL")
            let t = try db.anweisung("""
                SELECT t.id, t.identitaet,
                       EXISTS (SELECT 1 FROM fortschritt WHERE titel = t.id),
                       EXISTS (SELECT 1 FROM liste_eintrag WHERE titel = t.id),
                       NOT EXISTS (SELECT 1 FROM fassung g WHERE g.titel = t.id AND g.ort <> ?)
                FROM titel t WHERE t.id IN (SELECT titel FROM fassung WHERE ort = ?) ORDER BY t.id
                """)
            for i in r.indices {
                d.zuruecksetzen(); d.binde(1, q.pfad); d.binde(2, r[i].pfad)
                guard try d.zeile() else { continue }
                let id = d.zahl(0)
                r[i].datei = id
                r[i].fehltSeit = d.zahl(1)
                t.zuruecksetzen(); t.binde(1, id); t.binde(2, id)
                while try t.zeile() {
                    var haengt: [String] = []
                    if t.zahl(2) == 1 { haengt.append("fortschritt") }
                    if t.zahl(3) == 1 { haengt.append("merkliste") }
                    r[i].titel.append((t.zahl(0), try Self.ausJSON(Identitaet.self, t.text(1)), haengt, t.zahl(4) == 1))
                }
            }
        }
        return r
    }

    /// `verwaiste_sidecars` fuer `GET /quellen/{id}`.
    func verwaisteAuskunft(_ q: Quelle) throws -> [VerwaisteSidecar] {
        try verwaiste(q).map { v in
            VerwaisteSidecar(pfad: v.pfad, art: v.sidecar?.datei.art, groesse: v.sidecar.map { $0.datei.groesse },
                             fehltSeit: v.fehltSeit.map(Zeitformat.iso), titel: Self.verwaistEintraege(v))
        }
    }

    /// Titel einer verwaisten Sidecar: zuerst die im Katalog, dann die nur aus der Sidecar.
    static func verwaistEintraege(_ v: Verwaist) -> [VerwaisteSidecar.Eintrag] {
        var eintraege = v.titel.map { t in
            VerwaisteSidecar.Eintrag(id: titelKennung(t.id), titel: t.identitaet.titel, jahr: t.identitaet.jahr,
                                     serie: t.identitaet.serie, imKatalog: true, haengt: t.haengt.isEmpty ? nil : t.haengt)
        }
        let imKatalog = Set(eintraege.map(\.id))
        for t in v.sidecar?.titel ?? [] where !imKatalog.contains(t.titelId) {
            eintraege.append(VerwaisteSidecar.Eintrag(id: t.titelId, titel: t.identitaet.titel, jahr: t.identitaet.jahr,
                                                      serie: t.identitaet.serie, imKatalog: false))
        }
        return eintraege
    }

    /// `GET /quellen/{id}/befunde` (Server-Sitzung 34, Auftrag 28 Punkt 3): je verwaiste Sidecar ein Befund mit
    /// Grund, Titeln, einem Kandidaten fuer die fehlende Datei und einem Vorschlag. Nur lesend: der Server
    /// verschiebt, rechnet und schreibt dabei nichts. Kandidaten kommen aus dem Katalog (alle Quellen, nur
    /// Dateien, die nicht fehlen) und werden auf der Platte nachgesehen; gleiche Groesse zaehlt erst ab 1 MiB,
    /// damit kleine Dateien nicht zufaellig passen.
    func befunde(_ q: Quelle, jetzt: Int64 = Posix.jetzt) throws -> Quellenbefunde {
        let alle = try verwaiste(q)
        typealias Zeile = (id: Int64, quelle: String, pfad: String, groesse: Int64, haupt: Int64)
        let (zeilen, ids) = try db.mitSperre { () throws -> ([Zeile], [String: String]) in
            let s = try db.anweisung("SELECT id, quelle, pfad, groesse, coalesce(doppel_von, id), fehlt FROM datei")
            var r: [Zeile] = []
            while try s.zeile() {
                if s.zahlOderNil(5) == nil { r.append((s.zahl(0), s.text(1), s.text(2), s.zahl(3), s.zahl(4))) }
            }
            return (r, Dictionary(quellen.map { ($0.pfad, $0.id) }, uniquingKeysWith: { a, _ in a }))
        }
        func name(_ p: String) -> String { p.split(separator: "/").last.map(String.init) ?? p }
        var nachName: [String: [Zeile]] = [:], nachGroesse: [Int64: [Zeile]] = [:]
        for z in zeilen {
            nachName[name(z.pfad), default: []].append(z)
            if z.groesse >= 1 << 20 { nachGroesse[z.groesse, default: []].append(z) }
        }
        var befunde: [Quellenbefund] = []
        for v in alle {
            let eintraege = Self.verwaistEintraege(v)
            let groesse = v.sidecar?.datei.groesse
            // Kandidaten: gleicher Name (mit gleicher Groesse zuerst), dann gleiche Groesse; je Datei einmal
            var gesehen = Set<Int64>()
            var treffer: [(Zeile, String)] = []
            for z in nachName[name(v.pfad)] ?? [] where gesehen.insert(z.id).inserted {
                treffer.append((z, z.groesse == groesse ? "name_und_groesse" : "name"))
            }
            if let groesse, groesse >= 1 << 20 {
                for z in nachGroesse[groesse] ?? [] where gesehen.insert(z.id).inserted { treffer.append((z, "groesse")) }
            }
            // nur, was jetzt noch so auf der Platte liegt
            treffer = treffer.filter { z, _ in Posix.info(z.quelle + "/" + z.pfad).map { $0.istDatei && Int64($0.groesse) == z.groesse } ?? false }
            let rang = ["name_und_groesse": 0, "name": 1, "groesse": 2]
            treffer.sort { (rang[$0.1]!, ids[$0.0.quelle] ?? $0.0.quelle, $0.0.pfad) < (rang[$1.1]!, ids[$1.0.quelle] ?? $1.0.quelle, $1.0.pfad) }
            var kandidat: Quellenbefund.Kandidat?
            if let (z, passt) = treffer.first {
                let fassungen = try db.mitSperre { () throws -> [Int64] in
                    let f = try db.anweisung("SELECT id FROM fassung WHERE ort = ? ORDER BY id")
                    f.binde(1, z.haupt)
                    var r: [Int64] = []
                    while try f.zeile() { r.append(f.zahl(0)) }
                    return r
                }
                kandidat = .init(quelleId: ids[z.quelle] ?? z.quelle, pfad: z.pfad, groesse: z.groesse, passt: passt,
                                 dateiIds: fassungen.isEmpty ? nil : fassungen.map(Self.dateiKennung))
            }
            let haengen = v.titel.filter { !$0.haengt.isEmpty }
            let vorschlag: String, m: Meldung
            if let k = kandidat {
                let wo: JSONWert = .text(k.quelleId + ":" + k.pfad)
                if k.passt == "name_und_groesse" {
                    (vorschlag, m) = ("verschieben", Meldung("befund_verschieben", ["kandidat": wo, "pfad": .text(v.pfad)]))
                } else {
                    (vorschlag, m) = ("neu_rechnen", Meldung("befund_neu_rechnen", ["kandidat": wo, "passt": .text(k.passt)]))
                }
            } else if !haengen.isEmpty {
                let was = Array(Set(haengen.flatMap(\.haengt))).sorted()
                (vorschlag, m) = ("behalten", Meldung("befund_behalten", [
                    "titel_ids": .text(haengen.map { Self.titelKennung($0.id) }.joined(separator: ", ")), "haengt": .text(was.joined(separator: ", "))]))
            } else {
                (vorschlag, m) = ("sidecar_verwaisen", Meldung("befund_sidecar_verwaisen", ["ziel": .text(Self.verwaistOrdner)]))
            }
            befunde.append(Quellenbefund(pfad: v.pfad, grund: v.titel.isEmpty ? "sidecar_verwaist" : "abbild_fehlt", art: v.sidecar?.datei.art,
                                         groesse: groesse, fehltSeit: v.fehltSeit.map(Zeitformat.iso), titel: eintraege,
                                         kandidat: kandidat, kandidaten: treffer.count, vorschlag: vorschlag, meldung: m))
        }
        // Tondateien, die nicht mehr zu ihrem Original passen (Auftrag Server 70): nur melden, nie loeschen
        for v in try begleittonVerwaist() where v.quelle == q.pfad {
            let info = Posix.info(q.pfad + "/" + v.pfad)
            befunde.append(Quellenbefund(pfad: v.pfad, grund: "begleitton_verwaist", art: .mka, groesse: info.map { Int64($0.groesse) },
                                         titel: [], vorschlag: "behalten",
                                         meldung: Meldung("befund_begleitton_verwaist", ["datei_id": .text(v.fassung ?? v.kennung), "grund": .text(v.grund)])))
        }
        befunde.sort { $0.pfad < $1.pfad }
        return Quellenbefunde(quelleId: q.id, gelesenAm: Zeitformat.iso(jetzt), befunde: befunde)
    }

    /// `POST /quellen/{id}/aufraeumen`. Mit `probe` nur zaehlen. Sonst je verwaiste Sidecar, an deren
    /// Titeln weder Fortschritt noch Merkliste haengt: Sidecar nach `.verwaist/<pfad>` verschieben,
    /// die festgehaltene Datei samt Fassungen aus dem Katalog nehmen, Titel ohne weitere Fassung
    /// entfernen (Ereignis `titel.entfernt`). Sidecars mit Fortschritt oder Merkliste bleiben liegen.
    func aufraeumen(_ q: Quelle, probe: Bool) throws -> Aufraeumen {
        let alle = try verwaiste(q)
        var bleibt: [Aufraeumen.Bleibt] = []
        var weg: [Verwaist] = []
        for v in alle {
            let haengen = v.titel.filter { !$0.haengt.isEmpty }
            if haengen.isEmpty { weg.append(v); continue }
            let was = Array(Set(haengen.flatMap(\.haengt))).sorted()
            let ids = haengen.map { Self.titelKennung($0.id) }
            bleibt.append(Aufraeumen.Bleibt(pfad: v.pfad, titelIds: ids, grund: Meldung("aufraeumen_haengt", [
                "titel_ids": .text(ids.joined(separator: ", ")), "haengt": .text(was.joined(separator: ", "))])))
        }
        var verschoben: [String] = [], fehler: [String] = []
        var entfernt: [Int64] = []
        if probe {
            verschoben = weg.map(\.pfad)
            entfernt = weg.flatMap { $0.titel.filter(\.nurHier).map(\.id) }
        } else {
            var dateien: [Int64] = []
            for v in weg {
                let von = SidecarJeDatei.pfad(zu: q.pfad + "/" + v.pfad)
                let nach = SidecarJeDatei.pfad(zu: q.pfad + "/" + Self.verwaistOrdner + "/" + v.pfad)
                do {
                    guard Posix.info(nach) == nil else { throw PosixFehler.datei(nach, EEXIST) }
                    try Self.ordnerKette(q.pfad, Self.verwaistOrdner + "/" + v.pfad)
                    try Posix.umbenennen(von, nach)
                    verschoben.append(v.pfad)
                    if let d = v.datei { dateien.append(d) }
                } catch {
                    logger.warning("Aufraeumen \(q.name)/\(v.pfad): Sidecar nicht verschoben (\(error))")
                    fehler.append(v.pfad)
                }
            }
            entfernt = try db.mitSperre { () throws -> [Int64] in
                let r = try db.transaktion { () throws -> [Int64] in
                    guard !dateien.isEmpty else { return [] }
                    let d = try db.anweisung("DELETE FROM datei WHERE id = ? AND fehlt IS NOT NULL")
                    for id in dateien { d.zuruecksetzen(); d.binde(1, id); try d.fertig() }
                    return try nachDateienAbraeumen()
                }
                let schon = Set(verschoben)
                verwaisteSidecars[q.pfad] = (verwaisteSidecars[q.pfad] ?? []).filter { !schon.contains($0) }
                if !dateien.isEmpty { titelSpeicher = nil }
                return r
            }
            for t in entfernt { ereignisse?.senden(.titelEntfernt, ["titel_id": .text(Self.titelKennung(t))]) }
        }
        let werte: [String: JSONWert] = ["verschoben": .ganz(verschoben.count), "ziel": .text(Self.verwaistOrdner),
                                         "titel": .ganz(entfernt.count), "bleibt": .ganz(bleibt.count)]
        return Aufraeumen(probe: probe, quelleId: q.id, ziel: Self.verwaistOrdner, verschoben: verschoben,
                          titelEntfernt: entfernt.map(Self.titelKennung), bleibt: bleibt, fehler: fehler.isEmpty ? nil : fehler,
                          meldung: Meldung(probe ? "aufraeumen_probe" : "aufraeumen", werte))
    }

    /// Legt die Ordner von `relativ` (ohne den letzten Teil) unter `wurzel` an.
    /// Legt die Ordner unter `wurzel` an. Ein Symlink in der Kette (etwa `.verwaist` auf einen Ordner
    /// ausserhalb der Quelle) ist ein Fehler: der Durchlauf der Quelle folgt Ordner-Links nicht, also darf
    /// auch das Aufraeumen nicht hinaus schreiben (Sicherheitsdurchsicht Server-Sitzung 24).
    static func ordnerKette(_ wurzel: String, _ relativ: String) throws {
        var p = wurzel
        for teil in relativ.split(separator: "/").dropLast() {
            p += "/" + teil
            if Posix.istLink(p) { throw PosixFehler.datei(p, ELOOP) }
            try Posix.ordnerAnlegen(p)
        }
    }

    /// Eine Datei ist (wieder) da und hat keine Sidecar daneben: liegt ihre in `.verwaist/` (gleicher
    /// Pfad, sonst gleicher Name genau einmal) und passt die Groesse, kommt sie zurueck neben die Datei.
    /// Liefert true, wenn eine zurueckgeholt wurde.
    @discardableResult
    func sidecarZurueckholen(_ o: Ort) -> Bool {
        let ordner = o.quellpfad + "/" + Self.verwaistOrdner
        guard !Posix.istLink(ordner), Posix.info(ordner)?.istVerzeichnis == true,
              Posix.info(SidecarJeDatei.pfad(zu: o.vollerPfad)) == nil else { return false }
        var kandidat: String? = ordner + "/" + o.pfad
        if Posix.info(SidecarJeDatei.pfad(zu: kandidat!))?.istDatei != true {
            let gleich = Self.sidecarsUnter(ordner).filter { ($0.split(separator: "/").last.map(String.init) ?? $0) == o.name }
            kandidat = gleich.count == 1 ? ordner + "/" + gleich[0] : nil
        }
        guard let k = kandidat, let s = try? SidecarJeDatei.lesen(zu: k) else { return false }
        guard s.datei.groesse == Int64(o.groesse) else {
            logger.info("\(o.pfad): Sidecar in \(Self.verwaistOrdner) hat Groesse \(s.datei.groesse), die Datei \(o.groesse); bleibt dort")
            return false
        }
        do {
            try Posix.umbenennen(SidecarJeDatei.pfad(zu: k), SidecarJeDatei.pfad(zu: o.vollerPfad))
            logger.notice("\(o.pfad) ist wieder da: Sidecar aus \(Self.verwaistOrdner) zurueckgeholt (\(s.titel.count) Titel)")
            return true
        } catch {
            logger.warning("\(o.pfad): Sidecar aus \(Self.verwaistOrdner) nicht zurueckgeholt (\(error))")
            return false
        }
    }

    /// Dateien (ohne Endung der Sidecar) aller Sidecars unter `ordner`, relativ.
    static func sidecarsUnter(_ ordner: String) -> [String] {
        var r: [String] = []
        func lauf(_ rel: String) {
            let voll = rel.isEmpty ? ordner : ordner + "/" + rel
            for name in Posix.eintraege(voll) {
                let n = rel.isEmpty ? name : rel + "/" + name
                if name.hasSuffix(Protokoll.sidecarEndung) {
                    r.append(String(n.dropLast(Protokoll.sidecarEndung.count)))
                } else if Posix.info(ordner + "/" + n)?.istVerzeichnis == true, !Posix.istLink(ordner + "/" + n) {
                    lauf(n)
                }
            }
        }
        lauf("")
        return r
    }
}
