import NIOConcurrencyHelpers

/// Anlauf eines HLS-Streams (Server-Sitzung 46, Auftrag 40 Punkt 2, docs/server.md "HLS-Start unter Last").
///
/// Lauf 42 am Pi: unter fremder Last (GitLab, iowait 62 %) brauchte das zweite Tonsegment am Anfang 11,35 s. Der Server
/// liest ein Segment in Fenstern von 1 MiB, eines nach dem anderen; unter fremder Last wartet jedes Fenster einzeln in der
/// Warteschlange der Platte. Am Anfang hat der Player keinen Vorrat, jede dieser Wartezeiten sieht der Zuschauer.
///
/// Ein Anlauf beginnt mit der ersten Anfrage eines Streams (Datei, Playlist, Winkel, Zuschauer: `schluessel`) nach `pause` Sekunden ohne
/// Anfrage, mit jedem Sprung (Spulen) und, wenn bisher nur Master oder Playlists abgerufen wurden, mit der ersten
/// Anfrage nach Ablauf von `sekunden` (seit Server-Sitzung 48, Lauf 45), und endet, sobald je `segmente` Video- und Tonsegmente geliefert sind,
/// spaetestens nach `sekunden`. Waehrenddessen:
/// - fordert der Server den Bereich jedes Segments und des naechsten im Voraus an (`Vorlesbar`: die Platte bekommt
///   alles auf einmal statt Fenster fuer Fenster);
/// - ruht das Lesen im Hintergrund ganz (Technik, Kopfsummen, Pruefsummen; `Lesebremse.anlaufAktiv`), statt mit
///   2 oder 8 MiB/s weiterzulaufen;
/// - warten Segmente anderer, schon laufender Streams vor dem Lesen, bis der Anlauf vorbei ist, hoechstens
///   `vorrangHoechstens` Sekunden (sie haben Vorrat im Player, der anlaufende nicht).
///
/// Gemessen wird die Zeit vom Beginn bis zum ersten gelieferten Video- und Tonsegment (`filmhort_hls_anlauf_*`);
/// ueber `langsam` Sekunden schreibt der Server eine Logzeile.
final class Anlauf: Sendable {
    static let sekunden: Double = 10
    static let segmente = 3
    /// So lange ohne Anfrage, dann beginnt die naechste einen neuen Anlauf (wie `Laststand.streamNachlauf`).
    static let pause: Double = 20
    static let langsam: Double = 2
    static let vorrangHoechstens: Double = 2
    /// Mehr Streams merkt sich der Anlauf nicht (der aelteste faellt heraus).
    static let hoechstensStroeme = 16

    enum Art: Sendable, Equatable { case video, ton, sonst }

    struct Stand: Sendable, Equatable {
        var anlaeufe: UInt64 = 0
        /// Anlaeufe, die bis zum ersten Video- und Tonsegment laenger als `langsam` brauchten.
        var langsam: UInt64 = 0
        var letzterMs: Int?
        var hoechstMs = 0
        var summeMs: UInt64 = 0
        /// Fertig gemessene Anlaeufe (fuer den Mittelwert).
        var gemessen: UInt64 = 0
        /// Sekunden, die Segmente laufender Streams wegen eines Anlaufs gewartet haben.
        var vorrangGewartet: Double = 0
        var aktiv = 0
    }

    /// Ergebnis eines fertigen Anlaufs, fuer die Logzeile.
    struct Ergebnis: Sendable, Equatable {
        var strom: String
        var sekunden: Double
        var laengste: String
        var laengsteSekunden: Double
    }

    private struct Strom {
        var beginn: Double
        var zuletzt: Double
        var video = 0, ton = 0
        var videoFertig = false, tonFertig = false
        var gemessen = false
        var letzte: [String: Int] = [:]
        var laengste = ""
        var laengsteSekunden = 0.0
    }

    private let zustand = NIOLockedValueBox((stroeme: [String: Strom](), stand: Stand()))
    private let uhr: @Sendable () -> Double
    private let schlafen: @Sendable (Double) async -> Void

    init(uhr: @escaping @Sendable () -> Double = { Anfragegrenze.uhr() },
         schlafen: @escaping @Sendable (Double) async -> Void = { s in try? await Task.sleep(for: .seconds(s)) }) {
        self.uhr = uhr
        self.schlafen = schlafen
    }

    static func art(_ praefix: String) -> Art { praefix == "v" ? .video : praefix.hasPrefix("a") ? .ton : .sonst }

    /// Schluessel eines Streams: Datei, Playlist, Winkel und der Zuschauer (Token und Gegenstelle). Ohne den Zuschauer
    /// galten zwei Geraete, die dieselbe Datei an verschiedenen Stellen abspielen, als *ein* Stream, der bei jeder
    /// Anfrage springt (Soak lokal, Server-Sitzung 49: v-26, v-28, v-6, v-9 innerhalb von 21 s): jede Anfrage begann einen
    /// neuen Anlauf mit Vorauslesen, liess andere Streams auf den Vorrang warten und meldete "langsam".
    static func schluessel(datei: String, playlist: String?, winkel: String, token: Int64?, adresse: String) -> String {
        "\(datei)|\(playlist ?? "")|\(winkel)|\(token.map(String.init) ?? "-")|\(adresse)"
    }

