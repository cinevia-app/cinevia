import FilmhortMCP
import FilmhortProtokoll
#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

/// Fehler mit Protokoll-Code fuer die REST-Schicht; MCP sieht nur `meldung` (WerkzeugFehler).
func fehler(_ status: Int, _ code: Fehlercode, _ meldung: String, aktuell: JSONWert? = nil) -> WerkzeugFehler {
    var d: [String: JSONWert] = ["status": .ganz(status), "code": .text(code.rawValue)]
    if let aktuell { d["aktuell"] = aktuell }
    return WerkzeugFehler(meldung, daten: .objekt(d))
}

/// Dasselbe mit Meldungscode wie am Server (`detail_code`, `detail_werte`; Server-Sitzung 48): Clients uebersetzen
/// am Beispielserver dieselben Codes wie am Referenz-Server.
func fehler(_ status: Int, _ code: Fehlercode, _ m: Meldung, aktuell: JSONWert? = nil) -> WerkzeugFehler {
    var d: [String: JSONWert] = ["status": .ganz(status), "code": .text(code.rawValue), "detail_code": .text(m.code)]
    if let w = m.werteOderNil { d["detail_werte"] = .objekt(w) }
    if let aktuell { d["aktuell"] = aktuell }
    return WerkzeugFehler(m.text, daten: .objekt(d))
}

/// `400 ungueltige_anfrage` mit `feld_ungueltig` wie am Server (`ungueltig(context, k, feld, meldung)`).
func ungueltig(_ feld: String, _ grund: Meldung) -> WerkzeugFehler {
    fehler(400, .ungueltigeAnfrage, Meldung("feld_ungueltig", ["feld": .text(feld)]).mitTeil("meldung", grund))
}

// MARK: - Ereignisse

extension Katalog {
    /// Wie lange verpasste Ereignisse nachgeliefert werden (openapi.yaml /ereignisse: 10 Minuten).
    static let ereignisAufbewahrung = 600.0
    static let ereignisHoechstens = 2000

    @discardableResult
    func melde(_ typ: Ereignistyp, _ daten: [String: JSONWert]) -> Ereignis {
        ereignisNummer += 1
        let e = Ereignis(id: String(ereignisNummer), typ: typ, zeit: jetzt(), daten: daten)
        ereignisLog.append(e)
        if ereignisLog.count > Self.ereignisHoechstens { ereignisLog.removeFirst(ereignisLog.count - Self.ereignisHoechstens) }
        for a in abonnenten.values { a(e) }
        return e
    }

    /// Abonnieren; Rueckgabe ist die Nummer zum Abbestellen.
    public func abonniere(_ f: @escaping @Sendable (Ereignis) -> Void) -> Int {
        abonnentNummer += 1
        abonnenten[abonnentNummer] = f
        return abonnentNummer
    }

    public func abbestelle(_ nummer: Int) { abonnenten[nummer] = nil }

    /// Ereignisse nach `id`. nil: Luecke (zu alt oder unbekannt), der Client muss neu laden.
    public func ereignisse(nach id: String) -> [Ereignis]? {
        guard let n = Int(id) else { return nil }
        if n >= ereignisNummer { return [] }
        let grenze = Date().addingTimeInterval(-Self.ereignisAufbewahrung)
        let frisch = ereignisLog.filter { (try? Date($0.zeit, strategy: .iso8601)).map { $0 >= grenze } ?? true }
        guard let erstes = frisch.first.flatMap({ Int($0.id) }), n >= erstes - 1 else { return nil }
        return frisch.filter { (Int($0.id) ?? 0) > n }
    }

    public var letzteEreignisID: String { String(ereignisNummer) }

    /// Fuer Tests und den Pruefplan: ein Ereignis von aussen ausloesen.
    public func meldeVonAussen(_ typ: Ereignistyp, _ daten: [String: JSONWert]) -> Ereignis { melde(typ, daten) }
}

// MARK: - Geraete

extension Katalog {
    public func geraet(_ id: String) -> Geraet? { geraete.first { $0.id == id } }

    /// Neues Geraet aus einer Kopplung.
    public func registriere(name: String, art: GeraetArt, plattform: String, faehigkeiten: Faehigkeiten?) -> Geraet {
        let g = Geraet(id: neueID("ger"), name: name, art: art, plattform: plattform, status: .gekoppelt, verbunden: false, zuletztVerbunden: nil,
                       steuerbar: true, faehigkeiten: faehigkeiten, zustand: nil)
        geraete.append(g)
        geaendert(["mediathek://geraete"])
        return g
    }

    /// Letztes Token des Geraets widerrufen: es bleibt `entkoppelt` stehen (R6).
    public func entkoppelt(geraet id: String) {
        guard let i = geraete.firstIndex(where: { $0.id == id }) else { return }
        geraete[i].status = .entkoppelt
        geraete[i].steuerbar = false
        geaendert(["mediathek://geraete"])
    }

