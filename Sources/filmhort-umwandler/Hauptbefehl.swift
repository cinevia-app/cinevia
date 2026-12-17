import ArgumentParser
import Foundation

/// Der optionale Umwandler: laeuft auf einem starken Rechner, nie auf dem Pi (docs/analyse.md 3, docs/umwandler.md).
/// Plattformneutral sind Befehle, Matroska-Leser und HDR-Metadaten; Dekodieren, Glaetten und Kodieren
/// brauchen VideoToolbox und gibt es nur auf macOS.
@main
struct Hauptbefehl: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "cinevia-umwandler",
        abstract: "Umwandler: Bewegungsglaettung, Tonumwandlung und Dienst fuer Auftraege des Servers.",
        version: Version.nummer,
        subcommands: [Glaetten.self, Zeigen.self, Pruefen.self, Dienen.self]
    )
}

enum Glaettungsmodus: String, ExpressibleByArgument, CaseIterable {
    /// VTFrameRateConversion mit optischem Fluss (macOS 15.4), beliebige Zwischenphasen, 16-Bit-RGB.
    case hoheQualitaet
    /// VTLowLatencyFrameInterpolation (macOS 26), nur Verdopplung, 8-Bit-YCbCr.
    case niedrigeLatenz
}

enum Zielcodec: String, ExpressibleByArgument, CaseIterable {
    case hevc
}

struct Glaetten: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "glaetten",
        abstract: "Zwischenbilder berechnen und als zweite Fassung (HEVC Main10, MP4) schreiben."
    )

    @Argument(help: "Eingabe (Matroska .mkv; MP4/MOV ueber AVFoundation).") var eingabe: String
    @Argument(help: "Ausgabe (.mp4).") var ausgabe: String
    @Option(help: "Ziel-Bildrate, z. B. 59.94 oder 60.") var bildrate: Double = 59.94
    @Option(help: "hoheQualitaet (optischer Fluss) oder niedrigeLatenz (nur Verdopplung).") var modus: Glaettungsmodus = .hoheQualitaet
    @Option(help: "Zielcodec (derzeit nur hevc).") var codec: Zielcodec = .hevc
    @Option(help: "Qualitaet 1-100 (kVTCompressionPropertyKey_Quality), sonst Bitrate.") var qualitaet: Int?
    @Option(help: "Mittlere Video-Bitrate in MBit/s (Standard: 1,6 x Quelle).") var bitrateMbit: Double?
    @Option(help: "Nur die ersten n Sekunden verarbeiten (zum Messen).") var sekunden: Double?
    @Flag(help: "Vorhandene Ausgabe ueberschreiben.") var ueberschreiben = false

    func run() async throws {
        #if os(macOS)
        guard #available(macOS 15.4, *) else {
            throw ValidationError("Bewegungsglaettung braucht macOS 15.4 oder neuer (VTFrameRateConversionConfiguration).")
        }
        if ueberschreiben { try? FileManager.default.removeItem(atPath: ausgabe) }
        guard !FileManager.default.fileExists(atPath: ausgabe) else {
            throw ValidationError("Ausgabe gibt es schon: \(ausgabe) (--ueberschreiben)")
        }
        let auftrag = Glaettungsauftrag(eingabe: eingabe, ausgabe: ausgabe, bildrate: bildrate, modus: modus,
                                        qualitaet: qualitaet, bitrateMbit: bitrateMbit, hoechstensSekunden: sekunden)
        let ergebnis = try await Glaettung(auftrag).ausfuehren { fortschritt, meldung in
            FileHandle.standardError.write(Data(String(format: "\r%5.1f %%  %@", fortschritt * 100, meldung).utf8))
        }
        FileHandle.standardError.write(Data("\n".utf8))
        print(ergebnis.bericht)
        #else
        throw ValidationError("Glaetten gibt es nur auf macOS (VideoToolbox).")
        #endif
    }
}

struct Zeigen: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "zeigen", abstract: "Spuren und HDR-Angaben einer Matroska-Datei.")
    @Argument var eingabe: String

    func run() throws {
        let m = try MatroskaDatei(pfad: eingabe)
        print("Datei: \(eingabe)  Groesse: \(Messung.groesse(m.daten.count))")
        if let d = m.dauerSekunden { print(String(format: "Dauer: %.3f s", d)) }
        if let t = m.titel { print("Titel: \(t)") }
        for s in m.spuren {
            var z = "Spur \(s.nummer) \(s.art) \(s.codecId) [\(s.codecKurz)]"
            if let l = s.sprache { z += " \(l)" }
            if s.istVideo {
                z += " \(s.breite)x\(s.hoehe)"
                if let d = s.standardDauerNs, d > 0 { z += String(format: " %.3f fps", 1e9 / Double(d)) }
            }
            if s.istAudio { z += " \(Int(s.abtastrate)) Hz, \(s.kanaele) Kanaele" }
            if let cp = s.codecPrivate { z += ", CodecPrivate \(cp.count) B" }
            print(z)
            if s.istVideo { print("  " + HDRMetadaten(matroska: s.farbe).description) }
        }
        var anzahl: [UInt64: Int] = [:], bytes: [UInt64: Int] = [:], schluessel = 0
        var erste: Int64?, letzte: Int64 = 0
        try m.pakete { p in
            anzahl[p.spur, default: 0] += 1
            bytes[p.spur, default: 0] += p.daten.count
            if erste == nil { erste = p.zeitNs }
            letzte = max(letzte, p.zeitNs)
            if p.schluessel, m.spuren.first(where: { $0.nummer == p.spur })?.istVideo == true { schluessel += 1 }
            return true
        }
        for s in m.spuren {
            let n = anzahl[s.nummer] ?? 0
            var z = "Spur \(s.nummer): \(n) Pakete, \(Messung.groesse(bytes[s.nummer] ?? 0))"
            if s.istVideo { z += ", \(schluessel) Schluesselbilder" }
            if let d = m.dauerSekunden, d > 0 { z += String(format: ", %.2f MBit/s", Double(bytes[s.nummer] ?? 0) * 8 / d / 1e6) }
            print(z)
        }
        print(String(format: "Zeitstempel %.3f s bis %.3f s", Double(erste ?? 0) / 1e9, Double(letzte) / 1e9))
    }
}

struct Pruefen: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "pruefen", abstract: "Spuren, Bildrate und HDR-Metadaten einer MP4/MOV-Ausgabe lesen (AVFoundation).")
    @Argument var datei: String
    @Flag(help: "Alle Bilder dekodieren und zaehlen.") var zaehlen = false

    func run() async throws {
        #if os(macOS)
        print(try await Pruefung.bericht(pfad: datei, zaehlen: zaehlen))
        #else
        throw ValidationError("Pruefen gibt es nur auf macOS (AVFoundation).")
        #endif
    }
}