    private static func imAnlauf(_ s: Strom, _ jetzt: Double) -> Bool {
        jetzt - s.beginn < sekunden && (s.video < segmente || s.ton < segmente)
    }

    /// Eine Anfrage des Streams kommt an (`nummer` bei Segmenten). Gibt zurueck, ob sie zum Anlauf gehoert.
    @discardableResult
    func anfrage(_ strom: String, praefix: String = "", nummer: Int? = nil) -> Bool {
        let jetzt = uhr()
        return zustand.withLockedValue { z in
            var s = z.stroeme[strom] ?? Strom(beginn: jetzt, zuletzt: -.infinity)
            var neu = jetzt - s.zuletzt > Self.pause
            if let n = nummer, let l = s.letzte[praefix], n < l || n > l + 2 { neu = true }
            // Nur Master oder Playlists abgerufen (Detailseite, Pruefwerkzeug) und das Fenster ist vorbei: der Player
            // beginnt erst jetzt (Lauf 45: 18,4 s "langsam" gemessen und kein Vorrang, weil S71 vorher master.m3u8 las)
            if s.letzte.isEmpty, jetzt - s.beginn >= Self.sekunden { neu = true }
            if neu {
                s = Strom(beginn: jetzt, zuletzt: jetzt)
                z.stand.anlaeufe &+= 1
            }
            s.zuletzt = jetzt
            if let n = nummer { s.letzte[praefix] = n }
            z.stroeme[strom] = s
            if z.stroeme.count > Self.hoechstensStroeme, let alt = z.stroeme.min(by: { $0.value.zuletzt < $1.value.zuletzt })?.key {
                z.stroeme[alt] = nil
            }
            return Self.imAnlauf(s, jetzt)
        }
    }

    /// Ein Teil des Streams ist geliefert (`seit`: Beginn der Anfrage). Gibt das Ergebnis zurueck, wenn damit das erste
    /// Video- und Tonsegment des Anlaufs da sind (einmal je Anlauf).
    func geliefert(_ strom: String, praefix: String, name: String, seit: Double) -> Ergebnis? {
        let jetzt = uhr()
        return zustand.withLockedValue { z -> Ergebnis? in
            guard var s = z.stroeme[strom], seit >= s.beginn else { return nil }
            defer { z.stroeme[strom] = s }
            if Self.imAnlauf(s, jetzt) || !s.gemessen, jetzt - seit > s.laengsteSekunden {
                s.laengste = name
                s.laengsteSekunden = jetzt - seit
            }
            switch Self.art(praefix) {
            case .video: s.video += 1; s.videoFertig = true
            case .ton: s.ton += 1; s.tonFertig = true
            case .sonst: break
            }
            guard !s.gemessen, s.videoFertig, s.tonFertig else { return nil }
            s.gemessen = true
            let d = jetzt - s.beginn, ms = Int((d * 1000).rounded())
            z.stand.letzterMs = ms
            z.stand.hoechstMs = max(z.stand.hoechstMs, ms)
            z.stand.summeMs &+= UInt64(ms)
            z.stand.gemessen &+= 1
            if d > Self.langsam { z.stand.langsam &+= 1 }
            return Ergebnis(strom: strom, sekunden: d, laengste: s.laengste, laengsteSekunden: s.laengsteSekunden)
        }
    }

    /// Laeuft gerade ein Anlauf (ausser dem von `ausser`)?
    func aktiv(ausser: String? = nil) -> Bool {
        let jetzt = uhr()
        return zustand.withLockedValue { z in z.stroeme.contains { $0.key != ausser && Self.imAnlauf($0.value, jetzt) } }
    }

    /// Vor dem Lesen eines Segments, das nicht zum Anlauf gehoert: warten, solange ein anderer Stream anlaeuft,
    /// hoechstens `vorrangHoechstens`. Gibt die gewartete Zeit zurueck.
    @discardableResult
    func vorrang(_ strom: String) async -> Double {
        let beginn = uhr()
        while aktiv(ausser: strom), uhr() - beginn < Self.vorrangHoechstens {
            await schlafen(0.05)
        }
        let w = uhr() - beginn
        if w > 0 { zustand.withLockedValue { $0.stand.vorrangGewartet += w } }
        return w
    }

    func momentaufnahme() -> Stand {
        let jetzt = uhr()
        return zustand.withLockedValue { z in
            var s = z.stand
            s.aktiv = z.stroeme.values.filter { Self.imAnlauf($0, jetzt) }.count
            return s
        }
    }
}
