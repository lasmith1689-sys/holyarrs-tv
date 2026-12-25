"""Stand-in for HolyArrs (and the RTX 4K server) so the simulator screen check runs without the PC.

    python3 ci/mock_server.py <fixtures dir> <port>

Serves /api/v1/* from ci/fixtures/*.json, with HolyArrs' sign-in rules: POST /auth/login sets the session
cookie and answers the CSRF token; every other /api/v1 call needs the cookie, and state-changing calls need
X-CSRF-Token too (403 otherwise, like HolyArrs). Pictures (/api/v1/artwork/...) are generated solid-colour
PNGs. RTX routes (/library, /play, /stop) answer from rtx_library.json. Every request is logged to
<fixtures dir>/requests.log with its status, so the run shows what the app called.
"""
import base64
import hashlib
import json
import struct
import time
import sys
import zlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlparse

HERE = Path(__file__).resolve().parent / "fixtures"
OUT = Path(sys.argv[1]) if len(sys.argv) > 1 else Path("/tmp/fixtures")
PORT = int(sys.argv[2]) if len(sys.argv) > 2 else 8799
OUT.mkdir(parents=True, exist_ok=True)
LOG = OUT / "requests.log"
TOKEN = "session-token-for-tests"
CSRF = "csrf-token-for-tests"
NAME, PASSWORD = "luke", "test-password-1"


def png(w, h, rgb):
    raw = b"".join(b"\x00" + bytes(rgb) * w for _ in range(h))
    def chunk(t, d):
        return struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d) & 0xFFFFFFFF)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b"")


def crest(size, rgb):
    """A filled circle on a clear background (a stand-in team crest)."""
    r = size / 2
    rows = []
    for y in range(size):
        row = bytearray(b"\x00")
        for x in range(size):
            inside = (x - r + 0.5) ** 2 + (y - r + 0.5) ** 2 <= (r - 1) ** 2
            row += bytes(rgb) + (b"\xff" if inside else b"\x00")
        rows.append(bytes(row))
    def chunk(t, d):
        return struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d) & 0xFFFFFFFF)
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", size, size, 8, 6, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(b"".join(rows), 9)) + chunk(b"IEND", b""))


def fixture(name):
    p = HERE / f"{name}.json"
    return json.loads(p.read_text()) if p.exists() else None


# GET routes: path (after /api/v1/) -> fixture name. Longest prefix wins for templated ids.
GETS = {
    "auth/me": "me",
    "home": "home",
    "explore/head": "explore_head",
    "explore/tail": "explore_tail",
    "explore/genre-row": "genre_row",
    "explore/genre": "genre",
    "explore/music": "explore_music",
    "search/suggest": "suggest",
    "search": "search_plain",
    "asks": "asks",
    "needs-decision": "needs_decision",
    "downloads/view": "downloads",
    "calendar": "calendar",
    "titles/lookup": "titles_lookup",
    "shows/lookup": "shows_lookup",
    "people/search": "people_search",
}


SPORTARR_KEY = "sportarr-key-for-tests"
F1_FILE = "Formula 1 - s2026e47 - Las Vegas Grand Prix - Race - 1080p.mkv"


def iso(days, hour=None):
    """A date `days` from today: a set start time (UTC) when hour is given, else Sportarr's date-only midnight."""
    t = time.gmtime(time.time() + days * 86400)
    return time.strftime("%Y-%m-%dT", t) + (f"{hour:02d}:00:00Z" if hour is not None else "00:00:00Z")


def art(name, wide=True):
    return f"http://127.0.0.1:{PORT}/api/v1/artwork/sport/{name}/{'w780' if wide else 'w342'}.png"


def sport_leagues():
    def lg(i, name, sport, fmt, monitored, events, upcoming):
        return {"id": i, "externalId": f"lg-{i:06d}", "name": name, "sport": sport, "sportFormat": fmt,
                "monitored": monitored, "monitorType": "Future" if monitored else "None", "eventCount": events,
                "upcomingCount": upcoming, "fileCount": 1 if i == 1 else 0, "logoUrl": art(f"logo{i}", False),
                "posterUrl": None, "bannerUrl": art(f"banner{i}"), "monitoredTeams": []}
    return [lg(1, "Formula 1", "Motorsport", "EventSport", True, 120, 6), lg(2, "NFL", "Football", "TeamvsTeam", False, 0, 0),
            lg(3, "English Premier League", "Soccer", "TeamvsTeam", False, 0, 0), lg(4, "PGA Tour", "Golf", "EventSport", False, 48, 4)]


def sport_events():
    def ev(i, lid, league, title, date, sport, monitored=False, home=None, away=None, file=None, venue=None):
        return {"id": i, "leagueId": lid, "leagueName": league, "leagueLogoUrl": art(f"logo{lid}", False), "title": title,
                "eventDate": date, "sport": sport, "venue": venue, "homeTeamName": home, "awayTeamName": away,
                "thumbUrl": art(f"event{i}"), "monitored": monitored, "hasFile": file is not None,
                "filePath": f"D:\\Sports\\Formula 1\\Season 2026\\{file}" if file else None, "files": [],
                "status": "scheduled", "homeScore": 27 if home else None, "awayScore": 24 if home else None}
    return [
        ev(1, 1, "Formula 1", "Las Vegas Grand Prix - Race", iso(-1, 4), "Motorsport", True, file=F1_FILE, venue="Las Vegas Strip Circuit"),
        ev(2, 1, "Formula 1", "Las Vegas Grand Prix - Qualifying", iso(-2, 4), "Motorsport", True,
           file="Formula 1 - s2026e46 - Las Vegas Grand Prix - Qualifying - 1080p.mkv", venue="Las Vegas Strip Circuit"),
        ev(3, 2, "NFL", "Philadelphia Eagles vs New York Giants", iso(1, 18), "Football", True,
           home="New York Giants", away="Philadelphia Eagles", venue="MetLife Stadium"),
        ev(4, 3, "English Premier League", "Arsenal vs Chelsea", iso(2, 16), "Soccer", home="Arsenal", away="Chelsea", venue="Emirates Stadium"),
        ev(5, 4, "PGA Tour", "The RSM Classic - Round 1", iso(3), "Golf", venue="Sea Island"),
        ev(6, 1, "Formula 1", "Qatar Grand Prix - Race", iso(7, 16), "Motorsport", True, venue="Lusail International Circuit"),
    ]


# Stand-in teams (the PC's /tv/teams answers ESPN's real lists): abbr, short name, colour, second colour, names.
TEAMS = {
    "NFL": [("CHI", "Bears", "0b1c3a", "e64100", ["chicago bears", "bears"]), ("NO", "Saints", "d3bc8d", "000000", ["new orleans saints", "saints"]),
            ("TEN", "Titans", "4b92db", "002a5c", ["tennessee titans", "titans"]), ("DAL", "Cowboys", "002a5c", "b0b7bc", ["dallas cowboys", "cowboys"]),
            ("LV", "Raiders", "000000", "a5acaf", ["las vegas raiders", "raiders"]), ("DEN", "Broncos", "0a2343", "fc4c02", ["denver broncos", "broncos"]),
            ("PHI", "Eagles", "06424d", "a5acaf", ["philadelphia eagles", "eagles"]), ("NYG", "Giants", "003c7f", "a6192e", ["new york giants", "giants"])],
    "Premier League": [("LIV", "Liverpool", "d11317", "ffffff", ["liverpool"]), ("MAN", "Man Utd", "da020e", "ffe500", ["manchester united", "man united", "man utd"]),
                       ("ARS", "Arsenal", "e20520", "ffffff", ["arsenal"]), ("CHE", "Chelsea", "034694", "ffffff", ["chelsea"])],
}


