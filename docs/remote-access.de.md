# Unterwegs schauen

English: [remote-access.md](remote-access.md).

Deine Mediathek bleibt zu Hause. Die App verbindet sich direkt mit deinem Server; kein Film, kein Titel und kein Zugang läuft über einen
fremden Dienst. Du brauchst: einen Server ab Version 2.2.0, Zugang zu deinem Router und etwa zehn Minuten.

## 1. Einschalten

Im Browser unter `https://<server>:8443/web/`, „Koppeln“, Abschnitt „Zugriff aus dem Internet“, **Einschalten**. Der Server öffnet sofort einen eigenen Port,
meist 48443; ein Neustart ist nicht nötig. Über diesen Port kann man nur schauen; Einrichtung, Verwaltung und Kopplung gibt es dort nicht. Die Seite führt
danach durch die nächsten Schritte.

Mit Docker gehört zusätzlich `"48443:48443"` unter `ports`, außer der Container benutzt das Netz des Rechners (`network_mode: host`).

## 2. Port im Router freigeben

Leite **TCP 48443** an den Rechner weiter, auf dem Cinevia läuft, Port 48443. **Gib nie den normalen Port frei (`port`, meist 8443)** und richte
nie einen „Exposed Host“ oder eine DMZ ein. Gib dem Rechner vorher eine feste Adresse im Heimnetz (oft „immer die gleiche IPv4-Adresse zuweisen“).

| Router | Wo |
|---|---|
| FRITZ!Box | `http://fritz.box` ▸ Internet ▸ Freigaben ▸ Portfreigaben ▸ Gerät für Freigaben hinzufügen ▸ Rechner wählen ▸ Neue Freigabe ▸ Portfreigabe, TCP, Port 48443 bis 48443, außen derselbe Port |
| Telekom Speedport Smart 4 | `http://speedport.ip` ▸ Internet ▸ Portfreischaltung ▸ Port-Umleitung und Port-Weiterleitung: Name, Gerät, öffentlicher Port 48443 auf 48443, Speichern |
| UniFi | Settings ▸ Policy Engine ▸ Port Forwarding (Network 9.4; in Version 10 Settings ▸ Policy Table ▸ Create New Policy ▸ Port Forwarding): externer Port 48443, Adresse und Port des Rechners, TCP |
| Andere | Suche nach „Portfreigabe“, „Portweiterleitung“, „Port-Mapping“, „Virtueller Server“ oder „NAT“ |

Die Namen unterscheiden sich je nach Version.

## 3. Testen

Im selben Abschnitt **Zugriff testen**. Ein Dienst außerhalb deines Hauses, `reach.juergenkoller.software` vom Hersteller von Cinevia,
versucht genau diese eine Verbindung, und nur wenn du den Knopf drückst. Er erfährt die IP-Adresse deines Anschlusses, die Portnummer und den öffentlichen Schlüssel deines Servers;
sonst nichts, und er zeichnet nichts auf.

| Ergebnis | Was tun |
|---|---|
| Erreichbar | Weiter mit Schritt 5 |
| Router lässt durch, Adresse fehlt oder ist falsch | Schritt 4 |
| Etwas anderes antwortet | Die Freigabe zeigt auf ein anderes Gerät oder einen anderen Port |
| Nichts kommt durch | Schritt 2 prüfen; stimmt er, siehe „Wenn keine Freigabe möglich ist“ |
| Testdienst antwortet nicht | Sagt nichts über deinen Zugriff, später noch einmal. Von Hand: am Handy mit ausgeschaltetem WLAN `https://<deine Adresse>:48443/` öffnen. Eine Zertifikatswarnung bedeutet, dass die Verbindung durchkommt |

Der Test prüft IPv4. Du kannst den Dienst selbst betreiben (`services/reach-check`) und als `"awayCheck"` in `configuration.json` eintragen. `"awayCheck": ""`
schaltet den Test ab; die Seite beschreibt ihn dann von Hand.

## 4. Adresse eintragen

Die Adresse der meisten Anschlüsse ändert sich ab und zu. Ein DynDNS-Name bleibt gleich; viele Router bringen einen mit (FRITZ!Box: MyFRITZ!)
oder arbeiten mit einem Anbieter deiner Wahl.

