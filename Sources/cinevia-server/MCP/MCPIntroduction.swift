import CineviaMCP
import CineviaProtocol

/// Introduction via MCP (task 87): tool `status`, prompts `cinevia_introduction` and `cinevia_troubleshooting`,
/// help resources `cinevia://help/{topic}` (texts in `Help`). All with the permission read and without secrets.

/// Output of `status` (schema `ToolData.state`).
struct State: Codable, Sendable {
    struct SourceShort: Codable, Sendable {
        var id: String
        var name: String
        var reachable: Bool
        var files: Int?
    }

    struct CompanionAudio: Codable, Sendable {
        var automatic: Bool
        var with: Int
        var affected: Int
    }

    var version: String
    var setup: String
    var sources: [SourceShort]
    var title: Int
    var toCheck: Int?
    var pairingsWaiting: Int
    var companionAudio: CompanionAudio?
    var hints: [Diagnosis.Point]
    var nextSteps: [String]

    enum CodingKeys: String, CodingKey {
        case version, setup, sources, title, companionAudio = "companion_audio", hints
        case toCheck = "to_check", pairingsWaiting = "pending_pairings", nextSteps = "next_steps"
    }

    /// What makes sense next, in the order that moves the user forward.
    static func steps(setup: String, sources: [SourceShort], title: Int, toCheck: Int?, pairings: Int,
                         companionAudio: CompanionAudio?, problems: Int, language: String) -> [String] {
        let en = language != "de"
        var s: [String] = []
        if problems > 0 {
            s.append(en ? "Fix the \(problems) problem(s) under hints first (tool diagnose shows all checks; prompt cinevia_troubleshooting guides through it)."
                        : "Zuerst die \(problems) Problem(e) unter hints beheben (Werkzeug diagnose zeigt alle Punkte; Prompt cinevia_troubleshooting fuehrt durch).")   // language-check: german-data
        }
        if setup == "open" {
            s.append(en ? "Set up the server: open https://<host>.local:8443/web/ in a browser on the home network, create an access grant and choose the film folders (cinevia://help/sources)."
                        : "Server einrichten: im Browser im Heimnetz https://<rechner>.local:8443/web/ oeffnen, Zugang anlegen, Ordner mit den Filmen waehlen (cinevia://help/sources).")   // language-check: german-data
        }
        if sources.isEmpty {
            s.append(en ? "Add a source: choose the folder with the films in the browser under Sources (cinevia://help/sources)."
                        : "Quelle anlegen: im Browser unter Quellen den Ordner mit den Filmen waehlen (cinevia://help/sources).")   // language-check: german-data
        } else if sources.contains(where: { !$0.reachable }) {
            let names = sources.filter { !$0.reachable }.map(\.name).joined(separator: ", ")
            s.append(en ? "Source(s) not reachable: \(names). Is the disk attached and mounted? (diagnose)"
                        : "Quelle(n) nicht erreichbar: \(names). Platte angesteckt und eingehaengt? (diagnose)")   // language-check: german-data
        } else if title == 0 {
            s.append(en ? "No titles yet: wait for the scan or start it with scan_source; if it stays empty the service user cannot read the folder (diagnose)."
                        : "Noch keine Titel: Einlesen abwarten oder mit scan_source starten; bleibt es leer, kann der Dienstnutzer den Ordner nicht lesen (diagnose).")   // language-check: german-data
        }
        if pairings > 0 {
            s.append(en ? "\(pairings) device(s) waiting to pair: show the code at https://<host>.local:8443/web/#/pairing or with sudo cinevia-server pairing (cinevia://help/pairing)."
                        : "\(pairings) Geraet(e) warten auf die Kopplung: Code unter https://<rechner>.local:8443/web/#/pairing oder mit sudo cinevia-server pairing (cinevia://help/pairing).")   // language-check: german-data
        } else if title > 0 {
            s.append(en ? "Pair a device: open the Cinevia app on Apple TV, iPhone, iPad or Mac and choose this server (cinevia://help/pairing)."
                        : "Geraet koppeln: Cinevia-App auf Apple TV, iPhone, iPad oder Mac oeffnen und diesen Server waehlen (cinevia://help/pairing).")   // language-check: german-data
        }
        if let b = companionAudio, b.affected > b.with, !b.automatic {
            s.append(en ? "\(b.affected - b.with) variant(s) have only DTS or TrueHD in a language: companion audio makes them playable everywhere (cinevia://help/companion_audio)."
                        : "\(b.affected - b.with) Fassung(en) haben in einer Sprache nur DTS oder TrueHD: Begleitton macht sie ueberall abspielbar (cinevia://help/companion_audio).")   // language-check: german-data
        }
        if let z = toCheck, z > 0 {
            s.append(en ? "\(z) title(s) to review (open_matches)."
                        : "\(z) Titel zu pruefen (open_matches).")   // language-check: german-data
        }
        return s
    }

