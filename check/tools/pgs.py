"""PGS subtitles as `.sup` for the test media with image subtitles (dvd-pal-subtitles, bdmv-subtitles).

Two display sets per display: at the start PCS (epoch start, one object), WDS, PDS, ODS (a rectangle in
color 1), END; at the end a PCS without objects (clears the picture), WDS, END. Palette: 0 transparent, 1 white
(Y 235, Cr/Cb 128), 2 opaque black. Every rectangle has a black border of 2 pixels, so that the
colors and the position can be checked in the PNG. ffmpeg copies the `.sup` into M2TS (PID 0x1200 ...) or encodes
it as dvdsub into the VOB (substream 0x20 ...); `-copyts` keeps the times.
"""

import struct

BORDER = 2


def seg(kind, data):
    return bytes([kind]) + struct.pack(">H", len(data)) + data


def run(n, color):
    """One run of the run-length encoding (n >= 1)."""
    if color == 0:
        return bytes([0, n]) if n < 64 else bytes([0, 0x40 | (n >> 8), n & 0xFF])
    if n < 3:
        return bytes([color]) * n
    return bytes([0, 0x80 | n, color]) if n < 64 else bytes([0, 0xC0 | (n >> 8), n & 0xFF, color])


def rle(width, height):
    out = b""
    for y in range(height):
        if y < BORDER or y >= height - BORDER:
            out += run(width, 2)
        else:
            out += run(BORDER, 2) + run(width - 2 * BORDER, 1) + run(BORDER, 2)
        out += b"\x00\x00"
    return out


def display_set(pts, number, width, height, rectangle=None):
    pg = lambda d: b"PG" + struct.pack(">II", pts, 0) + d
    if rectangle is None:
        pcs = struct.pack(">HHBHBBBB", width, height, 0x10, number, 0x00, 0, 0, 0)
        return pg(seg(0x16, pcs)) + pg(seg(0x17, bytes([1, 0]) + struct.pack(">HHHH", 0, 0, 1, 1))) + pg(seg(0x80, b""))
    x, y, b, h = rectangle
    pcs = struct.pack(">HHBHBBBB", width, height, 0x10, number, 0x80, 0, 0, 1) + struct.pack(">HBBHH", 0, 0, 0, x, y)
    wds = bytes([1, 0]) + struct.pack(">HHHH", x, y, b, h)
    pds = bytes([0, 0]) + bytes([1, 235, 128, 128, 255]) + bytes([2, 16, 128, 128, 255])
    data = rle(b, h)
    ods = struct.pack(">HBB", 0, 0, 0xC0) + struct.pack(">I", len(data) + 4)[1:] + struct.pack(">HH", b, h) + data
    return pg(seg(0x16, pcs)) + pg(seg(0x17, wds)) + pg(seg(0x14, pds)) + pg(seg(0x15, ods)) + pg(seg(0x80, b""))


def write_sup(path, displays, width, height):
    """displays: [(start s, end s, (x, y, w, h))], ascending."""
    out, n = b"", 0
    if not displays:
        # Without any display an empty set at 0, so that the stream is in the file (ffmpeg does not read an empty .sup)
        out = display_set(0, 0, width, height)
    for start, end, rectangle in displays:
        out += display_set(round(start * 90000), n, width, height, rectangle)
        out += display_set(round(end * 90000), n + 1, width, height)
        n += 2
    with open(path, "wb") as f:
        f.write(out)
