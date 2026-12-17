import FilmhortKern
import NIOConcurrencyHelpers
import NIOPosix

/// Leserate im Hintergrund, solange ein Stream laeuft (Server-Sitzung 36, Auftrag 30 Punkt 3,
/// docs/server.md "Einlesen schonen").
///
/// Technik lesen, Kopfsummen und Pruefsummen gehen durch diese Bremse. Laeuft kein Stream, liest der Server
/// so schnell, wie die Platte kann. Laeuft einer (`Laststand.streamLaeuft`: Medienanfrage in den letzten 20 s),
/// darf das Lesen im Hintergrund zusammen hoechstens `rate` Bytes je Sekunde belegen; jeder Zugriff kostet
/// zusaetzlich `suchkosten` Bytes, weil auf einer drehenden Platte die Kopfbewegung teurer ist als die Bytes
/// (Technik eines Abbilds: viele kleine Lesezugriffe quer ueber die Datei). Die Rechnung ist ein Eimer mit
/// virtueller Zeit: jeder Zugriff schiebt `frei` um seine Kosten nach hinten; liegt `frei` mehr als `vorlauf`
/// Sekunden in der Zukunft, wartet der Leser den Rest. Endet der Stream, verfaellt die Schuld.
///
/// Hohe Last durch andere Programme (`Lastdruck`, Server-Sitzung 43, feiner in 44): mit Stream gilt dann
/// `rateBeiLast` (2 MiB/s) statt `rate`, ohne Stream nur die milde Stufe `rateOhneStream` (16 MiB/s) statt ungebremst. Gelesen wird auf den Threads von
/// `Hintergrund` mit niedriger Prioritaet, wenn die Bremse welche hat (`imHintergrund`).
///
/// Ersetzt die Pause "so lang wie das Lesen" je Datei bzw. Stueck (seit Server-Sitzung 17): die bremste eine
/// grosse Datei erst nach dem Lesen und eine Pruefsumme nur auf die Haelfte der Plattenrate.
final class Lesebremse: Sendable {
    enum Art: String, Sendable, CaseIterable {
        case technik, kopfsumme, pruefsumme
    }

    /// Zaehler seit dem Start (fuer `GET /metrics`).
    struct Stand: Sendable, Equatable {
        var bytes: [Art: UInt64] = [:]
        var zugriffe: [Art: UInt64] = [:]
        /// Sekunden, die das Lesen im Hintergrund wegen eines Streams oder hoher Last gewartet hat.
        var gewartet: Double = 0
        /// Davon bei hoher Last (mit oder ohne Stream).
        var gewartetLast: Double = 0
        /// Zugriffe, die bei hoher Last gezaehlt wurden.
        var zugriffeLast: UInt64 = 0
        /// Sekunden, die das Lesen im Hintergrund ganz geruht hat, weil ein HLS-Stream anlief (Teil von `gewartet`).
        var gewartetAnlauf: Double = 0
    }

    /// 8 MiB/s: zwei Streams mit 40 Mbit/s brauchen 10 MB/s, eine UHD-Blu-ray bis 16 MB/s; eine einzelne
    /// Platte am Pi liest um 100 MB/s am Stueck, aber nur rund 100 Zugriffe je Sekunde. Mit 8 MiB/s und
    /// 512 KiB je Zugriff bleiben dem Stream mindestens drei Viertel der Platte (Messung in docs/server.md).
    static let rateBeiStream: Double = 8 * 1_048_576
    static let suchkostenBeiStream: Double = 512 * 1024
    /// 2 MiB/s, wenn ein Stream laeuft und die Last hoch ist: dann teilt sich der Stream die Platte schon mit
    /// fremden Lesern, und jeder Zugriff des Hintergrunds kostet ihn mehr (2 MiB/s mit 512 KiB je Zugriff: hoechstens
    /// vier Kopfbewegungen je Sekunde).
    static let rateBeiLastUndStream: Double = 2 * 1_048_576
    /// 16 MiB/s, wenn kein Stream laeuft, aber andere Programme die Platte belasten (Server-Sitzung 44): nichts Eigenes
    /// zu schuetzen, nur Ruecksicht. Ein Sechstel einer Platte am Pi; ein Abbild mit 50 GB ist damit in 53 Minuten
    /// durchgerechnet (mit 8 MiB/s wie in Sitzung 43: 1 h 46 min, und am Pi des Owners war das fast immer).
    static let rateOhneStreamBeiLast: Double = 16 * 1_048_576