    func text(_ language: String) -> String {
        let en = language != "de"
        let reachable = sources.filter(\.reachable).count
        var z: [String] = []
        z.append("Cinevia \(version): " + (setup == "done" ? (en ? "set up" : "eingerichtet") : (en ? "not set up yet" : "noch nicht eingerichtet"))   // language-check: german-data
                 + (en ? ", \(sources.count) source(s) (\(reachable) reachable), \(title) title(s)"
                       : ", \(sources.count) Quelle(n) (\(reachable) erreichbar), \(title) Titel")   // language-check: german-data
                 + (toCheck.map { en ? ", \($0) to review" : ", \($0) zu pruefen" } ?? "")   // language-check: german-data
                 + (pairingsWaiting > 0 ? (en ? ", \(pairingsWaiting) device(s) waiting to pair" : ", \(pairingsWaiting) Geraet(e) warten auf Kopplung") : "")   // language-check: german-data
                 + ".")
        if let b = companionAudio, b.affected > 0 {
            z.append((en ? "Companion audio: \(b.with) of \(b.affected) variants" : "Begleitton: \(b.with) von \(b.affected) Fassungen")   // language-check: german-data
                     + (b.automatic ? (en ? ", automatic." : ", automatisch.") : (en ? ", automatic off." : ", automatisch aus.")))   // language-check: german-data
        }
        for h in hints {
            z.append("- \(h.state.rawValue): \(h.name): \(h.text)" + (h.nextStep.map { " -> \($0)" } ?? ""))
        }
        if !nextSteps.isEmpty {
            z.append(en ? "Next steps:" : "Naechste Schritte:")   // language-check: german-data
            z += nextSteps.enumerated().map { "\($0.offset + 1). \($0.element)" }
        }
        return z.joined(separator: "\n")
    }
}

extension Catalog {
    /// Titles in the catalog (all kinds), for `status`.
    func titleNumber() throws -> Int {
        try db.withLock {
            let s = try db.instruction("SELECT count(*) FROM title")
            return try s.line() ? Int(s.number(0)) : 0
        }
    }

    /// `companionAudioStatus` under the lock (for `status`; the overview already calls it under the lock).
    func companionAudioStatusAlone() throws -> JobOverview.CompanionAudioStatus {
        try db.withLock { try companionAudioStatus() }
    }
}

extension MCPTools {
    func state(language: String) async throws -> State {
        let k = catalog
        let situation = await diagnosisSituation?()
        let setUp: Bool = if let e = situation?.setUp { e } else { (try? access?.setUp(now: Posix.now)) ?? true }
        let sources = try await self.sources().map { State.SourceShort(id: $0.id, name: $0.name, reachable: $0.reachable, files: $0.files) }
        let title = try await inPool { try k.titleNumber() }
        let own = try await profile(MCPCaller.token)
        let toCheck = try? await open(.init(limit: 1), profile: own).total
        let b = try? await inPool { try k.companionAudioStatusAlone() }
        let companionAudio = b.map { State.CompanionAudio(automatic: $0.automatic, with: $0.with, affected: $0.affected) }
        var hints: [Diagnosis.Point] = []
        if let situation {
            let e = try await inPool { Diagnosis.raise(situation) }
            // Without the log excerpt: that belongs in diagnose (permission manage)
            // Folders by name only without an age rating: the example may be the folder of a locked film
            hints = e.points.filter { $0.state != .ok && $0.area != "log" && ($0.area != "folder" || own.seesEverything) }
                .sorted { ($0.state == .problem ? 0 : 1) < ($1.state == .problem ? 0 : 1) }
                .map { p in
                    var p = p
                    p.text = Diagnosis.blackOut(p.text)
                    p.nextStep = p.nextStep.map { Diagnosis.blackOut($0) }
                    return p
                }
        }
        let pairings = situation?.pairings?.count ?? 0
        let setup = setUp ? "done" : "open"
        let steps = State.steps(setup: setup, sources: sources, title: title, toCheck: toCheck, pairings: pairings,
                                        companionAudio: companionAudio, problems: hints.filter { $0.state == .problem }.count, language: language)
        return State(version: Product.version, setup: setup, sources: sources, title: title, toCheck: toCheck,
                       pairingsWaiting: pairings, companionAudio: companionAudio, hints: hints, nextSteps: steps)
    }
}

/// Language of the response: argument `language`, otherwise the Accept-Language of the request (`MCPCaller.acceptLanguage`), otherwise en:
/// a client without Accept-Language says nothing about its user, and the model answers in the user's language anyway.
enum MCPLanguage {
    static func choose(_ argument: String?) -> String {
        Catalog.textLanguage(parameter: argument ?? "", acceptLanguage: MCPCaller.acceptLanguage ?? "en")
    }
}

