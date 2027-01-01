#!/usr/bin/env python3
"""
Make assets/font-{28,26,24}.bin, the fonts programs draw text
with (lib/font): JetBrains Mono at 28, 26 and 24 px, rendered exactly as the
original Bifrost's tools/make-font.py did (same cell, baseline and gamma),
plus one extra glyph.

    python3 tools/make-font.py [path/to/font.ttf]      (needs Pillow)

Glyphs, one CELL_W x CELL_H coverage image each (0..255 per pixel), in order:
    ' ' .. '~'   (codes 32..126, printable ASCII)
    '·'          (U+00B7, the middle dot), stored as code 127
"""
import os, sys
from PIL import Image, ImageDraw, ImageFont

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
FONT = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser(
    "~/Library/Fonts/JetBrainsMonoNerdFont-Regular.ttf")
SIZES, LINE_HEIGHT, GAMMA = [28, 26, 24], 1.15, 0.8
ASCII = [chr(c) for c in range(32, 127)]
EXTRA = ["\u00b7"]  # code 127 onwards

def render(size):
    font = ImageFont.truetype(FONT, size)
    cell_w = round(font.getlength("M"))
    # The cell and baseline come from the ASCII glyphs only, as in the original,
    # so the ASCII images come out byte for byte the same.
    boxes = [font.getbbox(c, anchor="ls") for c in ASCII if c != " "]
    top, bottom = min(b[1] for b in boxes), max(b[3] for b in boxes)
    ink = bottom - top
    cell_h = max(round(size * LINE_HEIGHT), ink)
    baseline = (cell_h - ink) // 2 - top
    curve = bytes(round(255 * (i / 255) ** GAMMA) for i in range(256))

    data = bytearray()
    for ch in ASCII + EXTRA:
        img = Image.new("L", (cell_w, cell_h), 0)
        ImageDraw.Draw(img).text((0, baseline), ch, font=font, fill=255, anchor="ls")
        data += img.tobytes().translate(curve)

    out = os.path.join(ROOT, "assets", f"font-{size}.bin")
    open(out, "wb").write(data)
    print(f"{size} px: cell {cell_w}x{cell_h}, {len(ASCII) + len(EXTRA)} glyphs, {len(data)} bytes -> {out}")

for size in SIZES:
    render(size)
