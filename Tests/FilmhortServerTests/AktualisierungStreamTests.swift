import FilmhortProtokoll
import Foundation
import Logging
import NIOConcurrencyHelpers
import NIOCore
import NIOPosix
import Testing
@testable import filmhort_server

/// Aktualisierung und Neustart mit Ruecksicht auf Zuschauer (Server-Sitzung 42, Auftrag 36 Punkt 2): Einspielen
/// wartet auf das Ende laufender Streams, hoechstens `wartenHoechstens`; danach `stream_laeuft` statt eines
/// unterbrochenen Films. Vor jedem Neustart `server.neustart_angekuendigt`, mit `trotz_stream` ohne Warten.
// Unter voller Testlast 78 s auf macOS, im Container ueber 180 s (Server-Sitzung 83)
@Suite("Aktualisierung mit Ruecksicht auf Streams", .timeLimit(.minutes(6)))
struct AktualisierungStreamTests {
    typealias A = AktualisierungTests

    /// Was ein Lauf nach aussen tut, in der Reihenfolge.
    final class Mitschnitt: Sendable {
        let ankuendigungen = NIOLockedValueBox<[NeustartAnkuendigung]>([])
        let absagen = NIOLockedValueBox(0)
        let neustarts = NIOLockedValueBox(0)
        let geschlafen = NIOLockedValueBox<[Double]>([])
        /// Laeuft ein Stream? Je Abfrage der naechste Wert, der letzte bleibt.
        let stream = NIOLockedValueBox<[Bool]>([false])
        /// Inhalt des Programms im Augenblick der Ankuendigung.
        let programmBeiAnkuendigung = NIOLockedValueBox<String?>(nil)
        /// Wann angekuendigt und wann neu gestartet wurde (echte Zeit).
        let angekuendigtUm = NIOLockedValueBox<Date?>(nil)
        let neuGestartetUm = NIOLockedValueBox<Date?>(nil)
        /// Sekunden, um die die Uhr des Aktualisierers vorgestellt ist.
        let vorgestellt = NIOLockedValueBox<Int64>(0)

        func streamLaeuft() -> Bool { stream.withLockedValue { $0.count > 1 ? $0.removeFirst() : $0[0] } }

        func einrichten(_ u: inout Aktualisierer.Umgebung, systemd: Bool = true) {
            u.unterSystemd = systemd
            u.neustarten = { [self] in neuGestartetUm.withLockedValue { $0 = Date() }; neustarts.withLockedValue { $0 += 1 } }
            u.streamLaeuft = { [self] in streamLaeuft() }
            u.uhr = { [self] in Posix.jetzt + vorgestellt.withLockedValue { $0 } }
            u.schlafen = { [self] s in geschlafen.withLockedValue { $0.append(s) } }
            let programm = u.programm
            u.ankuendigen = { [self] a in
                angekuendigtUm.withLockedValue { $0 = Date() }
                programmBeiAnkuendigung.withLockedValue { $0 = A.text(programm) }
                ankuendigungen.withLockedValue { $0.append(a) }
            }
            u.absagen = { [self] in absagen.withLockedValue { $0 += 1 } }
        }
    }

    static func schritte(_ l: A.Lauf) -> [String] {
        l.ereignisse.withLockedValue { $0.map { "\($0.zustand.rawValue)/\($0.schritt ?? "-")" } }
    }

