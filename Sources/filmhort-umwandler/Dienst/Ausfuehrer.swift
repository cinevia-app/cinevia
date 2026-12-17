import FilmhortProtokoll
import Foundation

/// Was dieser Umwandler kann; geht als `kann` in `POST /auftraege/abholen`.
struct Koennen: Sendable, Equatable {
    var arten: [AuftragArt]
    var video: [VideoCodec]
    var audio: [AudioCodec]
}

/// Eine Arbeit: Auftrag, Datei aus `GET /dateien/{id}`, Eingabe und Ausgabe (immer eine `.teil`-Datei).
struct Arbeit: Sendable {
    enum Eingabe: Sendable {
        /// Lokal oder ueber den Mount.
        case datei(String)
        /// Vom Server (`GET /dateien/{id}/stream`), als Strom nach stdin von ffmpeg.
        case strom(Serververbindung, pfad: String)
    }

    var auftrag: Auftrag
    var datei: Datei
    var eingabe: Eingabe
    var ausgabe: String
    /// Fuer `video_umwandeln`: Server (Titelstrom), Arbeitsordner des Auftrags (bleibt bei einem Abbruch
    /// fuer die Wiederaufnahme liegen) und Restzeit in Sekunden.
    var server: Serververbindung? = nil
    var arbeitsordner: String? = nil
    var restzeit: (@Sendable (Int?) -> Void)? = nil
    /// Einmalige Ereignisse fuer das Log des Umwandlers (Zeitsprung, ffmpeg ohne setts); der Fortschritt
    /// geht nur in Abstaenden an den Server und verliert sie sonst.
    var hinweis: (@Sendable (String) -> Void)? = nil
    /// `vorschaubild`: welche Stelle genommen wurde, mit Zuschnitt und Helligkeit (Log, `?sekunde=`).
    var vorschauGewaehlt: (@Sendable (Vorschaubild.Wahl) -> Void)? = nil
    /// `hintergrundbild`: welche Stelle genommen wurde (Server-Sitzung 73).
    var hintergrundGewaehlt: (@Sendable (Hintergrundbild.Wahl) -> Void)? = nil
    /// Begleitton (Auftrag Server 70): Kurzfassung der bestandenen Selbstpruefung, geht mit dem Ergebnis an den Server.
    var begleittonGeprueft: (@Sendable ([String: JSONWert]) -> Void)? = nil
    /// Begleitton: ausdruecklich genannte fertige Tondateien zur Uebernahme (`dienen --tondatei`).
    var tondateien: [String] = []

    /// `ton_umwandeln` als Begleitton (nur Tondatei), nicht als ganze Kopie.
    var begleitton: Bool { Self.istBegleitton(auftrag) }
    static func istBegleitton(_ a: Auftrag) -> Bool { a.art == .tonUmwandeln && a.parameter?["begleitton"]?.bool == true }
}

/// Fuehrt Arbeiten aus. Fortschritt 0...1 mit kurzer Meldung; Abbruch ueber die Task.
protocol Ausfuehrer: Sendable {
    var faehigkeiten: Koennen { get }
    /// Braucht die Art eine Datei als Eingabe (sonst geht ein Strom)?
    func brauchtDatei(_ art: AuftragArt) -> Bool
    func ausfuehren(_ a: Arbeit, fortschritt: @escaping @Sendable (Double, String) -> Void) async throws
    /// `untertitel_erkennen`: Text eines Untertitelbildes (PNG) in der Sprache `sprache` (tesseract-Code).
    func erkennen(bild: String, sprache: String) async throws -> String
    /// Fehlende Werkzeuge fuer `fehlt` in der Abholung (Server-Uebersicht; mit Arten kein Grund in `/gesundheit`).
    var fehlt: [String] { get }
    /// Satz fuers Log beim Start zur Texterkennung (nil: nichts zu sagen).
    var tesseractMeldung: String? { get }
}

extension Ausfuehrer {
    var fehlt: [String] { [] }
    var tesseractMeldung: String? { nil }
    func erkennen(bild: String, sprache: String) async throws -> String {
        throw DienstFehler.auftrag("untertitel_erkennen kann dieser Umwandler nicht")
    }
}

