#!/usr/bin/env python3
"""Schreibt Abschnitt 5 von protokoll/mcp.md (Werkzeuge im Einzelnen) aus tools/list des Beispielservers.

    cd FilmhortMCP
    swift run mcp-beispielserver --werkzeuge | python3 scripts/werkzeuge-nach-mcp-md.py ../protokoll/mcp.md
    ... --pruefen   # nur melden, ob mcp.md aktuell ist (Exit 1 sonst)
"""
import json
import sys

pfad = sys.argv[1]
nur_pruefen = "--pruefen" in sys.argv[2:]
werkzeuge = json.load(sys.stdin)["tools"]
md = open(pfad, encoding="utf-8").read()


def j(wert):
    return json.dumps(wert, indent=2, sort_keys=True, ensure_ascii=False)


teile = []
for t in werkzeuge:
    a = t.get("annotations", {})
    h = []
    if a.get("readOnlyHint"):
        h.append("nur lesend")
    if a.get("destructiveHint"):
        h.append("zerstoerend")
    if a.get("idempotentHint"):
        h.append("idempotent")
    if not a.get("readOnlyHint") and not a.get("idempotentHint"):
        h.insert(0, "aendernd")
    text = f"### `{t['name']}` ({t.get('title', t['name'])})\n\n{t['description']}\n\n"
    text += f"Hinweise: {', '.join(h)}.\nEingabe:\n\n```json\n{j(t['inputSchema'])}\n```\n"
    if "outputSchema" in t:
        text += f"Ausgabe (`structuredContent`):\n\n```json\n{j(t['outputSchema'])}\n```\n"
    teile.append(text + "\n")

start = md.index("### `" + werkzeuge[0]["name"] + "`")
ende = md.index("## 6. ")
neu = md[:start] + "".join(teile) + md[ende:]
if nur_pruefen:
    print("aktuell" if neu == md else "veraltet")
    sys.exit(0 if neu == md else 1)
open(pfad, "w", encoding="utf-8").write(neu)
