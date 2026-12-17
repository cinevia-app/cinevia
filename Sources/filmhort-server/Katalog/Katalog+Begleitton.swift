import FilmhortKern
import FilmhortProtokoll

/// Begleitton (Auftrag Server 70, docs/server.md "Begleitton"): Spuren in DTS, DTS-HD oder TrueHD einer Fassung einmal
/// als E-AC-3 in einer Tondatei (`.mka`) neben dem Original. Der Umwandler rechnet und prueft (docs/umwandler.md 13),
/// der Server bereitet vor, nimmt an und liefert aus.
///
/// Die Tondatei ist **keine Fassung**: sie steht in der eigenen Tabelle `begleitton` und hat eine Kennung ab
/// `dat-1000000001`, damit sie in keiner Liste, keinem Doppel und keinem Titel auftaucht. `GET /dateien/{id}` und
/// `/stream` kennen sie; die Fassung fuehrt ihre Spuren ab 20001 in `technik.audio` hinter den eigenen, solange sie
/// gueltig ist (Groesse, Aenderungszeit, Playlist und, wenn bekannt, Pruefsumme des Originals wie beim Rechnen).
extension Katalog {
    /// Kennungen der Tondateien: `dat-<Basis + Zeile>`.
    static let begleittonBasis: Int64 = 1_000_000_000
    static func istBegleitton(_ n: Int64) -> Bool { n > begleittonBasis }
    static let begleittonCodecs: [AudioCodec] = tonQuellen
    /// Codecs, die als gleichwertiger Ersatz einer DTS-Spur derselben Sprache gelten.
    static let begleittonErsatz: [AudioCodec] = [.ac3, .eac3, .aac, .flac, .pcm, .opus, .alac]

    /// Stand des Originals, gegen den eine Tondatei gilt.
    struct Begleittonquelle: Codable, Sendable, Equatable {
        var groesse: Int64
        var geaendert: Int64
        var playlist: String
        var sha256: String?

        func passt(_ jetzt: Begleittonquelle) -> Bool {
            guard groesse == jetzt.groesse, geaendert == jetzt.geaendert, playlist == jetzt.playlist else { return false }
            if let a = sha256, let b = jetzt.sha256 { return a == b }
            return true
        }

        var json: JSONWert {
            var o: [String: JSONWert] = ["groesse": .ganz(Int(groesse)), "geaendert": .ganz(Int(geaendert)), "playlist": .text(playlist)]
            if let sha256 { o["sha256"] = .text(sha256) }
            return .objekt(o)
        }

        init(groesse: Int64, geaendert: Int64, playlist: String, sha256: String?) {
            self.groesse = groesse; self.geaendert = geaendert; self.playlist = playlist; self.sha256 = sha256
        }

        init?(_ w: JSONWert?) {
            guard let o = w?.objekt, let g = o["groesse"]?.ganz, let z = o["geaendert"]?.ganz else { return nil }
            self.init(groesse: Int64(g), geaendert: Int64(z), playlist: o["playlist"]?.text ?? "", sha256: o["sha256"]?.text)
        }
    }

    func begleittonTabelle() throws {
        try db.ausfuehren("""
            CREATE TABLE IF NOT EXISTS begleitton (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                fassung INTEGER NOT NULL,
                quelle TEXT NOT NULL,
                pfad TEXT NOT NULL,
                groesse INTEGER NOT NULL,
                geaendert INTEGER NOT NULL,
                technik TEXT NOT NULL,
                stand TEXT NOT NULL,
                pruefung TEXT,
                auftrag INTEGER,
                angelegt INTEGER NOT NULL,
                UNIQUE (quelle, pfad)
            );
            CREATE INDEX IF NOT EXISTS begleitton_fassung ON begleitton (fassung)
            """)
    }