    @Test func wartetAufDasEndeDesStreamsUndKuendigtDenNeustartAn() async throws {
        let m = Mitschnitt()
        m.stream.withLockedValue { $0 = [true, true, true, true, false] }   // Annahme, Beginn des Wartens, zwei Runden, dann Ruhe
        try await A.mitLauf(archiv: { try A.baueArchiv("0.9.0", in: $0) }, anpassen: { m.einrichten(&$0) }) { l in
            #expect(l.a.neustartFolgt)
            await l.a.pruefen()
            let vor = Posix.jetzt
            await (try l.a.einspielen(version: nil, von: "tok-1")).1.value
            let s = Self.schritte(l)
            let warten = try #require(s.firstIndex(of: "laeuft/warten")), an = try #require(s.firstIndex(of: "laeuft/ankuendigung"))
            #expect(try #require(s.firstIndex(of: "laeuft/pruefen")) < warten && warten < an && s.last == "laeuft/neustart", "\(s)")
            let wartend = try #require(l.ereignisse.withLockedValue { $0.first { $0.schritt == "warten" } })
            let bis = try #require(wartend.wartetBis.flatMap(Zeitformat.ausISO))
            #expect(bis >= vor + 600 && bis <= Posix.jetzt + 600, "wartet hoechstens zehn Minuten: \(wartend.wartetBis ?? "-")")
            // getauscht wird vor der Ankuendigung (stoert niemanden), neu gestartet erst danach
            #expect(m.programmBeiAnkuendigung.withLockedValue { $0 }?.contains("echo 0.9.0") == true)
            let a = try #require(m.ankuendigungen.withLockedValue { $0 }.first)
            #expect(a.sekunden == 10 && a.grund == "aktualisierung" && a.version == "0.9.0", "ohne Stream zehn Sekunden: \(a)")
            let um = try #require(Zeitformat.ausISO(a.um))
            #expect(um >= vor + 10 && um <= Posix.jetzt + 10)
            #expect(m.geschlafen.withLockedValue { $0 } == [2, 2, 10], "zwei Runden Warten, dann die Ankuendigung: \(m.geschlafen.withLockedValue { $0 })")
            #expect(m.neustarts.withLockedValue { $0 } == 1 && m.absagen.withLockedValue { $0 } == 0)
            let ende = l.a.stand
            #expect(ende.wartetBis == nil && ende.neustartUm == a.um)
        }
    }

    @Test func nachDerWartezeitStreamLaeuftUndDannSofortAbgelehnt() async throws {
        let m = Mitschnitt()
        m.stream.withLockedValue { $0 = [true] }
        try await A.mitLauf(archiv: { try A.baueArchiv("0.9.0", in: $0) }, anpassen: { u in
            m.einrichten(&u)
            u.wartenHoechstens = 0   // die Frist ist beim ersten Nachsehen schon um
        }) { l in
            await l.a.pruefen()
            await (try l.a.einspielen(version: nil, von: "tok-1")).1.value
            let s = l.a.stand
            #expect(s.zustand == .fehlgeschlagen && s.grund == .streamLaeuft && s.wartetBis == nil && s.neustartUm == nil, "\(s)")
            #expect(s.detail?.contains("trotz_stream") == true, "\(s.detail ?? "-")")
            // nichts getauscht, nichts angekuendigt, nichts liegen gelassen; die Fassung bleibt angeboten
            #expect(A.text(l.programm).contains("echo 0.3.0") && !FileManager.default.fileExists(atPath: l.programm + ".alt"))
            #expect(m.ankuendigungen.withLockedValue { $0 }.isEmpty && m.neustarts.withLockedValue { $0 } == 0 && m.absagen.withLockedValue { $0 } == 0)
            #expect(Posix.eintraege(l.ordner) == ["stand.json"] && l.a.verfuegbar == "0.9.0")
            #expect(l.audit.withLockedValue { $0 } == ["aktualisierung", "aktualisierung_fehlgeschlagen"])
            // noch ein Stream: nicht noch einmal warten, sondern gleich ablehnen
            #expect(throws: Aktualisierer.Ablehnung.streamLaeuft) { try l.a.einspielen(version: nil, von: "tok-1") }
            #expect(l.a.stand.zustand == .fehlgeschlagen, "die Ablehnung beginnt keinen Lauf")
            // mit trotz_stream: ohne Warten, Ankuendigung 30 s, weil ein Stream laeuft
            let vorher = Self.schritte(l).count
            await (try l.a.einspielen(version: nil, von: "tok-1", trotzStream: true)).1.value
            #expect(!Self.schritte(l).dropFirst(vorher).contains("laeuft/warten"), "\(Self.schritte(l).dropFirst(vorher))")
            let a = try #require(m.ankuendigungen.withLockedValue { $0 }.first)
            #expect(a.sekunden == 30 && m.neustarts.withLockedValue { $0 } == 1)
            #expect(l.a.stand.zustand == .laeuft && l.a.stand.schritt == "neustart" && l.a.stand.grund == nil)
        }
    }

