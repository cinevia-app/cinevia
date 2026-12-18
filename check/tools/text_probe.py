"""Text probe for `recognize_subtitles` (server session 50, job 44 item 3).

The image probe of the test media (`bdmv-subtitles`) carries only rectangles in its PGS tracks; the quality of
text recognition needs lettering. `generate` writes an MKV with two PGS tracks (ger, eng) whose images carry real text
(white with a black border as on Blu-rays, umlauts, sharp s, quotation marks, euro sign, dialog dashes, italics, one
line at the top, I and l), plus the expected values as JSON. `generate TARGET dvd` writes the same cues as DVD image subtitles
(VobSub, 720x576, ffmpeg `dvdsub` with four colors) into "Text Probe DVD (2004).mkv". `evaluate` compares a recognized WebVTT with the expected values: text, lines,
times, position, character errors.

    python3 -I check/tools/text_probe.py generate TARGET_FOLDER [dvd]
    python3 -I check/tools/text_probe.py evaluate "TARGET/Text Probe (2003).expected.json" ger "TARGET/Text Probe (2003).de.ocr.vtt"

Generating needs ffmpeg (video, muxing), ImageMagick (`magick`, text as an image) and the system font Arial
(macOS, otherwise set FONT=... and FONT_ITALIC=...). These are tools of the check, not dependencies of the
server or the converter; the probe itself is not checked in.
"""
import json
import os
import subprocess
import sys
import tempfile

FONT = os.environ.get("FONT", "/System/Library/Fonts/Supplemental/Arial Bold.ttf")
FONT_ITALIC = os.environ.get("FONT_ITALIC", "/System/Library/Fonts/Supplemental/Arial Bold Italic.ttf")
WIDTH, HEIGHT, DURATION = 1920, 1080, 32
NAME = "Text Probe (2003)"
# Font size, border width, distance to the picture edge (Blu-ray; reduced to 576 lines for the DVD variant)
POINT, BORDER, MARGIN = 52, 7, 60

# (start, end, text, italic, top); lines separated by \n
CUES = {
    "ger": [
        (1.0, 3.0, "Guten Abend, meine Damen und Herren.", False, False),  # language-check: german-data
        (3.5, 6.0, "- Wie geht's dir?\n- Gut, danke!", False, False),  # language-check: german-data
        (6.5, 9.0, "Größe, Übermaß und Ärger:\nfünf Äpfel für 3,50 €.", False, False),  # language-check: german-data
        (9.5, 11.5, "„Wirklich?“, fragte sie leise …", False, False),  # language-check: german-data
        (12.0, 14.0, "Das hier ist kursiv gesetzt.", True, False),  # language-check: german-data
        (14.5, 16.5, "BERLIN, 9. NOVEMBER 1989", False, True),  # language-check: german-data
        (17.0, 19.0, "Ich heiße Illa, nicht Ila.\nIch bin 11 Jahre alt.", False, False),  # language-check: german-data
        (19.5, 21.0, "Ende.", False, False),  # language-check: german-data
        # Capital letters with umlaut at the start of the second line: in block mode the line split cut off their dots
        (21.5, 23.5, "Übrigens, das Öl ist alle.\nÄrzte sagen: Übung hilft.", False, False),  # language-check: german-data
        (24.0, 26.0, "Öffne sofort die Tür!\nÜberall ist Wasser.", False, False),  # language-check: german-data
        (26.5, 28.5, "- Kommst du mit?\n- Äh, nein. Übermorgen.", False, False),  # language-check: german-data
        (29.0, 31.0, "Sie sagte nur:\n„Österreich? Überhaupt nicht.“", True, False),  # language-check: german-data
    ],
    "eng": [
        (1.0, 3.0, "Good evening, ladies and gentlemen.", False, False),
        (4.0, 6.0, "- Who's there?\n- It's me, Bill.", False, False),
        (7.0, 9.0, "I'll be right back...", True, False),
        (10.0, 12.0, "\"Really?\" she asked. 100% sure.", False, False),
        (13.0, 15.0, "Over there, by the old mill.\nIt's 5 o'clock, isn't it?", False, False),
    ],
}


