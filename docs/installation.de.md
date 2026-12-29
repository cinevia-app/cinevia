# Cinevia installieren

English: [installation.md](installation.md). Betrieb im Detail (Platten, Sicherung, Umwandler, Haertung):
[operations.md](operations.md).

Cinevia laeuft auf einem Raspberry Pi (4 oder 5, **64-Bit**-System) oder jedem Rechner mit Debian, Ubuntu oder
Raspberry Pi OS auf arm64 (aarch64) oder amd64 (x86_64). Gebraucht werden systemd (ab 248), etwa 200 MB Platz und
die Filme als Dateien (`.mkv`, `.mp4`, `.m2ts`, Disc-Abbilder `.iso`/`.img`, DVD- und Blu-ray-Ordner) auf einer
Platte am Rechner oder im Netz. Fuer den optionalen Umwandler (Ton fuer Fernseher, DVDs) zusaetzlich `ffmpeg`.

Drei Wege, alle mit demselben Ergebnis:

| Weg | fuer | Befehl |
|---|---|---|
| **install.sh** | die meisten, auch am Pi | `curl -fsSL https://github.com/cinevia-app/cinevia/releases/latest/download/install.sh \| sudo bash` |
| **Debian-Paket** | wer mit `apt` verwaltet | `sudo apt install ./cinevia_<version>_arm64.deb` (bzw. `_amd64`) |
| **Docker** | NAS, Rechner mit Docker, kein systemd | `FILMS=/srv/filme docker compose -f compose.example.yml up -d` |

## 1. Mit install.sh

```bash
curl -fsSL https://github.com/cinevia-app/cinevia/releases/latest/download/install.sh | sudo bash
```

Wer Skripte nicht ungesehen ausfuehrt: erst laden, lesen, dann starten (`curl -fsSLO .../install.sh`,
`less install.sh`, `sudo bash install.sh`). Aus einem entpackten Archiv: `sudo ./install.sh`.

Das Skript

1. prueft das System (Linux mit systemd, 64 Bit, Platz, Werkzeuge) und bricht mit einem klaren Satz ab, wenn etwas
   fehlt;
2. laedt das Archiv fuer diesen Rechner und prueft es gegen `SHA256SUMS`;
3. fragt nach dem Ordner mit den Filmen (leer lassen geht: angesteckte Platten haengt es unter `/srv/cinevia/<Name>`
   ein, die Ordner waehlst du dann im Browser);
4. richtet den Systemnutzer `cinevia` und den gehaerteten Dienst `cinevia-server` ein (mit `ffmpeg` auch
   den Dienst des Umwandlers), Konfiguration in `/etc/cinevia`, Daten in `/var/lib/cinevia`, taegliche Sicherung auf die
   Platte;
5. zeigt die Adresse fuer den Browser und wartet bis zu fuenf Minuten auf das erste Geraet: oeffnest du die
   Cinevia-App und waehlst den Server, erscheint hier der **Kopplungscode**, den du am Geraet eingibst.

Nuetzliche Optionen: `--source /srv/filme` (ohne Rueckfrage), `--non-interactive` (fuer Ansible und Co.), `--port 8443`,
`--without-converter`, `--without-disks`, `--dry-run` (nur zeigen). Alles: `sudo ./install.sh --help`. Die deutschen
Optionsnamen aus 1.x gelten weiter.

## 2. Mit dem Debian-Paket

```bash
sudo apt install ./cinevia_<version>_arm64.deb
```

Das Paket legt das Archiv unter `/usr/lib/cinevia` ab und ruft dasselbe `install-server.sh` wie install.sh (bei einem
neueren Paket `update.sh`, mit Rueckfall auf die vorige Fassung, wenn die neue nicht antwortet). Es haengt
keine Platten ein und fragt nichts; die Ordner waehlst du im Browser. `sudo apt remove cinevia` entfernt Dienste und
Programme, Daten bleiben; `sudo apt purge cinevia` entfernt auch Konfiguration, Katalog, Zugaenge und die
Dienstnutzer. Die Filme bleiben immer unberuehrt.

## 3. Mit Docker

```bash
FILMS=/srv/filme docker compose -f compose.example.yml up -d
docker compose -f compose.example.yml logs -f
```

