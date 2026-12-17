import FilmhortProtokoll
import Foundation
import NIOConcurrencyHelpers
import NIOCore
import NIOPosix
import NIOSSL

/// Vertrauen in das Zertifikat des Aktualisierungskanals (Server-Sitzung 53, Auftrag 47 Punkt 3).
///
/// Der Kanal wird gegen die Wurzeln des Systems geprueft. Liegt er hinter einem eigenen Zertifikat (etwa eine GitLab im
/// eigenen Netz mit selbst signiertem Zertifikat), schlug das bisher als `handshakeFailed(... CERTIFICATE_VERIFY_FAILED)`
/// fehl, ohne Weg. Jetzt kann der Betreiber dem Kanal gezielt trauen:
///
/// - **Fingerabdruck** (SPKI SHA-256, Base64, wie die Schluessel-Kennung des Servers): genau dieser Schluessel, ohne
///   Kette und ohne Namenspruefung. Aus der Konfiguration (`aktualisierungKanalFingerabdruck`) oder vom Web-Client,
///   nachdem ein Mensch ihn gesehen und verglichen hat (`PUT /aktualisierung/kanal/vertrauen`, gespeichert in
///   `<daten>/aktualisierung/kanal-vertrauen.json`, gebunden an die Adresse des Kanals).
/// - **CA-Datei** (`aktualisierungKanalCA`, PEM): volle Pruefung mit Namen, aber gegen diese Wurzeln statt der des Systems.
///
/// Beides gilt nur fuer Rechner und Port des Kanals (auch nach Weiterleitungen dorthin), nie fuer andere Adressen (Archive
/// anderswo, Abgleich) und nie fuer Clients des Servers. Die Signatur der Freigabeliste (Ed25519) bleibt der eigentliche
/// Schutz; das Vertrauen entscheidet nur, ob der Server die Liste ueberhaupt lesen kann.
struct Kanalvertrauen: Sendable, Equatable {
    enum Quelle: String, Sendable { case konfiguration, web, vorgabe }

    var rechner: String
    var port: Int
    var fingerabdruck: String?
    var caDatei: String?
    var quelle: Quelle
    var gesetztAm: String?

    /// Gilt fuer diesen Abruf (TLS, gleicher Rechner und Port wie der Kanal)?
    func gilt(_ z: Abruf.Ziel) -> Bool {
        z.tls && z.rechner.lowercased() == rechner.lowercased() && z.port == port
    }

    var stand: KanalVertrauen {
        KanalVertrauen(art: fingerabdruck != nil ? .fingerabdruck : .caDatei, fingerabdruck: fingerabdruck, caDatei: fingerabdruck == nil ? caDatei : nil,
                       quelle: KanalVertrauenQuelle(rawValue: quelle.rawValue), gesetztAm: gesetztAm)
    }

    static let systemStand = KanalVertrauen(art: .system, quelle: .konfiguration)

    /// Fingerabdruck in der Form der Schluessel-Kennung? (32 Bytes SHA-256 als Base64)
    static func gueltigerFingerabdruck(_ f: String) -> Bool {
        f.count == 44 && f.hasSuffix("=") && Base64.dekodiere(f)?.count == 32
    }

    /// SPKI SHA-256 (Base64) eines Zertifikats.
    static func kennung(_ z: NIOSSLCertificate) throws -> String {
        Base64.kodiere(SHA256.hash(try z.extractPublicKey().toSPKIBytes()))
    }

    // MARK: TLS fuer einen Abruf

    /// Kontext fuer eigene Pruefung: BoringSSL prueft nichts selbst (keine Namenspruefung), der Rueckruf entscheidet.
    /// Nicht `.none`: dann riefe NIOSSL den Rueckruf gar nicht.
    static let eigenePruefung: NIOSSLContext? = {
        var c = TLSConfiguration.makeClientConfiguration()
        c.certificateVerification = .noHostnameVerification
        return try? NIOSSLContext(configuration: c)
    }()

    private static let caKontexte = NIOLockedValueBox<[String: NIOSSLContext]>([:])

    /// TLS-Handler fuer eine Verbindung zum Kanal mit diesem Vertrauen.
    func handler(sni: String?) throws -> NIOSSLClientHandler {
        if let f = fingerabdruck {
            guard let k = Self.eigenePruefung else { throw Abruf.Fehler.adresse("TLS nicht verfuegbar") }
            return try NIOSSLClientHandler(context: k, serverHostname: sni) { kette, ergebnis in
                let ist = kette.first.flatMap { try? Self.kennung($0) }
                ergebnis.succeed(ist == f ? NIOSSLVerificationResult.certificateVerified : NIOSSLVerificationResult.failed)
            }
        }
        guard let pfad = caDatei else { throw Abruf.Fehler.adresse("kein Vertrauen fuer den Kanal") }
        return try NIOSSLClientHandler(context: try Self.caKontext(pfad), serverHostname: sni)
    }

