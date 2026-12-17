#!/usr/bin/env python3
"""Erzeugt Querformat-Hintergruende (PNG 1280x720) fuer den Demo-Katalog des Beispielservers:
<ordner>/hintergrund/<titel-id>.png, geliefert unter GET /titel/{id}/bilder/hintergrund.

    python3 scripts/demo-hintergrund.py /pfad/zum/demo tit-2001 tit-2002

Nur Standardbibliothek. Die Bilder sind frei erfunden (Farbverlauf mit Horizont und Lichtpunkten,
Farben aus der Titel-ID), damit Store-Bilder keine fremden Werke zeigen.
"""
import hashlib, os, struct, sys, zlib

B, H = 1280, 720

def png(pfad, zeilen):
    def teil(art, daten):
        return struct.pack(">I", len(daten)) + art + daten + struct.pack(">I", zlib.crc32(art + daten) & 0xFFFFFFFF)
    roh = b"".join(b"\x00" + z for z in zeilen)
    with open(pfad, "wb") as f:
        f.write(b"\x89PNG\r\n\x1a\n" + teil(b"IHDR", struct.pack(">IIBBBBB", B, H, 8, 2, 0, 0, 0))
                + teil(b"IDAT", zlib.compress(roh, 9)) + teil(b"IEND", b""))

def bild(titel_id):
    h = hashlib.sha256(titel_id.encode()).digest()
    oben = (h[0] // 3, h[1] // 3, 60 + h[2] // 2)          # Himmel dunkel
    unten = (120 + h[3] // 2, 60 + h[4] // 3, h[5] // 4)    # Horizont warm
    horizont = int(H * (0.55 + h[6] / 255 * 0.2))
    lichter = {(h[7 + i] * 5 % B, h[12 + i] * 2 % horizont) for i in range(5)}
    zeilen = []
    for y in range(H):
        t = min(y / horizont, 1.0)
        farbe = [int(o + (u - o) * t) for o, u in zip(oben, unten)]
        if y > horizont:
            farbe = [int(c * 0.35) for c in farbe]          # Land
        zeile = bytearray(bytes(farbe) * B)
        for (lx, ly) in lichter:
            d = abs(y - ly)
            if d < 6:
                for x in range(max(0, lx - 6 + d), min(B, lx + 6 - d)):
                    zeile[3 * x:3 * x + 3] = b"\xf0\xe8\xc8"
        zeilen.append(bytes(zeile))
    return zeilen

if __name__ == "__main__":
    if len(sys.argv) < 3:
        sys.exit(__doc__)
    ziel = os.path.join(sys.argv[1], "hintergrund")
    os.makedirs(ziel, exist_ok=True)
    for t in sys.argv[2:]:
        png(os.path.join(ziel, t + ".png"), bild(t))
        print(os.path.join(ziel, t + ".png"))
