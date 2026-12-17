#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif
import FilmhortKern
import NIOConcurrencyHelpers
import NIOCore
import NIOHTTP1
import NIOPosix

/// Liefert einen Byte-Bereich einer Datei als HTTP-Koerper aus. Liest in Bloecken auf dem
/// Thread-Pool (pread, kein gemeinsamer Dateizeiger) und haelt bis zu `vorauslesen` Bytes
/// unterwegs, damit Platte (USB-RAID, NFS) und Netz gleichzeitig arbeiten.
///
/// Rueckstau: Ein Block zaehlt so lange gegen `vorauslesen`, bis seine Schreib-Promise erfuellt
/// ist, also bis er (bei TLS: verschluesselt) im Socket liegt. Jeder Block wird einzeln
/// geschrieben und sofort geflusht, damit der Kanal ihn sieht und `isWritable` stimmt; ohne Flush
/// sammelt der TLS-Handler den Klartext, der Kanal bleibt "beschreibbar", und alles Bereitliegende
/// laeuft auf einmal durch (so stieg der Speicher auf dem Pi bei 3 Streams auf 830 MB).
/// `weiter()` setzt nach `channelWritabilityChanged` und nach jeder erfuellten Promise fort.
///
/// Alles ausser dem eigentlichen Lesen laeuft auf dem Event-Loop des Kanals.
final class Auslieferung {
    private let kontext: ChannelHandlerContext
    private let fd: CInt
    private let karte: [Abschnitt]?
    private let pool: NIOThreadPool
    private let blockgroesse: Int
    private let vorauslesen: Int
    private let ende: UInt64
    private var naechsteLesePosition: UInt64
    private var naechsteLeseNummer = 0
    private var naechsteSchreibNummer = 0
    private var bereit: [Int: ByteBuffer] = [:]
    private var unterwegs = 0
    /// Gelesene oder in Lesung befindliche Bytes, deren Schreiben noch nicht abgeschlossen ist.
    private var gepuffert = 0
    private var imKanal = 0
    private var inWeiter = false
    private var nochmal = false
    private var beendet = false
    private var fdGeschlossen = false
    private let fertig: (Result<UInt64, Error>) -> Void
    private let stand: Pufferstand?
    /// Bytes und laufende Streams fuer `GET /metrics`.
    private let messwerte: Messwerte?
    private var gestartet = false
    private(set) var geschrieben: UInt64 = 0

    init(kontext: ChannelHandlerContext, fd: CInt, bereich: Range<UInt64>, karte: [Abschnitt]? = nil, pool: NIOThreadPool,
         blockgroesse: Int, vorauslesen: Int, stand: Pufferstand? = nil, messwerte: Messwerte? = nil,
         fertig: @escaping (Result<UInt64, Error>) -> Void) {
        self.stand = stand
        self.messwerte = messwerte
        self.kontext = kontext
        self.fd = fd
        self.karte = karte
        self.pool = pool
        self.blockgroesse = blockgroesse
        self.vorauslesen = max(vorauslesen, blockgroesse)
        self.naechsteLesePosition = bereich.lowerBound
        self.ende = bereich.upperBound
        self.fertig = fertig
        if karte == nil { Self.leseHinweis(fd, bereich) }
    }

    /// Sagt dem Kernel, dass sequenziell gelesen wird (groesseres Readahead).
    static func leseHinweis(_ fd: CInt, _ bereich: Range<UInt64>) {
        #if os(Linux)
        _ = posix_fadvise(fd, off_t(bereich.lowerBound), off_t(bereich.count), Int32(POSIX_FADV_SEQUENTIAL))
        #elseif canImport(Darwin)
        _ = fcntl(fd, F_RDAHEAD, 1)
        #endif
    }

    func start() {
        if !gestartet, !beendet { gestartet = true; messwerte?.streamBeginnt() }
        weiter()
    }