    /// Entfernen (`DELETE /geraete/{id}`).
    public func entferne(geraet id: String) -> Bool {
        guard let i = geraete.firstIndex(where: { $0.id == id }) else { return false }
        geraete.remove(at: i)
        verbindungen[id] = nil
        geaendert(["mediathek://geraete"])
        return true
    }

    /// Ereignis-Verbindung eines Geraets geoeffnet bzw. geschlossen.
    public func verbinde(_ id: String) {
        verbindungen[id, default: 0] += 1
        guard let i = geraete.firstIndex(where: { $0.id == id }) else { return }
        let vorher = geraete[i].verbunden
        geraete[i].verbunden = true
        geraete[i].zuletztVerbunden = jetzt()
        if !vorher { melde(.geraetVerbunden, ["geraet_id": .text(id)]) }
    }

    public func trenne(_ id: String) {
        guard verbindungen[id] != nil else { return }   // inzwischen entkoppelt
        verbindungen[id, default: 1] -= 1
        guard verbindungen[id] == 0, let i = geraete.firstIndex(where: { $0.id == id }) else { return }
        geraete[i].verbunden = false
        geraete[i].zuletztVerbunden = jetzt()
        melde(.geraetGetrennt, ["geraet_id": .text(id)])
    }

    public func aendere(geraet id: String, _ a: GeraetAenderung) throws -> Geraet {
        guard let i = geraete.firstIndex(where: { $0.id == id }) else { throw fehler(404, .nichtGefunden, Meldung("geraet_unbekannt", ["geraet_id": .text(id)])) }
        if let n = a.name {
            guard !n.isEmpty, n.count <= 64 else { throw ungueltig("name", Meldung("laenge", ["von": .ganz(1), "bis": .ganz(64)])) }
            geraete[i].name = n
        }
        if let f = a.faehigkeiten { geraete[i].faehigkeiten = f }
        geaendert(["mediathek://geraete"])
        return geraete[i]
    }

    /// Befehl ueber die Ereignis-Verbindung des Geraets zustellen (`geraet.befehl`).
    public func sendeBefehl(an id: String, _ befehl: JSONWert) throws -> BefehlQuittung {
        guard let g = geraet(id) else { throw fehler(404, .nichtGefunden, Meldung("geraet_unbekannt", ["geraet_id": .text(id)])) }
        guard g.verbunden else {
            throw fehler(409, .geraetNichtErreichbar, "\(g.name) ist nicht verbunden (zuletzt \(g.zuletztVerbunden ?? "nie")).")
        }
        let bid = neueID("bef")
        let e = melde(.geraetBefehl, ["befehl_id": .text(bid), "geraet_id": .text(id), "befehl": befehl])
        return BefehlQuittung(befehlId: bid, geraetId: id, zugestelltAm: e.zeit)
    }

    /// `PUT /geraete/{id}/zustand`.
    public func meldeZustand(_ id: String, _ z: Wiedergabezustand) throws {
        guard let i = geraete.firstIndex(where: { $0.id == id }) else { throw fehler(404, .nichtGefunden, Meldung("geraet_unbekannt", ["geraet_id": .text(id)])) }
        geraete[i].zustand = z
        geaendert(["mediathek://geraete"])
        melde(.wiedergabeZustand, ["geraet_id": .text(id), "zustand": (try? JSONWert.aus(z)) ?? .null])
    }
}

// MARK: - Identitaet mit ETag

extension Katalog {
    public func etag(_ titelID: String) -> String { "\"\(titelID)-\(versionen[titelID, default: 1])\"" }

    func neueVersion(_ titelID: String) {
        versionen[titelID, default: 1] += 1
        melde(.zuordnungGeaendert, ["titel_id": .text(titelID), "status": .text(bestand[titelID]?.identitaet.status.rawValue ?? "")])
    }

    public func identitaet(_ titelID: String) throws -> (Identitaet, String) {
        guard let t = bestand[titelID] else { throw fehler(404, .nichtGefunden, Meldung("titel_unbekannt", ["titel_id": .text(titelID)])) }
        return (t.identitaet, etag(titelID))
    }

