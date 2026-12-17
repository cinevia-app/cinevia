import Foundation
import NIOHTTP1
import Testing
import FilmhortProtokoll
@testable import filmhort_server

/// Einrichtung ohne Kommandozeile (Server-Sitzung 31): `einrichtung` in `/server` und `/gesundheit`,
/// `POST /einrichtung`, `GET /einrichtung/laufwerke`, `POST`/`DELETE /quellen`, `GET /pairing`.
@Suite("Einrichtung", .serialized, .timeLimit(.minutes(3)))
struct EinrichtungTests {
    @Test func lokalesNetz() {
        for a in ["127.0.0.1", "10.1.2.3", "172.16.0.1", "172.31.255.255", "192.168.178.148", "169.254.1.1", "::1",
                  "fe80::1%eth0", "fd12:3456::1", "fc00::5", "::ffff:192.168.1.2", "::FFFF:10.0.0.1"] {
            #expect(LokalesNetz.enthaelt(a), "\(a)")
        }
        for a in ["8.8.8.8", "172.32.0.1", "172.15.0.1", "192.169.0.1", "100.64.0.1", "2001:db8::1", "::ffff:8.8.8.8",
                  "", "unbekannt", "1.2.3", "300.1.1.1", "fe00::1"] {
            #expect(!LokalesNetz.enthaelt(a), "\(a)")
        }
    }

    @Test func laufwerkeUndVorschlaege() async throws {
        try await mitTempVerzeichnis { v in
            let platte = v + "/platte"
            for d in ["Filme/a.mkv", "Filme/b.ISO", "Filme/Neu/c.mp4", "Serien/S1/e1.mkv", "Serien/S1/e2.mkv",
                      "Serien/S2/e1.m2ts", ".versteckt/x.mkv", "Musik/lied.mp3", "lost+found/y.mkv",
                      "Disc/VIDEO_TS/VTS_01_1.VOB", "Tief/1/2/3/4/zu-tief.mkv"] {
                try schreibe(platte + "/" + d, [1])
            }
            let z = Laufwerkssuche.durchsuchen(platte)
            // Disc zaehlt einmal (Ordner VIDEO_TS), die VOB darin liegt unter der Tiefe
            #expect(z[platte] == 7 && z[platte + "/Filme"] == 3 && z[platte + "/Filme/Neu"] == 1)
            #expect(z[platte + "/Serien"] == 3 && z[platte + "/Serien/S1"] == 2 && z[platte + "/Disc"] == 1)
            #expect(z[platte + "/.versteckt"] == nil && z[platte + "/Musik"] == nil && z[platte + "/Tief"] == nil)
            let vs = Laufwerkssuche.vorschlagen(platte, z)
            #expect(vs.first?.pfad == platte && vs.first?.videos == 7)
            #expect(vs.map(\.pfad).prefix(3) == [platte, platte + "/Filme", platte + "/Serien"])
            // Disc hat wie VIDEO_TS darueber nichts doppelt; ein Unterordner mit so vielen wie sein Ordner faellt weg
            #expect(vs.count <= Laufwerkssuche.hoechstensVorschlaege)
            #expect(Laufwerkssuche.vorschlagen(platte + "/leer", [:]).isEmpty)
            let nurUnter = Laufwerkssuche.vorschlagen("/w", ["/w": 4, "/w/a": 4, "/w/a/b": 4, "/w/c": 0])
            #expect(nurUnter.map(\.pfad) == ["/w", "/w/a"])

            // Einhaengepunkte: System und Pseudo-Dateisysteme fallen weg, Platten und Netzlaufwerke bleiben
            let mountinfo = """
                22 1 179:2 / / rw,noatime shared:1 - ext4 /dev/mmcblk0p2 rw
                23 22 179:1 / /boot/firmware rw,relatime shared:2 - vfat /dev/mmcblk0p1 rw
                24 22 0:5 / /proc rw - proc proc rw
                25 22 0:20 / /run rw - tmpfs tmpfs rw
                26 22 8:1 / /media/pi/Filme\\040Platte rw - exfat /dev/sda1 rw
                27 22 8:17 / /mnt/raid rw - ext4 /dev/md0 rw
                28 22 0:40 / /srv/nas rw - nfs4 nas:/filme rw
                29 22 0:41 / /var/lib/docker/overlay2/x rw - overlay overlay rw
                30 22 8:33 / /home/pi/usb rw - ext4 /dev/sdc1 rw
                """
            let e = Laufwerk.mountinfo(mountinfo)
            let frage = e.filter { Laufwerkssuche.kommtInFrage($0.punkt, typ: $0.typ) }.map(\.punkt)
            #expect(frage == ["/media/pi/Filme Platte", "/mnt/raid", "/srv/nas"])
            let l = Laufwerkssuche.laufwerke(einhaengungen: [("/", "ext4"), ("/proc", "proc")], suchorte: [platte, v + "/fehlt"],
                                             istQuelle: { $0.hasPrefix(platte + "/Filme") })
            #expect(l.count == 1 && l[0].pfad == platte && l[0].dateisystem == "ordner" && !l[0].istQuelle)
            #expect((l[0].groesse ?? 0) > 0 && (l[0].frei ?? -1) >= 0)
            #expect(l[0].vorschlaege.first { $0.pfad == platte + "/Filme" }?.istQuelle == true)
        }
    }

