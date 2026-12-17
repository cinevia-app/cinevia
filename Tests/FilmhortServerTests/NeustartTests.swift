import Foundation
import FilmhortProtokoll
import Testing
@testable import filmhort_server

private let ffmpeg = testWerkzeug("ffmpeg")

/// Umwandler-Auftraege ueber einen Neustart von Server oder Umwandler (Server-Sitzung 41, Auftrag 35 Punkt 4).
@Suite(.serialized) struct NeustartTests {
    typealias H = HTTPTests

    /// Auftrag `laeuft` fuer Token 1 an der Fassung von `datei`.
    static func laufend(_ k: Katalog, _ dat: String, art: String = "ton_umwandeln", frist: Int64, ergebnis: Int64? = nil) throws -> Int64 {
        let fassung = Int64(dat.dropFirst(4))!
        let anlage = #"{"art":"\#(art)","datei_id":"\#(dat)"}"#
        return try k.db.mitSperre { () throws -> Int64 in
            let s = try k.db.anweisung("""
                INSERT INTO auftrag (art, status, titel, fassung, anlage, angelegt, begonnen, bearbeiter, bearbeiter_token, frist_bis, ergebnis)
                VALUES (?1, 'laeuft', (SELECT titel FROM fassung WHERE id = ?2), ?2, ?3, 1700000000, 1700000000, 'test', 1, ?4, ?5)
                """)
            s.binde(1, art); s.binde(2, fassung); s.binde(3, anlage); s.binde(4, frist)
            if let e = ergebnis { s.binde(5, e) }
            try s.fertig()
            return k.db.letzteZeile
        }
    }

    static func titelZahl(_ k: Katalog) throws -> Int64 {
        try k.db.mitSperre { () throws -> Int64 in
            let s = try k.db.anweisung("SELECT count(*) FROM titel")
            _ = try s.zeile()
            return s.zahl(0)
        }
    }

    /// Frist abgelaufen oder Umwandler meldet `wartet`, das Ergebnis ist aber schon angenommen: fertig, nicht
    /// noch einmal vergeben (sonst rechnet ein Umwandler alles neu und legt eine zweite Ergebnisdatei an).
    @Test func mitErgebnisNichtNochEinmal() async throws {
        try await H.mitServer { u in
            let k = u.dienste.katalog
            let dat = try #require(u.ids["klein.mkv"])
            let fassung = Int64(dat.dropFirst(4))!
            let jetzt = Posix.jetzt
            let abgelaufen = try Self.laufend(k, dat, frist: jetzt - 10, ergebnis: fassung)
            let ohne = try Self.laufend(k, dat, art: "glaetten", frist: jetzt - 10)
            try k.fristenPruefen(jetzt: jetzt)
            let a = try #require(try k.auftrag(abgelaufen))
            #expect(a.status == .fertig && a.fortschritt == 1 && a.beendetAm != nil, "\(a)")
            let b = try #require(try k.auftrag(ohne))
            #expect(b.status == .wartet && b.bearbeiter == nil, "\(b)")

            let freigegeben = try Self.laufend(k, dat, frist: jetzt + 600, ergebnis: fassung)
            let c = try k.auftragMelden(freigegeben, AuftragMeldung(status: .wartet, meldung: "Umwandler neu gestartet"), token: 1, jetzt: jetzt)
            #expect(c.status == .fertig, "\(c)")
            // Die beiden mit Ergebnis werden nicht mehr vergeben (was sonst wartet, haengt an Codec und Datei)
            k.umwandlungEinstellen(nachtfenster: nil, reihenfolge: "angelegt", gleichzeitig: nil, jeTag: nil)
            let kann = AuftragAbholung.Kann(arten: AuftragArt.bekannt, video: [.h264, .hevc], audio: [.flac, .eac3])
            while let g = try k.auftragAbholen(kann: kann, frist: 600, bearbeiter: "test", token: 2, jetzt: jetzt) {
                #expect(g.id != Katalog.auftragKennung(abgelaufen) && g.id != Katalog.auftragKennung(freigegeben))
            }
            #expect(try k.auftrag(abgelaufen)?.status == .fertig && (try k.auftrag(freigegeben)?.status) == .fertig)
        }
    }

    /// Server faellt zwischen Umbenennen von `.teil` und Eintragen aus: beim Start wird das Ergebnis eingetragen
    /// (mit Sidecar), das Einlesen macht daraus keinen neuen Titel. War noch nicht umbenannt: Vermerk weg,
    /// `.teil` bleibt fuer den Umwandler.
    @Test(.enabled(if: ffmpeg != nil))
    func ergebnisNachDemAusfall() async throws {
        try await H.mitServer { u in
            let k = u.dienste.katalog
            let quelle = u.basis + "/quelle"
            let dat = try #require(u.ids["klein.mkv"])
            let titelVorher = try Self.titelZahl(k)
            let n = try Self.laufend(k, dat, frist: Posix.jetzt + 600)
            let z = try k.ergebnisZiel(n, token: 1)
            try FileManager.default.createDirectory(atPath: quelle + "/" + Posix.umwandlungsordner, withIntermediateDirectories: true)
            let p = Process()
            p.executableURL = URL(fileURLWithPath: ffmpeg!)
            p.arguments = ["-v", "error", "-y", "-f", "lavfi", "-i", "testsrc2=size=160x120:rate=25", "-t", "1",
                           "-c:v", "libx264", "-pix_fmt", "yuv420p", "-f", "matroska", z.teil]
            try await p.laufenLassen()
            #expect(p.terminationStatus == 0)

            // 1. Vermerkt, aber nicht umbenannt (Ausfall waehrend des Hochladens)
            try k.ergebnisZielVermerken(z)
            #expect(await k.ergebnisseNachholen(jetzt: Posix.jetzt) == 0)
            #expect(Posix.info(z.teil) != nil && Posix.info(z.voll) == nil)
            #expect(try k.auftrag(n)?.ergebnisDateiId == nil)

            // 2. Vermerkt und umbenannt, dann Ausfall
            try k.ergebnisZielVermerken(z)
            #expect(rename(z.teil, z.voll) == 0)
            #expect(await k.ergebnisseNachholen(jetzt: Posix.jetzt) == 1)
            let a = try #require(try k.auftrag(n))
            let ergebnis = try #require(a.ergebnisDateiId)
            #expect(a.status == .laeuft)   // fertig meldet der Umwandler (oder die Frist)
            let sc = try #require(try SidecarJeDatei.lesen(zu: z.voll))
            #expect(sc.datei.herkunft == .umwandler && sc.titel.first?.titelId == Katalog.titelKennung(z.titel))
            #expect(await k.ergebnisseNachholen(jetzt: Posix.jetzt) == 0)   // nichts doppelt
            let e = try await k.einlesen(Katalog.quellen(aus: [quelle]))
            #expect(e.titelNeu == 0, "\(e)")
            #expect(try Self.titelZahl(k) == titelVorher)
            let d = try #require(try k.datei(Int64(ergebnis.dropFirst(4))!, erreichbar: k.erreichbarkeit()))
            #expect(d.rolle == .umwandlung && d.abgeleitetVon == dat)
            // Der Umwandler meldet danach fertig (oder wartet, nach seinem eigenen Neustart): fertig
            #expect(try k.auftragMelden(n, AuftragMeldung(status: .wartet), token: 1, jetzt: Posix.jetzt).status == .fertig)
        }
    }
}
