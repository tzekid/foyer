"""Initialize a new, loopback-only Jellyfin for the silent simulator tests."""

import json
import os
from pathlib import Path
import secrets
import time
from urllib.parse import urlencode
from urllib.request import build_opener, ProxyHandler, Request

base = "http://127.0.0.1:18886"
local = build_opener(ProxyHandler({}))


def api(route, body=None, token=None, **params):
    header = 'MediaBrowser Client="Lab", Device="Sim", DeviceId="foyer-setup", Version="1.0"'
    if token:
        header += ', Token="' + token + '"'
    req = Request(
        base + route + ("?" + urlencode(params) if params else ""),
        data=json.dumps(body).encode() if body is not None else None,
        headers={"Authorization": header, "Content-Type": "application/json"},
    )
    with local.open(req, timeout=15) as result:
        response = result.read()
        return json.loads(response) if response else None


for _ in range(90):
    try:
        version = api("/System/Info/Public")
        if version and "Version" in version:
            break
        time.sleep(1)
    except OSError:
        time.sleep(1)
else:
    raise SystemExit("Local Jellyfin did not start")

if version["Version"] != "12.3.0" or version.get("StartupWizardCompleted", True):
    raise SystemExit("Refusing to configure an existing or non-lab server")

password = secrets.token_urlsafe(24)
api("/Startup/Configuration")
api(
    "/Startup/Configuration",
    dict(UICulture="en-US", MetadataCountryCode="US", PreferredMetadataLanguage="en"),
)
api("/Startup/User")
api("/Startup/User", dict(Name="Setup", Password=password))
api("/Startup/RemoteAccess", dict(EnableRemoteAccess=True, EnableAutomaticPortMapping=False))
api("/Startup/Complete", {})
admin = api("/Users/AuthenticateByName", dict(Username="Setup", Pw=password))["AccessToken"]
config = api("/System/Configuration", token=admin)
config.update(MinResumeDurationSeconds=5, MinResumePct=1)
api("/System/Configuration", config, admin)
api("/Users/New", dict(Name="FoyerLab"), admin)
options = dict(
    PathInfos=[dict(Path="/lab/media")],
    EnableRealtimeMonitor=False,
    EnableInternetProviders=False,
    TypeOptions=[
        dict(
            Type="Movie",
            MetadataFetchers=[],
            ImageFetchers=[],
            ImageFetcherOrder=[],
            MetadataFetcherOrder=[],
        )
    ],
)
api(
    "/Library/VirtualFolders",
    dict(LibraryOptions=options),
    admin,
    name="Movies",
    collectionType="movies",
    refreshLibrary="true",
)
for iteration in range(90):
    if iteration in (4, 20):
        api("/Library/Refresh", {}, admin)
    rows = api(
        "/Items",
        token=admin,
        includeItemTypes="Movie",
        recursive="true",
        fields="MediaSources,MediaStreams",
    )["Items"]
    titles = {item["Name"].split(" ")[0] for item in rows}
    if {"Offset", "Pattern"}.issubset(titles) and any(
        t.get("IsExternal") for m in rows for t in m.get("MediaStreams", [])
    ):
        break
    time.sleep(1)
else:
    raise SystemExit("The lab did not index both fixture files and the SRT")

# A long single-season collection is cheap to model using private stream pointers.
# The shared 95-second test pattern has silent audio and never leaves this network.
root = Path(os.environ["FOYER_LAB"]) / "series" / "Quiet Season (2026)" / "Season 01"
root.mkdir(parents=True, exist_ok=True)
for number in range(1, 390):
    stem = f"Quiet Season S01E{number:03d} - Episode {number:03d}"
    (root / (stem + ".strm")).write_text("http://127.0.0.1:18877/offset.mkv\n")
    (root / (stem + ".nfo")).write_text(
        f"<episodedetails><title>Episode {number:03d}</title><season>1</season><episode>{number}</episode><runtime>2</runtime></episodedetails>"
    )
# Different season lengths make a series-wide queue distinguishable from either season.
for season, count in [(1, 2), (2, 3)]:
    folder = root.parent.parent / "Two Seasons (2025)" / f"Season {season:02d}"
    folder.mkdir(parents=True, exist_ok=True)
    for episode in range(1, count + 1):
        stem = f"Two Seasons S{season:02d}E{episode:02d} - Part {episode}"
        (folder / (stem + ".strm")).write_text("http://127.0.0.1:18877/offset.mkv\n")
        (folder / (stem + ".nfo")).write_text(
            f"<episodedetails><title>Part {episode}</title><season>{season}</season><episode>{episode}</episode></episodedetails>"
        )
tv = dict(
    PathInfos=[dict(Path="/lab/series")],
    EnableRealtimeMonitor=False,
    EnableInternetProviders=False,
    TypeOptions=[
        dict(
            Type=kind, MetadataFetchers=[], ImageFetchers=[], ImageFetcherOrder=[], MetadataFetcherOrder=[]
        )
        for kind in ["Series", "Season", "Episode"]
    ],
)
api(
    "/Library/VirtualFolders",
    dict(LibraryOptions=tv),
    admin,
    name="Television",
    collectionType="tvshows",
    refreshLibrary="true",
)
for attempt in range(155):
    if attempt in (3, 30):
        api("/Library/Refresh", {}, admin)
    batch = api("/Items", token=admin, includeItemTypes="Episode", recursive="true", limit=1)
    if batch.get("TotalRecordCount") == 394:
        break
    time.sleep(1)
else:
    raise SystemExit("Season has not finished indexing")
print("Long season indexed")
folders = api("/Library/VirtualFolders", token=admin)
account = api("/Users/New", {"Name": "FoyerRestricted"}, admin)
policy = api("/Users/" + account["Id"], token=admin)["Policy"]
policy.update(
    IsAdministrator=False,
    EnableAllFolders=False,
    EnabledFolders=[next(f["ItemId"] for f in folders if f["Name"] == "Movies")],
    EnableContentDeletion=False,
    EnableRemoteControlOfOtherUsers=False,
)
api("/Users/" + account["Id"] + "/Policy", policy, admin)
