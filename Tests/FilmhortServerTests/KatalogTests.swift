import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_server

/// Legt ein frisches Verzeichnis an und loescht es am Ende wieder.
func mitTempVerzeichnis<T>(_ arbeit: (String) async throws -> T) async throws -> T {
    let p = FileManager.default.temporaryDirectory.appendingPathComponent("server-\(UUID().uuidString)").path
    try FileManager.default.createDirectory(atPath: p, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(atPath: p) }
    return try await arbeit(p)
}

func schreibe(_ pfad: String, _ inhalt: [UInt8]) throws {
    try FileManager.default.createDirectory(atPath: (pfad as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    try Data(inhalt).write(to: URL(fileURLWithPath: pfad))
}

@Suite("Katalog und Konfiguration", .timeLimit(.minutes(3)))
struct KatalogTests {
    @Test func sprachcodesBestehenderDatenUmschreiben() async throws {
        try await mitTempVerzeichnis { v in
            let q = v + "/Filme"
            try schreibe(q + "/a.mkv", [1, 2, 3])
            do {
                let k = try Katalog(pfad: v + "/k.sqlite")
                try await k.einlesen(Katalog.quellen(aus: [q]))
                // Stand vor der Umstellung nachbauen: gemischte Codes, Merker weg
                let t = Technik(container: .mkv, audio: [AudioSpur(spur: 1, codec: .ac3, sprache: "deu"), AudioSpur(spur: 2, codec: .aac, sprache: "en")],
                                untertitel: [UntertitelSpur(spur: 3, format: .srt, sprache: "fra"), UntertitelSpur(spur: 4, format: .srt)])
                try k.db.mitSperre {
                    let u = try k.db.anweisung("UPDATE fassung SET technik = ?")
                    u.binde(1, try Katalog.json(t))
                    try u.fertig()
                    try k.db.ausfuehren("DELETE FROM meta WHERE schluessel = 'sprachcodes'")
                }
            }
            let k = try Katalog(pfad: v + "/k.sqlite")
            let n = try #require(try k.fassungKennungen()["a.mkv"].flatMap { Zugang.nummer($0, praefix: "dat-") })
            let d = try #require(try k.datei(n, erreichbar: [:]))
            #expect(d.technik.audio.map(\.sprache) == ["ger", "eng"])
            #expect(d.technik.untertitel.map(\.sprache) == ["fre", nil])
            #expect(try k.db.meta("sprachcodes") == Katalog.sprachcodeStand)
        }
    }

    @Test func einlesenMitStabilenKennungen() async throws {
        try await mitTempVerzeichnis { v in
            let q = v + "/Filme"
            try schreibe(q + "/A/a.mkv", [1, 2, 3])
            try schreibe(q + "/b.iso", [4])
            try schreibe(q + "/.versteckt", [5])
            try schreibe(q + "/A/a.mkv.mediathek.json", [0x7b, 0x7d])
            try schreibe(q + "/b.iso.teil", [7])
            let k = try Katalog(pfad: v + "/k.sqlite")
            let quellen = Katalog.quellen(aus: [q])
            #expect(quellen == [.init(name: "Filme", pfad: q)])
            #expect(try await k.einlesen(quellen) == .init(neu: 2, geaendert: 0, entfernt: 0, gesamt: 2, titelNeu: 2, technikGelesen: 2))
            let vorher = try k.orte()
            #expect(vorher.map(\.pfad) == ["A/a.mkv", "b.iso"])
            #expect(vorher[0].quelle == "Filme")
            #expect(vorher[0].vollerPfad == q + "/A/a.mkv")

            try FileManager.default.removeItem(atPath: q + "/b.iso")
            try schreibe(q + "/A/a.mkv", [1, 2, 3, 4])
            try schreibe(q + "/c.mp4", [6])
            #expect(try await k.einlesen(quellen) == .init(neu: 1, geaendert: 1, entfernt: 1, gesamt: 2, titelNeu: 1, titelEntfernt: 1, technikGelesen: 2))
            let nachher = try k.orte()
            #expect(nachher.first { $0.pfad == "A/a.mkv" }?.id == vorher[0].id)
            #expect(try k.ort(id: vorher[0].id)?.groesse == 4)
            #expect(try k.ort(id: 9999) == nil)

            // Neu geoeffnet: Kennungen bleiben.
            let k2 = try Katalog(pfad: v + "/k.sqlite")
            #expect(try await k2.einlesen(quellen).neu == 0)
            #expect(try k2.orte().map(\.id) == nachher.map(\.id))
            // Ordner der Quelle weg (Mount fehlt): Dateien und Titel bleiben.
            try FileManager.default.moveItem(atPath: q, toPath: q + "-weg")
            let weg = try await k2.einlesen(quellen)
            #expect(weg.entfernt == 0 && weg.titelEntfernt == 0 && k2.anzahl == 2)
            try FileManager.default.moveItem(atPath: q + "-weg", toPath: q)
            // Quelle aus der Konfiguration entfernt: alles weg.
            let ohne = try await k2.einlesen([])
            #expect(ohne.entfernt == 2 && ohne.titelEntfernt == 2)
        }
    }

    /// ext4 vergibt die Inode-Nummer einer eben geloeschten Datei sofort neu (Linux-Befund Server-Sitzung 79): eine neue
    /// Datei gleicher Groesse und Zeit ist dann kein Doppel, wenn Medienart oder Kopfsumme abweichen. Nachgestellt ohne
    /// das Dateisystem: `knoten`, Zeit und "nicht gesehen" direkt im Katalog gesetzt.
    @Test func neueInodeNummerIstKeinDoppel() async throws {
        try await mitTempVerzeichnis { v in
            let q = v + "/Filme"
            try schreibe(q + "/b.iso", [4])
            try schreibe(q + "/c.mp4", [6])
            try schreibe(q + "/e.iso", [9])
            try schreibe(q + "/d.iso", [4])
            let k = try Katalog(pfad: v + "/k.sqlite")
            _ = try await k.einlesen(Katalog.quellen(aus: [q]))
            func zahl(_ sql: String) throws -> Int64 {
                let s = try k.db.anweisung(sql)
                _ = try s.zeile()
                return s.zahl(0)
            }
            let b = try zahl("SELECT id FROM datei WHERE pfad = 'b.iso'")
            let lauf = try zahl("SELECT gesehen FROM datei WHERE pfad = 'c.mp4'")
            try k.db.ausfuehren("UPDATE datei SET geaendert = 100 WHERE pfad IN ('b.iso', 'c.mp4', 'e.iso', 'd.iso')")
            try k.db.ausfuehren("UPDATE datei SET gesehen = \(lauf - 1), kopf = '\(Katalog.kopfsumme(q + "/b.iso")!)' WHERE id = \(b)")
            func fassungenBei(_ pfad: String) throws -> Int64 {
                try zahl("SELECT count(*) FROM fassung f JOIN datei d ON d.id = f.ort WHERE d.pfad = '\(pfad)'")
            }
            #expect(try fassungenBei("b.iso") == 1)
            // andere Medienart (Video statt Abbild): kein Doppel
            try k.db.ausfuehren("UPDATE datei SET knoten = '1:77' WHERE pfad IN ('b.iso', 'c.mp4')")
            try k.doppelUmziehen(lauf: lauf, quelle: nil)
            #expect(try fassungenBei("b.iso") == 1 && fassungenBei("c.mp4") == 1)
            // gleiche Endung, anderer Inhalt (Kopfsumme): kein Doppel
            try k.db.ausfuehren("UPDATE datei SET knoten = '1:77' WHERE pfad = 'e.iso'")
            try k.doppelUmziehen(lauf: lauf, quelle: nil)
            #expect(try fassungenBei("b.iso") == 1 && fassungenBei("e.iso") == 1)
            // gleicher Inhalt, aber erst nach dem letzten Blick auf b.iso aufgetaucht: kein Hardlink (Server-Sitzung 80)
            try k.db.ausfuehren("""
                UPDATE datei SET knoten = NULL WHERE pfad = 'e.iso'; UPDATE datei SET knoten = '1:77' WHERE pfad = 'd.iso';
                DELETE FROM fassung WHERE ort = (SELECT id FROM datei WHERE pfad = 'd.iso')
                """)
            #expect(try zahl("SELECT erstmals FROM datei WHERE pfad = 'd.iso'") == lauf)
            try k.doppelUmziehen(lauf: lauf, quelle: nil)
            #expect(try fassungenBei("b.iso") == 1 && fassungenBei("d.iso") == 0)
            // gleicher Inhalt und schon da, als b.iso zuletzt gesehen wurde: Doppel, die Fassung zieht um (eine neue Datei
            // hat zu diesem Zeitpunkt noch keine Fassung)
            try k.db.ausfuehren("UPDATE datei SET erstmals = \(lauf - 1) WHERE pfad = 'd.iso'")
            try k.doppelUmziehen(lauf: lauf, quelle: nil)
            #expect(try fassungenBei("b.iso") == 0 && fassungenBei("d.iso") == 1)
        }
    }

    /// Linux-Befund Server-Sitzung 80 (`eineQuelleEinlesen` 2 von 3 rot): `B/b.mkv` geloescht, `A/neu.mkv` bekommt
    /// unter ext4 dieselbe Inode-Nummer und ist gleich gross. Beim Einlesen nur von A galt neu.mkv als Hardlink der
    /// (alten Zeile von) b.mkv, bekam eine Sidecar neben die fehlende b.mkv, und die blieb dann als `fehlt` statt zu
    /// gehen. Nachgestellt ueber `knoten` und `geaendert` der alten Zeile, unabhaengig vom Dateisystem.
    @Test func neueDateiOhneKopfsummeIstKeinDoppel() async throws {
        try await mitTempVerzeichnis { v in
            let a = v + "/A", b = v + "/B"
            try schreibe(a + "/a.mkv", [1])
            try schreibe(b + "/b.mkv", [2])
            let k = try Katalog(pfad: v + "/k.sqlite")
            let quellen = Katalog.quellen(aus: [a, b])
            #expect(try await k.einlesen(quellen).gesamt == 2)
            try FileManager.default.removeItem(atPath: b + "/b.mkv")
            try schreibe(a + "/neu.mkv", [3])
            // wie ext4: die alte Zeile traegt Nummer und Zeit der neuen Datei
            let info = try #require(Posix.info(a + "/neu.mkv"))
            try k.db.ausfuehren("UPDATE datei SET knoten = '\(info.knoten)', geaendert = \(info.geaendert) WHERE pfad = 'b.mkv'")
            let nurA = try #require(quellen.first { $0.pfad == a })
            async let x = k.einlesen(quellen, nur: nurA)
            async let y = k.einlesen(quellen, nur: nurA)
            let (ex, ey) = try await (x, y)
            #expect(ex.neu + ey.neu == 1 && ex.entfernt == 0 && ey.entfernt == 0)
            #expect(try k.orte().map(\.pfad).sorted() == ["a.mkv", "b.mkv", "neu.mkv"])
            // kein Doppel: keine Sidecar neben der fehlenden b.mkv
            #expect(try FileManager.default.contentsOfDirectory(atPath: b).isEmpty)
            let e = try await k.einlesen(quellen)
            #expect(e.entfernt == 1, "\(e)")
            #expect(try k.orte().map(\.pfad).sorted() == ["a.mkv", "neu.mkv"])
        }
    }

    /// Datei mit unlesbarem Kopf (Soak Server-Sitzung 37): ein Versuch je Stand und Start, nicht bei jedem
    /// Einlesen; vorher las ein Beobachter-Lauf fuer eine einzige neue Datei alle defekten Dateien neu.
    @Test func defekteDateiNurEinmalJeStand() async throws {
        try await mitTempVerzeichnis { v in
            let q = v + "/Filme"
            try schreibe(q + "/kaputt.mkv", [1, 2, 3])
            let k = try Katalog(pfad: v + "/k.sqlite")
            let quellen = Katalog.quellen(aus: [q])
            #expect(try await k.einlesen(quellen).technikGelesen == 1)
            // Nichts geaendert, nur eine andere Datei neu: die defekte bleibt liegen.
            try schreibe(q + "/neu.mkv", [4, 5])
            #expect(try await k.einlesen(quellen).technikGelesen == 1)
            #expect(try await k.einlesen(quellen).technikGelesen == 0)
            // Die Datei aendert sich (fertig kopiert, repariert): neuer Versuch.
            try schreibe(q + "/kaputt.mkv", [1, 2, 3, 4])
            #expect(try await k.einlesen(quellen).technikGelesen == 1)
            // Nach einem Neustart (neuer Katalog auf derselben Datenbank) einmal alle erneut.
            let k2 = try Katalog(pfad: v + "/k.sqlite")
            #expect(try await k2.einlesen(quellen).technikGelesen == 2)
            #expect(try await k2.einlesen(quellen).technikGelesen == 0)
        }
    }

    /// `quelle_scannen` liest eine Quelle; die anderen bleiben, auch wenn dort etwas fehlt. Zwei
    /// Laeufe gleichzeitig gehen nacheinander.
    @Test func eineQuelleEinlesen() async throws {
        try await mitTempVerzeichnis { v in
            let a = v + "/A", b = v + "/B"
            try schreibe(a + "/a.mkv", [1])
            try schreibe(b + "/b.mkv", [2])
            let k = try Katalog(pfad: v + "/k.sqlite")
            let quellen = Katalog.quellen(aus: [a, b])
            #expect(try await k.einlesen(quellen).gesamt == 2)
            try FileManager.default.removeItem(atPath: b + "/b.mkv")
            try schreibe(a + "/neu.mkv", [3])
            let nurA = try #require(quellen.first { $0.pfad == a })
            async let x = k.einlesen(quellen, nur: nurA)
            async let y = k.einlesen(quellen, nur: nurA)
            let (ex, ey) = try await (x, y)
            #expect(ex.neu + ey.neu == 1 && ex.entfernt == 0 && ey.entfernt == 0)
            #expect(try k.orte().map(\.pfad).sorted() == ["a.mkv", "b.mkv", "neu.mkv"] && k.quellen == quellen)
            #expect(try await k.einlesen(quellen).entfernt == 1)
        }
    }

    @Test func gleichnamigeQuellen() {
        let q = Katalog.quellen(aus: ["/a/Filme", "/b/Filme", "/c/Serien"])
        #expect(q.map(\.name) == ["Filme", "Filme-2", "Serien"])
    }

    @Test func konfigurationsdatei() async throws {
        try await mitTempVerzeichnis { v in
            let p = v + "/konfiguration.json"
            #expect(try Konfiguration.lesen(p) == nil)
            try schreibe(p, Array(#"{"port": 9000, "quellen": ["/x"], "vorauslesenMiB": 16}"#.utf8))
            let k = try #require(try Konfiguration.lesen(p))
            #expect(k.port == 9000 && k.quellen == ["/x"] && k.vorauslesenMiB == 16 && k.tls && k.adresse == "::")
            try schreibe(p, Array(#"{"prot": 9000}"#.utf8))
            #expect(throws: KonfigurationsFehler.self) { try Konfiguration.lesen(p) }
            try schreibe(p, Array("[1]".utf8))
            #expect(throws: KonfigurationsFehler.self) { try Konfiguration.lesen(p) }
            var f = Konfiguration(); f.port = 0
            #expect(throws: KonfigurationsFehler.self) { try f.pruefen() }
            var g = Konfiguration(); g.zertifikat = "/a"
            #expect(throws: KonfigurationsFehler.self) { try g.pruefen() }
        }
    }

    @Test func medienart() {
        #expect(Medienart.art("Film.MKV") == "video")
        #expect(Medienart.art("disc.img") == "abbild")
        #expect(Medienart.inhaltstyp("x.m2ts") == "video/mp2t")
        #expect(Medienart.art(".mkv") == "sonstige")
    }
}

/// Hauptplaylist neu waehlen (Katalog+Hauptplaylist.swift): ein bestehender Katalog mit der alten Wahl
/// (Schleifen-Playlist wie Arbitrage `00071.mpls`) stellt beim naechsten Einlesen auf den Film um.
@Suite("Hauptplaylist", .timeLimit(.minutes(3)))
struct HauptplaylistTests {
    /// MPLS ohne Spuren: PlayItems (Clip, IN, OUT in Sekunden), eine Eintrittsmarke.
    static func mpls(_ items: [(String, Int, Int)]) -> [UInt8] {
        func u16(_ v: Int) -> [UInt8] { [UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }
        func u32(_ v: Int) -> [UInt8] { u16(v >> 16) + u16(v) }
        let stn: [UInt8] = u16(14) + [UInt8](repeating: 0, count: 14)
        var liste: [UInt8] = [0, 0] + u16(items.count) + u16(0)
        for (clip, von, bis) in items {
            let b = Array((clip + "M2TS").utf8) + u16(1) + [0] + u32(von * 45_000) + u32(bis * 45_000) + [UInt8](repeating: 0, count: 12) + stn
            liste += u16(b.count) + b
        }
        liste = u32(liste.count) + liste
        let marken: [UInt8] = u32(16) + u16(1) + [0, 1] + u16(0) + u32(0) + u16(0xFFFF) + u32(0)
        let app: [UInt8] = u32(14) + [UInt8](repeating: 0, count: 14)
        let kopf = Array("MPLS0200".utf8) + u32(40 + app.count) + u32(40 + app.count + liste.count) + u32(0) + [UInt8](repeating: 0, count: 20)
        return kopf + app + liste + marken
    }

    @Test func alteWahlErkennen() {
        typealias D = Technikleser.Dischinweis
        var d = D(bezeichnung: "ARBITRAGE", stuecke: [.init(name: "00021.mpls", dauer: 6404.9), .init(name: "00071.mpls", dauer: 13067.0),
                                                       .init(name: "00600.mpls", dauer: 67)], haupt: "00021.mpls")
        #expect(Katalog.alteHauptwahl("00071.mpls", d) == "00021.mpls")
        #expect(Katalog.alteHauptwahl("00600.mpls", d) == nil)      // nicht die laengste: gewaehlt
        #expect(Katalog.alteHauptwahl("00021.mpls", d) == nil)
        d.haupt = "00071.mpls"
        #expect(Katalog.alteHauptwahl("00071.mpls", d) == nil)
        #expect(Katalog.alteHauptwahl("00071.mpls", nil) == nil)
    }

    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: "/usr/bin/hdiutil")))
    func bestehendenKatalogUmstellen() async throws {
        try await mitTempVerzeichnis { v in
            let q = v + "/Filme", ordner = v + "/disc"
            try schreibe(ordner + "/BDMV/index.bdmv", Array("INDX0200".utf8))
            try schreibe(ordner + "/BDMV/PLAYLIST/00021.mpls", Self.mpls([("00021", 0, 6404)]))
            try schreibe(ordner + "/BDMV/PLAYLIST/00071.mpls", Self.mpls([("00071", 0, 67)] + Array(repeating: ("00072", 0, 65), count: 200)))
            try FileManager.default.createDirectory(atPath: q, withIntermediateDirectories: true)
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
            p.arguments = ["makehybrid", "-quiet", "-udf", "-udf-version", "2.50", "-o", q + "/Arbitrage (2012).iso", "-default-volume-name", "ARBITRAGE", ordner]
            try await p.laufenLassen()
            try #require(p.terminationStatus == 0)
            func playlist(_ k: Katalog) throws -> String {
                try k.db.mitSperre { try k.db.texte("SELECT playlist FROM fassung WHERE playlist <> ?", "-").first ?? "" }
            }
            do {
                let k = try Katalog(pfad: v + "/k.sqlite")
                try await k.einlesen(Katalog.quellen(aus: [q]))
                #expect(try playlist(k) == "00021.mpls")
                // Stand vor der Umstellung nachbauen: alte Wahl, Merker weg
                try k.db.mitSperre {
                    try k.db.ausfuehren("UPDATE fassung SET playlist = '00071.mpls'")
                    try k.db.ausfuehren("DELETE FROM meta WHERE schluessel = 'hauptplaylist'")
                }
                try await k.einlesen(Katalog.quellen(aus: [q]))
                #expect(try playlist(k) == "00071.mpls")                 // ohne Merker: Technik gilt als aktuell
            }
            let k = try Katalog(pfad: v + "/k.sqlite")
            try await k.einlesen(Katalog.quellen(aus: [q]))
            #expect(try playlist(k) == "00021.mpls")
            let n = try #require(try k.fassungKennungen().values.first.flatMap { Zugang.nummer($0, praefix: "dat-") })
            let d = try #require(try k.datei(n, erreichbar: [:]))
            #expect(Int(d.technik.dauer ?? 0) == 6404)
            let sc = try #require(try SidecarJeDatei.lesen(zu: q + "/Arbitrage (2012).iso"))
            #expect(sc.titel.map(\.playlist) == ["00021.mpls"])
            #expect(try k.db.meta("hauptplaylist") == Katalog.hauptplaylistStand)
        }
    }
}

/// Neunzehnter Lauf am Pi: nach "Aenderung in mediathek, archiv" zaehlt das Log beide Quellen zusammen.
@Test func einlesenUeberMehrereQuellenZusammenzaehlen() {
    var a = Katalog.Einlesen(), b = Katalog.Einlesen()
    a.gesamt = 230; a.entfernt = 1; a.fehlt = 1
    b.gesamt = 560; b.entfernt = 4; b.titelEntfernt = 1; b.umgezogen = 2
    let s = Katalog.Einlesen() + a + b
    #expect(s.gesamt == 790 && s.entfernt == 5 && s.fehlt == 1 && s.titelEntfernt == 1 && s.umgezogen == 2)
}
