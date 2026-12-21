#!/usr/bin/env python3
"""Set a unique identifier for a fresh checkout before signing in Xcode."""

from pathlib import Path
import re
import sys

root = Path(__file__).resolve().parents[1]
example = "dev.example.foyer"
if len(sys.argv) != 2 or not re.fullmatch(r"[a-zA-Z][a-zA-Z0-9-]*(?:\.[a-zA-Z0-9-]+){2,}", sys.argv[1]):
    sys.exit("Use a unique reverse domain, for example python3 Tools/set-identity.py me.alex.foyer")
identifier = sys.argv[1]
if identifier == example:
    sys.exit("Pick an identifier of your own.")
targets = [
    "App/Foyer.entitlements", "App/Kids.swift", "Core/Account.swift", "Core/Seerr.swift",
    "Foyer.xcodeproj/project.pbxproj", "Shared/ShelfSnapshot.swift", "Shared/Watching.swift",
    "Tools/install-tv.sh", "TopShelf/Shelf.entitlements", "project.yml",
]
source = {root / name: (root / name).read_text() for name in targets}
if any(example not in text for text in source.values()):
    sys.exit("One or more identifiers already changed. No files written. Use a fresh copy or check your settings.")
for path, text in source.items():
    path.write_text(text.replace(example, identifier))
print(f"Use group.{identifier} for Foyer and FoyerShelf. Choose your signing team in Xcode.")