`compose.example.yml` nimmt das fertige Image `ghcr.io/cinevia-app/cinevia-server` (arm64 und amd64). Daten im
Volume `cinevia_data` (im Container `/data`), Filme nur lesend unter `/films`. Damit die App den Server von selbst findet (Bonjour), braucht
der Container `network_mode: host` (nur Linux); sonst gibst du in der App die Adresse ein. Selbst bauen:
`docker compose up -d` mit `docker-compose.yml` im Quellbaum. Mehr: [operations.md](operations.md), Abschnitt Docker.

## Danach: einrichten und koppeln

1. Im Browser eines Rechners oder Telefons im selben Netz `https://<rechner>.local:8443/web/` oeffnen (findet er den
   Namen nicht, die Zahlenadresse, die install.sh zeigt). Die Zertifikatswarnung einmal bestaetigen: der Server hat
   sein Zertifikat selbst erzeugt; die App prueft seinen Schluessel beim Koppeln.
2. Zugang anlegen, Ordner mit den Filmen waehlen. Der Katalog fuellt sich im Hintergrund.
3. Cinevia-App auf Apple TV, iPhone, iPad oder Mac oeffnen, den Server waehlen, "Koppeln" antippen und den Code
   eingeben. Wo der Code steht: naechster Abschnitt.

## Geraet koppeln

Die App fragt nach einem sechsstelligen Code. Den zeigt der Server, nicht die App, und zwar fuenf Minuten lang mit dem
Namen des Geraets ("Wohnzimmer", "iPhone"). Drei Wege dorthin:

1. **Im Browser:** `https://<rechner>.local:8443/web/#/pairing` (der Knopf "Server-Seite oeffnen" in der App fuehrt
   dorthin). Der Code steht gross da, dazu "Freigeben": dann koppelt sich eine neuere App selbst. Die Seite zeigt Codes
   nur einem Browser mit Verwaltungsrecht, etwa dem, mit dem du den Server eingerichtet hast. Ist dieser Browser noch
   nicht angemeldet: am Server `sudo cinevia-server web-link` eingeben und den Link (15 Minuten, einmal) im Browser
   oeffnen.
2. **Am Server im Terminal:** `sudo cinevia-server pairing show` zeigt Geraet, Code und Restzeit
   (`sudo cinevia-server pairing show --wait` wartet, bis sich ein Geraet meldet). Freigeben statt eintippen:
   `sudo cinevia-server pairing confirm 381204`.
3. **Per KI (MCP):** das Werkzeug `pending_pairings` nennt Code und Geraet. Es ist ab Werk aus, weil der Code zum
   Koppeln reicht; einschalten mit `"mcpPairing": true` in `/etc/cinevia/configuration.json` und
   `sudo systemctl restart cinevia-server`.

Ein Geraet, das du nicht kennst? Nichts tun, die Anfrage verfaellt nach fuenf Minuten. Wartet eine Kopplung, nennt sie
auch `sudo cinevia-server diagnose` (ohne Code).

## Aktualisieren

Der Server prueft selbst auf neue Fassungen und spielt sie nach Bestaetigung im Browser ein (signiert, mit
Rueckfall). Von Hand: neues Archiv entpacken und `sudo ./update.sh`, oder das neuere .deb installieren.
Von 1.x auf 2.0 benennt das Update auch die installierten Dateien auf ihre englischen Namen um
([operations.md](operations.md), Abschnitt 3); vorher ist nichts zu tun. Docker: der Datenpfad im Container heisst jetzt
`/data`, die Variable `FILME` jetzt `FILMS`; ein vorhandenes Volume bleibt mit `DATA_VOLUME=cinevia_daten`.

### Von Filmhort auf Cinevia

Bis Dezember 2026 hiess der Server Filmhort (`filmhort-server`, `/var/lib/filmhort`). Ein solcher Server kann sich
**nicht** selbst auf Cinevia aktualisieren; einmal von Hand genuegt: `install.sh` oder das .deb. Dabei

- stoppt der alte Dienst, der Nutzer `filmhort` heisst danach `cinevia` (gleiche Kennung, die Rechte auf den Platten
  passen weiter);
- ziehen `/var/lib/filmhort`, `/var/lib/filmhort-umwandler` und `/etc/filmhort` an die neuen Orte (am alten Ort bleibt
  ein Link), eigene Drop-ins (heute `sources.conf`, `backup.conf`) wandern mit;
- bleiben Zugaenge, Kopplungen, Wiedergabestaende und das Zertifikat: gekoppelte Geraete merken nichts. Die App findet
  den Server unter dem neuen und dem alten Bonjour-Namen (`_cinevia._tcp`, `_filmhort._tcp`);