def render(text, italic):
    """Text as an image: border (black, wide) under the fill (white), centered. Returns (width, height, rgba)."""
    with tempfile.TemporaryDirectory() as tmp:
        png = os.path.join(tmp, "t.png")
        font = FONT_ITALIC if italic else FONT
        subprocess.run(["magick", "-background", "none", "-font", font, "-pointsize", str(POINT), "-gravity", "center",
                        "(", "-fill", "black", "-stroke", "black", "-strokewidth", str(BORDER), "label:" + text, ")",
                        "(", "-fill", "white", "-stroke", "none", "label:" + text, ")",
                        "-compose", "over", "-composite", "-bordercolor", "none", "-border", "6", png], check=True)
        w, h = map(int, subprocess.run(["magick", "identify", "-format", "%w %h", png], check=True,
                                       capture_output=True, text=True).stdout.split())
        rgba = subprocess.run(["magick", png, "-depth", "8", "rgba:-"], check=True, capture_output=True).stdout
        assert len(rgba) == w * h * 4, (len(rgba), w, h)
        return w, h, rgba


# Palette: index 0 transparent, otherwise 8 brightness levels x 7 opacities (Y in video range, Cr = Cb = 128)
def palette():
    entries = [(0, 16, 128, 128, 0)]
    for l in range(8):
        for a in range(1, 8):
            entries.append((1 + l * 7 + (a - 1), 16 + round(l / 7 * 219), 128, 128, round(a / 7 * 255)))
    return entries


def index(r, a):
    level_a = round(a / 255 * 7)
    if level_a == 0:
        return 0
    return 1 + round(r / 255 * 7) * 7 + (level_a - 1)


def rle(w, h, rgba):
    """PGS RLE per line: single color pixels as a byte, otherwise 00 sequences; end of line 00 00."""
    out = bytearray()
    for y in range(h):
        line = [index(rgba[(y * w + x) * 4], rgba[(y * w + x) * 4 + 3]) for x in range(w)]
        x = 0
        while x < w:
            c, n = line[x], 1
            while x + n < w and line[x + n] == c and n < 16383:
                n += 1
            if c == 0:
                out += bytes([0, n]) if n < 64 else bytes([0, 0x40 | n >> 8, n & 0xFF])
            elif n < 3:
                out += bytes([c] * n)
            elif n < 64:
                out += bytes([0, 0x80 | n, c])
            else:
                out += bytes([0, 0xC0 | n >> 8, n & 0xFF, c])
            x += n
        out += b"\x00\x00"
    return bytes(out)


def b16(v):
    return bytes([v >> 8 & 0xFF, v & 0xFF])


def segment(pts, kind, data):
    p = round(pts * 90000)
    return b"PG" + p.to_bytes(4, "big") + bytes(4) + bytes([kind]) + b16(len(data)) + data


def sup(cues):
    """Per cue one display set (PCS with epoch start, WDS, PDS, ODS, END) and an empty one at the end."""
    out, number = bytearray(), 0
    pal = palette()
    # an empty set at 0 s: ffmpeg's sup reader otherwise puts the first set at 0 and shifts all times
    out += segment(0, 0x16, b16(WIDTH) + b16(HEIGHT) + b"\x10" + b16(number) + b"\x80\x00\x00\x00") + segment(0, 0x80, b"")
    number += 1
    for start, end, text, italic, top in cues:
        w, h, rgba = render(text, italic)
        x, y = (WIDTH - w) // 2, (MARGIN if top else HEIGHT - h - MARGIN)
        pcs = b16(WIDTH) + b16(HEIGHT) + b"\x10" + b16(number) + b"\x80\x00\x00\x01" + b16(0) + b"\x00\x00" + b16(x) + b16(y)
        wds = b"\x01\x00" + b16(x) + b16(y) + b16(w) + b16(h)
        pds = b"\x00\x00" + b"".join(bytes(e) for e in pal)
        data = b16(w) + b16(h) + rle(w, h, rgba)
        out += segment(start, 0x16, pcs) + segment(start, 0x17, wds) + segment(start, 0x14, pds)
        # ODS in pieces (a segment holds at most 65535 bytes): first 0x80, last 0x40
        pieces = [data[i:i + 65000] for i in range(0, len(data), 65000)]
        for i, s in enumerate(pieces):
            flag = (0x80 if i == 0 else 0) | (0x40 if i == len(pieces) - 1 else 0)
            head = b16(0) + b"\x00" + bytes([flag]) + (len(data).to_bytes(3, "big") if i == 0 else b"")
            out += segment(start, 0x15, head + s)
        out += segment(start, 0x80, b"")
        number += 1
        empty = b16(WIDTH) + b16(HEIGHT) + b"\x10" + b16(number) + b"\x00\x00\x00\x00"
        out += segment(end, 0x16, empty) + segment(end, 0x17, wds) + segment(end, 0x80, b"")
        number += 1
    return bytes(out)