def team(league, abbr):
    key = "nfl" if league == "NFL" else "epl"
    a, short, color, alt, names = next(t for t in TEAMS[league] if t[0] == abbr)
    return {"abbr": a, "name": names[0].title(), "short": short, "color": color, "alt": alt, "logo": f"/tv/teamlogo/{key}/{a.lower()}.png"}


def tv_event(i, title, league, start_h, mine=(), teams=None, feeds=()):
    """feeds: the game's other feeds after its own, as (quality or None); the PC ranks them best first."""
    s = time.time() + start_h * 3600
    own = str(9000 + i)
    others = [str(9000 + i + 100 * (n + 1)) for n in range(len(feeds) - 1)] if feeds else []
    e = {"id": own, "title": title, "league": league, "start": s, "end": s + 3.5 * 3600, "mine": list(mine), "alt": others}
    if feeds:
        e["feeds"] = [{"id": fid, "quality": q} for fid, q in zip([own] + others, feeds)]
    if teams:
        e["teams"] = [team(league, t) for t in teams]
    return e


# A short playable stream for the live player (2 s of a still picture, H.264 in MPEG-TS, made with ffmpeg), so the
# screen check can see what shows over a picture that is really playing. /tvs/<stream>/index.m3u8 lists it 90
# times (3 minutes).
SEGMENT = base64.b64decode("""
R0AREABC8CUAAcEAAP8B/wAB/IAUSBIBBkZGbXBlZwlTZXJ2aWNlMDF3fEPK////////////////////////////////////////////////////////
////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
//////////////////9HQAAQAACwDQABwQAAAAHwACqxBLL/////////////////////////////////////////////////////////////////////
////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
/////////////////////////////////////0dQABAAArASAAHBAADhAPAAG+EA8AAVvU1W////////////////////////////////////////////
////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
////////////////////////////////////////////////////////R0EAMAdQAAB7DH4AAAAB4AAAgIAFIQAH2GEAAAABCfAAAAABZ0LAHtoMP+8B
EAAAAwAQAAADAKDxYuoAAAABaM4EcgAAAQYF//9q3EXpvebZSLeWLNgg2SPu73gyNjQgLSBjb3JlIDE2NCByMzEwOCAzMWUxOWY5IC0gSC4yNjQvTVBF
Ry00IEFWQyBjb2RlYyAtIENvcHlsZWZ0IDIwMDMtMjAyMyAtIGh0dHA6Ly93d3cudmlkZW9sYW5HAQARLm9yZy94MjY0Lmh0bWwgLSBvcHRpb25zOiBj
YWJhYz0wIHJlZj0xIGRlYmxvY2s9MTotMzotMyBhbmFseXNlPTB4MToweDEgbWU9aGV4IHN1Ym1lPTIgcHN5PTEgcHN5X3JkPTIuMDA6MC43MCBtaXhl
ZF9yZWY9MCBtZV9yYW5nZT0xNiBjaHJvbWFfbWU9MSB0cmVsbGlzPTAgOHg4ZGN0PTAgY3FtPTAgZGVhZHpvbmU9MjEsMUcBABIxIGZhc3RfcHNraXA9
MSBjaHJvbWFfcXBfb2Zmc2V0PTAgdGhyZWFkcz0zIGxvb2thaGVhZF90aHJlYWRzPTEgc2xpY2VkX3RocmVhZHM9MCBucj0wIGRlY2ltYXRlPTEgaW50
ZXJsYWNlZD0wIGJsdXJheV9jb21wYXQ9MCBjb25zdHJhaW5lZF9pbnRyYT0wIGJmcmFtZXM9MCB3ZWlnaHRwPTAga2V5aW50PTEwIGtleWludF9tRwEA
E2luPTEgc2NlbmVjdXQ9NDAgaW50cmFfcmVmcmVzaD0wIHJjX2xvb2thaGVhZD0xMCByYz1jcmYgbWJ0cmVlPTEgY3JmPTMwLjAgcWNvbXA9MC42MCBx
cG1pbj0wIHFwbWF4PTY5IHFwc3RlcD00IGlwX3JhdGlvPTEuNDAgYXE9MToxLjIwAIAAAAFliIQFM5///wRRQABDz8cAAQao4AAgiycnJycnJycnJycn
XXXXXXXXXXXXX/xHAQA0QQD/////////////////////////////////////////////////////////////////////////////////////fDwWAoxQ
ABAKwhIAQcImAYSDoIzweGZ2tra2tra2tr48P/BVCjLAOFqDoIzweGZ6YKa6f//+CKL8ca1tbW1tbW1mYMNLTBjX+H8A4RBMETMghIja2tra2tra2v4c
f8iYJ66WlpaWlpaWlpaWuuuuuuuuuuuuvEdAABEAALANAAHBAAAAAfAAKrEEsv//////////////////////////////////////////////////////
////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
////////////////////////////////////////////////////R1AAEQACsBIAAcEAAOEA8AAb4QDwABW9TVb/////////////////////////////
////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
//////////////////////////////////////////////////////////////////////9HQQA1lxAAAJ40fgD/////////////////////////////
////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
//////////////////////////////////////////////8AAAHgAACAgAUhAAllAQAAAAEJ8AAAAAFBmiAUznAqwEdAABIAALANAAHBAAAAAfAAKrEE
sv//////////////////////////////////////////////////////////////////////////////////////////////////////////////////
////////////////////////////////////////////////////////////////////////////////////////////////////////////R1AAEgAC
sBIAAcEAAOEA8AAb4QDwABW9TVb/////////////////////////////////////////////////////////////////////////////////////////
////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
//////////9HQQA2lxAAAMFcfgD/////////////////////////////////////////////////////////////////////////////////////////
//////////////////////////////////////////////////////////////////////////////////////////////////////8AAAHgAACAgAUh
AAnxoQAAAAEJ8AAAAAFBmkAUznAqwEdAEREAQvAlAAHBAAD/Af8AAfyAFEgSAQZGRm1wZWcJU2VydmljZTAxd3xDyv//////////////////////////
////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
////////////////////////////////////////////////R0AAEwAAsA0AAcEAAAAB8AAqsQSy////////////////////////////////////////
////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
//////////////////////////////////////////////////////////////////9HUAATAAKwEgABwQAA4QDwABvhAPAAFb1NVv//////////////
////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
/////////////////////////////////////////////////////////////////////////////////////0dBADeXEAAA5IR+AP//////////////
////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
/////////////////////////////////////////////////////////////wAAAeAAAICABSEAC35BAAAAAQnwAAAAAUGaYBTOcCrAR0AAFAAAsA0A
AcEAAAAB8AAqsQSy////////////////////////////////////////////////////////////////////////////////////////////////////
////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
//////9HUAAUAAKwEgABwQAA4QDwABvhAPAAFb1NVv//////////////////////////////////////////////////////////////////////////
////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
/////////////////////////0dBADiXEAABB6x+AP//////////////////////////////////////////////////////////////////////////
////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
/wAAAeAAAICABSEADQrhAAAAAQnwAAAAAUGagBTOcCrAR0AAFQAAsA0AAcEAAAAB8AAqsQSy////////////////////////////////////////////
////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
//////////////////////////////////////////////////////////////9HUAAVAAKwEgABwQAA4QDwABvhAPAAFb1NVv//////////////////
////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
/////////////////////////////////////////////////////////////////////////////////0dBADmXEAABKtR+AP//////////////////
////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
/////////////////////////////////////////////////////////wAAAeAAAICABSEADZeBAAAAAQnwAAAAAUGaoBTOcCrAR0AREgBC8CUAAcEA
AP8B/wAB/IAUSBIBBkZGbXBlZwlTZXJ2aWNlMDF3fEPK////////////////////////////////////////////////////////////////////////
////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
//9HQAAWAACwDQABwQAAAAHwACqxBLL/////////////////////////////////////////////////////////////////////////////////////
////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
/////////////////////0dQABYAArASAAHBAADhAPAAG+EA8AAVvU1W////////////////////////////////////////////////////////////
////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
////////////////////////////////////////R0EAOpcQAAFN/H4A////////////////////////////////////////////////////////////
////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
////////////////AAAB4AAAgIAFIQAPJCEAAAABCfAAAAABQZrAFM5wKsBHQAAXAACwDQABwQAAAAHwACqxBLL/////////////////////////////
////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
/////////////////////////////////////////////////////////////////////////////0dQABcAArASAAHBAADhAPAAG+EA8AAVvU1W////
////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
////////////////////////////////////////////////////////////////////////////////////////////////R0EAO5cQAAFxJH4A////
////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
////////////////////////////////////////////////////////////////////////AAAB4AAAgIAFIQAPsMEAAAABCfAAAAABQZrgFM5wKsBH
QAAYAACwDQABwQAAAAHwACqxBLL/////////////////////////////////////////////////////////////////////////////////////////
////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
/////////////////0dQABgAArASAAHBAADhAPAAG+EA8AAVvU1W////////////////////////////////////////////////////////////////
////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
////////////////////////////////////R0EAPJcQAAGUTH4A////////////////////////////////////////////////////////////////
////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
////////////AAAB4AAAgIAFIQARPWEAAAABCfAAAAABQZsAE85wKsBHQBETAELwJQABwQAA/wH/AAH8gBRIEgEGRkZtcGVnCVNlcnZpY2UwMXd8Q8r/
////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
/////////////////////////////////////////////////////////////////////////0dAABkAALANAAHBAAAAAfAAKrEEsv//////////////
////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
////////////////////////////////////////////////////////////////////////////////////////////R1AAGQACsBIAAcEAAOEA8AAb
4QDwABW9TVb/////////////////////////////////////////////////////////////////////////////////////////////////////////
//////////////////////////////////////////////////////////////////////////////////////////////////////////////9HQQA9
lxAAAbd0fgD/////////////////////////////////////////////////////////////////////////////////////////////////////////
//////////////////////////////////////////////////////////////////////////////////////8AAAHgAACAgAUhABHKAQAAAAEJ8AAA
AAFBmyASznAqwA==
""")


