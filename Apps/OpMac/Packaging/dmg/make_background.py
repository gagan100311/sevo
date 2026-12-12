#!/usr/bin/env python3
"""Draws the DMG window background (Coral palette) at 1x and 2x.

  python3 -I Apps/OpMac/Packaging/dmg/make_background.py    # needs Pillow (pip install pillow)

Writes background.png (640x400) and background@2x.png (1280x800) next to this file;
make-dmg.sh joins them into one HiDPI TIFF with tiffutil. Layout must match
dmg_layout.py: the app icon sits at (APP_X, ICON_Y), the Applications link at
(APPS_X, ICON_Y), icons 128 pt. Finder always draws icon labels in black on a picture
background, whatever the system appearance, so the canvas stays light. Finder's path bar
and status bar are app-wide settings that a DMG cannot turn off, and together cover the
bottom ~56 pt, so everything that matters sits above y = 340.
"""
import os
import sys
from PIL import Image, ImageDraw, ImageFilter, ImageFont

W, H = 640, 400
APP_X, APPS_X, ICON_Y = 170, 470, 172

PAPER_TOP = (0xFB, 0xF8, 0xF6)
PAPER_BOTTOM = (0xF1, 0xEB, 0xE7)
GRAPHITE = (0x1A, 0x1A, 0x1A)
CORAL = (0xEC, 0x69, 0x57)
HOT_CORAL = (0xFF, 0x5E, 0x4F)
DEEP_CORAL = (0xDC, 0x35, 0x35)
MUTED = (0x6B, 0x63, 0x60)
HERE = os.path.dirname(os.path.abspath(__file__))
FONTS = [
    "/System/Library/Fonts/SFNS.ttf",                      # macOS system font
    "/usr/share/fonts/opentype/inter/Inter-Medium.otf",    # Linux build hosts
    "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
]
SS = 4  # supersampling on top of the output scale


def gradient(size, stops):
    w, h = size
    g = Image.new("RGB", (1, h))
    for y in range(h):
        t = y / max(h - 1, 1)
        for (t0, c0), (t1, c1) in zip(stops, stops[1:]):
            if t0 <= t <= t1:
                k = (t - t0) / (t1 - t0)
                g.putpixel((0, y), tuple(round(c0[i] + (c1[i] - c0[i]) * k) for i in range(3)))
                break
    return g.resize((w, h))


def font(px):
    for path in FONTS:
        if os.path.exists(path):
            return ImageFont.truetype(path, px)
    return None


def draw(scale):
    f = scale * SS
    size = (W * f, H * f)
    img = gradient(size, [(0, PAPER_TOP), (1, PAPER_BOTTOM)]).convert("RGBA")

    # Soft coral glow behind each icon slot, so the targets read as places to drop.
    glow = Image.new("L", size, 0)
    gd = ImageDraw.Draw(glow)
    for x in (APP_X, APPS_X):
        r = 92 * f
        gd.ellipse((x * f - r, ICON_Y * f - r, x * f + r, ICON_Y * f + r), fill=34)
    glow = glow.filter(ImageFilter.GaussianBlur(34 * f))
    img.paste(Image.new("RGBA", size, CORAL + (255,)), (0, 0), glow)

    # Arrow from the app to Applications: a tapered dotted trail and a round-capped head.
    d = ImageDraw.Draw(img)
    x0, x1, y = (APP_X + 92) * f, (APPS_X - 96) * f, ICON_Y * f
    dots = 7
    for i in range(dots):
        t = i / (dots - 1)
        cx = x0 + (x1 - 34 * f - x0) * t
        r = (3.0 + 2.2 * t) * f
        c = tuple(round(CORAL[k] + (HOT_CORAL[k] - CORAL[k]) * t) for k in range(3))
        d.ellipse((cx - r, y - r, cx + r, y + r), fill=c)
    w = 9 * f
    head = [(x1 - 22 * f, y - 20 * f), (x1, y), (x1 - 22 * f, y + 20 * f)]
    d.line(head, fill=HOT_CORAL, width=w, joint="curve")
    for px, py in head:
        d.ellipse((px - w / 2, py - w / 2, px + w / 2, py + w / 2), fill=HOT_CORAL)

    # Caption under the icons' labels, and a thin coral rule at the bottom edge.
    fnt = font(13 * f)
    if fnt is not None:
        text = "Drag Sevo to Applications to install"
        tw = d.textlength(text, font=fnt)
        d.text(((W * f - tw) / 2, 286 * f), text, font=fnt, fill=MUTED)
    line = Image.new("RGB", (W * f, 4 * f))
    for x in range(0, W * f, max(1, f)):
        t = x / (W * f)
        c = tuple(round(DEEP_CORAL[k] + (HOT_CORAL[k] - DEEP_CORAL[k]) * t) for k in range(3))
        ImageDraw.Draw(line).rectangle((x, 0, x + f, 4 * f), fill=c)
    img.paste(line, (0, H * f - 4 * f))

    return img.convert("RGB").resize((W * scale, H * scale), Image.LANCZOS)


if __name__ == "__main__":
    out = sys.argv[1] if len(sys.argv) > 1 else HERE
    draw(1).save(os.path.join(out, "background.png"), dpi=(72, 72))
    draw(2).save(os.path.join(out, "background@2x.png"), dpi=(144, 144))
    print("wrote dmg/background.png and dmg/background@2x.png")
