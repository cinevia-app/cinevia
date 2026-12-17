#!/usr/bin/env python3
"""Schreibt protokoll/meldungen.md aus FilmhortProtokoll/Sources/FilmhortProtokoll/Meldung.swift."""
import pathlib, re, sys
wurzel = pathlib.Path(__file__).resolve().parents[2]
quelle = (wurzel / "FilmhortProtokoll/Sources/FilmhortProtokoll/Meldung.swift").read_text()
teil = quelle[quelle.index("public static let deutsch"):quelle.index("    ]\n", quelle.index("public static let deutsch"))]
z = ["# Meldungscodes", "",
     "Texte, die der Server erzeugt, tragen neben dem deutschen Text einen stabilen Code und, wenn der",
     "Text Werte enthaelt, die Werte als Objekt: `detail` mit `detail_code` und `detail_werte` (Fehler),",
     "`text` mit `text_code` und `text_werte` (Gruende und Vorschlag im Aushandeln), `grund` mit",
     "`grund_code` und `grund_werte` (Pruefliste, gleiche Filme), `wert` mit `wert_code` und `wert_werte`",
     "(Belege, deren Wert ein Text des Servers ist), `meldung` mit `meldung_code` und `meldung_werte`",
     "(Auftraege: Meldungen des Servers und Codes, die der Umwandler mit `PUT /auftraege/{id}/fortschritt`",
     "schickt) und `felder[].meldung_code`.", "",
     "Regeln fuer Clients: nach dem Code uebersetzen und `{name}` durch den Wert ersetzen (Listen mit",
     "\", \" verbinden); ein unbekannter Code heisst: den deutschen Text zeigen. Codes behalten ihre",
     "Bedeutung, neue kommen hinzu. Ist bei einem Fehler `detail_code` gleich `code`, gibt es (noch)",
     "keine feinere Meldung. In `grund_werte` der Pruefliste steht zusaetzlich `vertrauen` (Prozent),",
     "das der deutsche Text als \", Vertrauen n %\" anhaengt. Ein `hinweis` einer Faehigkeitsregel steht",
     "nur in `text` (in Klammern), nicht in den Werten. Zahlen stehen in den Werten als JSON-Zahl; der",
     "deutsche Text schreibt Kommazahlen mit Komma (`12,5 GB`), Clients formatieren nach ihrer Sprache.", "",
     "Teilmeldungen: Steht in den Werten neben `name` auch `name_code` (und `name_werte`), ist der Wert",
     "selbst eine Meldung; Clients uebersetzen sie zuerst und setzen ihren Text fuer `{name}` ein. So",
     "traegt `feld_ungueltig` den Grund als `meldung` mit `meldung_code` (z. B. `bereich` mit `von`, `bis`).",
     "Werte namens `grund` in `poster_nicht_abrufbar`, `kopf_nicht_lesbar`, `datei_nicht_lesbar_grund`",
     "und `ergebnis_nicht_geschrieben` sind Fehlertexte des Systems und bleiben unuebersetzt.", "",
     "Diese Seite schreibt `FilmhortProtokoll/scripts/meldungen.py` aus `Meldung.swift`.", ""]
for zeile in teil.splitlines():
    k = re.match(r'\s*// (.*)', zeile)
    if k:
        z += ["", f"## {k.group(1)}", "", "| Code | Deutsch | Werte |", "|---|---|---|"]
        continue
    m = re.match(r'\s*"([a-z_]+)": "(.*)",\s*$', zeile)
    if m:
        werte = ", ".join(f"`{w}`" for w in dict.fromkeys(re.findall(r"\{([a-z_]+)\}", m.group(2))))
        text = m.group(2).replace("\\'", "'").replace("|", "\\|")
        z.append(f"| `{m.group(1)}` | {text} | {werte} |")
(wurzel / "protokoll/meldungen.md").write_text("\n".join(z) + "\n")
print(sum(1 for x in z if x.startswith("| `")), "Codes")