    let rate: Double
    let rateBeiLast: Double
    /// Ohne Stream bei hoher fremder Last (milde Stufe).
    let rateOhneStream: Double
    /// Threads mit niedriger Prioritaet fuer das Lesen selbst; nil (Tests): auf dem aufrufenden Thread.
    let hintergrund: Hintergrund?
    let suchkosten: Double
    /// So viele Sekunden Vorsprung darf das Lesen haben, bevor es wartet (kleine Zugriffe nicht einzeln bremsen).
    let vorlauf: Double
    /// Fragt, ob ein Stream laeuft; ohne (vor dem Lauschen, erstes Einlesen beim Start) nie.
    private let streamFrage: NIOLockedValueBox<Rueckruf<@Sendable () -> Bool>?>
    /// Fragt, ob die Last des Rechners hoch ist (`Lastdruck.hoch`); ohne nie.
    private let lastFrage: NIOLockedValueBox<Rueckruf<@Sendable () -> Bool>?>
    /// Fragt, ob gerade ein HLS-Stream anlaeuft (`Anlauf.aktiv`, Server-Sitzung 46); dann ruht das Lesen ganz.
    private let anlaufFrage = NIOLockedValueBox<Rueckruf<@Sendable () -> Bool>?>(nil)
    /// Laengstes Ruhen je Zugriff (ein Anlauf dauert hoechstens `Anlauf.sekunden`; danach greift die Rate wieder).
    static let anlaufHoechstens = Anlauf.sekunden
    private let uhr: @Sendable () -> Double
    private let schlafen: @Sendable (Double) async -> Void
    private let zustand = NIOLockedValueBox((frei: 0.0, stand: Stand()))

    init(rate: Double = Lesebremse.rateBeiStream, rateBeiLast: Double? = nil, rateOhneStream: Double? = nil, suchkosten: Double = Lesebremse.suchkostenBeiStream,
         vorlauf: Double = 0.25, hintergrund: Hintergrund? = nil,
         streamLaeuft: (@Sendable () -> Bool)? = nil, lastHoch: (@Sendable () -> Bool)? = nil,
         uhr: @escaping @Sendable () -> Double = { Anfragegrenze.uhr() },
         schlafen: @escaping @Sendable (Double) async -> Void = { s in try? await Task.sleep(for: .seconds(s)) }) {
        self.rate = rate
        self.rateBeiLast = rateBeiLast ?? rate * (Self.rateBeiLastUndStream / Self.rateBeiStream)
        self.rateOhneStream = rateOhneStream ?? rate * (Self.rateOhneStreamBeiLast / Self.rateBeiStream)
        self.hintergrund = hintergrund
        self.lastFrage = NIOLockedValueBox(lastHoch.map(Rueckruf.init))
        self.suchkosten = suchkosten
        self.vorlauf = vorlauf
        self.streamFrage = NIOLockedValueBox(streamLaeuft.map(Rueckruf.init))
        self.uhr = uhr
        self.schlafen = schlafen
    }

    /// Nach einem Lesezugriff mit `bytes` Bytes: zaehlen und, wenn ein Stream laeuft oder die Last hoch ist, so lange
    /// warten, bis die Rate wieder passt (Stream: `rate`, Stream und Last: `rateBeiLast`, nur Last: `rateOhneStream`).
    /// `folgt`: der Zugriff schliesst an den vorigen derselben Datei an (keine Kopfbewegung, keine Suchkosten).
    /// Gibt die gewartete Zeit zurueck (0 ohne Stream und ohne Last).
    @discardableResult
    func gelesen(_ bytes: Int, _ art: Art, folgt: Bool = false) async -> Double {
        let ruhe = await anlaufAbwarten()
        let laeuft = streamFrage.withLockedValue { $0 }?.aufruf() ?? false
        let hoch = lastFrage.withLockedValue { $0 }?.aufruf() ?? false
        let jetzt = uhr()
        let r = laeuft ? (hoch ? rateBeiLast : rate) : (hoch ? rateOhneStream : 0)
        let warten = zustand.withLockedValue { z -> Double in
            z.stand.bytes[art, default: 0] &+= UInt64(max(0, bytes))
            z.stand.zugriffe[art, default: 0] &+= 1
            if hoch { z.stand.zugriffeLast &+= 1 }
            guard r > 0 else { z.frei = jetzt; return 0 }
            z.frei = max(z.frei, jetzt) + (Double(max(0, bytes)) + (folgt ? 0 : suchkosten)) / r
            let w = z.frei - jetzt - vorlauf
            guard w > 0 else { return 0 }
            z.stand.gewartet += w
            if hoch { z.stand.gewartetLast += w }
            return w
        }
        if warten > 0 { await schlafen(warten) }
        return warten + ruhe
    }

