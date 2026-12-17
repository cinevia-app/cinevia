import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_server

private typealias H = HTTPTests

/// Sicherheitsdurchsicht der neuen Wege (Auftrag 29 Punkt 3, SECURITY.md "Files"): wer in eine Quelle schreiben
/// darf (Freigabe im Netz, Familie), soll ueber Links keine Dateien des Servers ausliefern lassen und ueber
/// `<datei>.neu` keine fremde Datei ueberschreiben koennen.
@Suite("Linkziele in Quellen", .serialized, .timeLimit(.minutes(3)))
struct LinkzielTests {
    /// Ein Datei-Link ins Datenverzeichnis kommt beim Einlesen nicht in den Katalog, und mit `linksNachAussen: false`
    /// keiner aus allen Quellen heraus; ein Link in eine andere Quelle (Mediathek -> Archiv) immer. Seit Server-Sitzung
    /// 62 folgt der Server sonst auch Links nach aussen (Linkregel.swift, LinkordnerTests).
    @Test func einlesenNurLinksInQuellen() async throws {
        try await mitTempVerzeichnis { v in
            let archiv = v + "/archiv", mediathek = v + "/mediathek", draussen = v + "/daten", platte = v + "/platte"
            try schreibe(archiv + "/gattaca/gattaca.img", [1, 2, 3])
            try schreibe(draussen + "/geheim.mkv", Array("schluessel".utf8))
            try schreibe(platte + "/film.mkv", [4, 5])
            try FileManager.default.createDirectory(atPath: mediathek, withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(atPath: mediathek + "/Gattaca (1997).iso", withDestinationPath: archiv + "/gattaca/gattaca.img")
            try FileManager.default.createSymbolicLink(atPath: mediathek + "/Fremd (2000).mkv", withDestinationPath: draussen + "/geheim.mkv")
            try FileManager.default.createSymbolicLink(atPath: mediathek + "/Relativ (2001).mkv", withDestinationPath: "../daten/geheim.mkv")
            try FileManager.default.createSymbolicLink(atPath: mediathek + "/Platte (2002).mkv", withDestinationPath: platte + "/film.mkv")
            let k = try Katalog(pfad: v + "/k.sqlite")
            k.linkGesperrt = [try #require(Posix.echterPfad(draussen))]
            var e = try await k.einlesen(Katalog.quellen(aus: [archiv, mediathek]))
            #expect(e.gesamt == 3, "\(e)")
            var pfade = try k.orte().map(\.pfad).sorted()
            #expect(pfade == ["Gattaca (1997).iso", "Platte (2002).mkv", "gattaca/gattaca.img"], "\(pfade)")
            k.linksNachAussen = false
            e = try await k.einlesen(Katalog.quellen(aus: [archiv, mediathek]))
            #expect(e.gesamt == 2, "\(e)")
            pfade = try k.orte().map(\.pfad).sorted()
            #expect(pfade == ["Gattaca (1997).iso", "gattaca/gattaca.img"], "\(pfade)")
        }
    }

    /// Nach dem Einlesen wird eine Datei durch einen Link auf den TLS-Schluessel des Servers ersetzt: Stream,
    /// Range und HEAD liefern ihn nicht aus (404), der Beobachter muss dafuer nicht erst laufen.
    @Test func getauschteDateiWirdNichtAusgeliefert() async throws {
        try await H.mitServer { u in
            let q = u.basis + "/quelle", schluessel = u.basis + "/tls/schluessel.pem"
            #expect(FileManager.default.fileExists(atPath: schluessel))
            let id = try #require(u.ids["klein.mkv"])
            #expect(try await H.curl(u, "/api/v1/dateien/\(id)/stream").status == 200)
            try FileManager.default.removeItem(atPath: q + "/klein.mkv")
            try FileManager.default.createSymbolicLink(atPath: q + "/klein.mkv", withDestinationPath: schluessel)
            let a = try await H.curl(u, "/api/v1/dateien/\(id)/stream")
            #expect(a.status == 404, "Status \(a.status)")
            #expect(!String(decoding: a.koerper, as: UTF8.self).contains("PRIVATE KEY"))
            let r = try await H.curl(u, "/api/v1/dateien/\(id)/stream", ["-H", "Range: bytes=0-63"])
            #expect(r.status == 404 && !String(decoding: r.koerper, as: UTF8.self).contains("PRIVATE KEY"))
            // Ein Link auf eine Datei in der Quelle selbst bleibt erlaubt
            try FileManager.default.removeItem(atPath: q + "/klein.mkv")
            try schreibe(q + "/echt/klein-echt.mkv", Array(repeating: 7, count: 100))
            try FileManager.default.createSymbolicLink(atPath: q + "/klein.mkv", withDestinationPath: q + "/echt/klein-echt.mkv")
            #expect(try await H.curl(u, "/api/v1/dateien/\(id)/stream").status == 200)
        }
    }

    /// Pruefung nach dem Oeffnen (kein Fenster zwischen Nachsehen und `open`): die offene Datei liegt
    /// wirklich in der Quelle, sonst `EACCES`.
    @Test func oeffnenPrueftDenEchtenOrt() async throws {
        try await mitTempVerzeichnis { v in
            let q = v + "/quelle"
            try schreibe(q + "/a.mkv", [1])
            try schreibe(v + "/draussen.mkv", [2])
            symlink(v + "/draussen.mkv", q + "/b.mkv")
            let wurzeln = [try #require(Posix.echterPfad(q))]
            let a = Posix.oeffneInnerhalb(q + "/a.mkv", wurzeln)
            #expect(a.fd >= 0)
            if a.fd >= 0 { close(a.fd) }
            let b = Posix.oeffneInnerhalb(q + "/b.mkv", wurzeln)
            #expect(b.fd == -1 && b.fehler == EACCES)
            #expect(Posix.oeffneInnerhalb(q + "/fehlt.mkv", wurzeln).fehler == ENOENT)
            #expect(Posix.liegtInnerhalb("/a/bc", ["/a/b"]) == false && Posix.liegtInnerhalb("/a/b/c", ["/a/b"]))
        }
    }

    /// `<datei>.neu` als Link auf eine fremde Datei (Token-Datenbank): das atomare Schreiben einer Sidecar
    /// leert und ueberschreibt sie nicht, schreibt aber die Sidecar.
    @Test func zwischendateiFolgtKeinemLink() async throws {
        try await mitTempVerzeichnis { v in
            let fremd = v + "/zugang.sqlite", ziel = v + "/quelle/film.mkv.mediathek.json"
            try schreibe(fremd, Array("unberuehrt".utf8))
            try schreibe(v + "/quelle/film.mkv", [1])
            symlink(fremd, ziel + ".neu")
            try Posix.schreibeAtomar(ziel, Array("{}".utf8))
            #expect(Posix.lesen(fremd, hoechstens: 100).map { String(decoding: $0, as: UTF8.self) } == "unberuehrt")
            #expect(Posix.lesen(ziel, hoechstens: 100) == Array("{}".utf8))
            #expect(!Posix.istLink(ziel) && Posix.info(ziel + ".neu", folgeLinks: false) == nil)
        }
    }

    /// Lauf 60 am Pi: unter systemd (`UMask=0027`) entstanden Sidecars als `filmhort:filmhort 0640`, die der Eigner der
    /// Filme nicht lesen kann. Sidecars und erkannte Untertitel nehmen Gruppe und Leserechte der Mediendatei.
    @Test func sidecarRechteWieDieMediendatei() async throws {
        try await mitTempVerzeichnis { v in
            let film = v + "/film.mkv"
            try schreibe(film, [1])
            func modus(_ p: String) -> Int {
                var st = stat()
                return stat(p, &st) == 0 ? Int(st.st_mode & 0o777) : -1
            }
            #expect(chmod(film, 0o604) == 0)
            try SidecarJeDatei(datei: .init(art: .mkv, groesse: 1, pfade: ["film.mkv"]), titel: [], geschriebenAm: "2026-11-16T17:00:00Z")
                .schreiben(zu: film)
            #expect(modus(SidecarJeDatei.pfad(zu: film)) == 0o604)
            #expect(chmod(film, 0o640) == 0)
            try Posix.schreibeNeu(v + "/film.de.ocr.vtt", Array("WEBVTT\n".utf8), wie: film)
            #expect(modus(v + "/film.de.ocr.vtt") == 0o640)
            // ohne Mediendatei wie bisher (Modus 0644 unter der umask des Prozesses)
            try Posix.schreibeAtomar(v + "/ohne.json", [1], wie: v + "/fehlt.mkv")
            #expect(modus(v + "/ohne.json") & 0o600 == 0o600)
        }
    }
}