    @Test func nachVergeblichemWartenOhneStreamGehtEsWeiter() async throws {
        let m = Mitschnitt()
        m.stream.withLockedValue { $0 = [true] }
        try await A.mitLauf(archiv: { try A.baueArchiv("0.9.0", in: $0) }, anpassen: { u in m.einrichten(&u); u.wartenHoechstens = 0 }) { l in
            await l.a.pruefen()
            await (try l.a.einspielen(version: nil, von: "tok-1")).1.value
            #expect(l.a.stand.grund == .streamLaeuft)
            m.stream.withLockedValue { $0 = [false] }
            await (try l.a.einspielen(version: nil, von: "tok-1")).1.value
            #expect(l.a.stand.schritt == "neustart" && m.neustarts.withLockedValue { $0 } == 1)
            #expect(m.ankuendigungen.withLockedValue { $0 }.map(\.sekunden) == [10])
        }
    }

    /// Ohne Neustart (Weg `selbst` ohne systemd, `neustart_noetig`) stoert das Einspielen niemanden: kein Warten,
    /// keine Ankuendigung.
    @Test func ohneNeustartWederWartenNochAnkuendigung() async throws {
        let m = Mitschnitt()
        m.stream.withLockedValue { $0 = [true] }
        try await A.mitLauf(archiv: { try A.baueArchiv("0.9.0", in: $0) }, anpassen: { m.einrichten(&$0, systemd: false) }) { l in
            #expect(!l.a.neustartFolgt)
            await l.a.pruefen()
            await (try l.a.einspielen(version: nil, von: "tok-1")).1.value
            #expect(l.a.stand.zustand == .fertig && l.a.stand.neustartNoetig == true)
            #expect(!Self.schritte(l).contains("laeuft/warten") && m.ankuendigungen.withLockedValue { $0 }.isEmpty && m.geschlafen.withLockedValue { $0 }.isEmpty)
        }
    }