    static func caKontext(_ pfad: String) throws -> NIOSSLContext {
        if let k = caKontexte.withLockedValue({ $0[pfad] }) { return k }
        guard FileManager.default.isReadableFile(atPath: pfad) else { throw Fehler.caDateiFehlt(pfad) }
        var c = TLSConfiguration.makeClientConfiguration()
        c.trustRoots = .file(pfad)
        let k = try NIOSSLContext(configuration: c)
        caKontexte.withLockedValue { $0[pfad] = k }
        return k
    }

    enum Fehler: Error, CustomStringConvertible, Equatable {
        case caDateiFehlt(String)
        var description: String {
            switch self { case let .caDateiFehlt(p): "CA-Datei des Kanals nicht lesbar: \(p)" }
        }
    }

    // MARK: Gespeichertes Vertrauen (vom Web-Client)

    struct Datei: Codable, Equatable {
        var kanal: String
        var fingerabdruck: String
        var gesetztAm: String
        var von: String?
        enum CodingKeys: String, CodingKey { case kanal, fingerabdruck, gesetztAm = "gesetzt_am", von }
    }

    static func dateipfad(_ ordner: String) -> String { ordner + "/kanal-vertrauen.json" }

    /// Festgenagelte Fingerabdruecke je Kanaladresse (Server-Sitzung 59). Seit Server-Sitzung 77 leer: der Vorgabe-Kanal
    /// liegt auf GitHub und gilt ueber die Wurzeln des Systems; ein eigener Kanal bekommt seinen Fingerabdruck per Konfiguration.
    static let vorgaben: [String: String] = [:]

    /// Vertrauen fuer `kanal`: Konfiguration (Fingerabdruck vor CA-Datei) vor dem gespeicherten vom Web-Client, dann der
    /// festgenagelte Schluessel des Vorgabe-Kanals (nur fuer genau dessen Adresse; der Browser geht vor, damit ein Mensch
    /// nach einem Schluesselwechsel neu bestaetigen kann). Ein gespeichertes fuer eine andere Kanaladresse gilt nicht (der
    /// Mensch hat einen anderen Kanal gesehen).
    static func fuer(kanal: String, fingerabdruck: String?, caDatei: String?, ordner: String,
                     vorgaben: [String: String] = Kanalvertrauen.vorgaben) -> Kanalvertrauen? {
        guard let z = Abruf.zerlegen(kanal), z.tls else { return nil }
        if let f = fingerabdruck?.nilWennLeer { return Kanalvertrauen(rechner: z.rechner, port: z.port, fingerabdruck: f, quelle: .konfiguration) }
        if let c = caDatei?.nilWennLeer { return Kanalvertrauen(rechner: z.rechner, port: z.port, caDatei: c, quelle: .konfiguration) }
        if let daten = FileManager.default.contents(atPath: dateipfad(ordner)),
           let d = try? JSONDecoder().decode(Datei.self, from: daten), d.kanal == kanal, gueltigerFingerabdruck(d.fingerabdruck) {
            return Kanalvertrauen(rechner: z.rechner, port: z.port, fingerabdruck: d.fingerabdruck, quelle: .web, gesetztAm: d.gesetztAm)
        }
        if let f = vorgaben[kanal], gueltigerFingerabdruck(f) {
            return Kanalvertrauen(rechner: z.rechner, port: z.port, fingerabdruck: f, quelle: .vorgabe)
        }
        return nil
    }

    static func speichern(_ d: Datei, ordner: String) throws {
        try FileManager.default.createDirectory(atPath: ordner, withIntermediateDirectories: true)
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try e.encode(d).write(to: URL(fileURLWithPath: dateipfad(ordner)), options: .atomic)
    }

    static func entfernen(ordner: String) { try? FileManager.default.removeItem(atPath: dateipfad(ordner)) }

    // MARK: Zertifikat des Kanals lesen