/// Die echten Werkzeuge: ffmpeg fuer `ton_umwandeln`, der eigene Befehl `glaetten` (als
/// Unterprozess, damit ein Abbruch VideoToolbox sicher beendet) fuer `glaetten`.
struct Werkzeuge: Ausfuehrer {
    var ffmpeg: String?
    /// Pfad dieses Programms, fuer `glaetten` als Unterprozess; nil = kein Glaetten.
    var selbst: String?
    /// ffmpeg hat libx264 (fuer `video_umwandeln`).
    var x264 = false
    /// Abschnitte eines `video_umwandeln`, die gleichzeitig rechnen (`--parallel`, Standard Kerne/2).
    var parallel = 1
    /// tesseract fuer `untertitel_erkennen` (nur im Umwandler, nie im Server) und seine Sprachdaten.
    var tesseract: String? = nil
    var tesseractSprachen: Set<String> = []
    /// Erste Zeile von `tesseract --version` ("tesseract 5.5.0"), fuer die Meldung beim Start (Server-Sitzung 59).
    var tesseractVersion: String? = nil

    /// Standard fuer `--parallel`: die Haelfte der Kerne, mindestens 1 (Pi 5: 2). libx264 `veryfast` nutzt
    /// bei 720x576 nicht alle Kerne; zwei Abschnitte zugleich fuellen sie.
    static var parallelStandard: Int { max(1, ProcessInfo.processInfo.activeProcessorCount / 2) }

    static func ermitteln(ffmpeg: String?, parallel: Int = parallelStandard) -> Werkzeuge {
        var glaetten = false
        #if os(macOS)
        if #available(macOS 15.4, *) { glaetten = true }
        #endif
        let f = Unterprozess.suchen(ffmpeg ?? "ffmpeg")
        let t = Unterprozess.suchen("tesseract")
        return Werkzeuge(ffmpeg: f, selbst: glaetten ? Bundle.main.executablePath : nil, x264: f.map(Self.hatX264) ?? false, parallel: parallel,
                         tesseract: t, tesseractSprachen: t.map(Self.tesseractSprachen) ?? [], tesseractVersion: t.flatMap(Self.tesseractVersion))
    }

    /// `tesseract --version`: die erste Zeile, die mit "tesseract" beginnt (stdout oder stderr, je nach Version).
    static func tesseractVersion(_ tesseract: String) -> String? {
        guard let e = try? Unterprozess(tesseract, ["--version"]).warten() else { return nil }
        return Texterkennung.version(String(decoding: e.stdout + e.stderr, as: UTF8.self))
    }

    /// Ein Satz fuers Log beim Start: ob und womit `untertitel_erkennen` geht.
    var tesseractMeldung: String? {
        guard let tesseract else { return "tesseract fehlt: untertitel_erkennen aus (Raspberry Pi und Debian: sudo apt install tesseract-ocr tesseract-ocr-deu)" }
        let v = tesseractVersion ?? "tesseract (Version unbekannt)"
        guard !tesseractSprachen.isEmpty else { return "\(v) unter \(tesseract) ohne Sprachdaten: untertitel_erkennen aus" }
        return "\(v) unter \(tesseract), Sprachen \(tesseractSprachen.sorted().joined(separator: ", ")): untertitel_erkennen an"
    }

    /// `tesseract --list-langs` (die Liste steht je nach Version auf stdout oder stderr).
    static func tesseractSprachen(_ tesseract: String) -> Set<String> {
        guard let e = try? Unterprozess(tesseract, ["--list-langs"]).warten(), e.status == 0 else { return [] }
        return Texterkennung.sprachen(String(decoding: e.stdout + e.stderr, as: UTF8.self))
    }

    /// `ffmpeg -encoders` nennt libx264.
    static func hatX264(_ ffmpeg: String) -> Bool {
        guard let e = try? Unterprozess(ffmpeg, ["-hide_banner", "-encoders"]).warten() else { return false }
        return String(decoding: e.stdout, as: UTF8.self).contains(" libx264 ")
    }

    var faehigkeiten: Koennen {
        var f = Koennen(arten: [], video: [], audio: [])
        if selbst != nil { f.arten.append(.glaetten); f.video = [.hevc] }
        if ffmpeg != nil { f.arten.append(.tonUmwandeln); f.audio = [.eac3, .ac3, .aac, .flac, .pcm] }
        if ffmpeg != nil, x264 { f.arten.append(.videoUmwandeln); f.video.append(.h264) }
        if ffmpeg != nil { f.arten.append(.vorschaubild); f.arten.append(.hintergrundbild) }
        if tesseract != nil, !tesseractSprachen.isEmpty { f.arten.append(.untertitelErkennen) }
        return f
    }