    /// `PUT /titel/{id}/identitaet` nach openapi.yaml: If-Match, Sperre, Bestaetigen. Wie der echte Server
    /// (Katalog+Titel `identitaetAendern`, Server-Sitzung 54): Felder vorab pruefen (`feld_ungueltig` mit Grund),
    /// `art` setzt die Art (film, folge, extra), `serie: null` loescht die Serienzuordnung, `status: bestaetigt`
    /// bestaetigt auch einen offenen Titel (nur das MCP-Werkzeug lehnt das ab), `412 etag_veraltet` und
    /// `409 titel_gesperrt*` mit Meldungscode, Ereignis `zuordnung.geaendert` mit `titel_id` und `status`.
    public func aendereIdentitaet(_ titelID: String, _ a: IdentitaetAenderung, wennGleich: String?, von: String) throws -> (Identitaet, String) {
        guard let t = bestand[titelID] else { throw fehler(404, .nichtGefunden, Meldung("titel_unbekannt", ["titel_id": .text(titelID)])) }
        if let w = wennGleich, w != "*", !w.split(separator: ",").contains(where: { $0.getrimmtLeer == etag(titelID) }) {
            throw fehler(412, .etagVeraltet, Meldung("etag_veraltet", ["titel_id": .text(titelID), "etag": .text(etag(titelID))]),
                         aktuell: try? JSONWert.aus(t.identitaet))
        }
        let i = t.identitaet
        if i.gesperrt && a.gesperrt != false {
            var w: [String: JSONWert] = [:]
            if let am = i.gesperrtAm { w["am"] = .text(String(am.prefix(10))) }
            if let v = i.gesperrtVon { w["von"] = .text(v) }
            let code = w.isEmpty ? "titel_gesperrt" : w["von"] == nil ? "titel_gesperrt_am" : w["am"] == nil ? "titel_gesperrt_von" : "titel_gesperrt_am_von"
            throw fehler(409, .titelGesperrt, Meldung(code, w))
        }
        func wert<T>(_ x: Aenderbar<T>) -> T? { if case .setzen(let v) = x { return v }; return nil }
        func leer<T>(_ x: Aenderbar<T>) -> Bool { if case .loeschen = x { return true }; return false }
        // Felder pruefen wie der Server, bevor sich etwas aendert
        let neuerTitel = a.titel?.getrimmtLeer
        if let n = neuerTitel, n.isEmpty || n.count > 300 { throw ungueltig("titel", Meldung("laenge", ["von": .ganz(1), "bis": .ganz(300)])) }
        if let j = wert(a.jahr), !(1870...2100).contains(j) { throw ungueltig("jahr", Meldung("bereich", ["von": .ganz(1870), "bis": .ganz(2100)])) }
        if let n = wert(a.tmdbId), n <= 0 { throw ungueltig("tmdb_id", Meldung("positive_zahl")) }
        if let q = wert(a.wikidataId), !(q.count >= 2 && q.first == "Q" && q.dropFirst().allSatisfy(\.isNumber)) {
            throw ungueltig("wikidata_id", Meldung("wikidata_kennung"))
        }
        if let art = a.art, !art.istBekannt {
            throw ungueltig("art", Meldung("eins_von", ["werte": .liste([.text("film"), .text("folge"), .text("extra")])]))
        }
        if let s = a.status, !s.istBekannt {
            throw ungueltig("status", Meldung("eins_von", ["werte": .liste([.text("bestaetigt"), .text("vorschlag"), .text("offen")])]))
        }
        let setzt = wert(a.tmdbId) != nil || wert(a.wikidataId) != nil || neuerTitel != nil || wert(a.jahr) != nil
            || wert(a.serie) != nil || wert(a.originaltitel) != nil
        // null loescht das Feld (openapi.yaml: tmdb_id, wikidata_id, originaltitel, jahr, serie sind nullable)
        let loescht = leer(a.tmdbId) || leer(a.wikidataId) || leer(a.originaltitel) || leer(a.jahr) || leer(a.serie)
        if !setzt && !loescht && a.art == nil && a.status == nil && a.gesperrt == nil && a.notiz == nil {
            throw fehler(400, .ungueltigeAnfrage, "Nichts zu aendern")
        }
        do {
            if setzt {
                _ = try setzeZuordnung(W.ZuordnungSetzenEingabe(
                    titelId: titelID, tmdbId: wert(a.tmdbId), wikidataId: wert(a.wikidataId), titel: neuerTitel,
                    originaltitel: wert(a.originaltitel), jahr: wert(a.jahr), serie: wert(a.serie), entsperren: true, notiz: a.notiz),
                    von: von, ereignis: false)
            } else {
                if a.gesperrt == false {
                    bestand[titelID]?.identitaet.gesperrt = false
                    bestand[titelID]?.identitaet.gesperrtAm = nil
                    bestand[titelID]?.identitaet.gesperrtVon = nil
                }
                if let n = a.notiz?.getrimmtLeer, !n.isEmpty {
                    bestand[titelID]?.identitaet.belege.append(Beleg(feld: .notiz, quelle: .nutzer, wert: .text(String(n.prefix(2000))), passt: nil))
                }
            }
        } catch let f as WerkzeugFehler where f.daten == nil {
            throw fehler(400, .ungueltigeAnfrage, f.meldung)
        }
        if leer(a.tmdbId) { bestand[titelID]?.identitaet.tmdbId = nil }
        if leer(a.wikidataId) { bestand[titelID]?.identitaet.wikidataId = nil }
        if leer(a.originaltitel) { bestand[titelID]?.identitaet.originaltitel = nil }
        if leer(a.jahr) { bestand[titelID]?.identitaet.jahr = nil }
        if leer(a.serie) { bestand[titelID]?.identitaet.serie = nil }
        // `art` nach der Zuordnung: die ausdrueckliche Art gilt auch gegen die, die eine TMDB-Kennung nahelegt
        if let art = a.art { bestand[titelID]?.art = art }
        if let s = a.status { bestand[titelID]?.identitaet.status = s }
        if a.status == .bestaetigt, a.gesperrt != false {
            bestand[titelID]?.identitaet.gesperrt = true
            bestand[titelID]?.identitaet.gesperrtAm = jetzt()
            bestand[titelID]?.identitaet.gesperrtVon = von
        } else if a.gesperrt == true {
            bestand[titelID]?.identitaet.gesperrt = true
            bestand[titelID]?.identitaet.gesperrtAm = jetzt()
            bestand[titelID]?.identitaet.gesperrtVon = von
        }
        bestand[titelID]?.identitaet.herkunft = .nutzer
        geaendert(uris(titelID))
        neueVersion(titelID)
        return (bestand[titelID]!.identitaet, etag(titelID))
    }
}