    /// Verbindet sich mit dem Kanal, liest sein Zertifikat (ohne etwas zu senden) und prueft, ob es gegen das System
    /// bzw. gegen `vertrauen` besteht. Fuer `GET /aktualisierung/kanal/zertifikat` und fuer die Meldung nach einem
    /// gescheiterten Abruf.
    static func lesen(_ kanal: String, vertrauen: Kanalvertrauen?, zeitlimit: TimeAmount = .seconds(15)) async throws -> KanalZertifikat {
        guard let z = Abruf.zerlegen(kanal), z.tls else { throw Abruf.Fehler.adresse(kanal) }
        guard let k = eigenePruefung else { throw Abruf.Fehler.adresse("TLS nicht verfuegbar") }
        let schleife = MultiThreadedEventLoopGroup.singleton.next()
        let gelesen = schleife.makePromise(of: NIOSSLCertificate.self)
        let sni = Abruf.sni(z.rechner)
        let bootstrap = ClientBootstrap(group: schleife)
            .connectTimeout(min(.seconds(10), zeitlimit))
            .channelInitializer { ch in
                do {
                    try ch.pipeline.syncOperations.addHandler(try NIOSSLClientHandler(context: k, serverHostname: sni) { kette, ergebnis in
                        if let b = kette.first { gelesen.succeed(b) } else { gelesen.fail(Abruf.Fehler.abgebrochen) }
                        ergebnis.succeed(NIOSSLVerificationResult.failed)   // nur lesen: die Verbindung endet hier
                    })
                    return ch.eventLoop.makeSucceededVoidFuture()
                } catch { return ch.eventLoop.makeFailedFuture(error) }
            }
        let verbindung: Channel
        do { verbindung = try await bootstrap.connect(host: z.rechner, port: z.port).get() } catch {
            gelesen.fail(error)
            throw error
        }
        let uhr = schleife.scheduleTask(in: zeitlimit) { gelesen.fail(Abruf.Fehler.zeit) }
        verbindung.closeFuture.whenComplete { _ in gelesen.fail(Abruf.Fehler.abgebrochen) }
        defer { uhr.cancel(); verbindung.close(promise: nil) }
        let blatt = try await gelesen.futureResult.get()
        let betreff = name(blatt.subjectName), aussteller = name(blatt.issuerName)
        let system = await besteht(kanal, vertrauen: nil)
        let mit = vertrauen.map { v in Task { await besteht(kanal, vertrauen: v) } }
        return KanalZertifikat(rechner: z.rechner, port: z.port, fingerabdruck: try kennung(blatt),
                               zertifikatSha256: hex(SHA256.hash(try blatt.toDERBytes()), trenner: ":"),
                               betreff: betreff, aussteller: aussteller, gueltigBis: Zeitformat.iso(Int64(blatt.notValidAfter)),
                               selbstSigniert: blatt.subjectName == blatt.issuerName,
                               systemVertraut: system, vertraut: await mit?.value ?? system)
    }

    /// Besteht der Handschlag mit diesem Vertrauen (nil: System)? Ein Fehler danach (HTTP, Groesse) zaehlt als bestanden.
    static func besteht(_ kanal: String, vertrauen: Kanalvertrauen?) async -> Bool {
        do { _ = try await Abruf.holen(kanal, hoechstens: 1, zeitlimit: .seconds(15), vertrauen: vertrauen) } catch {
            return !istTLSFehler(error)
        }
        return true
    }

    static func istTLSFehler(_ e: Error) -> Bool {
        if e is NIOSSLError || e is BoringSSLError || e is Fehler { return true }
        let t = "\(e)"
        return t.contains("handshakeFailed") || t.contains("CERTIFICATE_VERIFY_FAILED") || t.contains("unableToValidateCertificate")
    }

    private static func name(_ n: [SSLCertificateName]) -> String? {
        let cn = n.first(where: { $0.type == .commonName })?.value
        let o = n.first(where: { $0.type == .organization })?.value
        let t = [cn, o].compactMap { $0 }.joined(separator: ", ")
        return t.isEmpty ? nil : t
    }

    // MARK: Meldung nach einem gescheiterten Abruf

    /// Code, Werte und naechster Schritt fuer einen TLS-Fehler am Kanal (`detail_code` in `GET /aktualisierung`).
    static func meldung(fuer fehler: Error, zertifikat: KanalZertifikat?, vertrauen: Kanalvertrauen?) -> Meldung? {
        if case let .caDateiFehlt(p)? = fehler as? Fehler { return Meldung("kanal_ca_datei_fehlt", ["pfad": .text(p)]) }
        guard istTLSFehler(fehler) else { return nil }
        guard let z = zertifikat else { return Meldung("kanal_tls_fehlgeschlagen", ["fehler": .text(Aktualisierer.ohnePfade("\(fehler)"))]) }
        let werte: [String: JSONWert] = ["rechner": .text("\(z.rechner):\(z.port)"), "fingerabdruck": .text(z.fingerabdruck)]
        switch (vertrauen?.fingerabdruck, vertrauen?.caDatei) {
        case let (f?, _) where f != z.fingerabdruck:
            return Meldung("kanal_zertifikat_gewechselt", werte.merging(["erwartet": .text(f)]) { a, _ in a })
        case (nil, let c?):
            return Meldung("kanal_ca_passt_nicht", werte.merging(["pfad": .text(c)]) { a, _ in a })
        default:
            return Meldung("kanal_zertifikat_unbekannt", werte)
        }
    }
}

extension String {
    var nilWennLeer: String? { isEmpty ? nil : self }
}
