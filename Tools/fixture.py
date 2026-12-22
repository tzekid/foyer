"""Loopback fixture with no tracker or filesystem operations for the acquisition journey."""

import json
import os
from http.server import BaseHTTPRequestHandler, HTTPServer
from urllib.parse import urlsplit, parse_qs


class Fixture(BaseHTTPRequestHandler):
    fail_series_page = False
    freed = False
    accepted = False
    title = dict(
        id="sample",
        title="Sample",
        media_type="series",
        year=2026,
        releases=[
            dict(
                selection="sample:1",
                release="Sample S01",
                size_gb=18.4,
                season_group="1",
                scope="Season 1",
                seeders=20,
                freeleech=True,
            )
        ],
    )

    def reply(self, body, status=200, *, cookie=False):
        data = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        if cookie:
            self.send_header("Set-Cookie", "connect.sid=local-only; HttpOnly; Path=/")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    requested = False

    def seerr(self, loc):
        if self.headers.get("Authorization"):
            return self.reply({}, 403)
        data = (
            json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            if self.command == "POST" and self.headers.get("Content-Length", "0") != "0"
            else None
        )
        route = loc.path.removeprefix("/api/v1/")
        if route == "auth/local" and data and data.get("email") == "test@example.invalid":
            Fixture.requested = False
            return self.reply({}, cookie=True)
        if self.headers.get("Cookie") != "connect.sid=local-only":
            return self.reply({}, 401)
        if route == "auth/logout":
            return self.reply({})
        item = {"mediaType": "tv", "id": 9, "name": "Quiet Season", "firstAirDate": "2026-01-01"}
        if route in {"discover/trending", "discover/tv", "search"}:
            return self.reply({"results": [item]})
        if route == "tv/9/recommendations":
            return self.reply({"results": [{"mediaType": "movie", "id": 22, "title": "Night Window"}]})
        if route == "tv/9":
            info = {"status": 4, "seasons": [{"seasonNumber": 1, "status": 5}]}
            if Fixture.requested:
                info["seasons"].append({"seasonNumber": 2, "status": 3})
                info["downloadStatus"] = [
                    {"downloadId": "a", "size": 300, "sizeLeft": 120},
                    {"downloadId": "a", "size": 300, "sizeLeft": 120},
                    {"downloadId": "b", "size": 100, "sizeLeft": 20},
                ]
            # Seerr's TV detail response takes its media type from the route.
            return self.reply({
                "id": item["id"], "name": item["name"], "firstAirDate": item["firstAirDate"],
                "overview": "Episodes from the archive.", "genres": [{"id": 99, "name": "Documentary"}],
                "numberOfSeasons": 2, "numberOfEpisodes": 24, "voteAverage": 8.3,
                "seasons": [{"seasonNumber": 1, "episodeCount": 12}, {"seasonNumber": 2, "episodeCount": 12}],
                "mediaInfo": info,
            })
        if (
            route == "request"
            and data == {"mediaId": 9, "mediaType": "tv", "seasons": [2]}
            and not Fixture.requested
        ):
            Fixture.requested = True
            return self.reply({"status": 2})
        return self.reply({}, 409)

    # A disposable in-memory rendezvous for two simulator processes. The only
    # sign-in code is made by the test Jellyfin server running on loopback.
    phase = "waiting"
    # Each test account owns an isolated, in-memory transfer queue.
    transfers = {}

    def archive(self, auth, endpoint, data):
        if auth not in {"FoyerTV downloads-cloud", "FoyerTV downloads-space", "FoyerTV fixture-cloud", "FoyerTV fixture-space"}:
            return self.reply({}, 403)
        state = self.transfers.setdefault(auth, dict(enabled=True, pinned=True, status="archived"))
        pins = [dict(id="f"*24, title="Sample show", kind="series")] if state["pinned"] else []
        policy = dict(enabled=state["enabled"], pins=pins, reason="")
        providers = dict(google=True, icloud=True, awake=False)
        space = dict(total=100000000000, floor=10000000000, free=20000000000, reserved=1000000000)
        cloud = dict(title="Open Water", year=2024, kind="movie", scope="Movie", status=state["status"],
                     id="a"*32, image=False, amount=3000000000, need=3100000000, done=0,
                     shortfall=0, after=15900000000, can_restore=True, direction="up", provider="google")
        if state["status"] == "downloading":
            cloud.update(direction="down", done=1200000000, busy=1)
        if self.command == "GET" and endpoint == "archive":
            rows = [cloud, cloud | dict(title="Sample show", kind="episode", scope="S01E01 · Pilot",
                                        status="archived", id="b"*32, amount=22000000000, need=22100000000,
                                        shortfall=13100000000, can_restore=False, direction="up", provider="icloud")]
            if state.get("moved"):
                rows.append(cloud | dict(id="c"*32, title="Archive test", status="uploading", direction="up"))
            if auth in {"FoyerTV fixture-space", "FoyerTV downloads-space"}:
                rows.insert(0, cloud | dict(id="d"*32, title="Movie 2", status="backed", direction="copy", local_item="grid1"))
                return self.reply(dict(items=rows, space=space, providers=providers | dict(awake=True), policy=policy,
                    room=state.get("request"), backup=dict(enabled=state.get("backup", False), threshold=80, pending=2)))
            return self.reply(dict(items=rows, space=space, providers=providers, policy=policy))
        if self.command == "GET" and endpoint == "archive/context/" + "1"*32:
            row = dict(id="2"*32, series="1"*32, season="3"*32, seasonNumber=1, episode=1,
                       title="Pilot", image=False, year=2024, scope="S01E01 · Pilot", archive="b"*32, status="archived")
            return self.reply(dict(id="f"*24, title="Sample show", kind="series", pinned=state["pinned"], episodes=[row]))
        if self.command != "POST":
            return self.reply({}, 404)
        if endpoint == "archive/preview" and data == {"item_id": "1"*32}:
            return self.reply(dict(token="d"*48, title="Sample show", scope="Full series", kind="series",
                                   amount=3400000000, need=3500000000, reclaimable_bytes=3700000000,
                                   count=3, notes=["Stops seeding one download."], providers=providers,
                                   pinned=state["pinned"], projected_shortfall=0))
        if endpoint == "archive/room-preview" and (data.get("archive") == "b"*32 or data.get("selection")):
            return self.reply(dict(need=22100000000, free=20000000000, floor=10000000000,
                shortfall=13100000000, remaining=10900000000,
                plan=[dict(name="Watched film", saving=14000000000, backed=True)]))
        if data.get("confirmed") is not True:
            return self.reply({}, 400)
        if endpoint == "archive/backup":
            state["backup"] = data["enabled"]
            return self.reply(dict(enabled=state["backup"], threshold=80))
        if endpoint == "archive/restore" and data.get("id") == "b"*32 and data.get("make_room") is True:
            state["request"] = dict(id="c"*32, kind="restore", name="Sample show", status="waiting",
                archive="b"*32, planned=["Watched film"], next="Watched film", shortfall=13100000000)
            return self.reply(dict(making_room=True, request="c"*32, hash="b"*32), 202)
        if endpoint == "archive/room-cancel" and data.get("id") == "c"*32:
            state["request"] = None
            return self.reply(dict(cancelled=True))
        if endpoint == "archive/move" and data.get("token") == "d"*48 and data.get("provider") == "google":
            state["moved"] = True
            return self.reply(dict(id="c"*32, status="queued"), 202)
        if endpoint == "archive/pin" and data.get("storage_id") == "f"*24:
            state["pinned"] = data["pinned"]
            return self.reply(policy | dict(pins=[]))
        if endpoint == "archive/policy":
            state["enabled"] = data["enabled"]
            return self.reply(policy | dict(enabled=state["enabled"]))
        if data.get("id") != "a"*32:
            return self.reply({}, 409)
        if endpoint == "archive/restore" and state["status"] == "archived":
            state["status"] = "downloading"
        elif endpoint == "archive/cancel" and state["status"] == "downloading":
            state["status"] = "archived"
        else:
            return self.reply({}, 409)
        return self.reply(dict(id="a"*32, status=state["status"]), 202)

    def log_message(self, format, *args):
        pass

    def serve(self):
        if self.command == "POST" and urlsplit(self.path).path == "/QuickConnect/Initiate":
            return self.reply({"Secret": "test-session", "Code": "654321", "Authenticated": False})
        if self.command == "GET" and urlsplit(self.path).path == "/QuickConnect/Connect":
            return self.reply({"Authenticated": False})
        if self.path == "/pair" and os.environ.get("FOYER_HANDOFF") == "1":
            if self.command == "POST":
                n=int(self.headers.get("Content-Length",0))
                if n<1 or n>20: return self.reply({},400)
                value=self.rfile.read(n).decode("ascii")
                if not value.isalnum():return self.reply({},400)
                Fixture.phase=value
            return self.reply(Fixture.phase)

        if self.path.startswith("/api/v1/"):
            return self.seerr(urlsplit(self.path))
        auth = self.headers.get("Authorization", "")
        loc = urlsplit(self.path)
        if self.command == "GET" and auth.startswith("MediaBrowser ") and "Token=downloads" in auth:
            if loc.path == "/Users/Me":
                return self.reply({"Id": "viewer", "Name": "Home"})
            def film(index):
                return dict(Id="film" if index == 0 else f"grid{index}",
                            Name=f"Movie {index + 1}", Type="Movie", ProductionYear=2025)
            if loc.path in ("/Items/series0", "/Items/series1", "/Items/series2"):
                key = loc.path.split("/")[-1]
                return self.reply(dict(Id=key, Name=f"Show {int(key[-1])+1}", Type="Series"))
            if loc.path == "/Shows/series1/Seasons":
                rows = [dict(Id=f"season{i}", Name=f"Season {i}", Type="Season",
                             SeriesId="series1", IndexNumber=i) for i in range(1, 13)]
                return self.reply({"Items": rows, "TotalRecordCount": len(rows)})
            if loc.path == "/Shows/series2/Seasons":
                return self.reply({"Items": [], "TotalRecordCount": 0})
            if loc.path in ("/Shows/series1/Episodes", "/Shows/series2/Episodes"):
                key = loc.path.split("/")[2]
                season = parse_qs(loc.query).get("seasonId", [""])[0]
                # The first season has no playable copies. A later one still has two.
                base = dict(Type="Episode", SeriesId=key, ParentIndexNumber=2, IndexNumber=1)
                rows = [dict(base, Id="only", Name="Episode 1"),
                        dict(base, Id="duplicate", Name="Alternate", Tags=["Alternate of S02E01"], IndexNumber=3),
                        dict(base, Id="missing", Name="Placeholder", IsPlaceHolder=True, IndexNumber=4)]
                if key == "series1":
                    rows.append(dict(base, Id="second", Name="Episode 2", IndexNumber=2))
                    if season and season != "season2":
                        rows = []
                return self.reply({"Items": rows, "TotalRecordCount": len(rows)})
            if loc.path == "/Shows/series0/Seasons":
                return self.reply({"Items": [], "TotalRecordCount": 0, "StartIndex": 0})
            if loc.path == "/Shows/series0/Episodes":
                rows = [dict(Id=f"part{i}", Name=f"Episode {i}", Type="Episode",
                             RunTimeTicks=6000000000, SeriesName="Show 1", SeriesId="series0",
                             IndexNumber=i, ParentIndexNumber=1, Tags=["Era · Early" if i <= 194 else "Era · Later"], UserData=dict(
                                 Key=str(i), Played=i < 171, PlaybackPositionTicks=600000000 if i == 171 else 0))
                        for i in range(1, 390)]
                return self.reply({"Items": rows, "TotalRecordCount": len(rows), "StartIndex": 0})
            if loc.path.startswith("/Items/grid") and loc.path[11:].isdigit():
                return self.reply(film(int(loc.path[11:])))
            if loc.path.endswith("/Similar"):
                return self.reply({"Items": [], "TotalRecordCount": 0, "StartIndex": 0})
            if loc.path in {"/UserItems/Resume", "/Shows/NextUp", "/Items"}:
                data = []
                request = parse_qs(loc.query)
                if loc.path == "/Items" and request.get("searchTerm") == ["none"]:
                    return self.reply({"Items": [], "TotalRecordCount": 0, "StartIndex": 0})
                if loc.path == "/Items" and request.get("searchTerm") == ["overlap"]:
                    start = int(request.get("startIndex", ["0"])[0])
                    limit = int(request.get("limit", ["60"])[0])
                    ids = list(range(126))
                    if start == 60 and limit == 60:
                        ids[60:70] = ids[:10]
                    rows = [dict(Id=f"ep{i}", Name=f"Match {i}", Type="Episode", IndexNumber=i+1)
                            for i in ids[start:start + limit]]
                    return self.reply({"Items": rows, "TotalRecordCount": 126, "StartIndex": start})
                if loc.path == "/Items" and request.get("searchTerm") == ["broad"]:
                    start = int(request.get("startIndex", ["0"])[0])
                    limit = int(request["limit"][0])
                    ids = list(range(min(324, 3 * limit)))
                    if limit == 60:
                        ids = ids[120:] + ids[:120]
                    rows = [dict(Id=f"ep{i}", Name=f"Match {i}", Type="Episode", IndexNumber=i+1)
                            for i in ids[start:start + limit]]
                    return self.reply({"Items": rows, "TotalRecordCount": len(ids), "StartIndex": start})
                if loc.path == "/Items" and request.get("searchTerm") in (["film"], ["show"]):
                    start = int(request.get("startIndex", ["0"])[0])
                    limit = int(request.get("limit", ["60"])[0])
                    if "Episode" in request.get("includeItemTypes", [""])[0]:
                        total = 132
                        data = [dict(Id=f"episode{i}", Name=f"Episode {i+1}", Type="Episode",
                                     SeriesName="Film club", IndexNumber=i+1, ParentIndexNumber=1)
                                for i in range(start, min(start+limit, total))]
                    else:
                        total = 6 if request["searchTerm"] == ["film"] else 18
                        data = [dict(Id=f"local{i}", Name=f"Film {i+1}", Type="Movie", ProductionYear=2000+i)
                                for i in range(start, min(start+limit, total))]
                    return self.reply({"Items": data, "TotalRecordCount": total, "StartIndex": start})
                if loc.path == "/Items" and request.get("includeItemTypes") == ["Series"]:
                    start = int(request.get("startIndex", ["0"])[0])
                    limit = int(request.get("limit", ["12"])[0])
                    if start == 0:
                        Fixture.fail_series_page = True
                    elif Fixture.fail_series_page:
                        Fixture.fail_series_page = False
                        return self.reply({}, 503)
                    rows = [dict(Id=f"series{i}", Name=f"Show {i+1}", Type="Series")
                            for i in range(start, min(start + min(limit, 12), 24))]
                    return self.reply({"Items": rows, "TotalRecordCount": 24, "StartIndex": start})
                if loc.path == "/Items" and "Movie" in request.get("includeItemTypes", []):
                    start = int(request.get("startIndex", ["0"])[0])
                    end = min(start + int(request.get("limit", ["78"])[0]), 180)
                    return self.reply({"Items": [film(i) for i in range(start, end)],
                                       "TotalRecordCount": 180, "StartIndex": start})
                return self.reply({"Items": data, "TotalRecordCount": len(data), "StartIndex": 0})
            if loc.path == "/Items/Filters2":
                return self.reply({"Genres": []})
        if loc.path.startswith("/filelist/api/archive"):
            payload = json.loads(self.rfile.read(int(self.headers["Content-Length"]))) if self.command == "POST" else {}
            return self.archive(auth, loc.path.removeprefix("/filelist/api/"), payload)
        queue = auth == "FoyerTV downloads-queue"
        downloads = (self.command == "GET" and auth in {"FoyerTV downloads", "FoyerTV downloads-cloud", "FoyerTV downloads-space"}) or (queue and (
            self.command == "GET" or loc.path in {"/filelist/api/download/cancel-preview", "/filelist/api/storage/preview"}))
        if not downloads and auth != "FoyerTV fixture":
            return self.reply({}, 401)
        endpoint = loc.path.removeprefix("/filelist/api/")
        params = parse_qs(loc.query)
        data = (
            json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            if self.command == "POST"
            else {}
        )
        if (
            endpoint == "tv/source"
            and params.get("item") == ["test"]
            and params.get("source") == ["version"]
        ):
            window = {"start_ms": 10400, "end_ms": 15100} if params.get("seek_ms") == ["12000"] else None
            return self.reply(
                dict(
                    state="ready",
                    duration_ticks=500000000,
                    buffered_bytes=24000,
                    total_bytes=100000,
                    window=window,
                )
            )
        if endpoint == "catalog" and params.get("cursor") == ["next"]:
            return self.reply({"movies": [self.title, self.title | {"id": "second", "title": "Sample II"}]})
        if endpoint == "movie" and params.get("id") == ["expired"]:
            return self.reply(
                self.title
                | {"id": "expired", "releases": [self.title["releases"][0] | {"selection": "replacement"}]}
            )
        if downloads:
            seasons = dict(
                id="seasons", title="Multiple seasons", media_type="series", year=2025,
                overview="Two seasons with different release sizes.", genre="Documentary",
                releases=[dict(selection=f"part-{n}", release=f"Season {n} · 1080p", size_gb=3.0*n,
                               season_group=str(n), scope=f"Season {n}", seeders=7,
                               profile=dict(label="1080p", codec="H.264")) for n in (1, 2)])
            if endpoint == "catalog" and params.get("q") == ["none"]:
                return self.reply({"movies": []})
            if endpoint == "catalog" and params.get("q") in (["film"], ["show"]):
                return self.reply({"movies": [self.title | {"id": "result", "title": "Film series"}]})
            if endpoint == "movie" and params.get("id") == ["result"]:
                return self.reply(self.title | {"id": "result", "title": "Film series",
                                               "overview": "This overview arrived after the results."})
            if endpoint == "catalog":
                return self.reply({"movies": [self.title, seasons]})
            if endpoint == "movie" and params.get("id") == ["seasons"]:
                return self.reply(seasons)
            if endpoint == "contents" and params.get("selection") in (["part-1"], ["part-2"]):
                return self.reply({"episode_count": 8, "video_count": 8})
        if endpoint == "catalog" and params.get("q") == ["sample"]:
            Fixture.freed = Fixture.accepted = False
            return self.reply({"movies": [self.title]})
        if endpoint == "movie" and params.get("id") == ["sample"]:
            return self.reply(self.title)
        if endpoint == "contents" and params.get("selection") == ["sample:1"]:
            return self.reply({"episode_count": 389})
        if endpoint == "jobs":
            jobs = (
                [
                    dict(
                        hash="job",
                        title="Sample",
                        media_type="series",
                        progress_percent=15.0,
                        stream={"watch": {"id": "episode"}},
                    )
                ]
                if self.accepted
                else []
            )
            if downloads:
                # The single completed job has no secondary action beside Play.
                jobs = [dict(hash="ready", title="Night Ferry", media_type="movie",
                             progress_percent=100, available={"id": "film"}, state="Seeding")]
                if queue:
                    jobs.extend([
                        dict(hash="job", title="Season 2", media_type="series", progress_percent=41.5,
                             download_bytes_per_second=3650000, eta_seconds=360, release="Season 2 · 1080p"),
                        dict(hash="pending", title="Importing", media_type="movie", progress_percent=100),
                    ])
                    jobs.extend(dict(hash=f"ready{i}", title=f"Movie {i}", media_type="movie",
                                     progress_percent=100, available={"id": f"grid{i}"}, state="Seeding",
                                     ratio=1.5, seeding_seconds=3600 * (100 + i), release="1080p · H.264")
                                for i in range(3, 18))
            return self.reply(
                dict(
                    jobs=jobs,
                    can_manage_storage=True,
                    can_cancel_downloads=True,
                    watch_downloads_enabled=True,
                    available_gb=30.3,
                    downloadable_gb=19.6 if self.freed and not downloads else 15.5,
                    reserved_pending_bytes=0,
                )
            )
        if queue and endpoint == "storage/preview" and data == {"id": "part1"}:
            return self.reply(dict(title="Sample show", scope="Season 1", expires_in_seconds=600,
                                   notes=["Other seasons stay in the library."], token="review-only",
                                   reclaimable_bytes=5100000000))
        if endpoint == "storage":
            series = [
                dict(id="show", kind="series", title="Sample show", scope="Full series",
                     deletable=True, reclaimable_bytes=9500000000, stored_bytes=9500000000),
                dict(id="part1", kind="season", parent="show", title="Sample show", scope="Season 1",
                     deletable=True, reclaimable_bytes=5100000000, stored_bytes=5100000000),
                dict(id="part2", kind="season", parent="show", title="Sample show", scope="Season 2",
                     deletable=True, reclaimable_bytes=4400000000, stored_bytes=4400000000),
            ] if queue else []
            return self.reply(
                dict(
                    items=series + [
                        dict(
                            id="old",
                            title="Old",
                            scope="Film",
                            deletable=True,
                            reclaimable_bytes=4100000000,
                            stored_bytes=4100000000,
                        )
                    ],
                    free_bytes=26000000000,
                    used_bytes=373000000000,
                    total_bytes=399000000000,
                )
            )
        if (endpoint == "storage/preview" and data == {"id": "old"} and not self.freed) or (
            endpoint == "download/cancel-preview" and data == {"hash": "job"} and (self.accepted or queue)
        ):
            return self.reply(
                dict(
                    title="Season 2" if queue else "Review",
                    scope="One download",
                    expires_in_seconds=600,
                    notes=["Stops seeding this release."],
                    token="remove" if endpoint == "storage/preview" else "cancel",
                    reclaimable_bytes=4100000000,
                )
            )
        if (
            endpoint == "storage/delete"
            and data == {"token": "remove", "confirmed": True}
            and not self.freed
        ):
            Fixture.freed = True
            return self.reply({"deleted": True})
        if (
            endpoint == "download"
            and self.freed
            and not self.accepted
            and data == dict(movie="sample", selection="sample:1", confirmed=True, watch=True, season="1")
        ):
            Fixture.accepted = True
            return self.reply({"hash": "job"})
        if (
            endpoint == "download/cancel"
            and data == {"token": "cancel", "confirmed": True}
            and self.accepted
        ):
            Fixture.accepted = False
            return self.reply({"deleted": True})
        return self.reply({}, 409)

    do_GET = do_POST = serve


if __name__ == "__main__":
    HTTPServer(("127.0.0.1", 18887), Fixture).serve_forever()