def tv_playlist():
    lines = ["#EXTM3U", "#EXT-X-VERSION:3", "#EXT-X-TARGETDURATION:2", "#EXT-X-MEDIA-SEQUENCE:0", "#EXT-X-PLAYLIST-TYPE:VOD"]
    for n in range(90):
        if n:
            lines.append("#EXT-X-DISCONTINUITY")
        lines += ["#EXTINF:2.0,", f"seg{n}.ts"]
    return ("\n".join(lines + ["#EXT-X-ENDLIST"]) + "\n").encode()


def episode_playlist():
    """Two segments (4 s), then the end: an episode that ends while the screen check watches."""
    lines = ["#EXTM3U", "#EXT-X-VERSION:3", "#EXT-X-TARGETDURATION:2", "#EXT-X-MEDIA-SEQUENCE:0", "#EXT-X-PLAYLIST-TYPE:VOD",
             "#EXTINF:2.0,", "seg0.ts", "#EXT-X-DISCONTINUITY", "#EXTINF:2.0,", "seg1.ts", "#EXT-X-ENDLIST"]
    return ("\n".join(lines) + "\n").encode()


def on_demand_item(i, title, year, kind="movie"):
    return {"id": str(70000 + i), "kind": kind, "title": title, "year": year, "rating": 7.1,
            "poster": f"https://image.tmdb.org/t/p/w600_and_h900_bestv2/od{i}.jpg", "ext": "mkv"}


def on_demand():
    films = [on_demand_item(i, t, y) for i, (t, y) in enumerate([("The Odyssey", 2026), ("Nimrods", 2026), ("The Fix", 2026),
                                                                   ("Heartland", 2026), ("Kalocsa", 2026), ("The Beast", 2026)])]
    series = [on_demand_item(20 + i, t, y, "series") for i, (t, y) in enumerate([("The Witch Farm", 2026), ("Slow Horses", 2022),
                                                                                  ("Severance", 2022)])]
    return {"rows": [{"id": "new", "title": "New releases", "kind": "movie", "category": "163", "items": films},
                     {"id": "series-new", "title": "New series", "kind": "series", "category": "156", "items": series},
                     {"id": "imdb", "title": "IMDb Top 250", "kind": "movie", "category": "1453", "items": films[::-1]}],
            "counts": {"movies": 34102, "series": 8519}}


def tv_groups():
    def ch(i, name, show, spare=False):
        now = time.time()
        return {"id": str(100 + i), "alt": [str(900 + i)] if spare else [], "name": name, "logo": f"/tv/logo/{100 + i}.png",
                "now": {"title": show, "start": now - 1200, "end": now + 2400}, "next": None}
    return [
        {"id": "sports", "name": "Sports", "channels": [ch(1, "ESPN", "SportsCenter", spare=True), ch(2, "NFL RedZone", "RedZone", spare=True),
                                                       ch(3, "Sky Sports Premier League", "Super Sunday")]},
        {"id": "golf", "name": "Golf", "channels": [ch(4, "Golf Channel", "Golf Central")]},
        {"id": "racing", "name": "Racing", "channels": [ch(5, "F1 TV", "Qatar Grand Prix build-up")]},
        {"id": "news", "name": "News", "channels": [ch(6, "CNN", "State of the Union"), ch(7, "BBC News", "BBC News")]},
        {"id": "kids", "name": "Kids", "channels": [ch(9, "Nick Jr.", "PAW Patrol"), ch(10, "Disney Channel", "Bluey")]},
        {"id": "local", "name": "New York", "channels": [ch(8, "FOX 5 New York", "FOX NFL Sunday")]},
    ]


def tv_guide():
    """As the PC's /tv/guide (Release 6): the lineup with each channel's next hours."""
    now = time.time()
    base = now - (now % 1800)
    groups = tv_groups()
    for g in groups:
        for i, c in enumerate(g["channels"]):
            shows = [c["now"]["title"], "Evening News", "Late Movie", "Overnight"]
            t, progs = base - 900, []
            for k, title in enumerate(shows):
                length = 3600 if (i + k) % 2 else 1800
                progs.append({"title": title, "start": t, "end": t + length, "desc": f"{title} on {c['name']}."})
                t += length
            c["programs"] = progs
    return {"groups": groups, "now": now, "epg_at": now}


