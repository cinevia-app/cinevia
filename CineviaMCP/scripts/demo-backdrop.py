#!/usr/bin/env python3
"""Creates landscape backdrops (PNG 1280x720) for the demo catalog of the example server:
<folder>/backdrop/<title-id>.png, served at GET /titles/{title_id}/images/backdrop.

    python3 scripts/demo-backdrop.py /path/to/demo tit-2001 tit-2002

Standard library only. The images are entirely made up (color gradient with horizon and points of light,
colors from the title ID), so that store images show no third-party works.
"""
import hashlib, os, struct, sys, zlib

W, H = 1280, 720

def png(path, rows):
    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)
    raw = b"".join(b"\x00" + r for r in rows)
    with open(path, "wb") as f:
        f.write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", W, H, 8, 2, 0, 0, 0))
                + chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b""))

def image(title_id):
    h = hashlib.sha256(title_id.encode()).digest()
    top = (h[0] // 3, h[1] // 3, 60 + h[2] // 2)            # sky dark
    bottom = (120 + h[3] // 2, 60 + h[4] // 3, h[5] // 4)   # horizon warm
    horizon = int(H * (0.55 + h[6] / 255 * 0.2))
    lights = {(h[7 + i] * 5 % W, h[12 + i] * 2 % horizon) for i in range(5)}
    rows = []
    for y in range(H):
        t = min(y / horizon, 1.0)
        color = [int(o + (u - o) * t) for o, u in zip(top, bottom)]
        if y > horizon:
            color = [int(c * 0.35) for c in color]          # land
        row = bytearray(bytes(color) * W)
        for (lx, ly) in lights:
            d = abs(y - ly)
            if d < 6:
                for x in range(max(0, lx - 6 + d), min(W, lx + 6 - d)):
                    row[3 * x:3 * x + 3] = b"\xf0\xe8\xc8"
        rows.append(bytes(row))
    return rows

if __name__ == "__main__":
    if len(sys.argv) < 3:
        sys.exit(__doc__)
    target = os.path.join(sys.argv[1], "backdrop")
    os.makedirs(target, exist_ok=True)
    for t in sys.argv[2:]:
        png(os.path.join(target, t + ".png"), image(t))
        print(os.path.join(target, t + ".png"))
