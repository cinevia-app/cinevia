/// Der Produktname steht nur hier und in den Paket-/Modulnamen. Seit Server-Sitzung 77 (Owner 14.12.2026) heisst der
/// Server Cinevia; vorher Filmhort. Was Clients, Signaturen oder Messreihen am alten Namen erkennen, bleibt beim alten
/// (siehe `alteKennung` und die Kommentare an den Stellen): Bonjour zusaetzlich `_filmhort._tcp`, die signierte
/// Freigabeliste `filmhort-freigabe 1`, das Exportformat `filmhort-export`, die Messwerte `filmhort_*`. Die Swift-Module
/// (FilmhortKern, FilmhortProtokoll, FilmhortMCP) behalten ihre Namen, weil die App sie als Submodul einbindet.
enum Produkt {
    static let name = "Cinevia"
    /// Kleingeschrieben, fuer Pfade (/var/lib/<kennung>, ~/.<kennung>) und Dateinamen.
    static let kennung = "cinevia"
    /// Der Name bis Server-Sitzung 76: Daten unter /var/lib/filmhort bzw. ~/.filmhort uebernimmt der Server beim ersten
    /// Start (`Umzug`), Archive `filmhort-<version>-...` nimmt die Selbstaktualisierung weiter an.
    static let alteKennung = "filmhort"
    static var version: String { Probe.wert("FILMHORT_PROBE_VERSION") ?? Version.nummer }
    /// Bonjour-Dienst fuer die Erkennung im lokalen Netz (DNS-SD).
    static let bonjourDienst = "_\(kennung)._tcp"
    /// Zusaetzlich angekuendigt, damit Apps von vor der Umbenennung den Server finden (App sucht beide, Engine 55).
    static let bonjourDiensteAlt = ["_\(alteKennung)._tcp"]
    static let apiVersion = "v1"
    /// Vorgabe fuer `aktualisierungKanal`: die Freigabeliste als Datei der neuesten Veroeffentlichung auf GitHub (Owner
    /// 14.12.2026, Server-Sitzung 77; der Release-Workflow laedt `freigaben.json` mit hoch). Vertrauen ueber die Wurzeln des
    /// Systems. Ein anderer Kanal (etwa ein eigenes GitLab mit selbst signiertem Zertifikat) nur per konfiguration.json:
    /// `aktualisierungKanal` und `aktualisierungKanalFingerabdruck` (oder `aktualisierungKanalCA`), oder im Web-Client
    /// bestaetigen. Die Signatur der Archive prueft der Server unabhaengig vom Kanal (`Freigabeliste.schluessel`).
    static let aktualisierungKanal = "https://github.com/cinevia-app/cinevia/releases/latest/download/freigaben.json"
}