def tv_sports():
    groups = {g["id"]: g for g in tv_groups()}
    redzone = groups["sports"]["channels"][1]
    return {"now": time.time(), "pinned": [redzone],
            "yours": [tv_event(1, "Saints at Bears", "NFL", -0.5, ["Bears"], ["NO", "CHI"], feeds=["1080p60", "720p60", None]),
                      tv_event(2, "Liverpool vs Manchester United", "Premier League", 26, ["Man United"], ["LIV", "MAN"])],
            "live": [tv_event(3, "Titans at Cowboys", "NFL", -0.4, teams=["TEN", "DAL"])],
            "today": [tv_event(4, "Raiders at Broncos", "NFL", 3.2, teams=["LV", "DEN"])],
            "golf": [tv_event(5, "CME Group Tour Championship: Round 4", "Golf", 1)],
            "racing": [tv_event(6, "Qatar Grand Prix \u00b7 Race", "F1", 150)],
            "channels": [groups["sports"], groups["golf"], groups["racing"]],
            # two of Luke's games at once: Sports asks which records (2026-12-07)
            "conflicts": [{"ids": ["r1clash", "r2clash"], "start": time.time() + 20 * 3600, "picked": Handler.picked,
                           "games": [{"id": "r1clash", "title": "Jaguars at Bears", "league": "NFL", "state": "scheduled",
                                      "start": time.time() + 20 * 3600, "auto": True, "picked": Handler.picked == "r1clash"},
                                     {"id": "r2clash", "title": "Chargers at Buccaneers", "league": "NFL", "state": "scheduled",
                                      "start": time.time() + 20 * 3600, "auto": True, "picked": Handler.picked == "r2clash"}]}]}


def ep_id(season, episode):
    """An episode's playable id, as the PC makes it: a hash of what it is."""
    return hashlib.sha1(f"e:tmdb1396:s{season:02d}e{episode:02d}".encode()).hexdigest()[:12]