    /// Weg `automatisch`: der Helfer startet neu, sobald der Auftrag liegt; die Ankuendigung kommt darum vorher.
    /// Meldet der Helfer einen Fehler, wird der Neustart abgesagt.
    @Test func automatischKuendigtVorDemAuftragAnUndSagtBeiFehlerAb() async throws {
        let m = Mitschnitt()
        let auftragBeiAnkuendigung = NIOLockedValueBox<Bool?>(nil)
        try await A.mitLauf(archiv: { try A.baueArchiv("0.9.0", in: $0) }, anpassen: { u in
            m.einrichten(&u)
            u.helferUnit = u.ordner + "/../helfer.path"
            try? FileManager.default.createDirectory(atPath: u.ordner, withIntermediateDirectories: true)
            try? Posix.schreibeAtomar(u.helferUnit, Array("[Path]\nPathExists=\(u.ordner)/auftrag.json\n".utf8))
            let ordner = u.ordner, weiter = u.ankuendigen
            u.ankuendigen = { a in auftragBeiAnkuendigung.withLockedValue { $0 = Posix.info(ordner + "/auftrag.json") != nil }; weiter(a) }
        }) { l in
            #expect(l.a.weg == .automatisch && l.a.neustartFolgt)
            await l.a.pruefen()
            await (try l.a.einspielen(version: nil, von: "tok-1")).1.value
            #expect(auftragBeiAnkuendigung.withLockedValue { $0 } == false, "erst ankuendigen, dann den Auftrag fuer den Helfer schreiben")
            #expect(Posix.info(l.ordner + "/auftrag.json") != nil && l.a.stand.schritt == "einspielen" && l.a.stand.neustartUm != nil)
            #expect(m.ankuendigungen.withLockedValue { $0 }.count == 1 && m.absagen.withLockedValue { $0 } == 0)
            try Posix.schreibeAtomar(l.ordner + "/ergebnis.json", Array(#"{"version":"0.9.0","ok":false,"grund":"neue_fassung_startet_nicht","detail":"gesundheit 503"}"#.utf8))
            await l.a.takt(stunde: 12)
            #expect(l.a.stand.zustand == .fehlgeschlagen && l.a.stand.neustartUm == nil)
            #expect(m.absagen.withLockedValue { $0 } == 1, "der angekuendigte Neustart kommt nicht")
            // ein zweiter Fehler ohne neue Ankuendigung sagt nicht noch einmal ab
            l.a.helferErgebnisPruefen(jetzt: Posix.jetzt)
            #expect(m.absagen.withLockedValue { $0 } == 1)
        }
    }

    /// Endet der Server waehrend `warten` oder `ankuendigung` (Strom weg), ist nichts eingespielt: beim naechsten
    /// Start steht die Fassung wieder als verfuegbar da, das geladene Archiv ist weg.
    @Test func startNachUnterbrochenemWarten() async throws {
        try await A.mitLauf(archiv: { try A.baueArchiv("0.9.0", in: $0) }) { l in
            await l.a.pruefen()
            for schritt in ["warten", "ankuendigung"] {
                var g = try JSONDecoder().decode(Aktualisierer.Gespeichert.self, from: Data(try #require(Posix.lesen(l.ordner + "/stand.json", hoechstens: 1 << 20))))
                g.stand.zustand = .laeuft
                g.stand.schritt = schritt
                g.stand.wartetBis = Zeitformat.iso(Posix.jetzt + 300)
                g.ziel = "0.9.0"
                g.seit = Posix.jetzt
                try Posix.schreibeAtomar(l.ordner + "/stand.json", Array(try JSONEncoder().encode(g)))
                try Posix.schreibeAtomar(l.ordner + "/\(Produkt.kennung)-0.9.0-\(A.pl).tar.gz", [1, 2, 3])
                let neu = Aktualisierer(l.a.umgebung, logger: A.logger)
                #expect(neu.stand.zustand == .verfuegbar && neu.stand.schritt == nil && neu.stand.wartetBis == nil && neu.verfuegbar == "0.9.0", "\(schritt): \(neu.stand)")
                #expect(Posix.eintraege(l.ordner) == ["stand.json"], "\(Posix.eintraege(l.ordner))")
            }
        }
    }

    // MARK: Ereignisse

    static func typUndDaten(_ block: [UInt8]) throws -> (typ: String, daten: [String: Any], id: String) {
        var typ = "", id = "", daten: [String: Any] = [:]
        for z in String(decoding: block, as: UTF8.self).split(separator: "\n") {
            if z.hasPrefix("event: ") { typ = String(z.dropFirst(7)) }
            if z.hasPrefix("id: ") { id = String(z.dropFirst(4)) }
            if z.hasPrefix("data: ") {
                let o = try #require(try JSONSerialization.jsonObject(with: Data(z.dropFirst(6).utf8)) as? [String: Any])
                daten = o["daten"] as? [String: Any] ?? [:]
            }
        }
        return (typ, daten, id)
    }

    @Test func ankuendigungAnAlleUndAnSpaeterGeoeffneteStroeme() async throws {
        let e = Ereignisse(start: 1000)
        let schleife = MultiThreadedEventLoopGroup.singleton.next()
        /// Die Abnehmer laufen auf der Schleife: warten, bis sie dran waren.
        func geliefert() async throws { try await schleife.submit {}.get() }
        let alle = NIOLockedValueBox<[[UInt8]]>([]), nurTitel = NIOLockedValueBox<[[UInt8]]>([]), server = NIOLockedValueBox<[[UInt8]]>([])
        _ = e.abonnieren(typen: [], letzte: nil, schleife: schleife) { b in alle.withLockedValue { $0.append(b) } }
        _ = e.abonnieren(typen: ["titel."], letzte: nil, schleife: schleife) { b in nurTitel.withLockedValue { $0.append(b) } }
        _ = e.abonnieren(typen: ["server."], letzte: nil, schleife: schleife) { b in server.withLockedValue { $0.append(b) } }
        #expect(e.ankuendigungsblock(typen: [], jetzt: 5000) == nil, "nichts angekuendigt")
        e.ankuendigen(NeustartAnkuendigung(sekunden: 30, um: Zeitformat.iso(5030), grund: "aktualisierung", version: "0.9.0"), jetzt: 5000)
        try await geliefert()
        let erster = try Self.typUndDaten(try #require(alle.withLockedValue { $0 }.first))
        #expect(erster.typ == "server.neustart_angekuendigt" && erster.daten["sekunden"] as? Int == 30 && erster.daten["grund"] as? String == "aktualisierung"
            && erster.daten["version"] as? String == "0.9.0" && erster.daten["um"] as? String == Zeitformat.iso(5030), "\(erster)")
        #expect(server.withLockedValue { $0 }.count == 1 && nurTitel.withLockedValue { $0 }.isEmpty, "der typen-Filter gilt wie sonst")
        // ein Strom, der zwoelf Sekunden spaeter aufgeht: dieselbe Ankuendigung mit der Restzeit
        let spaeter = try Self.typUndDaten(try #require(e.ankuendigungsblock(typen: ["server."], jetzt: 5012)))
        #expect(spaeter.typ == "server.neustart_angekuendigt" && spaeter.daten["sekunden"] as? Int == 18 && spaeter.daten["um"] as? String == Zeitformat.iso(5030))
        #expect(spaeter.id == erster.id, "zaehlt nicht mit: keine neue Nummer")
        #expect(e.ankuendigungsblock(typen: ["titel."], jetzt: 5012) == nil)
        #expect(e.ankuendigungsblock(typen: [], jetzt: 5030) == nil, "die Zeit ist um")
        // abgesagt: Ereignis an alle, danach nichts Stehendes mehr; zweimal absagen sendet einmal
        e.absagen(jetzt: 5013)
        e.absagen(jetzt: 5014)
        try await geliefert()
        let typen = try alle.withLockedValue { $0 }.map { try Self.typUndDaten($0).typ }
        #expect(typen == ["server.neustart_angekuendigt", "server.neustart_abgesagt"], "\(typen)")
        #expect(e.ankuendigungsblock(typen: [], jetzt: 5015) == nil)
        #expect(Ereignistyp.bekannt.contains(.serverNeustartAngekuendigt) && Ereignistyp.bekannt.contains(.serverNeustartAbgesagt))
    }

    // MARK: HTTP

    /// Ueber die API: `202` mit Schritt `warten` und `wartet_bis`, nach der Frist `stream_laeuft` im Stand, dann
    /// `409 stream_laeuft`; mit `trotz_stream` die Ankuendigung im Ereignisstrom eines Tokens ohne `verwalten`.
    @Test func ueberDieAPI() async throws {
        let m = Mitschnitt()
        m.stream.withLockedValue { $0 = [true] }
        let klein = try await Kleinserver.starten()
        defer { Task { await klein.stoppen() } }
        try await HTTPTests.mitServer(anpassen: { d, v in
            let inhalt = try A.baueArchiv("0.9.0", in: v + "/bau-neu")
            let url = klein.url + "/archiv.tar.gz"
            klein.antworten.withLockedValue {
                $0["/liste.json"] = .init(koerper: A.liste([.init(version: "0.9.0", hinweis: "Test", archive: [A.archiv("0.9.0", url, inhalt)])]))
                $0["/archiv.tar.gz"] = .init(koerper: inhalt)
            }
            let (programm, web) = try A.installation(v + "/inst")
            var u = Aktualisierer.Umgebung(kanal: klein.url + "/liste.json", ordner: v + "/aktualisierung", version: "0.3.0",
                                           schluessel: [A.schluessel], programm: programm, webOrdner: web)
            u.helferUnit = v + "/keine.path"
            m.einrichten(&u)
            u.schlafen = { try? await Task.sleep(for: .seconds($0)) }
            u.wartenTakt = 0.2   // die Frist bleibt bei zehn Minuten; der Test stellt die Uhr vor
            u.ankuendigungMitStream = 3
            let ereignisse = d.ereignisse
            u.ankuendigen = { a in
                m.angekuendigtUm.withLockedValue { $0 = Date() }
                m.ankuendigungen.withLockedValue { $0.append(a) }
                ereignisse.ankuendigen(a)
            }
            d.aktualisierer = Aktualisierer(u, logger: d.logger, melden: { s in
                if case let .objekt(o)? = try? JSONWert.aus(s) { _ = ereignisse.senden(.aktualisierungGeaendert, o) }
            })
        }) { u in
            func post(_ koerper: String) async throws -> HTTPTests.Antwort {
                try await HTTPTests.curl(u, "/api/v1/aktualisierung/einspielen", ["-X", "POST", "-H", "content-type: application/json", "-d", koerper])
            }
            func stand() async throws -> Aktualisierung {
                try JSON.dekodieren(Aktualisierung.self, try await HTTPTests.curl(u, "/api/v1/aktualisierung").koerper)
            }
            /// Wartet auf einen Stand des Servers, nicht auf eine Zeit: die Frist ist nur die Notbremse unter dem
            /// Zeitlimit der Suite, damit ein Fehler den Stand nennt statt nur "Time limit exceeded".
            func warte(_ sekunden: Double = 120, _ bedingung: (Aktualisierung) -> Bool) async throws -> Aktualisierung {
                let ende = Date().addingTimeInterval(sekunden)
                var s = try await stand()
                while !bedingung(s), Date() < ende { try await Task.sleep(for: .milliseconds(100)); s = try await stand() }
                return s
            }
            #expect(try await HTTPTests.curl(u, "/api/v1/aktualisierung/pruefen", ["-X", "POST"]).status == 200)
            // Erweiterung genannt; falscher Typ 400, nicht angebotene Fassung auch mit trotz_stream 409 ohne Lauf
            let auskunft = try JSON.dekodieren(ServerAuskunft.self, try await HTTPTests.curl(u, "/api/v1/server", anmelden: false).koerper)
            #expect(auskunft.erweiterungen.contains(.neustartAnkuendigung))
            #expect(try await post(#"{"trotz_stream":"ja"}"#).status == 400)
            let fremd = try await post(#"{"version":"0.0.0-pruefung","trotz_stream":true}"#)
            #expect(fremd.status == 409 && String(decoding: fremd.koerper, as: UTF8.self).contains("keine_aktualisierung"))
            // ein Stream laeuft: angenommen, nach Laden und Pruefen wartet der Lauf
            let erste = try await post("{}")
            #expect(erste.status == 202)
            let wartend = try await warte { $0.schritt == "warten" || $0.zustand != .laeuft }
            #expect(wartend.zustand == .laeuft && wartend.schritt == "warten", "\(wartend)")
            let bis = try #require(wartend.wartetBis.flatMap(Zeitformat.ausISO))
            #expect(bis > Posix.jetzt + 500 && bis <= Posix.jetzt + 600, "hoechstens zehn Minuten: \(wartend.wartetBis ?? "-")")
            let doppelt = try await post("{}")
            #expect(doppelt.status == 409 && String(decoding: doppelt.koerper, as: UTF8.self).contains("aktualisierung_laeuft"))
            // nach der Frist (Uhr elf Minuten vor): nicht eingespielt, Grund stream_laeuft; der naechste Versuch wartet nicht noch einmal
            m.vorgestellt.withLockedValue { $0 = 660 }
            let aus = try await warte { $0.zustand != .laeuft }
            #expect(aus.zustand == .fehlgeschlagen && aus.grund == .streamLaeuft && aus.wartetBis == nil && aus.verfuegbar?.version == "0.9.0", "\(aus)")
            let abgelehnt = try await post("{}")
            let fehler = try JSON.dekodieren(Fehler.self, abgelehnt.koerper)
            #expect(abgelehnt.status == 409 && fehler.code == .streamLaeuft && fehler.detail?.contains("trotz_stream") == true, "\(fehler)")
            #expect(m.ankuendigungen.withLockedValue { $0 }.isEmpty && m.neustarts.withLockedValue { $0 } == 0)
            // trotz_stream: die Ankuendigung kommt bei einem Token an, das nur lesen darf
            let (_, leser) = try u.dienste.zugang.anlegen(name: "Zuschauer", rechte: [.lesen, .abspielen], jetzt: Posix.jetzt)
            // Der Strom muss offen sein, bis die Ankuendigung kommt: sie kommt erst nach Laden, Pruefen und Tausch
            // (tar und zwei Proben). In CI 30031 brauchte das unter der Last der parallelen Jobs rund 30 s, der Test
            // gab dem ganzen Weg aber nur 30 s (Server-Sitzung 49, docs/offen.md).
            let strom = try Strom(u, token: leser, pfad: "/api/v1/ereignisse?typen=server.", sekunden: 170)
            #expect(await strom.warte({ strom.verbunden }, sekunden: 30))
            let trotz = try await post(#"{"version":"0.9.0","trotz_stream":true}"#)
            #expect(trotz.status == 202)
            // erst auf den Schritt warten, mit dem der Server ankuendigt (Ereignis, nicht Zeit) ...
            let soweit = try await warte { $0.schritt == "ankuendigung" || $0.schritt == "neustart" || $0.zustand != .laeuft }
            #expect(soweit.schritt == "ankuendigung" || soweit.schritt == "neustart", "\(soweit)")
            // ... dann muss das Ereignis im Strom des Zuschauers ankommen; die Frist gilt nur noch der Zustellung
            #expect(await strom.warte({ strom.ereignisse.contains { $0.typ == "server.neustart_angekuendigt" } }, sekunden: 30), "\(strom.text)")
            let an = try #require(strom.ereignisse.first { $0.typ == "server.neustart_angekuendigt" })
            #expect(an.daten["sekunden"] as? Int == 3 && an.daten["grund"] as? String == "aktualisierung" && an.daten["version"] as? String == "0.9.0", "\(an.daten)")
            #expect(!strom.ereignisse.contains { $0.typ == "aktualisierung.geaendert" }, "der Filter server. laesst nur die Ankuendigung durch")
            let angekuendigt = try await stand()
            #expect(angekuendigt.schritt == "ankuendigung" || angekuendigt.schritt == "neustart", "\(angekuendigt)")
            #expect(angekuendigt.neustartUm == an.daten["um"] as? String)
            // wer seinen Strom waehrend der Ankuendigung oeffnet, bekommt sie mit der Restzeit
            let spaet = try Strom(u, token: leser, pfad: "/api/v1/ereignisse", sekunden: 60)
            if await spaet.warte({ spaet.ereignisse.contains { $0.typ == "server.neustart_angekuendigt" } }, sekunden: 2) {
                let rest = try #require(spaet.ereignisse.first { $0.typ == "server.neustart_angekuendigt" }?.daten["sekunden"] as? Int)
                #expect(rest >= 1 && rest <= 3)
            }
            let ende = try await warte { $0.schritt == "neustart" }
            #expect(ende.schritt == "neustart" && m.neustarts.withLockedValue { $0 } == 1, "\(ende)")
            // kein Neustart vor dem Ende der Ankuendigung (drei Sekunden), gleich wie beschaeftigt der Rechner ist
            let abstand = try #require(m.neuGestartetUm.withLockedValue { $0 }).timeIntervalSince(try #require(m.angekuendigtUm.withLockedValue { $0 }))
            #expect(abstand >= 2.9, "Neustart \(abstand) s nach der Ankuendigung")
            await strom.schliesse()
            await spaet.schliesse()
        }
    }

    /// MCP wie HTTP: `aktualisierung_einspielen` kennt `trotz_stream`; die Ablehnung nach vergeblichem Warten nennt es.
    @Test func mcpKenntTrotzStream() throws {
        let b = Werkzeugdaten.aktualisierungEinspielen
        let eigenschaften = try #require(b.eingabe["properties"]?.objekt)
        #expect(eigenschaften["trotz_stream"] != nil && eigenschaften["version"] != nil)
        let aus = try #require(Werkzeugdaten.aktualisierungAusgabe["properties"]?.objekt)
        #expect(aus["wartet_bis"] != nil && aus["neustart_um"] != nil)
        #expect(Meldung("stream_laeuft", ["minuten": .ganz(10)]).text.contains("10 Minuten") && Meldung("stream_laeuft", ["minuten": .ganz(10)]).text.contains("trotz_stream"))
        let e = try Protokoll.dekodiere(AktualisierungEinspielen.self, aus: Data(#"{"trotz_stream":true}"#.utf8))
        #expect(e.trotzStream == true && e.version == nil)
    }
}