    /// Schreibt, was bereitliegt, und stoesst neue Lesevorgaenge an. Wiedereintritt (eine Promise,
    /// die schon im Schreibaufruf erfuellt wird) wird zu einem weiteren Durchlauf der Schleife.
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
        guard !beendet else { return }
        while kontext.channel.isWritable, let b = bereit.removeValue(forKey: naechsteSchreibNummer) {
            naechsteSchreibNummer += 1
            let n = b.readableBytes
            geschrieben += UInt64(n)
            messwerte?.gesendet(n)
            imKanal += 1
            let versprechen = kontext.eventLoop.makePromise(of: Void.self)
            versprechen.futureResult.assumeIsolated().whenComplete { _ in
                self.imKanal -= 1
                if !self.beendet {
                    self.gepuffert -= n
                    self.stand?.aendere(-n)
                }
                self.weiter()
            }
            kontext.writeAndFlush(NIOAny(HTTPServerResponsePart.body(.byteBuffer(b))), promise: versprechen)
            if beendet { return }
        }

        if naechsteLesePosition >= ende && unterwegs == 0 && bereit.isEmpty && imKanal == 0 {
            beende(.success(geschrieben))
            return
        }
        while !beendet && naechsteLesePosition < ende && gepuffert + blockgroesse <= vorauslesen {
            let n = Int(min(UInt64(blockgroesse), ende - naechsteLesePosition))
            let position = naechsteLesePosition, nummer = naechsteLeseNummer
            naechsteLesePosition += UInt64(n)
            naechsteLeseNummer += 1
            gepuffert += n
            stand?.aendere(n)
            unterwegs += 1
            // Puffer auf dem Event-Loop anlegen (dort wird er auch frei), der Pool-Thread fuellt nur.
            // Mit mimalloc (Static Linux SDK) halten sonst viele Pool-Threads je eigene Seiten.
            let kiste = Kiste(kontext.channel.allocator.buffer(capacity: n))
            let fd = self.fd, karte = self.karte
            pool.runIfActive(eventLoop: kontext.eventLoop) {
                try Self.lies(fd: fd, ab: position, anzahl: n, karte: karte, in: kiste.nimm())
            }.assumeIsolated().whenComplete { ergebnis in
                self.unterwegs -= 1
                switch ergebnis {
                case let .success(b): if !self.beendet { self.bereit[nummer] = b }
                case let .failure(f): self.beende(.failure(f))
                }
                if self.beendet { self.schliesseWennFrei() } else { self.weiter() }
            }
        }
    }

    /// Der Kanal ist weg: nichts mehr schreiben, Datei schliessen, sobald kein Lesen mehr laeuft.
    func abbrechen() {
        guard !beendet else { return }
        beendet = true
        if gestartet { messwerte?.streamEndet() }
        raeumeAuf()
    }

    private func beende(_ r: Result<UInt64, Error>) {
        guard !beendet else { return }
        beendet = true
        if gestartet { messwerte?.streamEndet() }
        raeumeAuf()
        fertig(r)
    }

    /// Bereitliegende Bloecke verwerfen; was noch gelesen wird oder im Kanal liegt, meldet sich
    /// spaeter ab. Der Zaehler wird hier fuer alles Offene auf einmal zurueckgesetzt.
    private func raeumeAuf() {
        bereit.removeAll()
        stand?.aendere(-gepuffert)
        gepuffert = 0
        schliesseWennFrei()
    }

    private func schliesseWennFrei() {
        if unterwegs == 0 && !fdGeschlossen {
            fdGeschlossen = true
            close(fd)
        }
    }

    /// Liest `anzahl` Bytes ab `position` der Datei; mit `karte` liegt die Datei in Abschnitten
    /// eines Abbilds (Luecken als Nullen).
    static func lies(fd: CInt, ab position: UInt64, anzahl: Int, karte: [Abschnitt]? = nil, in b: consuming ByteBuffer) throws -> ByteBuffer {
        let speicherVorher = b.withVeryUnsafeBytes { UInt(bitPattern: $0.baseAddress) }
        let gelesen = try b.writeWithUnsafeMutableBytes(minimumWritableBytes: anzahl) { ziel -> Int in
            guard let karte else { return try voll(fd, ziel.baseAddress!, anzahl, position) }
            let ende = position + UInt64(anzahl)
            var dateiPos: UInt64 = 0, fertig = 0
            for a in karte {
                let aEnde = dateiPos + a.laenge
                if aEnde > position, dateiPos < ende {
                    let von = max(position, dateiPos), bis = min(ende, aEnde), n = Int(bis - von)
                    let z = ziel.baseAddress! + Int(von - position)
                    if let p = a.position {
                        guard try voll(fd, z, n, p + (von - dateiPos)) == n else { break }
                    } else {
                        memset(z, 0, n)
                    }
                    fertig += n
                }
                dateiPos = aEnde
                if dateiPos >= ende { break }
            }
            return fertig
        }
        guard gelesen == anzahl else { throw AuslieferungsFehler.kuerzer }
        assert(b.withVeryUnsafeBytes { UInt(bitPattern: $0.baseAddress) } == speicherVorher, "Puffer wurde kopiert (Copy-on-Write)")
        return b
    }

    /// pread bis `anzahl` Bytes oder Dateiende; gibt die gelesene Zahl zurueck.
    private static func voll(_ fd: CInt, _ ziel: UnsafeMutableRawPointer, _ anzahl: Int, _ position: UInt64) throws -> Int {
        var fertig = 0
        while fertig < anzahl {
            let r = pread(fd, ziel + fertig, anzahl - fertig, off_t(position) + off_t(fertig))
            if r < 0 {
                if errno == EINTR { continue }
                throw AuslieferungsFehler.lesen(errno)
            }
            if r == 0 { break }
            fertig += r
        }
        return fertig
    }
}