    /// ffmpeg fuer alles ausser `glaetten`, tesseract mit Sprachdaten fuer `untertitel_erkennen` (docs/umwandler.md 11).
    var fehlt: [String] {
        (ffmpeg == nil ? ["ffmpeg"] : []) + (tesseract == nil || tesseractSprachen.isEmpty ? ["tesseract"] : [])
    }

    func brauchtDatei(_ art: AuftragArt) -> Bool { ![.tonUmwandeln, .videoUmwandeln, .vorschaubild, .untertitelErkennen, .hintergrundbild].contains(art) }

    func erkennen(bild: String, sprache: String) async throws -> String {
        guard let tesseract else { throw DienstFehler.auftrag("untertitel_erkennen braucht tesseract") }
        let l = Texterkennung.sprache(sprache, vorhanden: tesseractSprachen)
        let e = try await Unterprozess(tesseract, Texterkennung.argumente(bild: bild, sprache: l)).lauf()
        try Task.checkCancellation()
        guard e.status == 0 else { throw DienstFehler.programm("tesseract (\(l)): \(e.fehlertext.prefix(300))") }
        return String(decoding: e.stdout, as: UTF8.self)
    }

    func ausfuehren(_ a: Arbeit, fortschritt: @escaping @Sendable (Double, String) -> Void) async throws {
        switch a.auftrag.art {
        case .tonUmwandeln where a.begleitton:
            guard let ffmpeg else { throw DienstFehler.auftrag("ffmpeg fehlt") }
            try await Self.begleitton(a, ffmpeg: ffmpeg, fortschritt: fortschritt)
        case .tonUmwandeln:
            guard let ffmpeg else { throw DienstFehler.auftrag("ffmpeg fehlt") }
            try await Self.tonUmwandeln(a, ffmpeg: ffmpeg, fortschritt: fortschritt)
        case .glaetten:
            guard let selbst else { throw DienstFehler.auftrag("Glaetten geht nur auf macOS 15.4 oder neuer") }
            try await Self.glaetten(a, selbst: selbst, fortschritt: fortschritt)
        case .videoUmwandeln:
            guard let ffmpeg, x264 else { throw DienstFehler.auftrag("video_umwandeln braucht ffmpeg mit libx264") }
            guard let server = a.server, let ordner = a.arbeitsordner else { throw DienstFehler.auftrag("video_umwandeln ohne Server oder Arbeitsordner") }
            try await Videoumwandlung.ausfuehren(a, ffmpeg: ffmpeg, server: server, ordner: ordner,
                                                 melde: .init(fortschritt: fortschritt, restzeit: a.restzeit ?? { _ in },
                                                              hinweis: a.hinweis ?? { _ in }), parallel: parallel)
        case .vorschaubild:
            guard let ffmpeg else { throw DienstFehler.auftrag("vorschaubild braucht ffmpeg") }
            try await Vorschaubild.ausfuehren(a, ffmpeg: ffmpeg, fortschritt: fortschritt)
        case .hintergrundbild:
            guard let ffmpeg else { throw DienstFehler.auftrag("hintergrundbild braucht ffmpeg") }
            try await Hintergrundbild.ausfuehren(a, ffmpeg: ffmpeg, fortschritt: fortschritt)
        default:
            throw DienstFehler.auftrag("\(a.auftrag.art) kann dieser Umwandler nicht")
        }
    }

    // MARK: Begleitton

