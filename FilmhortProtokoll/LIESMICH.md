# FilmhortProtokoll

Codable-Typen zum Mediathek-Protokoll: alle Schemas aus `../protokoll/openapi.yaml` und die Ein- und
Ausgaben der MCP-Werkzeuge aus `../protokoll/mcp.md` (`Werkzeugdaten`). Keine Fremdpakete. Unter
Linux nur `FoundationEssentials` (ohne ICU), wie der Server; ein statisches musl-Programm, das das
Paket benutzt, ist gestrippt 11 MB gross.

Server, App und `FilmhortMCP` binden das Paket ein:

```swift
.package(path: "../FilmhortProtokoll")   // bzw. die Repo-URL
.product(name: "FilmhortProtokoll", package: "FilmhortProtokoll")
```

## Version

Das Paket traegt die Version des Repositorys (1.0.0, `Sources/filmhort-server/Version.swift`; den Tag
`v1.0.0` setzt der Owner). Es liegt als Unterordner im Repo und wird per Pfad eingebunden (siehe oben),
daher gibt es keine eigene Nummer im Paket. Die Protokollversion steht getrennt davon in
`Protokoll.version` (`1.0.0-rc.1`).

## Regeln

| Punkt | So |
|---|---|
| Feldnamen | Swift in camelCase (`titelId`), auf dem Draht wie in der Beschreibung (`titel_id`), festgelegt in den `CodingKeys`. Mit `Protokoll.encoder`/`Protokoll.decoder` oder einfachen Codern arbeiten, ohne `keyDecodingStrategy`. |
| Aufzaehlungen | Offene Structs (`OffeneAufzaehlung`): bekannte Werte als Konstanten (`.bestaetigt`), unbekannte bleiben erhalten (`istBekannt == false`). So brechen neue Werte innerhalb von v1 keinen Client (konformitaet.md G2). |
| Fehlende Werte | Optionale Felder werden weggelassen; beim Lesen sind fehlend und `null` gleich. Ausnahme `IdentitaetAenderung`: `Aenderbar<T>` unterscheidet `.unveraendert` (fehlt), `.loeschen` (`null`) und `.setzen(wert)`. |
| Zeitpunkte | `Zeitpunkt` ist Text (RFC 3339), damit Nachkommastellen und Schreibweise unveraendert durchlaufen. |
| Faehigkeitsregeln | `Faehigkeiten.wirksam(fuer: Angebotsmerkmale(...))` wendet die Regeln auf ein Angebot an und gibt die wirksamen Listen und die Nummern der Regeln zurueck; `grund(_:_:regel:)` baut den `Grund` mit `regel` und Hinweis. Server und Beispielkatalog werten damit gleich aus. |
| Freie Inhalte | `JSONWert` (z. B. `Beleg.wert`, `Ereignis.daten`, `AuftragAnlage.parameter`). Unbekannte Felder von `Fehler` stehen in `weitere`. |

## Tests

```bash
swift test
ruby scripts/beispiele.rb   # nach jeder Aenderung an openapi.yaml, schreibt Tests/.../Beispiele.json
```

- Jedes Beispiel aus openapi.yaml (87) wird dekodiert und wieder kodiert und muss gleich bleiben
  (Zahlen nach Wert: `12.0` gleich `12`).
- Jedes Schema hat einen Swift-Typ, jedes Objekt dieselben Felder wie die Beschreibung, jede
  Aufzaehlung dieselben Werte.
- `RegelTests`: Auswertung von `Faehigkeiten.regeln` (`wirksam(fuer:)`), Schnittmenge der Listen,
  kleinste Bitrate, Breite oder Hoehe fuer `ab_aufloesung`, unbekannte Felder in `wenn` und `nur`.
- Der Test merkt ueber die SHA-256 von openapi.yaml, wenn das Skript nicht neu gelaufen ist.

Linux (Static Linux SDK, swift.org-Toolchain 6.4.2):

```bash
TOOLCHAINS=swift swift build --swift-sdk aarch64-swift-linux-musl --scratch-path .build/linux
```
