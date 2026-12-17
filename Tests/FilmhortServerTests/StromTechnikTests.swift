import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_server

/// `technik` loser Stroeme (abgleich.md T1) ueber den Technikleser: Testmedien aus pruefen/testmedien.sh
/// und eine VOB aus den Testdaten der App; ohne die Dateien entfallen die Faelle.
@Suite(.timeLimit(.minutes(3))) struct StromTechnikTests {
    static let wurzel = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../..").standardized.path
    static let m2ts = wurzel + "/pruefen/testmedien/h264-1080p23976-sdr-m2ts.m2ts"
    static let vob = FileManager.default.homeDirectoryForCurrentUser.path + "/Projekte/filmhort-app/Testdaten/ntsc_2997.vob"

    static func groesse(_ p: String) -> UInt64 { (try? FileManager.default.attributesOfItem(atPath: p)[.size] as? UInt64) ?? 0 }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: m2ts)))
    func m2tsMitTonUndSprachen() async throws {
        let e = try await Technikleser.lies(pfad: Self.m2ts, groesse: Self.groesse(Self.m2ts))
        let t = e.technik
        #expect(t.container == .m2ts && t.dauer == 10.01 && (t.bitrate ?? 0) > 0)
        // Bildpunkte quadratisch (SPS-VUI): Anzeige wie die Aufloesung (Server-Sitzung 17)
        #expect(t.video == Technik.Video(codec: .h264, profil: "high", breite: 1920, hoehe: 1080, bildrate: 23.976,
                                         zeilensprung: false, hdr: [.sdr], anzeigeBreite: 1920, anzeigeHoehe: 1080, seitenverhaeltnis: "16:9"))
        #expect(t.audio.map(\.codec) == [.ac3, .ac3, .eac3])
        #expect(t.audio.map(\.kanaele) == [6, 2, 2])
        #expect(t.audio.map(\.sprache) == ["ger", "eng", "fre"])
        #expect(t.audio.map(\.spur) == [0x1100, 0x1101, 0x1102])
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: vob)))
    func vobAlsProgrammstrom() async throws {
        let e = try await Technikleser.lies(pfad: Self.vob, groesse: Self.groesse(Self.vob))
        let t = e.technik
        #expect(t.container == .mpegPs && abs((t.dauer ?? 0) - 20) < 0.1)
        #expect(t.video?.codec == .mpeg2 && t.video?.breite == 720 && t.video?.hoehe == 480 && t.video?.bildrate == 29.97)
        #expect(t.audio.map(\.codec) == [.ac3] && t.audio.first?.kanaele == 2)
    }

    @Test func keinStromBleibtContainer() async throws {
        let p = NSTemporaryDirectory() + "kein-\(UUID().uuidString).ts"
        try Data(repeating: 0x11, count: 4096).write(to: URL(fileURLWithPath: p))
        defer { try? FileManager.default.removeItem(atPath: p) }
        let e = try await Technikleser.lies(pfad: p, groesse: 4096)
        #expect(e.technik.container == .m2ts && e.technik.video == nil && e.technik.dauer == nil)
    }

    /// Blu-ray-Abbild aus `bdmv-zwei-clips` (hdiutil, nur macOS): Kanalzahl aus dem Clip, nicht aus der CLPI.

    static let appDaten = NSHomeDirectory() + "/Projekte/filmhort-app/Testdaten"

    /// Weicher Pulldown im losen VOB: Signal 29.97, Film 23.976, progressiv; echte Halbbilder bleiben Zeilensprung.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: appDaten + "/ntsc_pulldown.vob")))
    func pulldownImVOB() async throws {
        let p = try await Technikleser.lies(pfad: Self.appDaten + "/ntsc_pulldown.vob", groesse: Self.groesse(Self.appDaten + "/ntsc_pulldown.vob"))
        #expect(p.technik.video?.filmBildrate == 23.976 && p.technik.video?.zeilensprung == false, "\(String(describing: p.technik.video))")
        let h = try await Technikleser.lies(pfad: Self.appDaten + "/ntsc_halbbilder.vob", groesse: Self.groesse(Self.appDaten + "/ntsc_halbbilder.vob"))
        #expect(h.technik.video?.filmBildrate == nil && h.technik.video?.zeilensprung == true, "\(String(describing: h.technik.video))")
    }

    /// DVD-Abbild: Zeilensprung und Pulldown aus VTS_01_1.VOB. Die Mini-DVD (PAL) einmal wie erzeugt und
    /// einmal mit dem Pulldown-VOB an derselben Stelle (die IFO sagt weiter 25 Bilder/s: kein 3:2, aber progressiv).
    @Test(.enabled(if: FileManager.default.fileExists(atPath: appDaten + "/ntsc_pulldown.vob")))
    func dvdAbbildAbtastung() async throws {
        let fm = FileManager.default
        let o = NSTemporaryDirectory() + "dvd-\(UUID().uuidString)"
        defer { try? fm.removeItem(atPath: o) }
        func abbild(_ vob: String?) async throws -> Technik.Video? {
            let d = o + "/q" + (vob == nil ? "1" : "2")
            try fm.createDirectory(atPath: d, withIntermediateDirectories: true)
            try fm.copyItem(atPath: Self.wurzel + "/pruefen/testmedien/dvd-pal-zwei-kapitel/VIDEO_TS", toPath: d + "/VIDEO_TS")
            if let vob {
                try fm.removeItem(atPath: d + "/VIDEO_TS/VTS_01_1.VOB")
                try fm.copyItem(atPath: vob, toPath: d + "/VIDEO_TS/VTS_01_1.VOB")
            }
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
            p.arguments = ["makehybrid", "-quiet", "-udf", "-o", d + ".iso", d]
            try p.run()
            await p.beendet()
            return try await Technikleser.lies(pfad: d + ".iso", groesse: Self.groesse(d + ".iso")).technik.video
        }
        let pal = try await abbild(nil)
        #expect(pal?.bildrate == 25 && pal?.zeilensprung != nil && pal?.filmBildrate == nil, "\(String(describing: pal))")
        let pd = try await abbild(Self.appDaten + "/ntsc_pulldown.vob")
        #expect(pd?.zeilensprung == false && pd?.filmBildrate == nil, "\(String(describing: pd))")
    }

    /// Harte Telecine (Server-Sitzung 19): NTSC-DVD aus `dvd.py --hart-telecine` (300 Bilder 29,97i mit
    /// eingebranntem 3:2, ohne repeat_first_field). Der Server sieht Zeilensprung ohne `film_bildrate`, also
    /// `bild: zeilensprung`; dass es Telecine ist, erkennt erst der Umwandler mit `idet`.
    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: "/usr/bin/hdiutil") && FileManager.default.isExecutableFile(atPath: "/usr/bin/python3")
                   && testWerkzeug("ffmpeg") != nil))
    func dvdHarteTelecine() async throws {
        let fm = FileManager.default
        let o = NSTemporaryDirectory() + "telecine-\(UUID().uuidString)"
        defer { try? fm.removeItem(atPath: o) }
        try fm.createDirectory(atPath: o, withIntermediateDirectories: true)
        func lauf(_ programm: String, _ args: [String]) async throws -> Int32 {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: programm)
            p.arguments = args
            var umgebung = ProcessInfo.processInfo.environment
            umgebung["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
            p.environment = umgebung
            p.standardOutput = FileHandle.nullDevice
            try p.run()
            await p.beendet()
            return p.terminationStatus
        }
        #expect(try await lauf("/usr/bin/python3", ["-I", Self.wurzel + "/pruefen/werkzeuge/dvd.py", "--hart-telecine", o + "/q"]) == 0)
        #expect(try await lauf("/usr/bin/hdiutil", ["makehybrid", "-quiet", "-udf", "-o", o + "/telecine.iso", o + "/q/dvd-ntsc-hart-telecine"]) == 0)
        let t = try await Technikleser.lies(pfad: o + "/telecine.iso", groesse: Self.groesse(o + "/telecine.iso")).technik
        let v = try #require(t.video)
        #expect(v.bildrate == 29.97 && v.zeilensprung == true && v.filmBildrate == nil && v.breite == 720 && v.hoehe == 480, "\(v)")
        #expect(abs((t.dauer ?? 0) - 10.01) < 0.05, "\(String(describing: t.dauer))")
    }

    /// Falsche IFO-Dauer (Server-Sitzung 19): `dvd.py --falsche-ifo-dauer` (Strom 10 s, PGC 12 s). Der
    /// Server nimmt die Dauer der IFO; den Strom misst erst der Umwandler (Selbstpruefung gegen den Strom).
    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: "/usr/bin/hdiutil") && FileManager.default.isExecutableFile(atPath: "/usr/bin/python3")
                   && testWerkzeug("ffmpeg") != nil))
    func dvdFalscheIFODauer() async throws {
        let fm = FileManager.default
        let o = NSTemporaryDirectory() + "ifo-\(UUID().uuidString)"
        defer { try? fm.removeItem(atPath: o) }
        try fm.createDirectory(atPath: o, withIntermediateDirectories: true)
        for (programm, args) in [("/usr/bin/python3", ["-I", Self.wurzel + "/pruefen/werkzeuge/dvd.py", "--falsche-ifo-dauer", o + "/q"]),
                                 ("/usr/bin/hdiutil", ["makehybrid", "-quiet", "-udf", "-o", o + "/ifo.iso", o + "/q/dvd-pal-falsche-ifo-dauer"])] {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: programm)
            p.arguments = args
            p.environment = ["PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"]
            p.standardOutput = FileHandle.nullDevice
            try p.run()
            await p.beendet()
            #expect(p.terminationStatus == 0, "\(programm)")
        }
        let t = try await Technikleser.lies(pfad: o + "/ifo.iso", groesse: Self.groesse(o + "/ifo.iso")).technik
        #expect(abs((t.dauer ?? 0) - 12) < 0.05 && t.video?.bildrate == 25, "\(String(describing: t.dauer))")
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: wurzel + "/pruefen/testmedien/bdmv-zwei-clips/BDMV")
                   && FileManager.default.isExecutableFile(atPath: "/usr/bin/hdiutil")))
    func blurayKanaeleAusDemClip() async throws {
        let o = NSTemporaryDirectory() + "bd-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: o, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: o) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        p.arguments = ["makehybrid", "-quiet", "-udf", "-o", o + "/zwei.iso", Self.wurzel + "/pruefen/testmedien/bdmv-zwei-clips"]
        try p.run()
        await p.beendet()
        let e = try await Technikleser.lies(pfad: o + "/zwei.iso", groesse: Self.groesse(o + "/zwei.iso"))
        #expect(e.technik.audio.map(\.kanaele) == [6, 2] && e.technik.audio.map(\.sprache) == ["ger", "eng"])
    }
}