def generate(target, variant=""):
    global WIDTH, HEIGHT, NAME, POINT, BORDER, MARGIN
    if variant == "dvd":
        WIDTH, HEIGHT, NAME, POINT, BORDER, MARGIN = 720, 576, "Text Probe DVD (2004)", 28, 4, 30
    os.makedirs(target, exist_ok=True)
    with tempfile.TemporaryDirectory() as tmp:
        inputs = []
        for language, cues in CUES.items():
            path = os.path.join(tmp, language + ".sup")
            with open(path, "wb") as f:
                f.write(sup(cues))
            inputs.append(path)
        args = ["ffmpeg", "-hide_banner", "-loglevel", "error", "-y",
                "-f", "lavfi", "-i", "color=c=0x203040:s=%dx%d:r=24000/1001:d=%d" % (WIDTH, HEIGHT, DURATION)]
        for e in inputs:
            args += (["-fix_sub_duration"] if variant == "dvd" else []) + ["-f", "sup", "-i", e]
        args += ["-map", "0:v"] + [x for i in range(len(inputs)) for x in ("-map", "%d:s" % (i + 1))]
        args += ["-c:v", "libx264", "-preset", "ultrafast", "-crf", "35", "-pix_fmt", "yuv420p", "-c:s", "dvdsub" if variant == "dvd" else "copy"]
        for i, language in enumerate(CUES):
            args += ["-metadata:s:s:%d" % i, "language=" + language]
        args.append(os.path.join(target, NAME + ".mkv"))
        subprocess.run(args, check=True)
    expected = {"file": NAME + ".mkv", "tracks": [
        {"track_in_file": i + 1, "language": s, "cues": [{"start": a, "end": e, "text": t, "italic": k, "top": o} for a, e, t, k, o in c]}
        for i, (s, c) in enumerate(CUES.items())]}
    with open(os.path.join(target, NAME + ".expected.json"), "w") as f:
        json.dump(expected, f, ensure_ascii=False, indent=1)
    print(os.path.join(target, NAME + ".mkv"))


# MARK: evaluate

def read_vtt(path):
    cues, block = [], []
    for line in open(path, encoding="utf-8").read().split("\n") + [""]:
        if line.strip():
            block.append(line)
            continue
        if block and "-->" in block[0]:
            start, rest = block[0].split("-->")
            end, *settings = rest.split()
            cues.append({"start": seconds(start), "end": seconds(end), "top": "line:10%" in settings,
                         "text": "\n".join(block[1:]).replace("&lt;", "<").replace("&amp;", "&")})
        block = []
    return cues


def seconds(t):
    h, m, s = t.strip().split(":")
    return int(h) * 3600 + int(m) * 60 + float(s)


def distance(a, b):
    """Levenshtein (characters)."""
    previous = list(range(len(b) + 1))
    for i, ca in enumerate(a, 1):
        current = [i]
        for j, cb in enumerate(b, 1):
            current.append(min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (ca != cb)))
        previous = current
    return previous[-1]


def evaluate(expected_path, language, vtt):
    expected = next(s for s in json.load(open(expected_path, encoding="utf-8"))["tracks"] if s["language"] == language)["cues"]
    actual = read_vtt(vtt)
    error_sum = char_sum = equal = lines_equal = times_equal = position_equal = 0
    for s in expected:
        i = next((x for x in actual if abs(x["start"] - s["start"]) < 0.05), None)
        t = i["text"] if i else ""
        f = distance(s["text"], t)
        error_sum += f
        char_sum += len(s["text"])
        equal += f == 0
        lines_equal += bool(i) and t.count("\n") == s["text"].count("\n")
        times_equal += bool(i) and abs(i["end"] - s["end"]) < 0.05
        position_equal += bool(i) and i["top"] == s["top"]
        print("%5.1f %s %-45s | %s" % (s["start"], "=" if f == 0 else "%d" % f, s["text"].replace("\n", " / "), t.replace("\n", " / ") if i else "(missing)"))
    print("cues %d of %d equal, lines %d, times %d, position %d; character errors %d of %d (%.1f %%); recognized %d cues" % (
        equal, len(expected), lines_equal, times_equal, position_equal, error_sum, char_sum, 100 * error_sum / char_sum, len(actual)))
    return error_sum


if __name__ == "__main__":
    if len(sys.argv) in (3, 4) and sys.argv[1] == "generate":
        generate(sys.argv[2], sys.argv[3] if len(sys.argv) == 4 else "")
    elif len(sys.argv) == 5 and sys.argv[1] == "evaluate":
        evaluate(sys.argv[2], sys.argv[3], sys.argv[4])
    else:
        sys.exit(__doc__)