- bleiben Platten unter `/srv/filmhort/<Name>` und Sicherungen in `.filmhort-sicherung`, wo sie sind.

Docker: Projekt und Volume hiessen `filmhort`; den Stand weiter nutzen mit `DATA_VOLUME=filmhort_daten`.
Ein Handstart mit Standardordner (`~/.filmhort`) zieht beim ersten Start von selbst nach `~/.cinevia`.

## Deinstallieren

`sudo ./install.sh --uninstall` aus dem Archiv (Daten bleiben; mit `--delete-data` auch Konfiguration,
Katalog, Zugaenge und die Nutzer), beim Paket `sudo apt remove cinevia` bzw. `purge`.

## Hilfe per MCP (fuer dich und deine KI)

Cinevia bringt einen MCP-Server mit (`https://<rechner>:8443/mcp`, [protocol/mcp.md](../protocol/mcp.md)). Wer eine
KI anbindet (Claude, Codex, Copilot ...), bekommt Hilfe bei Einrichtung, Betrieb und Fehlern:

```bash
claude mcp add --transport http cinevia https://<rechner>:8443/mcp --header "Authorization: Bearer <token>"
```

Das Token legst du am Rechner an (`control` zum Starten von Filmen, `maintain` fuer Zuordnungen und Auftraege, `manage` fuer die Werkzeuge unten):
`sudo -u cinevia cinevia-server token create --data /var/lib/cinevia --name KI --permissions read,control,maintain,manage`.

- **Einstieg:** Werkzeug **`status`** (Ueberblick und naechste Schritte, Recht `read`), Prompts
  **`cinevia_introduction`** und **`cinevia_troubleshooting`** (im Client waehlbar, in Claude Code als
  `/mcp__cinevia__cinevia_introduction`), Werkzeug **`help`** mit Anleitungen von der
  Installation ueber das Koppeln bis zum Schauen unterwegs und zum Sichern von Discs (auch als Ressourcen `cinevia://help/{topic}`). Mehr: [mcp-getting-started.md](mcp-getting-started.md).
- **`list_devices`, `start_playback`, `control_playback`**: was wo laeuft, Filme starten und steuern; die App muss offen sein.
- **`diagnose`**: System, Dienst, Ordner und Rechte, Netz und Bonjour, Speicher, letzte Warnungen im Log, mit einer
  Einschaetzung je Punkt und dem naechsten Schritt. Ohne Geheimnisse (keine Tokens, Schluessel, Kopplungscodes).
- **`create_report`**: ein fertiger Fehlerbericht als Text fuer ein GitHub-Issue (Version, System, Befund der
  Diagnose, Log-Auszug), ohne Tokens, ohne Namen in Pfaden, Rechnernamen und Adressen gekuerzt. Vor dem Absenden
  lesen.
- **`pending_pairings`**: Geraete, die sich gerade koppeln wollen, mit Code ("Zeig mir die wartende Kopplung").
  Ab Werk aus (Abschnitt "Geraet koppeln").

Laeuft der Dienst nicht (dann antwortet auch MCP nicht), dasselbe am Rechner: `sudo cinevia-server diagnose` bzw.
`sudo cinevia-server diagnose --report`.

## Wenn etwas nicht geht

| Zeichen | Ursache und Abhilfe |
|---|---|
| install.sh: "Architektur armv7l wird nicht unterstuetzt" | 32-Bit-System auf dem Pi: Raspberry Pi OS **64-Bit** neu aufspielen. |
| Browser findet `<rechner>.local` nicht | Zahlenadresse nehmen (install.sh zeigt sie, sonst `hostname -I`). |
| Titelliste bleibt leer | Ordner fuer `cinevia` nicht lesbar: `sudo cinevia-server diagnose` nennt ihn; Platte unter `/srv` einhaengen oder Rechte geben ([operations.md](operations.md), Platten). |
| App findet den Server nicht | Gleiches Netz? Bonjour im Container nur mit `network_mode: host`; sonst Adresse in der App eingeben. |
| Dienst startet nicht | `journalctl -u cinevia-server -n 50`, `sudo cinevia-server diagnose`. |

Fehler melden: <https://github.com/cinevia-app/cinevia/issues> mit der Ausgabe von `create_report` (bzw.
`cinevia-server diagnose --report`).
