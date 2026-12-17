import FilmhortMCP
import FilmhortProtokoll

/// Einfuehrung per MCP (Auftrag 87): Werkzeug `zustand`, Prompts `cinevia_einfuehrung` und `cinevia_fehlersuche`,
/// Hilfe-Ressourcen `cinevia://hilfe/{thema}` (Texte in `Hilfe`). Alles mit dem Recht lesen und ohne Geheimnisse.

/// Ausgabe von `zustand` (Schema `Werkzeugdaten.zustand`).
struct Zustand: Codable, Sendable {
    struct QuelleKurz: Codable, Sendable {
        var id: String
        var name: String
        var erreichbar: Bool
        var dateien: Int?
    }

    struct Begleitton: Codable, Sendable {
        var automatisch: Bool
        var mit: Int
        var betroffen: Int
    }

    var version: String
    var einrichtung: String
    var quellen: [QuelleKurz]
    var titel: Int
    var zuPruefen: Int?
    var kopplungenWartend: Int
    var begleitton: Begleitton?
    var hinweise: [Diagnose.Punkt]
    var naechsteSchritte: [String]

    enum CodingKeys: String, CodingKey {
        case version, einrichtung, quellen, titel, begleitton, hinweise
        case zuPruefen = "zu_pruefen", kopplungenWartend = "kopplungen_wartend", naechsteSchritte = "naechste_schritte"
    }

    /// Was als Naechstes sinnvoll ist, in der Reihenfolge, in der es den Nutzer weiterbringt.
    static func schritte(einrichtung: String, quellen: [QuelleKurz], titel: Int, zuPruefen: Int?, kopplungen: Int,
                         begleitton: Begleitton?, probleme: Int, sprache: String) -> [String] {
        let en = sprache == "en"
        var s: [String] = []
        if probleme > 0 {
            s.append(en ? "Fix the \(probleme) problem(s) under hinweise first (tool diagnose shows all checks; prompt cinevia_fehlersuche guides through it)."
                        : "Zuerst die \(probleme) Problem(e) unter hinweise beheben (Werkzeug diagnose zeigt alle Punkte; Prompt cinevia_fehlersuche fuehrt durch).")
        }
        if einrichtung == "offen" {
            s.append(en ? "Set up the server: open https://<host>.local:8443/web/ in a browser on the home network, create an access and choose the film folders (cinevia://hilfe/quellen)."
                        : "Server einrichten: im Browser im Heimnetz https://<rechner>.local:8443/web/ oeffnen, Zugang anlegen, Ordner mit den Filmen waehlen (cinevia://hilfe/quellen).")
        }
        if quellen.isEmpty {
            s.append(en ? "Add a source: choose the folder with the films in the browser under Sources (cinevia://hilfe/quellen)."
                        : "Quelle anlegen: im Browser unter Quellen den Ordner mit den Filmen waehlen (cinevia://hilfe/quellen).")
        } else if quellen.contains(where: { !$0.erreichbar }) {
            let namen = quellen.filter { !$0.erreichbar }.map(\.name).joined(separator: ", ")
            s.append(en ? "Source(s) not reachable: \(namen). Is the disk attached and mounted? (diagnose)"
                        : "Quelle(n) nicht erreichbar: \(namen). Platte angesteckt und eingehaengt? (diagnose)")
        } else if titel == 0 {
            s.append(en ? "No titles yet: wait for the scan or start it with quelle_scannen; if it stays empty the service user cannot read the folder (diagnose)."
                        : "Noch keine Titel: Einlesen abwarten oder mit quelle_scannen starten; bleibt es leer, kann der Dienstnutzer den Ordner nicht lesen (diagnose).")
        }
        if kopplungen > 0 {
            s.append(en ? "\(kopplungen) device(s) waiting to pair: show the code at https://<host>.local:8443/web/#/kopplung or with sudo cinevia-server kopplung (cinevia://hilfe/koppeln)."
                        : "\(kopplungen) Geraet(e) warten auf die Kopplung: Code unter https://<rechner>.local:8443/web/#/kopplung oder mit sudo cinevia-server kopplung (cinevia://hilfe/koppeln).")
        } else if titel > 0 {
            s.append(en ? "Pair a device: open the Cinevia app on Apple TV, iPhone, iPad or Mac and choose this server (cinevia://hilfe/koppeln)."
                        : "Geraet koppeln: Cinevia-App auf Apple TV, iPhone, iPad oder Mac oeffnen und diesen Server waehlen (cinevia://hilfe/koppeln).")
        }
        if let b = begleitton, b.betroffen > b.mit, !b.automatisch {
            s.append(en ? "\(b.betroffen - b.mit) version(s) have only DTS or TrueHD in a language: companion audio makes them playable everywhere (cinevia://hilfe/begleitton)."
                        : "\(b.betroffen - b.mit) Fassung(en) haben in einer Sprache nur DTS oder TrueHD: Begleitton macht sie ueberall abspielbar (cinevia://hilfe/begleitton).")
        }
        if let z = zuPruefen, z > 0 {
            s.append(en ? "\(z) title(s) to review (offene_zuordnungen)." : "\(z) Titel zu pruefen (offene_zuordnungen).")
        }
        return s
    }