    @Test func ersteKopplungTrotzUmwandlerToken() async throws {
        try await mitTempVerzeichnis { v in
            let z = try Zugang(pfad: v + "/zugang.sqlite")
            #expect(try !z.eingerichtet(jetzt: 100))
            _ = try z.anlegen(name: "Umwandler pi", rechte: [.lesen, .abspielen, .umwandeln], jetzt: 100)
            #expect(try !z.eingerichtet(jetzt: 100))
            let g = try z.geraetAnlegen(name: "TV", art: "tv", plattform: "tvos", client: "", jetzt: 100)
            let (t, _, erst) = try z.anlegenNachKopplung(name: "TV", geraet: g.nummer, jetzt: 100)
            #expect(erst && t.rechte.contains(.verwalten))
            #expect(try z.eingerichtet(jetzt: 100))
            let (t2, _, erst2) = try z.anlegenNachKopplung(name: "TV2", geraet: g.nummer, jetzt: 101)
            #expect(!erst2 && !t2.rechte.contains(.verwalten))
            #expect(try z.einrichten(name: "Browser", jetzt: 102) == nil)
            // Abgelaufenes Token mit verwalten zaehlt nicht
            let z2 = try Zugang(pfad: v + "/zugang2.sqlite")
            _ = try z2.anlegen(name: "alt", rechte: [.verwalten], gueltigBis: 50, jetzt: 10)
            #expect(try !z2.eingerichtet(jetzt: 100))
            let neu = try #require(try z2.einrichten(name: "Browser", jetzt: 100))
            #expect(neu.0.rechte == Recht.geordnet(Zugang.rechteEinrichtung) && neu.0.geraet == nil && neu.0.gueltigBis == nil)
        }
    }

    static func json(_ s: String) -> [String] { ["-H", "Content-Type: application/json", "--data", s] }