    /// Laeuft ein HLS-Stream an, wartet das Lesen im Hintergrund, bis der Anlauf vorbei ist (in Schritten von 0,25 s,
    /// hoechstens `anlaufHoechstens`). Der Anlauf zaehlt ohnehin als Stream, danach gilt also die Rate mit Stream.
    private func anlaufAbwarten() async -> Double {
        guard let frage = anlaufFrage.withLockedValue({ $0 }), frage.aufruf() else { return 0 }
        let beginn = uhr()
        repeat { await schlafen(0.25) } while frage.aufruf() && uhr() - beginn < Self.anlaufHoechstens
        let w = uhr() - beginn
        zustand.withLockedValue { z in
            z.stand.gewartet += w
            z.stand.gewartetAnlauf += w
            // die Schuld aus der Zeit vor dem Ruhen verfaellt nicht, aber die Ruhe zaehlt als bezahlt
            z.frei = max(z.frei, uhr())
        }
        return w
    }

    /// Stream-Abfrage nachreichen (Start: die Bremse zaehlt schon beim ersten Einlesen, die Dienste kommen spaeter).
    func streamLaeuft(_ frage: @escaping @Sendable () -> Bool) { streamFrage.withLockedValue { $0 = Rueckruf(frage) } }

    /// Anlauf-Abfrage nachreichen (`Anlauf.aktiv`, erst nach dem Start der Dienste).
    func anlaufAktiv(_ frage: @escaping @Sendable () -> Bool) { anlaufFrage.withLockedValue { $0 = Rueckruf(frage) } }

    /// Last-Abfrage nachreichen (`Lastdruck`, erst nach dem Start der Dienste).
    func lastHoch(_ frage: @escaping @Sendable () -> Bool) { lastFrage.withLockedValue { $0 = Rueckruf(frage) } }

    /// Blockierende Arbeit (Lesen, Rechnen) auf einem Thread von `hintergrund`; ohne, oder wenn der Pool schon
    /// beendet ist, auf dem aufrufenden.
    func imHintergrund<T: Sendable>(_ arbeit: @escaping @Sendable () throws -> T) async throws -> T {
        guard let hintergrund else { return try arbeit() }
        do { return try await hintergrund.ausfuehren(arbeit) } catch is NIOThreadPoolError.ThreadPoolInactive { return try arbeit() }
    }

    func momentaufnahme() -> Stand { zustand.withLockedValue { $0.stand } }

    /// Laeuft ein Stream, ist die fremde Last hoch (fuer `einlesen.bremse` in `GET /einstellungen`).
    func lage() -> (stream: Bool, last: Bool) {
        (streamFrage.withLockedValue { $0 }?.aufruf() ?? false, lastFrage.withLockedValue { $0 }?.aufruf() ?? false)
    }
}

/// Bereichsleser, der jeden Zugriff durch die Lesebremse schickt (Technik lesen beim Einlesen). Ein Zugriff,
/// der dort beginnt, wo der vorige endete, gilt als fortlaufend (die Leser im Kern holen grosse Stuecke in
/// Bloecken von 64 KiB).
final class GebremsterLeser: Bereichsleser {
    let basis: any Bereichsleser
    let bremse: Lesebremse
    let art: Lesebremse.Art
    private let ende = NIOLockedValueBox<UInt64?>(nil)
    var groesse: UInt64 { basis.groesse }

    init(_ basis: any Bereichsleser, bremse: Lesebremse, art: Lesebremse.Art) {
        self.basis = basis
        self.bremse = bremse
        self.art = art
    }

    func lies(_ bereich: Range<UInt64>) async throws -> [UInt8] {
        let d: [UInt8]
        if let datei = basis as? LokaleDatei { d = try await bremse.imHintergrund { try datei.liesSynchron(bereich) } }
        else { d = try await basis.lies(bereich) }
        let folgt = ende.withLockedValue { e in
            defer { e = bereich.upperBound }
            return e == bereich.lowerBound
        }
        await bremse.gelesen(d.count, art, folgt: folgt)
        return d
    }
}

extension Katalog {
    /// Oeffnet eine Datei fuer das Lesen der Technik, mit Lesebremse, wenn es eine gibt.
    var technikOeffnen: @Sendable (String) throws -> any Bereichsleser {
        let bremse = lesebremse
        return { pfad in
            let d = try LokaleDatei(pfad: pfad)
            guard let bremse else { return d }
            return GebremsterLeser(d, bremse: bremse, art: .technik)
        }
    }
}

/// Closure in einer Klasse, damit sie in einem `NIOLockedValueBox` liegen kann (Server-Sitzung 37). Liegt die Closure
/// selbst im Kasten, reabstrahiert `withLockedValue { $0 }` sie bei jedem Zugriff (`inout`) und schreibt sie, in
/// einen weiteren Thunk gewickelt, zurueck: die Kette wuchs mit jedem Aufruf. Im Soak (Pruefsummen-Scan neben
/// zwei Streams, `gelesen` je MiB) lief der Stapel nach 19 Minuten ueber (SIGBUS "Thread stack size exceeded").
/// Eine Referenz im Kasten wird nicht reabstrahiert.
final class Rueckruf<F: Sendable>: Sendable {
    let aufruf: F
    init(_ aufruf: F) { self.aufruf = aufruf }
}