    func text(_ sprache: String) -> String {
        let en = sprache == "en"
        let erreichbar = quellen.filter(\.erreichbar).count
        var z: [String] = []
        z.append("Cinevia \(version): " + (einrichtung == "fertig" ? (en ? "set up" : "eingerichtet") : (en ? "not set up yet" : "noch nicht eingerichtet"))
                 + (en ? ", \(quellen.count) source(s) (\(erreichbar) reachable), \(titel) title(s)"
                       : ", \(quellen.count) Quelle(n) (\(erreichbar) erreichbar), \(titel) Titel")
                 + (zuPruefen.map { en ? ", \($0) to review" : ", \($0) zu pruefen" } ?? "")
                 + (kopplungenWartend > 0 ? (en ? ", \(kopplungenWartend) device(s) waiting to pair" : ", \(kopplungenWartend) Geraet(e) warten auf Kopplung") : "")
                 + ".")
        if let b = begleitton, b.betroffen > 0 {
            z.append((en ? "Companion audio: \(b.mit) of \(b.betroffen) versions" : "Begleitton: \(b.mit) von \(b.betroffen) Fassungen")
                     + (b.automatisch ? (en ? ", automatic." : ", automatisch.") : (en ? ", automatic off." : ", automatisch aus.")))
        }
        for h in hinweise {
            z.append("- \(h.stand.rawValue): \(h.name): \(h.text)" + (h.naechsterSchritt.map { " -> \($0)" } ?? ""))
        }
        if !naechsteSchritte.isEmpty {
            z.append(en ? "Next steps:" : "Naechste Schritte:")
            z += naechsteSchritte.enumerated().map { "\($0.offset + 1). \($0.element)" }
        }
        return z.joined(separator: "\n")
    }
}

extension Katalog {
    /// Titel im Katalog (alle Arten), fuer `zustand`.
    func titelZahl() throws -> Int {
        try db.mitSperre {
            let s = try db.anweisung("SELECT count(*) FROM titel")
            return try s.zeile() ? Int(s.zahl(0)) : 0
        }
    }

    /// `begleittonStand` unter der Sperre (fuer `zustand`; die Uebersicht ruft ihn schon unter der Sperre).
    func begleittonStandAllein() throws -> Auftragsuebersicht.Begleittonstand {
        try db.mitSperre { try begleittonStand() }
    }
}

