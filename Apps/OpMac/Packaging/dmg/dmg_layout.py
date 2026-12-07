#!/usr/bin/env python3
"""Writes the Finder layout of a mounted, writable DMG volume (its .DS_Store).

  dmg_layout.py <mount point> <app name>

Called by scripts/make-dmg.sh with the volume attached read-write. Expects
<mount>/<app name>.app, <mount>/Applications and <mount>/.background/background.tiff.
Opens as a fixed 640x400 icon-view window with no toolbar, sidebar or status bar, the
app on the left and Applications on the right, matching make_background.py.
Needs ds_store and mac_alias (requirements.txt); macOS only, because the background
is referenced by a Finder alias, which is read from the mounted volume.
"""
import os
import sys

from ds_store import DSStore
from mac_alias import Alias

WIDTH, HEIGHT = 640, 400          # window content, = background.png size
ORIGIN = (200, 140)               # where the window opens on screen
APP_X, APPS_X, ICON_Y = 170, 470, 190
ICON_SIZE = 128


def main(mount, app_name):
    background = os.path.join(mount, ".background", "background.tiff")
    for p in (os.path.join(mount, app_name + ".app"), os.path.join(mount, "Applications"), background):
        if not os.path.lexists(p):
            sys.exit(f"dmg_layout: missing {p}")

    x, y = ORIGIN
    bwsp = {
        "ContainerShowSidebar": False,
        "PreviewPaneVisibility": False,
        "ShowPathbar": False,
        "ShowSidebar": False,
        "ShowStatusBar": False,
        "ShowTabView": False,
        "ShowToolbar": False,
        "SidebarWidth": 0,
        "WindowBounds": f"{{{{{x}, {y}}}, {{{WIDTH}, {HEIGHT}}}}}",
    }
    icvp = {
        "viewOptionsVersion": 1,
        "backgroundType": 2,  # picture
        "backgroundImageAlias": Alias.for_file(background).to_bytes(),
        "backgroundColorRed": 1.0,
        "backgroundColorGreen": 1.0,
        "backgroundColorBlue": 1.0,
        "arrangeBy": "none",
        "gridOffsetX": 0.0,
        "gridOffsetY": 0.0,
        "gridSpacing": 100.0,
        "iconSize": float(ICON_SIZE),
        "labelOnBottom": True,
        "showIconPreview": False,
        "showItemInfo": False,
        "textSize": 13.0,
        "scrollPositionX": 0.0,
        "scrollPositionY": 0.0,
    }
    with DSStore.open(os.path.join(mount, ".DS_Store"), "w+") as d:
        d["."]["vSrn"] = ("long", 1)
        d["."]["bwsp"] = bwsp
        d["."]["icvp"] = icvp
        d["."]["icvl"] = (b"type", b"icnv")
        d[app_name + ".app"]["Iloc"] = (APP_X, ICON_Y)
        d["Applications"]["Iloc"] = (APPS_X, ICON_Y)
        # Hidden items, parked off-screen in case "show hidden files" is on.
        for hidden in (".background", ".VolumeIcon.icns", ".fseventsd"):
            d[hidden]["Iloc"] = (WIDTH + 200, ICON_Y)


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    main(sys.argv[1], sys.argv[2])