    /// Stand des Originals einer Fassung jetzt (in der Sperre).
    func begleittonStandJetzt(_ fassung: Int64) throws -> Begleittonquelle? {
        let s = try db.anweisung("SELECT d.groesse, d.geaendert, f.playlist, d.sha256 FROM fassung f JOIN datei d ON d.id = f.ort WHERE f.id = ?")
        s.binde(1, fassung)
        guard try s.zeile() else { return nil }
        return Begleittonquelle(groesse: s.zahl(0), geaendert: s.zahl(1), playlist: s.text(2), sha256: s.textOderNil(3))
    }

    struct BegleittonZeile: Sendable {
        var id: Int64
        var fassung: Int64
        var quelle: String
        var pfad: String
        var groesse: Int64
        var geaendert: Int64
        var technik: Technik
        var stand: Begleittonquelle
        var pruefung: [String: JSONWert]?
        var auftrag: Int64?
        var kennung: String { Katalog.dateiKennung(Katalog.begleittonBasis + id) }
    }

    private func begleittonZeilen(_ wo: String, _ wert: Int64?) throws -> [BegleittonZeile] {
        let s = try db.anweisung("SELECT id, fassung, quelle, pfad, groesse, geaendert, technik, stand, pruefung, auftrag FROM begleitton \(wo) ORDER BY id DESC")
        if let wert { s.binde(1, wert) }
        var r: [BegleittonZeile] = []
        while try s.zeile() {
            guard let t = try? Self.ausJSON(Technik.self, s.text(6)), let q = try? Self.ausJSON(Begleittonquelle.self, s.text(7)) else { continue }
            r.append(BegleittonZeile(id: s.zahl(0), fassung: s.zahl(1), quelle: s.text(2), pfad: s.text(3), groesse: s.zahl(4), geaendert: s.zahl(5),
                                     technik: t, stand: q, pruefung: s.textOderNil(8).flatMap { try? Self.ausJSON([String: JSONWert].self, $0) },
                                     auftrag: s.zahlOderNil(9)))
        }
        return r
    }

    /// Die gueltige Tondatei einer Fassung (die neueste), in der Sperre. Gueltig: Original unveraendert und die Datei
    /// beim letzten Einlesen nicht vermisst.
    func begleittonGueltig(_ fassung: Int64) throws -> BegleittonZeile? {
        guard let jetzt = try begleittonStandJetzt(fassung) else { return nil }
        for z in try begleittonZeilen("WHERE fassung = ?", fassung) where z.stand.passt(jetzt) {
            let f = try db.anweisung("SELECT 1 FROM datei WHERE quelle = ? AND pfad = ? AND fehlt IS NOT NULL")
            f.binde(1, z.quelle); f.binde(2, z.pfad)
            if try f.zeile() { continue }
            return z
        }
        return nil
    }

    /// Spuren der gueltigen Tondatei fuer `technik.audio` der Fassung (in der Sperre).
    func begleittonSpuren(_ fassung: Int64) throws -> [AudioSpur] {
        try begleittonGueltig(fassung)?.technik.audio ?? []
    }

    /// `GET /dateien/{id}` einer Tondatei (in der Sperre).
    func begleittonDatei(_ n: Int64, erreichbar: [String: Bool]) throws -> Datei? {
        guard Self.istBegleitton(n), let z = try begleittonZeilen("WHERE id = ?", n - Self.begleittonBasis).first else { return nil }
        let t = try db.anweisung("SELECT titel FROM fassung WHERE id = ?")
        t.binde(1, z.fassung)
        guard try t.zeile() else { return nil }
        let namen = Dictionary(quellen.map { ($0.pfad, $0.id) }, uniquingKeysWith: { a, _ in a })
        let ort = Speicherort(id: Self.ortKennung(n), quelleId: namen[z.quelle] ?? "qu-?", pfad: z.pfad, groesse: z.groesse,
                              erreichbar: erreichbar[z.quelle] == true)
        var technik = z.technik
        technik.container = .mka
        return Datei(id: z.kennung, titelId: Self.titelKennung(t.zahl(0)), art: .mka, rolle: .begleitton, abgeleitetVon: Self.dateiKennung(z.fassung),
                     herkunft: .umwandler, bezeichnung: "Begleitton E-AC-3", groesse: z.groesse, speicherorte: [ort], technik: technik)
    }