// MARK: - Auftraege und Umwandler

extension Katalog {
    public func auftrag(_ id: String) -> Auftrag? { auftraege.first { $0.id == id } }

    /// Mit `platz` (1 = wird als naechster abgeholt) fuer wartende Auftraege, wie am Server; abgeholt
    /// wird der aelteste zuerst.
    public func mitPlatz(_ a: Auftrag) -> Auftrag {
        guard a.status == .wartet else { return a }
        var r = a
        r.platz = auftraege.reversed().filter { $0.status == .wartet }.firstIndex { $0.id == a.id }.map { $0 + 1 }
        return r
    }

    func aktualisiereAuftrag(_ id: String, _ f: (inout Auftrag) -> Void) -> Auftrag? {
        let a = aktualisiere(id, f)
        if let a {
            geaendert(["mediathek://auftraege"])
            var d: [String: JSONWert] = ["auftrag_id": .text(a.id), "status": .text(a.status.rawValue)]
            if let fx = a.fortschritt { d["fortschritt"] = .zahl(fx) }
            melde(.auftragGeaendert, d)
        }
        return a
    }

    /// Pruefungen fuer `glaetten` (openapi.yaml POST /auftraege).
    func pruefeGlaetten(_ datei: Datei, _ ziel: Umwandlungsziel?, erneuern: Bool) throws {
        guard let rate = ziel?.bildrate, rate > 0 else { throw ungueltig("ziel.bildrate", Meldung("bereich", ["von": .ganz(24), "bis": .ganz(120)])) }
        guard Self.glaettbar(datei) else {
            throw datei.technik.video == nil ? ungueltig("datei_id", Meldung("kein_video"))
                : fehler(400, .ungueltigeAnfrage, "\(datei.id) (\(datei.art), \(datei.technik.video?.codec.rawValue ?? "ohne Video")) laesst sich nicht glaetten: nur MKV oder MP4 mit HEVC oder H.264.")
        }
        guard let quelle = datei.technik.video?.bildrate, quelle < rate - 0.01 else {
            throw ungueltig("ziel.bildrate", Meldung("bildrate_schon", ["bildrate": .zahl(datei.technik.video?.bildrate ?? 0)]))
        }
        if !erneuern, let da = dateien.values.first(where: { $0.abgeleitetVon == datei.id && $0.herkunft == .umwandler && ($0.technik.video?.bildrate ?? 0) >= rate - 0.01 }) {
            throw fehler(409, .fassungVorhanden, "\(da.id) ist schon mit \(Self.zahl(da.technik.video?.bildrate ?? 0)) Bildern/s geglaettet. Neu rechnen mit parameter.erneuern.",
                         aktuell: ["datei_id": .text(da.id)])
        }
    }

    func pruefeTon(_ datei: Datei, _ ziel: Umwandlungsziel?) throws {
        guard let audio = ziel?.audio else { throw ungueltig("ziel.audio", Meldung("ziel_codec_fehlt")) }
        guard audio == .eac3 || audio == .aac else { throw ungueltig("ziel.audio", Meldung("kein_ziel", ["codec": .text(audio.rawValue)])) }
        for s in ziel?.spuren ?? [] where !datei.technik.audio.contains(where: { $0.spur == s }) {
            throw ungueltig("ziel.spuren", Meldung("spur_unbekannt", ["spur": .ganz(s)]))
        }
    }

