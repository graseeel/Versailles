"""Writes Resources/DiskImage/DS_Store, the Finder layout of the installer window.

Only needed when the layout changes; scripts/release.sh just copies the result.

    python3 -m venv ~/.versailles-build/dmg-venv
    ~/.versailles-build/dmg-venv/bin/pip install ds_store==1.3.1 mac_alias==2.2.2
    ~/.versailles-build/dmg-venv/bin/python scripts/dmg/make-ds-store.py

The positions are the ones draw-background.swift draws for.
"""

import datetime
import pathlib
import sys

from ds_store import DSStore
from mac_alias import Alias
from mac_alias.alias import ALIAS_FIXED_DISK, ALIAS_KIND_FILE, TargetInfo, VolumeInfo

WINDOW = (660, 448)  # 420 of content and 28 of title bar.
ICONS = {"Versailles.app": (170, 194), "Applications": (490, 194)}
# Out of sight even for people who show hidden files.
HIDDEN = [".background", ".DS_Store", ".VolumeIcon.icns", ".fseventsd", ".Trashes"]


def background_alias():
    # Written by hand, so it holds nothing from this Mac. Dates and file numbers change
    # with every image: these match none, and the system falls back to the path.
    epoch = datetime.datetime(2026, 1, 1, tzinfo=datetime.timezone.utc)
    volume = VolumeInfo("Versailles", epoch, b"H+", ALIAS_FIXED_DISK, 0, b"\0\0", posix_path="/Volumes/Versailles")
    target = TargetInfo(
        ALIAS_KIND_FILE, "background.tiff", 0, 0, epoch, b"\0\0\0\0", b"\0\0\0\0",
        folder_name=".background",
        carbon_path="Versailles:.background:\0background.tiff",
        posix_path="/.background/background.tiff",
    )
    return Alias(volume=volume, target=target).to_bytes()


def main():
    root = pathlib.Path(__file__).resolve().parents[2]
    output = pathlib.Path(sys.argv[1]) if len(sys.argv) > 1 else root / "Resources/DiskImage/DS_Store"
    output.unlink(missing_ok=True)
    with DSStore.open(str(output), "w+") as store:
        store["."]["vSrn"] = ("long", 1)
        store["."]["icvl"] = ("type", b"icnv")
        store["."]["bwsp"] = {
            "WindowBounds": "{{240, 240}, {%d, %d}}" % WINDOW,
            "ShowToolbar": False,
            "ShowSidebar": False,
            "ContainerShowSidebar": False,
            "PreviewPaneVisibility": False,
            "ShowTabView": False,
            "ShowPathbar": False,
            "ShowStatusBar": False,
            "SidebarWidth": 0,
        }
        # No pBBk record: since macOS 26.2 Finder prefers it to the alias, fails and shows no picture.
        store["."]["icvp"] = {
            "viewOptionsVersion": 1,
            "backgroundType": 2,
            "backgroundImageAlias": background_alias(),
            "backgroundColorRed": 1.0,
            "backgroundColorGreen": 1.0,
            "backgroundColorBlue": 1.0,
            "arrangeBy": "none",
            "iconSize": 152.0,
            "textSize": 13.0,
            "labelOnBottom": True,
            "showIconPreview": True,
            "showItemInfo": False,
            "gridSpacing": 100.0,
            "gridOffsetX": 0.0,
            "gridOffsetY": 0.0,
            "scrollPositionX": 0.0,
            "scrollPositionY": 0.0,
        }
        for name, position in ICONS.items():
            store[name]["Iloc"] = position
        for index, name in enumerate(HIDDEN):
            store[name]["Iloc"] = (170 + 180 * index, 1200)


main()
