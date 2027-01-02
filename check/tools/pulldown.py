#!/usr/bin/env python3
"""Soft telecine for an MPEG-2 elementary stream with 23.976 frames/s (like DGPulldown): frame rate in the sequence
header to 29.97 (code 4), progressive_sequence = 0, and in every picture coding extension top_field_first and
repeat_first_field in the 3:2 pattern by display order (temporal_reference):
  frame 0: TFF 1, RFF 1 (3 fields) | 1: TFF 0, RFF 0 (2) | 2: TFF 0, RFF 1 (3) | 3: TFF 1, RFF 0 (2)
"""

PATTERN = [(1, 1), (0, 0), (0, 1), (1, 0)]


def soft_pulldown(stream):
    b = bytearray(stream)
    base = 0           # display number of the first frame of the GOP
    largest = -1
    frame = None       # display number of the current frame
    i = 0
    while True:
        i = b.find(b"\x00\x00\x01", i)
        if i < 0 or i + 9 > len(b):
            return bytes(b)
        code = b[i + 3]
        if code == 0xB3:                                  # sequence header: frame_rate_code
            b[i + 7] = (b[i + 7] & 0xF0) | 4
        elif code == 0xB5 and b[i + 4] >> 4 == 1:         # sequence extension: progressive_sequence
            b[i + 5] &= ~0x08 & 0xFF
        elif code == 0xB8:                                # GOP: temporal_reference starts again
            base += largest + 1
            largest = -1
        elif code == 0x00:
            reference = b[i + 4] << 2 | b[i + 5] >> 6
            largest = max(largest, reference)
            frame = base + reference
        elif code == 0xB5 and b[i + 4] >> 4 == 8 and frame is not None:   # picture coding extension
            tff, rff = PATTERN[frame % 4]
            b[i + 7] = (b[i + 7] & 0x7D) | (tff << 7) | (rff << 1)
            b[i + 8] |= 0x80                              # progressive_frame
            frame = None
        i += 4
