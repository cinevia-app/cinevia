import NIOConcurrencyHelpers
import NIOCore
import NIOHTTP1

/// Was eine Verbindung gerade ausliefert (Datei-Bereich oder HLS-Segment): weiter nach
/// `channelWritabilityChanged`, abbrechen, wenn der Client weg ist.
protocol Lieferung: AnyObject {
    func weiter()
    func abbrechen()
}

extension Auslieferung: Lieferung {}

/// Zwischen dem Bau eines HLS-Segments (Task, HLS+Stueckweise.swift) und dem Event-Loop: der Bau
/// gibt Stuecke hinein und wartet, solange mehr als `grenze` Bytes noch nicht im Socket liegen
/// (Rueckdruck vom Client); die Auslieferung nimmt sie heraus und gibt sie nach dem Schreiben frei.
final class Rohr: Sendable {
    enum Entnahme { case stueck([UInt8]), leer, ende(Result<Void, Error>) }

    private struct Zustand {
        var stuecke: [[UInt8]] = []
        var lesen = 0
        /// Hineingegeben und noch nicht freigegeben (im Rohr oder im Kanal).
        var bytes = 0
        var ende: Result<Void, Error>?
        var abgebrochen = false
        var wartet: CheckedContinuation<Void, Error>?
        var melden: (@Sendable () -> Void)?
    }

    let grenze: Int
    private let stand: Pufferstand?
    private let zustand = NIOLockedValueBox(Zustand())

    init(grenze: Int, stand: Pufferstand?) {
        self.grenze = grenze
        self.stand = stand
    }

    /// Wird gerufen, wenn es etwas zu nehmen gibt (oder das Ende); von beliebigem Thread.
    func beiNeuem(_ f: @escaping @Sendable () -> Void) { zustand.withLockedValue { $0.melden = f } }

    var gehalten: Int { zustand.withLockedValue { $0.bytes } }

    /// Gibt ein Stueck hinein und wartet, bis wieder Platz ist. Wirft, wenn der Client weg ist.
    func geben(_ s: [UInt8]) async throws {
        guard !s.isEmpty else { return }
        let melden: (@Sendable () -> Void)? = try zustand.withLockedValue { z in
            if z.abgebrochen { throw CancellationError() }
            z.stuecke.append(s)
            z.bytes += s.count
            return z.melden
        }
        stand?.aendere(s.count)
        melden?()
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            let sofort: Result<Void, Error>? = zustand.withLockedValue { z in
                if z.abgebrochen { return .failure(CancellationError()) }
                if z.bytes <= grenze { return .success(()) }
                z.wartet = c
                return nil
            }
            if let sofort { c.resume(with: sofort) }
        }
    }

    /// Der Bau ist fertig (oder gescheitert).
    func schliessen(_ r: Result<Void, Error>) {
        let melden = zustand.withLockedValue { z in z.ende = z.ende ?? r; return z.melden }
        melden?()
    }

    func nehmen() -> Entnahme {
        zustand.withLockedValue { z in
            if z.lesen < z.stuecke.count {
                let s = z.stuecke[z.lesen]
                z.lesen += 1
                if z.lesen == z.stuecke.count { z.stuecke.removeAll(keepingCapacity: true); z.lesen = 0 }
                return .stueck(s)
            }
            return z.ende.map { .ende($0) } ?? .leer
        }
    }

    /// `n` Bytes liegen im Socket.
    func freigeben(_ n: Int) {
        let w: CheckedContinuation<Void, Error>? = zustand.withLockedValue { z in
            z.bytes -= n
            guard z.bytes <= grenze, let w = z.wartet else { return nil }
            z.wartet = nil
            return w
        }
        stand?.aendere(-n)
        w?.resume()
    }

    /// Der Client ist weg: alles verwerfen, den Bau beenden.
    func abbrechen() {
        let (w, rest): (CheckedContinuation<Void, Error>?, Int) = zustand.withLockedValue { z in
            guard !z.abgebrochen else { return (nil, 0) }
            z.abgebrochen = true
            let rest = z.bytes
            z.stuecke = []
            z.lesen = 0
            z.bytes = 0
            let w = z.wartet
            z.wartet = nil
            z.melden = nil
            return (w, rest)
        }
        stand?.aendere(-rest)
        w?.resume(throwing: CancellationError())
    }
}

