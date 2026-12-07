#!/usr/bin/env python3
"""Draws the app icon (Coral palette) and writes AppIcon.icns and a 1024 px preview.

  python3 -I Apps/OpMac/Packaging/icon/make_icon.py      # needs Pillow (pip install pillow)

Original artwork, no third-party marks: a graphite squircle with a coral ring and check
(the operator that asks before it acts). Layout follows the macOS icon grid: an 824 px
rounded square centred on a 1024 px canvas, with a soft shadow.
"""
import os
from PIL import Image, ImageDraw, ImageFilter

GRAPHITE = (0x1A, 0x1A, 0x1A)
GRAPHITE_TOP = (0x2A, 0x2A, 0x2A)
CORAL = (0xEC, 0x69, 0x57)
HOT_CORAL = (0xFF, 0x5E, 0x4F)
SS = 4  # supersampling for smooth edges
HERE = os.path.dirname(os.path.abspath(__file__))


def s(v):
    return int(round(v * SS))


def vertical_gradient(size, top, bottom):
    w, h = size
    g = Image.new("RGB", (1, h))
    for y in range(h):
        t = y / max(h - 1, 1)
        g.putpixel((0, y), tuple(round(top[i] + (bottom[i] - top[i]) * t) for i in range(3)))
    return g.resize((w, h))


def draw():
    size = s(1024)
    canvas = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    box = (s(100), s(100), s(924), s(924))
    radius = s(186)

    # Shadow under the tile.
    shadow = Image.new("L", (size, size), 0)
    ImageDraw.Draw(shadow).rounded_rectangle((box[0], box[1] + s(12), box[2], box[3] + s(12)), radius, fill=110)
    shadow = shadow.filter(ImageFilter.GaussianBlur(s(18)))
    canvas.paste(Image.new("RGBA", (size, size), (0, 0, 0, 255)), (0, 0), shadow)

    # Graphite tile with a faint top light.
    mask = Image.new("L", (size, size), 0)
    ImageDraw.Draw(mask).rounded_rectangle(box, radius, fill=255)
    tile = vertical_gradient((size, size), GRAPHITE_TOP, GRAPHITE).convert("RGBA")
    canvas.paste(tile, (0, 0), mask)

    # Coral ring, lit slightly brighter at the top.
    cx = cy = s(512)
    r_out, width = s(262), s(58)
    ring_mask = Image.new("L", (size, size), 0)
    d = ImageDraw.Draw(ring_mask)
    d.ellipse((cx - r_out, cy - r_out, cx + r_out, cy + r_out), fill=255)
    r_in = r_out - width
    d.ellipse((cx - r_in, cy - r_in, cx + r_in, cy + r_in), fill=0)
    coral = vertical_gradient((size, size), HOT_CORAL, CORAL).convert("RGBA")
    canvas.paste(coral, (0, 0), ring_mask)

    # Check mark with round caps and join.
    pts = [(s(402), s(522)), (s(484), s(604)), (s(634), s(436))]
    check = Image.new("L", (size, size), 0)
    dc = ImageDraw.Draw(check)
    w = s(58)
    dc.line(pts, fill=255, width=w, joint="curve")
    for x, y in pts:
        dc.ellipse((x - w / 2, y - w / 2, x + w / 2, y + w / 2), fill=255)
    canvas.paste(coral, (0, 0), check)

    return canvas.resize((1024, 1024), Image.LANCZOS)


if __name__ == "__main__":
    icon = draw()
    icon.save(os.path.join(HERE, "AppIcon-1024.png"))
    icon.save(os.path.join(HERE, "..", "AppIcon.icns"),
              sizes=[(16, 16), (32, 32), (64, 64), (128, 128), (256, 256), (512, 512), (1024, 1024)])
    print("wrote AppIcon.icns and icon/AppIcon-1024.png")