    /// `video_umwandeln` (docs/server.md, Auftraege): nur DVD-Abbilder mit MPEG-2. Der echte Server liest
    /// die IFO; hier entstehen die Parameter aus der Technik (Abschnitte alle 300 s gleichmaessig ueber
    /// die Groesse, Stroeme in der Reihenfolge der Spuren, graue Farbtabelle).
    func videoParameter(_ d: Datei, _ eingabe: [String: JSONWert]?) throws -> [String: JSONWert] {
        let t = d.technik
        guard [.iso, .img].contains(t.container), t.playlist?.name.lowercased().hasSuffix(".mpls") != true else {
            throw ungueltig("datei_id", Meldung("video_umwandeln_nur_dvd"))
        }
        guard let v = t.video, v.codec == .mpeg2 else {
            throw t.video == nil ? ungueltig("datei_id", Meldung("kein_video")) : ungueltig("datei_id", Meldung("video_schon", ["codec": .text(t.video!.codec.rawValue)]))
        }
        var p = eingabe ?? [:]
        let crf = p["crf"]?.ganz ?? 18
        guard (10...30).contains(crf) else { throw ungueltig("parameter.crf", Meldung("bereich", ["von": .ganz(10), "bis": .ganz(30)])) }
        if let n = p["nur_sekunden"], (n.zahl ?? 0) < 10 { throw ungueltig("parameter.nur_sekunden", Meldung("bereich", ["von": .ganz(10), "bis": .ganz(86400)])) }
        let dauer = t.dauer ?? 0, groesse = Int(d.groesse ?? 0)
        let n = max(1, Int(dauer / 300))
        let grenzen = (0...n).map { i in i == n ? groesse : groesse * i / n / 2048 * 2048 }
        p["crf"] = .ganz(crf)
        p["dvd_titel"] = .ganz(t.playlist?.nummer ?? 1)
        p["dauer"] = .zahl(dauer)
        p["groesse"] = .ganz(groesse)
        p["norm"] = .text(v.hoehe == 480 ? "ntsc" : "pal")
        p["seitenverhaeltnis"] = .text(v.breite * 3 >= v.hoehe * 5 ? "16:9" : "4:3")
        p["bild"] = .text(v.filmBildrate != nil ? "weicher_pulldown" : v.zeilensprung == true ? "zeilensprung" : "progressiv")
        p["bildrate"] = .zahl(v.bildrate ?? 25)
        var naechster: [Int: Int] = [:]
        p["ton"] = .liste(t.audio.map { a in
            let basis = switch a.codec { case .dts: 0x88; case .pcm: 0xA0; case .mp2: 0xC0; default: 0x80 }
            defer { naechster[basis, default: 0] += 1 }
            var o: [String: JSONWert] = ["strom": .ganz(basis + naechster[basis, default: 0]), "codec": .text(a.codec.rawValue), "kanaele": .ganz(a.kanaele ?? 2)]
            if let s = a.sprache { o["sprache"] = .text(s) }
            return .objekt(o)
        })
        p["untertitel"] = .liste((t.untertitel ?? []).enumerated().map { i, u in
            var o: [String: JSONWert] = ["strom": .ganz(0x20 + i), "erzwungen": .bool(u.erzwungen ?? false)]
            if let s = u.sprache { o["sprache"] = .text(s) }
            return .objekt(o)
        })
        p["farbtabelle"] = .liste((0..<16).map { i in .text(String(repeating: String(format: "%02x", i * 17), count: 3)) })
        let kapitel = max(1, t.kapitelAnzahl ?? 1)
        p["kapitel"] = .liste((0..<kapitel).map { .zahl((dauer * Double($0) / Double(kapitel)).rounded()) })
        p["abschnitte"] = .liste((0..<n).map { i in .objekt(["von": .ganz(grenzen[i]), "bis": .ganz(grenzen[i + 1]), "start": .zahl(Double(i) * 300)]) })
        return p
    }

