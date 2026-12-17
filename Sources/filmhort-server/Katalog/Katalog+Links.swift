import FilmhortProtokoll

/// Links in den Quellen merken und nennen (Server-Sitzung 62, Auftrag 56 Punkt 2; Regeln in Linkregel.swift).
extension Katalog {
    static let verlinktMeta = "verlinkt"

    /// Beim Oeffnen: die Links des letzten Einlesens aus `meta`, damit Dateien hinter verfolgten Links schon vor dem
    /// ersten Einlesen ausgeliefert werden und der Beobachter die verlinkten Ordner kennt.
    func verlinktLaden() {
        guard let text = try? db.meta(Self.verlinktMeta),
              let v = try? Self.ausJSON([String: [Verlinkt]].self, text) else { return }
        db.mitSperre { verlinkt = v }
    }

    /// Nach dem Durchlauf der Quellen: die gefundenen Links je Quelle merken (nil: Quelle nicht erreichbar, ihr Stand
    /// bleibt), bei einem Unterordner nur die darin ersetzen. Schreibt `meta` und das Log nur, wenn sich etwas
    /// geaendert hat (ein Lauf ohne Aenderung schreibt nichts, Server-Sitzung 42).
    func linksMerken(_ funde: [(Quelle, [Verlinkt]?)], unterordner: String?, alle: [Quelle]? = nil) throws {
        let (alt, neu) = db.mitSperre { () -> ([String: [Verlinkt]], [String: [Verlinkt]]) in
            let alt = verlinkt
            var neu = alt
            for (q, links) in funde {
                guard let links else { continue }
                if let u = unterordner {
                    neu[q.pfad] = ((alt[q.pfad] ?? []).filter { !Self.liegtUnter($0.pfad, u) } + links).sorted { $0.pfad < $1.pfad }
                } else {
                    neu[q.pfad] = links.sorted { $0.pfad < $1.pfad }
                }
                if neu[q.pfad]?.isEmpty == true { neu[q.pfad] = nil }
            }
            // Quellen, die es nicht mehr gibt (nur bei einem vollen Lauf bekannt)
            if let alle { for k in neu.keys where !alle.contains(where: { $0.pfad == k }) { neu[k] = nil } }
            verlinkt = neu
            if alt != neu { titelSpeicher = nil }   // Verfuegbarkeit der Titel hinter einem Link
            return (alt, neu)
        }
        guard alt != neu else { return }
        let json = try Self.json(neu)
        try db.mitSperre {
            let s = try db.anweisung("INSERT OR REPLACE INTO meta VALUES (?, ?)")
            s.binde(1, Self.verlinktMeta); s.binde(2, json)
            try s.fertig()
        }
        for (q, links) in funde {
            guard links != nil else { continue }
            let vorher = Set((alt[q.pfad] ?? []).map { "\($0.pfad)|\($0.ziel)|\($0.grund?.rawValue ?? "")" })
            let frisch = (neu[q.pfad] ?? []).filter { !vorher.contains("\($0.pfad)|\($0.ziel)|\($0.grund?.rawValue ?? "")") }
            let gefolgt = frisch.filter { $0.grund == nil }
            if !gefolgt.isEmpty {
                logger.notice("Quelle \(q.name): \(gefolgt.count) Links verfolgt: \(gefolgt.prefix(5).map { "\($0.pfad) -> \($0.ziel)" }.joined(separator: ", "))\(gefolgt.count > 5 ? ", ..." : "")")
            }
            for (grund, l) in Dictionary(grouping: frisch.filter { $0.grund != nil }, by: { $0.grund! }).sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
                logger.warning("Quelle \(q.name): \(l.count) Links nicht verfolgt (\(Self.linkGrundText(grund))): \(l.prefix(5).map { "\($0.pfad) -> \($0.ziel)" }.joined(separator: ", "))\(l.count > 5 ? ", ..." : "")")
            }
        }
    }

    static func linkGrundText(_ g: Linkregel.Grund) -> String {
        switch g {
        case .ausserhalb: "Ziel ausserhalb der Quellen, linksNachAussen ist aus"
        case .gesperrt: "Ziel ist das Datenverzeichnis oder ein Systemordner"
        case .fremderEigentuemer: "Link gehoert weder root noch dem Server noch dem Eigentuemer der Quelle"
        case .schleife: "Schleife"
        case .zielFehlt: "Ziel fehlt; Dateien dahinter bleiben im Katalog"
        }
    }

    /// Volle Pfade der Ordner-Links, denen das letzte Einlesen gefolgt ist (fuer Beobachter, Inhalt, Scan).
    var gefolgteOrdner: Set<String> {
        Set(db.mitSperre { verlinkt }.flatMap { q, links in links.filter { $0.ordner && $0.grund == nil }.map { q + "/" + $0.pfad } })
    }

    /// Liegt die Datei `pfad` (relativ) der Quelle `quelle` hinter einem Link, dessen Ziel beim letzten Einlesen
    /// fehlte? Ohne Sperre (Aufrufer haelt sie oder liest nur).
    func hinterLinkOhneZiel(quelle: String, pfad: String) -> Bool {
        (verlinkt[quelle] ?? []).contains { $0.grund == .zielFehlt && pfad != $0.pfad && Self.liegtUnter(pfad, $0.pfad) }
    }

    /// Ist die Quelle der Datei da, und, wenn die Datei hinter einem Ordner-Link liegt, auch dessen Ziel (jetzt
    /// nachgesehen, nicht der Stand des letzten Einlesens)? Sonst antwortet die Auslieferung 503
    /// `quelle_nicht_erreichbar` statt 404: die Platte hinter dem Link ist nur gerade nicht eingehaengt.
    func quelleErreichbar(_ o: Ort) -> Bool {
        guard Posix.info(o.quellpfad)?.istVerzeichnis == true else { return false }
        let l = db.mitSperre { verlinkt[o.quellpfad] } ?? []
        return !l.contains { $0.ordner && o.pfad != $0.pfad && Self.liegtUnter(o.pfad, $0.pfad) && Posix.info(o.quellpfad + "/" + $0.pfad) == nil }
    }

    /// `Quelle.links` fuer `GET /quellen`: `ziel` nur mit `mitZiel` (wie `wurzel`).
    func linksAuskunft(_ q: Quelle, mitZiel: Bool) -> [Quellenlink]? {
        let l = db.mitSperre { verlinkt[q.pfad] } ?? []
        guard !l.isEmpty else { return nil }
        return l.map { Quellenlink(pfad: $0.pfad, ziel: mitZiel ? $0.ziel : nil, art: $0.ordner ? .ordner : .datei, verfolgt: $0.grund == nil,
                                 grund: ($0.grund?.rawValue).map(QuellenlinkGrund.init(rawValue:))) }
    }
}
