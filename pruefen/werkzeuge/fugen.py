#!/usr/bin/env python3
"""Fugen einer umgewandelten Datei pruefen (video_umwandeln, docs/umwandler.md 9).

    python3 -I fugen.py ERGEBNIS.mkv [--abschnitt 300]

Liest mit ffprobe die Zeitstempel aller Pakete der ersten Video- und Tonspur und meldet:
- Bilder: Anzahl, Abstaende, die nicht der Bilddauer entsprechen (Luecken, Doppel);
- Ton: Abstaende, die nicht der Rahmendauer entsprechen, doppelte Zeitstempel;
- dann ffmpeg-Dekodierung (Bild und erste Tonspur) ohne Ausgabe: jede Warnung oder Fehlermeldung.
Mit --abschnitt nur Pakete im Umkreis von 3 s um jede Abschnittsgrenze (schneller bei langen Filmen).
Ende mit Status 1, wenn etwas auffaellt.
"""
import json
import subprocess
import sys


def pakete(datei, spur):
    a = ["ffprobe", "-v", "error", "-select_streams", spur, "-show_entries", "packet=pts_time,duration_time",
         "-of", "json", datei]
    d = json.loads(subprocess.run(a, capture_output=True, check=True, text=True).stdout)
    r = []
    for p in d.get("packets", []):
        if "pts_time" in p:
            r.append((float(p["pts_time"]), float(p.get("duration_time") or 0)))
    return sorted(r)


def luecken(liste, name, bereich):
    if not liste:
        return [f"{name}: keine Pakete"]
    schritt = sorted(d for _, d in liste if d > 0)
    schritt = schritt[len(schritt) // 2] if schritt else 0
    meldungen = []
    for (t0, _), (t1, _) in zip(liste, liste[1:]):
        if bereich and not bereich(t0):
            continue
        d = t1 - t0
        if abs(d - schritt) > 0.002:
            art = "doppelt" if d < 0.0005 else ("Luecke" if d > schritt else "zu dicht")
            meldungen.append(f"{name}: {art} bei {t0:.3f} -> {t1:.3f} ({d * 1000:.1f} ms statt {schritt * 1000:.1f})")
    return meldungen


def main():
    args = sys.argv[1:]
    if not args:
        print(__doc__)
        return 2
    datei = args[0]
    abschnitt = float(args[args.index("--abschnitt") + 1]) if "--abschnitt" in args else None
    bereich = None
    if abschnitt:
        bereich = lambda t: min(t % abschnitt, abschnitt - t % abschnitt) < 3   # noqa: E731

    bild, ton = pakete(datei, "v:0"), pakete(datei, "a:0")
    meldungen = luecken(bild, "Bild", bereich) + luecken(ton, "Ton", bereich)
    dauer = (bild[-1][0] + bild[-1][1] - bild[0][0]) if bild else 0
    print(f"{datei}: {len(bild)} Bilder, {dauer:.2f} s Bild, {len(ton)} Tonrahmen")
    e = subprocess.run(["ffmpeg", "-nostdin", "-hide_banner", "-v", "warning", "-i", datei, "-map", "0:v:0", "-map", "0:a:0",
                        "-f", "null", "-"], capture_output=True, text=True)
    meldungen += [f"ffmpeg: {z}" for z in e.stderr.splitlines() if z.strip()]
    for m in meldungen[:50]:
        print(m)
    if len(meldungen) > 50:
        print(f"... und {len(meldungen) - 50} weitere")
    print("keine Auffaelligkeiten" if not meldungen else f"{len(meldungen)} Auffaelligkeiten")
    return 1 if meldungen else 0


if __name__ == "__main__":
    sys.exit(main())
