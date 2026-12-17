import Logging
import NIOConcurrencyHelpers
import NIOCore

/// Grenzen fuer Verbindungen (docs/offen.md 12): hoechstens so viele je Client-Adresse und insgesamt,
/// und ein Leerlauf-Zeitlimit. Mehr Verbindungen schliesst der Server sofort nach dem Annehmen
/// (vor TLS, ohne Antwort); das trifft Clients, die Verbindungen liegen lassen, nicht die, die
/// sie wiederverwenden. Ein Browser haelt 6 je Rechner, ein HLS-Player 2 bis 4.
final class Verbindungen: Sendable {
    let jeClient: Int
    let gesamt: Int
    /// Ohne Lesen und Schreiben so lange offen, dann zu; nil = ohne Grenze. Der Ereignisstrom schreibt
    /// alle 20 Sekunden ein Lebenszeichen, `abholen` wartet hoechstens 30 Sekunden: beide bleiben offen.
    let leerlauf: TimeAmount?
    private let stand = NIOLockedValueBox(Stand())

    struct Stand {
        var je: [String: Int] = [:]
        var summe = 0
        /// seit der letzten Logzeile abgewiesen
        var abgewiesen = 0
        var zuletztGemeldet: Int64 = 0
        /// seit dem Start, nur steigend (Tests warten darauf statt auf einen Stand von `offen`)
        var angenommenGesamt = 0
        var abgewiesenGesamt = 0
    }

    init(jeClient: Int = 32, gesamt: Int = 512, leerlauf: TimeAmount? = .seconds(300)) {
        self.jeClient = jeClient
        self.gesamt = gesamt
        self.leerlauf = leerlauf
    }

    /// Adresse ohne Port; nil, wenn unbekannt (dann zaehlt nur die Gesamtgrenze).
    static func schluessel(_ a: SocketAddress?) -> String { a?.ipAddress ?? "?" }

    /// true, wenn die Verbindung bleiben darf (dann `verlassen` beim Schliessen).
    func betreten(_ client: String) -> (Bool, meldung: String?) {
        stand.withLockedValue { s in
            let n = s.je[client, default: 0]
            guard n < jeClient, s.summe < gesamt else {
                s.abgewiesen += 1
                s.abgewiesenGesamt += 1
                // Hoechstens alle 60 Sekunden eine Logzeile
                let jetzt = Posix.jetzt
                guard jetzt - s.zuletztGemeldet >= 60 else { return (false, nil) }
                s.zuletztGemeldet = jetzt
                let grund = n >= jeClient ? "\(n) Verbindungen von \(client) (Grenze \(jeClient))" : "\(s.summe) Verbindungen (Grenze \(gesamt))"
                defer { s.abgewiesen = 0 }
                return (false, "Verbindung abgewiesen: \(grund), \(s.abgewiesen) seit der letzten Meldung")
            }
            s.je[client] = n + 1
            s.summe += 1
            s.angenommenGesamt += 1
            return (true, nil)
        }
    }

    func verlassen(_ client: String) {
        stand.withLockedValue { s in
            let n = s.je[client, default: 1] - 1
            s.je[client] = n > 0 ? n : nil
            s.summe = max(0, s.summe - 1)
        }
    }

    var offen: Int { stand.withLockedValue { $0.summe } }
    /// Angenommene und abgewiesene Verbindungen seit dem Start.
    var zaehler: (angenommen: Int, abgewiesen: Int) { stand.withLockedValue { ($0.angenommenGesamt, $0.abgewiesenGesamt) } }
    func offen(_ client: String) -> Int { stand.withLockedValue { $0.je[client, default: 0] } }
}

/// Erster Handler der Pipeline: zaehlt die Verbindung und weist sie ab, wenn die Grenze erreicht ist.
final class Verbindungswaechter: ChannelInboundHandler, Sendable {
    typealias InboundIn = NIOAny
    let verbindungen: Verbindungen
    let logger: Logger
    private let gezaehlt = NIOLockedValueBox<String?>(nil)

    init(_ v: Verbindungen, logger: Logger) {
        verbindungen = v
        self.logger = logger
    }

    func channelActive(context: ChannelHandlerContext) {
        let client = Verbindungen.schluessel(context.remoteAddress)
        let (ja, meldung) = verbindungen.betreten(client)
        if let meldung { logger.warning("\(meldung)") }
        guard ja else {
            context.close(promise: nil)
            return
        }
        gezaehlt.withLockedValue { $0 = client }
        context.fireChannelActive()
    }

    func channelInactive(context: ChannelHandlerContext) {
        if let c = gezaehlt.withLockedValue({ w -> String? in defer { w = nil }; return w }) { verbindungen.verlassen(c) }
        context.fireChannelInactive()
    }
}

/// Schliesst die Verbindung, wenn `IdleStateHandler` Leerlauf meldet.
final class Leerlaufschluss: ChannelInboundHandler, Sendable {
    typealias InboundIn = NIOAny

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if event is IdleStateHandler.IdleStateEvent {
            context.close(promise: nil)
            return
        }
        context.fireUserInboundEventTriggered(event)
    }
}