    /// `POST /auftraege/abholen`: naechster passender Auftrag, exklusiv fuer `frist` Sekunden.
    public func holeAuftrag(_ a: AuftragAbholung, bearbeiter: String) -> Auftrag? {
        let jetztZeit = Date()
        for (id, v) in vergaben where v.frist < jetztZeit {
            vergaben[id] = nil
            _ = aktualisiereAuftrag(id) { $0.status = .wartet; $0.bearbeiter = nil; $0.meldung = "Frist abgelaufen, wartet wieder" }
        }
        for id in bestaetigenBis.keys.sorted() { empfangPruefen(id, jetztZeit) }
        let arten = a.kann.arten ?? AuftragAbholung.Kann.standardArten
        let umwandelbar: Set<AuftragArt> = [.umwandlung, .glaetten, .tonUmwandeln, .videoUmwandeln]
        guard let x = auftraege.reversed().first(where: { x in
            guard x.status == .wartet, umwandelbar.contains(x.art), arten.contains(x.art) else { return false }
            if let v = x.ziel?.video, let kann = a.kann.video, !kann.contains(v) { return false }
            if let au = x.ziel?.audio, let kann = a.kann.audio, !kann.contains(au) { return false }
            if let r = x.ziel?.bildrate, let max = a.kann.bildrateMax, r > max + 0.01 { return false }
            if let max = a.kann.aufloesungMax, let v = x.dateiId.flatMap({ dateien[$0]?.technik.video }), v.breite > max.breite || v.hoehe > max.hoehe { return false }
            return true
        }) else { return nil }
        let frist = Double(a.frist ?? 300)
        vergaben[x.id] = (bearbeiter, jetztZeit.addingTimeInterval(frist))
        if entzogen[x.id] == bearbeiter { entzogen[x.id] = nil }
        if a.empfangBestaetigen == true { bestaetigenBis[x.id] = jetztZeit.addingTimeInterval(empfangFrist) }
        let name = a.umwandler.map { [$0.name, $0.version].compactMap { $0 }.joined(separator: " ") } ?? bearbeiter
        return aktualisiereAuftrag(x.id) {
            $0.status = .laeuft
            $0.bearbeiter = name
            $0.begonnenAm = jetzt()
            $0.meldung = "Vergeben an \(name)"
        }
    }

    /// `PUT /auftraege/{id}/fortschritt`.
    public func meldeAuftrag(_ id: String, _ m: AuftragMeldung, bearbeiter: String) throws -> Auftrag {
        let a = try zugeteilt(id, bearbeiter)
        if m.status == .fertig {
            let ergebnis: String
            if let pfad = m.ergebnisPfad {
                ergebnis = try uebernimm(a, pfad: pfad)
            } else if let x = m.ergebnisDateiId {
                guard ergebnisse[id] == x else {
                    throw ungueltig("ergebnis_datei_id", Meldung("ergebnis_ist", ["ergebnis": .text(ergebnisse[id] ?? "keins")]))
                }
                ergebnis = x
            } else {
                throw ungueltig("status", Meldung("ergebnis_fehlt", ["auftrag_id": .text(id)]))
            }
            vergaben[id] = nil
            ergebnisse[id] = nil
            let fertig = aktualisiereAuftrag(id) {
                $0.status = .fertig
                $0.fortschritt = 1
                $0.beendetAm = jetzt()
                $0.ergebnisDateiId = ergebnis
                if let t = m.meldung { $0.meldung = t }
            }!
            var d: [String: JSONWert] = ["auftrag_id": .text(id), "art": .text(a.art.rawValue), "ergebnis_datei_id": .text(ergebnis)]
            if let t = a.titelId { d["titel_id"] = .text(t) }
            if let x = a.dateiId { d["datei_id"] = .text(x) }
            melde(.auftragFertig, d)
            return fertig
        }
        if m.status == .fehler || m.status == .abgebrochen { vergaben[id] = nil } else {
            vergaben[id] = (bearbeiter, Date().addingTimeInterval(300))
        }
        return aktualisiereAuftrag(id) {
            $0.status = m.status
            if let f = m.fortschritt { $0.fortschritt = f }
            if let t = m.meldung { $0.meldung = t }
            if m.status == .fehler || m.status == .abgebrochen { $0.beendetAm = jetzt() }
        }!
    }

    /// Auftrag, der noch laeuft und an `bearbeiter` vergeben ist; sonst `409`. Eine Meldung oder ein Ergebnis in der Zeit
    /// bestaetigt den Empfang; danach ist es zu spaet (`409 auftrag_neu_vergeben`).
    func zugeteilt(_ id: String, _ bearbeiter: String) throws -> Auftrag {
        empfangPruefen(id, Date())
        guard let a = auftrag(id) else { throw fehler(404, .nichtGefunden, Meldung("auftrag_unbekannt", ["auftrag_id": .text(id)])) }
        if [.fertig, .fehler, .abgebrochen].contains(a.status) {
            throw fehler(409, .auftragBeendet, Meldung("auftrag_schon_beendet", ["auftrag_id": .text(id), "status": .text(a.status.rawValue)]))
        }
        guard let v = vergaben[id], v.bearbeiter == bearbeiter else {
            if entzogen[id] == bearbeiter {
                throw fehler(409, .auftragNeuVergeben, Meldung("auftrag_neu_vergeben", ["auftrag_id": .text(id), "status": .text(a.status.rawValue)]))
            }
            throw fehler(409, .auftragNichtZugeteilt, Meldung("auftrag_nicht_zugeteilt", ["auftrag_id": .text(id), "status": .text(a.status.rawValue)]))
        }
        bestaetigenBis[id] = nil
        return a
    }

