"""bdmv-uhd: das UHD-Testmedium `hevc10-2160p23976-hdr10.mkv` als Blu-ray-Ordner wie auf einer UHD-BD (Auftrag Server 69,
HLS aus UHD-Abbildern). Ein Clip 00000.m2ts mit dem Video unveraendert (HEVC Main10, HDR10, PID 0x1011), dem E-AC-3 5.1
`ger` unveraendert (PID 0x1100) und einer LPCM-Spur `eng` (PID 0x1101, wie sie Blu-rays tragen; HLS kennt LPCM nicht, die
Sprache fehlt dort also). Playlist 00800.mpls mit einem PlayItem, Kapitel bei 0 und 5 s; STN und CLPI nennen HEVC 2160p
23,976 mit dynamic_range_type 1 (HDR10) und BT.2020.

Nicht im Repo (16 MB Video); die Tests erzeugen den Ordner bei Bedarf:

    python3 pruefen/werkzeuge/bdmv_uhd.py <ziel>     # legt <ziel>/bdmv-uhd an, schreibt das Soll als JSON auf stdout
"""

import json
import os
import struct
import sys

import bdmv
import testmedien as tm

NAME = "bdmv-uhd"
HIER = os.path.dirname(os.path.abspath(__file__))
QUELLE = os.path.join(HIER, "..", "testmedien", "hevc10-2160p23976-hdr10.mkv")
VIDEO_PID = bdmv.VIDEO_PID
TON = [  # (Codierung auf der Blu-ray, Sprache, B-Form, -, Kanaele) wie bdmv.TON
    (0x84, "deu", "ger", 0, 6),       # E-AC-3 (Dolby Digital Plus)
    (0x80, "eng", "eng", 0, 2),       # LPCM
]
PLAYLIST = 800


def coding_info(codierung, kanaele, sprache):
    """Wie bdmv.coding_info, Video als HEVC 2160p 23,976 mit HDR10 und BT.2020."""
    if codierung == 0x1B:
        rumpf = be("BBBBB", 0x24, 0x81, (1 << 4) | 2, 0, 0)
        return be("B", 0x15) + rumpf + bytes(0x15 - len(rumpf))
    return ALT_CODING_INFO(codierung, kanaele, sprache)


def stn():
    eintrag = lambda pid: be("BBH", 9, 1, pid) + bytes(6)
    rumpf = eintrag(VIDEO_PID) + be("BBBBB", 5, 0x24, 0x81, (1 << 4) | 2, 0) + bytes(1)
    for i, (codierung, sprache, _, _, kanaele) in enumerate(TON):
        rumpf += eintrag(bdmv.TON_PID + i) + be("BBB", 5, codierung, (6 if kanaele == 6 else 3) << 4 | 1) + sprache.encode()
    inhalt = be("H", 0) + be("BBBBBBB", 1, len(TON), 0, 0, 0, 0, 0) + bytes(5) + rumpf
    return be("H", len(inhalt)) + inhalt


be = bdmv.be
ALT_CODING_INFO = bdmv.coding_info


def erzeuge(ziel, tmp=None):
    wurzel = os.path.join(ziel, NAME)
    b = os.path.join(wurzel, "BDMV")
    for d in ("PLAYLIST", "CLIPINF", "STREAM", "BACKUP"):
        os.makedirs(os.path.join(b, d), exist_ok=True)
    m2ts = os.path.join(b, "STREAM", "00000.m2ts")
    dauer = 240 * 1001 / 24000
    tm.ffmpeg(["-i", QUELLE, "-f", "lavfi", "-i", "sine=frequency=660:sample_rate=48000:duration=%.6f" % dauer,
               "-map", "0:v:0", "-map", "0:a:0", "-map", "1:a:0", "-c:v", "copy", "-c:a:0", "copy",
               "-c:a:1", "pcm_bluray", "-ac:a:1", "2", "-metadata:s:a:1", "language=eng", "-metadata:s:a:0", "language=deu",
               "-streamid", "0:%d" % VIDEO_PID, "-streamid", "1:%d" % bdmv.TON_PID, "-streamid", "2:%d" % (bdmv.TON_PID + 1),
               "-f", "mpegts", "-mpegts_m2ts_mode", "1", m2ts])
    eintraege, erste, pakete = bdmv.lies_m2ts(m2ts)
    ende = erste + round(240 * 90000 * 1001 / 24000)
    alt = (bdmv.TON, bdmv.PG, bdmv.KAPITEL_IM_CLIP, bdmv.coding_info, bdmv.stn)
    bdmv.TON, bdmv.PG, bdmv.KAPITEL_IM_CLIP, bdmv.coding_info, bdmv.stn = TON, [], [[0.0, 5.0]], coding_info, stn
    try:
        bdmv.schreibe_clpi(os.path.join(b, "CLIPINF", "00000.clpi"), eintraege, erste, ende, pakete)
        bdmv.schreibe_mpls(os.path.join(b, "PLAYLIST", "%05d.mpls" % PLAYLIST), [("00000", erste // 2, ende // 2)])
    finally:
        bdmv.TON, bdmv.PG, bdmv.KAPITEL_IM_CLIP, bdmv.coding_info, bdmv.stn = alt
    bdmv.schreibe_index(os.path.join(b, "index.bdmv"))
    bdmv.schreibe_movieobject(os.path.join(b, "MovieObject.bdmv"))
    for n in ("index.bdmv", "MovieObject.bdmv"):
        with open(os.path.join(b, n), "rb") as q, open(os.path.join(b, "BACKUP", n), "wb") as z:
            z.write(q.read())
    return {
        "name": NAME, "datei": NAME, "container": "bdmv", "dauer": round(dauer, 6),
        "playlists": [{"name": "%05d.mpls" % PLAYLIST, "hauptfilm": True, "dauer": round(dauer, 6),
                       "clips": [{"clip": "00000", "bilder": 240, "in_45khz": erste // 2, "out_45khz": ende // 2,
                                  "einstiegspunkte": len(eintraege), "pakete": pakete}]}],
        "video": {"codec": "hevc", "profil": "Main 10", "pid": VIDEO_PID, "breite": 3840, "hoehe": 2160, "bildrate": "24000/1001",
                  "bilder": 240, "hdr": "hdr10", "uebertragung": "smpte2084", "farbraum": "bt2020"},
        "audio": [{"pid": bdmv.TON_PID, "codec": "eac3", "sprache": "ger", "kanaele": 6},
                  {"pid": bdmv.TON_PID + 1, "codec": "pcm_bluray", "sprache": "eng", "kanaele": 2}],
        "kapitel": [0.0, 5.0],
    }


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit(__doc__)
    print(json.dumps(erzeuge(sys.argv[1]), indent=1))