    @Test func einrichtenLaufwerkeUndQuellen() async throws {
        let platteBox = Kasten<String>()
        try await HTTPTests.mitServer(anpassen: { d, v in
            // Ohne Token mit verwalten: das Test-Token widerrufen, eines nur fuer den Umwandler anlegen
            for t in try d.zugang.tokens() { _ = try d.zugang.widerrufen(nummer: t.nummer) }
            _ = try d.zugang.anlegen(name: "Umwandler", rechte: [.lesen, .abspielen, .umwandeln], jetzt: Posix.jetzt)
            let platte = v + "/platte"
            try schreibe(platte + "/Filme/a.mkv", [1])
            try schreibe(platte + "/Filme/b.mkv", [1])
            platteBox.wert = platte
            try FileManager.default.createDirectory(atPath: v + "/daten", withIntermediateDirectories: true)
            let verwaltung = Quellenverwaltung(konfiguriert: [v + "/quelle"], datenverzeichnis: v + "/daten")
            let katalog = d.katalog
            verwaltung.beiAenderung { alle, _ in katalog.quellenSetzen(alle) }
            katalog.quellenSetzen(verwaltung.quellen)
            d.quellenverwaltung = verwaltung
            d.einrichtungSuchorte = [platte]
        }) { u in
            let platte = try #require(platteBox.wert)
            let d = HTTPTests.decoder
            var s = try d.decode(ServerAuskunft.self, from: Data(try await HTTPTests.curl(u, "/api/v1/server", anmelden: false).koerper))
            #expect(s.einrichtung == .offen)
            var g = try d.decode(Gesundheit.self, from: Data(try await HTTPTests.curl(u, "/api/v1/gesundheit", anmelden: false).koerper))
            #expect(g.einrichtung == .offen)

            #expect(try await HTTPTests.curl(u, "/api/v1/einrichtung", Self.json("{}"), anmelden: false).status == 400)
            #expect(try await HTTPTests.curl(u, "/api/v1/einrichtung", Self.json(#"{"name":"  "}"#), anmelden: false).status == 400)
            let a = try await HTTPTests.curl(u, "/api/v1/einrichtung", Self.json(#"{"name":"Browser"}"#), anmelden: false)
            #expect(a.status == 201)
            let e = try d.decode(EinrichtungErgebnis.self, from: Data(a.koerper))
            #expect(e.token.hasPrefix("mh1_") && e.name == "Browser" && e.rechte.contains(.verwalten) && !e.rechte.contains(.umwandeln))
            #expect(e.schluesselFingerabdruck == u.pin)
            let zweit = try await HTTPTests.curl(u, "/api/v1/einrichtung", Self.json(#"{"name":"Noch einer"}"#), anmelden: false)
            #expect(zweit.status == 409 && String(decoding: zweit.koerper, as: UTF8.self).contains("schon_eingerichtet"))
            s = try d.decode(ServerAuskunft.self, from: Data(try await HTTPTests.curl(u, "/api/v1/server", anmelden: false).koerper))
            g = try d.decode(Gesundheit.self, from: Data(try await HTTPTests.curl(u, "/api/v1/gesundheit", anmelden: false).koerper))
            #expect(s.einrichtung == .fertig && g.einrichtung == .fertig)
            #expect(u.mitschrift.alle.contains { $0.contains("Einrichtung: erster Verwaltungszugang") })

            let mit = ["-H", "Authorization: Bearer \(e.token)"]
            #expect(try await HTTPTests.curl(u, "/api/v1/einrichtung/laufwerke", anmelden: false).status == 401)
            var lw = try d.decode(Laufwerke.self, from: Data(try await HTTPTests.curl(u, "/api/v1/einrichtung/laufwerke", mit, anmelden: false).koerper))
            let eintrag = try #require(lw.eintraege.first { $0.pfad == platte })
            #expect(eintrag.vorschlaege.map(\.pfad) == [platte, platte + "/Filme"] && eintrag.vorschlaege.allSatisfy { !$0.istQuelle })

            // Quelle aufnehmen, Fehlerfaelle
            var r = try await HTTPTests.curl(u, "/api/v1/quellen", mit + Self.json(#"{"pfad":"relativ/ordner"}"#), anmelden: false)
            #expect(r.status == 400 && String(decoding: r.koerper, as: UTF8.self).contains("pfad_absolut"))
            r = try await HTTPTests.curl(u, "/api/v1/quellen", mit + Self.json(#"{"pfad":"\#(platte)/gibt-es-nicht"}"#), anmelden: false)
            #expect(r.status == 400 && String(decoding: r.koerper, as: UTF8.self).contains("kein_ordner"))
            // Wurzel, Systemordner, das Datenverzeichnis und Ordner darueber nie (Links dorthin waeren sonst "in einer Quelle")
            for gesperrt in ["/", "/etc", "/usr/bin", u.basis + "/daten", u.basis] {
                r = try await HTTPTests.curl(u, "/api/v1/quellen", mit + Self.json(#"{"pfad":"\#(gesperrt)"}"#), anmelden: false)
                #expect(r.status == 400 && String(decoding: r.koerper, as: UTF8.self).contains("quelle_gesperrt"), "\(gesperrt): \(r.status)")
            }
            r = try await HTTPTests.curl(u, "/api/v1/quellen", mit + Self.json(#"{"pfad":"\#(platte)/Filme/"}"#), anmelden: false)
            #expect(r.status == 201 && r.kopf["location"] == "/api/v1/quellen/qu-Filme")
            let q = try d.decode(FilmhortProtokoll.Quelle.self, from: Data(r.koerper))
            #expect(q.id == "qu-Filme" && q.wurzel == platte + "/Filme" && q.entfernbar == true)
            r = try await HTTPTests.curl(u, "/api/v1/quellen", mit + Self.json(#"{"pfad":"\#(platte)"}"#), anmelden: false)
            #expect(r.status == 409 && String(decoding: r.koerper, as: UTF8.self).contains("quelle_ueberschneidung"))
            // Ohne verwalten: 403 (Test-Token mit lesen)
            let (_, leser) = try u.dienste.zugang.anlegen(name: "Leser", rechte: [.lesen], jetzt: Posix.jetzt)
            #expect(try await HTTPTests.curl(u, "/api/v1/quellen", ["-H", "Authorization: Bearer \(leser)"] + Self.json(#"{"pfad":"/tmp"}"#), anmelden: false).status == 403)

            let liste = try d.decode(Liste<FilmhortProtokoll.Quelle>.self, from: Data(try await HTTPTests.curl(u, "/api/v1/quellen", mit, anmelden: false).koerper))
            #expect(liste.eintraege.map(\.id) == ["qu-quelle", "qu-Filme"])
            #expect(liste.eintraege.map { $0.entfernbar ?? false } == [false, true])
            lw = try d.decode(Laufwerke.self, from: Data(try await HTTPTests.curl(u, "/api/v1/einrichtung/laufwerke", mit, anmelden: false).koerper))
            #expect(lw.eintraege.first { $0.pfad == platte }?.vorschlaege.first { $0.pfad == platte + "/Filme" }?.istQuelle == true)
            #expect(Quellenverwaltung.lesen(u.basis + "/daten/quellen.json") == [platte + "/Filme"])

            // Entfernen: nur die aufgenommene
            r = try await HTTPTests.curl(u, "/api/v1/quellen/qu-quelle", mit + ["-X", "DELETE"], anmelden: false)
            #expect(r.status == 409 && String(decoding: r.koerper, as: UTF8.self).contains("quelle_fest"))
            #expect(try await HTTPTests.curl(u, "/api/v1/quellen/qu-gibtsnicht", mit + ["-X", "DELETE"], anmelden: false).status == 404)
            #expect(try await HTTPTests.curl(u, "/api/v1/quellen/qu-Filme", mit + ["-X", "DELETE"], anmelden: false).status == 204)
            #expect(Quellenverwaltung.lesen(u.basis + "/daten/quellen.json") == [])
            #expect(u.dienste.katalog.quellenPfade() == [u.basis + "/quelle"])
        }
    }

    @Test func wartendeKopplungenMitCode() async throws {
        try await HTTPTests.mitServer { u in
            let p = try await HTTPTests.curl(u, "/api/v1/pairing", Self.json(#"{"geraet_name":"Wohnzimmer","geraet_art":"tv","plattform":"tvos"}"#), anmelden: false)
            #expect(p.status == 201)
            let v = try HTTPTests.decoder.decode(PairingVorgang.self, from: Data(p.koerper))
            #expect(try await HTTPTests.curl(u, "/api/v1/pairing", anmelden: false).status == 401)
            let w = try HTTPTests.decoder.decode(Liste<PairingWartend>.self, from: Data(try await HTTPTests.curl(u, "/api/v1/pairing").koerper))
            let code = try #require(u.dienste.kopplungen.vorgang(v.id, jetzt: Posix.jetzt)?.code)
            #expect(w.eintraege.map(\.id) == [v.id] && w.eintraege[0].code == code && w.eintraege[0].geraetArt == .tv)
            #expect(w.eintraege[0].plattform == "tvos" && w.eintraege[0].geraetName == "Wohnzimmer")
            _ = try await HTTPTests.curl(u, "/api/v1/pairing/\(v.id)/bestaetigen", Self.json(#"{"code":"\#(code)"}"#), anmelden: false)
            let danach = try HTTPTests.decoder.decode(Liste<PairingWartend>.self, from: Data(try await HTTPTests.curl(u, "/api/v1/pairing").koerper))
            #expect(danach.eintraege.isEmpty)
        }
    }

    @Test func weitergeleiteteAdressen() {
        func kopf(_ h: [(String, String)]) -> (kopf: HTTPRequestHead, Int) {
            (HTTPRequestHead(version: .http1_1, method: .POST, uri: "/api/v1/einrichtung", headers: HTTPHeaders(h)), 0)
        }
        #expect(AnfrageHandler.ausLokalemNetz("127.0.0.1", kopf([]).kopf))
        #expect(!AnfrageHandler.ausLokalemNetz("8.8.8.8", kopf([]).kopf))
        #expect(!AnfrageHandler.ausLokalemNetz("127.0.0.1", kopf([("X-Forwarded-For", "203.0.113.9, 127.0.0.1")]).kopf))
        #expect(AnfrageHandler.ausLokalemNetz("127.0.0.1", kopf([("X-Forwarded-For", "192.168.1.20")]).kopf))
        #expect(!AnfrageHandler.ausLokalemNetz("127.0.0.1", kopf([("Forwarded", "for=\"[2001:db8::1]\";proto=https")]).kopf))
        #expect(AnfrageHandler.ausLokalemNetz("::1", kopf([("Forwarded", "for=10.0.0.2")]).kopf))
    }
}

/// Wert aus einem Abschluss heraus (Sendable fuer die Tests).
final class Kasten<T: Sendable>: @unchecked Sendable {
    var wert: T?
}
