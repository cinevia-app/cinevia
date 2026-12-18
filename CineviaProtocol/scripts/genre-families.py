#!/usr/bin/env python3
"""Writes protocol/genre-families.md from CineviaProtocol/Sources/CineviaProtocol/GenreFamilies.swift.

    python3 CineviaProtocol/scripts/genre-families.py           # write
    python3 CineviaProtocol/scripts/genre-families.py --check   # exit 1 if the page is out of date
"""
import pathlib, re, sys
root = pathlib.Path(__file__).resolve().parents[2]
source = (root / "CineviaProtocol/Sources/CineviaProtocol/GenreFamilies.swift").read_text()
MARK = re.compile(r"\s*// language-check: german-data\s*$")
other = re.search(r'static let miscellaneous = "([a-z-]+)"', source).group(1)
families = re.findall(r'Family\(id: "?([a-z-]+)"?, de: "([^"]+)", en: "([^"]+)"\)', source)
families = [((other if i == "miscellaneous" else i), de, en) for i, de, en in families]
name = {i: en for i, _, en in families}
table = [(q, f, MARK.sub("", c)) for q, f, c in re.findall(r'"(Q\d+)": \[([^\]]*)\], // (.*)', source)]
words = re.findall(r'\("([^"]+)", \[([^\]]*)\]\)', source[source.index("public static let words"):])
def items(s): return [x.strip().strip('"') for x in s.split(",") if x.strip()]

z = ["# Genre families", "",
     "Wikidata has fine-grained genres (P136), separate for movies and series, some without a German",
     "label. The server groups them into families for `GET /genres`, the `genre=` filter and the summary in",
     "`GET /titles`; the family names are listed here in de and en, so always in",
     f"the requested language. A genre without a family is listed under `{other}` with its name from",
     "Wikidata. Families follow the TMDB genre list (without \"TV Movie\").", "",
     "Matching: first the table (Q-ID, also empty for \"deliberately other\"), otherwise the word rules",
     "on the names in de and en (substring, lower case). A genre can belong to several",
     "families. New genres: add a line to `GenreFamilies.match`, then run this script.", "",
     "`CineviaProtocol/scripts/genre-families.py` writes this page from `GenreFamilies.swift`.", "",
     "## Families", "", "| id | de | en |", "|---|---|---|"]
z += [f"| `{i}` | {de} | {en} |" for i, de, en in families]
z += ["", f"## Table ({len(table)} genres)", "", "| Q-ID | Genre (Wikidata, de) | Families |", "|---|---|---|"]
for q, f, comment in sorted(table, key=lambda t: (items(t[1])[:1] or ["~"], t[2].lower())):
    fam = ", ".join(name[x] for x in items(f)) or name.get(other, "Other")
    z.append(f"| [{q}](https://www.wikidata.org/wiki/{q}) | {comment} | {fam} |")
z += ["", "## Word rules", "", "| Substring | Families |", "|---|---|"]
z += [f"| `{w}` | {', '.join(name[x] for x in items(f))} |" for w, f in words]
text = "\n".join(z) + "\n"
target = root / "protocol/genre-families.md"
if "--check" in sys.argv[1:]:
    old = target.read_text() if target.exists() else ""
    if old != text:
        print("protocol/genre-families.md is out of date: python3 CineviaProtocol/scripts/genre-families.py"); sys.exit(1)
    print("protocol/genre-families.md is current")
else:
    target.write_text(text)
    print(f"{len(families)} families, {len(table)} genres, {len(words)} word rules -> {target}")
