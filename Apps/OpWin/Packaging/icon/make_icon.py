#!/usr/bin/env python3
"""Writes the Windows app icon (Shell/Assets/AppIcon.ico) from the Mac icon's artwork.

  python3 -I Apps/OpWin/Packaging/icon/make_icon.py      # needs Pillow (pip install pillow)

Same drawing as Apps/OpMac/Packaging/icon/make_icon.py (graphite tile, coral ring and check,
chosen by the owner on 7 December 2026), cropped closer: Windows icons don't use the macOS
grid's wide margin, so the tile fills most of the square. One .ico serves the exe, the
installer, the notification-area icon and the window title bars.
"""
import importlib.util
import os

from PIL import Image

HERE = os.path.dirname(os.path.abspath(__file__))
REPO_APPS = os.path.normpath(os.path.join(HERE, "..", "..", ".."))
MAC_SCRIPT = os.path.join(REPO_APPS, "OpMac", "Packaging", "icon", "make_icon.py")
OUT = os.path.normpath(os.path.join(HERE, "..", "..", "Shell", "Assets", "AppIcon.ico"))
SIZES = [16, 20, 24, 32, 40, 48, 64, 96, 128, 256]


def main():
    spec = importlib.util.spec_from_file_location("mac_icon", MAC_SCRIPT)
    mac = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mac)
    art = mac.draw()  # 1024 px; the tile spans 100..924 with a soft shadow below it
    square = art.crop((76, 76, 948, 948))
    master = square.resize((256, 256), Image.LANCZOS)
    master.save(OUT, format="ICO", sizes=[(n, n) for n in SIZES])
    master.save(os.path.join(HERE, "AppIcon-256.png"))
    print(f"wrote {OUT}")


if __name__ == "__main__":
    main()
