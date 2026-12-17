import Foundation
import Testing
@testable import filmhort_server

/// Die Schalter der Freigabe-Probe wirken nur in einem Bau mit `-DFREIGABE_PROBE` (scripts/freigabe-probe.sh).
@Suite("Freigabe-Probe nur im Probe-Bau", .serialized)
struct ProbeTests {
    @Test func normalerBauIgnoriertDieUmgebung() {
        setenv("FILMHORT_PROBE_SCHLUESSEL", "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=", 1)
        setenv("FILMHORT_PROBE_VERSION", "9.9.9", 1)
        setenv("FILMHORT_PROBE_PLATTFORM", "linux-aarch64", 1)
        defer { unsetenv("FILMHORT_PROBE_SCHLUESSEL"); unsetenv("FILMHORT_PROBE_VERSION"); unsetenv("FILMHORT_PROBE_PLATTFORM") }
        #expect(!Probe.aktiv && Probe.wert("FILMHORT_PROBE_VERSION") == nil)
        #expect(Produkt.version == Version.nummer)
        #expect(Freigabeliste.schluessel.count == 2 && Freigabeliste.schluessel.allSatisfy { $0.count == 32 && $0 != [UInt8](repeating: 0, count: 32) })
        #if os(macOS)
        #expect(Freigabeliste.plattform.hasPrefix("macos-"))
        #endif
    }

    /// Kein Bau fuer Auslieferung oder CI setzt den Schalter.
    @Test func keinAuslieferungsbauSetztDenSchalter() throws {
        let wurzel = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().path
        for datei in ["scripts/baue-linux.sh", ".gitlab-ci.yml", "Dockerfile", "Dockerfile.dist", "Package.swift", "scripts/installieren.sh", "scripts/aktualisieren.sh"] {
            let text = (try? String(contentsOfFile: wurzel + "/" + datei, encoding: .utf8)) ?? ""
            #expect(!text.contains("FREIGABE_PROBE"), "\(datei)")
        }
    }
}
