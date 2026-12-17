import ArgumentParser
import FilmhortKern

#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif

/// `filmhort-server hls-messen`: HLS-Segmente einer Datei so bauen, wie der Server sie ausliefert (Index, zwei Durchlaeufe
/// je Segment, Daten in Stuecken), und dabei Zeit, Durchsatz, CPU und hoechsten Speicher messen (Auftrag Server 69,
/// Vorgabe 6). Liest nur; schreibt nichts, auch keine Sidecar. Zwei Aufrufe nebeneinander messen zwei Stroeme.
///
///     filmhort-server hls-messen /mnt/raid2/film-sicherung/archiv/the-odyssey-uhd/the-odyssey-uhd.img --playlist 800 --ab 600 --segmente 50
///
/// Ohne `--echtzeit` so schnell es geht (Durchsatz und CPU je Mbit/s), mit `--echtzeit` im Takt der Wiedergabe (jedes
/// Segment erst, wenn der Player es braucht, mit drei Segmenten Vorrat wie AVPlayer): dann zaehlt, ob jedes Segment
/// rechtzeitig fertig ist.
struct HLSMessen: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "hls-messen",
                                                    abstract: "HLS-Segmente einer Datei bauen und Zeit, Durchsatz, CPU und Speicher messen (nur lesend).")

    @Argument(help: "MKV, TS/M2TS oder Blu-ray-Abbild (.iso/.img).") var datei: String
    @Option(help: "Playlist im Abbild (800 fuer 00800.mpls); ohne Angabe die laengste.") var playlist: Int?
    @Option(help: "Ab diesem Segment.") var ab: Int = 0
    @Option(help: "So viele Segmente (0 = bis zum Ende).") var segmente: Int = 20
    @Flag(help: "Auch die Tonspuren bauen (je Segment nach dem Video).") var ton = false
    @Flag(help: "Im Takt der Wiedergabe statt so schnell wie moeglich.") var echtzeit = false

    func run() async throws {
        let l = try LokaleDatei(pfad: datei)
        let start = Uhr.jetzt
        let i: HLS.Index
        if datei.lowercased().hasSuffix(".iso") || datei.lowercased().hasSuffix(".img") {
            let nummer: Int
            if let playlist { nummer = playlist } else {
                let disc = try await BlurayDisc.open(try await AbbildDateien.oeffnen(try await Abbild.oeffnen(l)))
                guard let h = disc.mainPlaylist, let n = Int(h.name.prefix { $0 != "." }) else { throw ValidationError("keine Hauptplaylist") }
                nummer = n
            }
            i = try await HLS.abbildIndex(l, playlist: nummer)
        } else {
            i = try await HLS.index(l)
        }
        let dauer = Double(i.ns(i.abschnitte.last!.ende - i.abschnitte.first!.start)) / 1e9
        print("Index: \(i.abschnitte.count) Segmente, \(Self.zahl(dauer)) s, \(Uhr.ms(seit: start)) ms; Video \(i.videoCodecs); Ton "
              + (i.ton.isEmpty ? "keiner, den HLS traegt" : i.ton.map { "\($0.spur.nummer) \($0.codecs) \($0.spur.sprache)" }.joined(separator: ", ")))
        if let b = HLS.bandbreite(i) { print("BANDWIDTH \(b.spitze / 1000) kbit/s (Spitze), AVERAGE-BANDWIDTH \(b.mittel / 1000) kbit/s") }

        let bis = segmente == 0 ? i.abschnitte.count : min(i.abschnitte.count, ab + segmente)
        guard ab < bis else { throw ValidationError("--ab \(ab) hinter dem letzten Segment (\(i.abschnitte.count))") }
        let praefixe = ["v"] + (ton ? i.ton.map { "a\($0.spur.nummer)" } : [])
        let cpu0 = Self.cpu(), beginn = Uhr.jetzt
        var bytes = 0, laengste = 0.0, zuSpaet = 0, spielzeit = 0.0
        let t0 = Double(i.ns(i.abschnitte[ab].start)) / 1e9
        for n in ab..<bis {
            let a = i.abschnitte[n]
            let segDauer = Double(i.ns(a.ende - a.start)) / 1e9
            if echtzeit {
                // gebraucht, wenn die Wiedergabe drei Segmente vor diesem steht (Vorrat), gemessen ab dem ersten
                let faellig = max(0, Double(i.ns(a.start)) / 1e9 - t0 - 3 * 6)
                let jetzt = Double(Uhr.jetzt - beginn) / 1e9
                if faellig > jetzt { try await Task.sleep(nanoseconds: UInt64((faellig - jetzt) * 1e9)) }
            }
            let s = Uhr.jetzt
            var segBytes = 0
            for p in praefixe {
                let strom = try await HLS.segmentStrom(i, p, n, l)
                segBytes += strom.kopf.count
                try await strom.daten { segBytes += $0.count }
            }
            let sek = Double(Uhr.jetzt - s) / 1e9
            bytes += segBytes
            laengste = max(laengste, sek)
            spielzeit += segDauer
            if echtzeit, sek > segDauer { zuSpaet += 1 }
            print("  \(n): \(Self.zahl(segDauer)) s, \(segBytes / 1000) kB, \(Self.zahl(Double(segBytes) * 8 / segDauer / 1e6)) Mbit/s im Strom, "
                  + "gebaut in \(Int(sek * 1000)) ms (\(Self.zahl(segDauer / max(sek, 1e-6))) x Echtzeit)")
        }
        let wand = Double(Uhr.jetzt - beginn) / 1e9
        let cpu = Self.cpu() - cpu0
        print("Summe: \(bis - ab) Segmente, \(Self.zahl(spielzeit)) s Spielzeit, \(bytes / 1_000_000) MB in \(Self.zahl(wand)) s"
              + " = \(Self.zahl(Double(bytes) / 1_048_576 / wand)) MiB/s (\(Self.zahl(Double(bytes) * 8 / spielzeit / 1e6)) Mbit/s noetig)")
        print("CPU \(Self.zahl(cpu)) s (\(Int(cpu / wand * 100)) % eines Kerns), laengstes Segment \(Int(laengste * 1000)) ms, hoechster Speicher \(Self.rssMB()) MB"
              + (echtzeit ? ", zu spaet \(zuSpaet)" : ""))
    }

    static func zahl(_ d: Double) -> String { String(format3: (d * 10).rounded() / 10) }

    /// Benutzer- und Systemzeit des Prozesses in Sekunden.
    static func cpu() -> Double {
        var r = rusage()
        #if canImport(Glibc)
        getrusage(Int32(RUSAGE_SELF.rawValue), &r)   // Glibc: Enum __rusage_who
        #else
        getrusage(RUSAGE_SELF, &r)
        #endif
        return Double(r.ru_utime.tv_sec + r.ru_stime.tv_sec) + Double(r.ru_utime.tv_usec + r.ru_stime.tv_usec) / 1e6
    }

    /// Hoechster belegter Speicher (RSS) in MB; Linux zaehlt `ru_maxrss` in KiB, macOS in Bytes.
    static func rssMB() -> Int {
        var r = rusage()
        #if canImport(Glibc)
        getrusage(Int32(RUSAGE_SELF.rawValue), &r)   // Glibc: Enum __rusage_who
        #else
        getrusage(RUSAGE_SELF, &r)
        #endif
        #if canImport(Darwin)
        return Int(r.ru_maxrss) / 1_048_576
        #else
        return Int(r.ru_maxrss) / 1024
        #endif
    }
}
