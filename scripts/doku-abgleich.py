"""Doku-Abgleich (Server-Sitzung 23): jeder Pfad und jede Methode aus protokoll/openapi.yaml gegen die
Endpunkt-Tabelle in docs/server.md ("Endpunkte unter /api/v1") und umgekehrt.

    python3 -I scripts/doku-abgleich.py        # Exit 0 ohne Abweichung, sonst 1 mit Liste

Ohne YAML-Bibliothek: die Pfade stehen in openapi.yaml als Schluessel mit zwei Leerzeichen Einzug unter
`paths:`, die Methoden mit vier. Parameter heissen in beiden Quellen verschieden ({titel_id}, {id}); der
Abgleich setzt jeden Parameter gleich `{}`. Eine Tabellenzeile in server.md darf mehrere Pfade nennen
(`/quellen`, `/quellen/{id}`) und Methoden wie "GET, HEAD" oder "GET, PUT, DELETE".
"""
import os
import re
import sys

WURZEL = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
METHODEN = {"get", "put", "post", "delete", "patch", "head"}


def norm(p):
    return re.sub(r"\{[^}]*\}", "{}", p.rstrip("/") or "/")


def openapi():
    aus, pfad, in_paths = {}, None, False
    for z in open(os.path.join(WURZEL, "protokoll/openapi.yaml"), encoding="utf-8"):
        if z.startswith("paths:"):
            in_paths = True
            continue
        if in_paths and re.match(r"^\S", z):
            break
        if not in_paths:
            continue
        m = re.match(r"^  (/[^:]*):\s*$", z)
        if m:
            pfad = norm(m.group(1))
            aus.setdefault(pfad, set())
            continue
        m = re.match(r"^    ([a-z]+):", z)
        if m and pfad and m.group(1) in METHODEN:
            aus[pfad].add(m.group(1).upper())
    return aus


def server_md():
    aus = {}
    text = open(os.path.join(WURZEL, "docs/server.md"), encoding="utf-8").read()
    for z in text.splitlines():
        if not z.startswith("| `/"):
            continue
        spalten = [s.strip() for s in z.strip("|").split("|")]
        if len(spalten) < 2:
            continue
        methoden = {m.strip().upper() for m in re.split(r"[,/ ]+", spalten[1]) if m.strip().lower() in METHODEN}
        for p in re.findall(r"`(/[^`]*)`", spalten[0]):
            p = p.split("?")[0]
            aus.setdefault(norm(p), set()).update(methoden)
    return aus


def main():
    a, s = openapi(), server_md()
    fehler = []
    def beschrieben(q):
        return q in s or any(len(q.split("/")) == len(p.split("/"))
                             and all(x == y or x == "{}" for x, y in zip(q.split("/"), p.split("/"))) for p in s)
    for p in sorted(a):
        if not beschrieben(p):
            fehler.append("nur in openapi.yaml: %s %s" % (p, ",".join(sorted(a[p]))))
            continue
        if p not in s:
            continue
        for m in sorted(a[p] - s[p] - {"HEAD"}):
            fehler.append("Methode nur in openapi.yaml: %s %s" % (m, p))
        for m in sorted(s[p] - a[p] - {"HEAD"}):
            fehler.append("Methode nur in server.md: %s %s" % (m, p))
    # server.md nennt manche Parameter ausgeschrieben (`/titel/{id}/bilder/poster` zu `.../bilder/{art}`)
    for p in sorted(set(s) - set(a)):
        muster = [q for q in a if len(q.split("/")) == len(p.split("/"))
                  and all(x == y or x == "{}" for x, y in zip(q.split("/"), p.split("/")))]
        if muster:
            for q in muster:
                a_rest = s[p] - a[q] - {"HEAD"}
                if a_rest:
                    fehler.append("Methode nur in server.md: %s %s" % (",".join(sorted(a_rest)), p))
            continue
        fehler.append("nur in server.md: %s %s" % (p, ",".join(sorted(s[p]))))
    print("%d Pfade in openapi.yaml, %d in server.md, %d Abweichungen" % (len(a), len(s), len(fehler)))
    for f in fehler:
        print("  " + f)
    return 1 if fehler else 0


if __name__ == "__main__":
    sys.exit(main())