/// Prompts per task 87.
struct MCPPrompts: PromptSource {
    let w: MCPTools
    init(_ w: MCPTools) { self.w = w }

    static let introduction = "cinevia_introduction"
    static let troubleshooting = "cinevia_troubleshooting"
    static let languageArgument = PromptArgument(name: "language", description: "de or en (default: Accept-Language, otherwise en)")

    func prompts() async -> [Prompt] {
        [
            Prompt(name: Self.introduction, title: "Getting to know Cinevia",
                   description: "Explains what Cinevia is and what is possible here, and names the next steps depending on the server's state (set up, choose a source, pair a device, companion audio).",
                   arguments: [Self.languageArgument]),
            Prompt(name: Self.troubleshooting, title: "Troubleshooting with Cinevia",
                   description: "Guides through troubleshooting: diagnose, fixing problems one by one, if needed a bug report (create_report) for the user to submit.",
                   arguments: [PromptArgument(name: "description", description: "What does not work, in the user's words"), Self.languageArgument]),
        ]
    }

    func fetch(name: String, arguments: [String: String]) async throws -> PromptResult {
        guard MCPCaller.token?.may(.read) == true else { throw RPCError.invalidParameter("Not signed in") }
        let language = MCPLanguage.choose(arguments["language"])
        let state = try? await w.state(language: language)
        let situation = state.map { "\n\n" + (language == "de" ? "Aktueller Zustand (Werkzeug status):\n" : "Current state (tool status):\n") + $0.text(language) } ?? ""   // language-check: german-data
        let manage = MCPCaller.token?.may(.manage) == true
        switch name {
        case Self.introduction:
            return PromptResult(description: language == "de" ? "Einfuehrung in Cinevia" : "Introduction to Cinevia",   // language-check: german-data
                                  messages: [PromptMessage(.user, Self.introductionText(language) + situation)])
        case Self.troubleshooting:
            return PromptResult(description: language == "de" ? "Fehlersuche bei Cinevia" : "Troubleshooting Cinevia",   // language-check: german-data
                                  messages: [PromptMessage(.user, Self.troubleshootingText(language, description: arguments["description"], manage: manage) + situation)])
        default:
            throw RPCError.invalidParameter("Unknown prompt: \(name)")
        }
    }

    static func topicsList(_ language: String) -> String {
        Help.topics.map { "- \(Help.uri($0.name)): \($0.short(language))" }.joined(separator: "\n")
    }

    static func introductionText(_ language: String) -> String {
        if language == "de" {
            return "Bitte fuehre mich in Cinevia ein, den Medienserver, zu dem diese MCP-Verbindung gehoert, und hilf mir bei den naechsten Schritten. Antworte auf Deutsch, kurz und in einfachen Worten.\n"   // language-check: german-data
                + "\n"
                + "Was Cinevia ist: ein offener Mediathek-Server fuer den Raspberry Pi und Linux im Heimnetz. Er katalogisiert Filme, Serien, DVD-, Blu-ray-, 4K- und HD-DVD-Sicherungen als Dateien, gleicht sie mit Wikidata ab (TMDB optional) und liefert sie unveraendert an die Cinevia-App auf Apple TV, iPhone, iPad und Mac. Der Server rechnet nie um; ein optionaler Umwandler rechnet Begleitton fuer DTS/TrueHD und wandelt DVDs. Kein Konto, keine Telemetrie.\n"   // language-check: german-data
                + "\n"
                + "Was du (der Assistent) hier kannst, je nach Rechten des Tokens: im Katalog suchen (search_titles, list_series), sehen und steuern, was auf den Geraeten laeuft (list_devices, start_playback, control_playback), Zuordnungen pruefen und bestaetigen (open_matches, check_title, set_match, confirm_match, nur wenn ich es will), Auftraege des Umwandlers verwalten (jobs_overview, create_job), Einstellungen lesen und aendern, nach Aktualisierungen sehen und Probleme untersuchen (diagnose, create_report).\n"   // language-check: german-data
                + "\n"
                + "So gehst du vor:\n"   // language-check: german-data
                + "1. Nimm den Zustand unten (oder rufe das Werkzeug status) und erklaere ihn mir in zwei, drei Saetzen.\n"   // language-check: german-data
                + "2. Schlage die naechsten Schritte aus next_steps vor, einen nach dem anderen, beginnend mit dem ersten. Frag, bevor du etwas aenderst.\n"   // language-check: german-data
                + "3. Fuer Erklaerungen rufe das Werkzeug help (oder lies die gleichnamigen Ressourcen):\n"   // language-check: german-data
                + "\(topicsList(language))\n"
                + "4. Geht etwas nicht, wechsle zum Prompt cinevia_troubleshooting.\n"   // language-check: german-data
                + "Zeig nie Tokens oder Schluessel. Kopplungscodes nur, wenn ich danach frage und das Werkzeug pending_pairings eingeschaltet ist."   // language-check: german-data
        }
        return """
            Please introduce me to Cinevia, the media server this MCP connection belongs to, and help me with the next steps. Answer in English, briefly and in plain words.

            What Cinevia is: an open media library server for the Raspberry Pi and Linux in the home network. It catalogs films, series, DVD, Blu-ray, 4K and HD DVD backups stored as files, matches them with Wikidata (TMDB optional), and delivers them unchanged to the Cinevia app on Apple TV, iPhone, iPad and Mac. It never transcodes on the server; an optional converter computes companion audio for DTS/TrueHD and converts DVDs. No account, no telemetry.

            What you (the assistant) can do here, depending on the token's permissions: search the catalog (search_titles, list_series), see what is playing and control it (list_devices, start_playback, control_playback), review and confirm matches (open_matches, check_title, set_match, confirm_match, only when I want it), manage converter jobs (jobs_overview, create_job), read and change settings, check for updates, and diagnose problems (diagnose, create_report).

            How to proceed:
            1. Use the state below (or call the tool status) and explain it to me in two or three sentences.
            2. Suggest the next steps from next_steps, one at a time, starting with the first. Ask before changing anything.
            3. For explanations call the tool help (or read the resources of the same name):
            \(topicsList(language))
            4. If something does not work, switch to the prompt cinevia_troubleshooting.
            Never show tokens or keys. Pairing codes only if I ask for them and the tool pending_pairings is switched on.
            """
    }

