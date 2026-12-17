"""PGS-Untertitel als `.sup` fuer die Testmedien mit Bilduntertiteln (dvd-pal-untertitel, bdmv-untertitel).

Je Anzeige zwei Display Sets: beim Start PCS (Epochenbeginn, ein Objekt), WDS, PDS, ODS (ein Rechteck in
Farbe 1), END; beim Ende eine PCS ohne Objekte (leert das Bild), WDS, END. Palette: 0 durchsichtig, 1 weiss
(Y 235, Cr/Cb 128), 2 schwarz deckend. Jedes Rechteck hat einen schwarzen Rand von 2 Bildpunkten, damit die
Farben und die Lage im PNG pruefbar sind. ffmpeg kopiert die `.sup` in M2TS (PID 0x1200 ...) oder kodiert
sie als dvdsub in die VOB (Unterstrom 0x20 ...); `-copyts` haelt die Zeiten.
"""

import struct

RAND = 2


def seg(typ, daten):
    return bytes([typ]) + struct.pack(">H", len(daten)) + daten


def lauf(n, farbe):
    """Ein Lauf der Lauflaengenkodierung (n >= 1)."""
    if farbe == 0:
        return bytes([0, n]) if n < 64 else bytes([0, 0x40 | (n >> 8), n & 0xFF])
    if n < 3:
        return bytes([farbe]) * n
    return bytes([0, 0x80 | n, farbe]) if n < 64 else bytes([0, 0xC0 | (n >> 8), n & 0xFF, farbe])


def rle(breite, hoehe):
    out = b""
    for y in range(hoehe):
        if y < RAND or y >= hoehe - RAND:
            out += lauf(breite, 2)
        else:
            out += lauf(RAND, 2) + lauf(breite - 2 * RAND, 1) + lauf(RAND, 2)
        out += b"\x00\x00"
    return out


def display_set(pts, nummer, breite, hoehe, rechteck=None):
    pg = lambda d: b"PG" + struct.pack(">II", pts, 0) + d
    if rechteck is None:
        pcs = struct.pack(">HHBHBBBB", breite, hoehe, 0x10, nummer, 0x00, 0, 0, 0)
        return pg(seg(0x16, pcs)) + pg(seg(0x17, bytes([1, 0]) + struct.pack(">HHHH", 0, 0, 1, 1))) + pg(seg(0x80, b""))
    x, y, b, h = rechteck
    pcs = struct.pack(">HHBHBBBB", breite, hoehe, 0x10, nummer, 0x80, 0, 0, 1) + struct.pack(">HBBHH", 0, 0, 0, x, y)
    wds = bytes([1, 0]) + struct.pack(">HHHH", x, y, b, h)
    pds = bytes([0, 0]) + bytes([1, 235, 128, 128, 255]) + bytes([2, 16, 128, 128, 255])
    daten = rle(b, h)
    ods = struct.pack(">HBB", 0, 0, 0xC0) + struct.pack(">I", len(daten) + 4)[1:] + struct.pack(">HH", b, h) + daten
    return pg(seg(0x16, pcs)) + pg(seg(0x17, wds)) + pg(seg(0x14, pds)) + pg(seg(0x15, ods)) + pg(seg(0x80, b""))


def schreibe_sup(pfad, anzeigen, breite, hoehe):
    """anzeigen: [(start s, ende s, (x, y, b, h))], aufsteigend."""
    aus, n = b"", 0
    if not anzeigen:
        # Ohne Anzeige ein leerer Satz bei 0, damit der Strom in der Datei steht (ffmpeg liest keine leere .sup)
        aus = display_set(0, 0, breite, hoehe)
    for start, ende, rechteck in anzeigen:
        aus += display_set(round(start * 90000), n, breite, hoehe, rechteck)
        aus += display_set(round(ende * 90000), n + 1, breite, hoehe)
        n += 2
    with open(pfad, "wb") as f:
        f.write(aus)