    /// Ort einer Tondatei (Stream).
    func begleittonOrt(_ n: Int64) throws -> Ort? {
        guard Self.istBegleitton(n) else { return nil }
        let z = try db.mitSperre { try begleittonZeilen("WHERE id = ?", n - Self.begleittonBasis).first }
        guard let z else { return nil }
        return innerhalb(Ort(id: n, quelle: z.quelle, pfad: z.pfad, groesse: UInt64(z.groesse), geaendert: z.geaendert,
                             vollerPfad: z.quelle + "/" + z.pfad, quellpfad: z.quelle))
    }

    // MARK: Auftrag

    /// Soll `ton_umwandeln` ein Begleitton werden? Ja, ausser `parameter.kopie: true`, `begleitton: false` oder ein
    /// anderes Ziel als E-AC-3 (`ziel.audio: flac` bleibt die ganze Kopie wie bisher).
    static func begleittonGewuenscht(_ a: AuftragAnlage) -> Bool {
        guard a.art == .tonUmwandeln else { return false }
        if let z = a.ziel?.audio, z != .eac3 { return false }
        if let b = a.parameter?["begleitton"]?.bool { return b }
        return a.parameter?["kopie"]?.bool != true
    }

    /// Spuren, die einen Begleitton brauchen: DTS, DTS-HD, TrueHD, deren Sprache keine gleichwertige abspielbare Spur hat
    /// (andere Spur derselben Sprache in einem Ersatz-Codec mit mindestens so vielen Kanaelen, hoechstens 6 verlangt).
    static func begleittonBetroffen(_ t: Technik) -> [AudioSpur] {
        t.audio.filter { s in
            guard begleittonCodecs.contains(s.codec), s.spur < AudioSpur.ersteBegleitSpur else { return false }
            let noetig = min(s.kanaele ?? 6, 6)
            return !t.audio.contains { o in
                o.spur != s.spur && o.spur < AudioSpur.ersteBegleitSpur && begleittonErsatz.contains(o.codec) && o.sprache == s.sprache
                    && (o.kanaele ?? 2) >= noetig && o.bezeichnung?.lowercased().contains("kommentar") != true
            }
        }
    }