    /// Tondatei rechnen und pruefen; den Bericht neben die Ausgabe legen (`<tondatei>.pruefung.json`, bei einem Befund
    /// neben die `.teil`, die zur Ansicht liegen bleibt).
    static func begleitton(_ a: Arbeit, ffmpeg: String, fortschritt: @escaping @Sendable (Double, String) -> Void) async throws {
        guard let ordner = a.arbeitsordner else { throw DienstFehler.auftrag("Begleitton ohne Arbeitsordner") }
        let e = try await Begleitton.ausfuehren(a, ffmpeg: ffmpeg, ordner: ordner, fortschritt: fortschritt, hinweis: a.hinweis ?? { _ in })
        let ziel = a.ausgabe.hasSuffix(".teil") && e.pruefung.bestanden ? String(a.ausgabe.dropLast(5)) : a.ausgabe
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? enc.encode(e.pruefung).write(to: URL(fileURLWithPath: ziel + ".pruefung.json"))
        let z = e.pruefung.zusammenfassung
        guard e.pruefung.bestanden else {
            let grund = e.pruefung.befunde.first ?? "?"
            throw DienstFehler.pruefung(Meldung("begleitton_pruefung", ["grund": .text(grund), "anzahl": .ganz(e.pruefung.befunde.count),
                                                                        "pruefung": .objekt(z)]))
        }
        a.hinweis?("Selbstpruefung bestanden: " + e.pruefung.spuren.map { s in
            "Spur \(s.spur) \(s.belegungQuelle)->\(s.belegungZiel) Versatz \(s.versatzMax.map(String.init) ?? "-") Fehlerabstand \(s.fehlerabstandMin.map { String(format: "%.1f", $0) } ?? "-") dB Pegel \(s.pegelMax.map { String(format: "%+.2f", $0) } ?? "-") dB"
        }.joined(separator: "; "))
        a.begleittonGeprueft?(z)
    }

    // MARK: ton_umwandeln

    /// ffmpeg-Encoder und Bitrate je Ziel.
    static func encoder(_ c: AudioCodec) -> (name: String, bitrate: String?, abtastrate: String?)? {
        switch c {
        case .eac3: ("eac3", "640k", "48000")
        case .ac3: ("ac3", "640k", "48000")
        case .aac: ("aac", "512k", nil)
        case .flac: ("flac", nil, nil)
        case .pcm: ("pcm_s24le", nil, nil)
        default: nil
        }
    }

    /// Argumente fuer ffmpeg: Video, alle Spuren, Kapitel und Anhaenge kopieren, nur die genannten
    /// Tonspuren (`parameter.spuren`, Spurnummern aus `technik.audio`) neu kodieren.
    static func tonArgumente(_ auftrag: Auftrag, technik: Technik, eingabe: String, ausgabe: String) throws -> [String] {
        guard let ziel = auftrag.ziel?.audio, let enc = encoder(ziel) else {
            throw DienstFehler.auftrag("Ziel \(auftrag.ziel?.audio?.rawValue ?? "fehlt") kann dieser Umwandler nicht")
        }
        let spuren = auftrag.parameter?["spuren"]?.liste?.compactMap(\.ganz) ?? []
        guard !spuren.isEmpty else { throw DienstFehler.auftrag("parameter.spuren fehlt") }
        let kanaele = auftrag.parameter?["kanaele"]?.ganz
        var a = ["-nostdin", "-hide_banner", "-v", "error", "-y", "-progress", "pipe:1", "-nostats",
                 "-i", eingabe, "-map", "0", "-c", "copy"]
        for n in spuren {
            guard let k = technik.audio.firstIndex(where: { $0.spur == n }) else {
                throw DienstFehler.auftrag("Spur \(n) steht nicht in der Technik der Datei")
            }
            a += ["-c:a:\(k)", enc.name]
            if let b = enc.bitrate { a += ["-b:a:\(k)", b] }
            if let r = enc.abtastrate { a += ["-ar:a:\(k)", r] }
            // AC-3 und E-AC-3 tragen bei ffmpeg hoechstens 5.1
            let quelle = technik.audio[k].kanaele ?? 0
            if let kanaele { a += ["-ac:a:\(k)", String(kanaele)] }
            else if [.eac3, .ac3].contains(ziel), quelle > 6 { a += ["-ac:a:\(k)", "6"] }
        }
        let format = auftrag.ziel?.container == .mp4 ? "mp4" : "matroska"
        a += ["-f", format, ausgabe]
        return a
    }