    /// Alle faelligen Bestaetigungen pruefen (beim Lesen eines Auftrags, damit ein Client den Rueckfall sieht).
    public func empfangNachlese() {
        let jetztZeit = Date()
        for id in bestaetigenBis.keys.sorted() { empfangPruefen(id, jetztZeit) }
    }

    /// Empfang nicht rechtzeitig bestaetigt (Server-Sitzung 52): wieder `wartet`, dem Bearbeiter entzogen. Der echte
    /// Server prueft mit einem Zeitgeber nach 5 s; der Beispielserver beim naechsten Zugriff (Abholen, Melden, Ergebnis),
    /// fuer den Client sieht es gleich aus.
    func empfangPruefen(_ id: String, _ jetztZeit: Date) {
        guard let bis = bestaetigenBis[id], bis <= jetztZeit else { return }
        bestaetigenBis[id] = nil
        guard let v = vergaben[id], auftrag(id)?.status == .laeuft, ergebnisse[id] == nil else { return }
        vergaben[id] = nil
        entzogen[id] = v.bearbeiter
        _ = aktualisiereAuftrag(id) {
            $0.status = .wartet; $0.bearbeiter = nil; $0.fortschritt = 0
            $0.meldung = "Umwandler hat den Empfang nicht bestaetigt, wartet wieder"
        }
    }

    /// `PUT /auftraege/{id}/ergebnis`: die hochgeladene Datei (hier nur ihre Groesse) als neue Fassung.
    /// Ablage bestimmt der Server: `.umwandlungen/` neben dem Original. Ein zweites Hochladen ersetzt
    /// das erste Ergebnis; der Auftrag bleibt `laeuft`, bis der Umwandler `fertig` meldet.
    public func nimmErgebnis(_ id: String, groesse: Int, bearbeiter: String) throws -> Datei {
        let a = try zugeteilt(id, bearbeiter)
        guard groesse > 0 else { throw fehler(400, .ungueltigeAnfrage, "Ergebnis ist leer.") }
        guard let o = a.dateiId.flatMap({ dateien[$0] }), let ort = o.speicherorte.first else {
            throw ungueltig("datei_id", Meldung("original_weg"))
        }
        if let alt = ergebnisse[id] {
            dateien[alt] = nil
            bestand[o.titelId]?.fassungen.removeAll { $0 == alt }
        }
        let ordner = ort.pfad.split(separator: "/").dropLast().joined(separator: "/")
        let name = ort.pfad.split(separator: "/").last.map(String.init) ?? o.id
        let stamm = name.split(separator: ".").dropLast().joined(separator: ".")
        let zusatz = a.art == .tonUmwandeln ? "Ton \(Self.codecName(a.ziel?.audio?.rawValue ?? "eac3"))" : "\(Int((a.ziel?.bildrate ?? 60).rounded())) fps"
        let endung = a.art == .tonUmwandeln ? "mka" : "mp4"
        let did = try uebernimm(a, pfad: (ordner.isEmpty ? "" : ordner + "/") + ".umwandlungen/\(stamm) [\(zusatz)].\(endung)")
        ergebnisse[id] = did
        vergaben[id] = (bearbeiter, Date().addingTimeInterval(300))
        return dateien[did]!
    }