    static func troubleshootingText(_ language: String, description: String?, manage: Bool) -> String {
        let b = description.map { Diagnosis.blackOut($0) }.flatMap { $0.isEmpty ? nil : $0 }
        if language == "de" {
            return "Bitte hilf mir, ein Problem mit meinem Cinevia-Server zu finden und zu beheben. Antworte auf Deutsch, Schritt fuer Schritt.\n"   // language-check: german-data
                + "\(b.map { "\nWas passiert: \($0)\n" } ?? "\nFrag mich zuerst, was ich getan habe, was ich erwartet habe und was passiert ist.\n")\n"   // language-check: german-data
                + "So gehst du vor:\n"   // language-check: german-data
                + "1. Rufe das Werkzeug diagnose (braucht das Recht manage\(manage ? "" : "; dieses Token hat es nicht: dann bitte mich, am Server sudo cinevia-server diagnose auszufuehren und die Ausgabe einzufuegen")). Es prueft System, Dienst, Ordner und Rechte, Netz, Bonjour, Speicher und die letzten Warnungen im Log.\n"   // language-check: german-data
                + "2. Geh zuerst die Punkte mit state problem durch, dann hint. Erklaere je Punkt die Ursache in einem Satz und nenne den next_step als konkreten Befehl oder Klick. Warte auf meine Antwort vor dem naechsten Punkt; nach einer Behebung diagnose erneut rufen.\n"   // language-check: german-data
                + "3. Nutze die Hilfe (Werkzeug help), wo es passt (etwa cinevia://help/pairing, wenn ein Geraet nicht koppelt, cinevia://help/sources, wenn Titel fehlen).\n"   // language-check: german-data
                + "4. Bleibt das Problem, rufe create_report mit meiner Beschreibung, zeig mir den ganzen Text und den Titelvorschlag und lass mich ihn selbst unter https://github.com/cinevia-app/cinevia/issues einreichen. Sende nichts selbst.\n"   // language-check: german-data
                + "Zeig nie Tokens, Schluessel oder Kopplungscodes. Aendere keine Einstellungen und spiele keine Aktualisierung ein ohne mein ausdrueckliches Ja."   // language-check: german-data
        }
        return """
            Please help me find and fix a problem with my Cinevia server. Answer in English, step by step.
            \(b.map { "\nWhat happens: \($0)\n" } ?? "\nAsk me first what I did, what I expected and what happened.\n")
            How to proceed:
            1. Call the tool diagnose (needs the permission manage\(manage ? "" : "; this token does not have it: then ask me to run sudo cinevia-server diagnose on the server and paste the output")). It checks system, service, folders and permissions, network, Bonjour, storage and the latest log warnings.
            2. Go through the points with state problem first, then hint. For each, explain the cause in one sentence and give the next_step as a concrete command or click. Wait for my answer before the next point; call diagnose again after a fix.
            3. Use the help (tool help) when useful (e.g. cinevia://help/pairing if a device does not pair, cinevia://help/sources if titles are missing).
            4. If the problem remains, call create_report with my description, show me the full text and the suggested title, and let me submit it myself at https://github.com/cinevia-app/cinevia/issues. Do not send anything yourself.
            Never show tokens, keys or pairing codes. Do not change settings or install updates without my explicit yes.
            """
    }
}