Trage den Namen im selben Abschnitt ein und speichere. Benutzt der Router außen einen anderen Port, hänge ihn an: `name.deines-routers.example:443`.
Danach noch einmal testen.

Wer will, setzt in `/etc/cinevia/configuration.json` `"awayMbits"` auf etwa 80 % seines Uploads in Mbit/s (danach Neustart), damit ein Film nicht das ganze Haus ausbremst.

## 5. Einladen

„Koppeln“ ▸ „Gerät für unterwegs einladen“. Schicke den Link nur der Person, für die er ist: Wer ihn zuerst einlöst, kommt hinein.
„Zugang beenden“ wirkt sofort, auch bei einem laufenden Film.

| Empfänger | So geht es |
|---|---|
| iPhone, iPad | Link antippen, „Verbinden“ |
| Mac | Link öffnen, „In Cinevia öffnen“, „Verbinden“ |
| Apple TV mit einem iPhone im selben WLAN | Einladung am iPhone in Cinevia öffnen, „Apple TV einrichten“, den QR-Code auf dem Fernseher scannen |
| Apple TV ohne App auf dem Handy | Link am Handy oder Rechner öffnen und den Code von dort eintippen (20 Zeichen, gilt so lange wie der Link) |

Den kurzen Code (16 Zeichen, zehn Minuten) kannst du am Telefon vorlesen.

**Vom Apple TV aus einladen:** Hake unter „Meine Geräte“ einmal „Darf einladen“ an. Danach zeigt das Apple TV unter Einstellungen ▸ „Jemanden einladen“ einen
QR-Code. Mit dem Handy scannen und den Link über Nachrichten, Mail oder AirDrop teilen. Eine solche Einladung gilt einen Tag.

**Erst nach deiner Freigabe:** Mit „Neue Geräte warten auf meine Freigabe“ kann ein neues Gerät erst schauen, wenn du es in der Web-Oberfläche freigibst.
Das schützt auch, wenn ein Link in falsche Hände gerät. Eine Mitteilung bekommst du nicht.

## 6. Eigene Geräte

Hake unter „Meine Geräte“ „Auch unterwegs“ an und öffne Cinevia auf dem Gerät einmal zu Hause. Mehr ist nicht nötig: Es holt sich den Zugang selbst und wechselt
unterwegs von allein.

## Wenn keine Freigabe möglich ist

- **Der Anbieter teilt die Adresse auf mehrere Kunden auf (DS-Lite, CGNAT).** Anzeichen: Der Router zeigt einen DS-Lite-Tunnel oder eine andere
  Internetadresse als der Test. Dann hilft keine IPv4-Freigabe. Frage den Anbieter nach einer öffentlichen IPv4-Adresse oder „Dual Stack“; manche
  schalten das auf Nachfrage frei, manche nur in bestimmten Tarifen.
- **IPv6** geht ohne IPv4, wenn beide Seiten es haben: im Router den Port für die IPv6-Adresse des Rechners freigeben und einen Namen eintragen,
  der dorthin führt. Es gibt dann nur den Link, keinen Code, und der Test prüft es nicht.
- **Router hinter Router:** Der äußere muss an den inneren weiterleiten oder als Modem laufen (Bridge-Modus).
- **VPN** (zum Beispiel WireGuard, in vielen Routern eingebaut): Geräte sind dann im Heimnetz, die Schritte 1 bis 5 entfallen.

## Wie gut wird das Bild?

Dein **Upload** entscheidet. Eine übliche Blu-ray braucht 20 bis 35 Mbit/s, 4K-Discs oft mehr als 60. Mobil verbraucht eine Blu-ray rund 12 GB je
Stunde.

## Ausschalten

Im selben Abschnitt **Ausschalten** und die Freigabe im Router löschen. Laufende Filme unterwegs enden sofort. Eingeladene Geräte bleiben eingerichtet und
funktionieren nach dem Einschalten wieder; „Zugang beenden“ entfernt sie ganz. Nach dem Wiederherstellen einer Sicherung auf einem neuen Rechner bleibt der
Zugriff aus, bis du ihn dort einschaltest. Sicherheit im Detail: [SECURITY.md](../SECURITY.md) (englisch).