    /// Vor `auftragAnlegen`: Spuren, ihre PIDs bzw. Stellen, Laufzeit, Stand des Originals und bei Abbildern die Teile
    /// des Titelstroms (PlayItems: Bytes, IN, OUT, Beginn, Einstiege) in `parameter`.
    func begleittonVorbereiten(_ a: AuftragAnlage) async throws -> AuftragAnlage {
        let (fassung, ort, technik, stand) = try db.mitSperre { () throws -> (Int64, Ort, Technik, Begleittonquelle) in
            let (f, _, t) = try fassungFuer(a)
            guard !Self.istBegleitton(f) else { throw AuftragsFehler.ungueltig(feld: "datei_id", meldung: Meldung("begleitton_von_begleitton")) }
            guard let o = try orte("SELECT d.id, d.quelle, d.pfad, d.groesse, d.geaendert FROM datei d JOIN fassung f ON f.ort = d.id WHERE f.id = ?", f).first,
                  let s = try begleittonStandJetzt(f) else {
                throw AuftragsFehler.ungueltig(feld: "datei_id", meldung: Meldung("original_weg"))
            }
            return (f, o, t, s)
        }
        var p = a.parameter ?? [:]
        let abbild = [.iso, .img].contains(technik.container)
        // Dateien nur MKV: ihre Zeit beginnt bei 0, wie die der Tondatei (eine lose M2TS beginnt bei ihrer ersten PTS)
        if !abbild, technik.container != .mkv {
            throw AuftragsFehler.ungueltig(feld: "datei_id", meldung: Meldung("begleitton_nicht_moeglich", ["grund": .text("nur Blu-ray-Abbilder und MKV")]))
        }
        if abbild, technik.playlist?.name.lowercased().hasSuffix(".mpls") != true {
            throw AuftragsFehler.ungueltig(feld: "datei_id", meldung: Meldung("begleitton_nicht_moeglich", ["grund": .text("nur Blu-ray-Playlists, keine DVD")]))
        }
        guard let a0 = a.ziel?.audio ?? .eac3 as AudioCodec?, a0 == .eac3 else {
            throw AuftragsFehler.ungueltig(feld: "ziel.audio", meldung: Meldung("begleitton_nur_eac3"))
        }
        // Spuren
        var spuren: [AudioSpur]
        if let gewuenscht = p["spuren"] {
            guard let l = gewuenscht.liste?.compactMap(\.ganz), l.count == gewuenscht.liste?.count, !l.isEmpty else {
                throw AuftragsFehler.ungueltig(feld: "parameter.spuren", meldung: Meldung("spurliste"))
            }
            spuren = try l.map { n in
                guard let s = technik.audio.first(where: { $0.spur == n }) else {
                    throw AuftragsFehler.ungueltig(feld: "parameter.spuren", meldung: Meldung("spur_unbekannt", ["spur": .ganz(n)]))
                }
                return s
            }
            spuren = spuren.filter { $0.codec != .eac3 }
        } else {
            spuren = Self.begleittonBetroffen(technik)
        }
        guard !spuren.isEmpty else { throw AuftragsFehler.ungueltig(feld: "parameter.spuren", meldung: Meldung("keine_spur_umwandeln")) }
        guard let dauer = technik.dauer, dauer > 0 else {
            throw AuftragsFehler.ungueltig(feld: "datei_id", meldung: Meldung("begleitton_nicht_moeglich", ["grund": .text("Laufzeit unbekannt")]))
        }
        p["begleitton"] = .bool(true)
        p["kopie"] = nil
        p["spuren"] = .liste(spuren.map { .ganz($0.spur) })
        p["spurinfo"] = .liste(spuren.map { s in
            var o: [String: JSONWert] = ["spur": .ganz(s.spur), "codec": .text(s.codec.rawValue)]
            if let k = s.kanaele { o["kanaele"] = .ganz(k) }
            if let l = s.sprache { o["sprache"] = .text(l) }
            if let b = s.bezeichnung { o["bezeichnung"] = .text(b) }
            if abbild { o["pid"] = .ganz(s.spur) } else if let i = technik.audio.firstIndex(where: { $0.spur == s.spur }) { o["index"] = .ganz(i) }
            return .objekt(o)
        })
        p["dauer"] = .zahl((dauer * 1000).rounded() / 1000)
        p["quelle"] = stand.json
        if abbild, let playlist = technik.playlist {
            do { p["teile"] = try await Self.begleittonTeile(pfad: ort.vollerPfad, playlist: playlist.name) } catch let f as AuftragsFehler {
                throw f
            } catch {
                throw AuftragsFehler.ungueltig(feld: "datei_id", meldung: Meldung("begleitton_nicht_moeglich", ["grund": .text("\(error)")]))
            }
        }
        var r = a
        r.dateiId = Self.dateiKennung(fassung)
        r.parameter = p
        r.ziel = Umwandlungsziel(container: .mka, audio: .eac3)
        return r
    }

