import ArgumentParser
import FilmhortProtokoll

/// `cinevia-server diagnose`: dieselbe Diagnose wie das MCP-Werkzeug, am Rechner und auch ohne laufenden Dienst
/// (Auftrag 77). Liest nur: Konfiguration, Ordner, `systemctl is-active` und die Warnungen im Journal (als root
/// oder in der Gruppe systemd-journal). Mit `--bericht` der fertige, geschwaerzte Text fuer ein GitHub-Issue.
struct DiagnoseBefehl: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "diagnose",
        abstract: "System, Dienst, Ordner, Netz, Bonjour und Log pruefen (nur lesend); --bericht fuer ein GitHub-Issue.")

    @Option(help: "Datenverzeichnis (Standard wie der Dienst: /var/lib/\(Produkt.kennung), sonst ~/.\(Produkt.kennung)).") var daten: String?
    @Option(help: "Konfigurationsdatei (Standard /etc/\(Produkt.kennung)/konfiguration.json, sonst <daten>/konfiguration.json).") var konfiguration: String?
    @Flag(help: "Fertiger Fehlerbericht (Markdown, ohne Tokens, Nutzernamen, Rechnername, Adressen).") var bericht = false
    @Option(help: "Mit --bericht: was passiert ist, in eigenen Worten.") var beschreibung: String?
    @Flag(help: "Als JSON (wie das MCP-Werkzeug).") var json = false

    func run() async throws {
        // Ohne root und ohne --daten waere der Standard ~/.cinevia, obwohl der Dienst /var/lib/cinevia nutzt: dann das
        // Verzeichnis des Dienstes nehmen und sagen, dass es mit sudo vollstaendig wird (Linux-Befund Server-Sitzung 78).
        let (v, datei, ohneRecht) = Konfiguration.ortFuerBefehl(daten: daten, konfiguration: konfiguration)
        var lage = Diagnose.Lage(datenverzeichnis: v, konfiguration: Konfiguration(), konfigurationsdatei: datei, quellen: [], sicherungOrdner: nil)
        lage.ohneRecht = ohneRecht
        var vorab: [Diagnose.Punkt] = []
        if ohneRecht {
            vorab.append(.init(bereich: "system", name: "rechte", stand: .hinweis,
                               text: "ohne root: \(v) und das Journal sind nur teilweise lesbar, einzelne Punkte koennen falsch sein",
                               naechsterSchritt: "mit sudo ausfuehren: sudo \(Produkt.kennung)-server diagnose"))
        }
        do {
            lage.konfiguration = try Konfiguration.lesen(datei) ?? Konfiguration()
        } catch where ohneRecht {
            // nicht lesbar ohne root: erheben meldet "nicht pruefbar"
        } catch {
            vorab.append(.init(bereich: "ordner", name: "konfiguration", stand: .problem, text: "\(datei): \(error)",
                               naechsterSchritt: "Datei korrigieren (JSON, bekannte Felder; docs/betrieb.md)"))
        }
        lage.quellen = Quellenverwaltung(konfiguriert: lage.konfiguration.quellen.map(Posix.absolut), datenverzeichnis: v).quellen.map(\.pfad)
        lage.sicherungOrdner = lage.konfiguration.sicherungOrdner.map(Posix.absolut)
        let dienst = "\(Produkt.kennung)-server"
        if let sc = ["/usr/bin/systemctl", "/bin/systemctl"].first(where: { Posix.info($0) != nil }) {
            let r = try? Aktualisierer.ausfuehren(sc, ["is-active", dienst], zeitlimit: 10)
            lage.dienst = r.map { $0.ausgabe.split(separator: "\n").first.map(String.init) ?? "unbekannt" } ?? "unbekannt"
            if let jc = ["/usr/bin/journalctl", "/bin/journalctl"].first(where: { Posix.info($0) != nil }),
               let j = try? Aktualisierer.ausfuehren(jc, Diagnose.journalArgumente(dienst: dienst, seit: Self.installiertSeit()),
                                                     zeitlimit: 20), j.status == 0 {
                lage.journal = j.ausgabe.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
            }
        }
        // Wartende Kopplungen fragt nur der laufende Server (Speicher); mit dem Schluessel der Kommandozeile
        if let g = Ortsschluessel.lesen(v), let adresse = g.adresse,
           let a = try? await Abruf.holen(adresse + "/api/\(Produkt.apiVersion)/pairing", kopf: [("Authorization", "Bearer " + g.schluessel)],
                                          hoechstens: 1 << 20, zeitlimit: .seconds(5), ohnePruefung: true),
           a.status == 200, let l = try? JSON.dekodieren(Liste<PairingWartend>.self, a.koerper) {
            lage.kopplungen = l.eintraege.map { Diagnose.WartendeKopplung(geraet: KopplungBefehl.geraet($0),
                                                                          rest: max(0, (Zeitformat.ausISO($0.gueltigBis) ?? Posix.jetzt) - Posix.jetzt)) }
        }
        var e = Diagnose.erheben(lage)
        e.punkte.insert(contentsOf: vorab, at: 0)
        e.probleme += vorab.filter { $0.stand == .problem }.count
        e.hinweise += vorab.filter { $0.stand == .hinweis }.count
        if json {
            print(String(decoding: try JSON.kodieren(e), as: UTF8.self))
        } else if bericht {
            print(Diagnose.bericht(e, beschreibung: beschreibung))
        } else {
            print(Diagnose.text(e))
        }
        if e.probleme > 0 && !bericht && !json { throw ExitCode(2) }
    }

    /// Wann das laufende Programm installiert wurde (`ctime` der Programmdatei, Links aufgeloest).
    static func installiertSeit() -> Int64? {
        let pfad = Posix.echterPfad("/proc/self/exe") ?? Posix.echterPfad(Posix.absolut(CommandLine.arguments.first ?? ""))
        return pfad.flatMap(Posix.statusGeaendert)
    }
}

extension Diagnose {
    /// Warnungen aus dem Journal nur aus diesem Start des Rechners und seit der Installation des laufenden Programms
    /// (Gegenprobe 4, Server-Sitzung 81: Zeilen frueherer Installationen und Boots zaehlten mit).
    static func journalArgumente(dienst: String, seit: Int64?) -> [String] {
        var a = ["-u", dienst, "-u", "\(Produkt.alteKennung)-server", "-p", "warning", "-b"]
        if let seit { a += ["--since", "@\(seit)"] }
        return a + ["-n", "30", "-o", "short-iso", "--no-pager", "-q"]
    }
}