extension MCPWerkzeuge {
    func zustand(sprache: String) async throws -> Zustand {
        let k = katalog
        let lage = await diagnoseLage?()
        let eingerichtet: Bool = if let e = lage?.eingerichtet { e } else { (try? zugang?.eingerichtet(jetzt: Posix.jetzt)) ?? true }
        let quellen = try await self.quellen().map { Zustand.QuelleKurz(id: $0.id, name: $0.name, erreichbar: $0.erreichbar, dateien: $0.dateien) }
        let titel = try await imPool { try k.titelZahl() }
        let zuPruefen = try? await offene(.init(limit: 1)).gesamt
        let b = try? await imPool { try k.begleittonStandAllein() }
        let begleitton = b.map { Zustand.Begleitton(automatisch: $0.automatisch, mit: $0.mit, betroffen: $0.betroffen) }
        var hinweise: [Diagnose.Punkt] = []
        if let lage {
            let e = try await imPool { Diagnose.erheben(lage) }
            // Ohne Log-Auszug: der gehoert in diagnose (Recht verwalten)
            hinweise = e.punkte.filter { $0.stand != .ok && $0.bereich != "log" }
                .sorted { ($0.stand == .problem ? 0 : 1) < ($1.stand == .problem ? 0 : 1) }
                .map { p in
                    var p = p
                    p.text = Diagnose.schwaerzen(p.text)
                    p.naechsterSchritt = p.naechsterSchritt.map { Diagnose.schwaerzen($0) }
                    return p
                }
        }
        let kopplungen = lage?.kopplungen?.count ?? 0
        let einrichtung = eingerichtet ? "fertig" : "offen"
        let schritte = Zustand.schritte(einrichtung: einrichtung, quellen: quellen, titel: titel, zuPruefen: zuPruefen, kopplungen: kopplungen,
                                        begleitton: begleitton, probleme: hinweise.filter { $0.stand == .problem }.count, sprache: sprache)
        return Zustand(version: Produkt.version, einrichtung: einrichtung, quellen: quellen, titel: titel, zuPruefen: zuPruefen,
                       kopplungenWartend: kopplungen, begleitton: begleitton, hinweise: hinweise, naechsteSchritte: schritte)
    }
}

/// Sprache der Antwort: Argument `sprache`, sonst Accept-Language der Anfrage (`MCPAufrufer.sprache`), sonst de.
enum MCPSprache {
    static func waehle(_ argument: String?) -> String {
        Katalog.textsprache(parameter: argument, acceptLanguage: MCPAufrufer.acceptLanguage)
    }
}

/// Prompts nach Auftrag 87.
struct MCPPrompts: PromptQuelle {
    let w: MCPWerkzeuge
    init(_ w: MCPWerkzeuge) { self.w = w }

    static let einfuehrung = "cinevia_einfuehrung"
    static let fehlersuche = "cinevia_fehlersuche"
    static let spracheArgument = PromptArgument(name: "sprache", beschreibung: "de oder en (Vorgabe: Accept-Language, sonst de)")

    func prompts() async -> [Prompt] {
        [
            Prompt(name: Self.einfuehrung, titel: "Cinevia kennenlernen",
                   beschreibung: "Erklaert, was Cinevia ist und was hier moeglich ist, und nennt je nach Zustand des Servers die naechsten Schritte (einrichten, Quelle waehlen, Geraet koppeln, Begleitton).",
                   argumente: [Self.spracheArgument]),
            Prompt(name: Self.fehlersuche, titel: "Fehlersuche mit Cinevia",
                   beschreibung: "Fuehrt durch die Fehlersuche: diagnose, Probleme der Reihe nach beheben, bei Bedarf einen Fehlerbericht (bericht_erstellen) zum selbst Einreichen.",
                   argumente: [PromptArgument(name: "beschreibung", beschreibung: "Was nicht geht, in den Worten des Nutzers"), Self.spracheArgument]),
        ]
    }