/// Wie viele Bytes alle Auslieferungen zusammen halten (gelesen oder im Kanal), mit Hoechststand.
/// Fuer Tests und das Log; die Grenze je Stream ist `vorauslesen`.
final class Pufferstand: Sendable {
    private let werte = NIOLockedValueBox((aktuell: 0, hoechst: 0, zuletzt: -1_000_000.0))
    func aendere(_ n: Int) {
        let jetzt = Anfragegrenze.uhr()
        werte.withLockedValue { w in
            w.aktuell += n
            w.hoechst = max(w.hoechst, w.aktuell)
            w.zuletzt = jetzt
        }
    }
    /// Zeitpunkt (monoton) des letzten gelesenen oder geschriebenen Blocks einer Auslieferung.
    var zuletzt: Double { werte.withLockedValue { $0.zuletzt } }
    var aktuell: Int { werte.withLockedValue { $0.aktuell } }
    var hoechst: Int { werte.withLockedValue { $0.hoechst } }
}

/// Reicht einen Puffer an genau einen anderen Thread weiter, ohne eine zweite Referenz zu halten
/// (sonst kopiert ByteBuffer beim Schreiben, Copy-on-Write).
final class Kiste: @unchecked Sendable {
    private var inhalt: ByteBuffer?
    init(_ b: ByteBuffer) { inhalt = b }
    func nimm() -> ByteBuffer {
        let b = inhalt!
        inhalt = nil
        return b
    }
}

enum AuslieferungsFehler: Error, CustomStringConvertible {
    case lesen(Int32)
    case quelleFehlt(String)
    /// Die Datei ist weg (verschoben oder geloescht), die Quelle ist da (Server-Sitzung 20).
    case dateiFehlt
    case kuerzer
    /// Fehlt an ihrem Pfad, das Einlesen steht aus (Katalog+Bewegung.swift): so viele Sekunden bis dahin.
    case inBewegung(sekunden: Int)
    var description: String {
        switch self {
        case let .lesen(e): "Lesefehler \(e)"
        case let .quelleFehlt(q): "Quelle \(q) nicht erreichbar"
        case .dateiFehlt: "Datei fehlt"
        case .kuerzer: "Datei ist waehrend der Auslieferung kuerzer geworden"
        case let .inBewegung(s): "Datei fehlt an ihrem Pfad, Einlesen in \(s) s"
        }
    }
}