    /// Ergebnis einlesen wie der Scanner (docs/umwandler.md 4.3): neue Datei des Titels.
    func uebernimm(_ a: Auftrag, pfad: String) throws -> String {
        guard let oid = a.dateiId, let o = dateien[oid], let ort = o.speicherorte.first else {
            throw ungueltig("datei_id", Meldung("original_weg"))
        }
        guard !pfad.hasSuffix(".teil"), !pfad.contains("..") else { throw ungueltig("ergebnis_pfad", Meldung("teil_nicht_in_quelle", ["pfad": .text(pfad)])) }
        let id = "dat-\(Self.ziffern(zaehler + 1, 4))"
        zaehler += 1
        let datei: Datei
        switch a.art {
        case .tonUmwandeln:
            let codec = a.ziel?.audio ?? .eac3
            let spuren = o.technik.audio.filter { a.ziel?.spuren?.contains($0.spur) ?? true }
            let audio = spuren.enumerated().map { n, s in AudioSpur(spur: n + 1, codec: codec, kanaele: min(s.kanaele ?? 6, 8), sprache: s.sprache, standard: n == 0) }
            let groesse = Int64((o.technik.dauer ?? 0) * 96_000) * Int64(max(audio.count, 1))
            datei = Datei(id: id, titelId: o.titelId, art: .mka, rolle: .umwandlung, abgeleitetVon: o.id, herkunft: .umwandler,
                          bezeichnung: "Ton \(audio.compactMap(\.sprache).joined(separator: "/")) \(Self.codecName(codec.rawValue))", groesse: groesse,
                          speicherorte: [Speicherort(id: "so-\(id.dropFirst(4))", quelleId: ort.quelleId, pfad: pfad, groesse: groesse, zuletztGesehen: jetzt(), erreichbar: true)],
                          technik: Technik(dauer: o.technik.dauer, bitrate: 768_000, container: "mka", video: nil, audio: audio, untertitel: []))
        default:
            let rate = a.ziel?.bildrate ?? o.technik.video?.bildrate ?? 0
            var v = o.technik.video!
            v.bildrate = rate
            v.codec = a.ziel?.video ?? .hevc
            v.hdr = v.hdr.contains(.sdr) ? [.sdr] : [.hdr10]   // DV und HDR10+ gehen verloren
            let deckel = v.hoehe >= 2160 ? 40_000_000 : v.hoehe >= 1080 ? 16_000_000 : 8_000_000
            let bitrate = min(Int(Double(o.technik.bitrate ?? deckel) * 1.6), deckel)
            let kopierbar: Set<AudioCodec> = [.ac3, .eac3, .aac]
            let audio = o.technik.audio.filter { kopierbar.contains($0.codec) }.enumerated().map { n, s in
                AudioSpur(spur: n + 1, codec: s.codec, kanaele: s.kanaele, sprache: s.sprache, standard: n == 0)
            }
            let groesse = Int64(Double(bitrate) * (o.technik.dauer ?? 0) / 8)
            datei = Datei(id: id, titelId: o.titelId, art: .mp4, rolle: .umwandlung, abgeleitetVon: o.id, herkunft: .umwandler,
                          bezeichnung: "\(Int(rate.rounded()))p geglaettet", groesse: groesse,
                          speicherorte: [Speicherort(id: "so-\(id.dropFirst(4))", quelleId: ort.quelleId, pfad: pfad, groesse: groesse, zuletztGesehen: jetzt(), erreichbar: true)],
                          technik: Technik(dauer: o.technik.dauer, bitrate: bitrate, container: "mp4", video: v, audio: audio, untertitel: []))
        }
        dateien[id] = datei
        bestand[o.titelId]?.fassungen.append(id)
        if let i = quellen.firstIndex(where: { $0.id == ort.quelleId }) { quellen[i].dateien = (quellen[i].dateien ?? 0) + 1 }
        geaendert(uris(o.titelId) + ["mediathek://dateien/\(id)/sidecar"])
        melde(.titelGeaendert, ["titel_id": .text(o.titelId)])
        return id
    }

    /// `DELETE /auftraege/{id}`.
    public func brichAb(_ id: String) throws -> Auftrag {
        guard let a = auftrag(id) else { throw fehler(404, .nichtGefunden, Meldung("auftrag_unbekannt", ["auftrag_id": .text(id)])) }
        guard a.status == .wartet || a.status == .laeuft else { throw fehler(409, .auftragBeendet, Meldung("auftrag_schon_beendet", ["auftrag_id": .text(id), "status": .text(a.status.rawValue)])) }
        vergaben[id] = nil
        ergebnisse[id] = nil
        return aktualisiereAuftrag(id) { $0.status = .abgebrochen; $0.beendetAm = jetzt() }!
    }

    /// `POST /auftraege/{id}/wiederholen`: nach `fehler` oder `abgebrochen` die Anlage neu anlegen; ein
    /// gleicher offener Auftrag kommt zurueck (`neu: false`).
    public func wiederhole(_ id: String) throws -> (Auftrag, neu: Bool) {
        guard let a = auftrag(id) else { throw fehler(404, .nichtGefunden, Meldung("auftrag_unbekannt", ["auftrag_id": .text(id)])) }
        guard a.status == .fehler || a.status == .abgebrochen else {
            throw fehler(409, .auftragNichtWiederholbar, Meldung("auftrag_nicht_wiederholbar", ["auftrag_id": .text(id), "status": .text(a.status.rawValue)]))
        }
        if let offen = auftraege.first(where: { ($0.status == .wartet || $0.status == .laeuft) && $0.art == a.art && $0.dateiId == a.dateiId && $0.ziel == a.ziel && $0.parameter == a.parameter }) {
            return (offen, false)
        }
        let e = W.AuftragAnlegenEingabe(art: a.art, titelId: a.titelId, dateiId: a.dateiId, ziel: a.ziel, parameter: a.parameter)
        return (try legeAuftragAn(e), true)
    }
}