    func hole(name: String, argumente: [String: String]) async throws -> PromptErgebnis {
        guard MCPAufrufer.token?.darf(.lesen) == true else { throw RPCFehler.ungueltigeParameter("Nicht angemeldet") }
        let sprache = MCPSprache.waehle(argumente["sprache"])
        let zustand = try? await w.zustand(sprache: sprache)
        let lage = zustand.map { "\n\n" + (sprache == "en" ? "Current state (tool zustand):\n" : "Aktueller Zustand (Werkzeug zustand):\n") + $0.text(sprache) } ?? ""
        let verwalten = MCPAufrufer.token?.darf(.verwalten) == true
        switch name {
        case Self.einfuehrung:
            return PromptErgebnis(beschreibung: sprache == "en" ? "Introduction to Cinevia" : "Einfuehrung in Cinevia",
                                  nachrichten: [PromptNachricht(.user, Self.einfuehrungText(sprache) + lage)])
        case Self.fehlersuche:
            return PromptErgebnis(beschreibung: sprache == "en" ? "Troubleshooting Cinevia" : "Fehlersuche bei Cinevia",
                                  nachrichten: [PromptNachricht(.user, Self.fehlersucheText(sprache, beschreibung: argumente["beschreibung"], verwalten: verwalten) + lage)])
        default:
            throw RPCFehler.ungueltigeParameter("Unbekannter Prompt: \(name)")
        }
    }

    static func themenListe(_ sprache: String) -> String {
        Hilfe.themen.map { "- \(Hilfe.uri($0.name)): \($0.kurz(sprache))" }.joined(separator: "\n")
    }

    static func einfuehrungText(_ sprache: String) -> String {
        if sprache == "en" {
            return """
                Please introduce me to Cinevia, the media server this MCP connection belongs to, and help me with the next steps. Answer in English, briefly and in plain words.

                What Cinevia is: an open media library server for the Raspberry Pi and Linux in the home network. It catalogues films, series, Blu-ray and DVD backups stored as files, matches them with Wikidata (TMDB optional), and delivers them unchanged to the Cinevia app on Apple TV, iPhone, iPad and Mac. It never transcodes on the server; an optional converter computes companion audio for DTS/TrueHD and converts DVDs. No account, no telemetry.

                What you (the assistant) can do here, depending on the token's rights: search the catalogue (titel_suchen, serien_auflisten), review and confirm matches (offene_zuordnungen, titel_pruefen, zuordnung_setzen, zuordnung_bestaetigen, only when I want it), manage converter jobs (auftraege_uebersicht, auftrag_anlegen), read and change settings, check for updates, and diagnose problems (diagnose, bericht_erstellen).

                How to proceed:
                1. Use the state below (or call the tool zustand) and explain it to me in two or three sentences.
                2. Suggest the next steps from naechste_schritte, one at a time, starting with the first. Ask before changing anything.
                3. For explanations read the help resources:
                \(themenListe(sprache))
                4. If something does not work, switch to the prompt cinevia_fehlersuche.
                Never show tokens or keys. Pairing codes only if I ask for them and the tool kopplungen_wartend is switched on.
                """
        }
        return """
            Bitte fuehre mich in Cinevia ein, den Medienserver, zu dem diese MCP-Verbindung gehoert, und hilf mir bei den naechsten Schritten. Antworte auf Deutsch, kurz und in einfachen Worten.

            Was Cinevia ist: ein offener Mediathek-Server fuer den Raspberry Pi und Linux im Heimnetz. Er katalogisiert Filme, Serien, Blu-ray- und DVD-Sicherungen als Dateien, gleicht sie mit Wikidata ab (TMDB optional) und liefert sie unveraendert an die Cinevia-App auf Apple TV, iPhone, iPad und Mac. Der Server rechnet nie um; ein optionaler Umwandler rechnet Begleitton fuer DTS/TrueHD und wandelt DVDs. Kein Konto, keine Telemetrie.

            Was du (der Assistent) hier kannst, je nach Rechten des Tokens: im Katalog suchen (titel_suchen, serien_auflisten), Zuordnungen pruefen und bestaetigen (offene_zuordnungen, titel_pruefen, zuordnung_setzen, zuordnung_bestaetigen, nur wenn ich es will), Auftraege des Umwandlers verwalten (auftraege_uebersicht, auftrag_anlegen), Einstellungen lesen und aendern, nach Aktualisierungen sehen und Probleme untersuchen (diagnose, bericht_erstellen).

            So gehst du vor:
            1. Nimm den Zustand unten (oder rufe das Werkzeug zustand) und erklaere ihn mir in zwei, drei Saetzen.
            2. Schlage die naechsten Schritte aus naechste_schritte vor, einen nach dem anderen, beginnend mit dem ersten. Frag, bevor du etwas aenderst.
            3. Fuer Erklaerungen lies die Hilfe-Ressourcen:
            \(themenListe(sprache))
            4. Geht etwas nicht, wechsle zum Prompt cinevia_fehlersuche.
            Zeig nie Tokens oder Schluessel. Kopplungscodes nur, wenn ich danach frage und das Werkzeug kopplungen_wartend eingeschaltet ist.
            """
    }

