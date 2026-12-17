import ArgumentParser
import FilmhortProtokoll
import NIOHTTP1

/// `cinevia-server kopplung` und `web-link` (Server-Sitzung 86, Owner-Feedback 16.12.: ein neuer Nutzer soll einen Code
/// eingeben und weiss nicht, wo er herkommt). Beide fragen den laufenden Server auf diesem Rechner mit dem Schluessel aus
/// `<daten>/ort.schluessel` (Ortsschluessel.swift); deshalb mit sudo.
struct KopplungBefehl: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "kopplung",
        abstract: "Geraete koppeln: wartende Geraete mit Code zeigen (Standard) und freigeben.",
        subcommands: [Zeigen.self, Bestaetigen.self], defaultSubcommand: Zeigen.self)

    struct Zeigen: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "zeigen", abstract: "Wartende Geraete mit Code, Kennung und Restzeit zeigen.")
        @OptionGroup var ort: LokalerServer.Ort
        @Flag(help: "Bis zu 5 Minuten warten, bis sich ein Geraet meldet.") var warten = false

        func run() async throws {
            let s = try ort.verbinden()
            let ende = Posix.jetzt + 300
            var liste = try await s.wartende()
            if liste.isEmpty && warten {
                print("Warte auf ein Geraet (hoechstens 5 Minuten, Abbruch mit Strg+C) ...")
                while liste.isEmpty && Posix.jetzt < ende {
                    try await Task.sleep(nanoseconds: 2_000_000_000)
                    liste = try await s.wartende()
                }
            }
            print(KopplungBefehl.text(liste, jetzt: Posix.jetzt))
        }
    }

    struct Bestaetigen: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "bestaetigen",
            abstract: "Ein wartendes Geraet freigeben; es koppelt sich dann selbst, ohne Eingabe am Geraet.")
        @OptionGroup var ort: LokalerServer.Ort
        @Argument(help: "Der sechsstellige Code aus 'kopplung' (Leerzeichen erlaubt).") var code: String

        func run() async throws {
            let c = code.filter { $0.isNumber }
            guard c.count == 6 else { throw ValidationError("Der Code hat sechs Ziffern, z. B. 381204") }
            let s = try ort.verbinden()
            guard let k = try await s.wartende().first(where: { $0.code == c }) else {
                print("Kein wartendes Geraet mit dem Code \(c). Vielleicht abgelaufen (5 Minuten) oder schon gekoppelt.")
                print("Wartende Geraete zeigen: sudo \(Produkt.kennung)-server kopplung")
                throw ExitCode(1)
            }
            let a = try await s.anfrage("/pairing/\(k.id)/freigeben", methode: .POST, koerper: [])
            guard a.status == 200 else {
                print("Nicht freigegeben: \(LokalerServer.fehlertext(a))")
                throw ExitCode(1)
            }
            print("Freigegeben: \(KopplungBefehl.geraet(k)), Kennung \(k.kennung ?? "-").")
            print("Das Geraet koppelt sich in den naechsten Sekunden selbst. Fragt es weiter nach einem Code,")
            print("dort \(KopplungBefehl.code(c)) eingeben (aeltere App).")
        }
    }

    /// Fuer Laien: je Geraet Name, Code, Kennung, Restzeit, dann was zu tun ist.
    static func text(_ liste: [PairingWartend], jetzt: Int64) -> String {
        guard !liste.isEmpty else {
            return """
                Gerade wartet kein Geraet auf die Kopplung.

                So geht es: in der App auf dem Fernseher oder Telefon diesen Server waehlen und "Koppeln" antippen.
                Dann zeigt dieser Befehl den Code:
                  sudo \(Produkt.kennung)-server kopplung --warten
                """
        }
        var z = [liste.count == 1 ? "Ein Geraet moechte sich koppeln:" : "\(liste.count) Geraete moechten sich koppeln:", ""]
        for k in liste {
            let rest = max(0, (Zeitformat.ausISO(k.gueltigBis) ?? jetzt) - jetzt)
            z.append("  \(geraet(k))")
            z.append("    Code:     \(code(k.code))")
            if let n = k.kennung { z.append("    Kennung:  \(n)  (zeigt das Geraet eine Kennung, muss sie gleich sein)") }
            z.append("    Gueltig:  noch \(restzeit(rest))" + (k.freigegeben == true ? ", schon freigegeben" : ""))
            z.append("")
        }
        let erster = liste[0].code
        z.append("So geht es weiter:")
        z.append("  - den Code am Geraet eingeben, oder")
        z.append("  - hier freigeben (das Geraet koppelt sich dann selbst):")
        z.append("      sudo \(Produkt.kennung)-server kopplung bestaetigen \(erster)")
        z.append("Ein unbekanntes Geraet? Nichts tun, die Anfrage verfaellt nach 5 Minuten.")
        return z.joined(separator: "\n")
    }

    static func geraet(_ k: PairingWartend) -> String {
        let art: String = switch k.geraetArt?.rawValue {
        case "tv": "Fernseher"
        case "telefon": "Telefon"
        case "tablet": "Tablet"
        case "web": "Browser"
        case "rechner": "Rechner"
        case "skript": "Skript"
        case let x?: x
        case nil: "Geraet"
        }
        return "\"\(k.geraetName ?? "ohne Namen")\" (\(art)\(k.plattform.map { ", " + $0 } ?? ""))"
    }

    /// "381 204": in zwei Haelften liest es sich leichter ab.
    static func code(_ c: String) -> String {
        c.count == 6 ? String(c.prefix(3)) + " " + String(c.suffix(3)) : c
    }

    static func restzeit(_ s: Int64) -> String {
        s >= 90 ? "\((s + 30) / 60) Minuten" : s >= 60 ? "1 Minute" : "\(s) Sekunden"
    }
}

