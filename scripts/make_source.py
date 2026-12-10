#!/usr/bin/env python3
"""Writes the sideloading source (AltStore format, also read by SideStore, FlareStore and Feather).

The newest version goes first; earlier versions are carried over from the previous
source, so the sideloading app can show history and offer older builds.

usage: make_source.py APP_PATH IPA_PATH VERSION BUILD DOWNLOAD_URL REPO NOTES_FILE [PREVIOUS_SOURCE] > source.json
"""
import json
import os
import plistlib
import sys
from datetime import datetime, timezone

app_path, ipa_path, version, build, download_url, repo, notes_file = sys.argv[1:8]
previous_path = sys.argv[8] if len(sys.argv) > 8 else None

with open(os.path.join(app_path, "Info.plist"), "rb") as f:
    info = plistlib.load(f)
with open(notes_file, encoding="utf-8") as f:
    notes = f.read().strip()

owner = repo.split("/")[0]
raw = f"https://raw.githubusercontent.com/{repo}/main"
icon = f"{raw}/Squeeze/Assets.xcassets/AppIcon.appiconset/AppIcon.png"
date = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
size = os.path.getsize(ipa_path)

entry = {
    "version": version,
    "buildVersion": build,
    "date": date,
    "localizedDescription": notes,
    "downloadURL": download_url,
    "size": size,
    "minOSVersion": info.get("MinimumOSVersion", "26.0"),
}

history = []
if previous_path and os.path.exists(previous_path):
    try:
        with open(previous_path, encoding="utf-8") as f:
            previous = json.load(f)
        history = [v for v in previous["apps"][0].get("versions", []) if v.get("version") != version]
    except (ValueError, KeyError, IndexError):
        history = []

privacy = {k: v for k, v in info.items() if k.startswith("NS") and k.endswith("UsageDescription")}

source = {
    "name": "Squeeze",
    "identifier": f"io.github.{owner.lower()}.squeeze",
    "sourceURL": f"https://github.com/{repo}/releases/latest/download/source.json",
    "subtitle": "Compress photos and videos on iPhone",
    "website": f"https://github.com/{repo}",
    "iconURL": icon,
    "apps": [{
        "name": info.get("CFBundleDisplayName") or info.get("CFBundleName", "Squeeze"),
        "bundleIdentifier": info["CFBundleIdentifier"],
        "developerName": owner,
        "subtitle": "Compress photos and videos",
        "localizedDescription": (
            "Squeeze makes smaller copies of the photos and videos in your library, on this iPhone. "
            "It keeps dates, places and camera details, and only keeps a copy when it's at least 10% smaller. "
            "Originals stay until you choose to remove them."
        ),
        "iconURL": icon,
        "category": "utilities",
        "screenshotURLs": [],
        "versions": [entry] + history,
        # Older sideloading apps read the latest version from these fields.
        "version": version,
        "versionDate": date,
        "versionDescription": notes,
        "downloadURL": download_url,
        "size": size,
        "appPermissions": {"entitlements": [], "privacy": privacy},
    }],
    "news": [],
}

json.dump(source, sys.stdout, indent=2, ensure_ascii=False)
print()