EPISODE_IDS = {ep_id(5, n) for n in range(1, 9)}  # Breaking Bad S5 E1-E8 (/show)


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    plex_checks = 0
    # One film part-way through, so Home's Continue Watching row has something to show.
    # And an On Demand film part-way through, so its page offers Resume.
    positions = {"matrix": {"t": 3120.0, "duration": 8160.0, "at": 1795300000.0, "where": "iphone"},
                 "od:movie-70000": {"t": 2700.0, "duration": 10320.0, "at": 1795300100.0, "where": "apple-tv"},
                 # Release 3: saved with its title and poster, so it is a card in Continue Watching (after The Matrix)
                 "od:movie-70001": {"t": 1800.0, "duration": 6000.0, "at": 1795299000.0, "where": "apple-tv",
                                    "title": "Sicario", "ext": "mp4", "kind": "od", "key": "od:movie-70001"},
                 # Breaking Bad S5 E3, 20 minutes in, so its page offers Resume S5 E3
                 # (older than The Matrix, which stays the first Continue Watching card)
                 ep_id(5, 3): {"t": 1200.0, "duration": 2820.0, "at": 1795299500.0, "where": "apple-tv"}}
    cleared = {}
    holyarrs_deleted = set()  # item ids deleted through HolyArrs' POST /titles/{id}/delete (AutoDelete)
    app_deleted = set()  # watched keys the app reported deleted (GET /autodelete/done ok=1)
    wanted_again = set()  # item ids kept up to date again (Download again's PUT /episodes/{id})
    fetched = set()  # watched keys the app told the PC it downloaded again (GET /watched/fetched)
    cast = {"state": "idle", "film": None, "stalls": 0}
    played_here = False
    picked = None  # the clash pick (GET /rec/pick)
    notes = []  # /note
    relayed = []  # playlists and segments that came through the iPhone's relay (Sources/CastRelay.swift)
    waiting = []  # automatic upgrades waiting for Luke's OK (GET /upgrades/waiting)
    plays = []  # every /play asked (Release 3 checks: ask=1, where=, force=1 after Play here)

    def log_message(self, *a):
        pass

    def _send(self, code, body, ctype="application/json", headers=None, log=True):
        data = body if isinstance(body, bytes) else json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(data)))
        for k, v in (headers or {}).items():
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(data)
        if log:
            with LOG.open("a") as f:
                f.write(f"{code} {self.command} {self.path}\n")

    def _signed_in(self):
        return f"holyarrs_session={TOKEN}" in (self.headers.get("Cookie") or "")

    def _body(self):
        n = int(self.headers.get("Content-Length") or 0)
        try:
            return json.loads(self.rfile.read(n) or b"{}")
        except ValueError:
            return {}

    def do_GET(self):
        self.route()

    def do_POST(self):
        self.route()

    def do_PUT(self):
        self.route()

    def do_DELETE(self):
        self.route()

    def route(self):
        u = urlparse(self.path)
        path = u.path
        # Select failure modes with a base URL prefix. No global state leaks between simulator launches.
        scenario = ""
        if path.startswith("/fixture/") and path.count("/") >= 3:
            _, _, scenario, route = path.split("/", 3)
            path = "/" + route
        q = {k: v[0] for k, v in parse_qs(u.query).items()}
        if self.headers.get("X-Afterglow-Relay"):
            Handler.relayed.append(path)
        if path == "/relayed":
            return self._send(200, {"paths": Handler.relayed})
        if path == "/note":  # what the iPhone says about a cast (Sources/CastAway.swift); /notes lists them for the check
            Handler.notes.append(dict(q))
            return self._send(404, {"error": "not found"})
        if path == "/notes":
            return self._send(200, {"notes": Handler.notes})
        # The RTX 4K server.
        if path.startswith("/poster/"):
            return self._send(200, png(200, 300, (90, 70, 60)), "image/png")
        if path == "/library":
            return self._send(200, fixture("rtx_library"))
        if path == "/find":
            # The PC's own matching, asked by a movie page that found no match in its list: by title, case-blind.
            want = q.get("title", "").lower()
            film = next((f for f in fixture("rtx_library")["films"] if f["title"].lower() == want), None)
            return self._send(200, {"film": film}) if film else self._send(404, {"error": "no match"})
        if path == "/play" and q.get("id") in EPISODE_IDS:
            # An episode plays a 4 s stream that ends (episode_playlist), so the screen check sees the Up next card
            # (Sources/UpNext.swift). The PC's busy question is told with films (below), as the PC never asks it of
            # the same screen moving on to its next episode.
            Handler.plays.append(dict(q))
            return self._send(200, {"session": "film-" + q["id"], "url": f"/ep/{q['id']}/index.m3u8", "ready": True})
        if path.startswith("/ep/") and path.endswith("/index.m3u8"):
            return self._send(200, episode_playlist(), "application/vnd.apple.mpegurl")
        if path.startswith("/ep/") and path.endswith(".ts"):
            return self._send(200, SEGMENT, "video/mp2t")
        if path == "/watched/list":
            # The PC's watched record (rtx-upscale-stream src/watched.py listing): newest first. Breaking Bad S5 E2 was
            # deleted the day after (Download again), S5 E1 is still on the PC, Heat is a film (never deleted).
            now = time.time()
            gone6 = "e:tmdb1396:s05e06" in Handler.app_deleted  # deleted by the app (AutoDelete) and reported back
            items = [
                {"key": "e:tmdb1396:s05e06", "kind": "episode", "title": "Breaking Bad S5 E6", "show": "Breaking Bad",
                 "title_id": 7, "season": 5, "episode": 6, "name": "Buyout", "item_id": 706, "last": now - 1.5 * 86400,
                 "where": "iphone", "plays": 1, "kept": False, "on_pc": not gone6, "can_get_again": gone6},
                {"key": "e:tmdb1396:s05e02", "kind": "episode", "title": "Breaking Bad S5 E2", "show": "Breaking Bad",
                 "title_id": 7, "season": 5, "episode": 2, "name": "Madrigal", "item_id": 702, "last": now - 2 * 86400,
                 "where": "apple-tv", "plays": 1, "kept": False, "on_pc": False, "can_get_again": True},
                {"key": "m:heat|1995", "kind": "movie", "title": "Heat", "year": 1995, "last": now - 5 * 86400,
                 "where": "iphone", "plays": 2, "kept": False, "on_pc": True, "can_get_again": False},
                {"key": "e:tmdb1396:s05e01", "kind": "episode", "title": "Breaking Bad S5 E1", "show": "Breaking Bad",
                 "title_id": 7, "season": 5, "episode": 1, "name": "Live Free or Die", "item_id": 701,
                 "last": now - 9 * 86400, "where": "apple-tv", "plays": 1, "kept": True, "on_pc": True,
                 "can_get_again": False},
            ]
            return self._send(200, {"items": items, "holyarrs_key": True})
        if path == "/autodelete/due":
            # rtx-upscale-stream autodelete.for_apps: Breaking Bad S5 E6 (watched a day and a half ago) until the app
            # has deleted it in HolyArrs and said so.
            due = [] if "e:tmdb1396:s05e06" in Handler.app_deleted else [
                {"key": "e:tmdb1396:s05e06", "label": "Breaking Bad S5 E6", "title_id": 7, "item_id": 706,
                 "token": "tok-s05e06"}]
            return self._send(200, {"items": due, "mode": "on"})
        if path == "/autodelete/done":
            if q.get("key") != "e:tmdb1396:s05e06":
                return self._send(404, {"result": "unknown"})
            if q.get("token") != "tok-s05e06":  # the PC ignores a report without the token it handed out
                return self._send(403, {"result": "bad token"})
            if q.get("ok") == "1" and 706 in Handler.holyarrs_deleted:  # only after the real HolyArrs call
                Handler.app_deleted.add(q["key"])
            return self._send(200, {"result": "ok"})
        if path == "/watched/fetched":
            Handler.fetched.add(q.get("key", ""))
            return self._send(200, {})
        if path == "/continue":
            # The PC's own Continue Watching (rtx-upscale-stream src/continuerow.py): episodes with their show.
            items = [{"kind": "episode", "title": "Breaking Bad", "subtitle": f"S5 E{n} \u00b7 Episode {n}",
                      "image": "https://image.tmdb.org/t/p/w1280/b1396.jpg", "t": Handler.positions[ep_id(5, n)].get("t", 0),
                      "duration": 2820.0, "at": Handler.positions[ep_id(5, n)].get("at", 0), "where": "apple-tv",
                      "id": ep_id(5, n), "play": {"film": ep_id(5, n)}}
                     for n in range(1, 9) if ep_id(5, n) in Handler.positions]
            return self._send(200, {"items": items})
        if path == "/play":
            # Release 3: an app that asks (ask=1) hears another screen has the PC's one 4K film; "Play here"
            # (force=1) starts it. Its stream is missing on purpose, so the player's drop recovery runs: three
            # rebuild tries, then Try again (the tour checks the words, rtx-upscale-stream src/vod.py's rules).
            Handler.plays.append(dict(q))
            if q.get("force") == "1":
                Handler.played_here = True  # the PC stopped Dune: later tries are not "busy" (as on the PC)
            if q.get("ask") == "1" and q.get("force") != "1" and not Handler.played_here:
                return self._send(409, {"error": "busy", "busy": {"session": "film-dune", "title": "Dune", "where": "apple-tv"}})
            return self._send(200, {"session": "film-" + q.get("id", ""), "url": "/missing.m3u8", "ready": True})
        if path == "/stop":
            return self._send(200, {"session": q.get("session", ""), "stopped": True})
        if path == "/status":
            return self._send(200, {"session": q.get("session", ""), "running": False, "ended": None})
        if path == "/show":
            # The PC's episodes of a HolyArrs show (rtx-upscale-stream src/episodes.py): Breaking Bad's season 5.
            if q.get("title") != "2":
                return self._send(200, {"title_id": int(q.get("title") or 0), "episodes": []})
            return self._send(200, {"title_id": 2, "episodes": [
                {"id": ep_id(5, n), "key": f"e:tmdb1396:s05e{n:02d}", "kind": "episode", "title": f"Breaking Bad S5 E{n}",
                 "name": f"Episode {n}", "season": 5, "episode": n, "duration_s": 2820.0, "width": 1920, "height": 1080,
                 "range": "SDR", "upscale": True} for n in range(1, 9)]})
        if path == "/upgrades/waiting":
            # /fixture/upgrade: one upgrade waits and the drive is nearly full
            ask = [{"nzo": "nzo-heat", "title": "Heat", "year": 1995, "old_quality": "720p", "old_gb": 4.2, "new_quality": "2160p",
                    "new_gb": 22.6, "change_gb": 18.4}] if scenario == "upgrade" else []
            return self._send(200, {"waiting": Handler.waiting + ask, "free_gb": 82 if ask else 139, "drive": "G:"})
        if path in ("/upgrades/allow", "/upgrades/decline"):
            left = [w for w in Handler.waiting if w["nzo"] != q.get("nzo")]
            ok = len(left) < len(Handler.waiting)
            Handler.waiting = left
            return self._send(200 if ok else 404, {"ok": ok, "waiting": left})
        if path == "/rec/auto":
            return self._send(200, {"on": True})
        if path == "/health":
            return self._send(200, {"at": 1795300000.0, "problems": [], "screens": [], "newest_build": None,
                                    "alerts": [], "stale": False})
        if path == "/imdb":
            return self._send(200, {"imdb": "tt0133093", "rating": 8.7, "votes": 2296643,
                                    "url": "https://www.imdb.com/title/tt0133093/"})
        if path == "/imdb/episodes":
            return self._send(200, {"show": "tt0903747", "episodes": {
                f"5|{n}": {"imdb": f"tt00000{n:02d}", "rating": 9.0, "votes": 50000, "url": None} for n in range(1, 9)}})
        if path == "/whoami" and not self.headers.get("Host", "").startswith(("127.0.0.1", "localhost")):
            return self._send(404, {"error": "not here"})  # a search of the runner's own network must not find it
        if path == "/whoami":
            return self._send(200, {"service": "rtx-upscale-stream", "version": 1, "host": "MOCK"})
        if path == "/positions":
            return self._send(200, {"positions": Handler.positions, "cleared": Handler.cleared})
        if path == "/position":
            # The PC's rules (rtx-upscale-stream src/positions.py): a clear leaves a tombstone; a save that says
            # when it happened (at=) loses to anything newer; one that doesn't can't bring back a cleared title.
            fid, t, d = q.get("id", ""), float(q.get("t", 0)), float(q.get("d", 0))
            at = float(q["at"]) if q.get("at") else None
            cur_at = Handler.positions.get(fid, {}).get("at") or Handler.cleared.get(fid) or 0
            if at is not None and at < cur_at:
                return self._send(200, {})
            if at is None and fid in Handler.cleared:
                return self._send(200, {})
            when = at if at is not None else time.time()
            if t < 60 or (d > 0 and t > d - 240):
                Handler.positions.pop(fid, None)
                Handler.cleared[fid] = when
                return self._send(200, {})
            Handler.cleared.pop(fid, None)
            Handler.positions[fid] = {"t": t, "duration": d, "at": when, "where": q.get("where", "")}
            return self._send(200, Handler.positions[fid])
        if path == "/cast/status":
            return self._send(200, Handler.cast)
        if path == "/cast/devices":
            return self._send(200, {"devices": [{"name": "Patio TV", "model": "Hisense 75M7SG", "type": "cast"}]})
        if path == "/cast/stop":
            Handler.cast = dict(Handler.cast, state="stopped")
            return self._send(200, Handler.cast)
        if path == "/cast":
            Handler.cast = {"ok": True, "film": q.get("id"), "title": "Cast title", "state": "playing", "device": "Patio TV",
                            "position": float(q.get("t", 0)), "startup_s": 7.4, "stalls": 0, "error": None}
            return self._send(200, Handler.cast)
        if path in ("/offline/make", "/offline/status"):
            # A synthetic 720p, five-second HEVC/AAC clip with a silent soundtrack.
            quality = q.get("quality", "1080p")
            if quality != "720p":
                return self._send(200, {"state": "failed", "error": "Only the 720p test clip is installed."})
            return self._send(200, {"state": "ready", "progress": 1.0, "quality": quality,
                                    "bytes": (HERE / "phone-sample.mp4").stat().st_size})
        if path.startswith("/offline/file/") and path.endswith("-720p.mp4"):
            return self._send(200, (HERE / "phone-sample.mp4").read_bytes(), "video/mp4")
        if path == "/sports":
            return self._send(200, {"files": [{"id": "0123456789ab", "name": F1_FILE, "title": F1_FILE[:-4], "duration_s": 7340.0,
                                               "width": 1920, "height": 1080, "range": "SDR", "upscale": True, "note": ""}]})
        # Live TV on the PC (IPTV through rtx-upscale-stream).
        if path == "/tv/status":
            return self._send(200, {"configured": True, "kind": "xtream", "host": "tv.example", "check": {"state": "ok"}})
        if path == "/tv/sports":
            return self._send(200, tv_sports())
        if path == "/tv/lineup":
            return self._send(200, {"groups": tv_groups(), "epg_at": time.time()})
        if path == "/tv/guide":
            return self._send(200, tv_guide())
        if path == "/tv/categories":
            return self._send(200, {"categories": [{"id": "1", "name": "US| SPORTS \u1d34\u1d30/\u1d3f\u1d2c\u1d42", "count": 3},
                                                   {"id": "2", "name": "UK| NEWS", "count": 2}]})
        if path == "/tv/channels":
            qq = q.get("q", "").lower()
            chans = [c for g in tv_groups() for c in g["channels"] if qq in c["name"].lower()]
            return self._send(200, {"channels": [{"id": c["id"], "name": c["name"], "logo": c["logo"]} for c in chans]})
        if path.startswith("/tv/logo/"):
            return self._send(200, png(160, 90, (235, 235, 240)), "image/png")
        if path == "/tv/play":
            stream = q.get("stream", "")
            if scenario == "conflict" and q.get("confirm") != "rec-game":
                return self._send(409, {"conflict": "rec-game", "error": "Watching this pauses the recording of Game."})
            if scenario == "delayed":
                time.sleep(3)
            if stream == "9001" and scenario in ("fallback", "frozen"):
                return self._send(200, {"session": "tv-9001", "url": f"/fixture/{scenario}/media/index.m3u8", "ok": True})
            if not stream.isdigit():
                return self._send(400, {"error": "bad stream"})
            return self._send(200, {"ok": True, "session": f"tv-{stream}", "url": f"/tvs/{stream}/index.m3u8", "attempts": 1})
        if path == "/media/index.m3u8" and scenario == "fallback":
            return self._send(404, {"error": "fixture manifest missing"})
        if path == "/media/index.m3u8" and scenario == "frozen":
            return self._send(200, tv_playlist(), "application/vnd.apple.mpegurl")
        if path.startswith("/media/") and scenario == "frozen":
            time.sleep(45)
            return self._send(503, {"error": "fixture segment stalled"})
        if path == "/tv/session":
            return self._send(200, {"live": {"session": q.get("session")}})
        if path.startswith("/tvs/") and path.endswith("/index.m3u8"):
            return self._send(200, tv_playlist(), "application/vnd.apple.mpegurl")
        if path.startswith("/tvs/") and path.endswith(".ts"):
            return self._send(200, SEGMENT, "video/mp2t", log=path.endswith("/seg0.ts"))  # the first one shows it played
        if path == "/tv/stop":
            return self._send(200, {"stopped": True})
        if path == "/tv/teams":
            return self._send(200, {"leagues": {lg: [{**team(lg, t[0]), "aliases": t[4]} for t in ts] for lg, ts in TEAMS.items()}})
        if path.startswith("/tv/teamlogo/"):
            abbr = path.rsplit("/", 1)[-1][:-4].upper()
            t = next((t for ts in TEAMS.values() for t in ts if t[0] == abbr), None)
            rgb = tuple(int(t[3][j:j + 2], 16) for j in (0, 2, 4)) if t else (200, 200, 200)  # its second colour
            return self._send(200, crest(120, rgb), "image/png")
        if path == "/subscriptions":
            return self._send(200, {"warn_days": 14, "warnings": 1, "today": time.strftime("%Y-%m-%d"), "items": [
                {"id": "iptv", "name": "IPTV", "what": "Live TV, live sports and On Demand", "state": "soon", "days_left": 9,
                 "expires": time.strftime("%Y-%m-%d", time.localtime(time.time() + 9 * 86400)), "source": "account check"},
                {"id": "newshosting", "name": "Newshosting", "what": "Usenet downloads (SABnzbd)", "state": "ok", "days_left": 190,
                 "expires": time.strftime("%Y-%m-%d", time.localtime(time.time() + 190 * 86400)), "source": "entered"},
                {"id": "nzbgeek", "name": "NZBgeek", "what": "Usenet search for HolyArrs and Sportarr", "state": "unknown",
                 "days_left": None, "expires": None, "source": None}]})
        if path == "/tv/ondemand":
            return self._send(200, on_demand())
        if path in ("/tv/ondemand/search", "/tv/ondemand/category"):
            items = [i for r in on_demand()["rows"] for i in r["items"]]
            qq = q.get("q", "").lower()
            return self._send(200, {"items": [i for i in items if qq in i["title"].lower()]})
        if path == "/tv/ondemand/categories":
            return self._send(200, {"categories": [{"id": "163", "name": "NEW RELEASE", "count": 6671},
                                                   {"id": "1453", "name": "IMDB TOP 250", "count": 250}]})
        if path == "/tv/ondemand/movie":
            it = next((i for r in on_demand()["rows"] for i in r["items"] if i["id"] == q.get("id")), on_demand()["rows"][0]["items"][0])
            return self._send(200, {**it, "plot": "Odysseus makes the long journey home after the Trojan War.",
                                    "duration_s": 10320, "genre": "Adventure, Drama", "cast": "Matt Damon, Tom Holland",
                                    "backdrop": "https://image.tmdb.org/t/p/w1280/odback.jpg"})
        if path == "/tv/ondemand/series":
            it = next((i for r in on_demand()["rows"] for i in r["items"] if i["id"] == q.get("id")), on_demand()["rows"][1]["items"][0])
            eps = [{"id": str(80000 + n), "episode": n, "title": f"Chapter {n}", "plot": "A remote farmhouse, 1989.",
                    "duration_s": 3480, "still": f"https://image.tmdb.org/t/p/w185/ep{n}.jpg", "ext": "mp4"} for n in range(1, 5)]
            return self._send(200, {**it, "plot": "A family moves to a remote Welsh farmhouse.", "seasons": [
                {"season": 1, "episodes": eps}, {"season": 2, "episodes": eps[:2]}]})
        if path == "/grow/status":
            n = q.get("name", "")
            if "Matrix" in n:
                return self._send(200, {"state": "downloading", "progress": 0.18, "playable": True, "playable_in_s": 0,
                                        "duration_s": 8160, "buffered_s": 1460, "eta_s": 540, "speed": 61_000_000})
            return self._send(200, {"state": "downloading", "progress": 0.42, "playable": False, "playable_in_s": 380,
                                    "reason": "Playable soon, if the download keeps this speed."})
        if path == "/grow/play":
            return self._send(200, {"ok": True, "session": "tv-2222222222", "url": "/missing.m3u8", "attempts": 1, "start_s": 0.0})
        if path in ("/tv/cast", "/tv/ondemand/cast"):
            if q.get("device") != "Patio TV":
                return self._send(502, {"ok": False, "state": "failed", "error": f"{q.get('device')} is not on the network."})
            Handler.cast = {"ok": True, "film": "od:" + q.get("kind", "") + "-" + q.get("id", "") if "ondemand" in path else "tv:" + q.get("stream", ""),
                            "title": q.get("title", ""), "state": "playing", "device": "Patio TV", "position": 0.0, "startup_s": 6.1,
                            "stalls": 0, "error": None}
            return self._send(200, Handler.cast)
        if path == "/tv/ondemand/play":
            if scenario == "healthy":
                return self._send(200, {"ok": True, "session": "tv-1111111111", "url": "/tvs/81/index.m3u8",
                                        "start_s": float(q.get("t", 0)), "duration_s": 180})
            return self._send(200, {"ok": True, "session": "tv-1111111111", "url": "/missing.m3u8", "attempts": 1,
                                    "start_s": float(q.get("t", 0)), "duration_s": 10320})
        if path == "/tv/ondemand/position":
            # As the PC (positions.save_od): under a minute clears it; title, poster and file type are kept.
            k = "od:" + q.get("key", "")
            if float(q.get("t", 0)) < 60:
                Handler.positions.pop(k, None)
                return self._send(200, {})
            old = Handler.positions.get(k, {})
            meta = {m: q.get(m) or old.get(m) for m in ("title", "poster", "series", "ext") if q.get(m) or old.get(m)}
            Handler.positions[k] = {"t": float(q.get("t", 0)), "duration": float(q.get("d", 0)),
                                    "at": time.time(), "where": q.get("where", ""), **meta}
            return self._send(200, {})
        if path == "/tv/active":
            if scenario == "join":
                return self._send(200, {"active": [], "recording": {"id": "game", "title": "Game", "feeds": ["9101"], "auto": True}})
            return self._send(200, {"active": [], "recording": None})
        if path == "/rec/conflicts":
            return self._send(200, {"conflicts": tv_sports()["conflicts"], "now": time.time()})
        if path == "/rec/pick":
            if q.get("id") not in ("r1clash", "r2clash"):
                return self._send(404, {"ok": False})
            Handler.picked = q["id"]
            return self._send(200, {"ok": True, "conflict": tv_sports()["conflicts"][0]})
        # Sportarr: hands its key to its own page while its login is off, then wants it in X-Api-Key.
        if path == "/initialize.json":
            return self._send(200, {"apiKey": SPORTARR_KEY, "version": "4.1.12.1122", "urlBase": ""})
        if path.startswith("/api/") and not path.startswith("/api/v1/"):
            return self.sportarr(path[len("/api/"):], q)
        if not path.startswith("/api/v1/"):
            return self._send(404, {"error": "not found"})
        p = path[len("/api/v1/"):]
        body = self._body() if self.command in ("POST", "PUT") else {}

        if p == "auth/login" and self.command == "POST":
            if body.get("name") == NAME and body.get("password") == PASSWORD:
                return self._send(200, {"name": NAME, "csrf": CSRF},
                                  headers={"Set-Cookie": f"holyarrs_session={TOKEN}; Path=/; HttpOnly; SameSite=Lax"})
            return self._send(401, {"error": "name or password is wrong"})
        if p == "auth/state":
            return self._send(200, {"min_password_length": 8, "needs_setup": False, "safe_mode": False,
                                    "setup_ways": ["password", "plex", "jellyfin"], "ways": ["password", "plex"]})
        if p == "auth/plex/start" and self.command == "POST":
            Handler.plex_checks = 0
            return self._send(200, {"id": 7, "auth_url": "https://app.plex.tv/auth#?clientID=test&code=abcdef&context%5Bdevice%5D%5Bproduct%5D=HolyArrs"},
                              headers={"Set-Cookie": "holyarrs_plex_7=pin-secret; Path=/; HttpOnly; SameSite=Lax"})
        if p == "auth/plex/finish" and self.command == "POST":
            if body.get("id") != 7 or "holyarrs_plex_7=pin-secret" not in (self.headers.get("Cookie") or ""):
                return self._send(404, {"error": "this Plex sign-in has ended; start again"})
            Handler.plex_checks += 1
            if Handler.plex_checks < 2:  # the first check: not approved yet
                return self._send(202, {"waiting": True})
            return self._send(200, {"name": NAME, "csrf": CSRF},
                              headers={"Set-Cookie": f"holyarrs_session={TOKEN}; Path=/; HttpOnly; SameSite=Lax"})
        if p.startswith("artwork/"):
            # A different colour per picture, so a poster grid is visibly made of separate images.
            h = zlib.crc32(p.encode())
            rgb = (60 + h % 160, 40 + (h >> 8) % 120, 30 + (h >> 16) % 90)
            wide = "w780" in p or "w1280" in p
            return self._send(200, png(160 if wide else 100, 90 if wide else 150, rgb), "image/png")
        if not self._signed_in():
            return self._send(401, {"error": "sign in first"})
        if p == "explore/new" and self.command == "GET":
            movie = {"name": "New Release Fixture", "year": 2026, "kind": "movie", "tmdb_id": "919191", "poster": "/sample.jpg"}
            library = {"name": "Alien", "year": 1979, "kind": "movie", "tmdb_id": "348", "poster": "/sample2.jpg"}
            return self._send(200, {"hero": [movie], "rows": [{"items": [movie, library]}], "more": False})
        if self.command != "GET":
            if self.headers.get("X-CSRF-Token") != CSRF:
                return self._send(403, {"error": "missing or wrong CSRF token"})
            if p == "asks":
                return self._send(201, {"already": False, "joined": False, "ask": {"id": 99, "state": "approved", "state_label": "Approved", "name": "Asked title"}})
            if p.endswith("/follow"):
                return self._send(200, {"following": self.command == "PUT"})
            # The day-after delete (Sources/AutoDelete.swift) and Download again (Sources/WatchedView.swift): only the
            # exact requests HolyArrs 1.2.0 takes are accepted, so a wrong body fails the tour.
            if p == "titles/7/delete" and self.command == "POST":
                if body == {"episode_ids": [706], "delete_files": True, "apply": True}:
                    Handler.holyarrs_deleted.add(706)
                    return self._send(200, {"title_id": 7, "name": "Breaking Bad", "scope": "episodes", "episodes": ["S05E06"],
                                            "applied": True, "holding_days": 7, "kept": [],
                                            "held": [{"path": "Breaking Bad/Season 5/Breaking Bad - S05E06 - Buyout.mkv",
                                                      "why": "goes to the holding folder for 7 days"}]})
                return self._send(400, {"error": f"unexpected delete body {body}"})
            if p == "episodes/702" and self.command == "PUT":
                if body == {"keep_up_to_date": True}:
                    Handler.wanted_again.add(702)
                    return self._send(200, {"id": 702, "keep_up_to_date": True})
                return self._send(400, {"error": f"unexpected episode body {body}"})
            if p == "titles/7/search" and self.command == "POST":
                if body == {"item_id": 702} and 702 in Handler.wanted_again:
                    return self._send(202, {"job_ids": [901]})
                return self._send(400, {"error": f"unexpected search {body} (kept up to date first: {702 in Handler.wanted_again})"})
            return self._send(200, {"ok": True})

        if p == "asks/limit":
            return self._send(200, {"qualities": {"movie": [{"id": "standard", "name": "1080p"}, {"id": "4k", "name": "4K"}],
                                                  "show": [{"id": "standard", "name": "1080p"}, {"id": "4k", "name": "4K"}]},
                                    "four_k": {"movie": True, "show": True}})
        if p == "auth/me":
            me = fixture("me")
            me["csrf"] = CSRF
            return self._send(200, me)
        if p.startswith("titles/") and p.endswith("/seasons"):
            return self._send(200, fixture("title_seasons"))
        if p.startswith("titles/") and p.endswith("/episodes"):
            return self._send(200, fixture("title_episodes"))
        if p.startswith("titles/") and p.endswith("/follow"):
            return self._send(200, {"following": False})
        if p.startswith("titles/") and p[len("titles/"):].isdigit():
            t = fixture("title_movie") if p.endswith("/1") else fixture("title_show")
            return self._send(200, t)
        if p.startswith("metadata/movie/"):
            return self._send(200, fixture("metadata_movie"))
        if p.startswith("metadata/show/") and "/seasons/" in p:
            return self._send(200, fixture("metadata_season"))
        if p.startswith("metadata/show/"):
            return self._send(200, fixture("metadata_show"))
        if p.startswith("people/") and p != "people/search":
            return self._send(200, fixture("person"))
        if p.startswith("music/artists/"):
            return self._send(200, fixture("artist"))
        if p == "titles":
            # The library (Release 6 Movies and TV Shows tabs): downloaded titles have files (size above zero).
            m = fixture("title_movie")
            sh = fixture("title_show")
            return self._send(200, {"titles": [
                dict(m, size_bytes=24_000_000_000, added_at="2026-11-20T10:00:00Z"),
                dict(sh, size_bytes=58_000_000_000, added_at="2026-11-22T10:00:00Z"),
                {"id": 77, "kind": "movie", "name": "Wanted Not Here", "year": 2026, "size_bytes": 0, "artwork": []},
            ]})
        if p.startswith("trailer/"):
            return self._send(404, {"error": "no trailer kept"})
        for prefix in sorted(GETS, key=len, reverse=True):
            if p == prefix:
                data = fixture(GETS[prefix])
                if data is None:
                    break
                if p == "asks" and q.get("state") == "asked":
                    data = dict(data, asks=[a for a in data["asks"] if a["state"] == "asked"])
                if p == "asks" and q.get("mine") == "1":
                    data = dict(data, asks=[a for a in data["asks"] if a.get("mine")])
                return self._send(200, data)
        return self._send(404, {"error": f"no fixture for {p}"})

    def sportarr(self, p, q):
        if self.headers.get("X-Api-Key") != SPORTARR_KEY:
            return self._send(401, {"error": "Unauthorized", "message": "API key required"})
        if self.command in ("POST", "PUT", "DELETE"):
            self._body()
            return self._send(200, {"success": True})
        events = sport_events()
        if p == "system/status":
            return self._send(200, {"appName": "Sportarr", "version": "4.1.12.1122", "isDocker": False})
        if p == "leagues":
            return self._send(200, sport_leagues())
        if p == "calendar":
            return self._send(200, events)
        if p == "queue":
            return self._send(200, [{"id": 1, "eventId": 6, "title": "Formula.1.2026.Round23.Qatar.Qualifying.1080p.WEB.h264",
                                     "event": {"title": "Qatar Grand Prix - Qualifying"}, "status": 1, "quality": "WEB 1080p",
                                     "size": 4_000_000_000, "downloaded": 1_700_000_000, "progress": 42.5}])
        parts = p.split("/")
        if parts[0] == "leagues" and len(parts) >= 2 and parts[1] == "search":
            return self._send(200, [{"idLeague": "lg-000044", "strLeague": "NBA", "strSport": "Basketball",
                                     "strSportFormat": "TeamvsTeam", "strBadge": art("nba", False), "strCountry": "USA"}])
        if parts[0] == "leagues" and len(parts) == 3 and parts[2] == "events":
            lid = int(parts[1])
            return self._send(200, [e for e in events if e["leagueId"] == lid])
        if parts[0] == "leagues" and len(parts) == 3 and parts[2] == "teams":
            return self._send(200, [{"idTeam": f"tm-{i}", "strTeam": n, "strTeamBadge": art(f"team{i}", False)}
                                    for i, n in enumerate(["Dallas Cowboys", "New York Giants", "New York Jets", "Philadelphia Eagles"])])
        if parts[0] == "leagues" and len(parts) == 2:
            lg = next((x for x in sport_leagues() if str(x["id"]) == parts[1]), None)
            return self._send(200, lg) if lg else self._send(404, {"error": "League not found"})
        if parts[0] == "events" and len(parts) == 2:
            e = next((x for x in events if str(x["id"]) == parts[1]), None)
            return self._send(200, e) if e else self._send(404, {"error": "not found"})
        return self._send(404, {"error": f"no Sportarr stand-in for {p}"})


if __name__ == "__main__":
    print(f"mock HolyArrs on :{PORT}, fixtures {HERE}")
    ThreadingHTTPServer(("0.0.0.0", PORT), Handler).serve_forever()