/// `cinevia-server web-link`: Einmal-Link fuer die Web-Oberflaeche, ohne Token und ohne Einrichtung im Browser.
struct WebLinkBefehl: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "web-link",
        abstract: "Einmal-Link fuer die Web-Oberflaeche ausgeben (15 Minuten gueltig, mit allen Rechten).")
    @OptionGroup var ort: LokalerServer.Ort

    func run() async throws {
        let s = try ort.verbinden()
        let bis = Zeitformat.iso(Posix.jetzt + 900)
        let a = try await s.anfrage("/tokens", methode: .POST,
                                    koerper: JSON.kodieren(TokenAnlage(name: "Einmal-Link (web-link)", rechte: Zugang.rechteEinrichtung, gueltigBis: bis)))
        guard a.status == 201, let t = try? JSON.dekodieren(TokenNeu.self, a.koerper) else {
            print("Kein Link: \(LokalerServer.fehlertext(a))")
            throw ExitCode(1)
        }
        let schema = s.tls ? "https" : "http"
        let rechner = MDNSResponder.schnittstellen().map { $0.adresse.map(String.init).joined(separator: ".") }
        let ziele = (rechner + ["\(Posix.rechnername).local"]).map { "\(schema)://\($0):\(s.port)/web/#/anmelden/\(t.token)" }
        print("Diesen Link im Browser oeffnen (gilt 15 Minuten und nur einmal):")
        print("")
        print("  \(ziele[0])")
        if ziele.count > 1 {
            print("")
            print("Geht er nicht, einer von diesen:")
            for z in ziele.dropFirst() { print("  \(z)") }
        }
        if s.tls {
            print("")
            print("Der Browser warnt vor dem Zertifikat (selbst signiert): einmal \"Trotzdem fortfahren\" waehlen.")
        }
        print("Der Browser bekommt dann einen eigenen Zugang und zeigt die Kopplungen unter #/kopplung.")
    }
}

/// Der laufende Server auf diesem Rechner, angesprochen mit dem Ortsschluessel.
struct LokalerServer {
    var basis: String
    var schluessel: String
    var tls: Bool
    var port: Int

    struct Ort: ParsableArguments {
        @Option(help: "Datenverzeichnis des Servers (Standard wie der Dienst).") var daten: String?
        @Option(help: "Konfigurationsdatei (Standard /etc/\(Produkt.kennung)/konfiguration.json, sonst <daten>/konfiguration.json).") var konfiguration: String?

        func verbinden() throws -> LokalerServer {
            let o = Konfiguration.ortFuerBefehl(daten: daten, konfiguration: konfiguration)
            guard let gelesen = Ortsschluessel.lesen(o.daten) else {
                if o.ohneRecht || (!Posix.istRoot && Posix.info(o.daten + "/" + Ortsschluessel.dateiname) != nil) {
                    print("Das geht nur mit sudo:  sudo \(Produkt.kennung)-server \(CommandLine.arguments.dropFirst().joined(separator: " "))")
                } else {
                    print("Kein laufender Server mit \(o.daten) gefunden.")
                    print("Laeuft er? sudo systemctl status \(Produkt.kennung)-server  (Start: sudo systemctl start \(Produkt.kennung)-server)")
                }
                throw ExitCode(1)
            }
            let k = (try? Konfiguration.lesen(o.datei)) ?? nil ?? Konfiguration()
            let adresse = gelesen.adresse ?? Ortsschluessel.adresse(tls: k.tls, rechner: k.adresse, port: k.port)
            let port = Abruf.zerlegen(adresse)?.port ?? k.port
            return LokalerServer(basis: adresse + "/api/\(Produkt.apiVersion)", schluessel: gelesen.schluessel,
                                 tls: adresse.hasPrefix("https:"), port: port)
        }
    }

    func anfrage(_ pfad: String, methode: HTTPMethod = .GET, koerper: [UInt8]? = nil) async throws -> Abruf.Antwort {
        var kopf = [("Authorization", "Bearer " + schluessel), ("Accept", "application/json")]
        if koerper != nil { kopf.append(("Content-Type", "application/json")) }
        do {
            return try await Abruf.holen(basis + pfad, kopf: kopf, hoechstens: 1 << 20, zeitlimit: .seconds(10), ohnePruefung: true,
                                         methode: methode, koerper: koerper)
        } catch {
            print("Der Server antwortet nicht (\(basis)): \(error)")
            print("Laeuft er? sudo systemctl status \(Produkt.kennung)-server")
            throw ExitCode(1)
        }
    }

    func wartende() async throws -> [PairingWartend] {
        let a = try await anfrage("/pairing")
        guard a.status == 200, let l = try? JSON.dekodieren(Liste<PairingWartend>.self, a.koerper) else {
            print("Kopplungen nicht gelesen: \(Self.fehlertext(a))")
            if a.status == 401 { print("Neu gestartet? Dann den Befehl einfach wiederholen.") }
            throw ExitCode(1)
        }
        return l.eintraege
    }

    static func fehlertext(_ a: Abruf.Antwort) -> String {
        if let f = try? JSON.dekodieren(Fehler.self, a.koerper) { return "\(a.status) \(f.detail ?? f.titel)" }
        return "\(a.status) \(String(decoding: a.koerper.prefix(200), as: UTF8.self))"
    }
}