    /// Teile des Titelstroms einer Playlist: je PlayItem Bytes im `/titelstrom`, IN und OUT (90 kHz, Zeit des Clips),
    /// Beginn in der Playlist und Einstiege (EP-Map der Videospur, etwa alle 30 s) als `[pts, byte]`.
    static func begleittonTeile(pfad: String, playlist name: String) async throws -> JSONWert {
        let dateien = try await AbbildDateien.oeffnen(try await Abbild.oeffnen(try LokaleDatei(pfad: pfad)))
        let disc = try await BlurayDisc.open(dateien)
        guard let pl = disc.playlists.first(where: { $0.name.lowercased() == name.lowercased() }) else {
            throw AuftragsFehler.ungueltig(feld: "datei_id", meldung: Meldung("playlist_unbekannt", ["playlist": .text(name)]))
        }
        let strom = try await Titelstrom.bluray(dateien, disc, playlist: pl)
        var start: Int64 = 0
        var r: [JSONWert] = []
        for t in strom.teile {
            let ein = Int64(t.inZeit) * 2, aus = Int64(t.outZeit) * 2
            var marken: [JSONWert] = []
            if let ci = try await disc.clipInfo(t.clip),
               let video = ci.streams.first(where: { $0.kind == .video })?.pid ?? ci.entryPoints.keys.min(), let eps = ci.entryPoints[video] {
                var letzte: Int64?
                for ep in eps where letzte.map({ ep.pts - $0 >= 30 * 90_000 }) ?? true || ep == eps.last {
                    guard let b = t.lage(UInt64(ep.spn) * 192) else { continue }
                    marken.append(.liste([.ganz(Int(ep.pts)), .ganz(Int(b))]))
                    letzte = ep.pts
                }
            }
            r.append(.objekt(["von": .ganz(Int(t.von)), "bis": .ganz(Int(t.von + t.laenge)), "ein": .ganz(Int(ein)), "aus": .ganz(Int(aus)),
                              "start": .ganz(Int(start)), "clip": .text(t.clip), "marken": .liste(marken)]))
            start += aus - ein
        }
        return .liste(r)
    }

    /// Name der Tondatei neben dem Original: `<Stamm>.p<Playlist>.eac3.mka` bzw. `<Stamm>.eac3.mka`.
    static func begleittonPfad(original: String, playlist: String) -> String {
        var stamm = original
        if let p = stamm.lastIndex(of: "."), p > (stamm.lastIndex(of: "/") ?? stamm.startIndex) { stamm = String(stamm[..<p]) }
        let n = playlist.lowercased().hasSuffix(".mpls") ? Int(playlist.prefix { $0 != "." }) : nil
        return stamm + (n.map { ".p\($0)" } ?? "") + ".eac3.mka"
    }

    /// Ergebnis pruefen: nur E-AC-3, eine Spur je bestellter Spur.
    static func begleittonPruefen(_ t: Technik, _ anlage: AuftragAnlage) -> Meldung? {
        let soll = anlage.parameter?["spuren"]?.liste?.count ?? 0
        guard t.video == nil, t.audio.count == soll, t.audio.allSatisfy({ $0.codec == .eac3 }) else {
            return Meldung("begleitton_ergebnis", ["soll": .ganz(soll), "ist": .ganz(t.audio.count)])
        }
        return nil
    }