    static func fehlersucheText(_ sprache: String, beschreibung: String?, verwalten: Bool) -> String {
        let b = beschreibung.map { Diagnose.schwaerzen($0) }.flatMap { $0.isEmpty ? nil : $0 }
        if sprache == "en" {
            return """
                Please help me find and fix a problem with my Cinevia server. Answer in English, step by step.
                \(b.map { "\nWhat happens: \($0)\n" } ?? "\nAsk me first what I did, what I expected and what happened.\n")
                How to proceed:
                1. Call the tool diagnose (needs the right verwalten\(verwalten ? "" : "; this token does not have it: then ask me to run sudo cinevia-server diagnose on the server and paste the output")). It checks system, service, folders and permissions, network, Bonjour, storage and the latest log warnings.
                2. Go through the points with stand problem first, then hinweis. For each, explain the cause in one sentence and give the naechster_schritt as a concrete command or click. Wait for my answer before the next point; call diagnose again after a fix.
                3. Use the help resources when useful (e.g. cinevia://hilfe/koppeln if a device does not pair, cinevia://hilfe/quellen if titles are missing).
                4. If the problem remains, call bericht_erstellen with my description, show me the full text and the suggested title, and let me submit it myself at https://github.com/cinevia-app/cinevia/issues. Do not send anything yourself.
                Never show tokens, keys or pairing codes. Do not change settings or install updates without my explicit yes.
                """
        }
        return """
            Bitte hilf mir, ein Problem mit meinem Cinevia-Server zu finden und zu beheben. Antworte auf Deutsch, Schritt fuer Schritt.
            \(b.map { "\nWas passiert: \($0)\n" } ?? "\nFrag mich zuerst, was ich getan habe, was ich erwartet habe und was passiert ist.\n")
            So gehst du vor:
            1. Rufe das Werkzeug diagnose (braucht das Recht verwalten\(verwalten ? "" : "; dieses Token hat es nicht: dann bitte mich, am Server sudo cinevia-server diagnose auszufuehren und die Ausgabe einzufuegen")). Es prueft System, Dienst, Ordner und Rechte, Netz, Bonjour, Speicher und die letzten Warnungen im Log.
            2. Geh zuerst die Punkte mit stand problem durch, dann hinweis. Erklaere je Punkt die Ursache in einem Satz und nenne den naechster_schritt als konkreten Befehl oder Klick. Warte auf meine Antwort vor dem naechsten Punkt; nach einer Behebung diagnose erneut rufen.
            3. Nutze die Hilfe-Ressourcen, wo es passt (etwa cinevia://hilfe/koppeln, wenn ein Geraet nicht koppelt, cinevia://hilfe/quellen, wenn Titel fehlen).
            4. Bleibt das Problem, rufe bericht_erstellen mit meiner Beschreibung, zeig mir den ganzen Text und den Titelvorschlag und lass mich ihn selbst unter https://github.com/cinevia-app/cinevia/issues einreichen. Sende nichts selbst.
            Zeig nie Tokens, Schluessel oder Kopplungscodes. Aendere keine Einstellungen und spiele keine Aktualisierung ein ohne mein ausdrueckliches Ja.
            """
    }
}