/// Liefert einen HLS-Segmentstrom aus: Kopf (`moof`, `mdat`-Kopf), dann die Proben, wie der Bau sie
/// liefert. Je Verbindung liegen hoechstens `Rohr.grenze` Bytes plus ein Stueck (256 KiB) und das
/// Lesefenster des Baus (1 MiB) im Speicher. Laeuft auf dem Event-Loop des Kanals; der Bau als Task.
final class Segmentlieferung: Lieferung {
    private let kontext: ChannelHandlerContext
    private let rohr: Rohr
    private let strom: HLS.Segmentstrom
    private let messwerte: Messwerte?
    private let zaehler: HLSSegmentstand?
    private let fertig: (Result<UInt64, Error>) -> Void
    private var bau: Task<Void, Never>?
    private var imKanal = 0
    private var beendet = false
    private var inWeiter = false
    private var nochmal = false
    private(set) var geschrieben: UInt64 = 0

    init(kontext: ChannelHandlerContext, strom: HLS.Segmentstrom, grenze: Int, zaehler: HLSSegmentstand?, messwerte: Messwerte?,
         fertig: @escaping (Result<UInt64, Error>) -> Void) {
        self.kontext = kontext
        self.strom = strom
        self.zaehler = zaehler
        self.rohr = Rohr(grenze: grenze, stand: zaehler?.stand)
        self.messwerte = messwerte
        self.fertig = fertig
    }

    func start() {
        let gebunden = NIOLoopBound(self, eventLoop: kontext.eventLoop)
        let schleife = kontext.eventLoop
        rohr.beiNeuem { schleife.execute { gebunden.value.weiter() } }
        let rohr = self.rohr, strom = self.strom
        bau = Task {
            do {
                try await rohr.geben(strom.kopf)
                try await strom.daten { try await rohr.geben($0) }
                rohr.schliessen(.success(()))
            } catch {
                rohr.schliessen(.failure(error))
            }
        }
        zaehler?.beginnt()
        weiter()
    }

    func weiter() {
        if inWeiter { nochmal = true; return }
        inWeiter = true
        defer { inWeiter = false }
        repeat {
            nochmal = false
            durchlauf()
        } while nochmal && !beendet
    }

    private func durchlauf() {
        while !beendet, kontext.channel.isWritable {
            switch rohr.nehmen() {
            case let .stueck(s):
                let n = s.count
                geschrieben += UInt64(n)
                messwerte?.gesendet(n)
                imKanal += 1
                let versprechen = kontext.eventLoop.makePromise(of: Void.self)
                versprechen.futureResult.assumeIsolated().whenComplete { _ in
                    self.imKanal -= 1
                    self.rohr.freigeben(n)
                    self.weiter()
                }
                kontext.writeAndFlush(NIOAny(HTTPServerResponsePart.body(.byteBuffer(kontext.channel.allocator.buffer(bytes: s)))),
                                      promise: versprechen)
            case .leer:
                return
            case let .ende(r):
                guard imKanal == 0 else { return }
                switch r {
                case .success: beende(geschrieben == UInt64(strom.laenge) ? .success(geschrieben)
                                      : .failure(HLS.StueckFehler.anders(erwartet: strom.laenge, erhalten: Int(geschrieben))))
                case let .failure(f): beende(.failure(f))
                }
                return
            }
        }
    }

    func abbrechen() {
        guard !beendet else { return }
        beendet = true
        zaehler?.endet()
        bau?.cancel()
        rohr.abbrechen()
    }

    private func beende(_ r: Result<UInt64, Error>) {
        guard !beendet else { return }
        beendet = true
        zaehler?.endet()
        rohr.abbrechen()
        fertig(r)
    }
}

/// `filmhort_speicher_zwischenspeicher_*{speicher="hls_segmente"}`: was laufende Segmentanfragen halten
/// (Lesefenster, Ton, Stuecke im Rohr und im Kanal). Kein Zwischenspeicher im engeren Sinn: nichts
/// bleibt nach der Anfrage, Leeren nach Leerlauf entfaellt.
final class HLSSegmentstand: Zwischenablage {
    let stand = Pufferstand()
    private let laufend = NIOLockedValueBox(0)

    func beginnt() { laufend.withLockedValue { $0 += 1 } }
    func endet() { laufend.withLockedValue { $0 -= 1 } }
    var anzahl: Int { laufend.withLockedValue { $0 } }

    func speicherstaende(jetzt: Double) async -> [Speicherstand] {
        [Speicherstand(name: "hls_segmente", eintraege: anzahl, bytes: max(0, stand.aktuell))]
    }

    func leeren(nachLeerlauf sekunden: Double, jetzt: Double) async -> Int { 0 }
}