    static func tonUmwandeln(_ a: Arbeit, ffmpeg: String, fortschritt: @escaping @Sendable (Double, String) -> Void) async throws {
        let dauer = a.datei.technik.dauer ?? 0
        let ziel = a.auftrag.ziel?.audio?.rawValue ?? "?"
        let zeile: @Sendable (Int, String) -> Void = { kennung, z in
            guard kennung == 1, z.hasPrefix("out_time_us="), let us = Double(z.dropFirst(12)), dauer > 0 else { return }
            let s = us / 1e6
            fortschritt(min(1, max(0, s / dauer)), "Ton nach \(ziel): \(Self.zeit(s)) von \(Self.zeit(dauer))")
        }
        switch a.eingabe {
        case let .datei(pfad):
            let e = try await Unterprozess(ffmpeg, try tonArgumente(a.auftrag, technik: a.datei.technik, eingabe: pfad, ausgabe: a.ausgabe))
                .lauf(zeile: zeile)
            try Task.checkCancellation()
            guard e.status == 0 else { throw DienstFehler.programm("ffmpeg \(e.status): \(e.fehlertext)") }
        case let .strom(server, pfad):
            let rohr = try Unterprozess.Rohrpaar()
            let curl = server.strom(pfad)
            let ff = Unterprozess(ffmpeg, try tonArgumente(a.auftrag, technik: a.datei.technik, eingabe: "pipe:0", ausgabe: a.ausgabe))
            async let laden = curl.lauf(eingabe: .daten(server.konfig), ausgabe: .rohr(rohr))
            async let wandeln = ff.lauf(eingabe: .rohr(rohr), zeile: zeile)
            let (l, w) = try await (laden, wandeln)
            try Task.checkCancellation()
            guard w.status == 0 else {
                if l.status != 0, !l.leserFertig { throw DienstFehler.beimLaden("Original vom Server", datei: Serververbindung.dateiAus(pfad), l) }
                throw DienstFehler.programm("ffmpeg \(w.status): \(w.fehlertext)")
            }
            guard l.status == 0 || l.leserFertig else { throw DienstFehler.beimLaden("Original vom Server", datei: Serververbindung.dateiAus(pfad), l) }
        }
    }

    /// "3,1 GB", "512 MB", "12 KB" (Dezimal wie df -H).
    static func bytes(_ n: Int64) -> String {
        let d = Double(n)
        if d >= 1e9 { return String(format: "%.1f GB", d / 1e9).replacingOccurrences(of: ".", with: ",") }
        if d >= 1e6 { return "\(Int((d / 1e6).rounded())) MB" }
        return "\(Int((d / 1e3).rounded())) KB"
    }

    static func zeit(_ s: Double) -> String {
        let t = Int(s.rounded(.down))
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
    }

    // MARK: glaetten

    static func glaettenArgumente(_ a: Arbeit, eingabe: String) -> [String] {
        let bildrate = a.auftrag.parameter?["bildrate"]?.zahl ?? 60
        var r = ["glaetten", eingabe, a.ausgabe, "--bildrate", String(bildrate), "--ueberschreiben"]
        if let m = a.auftrag.parameter?["modus"]?.text { r += ["--modus", m] }
        if let q = a.auftrag.parameter?["qualitaet"]?.ganz { r += ["--qualitaet", String(q)] }
        if let b = a.auftrag.parameter?["bitrate_mbit"]?.zahl { r += ["--bitrate-mbit", String(b)] }
        return r
    }

    static func glaetten(_ a: Arbeit, selbst: String, fortschritt: @escaping @Sendable (Double, String) -> Void) async throws {
        guard case let .datei(eingabe) = a.eingabe else { throw DienstFehler.auftrag("Glaetten braucht die Datei") }
        // `glaetten` schreibt "\r 12.3 %  Meldung" nach stderr
        let e = try await Unterprozess(selbst, glaettenArgumente(a, eingabe: eingabe)).lauf { kennung, z in
            guard kennung == 2 else { return }
            let t = z.trimmingCharacters(in: .whitespaces)
            guard let p = t.firstIndex(of: "%"), let wert = Double(t[..<p].trimmingCharacters(in: .whitespaces)) else { return }
            fortschritt(min(1, wert / 100), t[t.index(after: p)...].trimmingCharacters(in: .whitespaces))
        }
        try Task.checkCancellation()
        guard e.status == 0 else {
            let letzte = e.fehlertext.split(whereSeparator: { $0 == "\n" || $0 == "\r" }).last.map(String.init) ?? ""
            throw DienstFehler.programm("glaetten \(e.status): \(letzte)")
        }
    }
}