    /// Die Tondatei (schon an ihrem Platz) eintragen: Spuren ab 20001 mit `datei_id` und `abgeleitet_von`.
    func begleittonAnnehmen(_ z: ErgebnisZiel, _ e: Technikleser.Ergebnis, info: Posix.Dateiinfo, jetzt: Int64) throws -> Datei {
        let n = try db.mitSperre { () throws -> Int64 in
            try db.transaktion {
                let quellen = z.anlage.parameter?["spurinfo"]?.liste ?? []
                let jetzt0 = try begleittonStandJetzt(z.original)
                let stand = Begleittonquelle(z.anlage.parameter?["quelle"]) ?? jetzt0 ?? Begleittonquelle(groesse: 0, geaendert: 0, playlist: "", sha256: nil)
                let d = try db.anweisung("""
                    INSERT INTO begleitton (fassung, quelle, pfad, groesse, geaendert, technik, stand, pruefung, auftrag, angelegt)
                    VALUES (?, ?, ?, ?, ?, '{}', ?, ?, ?, ?)
                    ON CONFLICT (quelle, pfad) DO UPDATE SET fassung = excluded.fassung, groesse = excluded.groesse, geaendert = excluded.geaendert,
                        stand = excluded.stand, pruefung = excluded.pruefung, auftrag = excluded.auftrag, angelegt = excluded.angelegt
                    """)
                d.binde(1, z.original); d.binde(2, z.quellpfad); d.binde(3, z.pfad); d.binde(4, Int64(info.groesse)); d.binde(5, info.geaendert)
                d.binde(6, try Self.json(stand)); d.binde(7, try z.pruefung.map { try Self.json($0) }); d.binde(8, z.auftrag); d.binde(9, jetzt)
                try d.fertig()
                let o = try db.anweisung("SELECT id FROM begleitton WHERE quelle = ? AND pfad = ?")
                o.binde(1, z.quellpfad); o.binde(2, z.pfad)
                _ = try o.zeile()
                let id = o.zahl(0)
                let kennung = Self.dateiKennung(Self.begleittonBasis + id)
                var t = e.technik
                t.container = .mka
                t.audio = t.audio.enumerated().map { k, s in
                    let q = k < quellen.count ? quellen[k].objekt : nil
                    let name = q?["bezeichnung"]?.text ?? q?["codec"]?.text.map { ($0 == "dtshd" ? "DTS-HD" : $0 == "truehd" ? "TrueHD" : $0.uppercased()) }
                    return AudioSpur(spur: AudioSpur.ersteBegleitSpur + k, codec: s.codec, kanaele: s.kanaele,
                                     sprache: q?["sprache"]?.text ?? s.sprache,
                                     bezeichnung: (name.map { $0 + " " } ?? "") + "(Begleitton E-AC-3)",
                                     dateiId: kennung, abgeleitetVon: q?["spur"]?.ganz)
                }
                let u = try db.anweisung("UPDATE begleitton SET technik = ? WHERE id = ?")
                u.binde(1, try Self.json(t)); u.binde(2, id)
                try u.fertig()
                // Ergebnis: die Tondatei und die Kurzfassung der Selbstpruefung
                let a = try db.anweisung("UPDATE auftrag SET ergebnis = ?, ergebnis_ziel = NULL, ergebnis_info = ?, meldung = 'Ergebnis angenommen', meldung_code = NULL, meldung_werte = NULL WHERE id = ?")
                a.binde(1, Self.begleittonBasis + id)
                a.binde(2, try z.pruefung.map { try Self.json(Auftrag.Ergebnis(pruefung: $0)) })
                a.binde(3, z.auftrag)
                try a.fertig()
                return Self.begleittonBasis + id
            }
        }
        vergessen(titel: [z.titel])
        ereignisse?.senden(.titelGeaendert, ["titel_id": .text(Self.titelKennung(z.titel))])
        if let a = try auftrag(z.auftrag) { melde(a) }
        let erreichbar = erreichbarkeit()
        guard let d = try db.mitSperre({ try begleittonDatei(n, erreichbar: erreichbar) }) else { throw AuftragsFehler.nichtGefunden }
        return d
    }

    /// Tondateien, die nicht mehr gelten (Original geaendert oder weg): die Datei bleibt liegen, sie wird als verwaist
    /// gemeldet (wie eine Sidecar ohne Datei). `fassung` nil: die Fassung gibt es nicht mehr.
    struct BegleittonVerwaist: Sendable, Equatable { var kennung: String; var quelle: String; var pfad: String; var fassung: String?; var grund: String }

    func begleittonVerwaist() throws -> [BegleittonVerwaist] {
        try db.mitSperre {
            var r: [BegleittonVerwaist] = []
            var gueltig: [Int64: Int64] = [:]
            for z in try begleittonZeilen("", nil) {
                guard let jetzt = try begleittonStandJetzt(z.fassung) else {
                    r.append(.init(kennung: z.kennung, quelle: z.quelle, pfad: z.pfad, fassung: nil, grund: "fassung_weg")); continue
                }
                if !z.stand.passt(jetzt) {
                    r.append(.init(kennung: z.kennung, quelle: z.quelle, pfad: z.pfad, fassung: Self.dateiKennung(z.fassung), grund: "original_geaendert"))
                } else if gueltig[z.fassung] != nil {
                    r.append(.init(kennung: z.kennung, quelle: z.quelle, pfad: z.pfad, fassung: Self.dateiKennung(z.fassung), grund: "ersetzt"))
                } else {
                    gueltig[z.fassung] = z.id
                }
            }
            return r.sorted { $0.pfad < $1.pfad }
        }
    }
}
