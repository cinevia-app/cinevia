#!/usr/bin/env python3
"""Schreibt protokoll/genre-familien.md aus FilmhortProtokoll/Sources/FilmhortProtokoll/GenreFamilien.swift.

    python3 FilmhortProtokoll/scripts/genre-familien.py            # schreiben
    python3 FilmhortProtokoll/scripts/genre-familien.py --pruefen  # Exit 1, wenn die Seite veraltet ist
"""
import pathlib, re, sys
wurzel = pathlib.Path(__file__).resolve().parents[2]
quelle = (wurzel / "FilmhortProtokoll/Sources/FilmhortProtokoll/GenreFamilien.swift").read_text()
familien = re.findall(r'Familie\(id: "?([a-z-]+|sonstiges)"?, de: "([^"]+)", en: "([^"]+)"\)', quelle)
familien = [(("sonstiges" if i == "sonstiges" else i), de, en) for i, de, en in familien]
name = {i: de for i, de, _ in familien}
tabelle = re.findall(r'"(Q\d+)": \[([^\]]*)\], // (.*)', quelle)
woerter = re.findall(r'\("([^"]+)", \[([^\]]*)\]\)', quelle[quelle.index("public static let woerter"):])
def liste(s): return [x.strip().strip('"') for x in s.split(",") if x.strip()]

z = ["# Genre-Familien", "",
     "Wikidata fuehrt feine, nach Film und Serie getrennte Genres (P136), teils ohne deutsche",
     "Bezeichnung. Der Server fasst sie fuer `GET /genres`, den Filter `genre=` und die Kurzfassung in",
     "`GET /titel` zu Familien zusammen; die Namen der Familien stehen hier in de und en, also immer in",
     "der angefragten Sprache. Ein Genre ohne Familie steht unter `sonstiges` mit seinem Namen aus",
     "Wikidata. Familien nach der Genre-Liste von TMDB (ohne \"TV-Film\").", "",
     "Zuordnung: zuerst die Tabelle (Q-ID, auch leer fuer \"bewusst Sonstiges\"), sonst die Wortregeln",
     "auf den Namen in de und en (Teilwort, klein geschrieben). Ein Genre kann zu mehreren Familien",
     "gehoeren. Neue Genres: Zeile in `GenreFamilien.zuordnung` ergaenzen, dann dieses Skript.", "",
     "Diese Seite schreibt `FilmhortProtokoll/scripts/genre-familien.py` aus `GenreFamilien.swift`.", "",
     "## Familien", "", "| id | de | en |", "|---|---|---|"]
z += [f"| `{i}` | {de} | {en} |" for i, de, en in familien]
z += ["", f"## Tabelle ({len(tabelle)} Genres)", "", "| Q-ID | Genre (Wikidata, de) | Familien |", "|---|---|---|"]
for q, f, kommentar in sorted(tabelle, key=lambda t: (liste(t[1])[:1] or ["~"], t[2].lower())):
    fam = ", ".join(name[x] for x in liste(f)) or "Sonstiges"
    z.append(f"| [{q}](https://www.wikidata.org/wiki/{q}) | {kommentar} | {fam} |")
z += ["", "## Wortregeln", "", "| Teilwort | Familien |", "|---|---|"]
z += [f"| `{w}` | {', '.join(name[x] for x in liste(f))} |" for w, f in woerter]
text = "\n".join(z) + "\n"
ziel = wurzel / "protokoll/genre-familien.md"
if "--pruefen" in sys.argv[1:]:
    alt = ziel.read_text() if ziel.exists() else ""
    if alt != text:
        print("protokoll/genre-familien.md ist veraltet: python3 FilmhortProtokoll/scripts/genre-familien.py"); sys.exit(1)
    print("protokoll/genre-familien.md aktuell")
else:
    ziel.write_text(text)
    print(f"{len(familien)} Familien, {len(tabelle)} Genres, {len(woerter)} Wortregeln -> {ziel}")
