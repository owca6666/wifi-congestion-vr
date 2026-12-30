#!/usr/bin/env python3
"""Wi-Fi Congestion VR: reads nearby Wi-Fi with nmcli/iw and serves the VR page.

Listens on this device only. Wi-Fi data never leaves it. The only internet request is the
optional update check, which downloads a version number from GitHub, and the update itself
if you press Update now.
"""
import argparse, bisect, glob, ipaddress, json, os, re, shutil, signal, socket, statistics, subprocess, sys, tempfile, threading, time, urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

VERSION = "1.17.2"
PORT = 47813
HERE = os.path.dirname(os.path.abspath(__file__))
DATA = os.path.join(HERE, "data")
VERSION_URL = "https://raw.githubusercontent.com/owca6666/wifi-congestion-vr/main/VERSION"
INSTALLER_URL = "https://raw.githubusercontent.com/owca6666/wifi-congestion-vr/main/install-wifi-congestion-vr.sh"
REC_LIMIT = 3 * 3600  # a forgotten recording stops by itself
AUTO_AFTER = 5       # busy checks in a row before a stream is recorded by itself, so a short burst does not count
AUTO_WAIT = 60       # seconds without a stream before that recording stops, so a dropout does not split it
CHROMIUM = "org.chromium.Chromium"
SCAN_EVERY = 30      # seconds between scans
LAG_IDLE = 3         # stop measuring lag when the page has not asked for this long
IDLE_AFTER = 10      # stop scanning when the page has not asked for this long
CHECK_SECS = 4       # how long Check my setup listens for


def run(cmd, timeout=10):
    env = dict(os.environ, LC_ALL="C.UTF-8")
    # Steam injects its own libraries, which can break system tools.
    env.pop("LD_PRELOAD", None)
    env.pop("LD_LIBRARY_PATH", None)
    try:
        p = subprocess.run(cmd, capture_output=True, timeout=timeout, env=env)
        return p.returncode, p.stdout.decode("utf-8", "replace"), p.stderr.decode("utf-8", "replace").strip()
    except FileNotFoundError:
        return 127, "", cmd[0] + " is not installed"
    except subprocess.TimeoutExpired:
        return 124, "", cmd[0] + " took too long to answer"


def split_terse(line):
    """Split one line of `nmcli -t`, where ':' and '\\' in values are escaped."""
    out, cur, esc = [], "", False
    for ch in line:
        if esc:
            cur += ch
            esc = False
        elif ch == "\\":
            esc = True
        elif ch == ":":
            out.append(cur)
            cur = ""
        else:
            cur += ch
    return out + [cur]


def number(text):
    m = re.search(r"-?\d+(\.\d+)?", text or "")
    return float(m.group()) if m else None


def channel_of(freq):
    if freq == 2484:
        return 14
    if freq < 2500:
        return round((freq - 2407) / 5)
    if freq < 5950:
        return round((freq - 5000) / 5)
    return round((freq - 5950) / 5)


def centre_of(freq, width):
    """Centre of the standard block holding `freq`; needs no help beyond 20 MHz."""
    if width <= 20 or freq < 2500:
        return freq
    if freq >= 5950:
        base = 5945
    elif freq >= 5735:
        base = 5735
    elif freq >= 5490:
        base = 5490
    else:
        base = 5170
    return base + int((freq - base) // width) * width + width / 2


def parse_nmcli(text, has_width):
    aps = []
    for line in text.splitlines():
        f = split_terse(line)
        if len(f) < (7 if has_width else 6):
            continue
        freq, pct = number(f[3]), number(f[4])
        if freq is None or not f[2]:
            continue
        aps.append({
            "inuse": f[0].strip() == "*", "ssid": f[1], "bssid": f[2].lower(), "freq": freq,
            "dbm": round(-100 + 0.6 * (pct or 0)), "dbmEstimated": True, "security": f[5],
            "width": number(f[6]) if has_width else None,
        })
    return aps


def parse_iw_scan(text):
    """Parse `iw dev X scan dump` into {bssid: details}."""
    found = {}
    for block in re.split(r"(?m)^(?=BSS [0-9a-f]{2}:)", text):
        m = re.match(r"BSS ([0-9a-f:]{17})", block)
        if not m:
            continue
        d = {"inuse": "-- associated" in block.split("\n", 1)[0]}

        def grab(pattern, conv=float, body=block):
            hit = re.search(pattern, body, re.M)
            return conv(hit.group(1)) if hit else None

        d["freq"] = grab(r"^\s*freq: ([\d.]+)")
        d["dbm"] = grab(r"^\s*signal: (-?[\d.]+) dBm")
        d["seen"] = grab(r"^\s*last seen: (\d+) ms ago")
        d["ssid"] = grab(r"^\s*SSID: ?(.*)$", str) or ""
        d["stations"] = grab(r"\* station count: (\d+)", int)
        util = grab(r"\* channel utilisation: (\d+)/255")
        d["util"] = None if util is None else round(util / 255, 3)
        f = d["freq"]
        if f and f < 5950:
            width, centre = 20, f
            off = grab(r"\* secondary channel offset: (above|below)", str)
            if off:
                width, centre = 40, f + (10 if off == "above" else -10)
            vht = re.search(r"VHT operation:(.*?)(?=^\t\S|\Z)", block, re.S | re.M)
            if vht and f > 5000:
                body = vht.group(1)
                kind = grab(r"channel width: (\d)", int, body) or 0
                s1 = grab(r"center freq segment 1: (\d+)", int, body) or 0
                s2 = grab(r"center freq segment 2: (\d+)", int, body) or 0
                if kind >= 1 and s1:
                    width, centre = 80, 5000 + 5 * s1
                    if kind == 2:
                        width = 160
                    elif s2 and abs(s2 - s1) == 8:
                        width, centre = 160, 5000 + 5 * s2
            d["width"], d["centre"] = width, centre
        found[m.group(1)] = d
    return found


def parse_survey(text):
    out, cur = {}, None
    for line in text.splitlines():
        line = line.strip()
        if line.startswith("frequency:"):
            cur = out.setdefault(str(int(number(line))), {})
        elif cur is not None and ":" in line:
            key, val = line.split(":", 1)
            key = {"noise": "noise", "channel active time": "active", "channel busy time": "busy"}.get(key)
            if key:
                cur[key] = number(val)
    return out


def parse_pc_link(text):
    """Find the headset's own access point (its link to the PC adapter) in `iw dev`."""
    best = None
    for block in re.split(r"(?m)^\s*(?=Interface )", text):
        m = re.match(r"Interface (\S+)", block)
        if not m or not (m.group(1) == "wlanap" or re.search(r"^\s*type AP\s*$", block, re.M)):
            continue
        ch = re.search(r"channel \d+ \(([\d.]+) MHz\)(?:, width: (\d+) MHz)?(?:.*?center1: ([\d.]+) MHz)?", block)
        addr = re.search(r"addr ([0-9a-f:]{17})", block)
        link = {"iface": m.group(1), "bssid": addr.group(1) if addr else None, "freq": None}
        if ch:
            freq, width = float(ch.group(1)), int(ch.group(2) or 20)
            link.update(freq=freq, width=width, channel=channel_of(freq),
                        centre=float(ch.group(3)) if ch.group(3) else centre_of(freq, width))
        if best is None or link["iface"] == "wlanap":
            best = link
    return best


def station_signal(text):
    """Signal of the PC adapter in dBm from `iw station dump`, or None.
    The Steam Frame gives 0 when it has no reading, so only believe values below that."""
    for name in ("signal", "signal avg", "last ack signal", "avg ack signal"):
        found = [v for v in map(int, re.findall(r"(?m)^\s*%s:\s*(-?\d+)" % name, text)) if v < 0]
        if found:
            return max(found)
    return None


def ping(host):
    """Five quick pings: (median ms or None, replies, sent). Raises if ping can't run."""
    code, out, err = run(["ping", "-n", "-c", "5", "-i", "0.2", "-W", "1", host], 8)
    if code not in (0, 1):
        raise RuntimeError(err or "ping failed")
    times = [float(t) for t in re.findall(r"time[=<]([\d.]+)", out)]
    # The first reply often includes the radio waking up, so leave it out when there are others.
    use = times[1:] if len(times) > 2 else times
    return (statistics.median(use) if use else None), len(times), 5


def knock(host):
    """Same idea without ping: time a TCP connection. A refusal is an answer too."""
    times = []
    for _ in range(5):
        for port in (80, 443, 53):
            t = time.monotonic()
            try:
                socket.create_connection((host, port), 0.4).close()
            except ConnectionRefusedError:
                pass
            except OSError:
                continue
            times.append((time.monotonic() - t) * 1000)
            break
        time.sleep(0.1)
    use = times[1:] if len(times) > 2 else times
    return (statistics.median(use) if use else None), len(times), 5


def merge(aps, extra):
    known = {a["bssid"] for a in aps}
    for ap in aps:
        d = extra.get(ap["bssid"])
        if d:
            if d["dbm"] is not None:
                ap["dbm"], ap["dbmEstimated"] = round(d["dbm"]), False
            for k in ("util", "stations"):
                ap[k] = d.get(k)
            # Prefer iw's width when it has one: it also knows the exact centre.
            if d.get("width") and (not ap["width"] or d["width"] >= ap["width"]):
                ap["width"], ap["centre"] = d["width"], d["centre"]
    for bssid, d in extra.items():
        if bssid not in known and d["freq"] and d["dbm"] is not None and (d["seen"] or 0) < 60000:
            aps.append({"inuse": d["inuse"], "ssid": d["ssid"], "bssid": bssid, "freq": d["freq"],
                        "dbm": round(d["dbm"]), "dbmEstimated": False, "security": "",
                        "width": d.get("width"), "centre": d.get("centre"),
                        "util": d["util"], "stations": d["stations"]})
    for ap in aps:
        ap["widthAssumed"] = not ap.get("width")
        if not ap.get("width"):
            ap["width"] = 20 if ap["freq"] < 2500 else 80
        ap.setdefault("centre", centre_of(ap["freq"], ap["width"]))
        if ap["centre"] is None:
            ap["centre"] = centre_of(ap["freq"], ap["width"])
        ap["channel"] = channel_of(ap["freq"])
    return aps


def load_json(name, default):
    try:
        with open(os.path.join(DATA, name)) as f:
            val = json.load(f)
        return val if isinstance(val, type(default)) else default
    except (OSError, ValueError):
        return default


def save_json(name, val):
    try:
        os.makedirs(DATA, exist_ok=True)
        tmp = os.path.join(DATA, name + ".tmp")
        with open(tmp, "w") as f:
            json.dump(val, f)
        os.replace(tmp, os.path.join(DATA, name))
    except OSError as e:
        print("Can't save %s: %s" % (name, e), flush=True)


def save_setting(key, val):
    save_json("settings.json", dict(load_json("settings.json", {}), **{key: val}))


class Updates:
    """Optional: off until the person turns it on."""

    def __init__(self):
        self.on = bool(load_json("settings.json", {}).get("updates"))
        self.latest = self.error = None
        self.state, self.problem = None, None     # of an update started with Update now
        if self.on:
            self.check()

    def set(self, on):
        self.on = on
        save_setting("updates", on)
        if on:
            self.check()

    def check(self):
        threading.Thread(target=self._check, daemon=True).start()

    def _check(self):
        try:
            with urllib.request.urlopen(VERSION_URL, timeout=10) as r:
                text = r.read(40).decode("ascii", "replace").strip()
            if not re.fullmatch(r"\d+(\.\d+){1,3}", text):
                raise ValueError("unexpected answer")
            self.latest, self.error = text, None
        except Exception as e:
            self.error = str(e)

    def info(self):
        def key(v):
            return [int(x) for x in v.split(".")]
        new = self.on and self.latest and key(self.latest) > key(VERSION)
        return {"on": self.on, "new": self.latest if new else None, "checked": self.latest is not None,
                "failed": self.error is not None, "state": self.state, "problem": self.problem}

    def install(self):
        if self.state in ("working", "done"):
            return
        self.state, self.problem = "working", None
        threading.Thread(target=self._install, daemon=True).start()

    def _install(self):
        path = None
        try:
            with urllib.request.urlopen(INSTALLER_URL, timeout=30) as r:
                data = r.read(4_000_000)
            text = data.decode("utf-8")
            found = re.search(r'^VERSION = "([\d.]+)"$', text, re.M)
            if not text.startswith("#!/bin/bash") or not text.rstrip().endswith("finish 0") or not found:
                raise ValueError("the download was incomplete")
            newer = [int(x) for x in found.group(1).split(".")] > [int(x) for x in VERSION.split(".")]
            if not newer:
                raise ValueError("there is no newer version yet")
            fd, path = tempfile.mkstemp(suffix=".sh")
            with os.fdopen(fd, "wb") as f:
                f.write(data)
            env = {k: v for k, v in os.environ.items() if k not in ("LD_PRELOAD", "LD_LIBRARY_PATH")}
            env["WCV_UPDATE"] = "1"
            for cmd in (["bash", "-n", path], ["bash", path]):
                p = subprocess.run(cmd, env=env, stdin=subprocess.DEVNULL, capture_output=True, timeout=120)
                if p.returncode:
                    raise ValueError("the installer stopped early")
            self.latest, self.state = found.group(1), "done"
        except Exception as e:
            print("Update failed:", e, flush=True)
            self.state = "failed"
            self.problem = str(e) if isinstance(e, ValueError) else "GitHub couldn't be reached"
        finally:
            if path:
                os.unlink(path)


# The headset's own streaming log. First match wins.
# abort..stuck are faults you can see; the rest are signs of trouble that was repaired in time.
LOG_KINDS = (
    ("abort", "too many packets were missing"), ("abort", "ExperiencedAnUnrecoverableError"),
    ("retry", "substantive retry"), ("dropped", "was entirely dropped"),
    ("stuck", "HardReset: Called"), ("stuck", "CheckStuck"),
    ("refresh", "Asking remote side for a new IFrame"), ("late", "received late metadata"),
    ("audio", "CAudioJitterBuffer underflow"),
)
SEEN = ("abort", "dropped", "stuck")
LOG_FILES = ("~/.local/share/Steam/logs/vrlink.txt", "~/.steam/steam/logs/vrlink.txt", "~/.steam/root/logs/vrlink.txt")


def log_kind(line):
    return next((kind for kind, text in LOG_KINDS if text in line), None)


class StreamLog:
    """Follows the headset's streaming log. Only the kind and time of a fault are kept."""
    STAMP = re.compile(r"^\w{3} (\w{3} \d\d \d{4} \d\d:\d\d:\d\d)(\.\d+)")

    def __init__(self):
        self.path = next((f for f in map(os.path.expanduser, LOG_FILES) if os.path.isfile(f)), None)
        self.pos, self.inode, self.part = 0, None, b""
        self.since = time.time()
        self.source = None      # "file" or "journal" once it has said anything during this recording
        self.next_journal = 0.0
        if self.path:
            st = os.stat(self.path)
            self.pos, self.inode = st.st_size, st.st_ino

    def poll(self):
        found = self._file() if self.source != "journal" else []
        if self.source != "file" and time.monotonic() > self.next_journal:
            self.next_journal = time.monotonic() + 10
            found += self._journal()
        return found

    def _file(self):
        try:
            if not self.path:
                self.path = next((f for f in map(os.path.expanduser, LOG_FILES) if os.path.isfile(f)), None)
                if not self.path:
                    return []
            st = os.stat(self.path)
            if st.st_ino != self.inode or st.st_size < self.pos:    # a new log was started
                self.pos, self.inode, self.part = 0, st.st_ino, b""
            if st.st_size == self.pos:
                return []
            with open(self.path, "rb") as f:
                f.seek(self.pos)
                data = f.read(4_000_000)
                self.pos = f.tell()
        except OSError:
            return []
        lines = (self.part + data).split(b"\n")
        self.part = lines.pop()[-4096:]
        out, now = [], time.time()
        for raw in lines:
            line = raw.decode("utf-8", "replace")
            self.source = "file"
            kind = log_kind(line)
            if not kind:
                continue
            at, m = now, self.STAMP.match(line)
            if m:
                try:
                    t = time.mktime(time.strptime(m.group(1), "%b %d %Y %H:%M:%S")) + float(m.group(2))
                    if now - 90 < t <= now + 2:
                        at = t
                    elif t < now - 90 and (now - t + 2) % 900 > 95:
                        continue        # old lines, read because a new log file was picked up
                except ValueError:
                    pass
            out.append((at, kind))
        return out

    def _journal(self):
        code, text, _ = run(["journalctl", "-t", "vrlink", "-o", "short-unix", "--no-pager", "-q",
                             "--since", "@%d" % self.since], 8)
        out, last = [], self.since
        for line in text.splitlines() if not code else []:
            m = re.match(r"(\d+\.\d+) ", line)
            if not m or float(m.group(1)) <= self.since:
                continue
            last = float(m.group(1))
            self.source = "journal"
            kind = log_kind(line)
            if kind:
                out.append((last, kind))
        self.since = last
        return out


# columns of a recording row
T, PC, HOME, PC_SIG, HOME_SIG, SCAN, GAP, RATE, OTHERS, CPU, HOT = range(11)


def usual(rows, col):
    vals = [r[col] for r in rows if r[col] is not None]
    return statistics.median(vals) if vals else None


def steadied(vals):
    """The signal jumps about from second to second, so take the middle of each three."""
    out = []
    for i, v in enumerate(vals):
        near = [x for x in vals[max(0, i - 1):i + 2] if x is not None]
        out.append(None if v is None else statistics.median_high(near))
    return out


def carrier(rows):
    """Which link carried the stream. Go by the usual second, as one big download over home Wi-Fi can
    outweigh the whole stream. If both did, it's the PC adapter: SteamVR can send the video over both."""
    least = StreamWatch.RULES["pc"][0]
    busy = [r for r in rows if max(r[PC] or 0, r[HOME] or 0) >= least]
    pc, home = (statistics.median([r[k] or 0 for r in busy]) if busy else 0 for k in (PC, HOME))
    return PC if pc >= min(least, home) else HOME


def judge(e, norm, log, scan_share):
    """Most likely cause of one stutter, and whether the evidence is strong."""
    lost = e["abort"] + e["dropped"] + e["retry"]
    trouble = bool(lost or (e["speed"] is not None and e["speed"] < 60) or e["gap"])
    if e["scan"]:
        return "scan", trouble and scan_share < 0.4
    if e["sig"] is not None and (e["sig"] < -70 or e["sig"] <= norm["sig"] - 8):
        return "weak", trouble
    if lost and e["rate"] is not None and norm["rate"] and e["rate"] <= 0.4 * norm["rate"]:
        return "weak", True
    if e["others"] is not None and e["others"] >= 35 and e["others"] >= norm["others"] + 15:
        return "busy", trouble
    if e["home"] is not None and e["home"] >= 30 and e["home"] >= 3 * (norm["home"] or 0):
        return "download", trouble
    if e["stuck"] and not lost:
        return ("hot" if e["hot"] else "decoder"), True
    if e["hot"] or (e["cpu"] is not None and e["cpu"] >= 95 and e["cpu"] >= norm["cpu"] + 15):
        return "hot", False
    if lost:
        return "loss", True
    if log and e["speed"] is not None and e["speed"] < 60:
        # After a hiccup the PC holds frames back for a moment, so less video can still mean Wi-Fi trouble.
        return ("loss", False) if e.get("before") else ("pc", True)
    return "unknown", False


def analyse(rows, faults=(), log=False):
    """Find each stutter and work out what was different at that moment.

    faults: [seconds from start, kind] taken from the headset's streaming log
    """
    empty = {"source": "pc", "typical": None, "moments": [], "buckets": [], "repaired": 0}
    if not rows:
        return empty
    rows = [list(r) + [None] * (11 - len(r)) for r in rows]
    src = carrier(rows)
    sig = PC_SIG if src == PC else HOME_SIG
    speed = [r[src] or 0 for r in rows]
    active = [r for r, v in zip(rows, speed) if v >= 10]
    if len(active) < 5 and src == PC:   # a still desktop needs very little
        active = [r for r, v in zip(rows, speed) if v >= StreamWatch.RULES["pc"][0]]
        active = active if len(active) >= 5 else []
    norm = {"speed": usual(active, src), "sig": usual(active, sig), "gap": usual(active, GAP), "rate": usual(active, RATE),
            "others": usual(active, OTHERS), "cpu": usual(active, CPU), "hot": usual(active, HOT),
            "home": usual(active, HOME) if src == PC else None}
    bases = [statistics.median(speed[max(0, i - 40):i]) if i >= 10 else 0 for i in range(len(rows))]
    times = [r[T] for r in rows]
    by_row = [dict() for _ in rows]
    for t, kind in faults:
        i = min(bisect.bisect_left(times, t), len(rows) - 1)
        by_row[i][kind] = by_row[i].get(kind, 0) + 1

    def froze(i):
        g = rows[i][GAP]
        return g is not None and norm["gap"] is not None and norm["gap"] <= 100 and g >= max(150, 3 * norm["gap"])
    slow = [b >= 10 and v < 0.6 * b for b, v in zip(bases, speed)]
    bad = [b >= 10 and (slow[i] or froze(i) or any(k in by_row[i] for k in SEEN)) for i, b in enumerate(bases)]

    scan_share = sum(1 for r in active if r[SCAN]) / len(active) if active else 0
    moments, i = [], 0
    while i < len(rows):
        if not bad[i]:
            i += 1
            continue
        j = i
        while j + 1 < len(rows) and any(bad[j + 1:j + 4]):
            j += 1
        part, near = rows[i:j + 1], rows[max(0, i - 1):j + 1]
        count = {k: sum(b.get(k, 0) for b in by_row[max(0, i - 1):j + 1]) for k in ("abort", "retry", "dropped", "stuck", "audio")}
        after = speed[j + 1:j + 6]
        seen = any(count[k] for k in SEEN)
        secs = round(part[-1][T] - part[0][T] + 1)
        # If it never picks up again, the stream was stopped or paused: not a stutter.
        if len(after) >= 3 and statistics.median(after) >= 0.5 * bases[i] and (seen or secs <= 30):
            def worst(col, pick):
                vals = [r[col] for r in near if r[col] is not None]
                return pick(vals) if vals else None
            hot = worst(HOT, max)
            # The link rate falls by itself when little is sent, so only look at it while video was flowing.
            rates = [r[RATE] for r in near if r[RATE] is not None and (r[src] or 0) >= 0.4 * bases[i]]
            e = dict(count, speed=round(100 * min(speed[i:j + 1]) / bases[i]), sig=worst(sig, statistics.median), rate=min(rates, default=None),
                     scan=any(r[SCAN] for r in near), others=worst(OTHERS, max), cpu=worst(CPU, max),
                     home=worst(HOME, max) if src == PC else None, hot=bool(hot and hot > (norm["hot"] or 0)),
                     gap=max((rows[k][GAP] for k in range(i, j + 1) if froze(k)), default=None))
            known = {k: e[k] if norm[k] is None and k in ("sig", "others", "cpu") else norm[k] for k in norm}
            e["before"] = sum(b.get(k, 0) for b in by_row[max(0, i - 4):i] for k in ("abort", "retry", "dropped", "late"))
            cause, sure = judge(e, known, log, scan_share)
            moments.append({"t": part[0][T], "secs": secs, "cause": cause, "sure": bool(sure), "seen": bool(seen or e["gap"]), "e": e})
        i = j + 1
    n, buckets = min(220, len(rows)), []
    for b in range(n):
        lo, hi = b * len(rows) // n, max(b * len(rows) // n + 1, (b + 1) * len(rows) // n)
        t0, t1 = rows[lo][T], rows[hi - 1][T]
        buckets.append([round(min(speed[lo:hi]), 1), round(statistics.median(speed[lo:hi]), 1),
                        int(any(r[SCAN] for r in rows[lo:hi])),
                        int(any(m["t"] <= t1 and m["t"] + m["secs"] > t0 for m in moments))])
    in_moment = lambda t: any(m["t"] - 2 <= t <= m["t"] + m["secs"] + 1 for m in moments)
    repaired = sum(1 for t, k in faults if k == "retry" and not in_moment(t)) if len(moments) < 500 else 0
    return {"source": "pc" if src == PC else "home", "typical": round(norm["speed"]) if active else None,
            "norm": {k: None if v is None else round(v, 1) for k, v in norm.items()},
            "stream": len(active), "double": seems_double(active) if src == PC else False,
            "total": len(moments), "moments": moments[:200], "buckets": buckets, "repaired": repaired}


def seems_double(active):
    """Is home Wi-Fi carrying about as much as the PC link, for most of the stream?
    SteamVR can send the video over both at once, which costs airtime."""
    both = [r for r in active if r[PC] is not None and r[HOME] is not None]
    busy = [r for r in both if r[HOME] >= 10 and r[HOME] >= 0.3 * r[PC]]
    return len(both) >= 30 and len(busy) >= 0.6 * len(both)


def summary(res, when, channel):
    """The few numbers worth keeping from a recording, to compare it with later ones."""
    causes = {}
    for m in res["moments"]:
        causes[m["cause"]] = causes.get(m["cause"], 0) + 1
    return {"when": when, "stream": res.get("stream", 0), "typical": res["typical"], "total": res.get("total", 0),
            "bad": sum(m["secs"] for m in res["moments"]), "causes": causes, "channel": channel}


CAUSE_NAMES = {
    "scan": "Headset scanning for Wi-Fi", "weak": "Signal dropped", "busy": "Other networks on the channel",
    "download": "Headset downloading", "decoder": "Video decoder stuck", "hot": "Headset hot or overloaded",
    "loss": "Video lost on the way", "pc": "PC sent less video", "unknown": "No clear cause"}


def report_text(info, pc):
    """A report that is safe to post: no network names, addresses or serial numbers."""
    out = ["Wi-Fi Congestion VR %s stutter report" % VERSION]
    try:
        with open("/etc/os-release") as f:
            rel = dict(l.rstrip("\n").split("=", 1) for l in f if "=" in l)
        out.append("System: %s %s" % (rel.get("NAME", "?").strip('"'), rel.get("VERSION_ID", "?").strip('"')))
    except OSError:
        pass
    when = info["when"] or 0
    out.append("Recorded: %s, %d min %d s" % (time.strftime("%Y-%m-%d %H:%M", time.localtime(when)), info["secs"] // 60, info["secs"] % 60))
    out.append("Stream: %s, %s for %d min" % ("PC adapter" if info["source"] == "pc" else "home Wi-Fi", "nothing seen" if info["typical"] is None else "usually %s Mbit/s" % info["typical"], info.get("stream", 0) // 60))
    if pc and pc.get("freq"):
        out.append("PC link: channel %d, %d MHz" % (pc["channel"], pc["width"]))
    n = info.get("norm") or {}
    out.append("Usual: signal %s dBm, link rate %s Mbit/s, others on channel %s%%, headset load %s%%" % tuple(
        "?" if n.get(k) is None else round(n[k]) for k in ("sig", "rate", "others", "cpu")))
    out.append("Streaming log: %s. Scan tracking: %s. Sent twice: %s" % (
        "yes" if info["log"] else "no", "yes" if info["events"] else "no", "probably" if info.get("double") else "no sign"))
    moments = info["moments"]
    out += ["", "Stutters: %d" % info.get("total", 0)]
    tally = {}
    for m in moments:
        tally[m["cause"]] = tally.get(m["cause"], 0) + 1
    out += ["  %d x %s" % (c, CAUSE_NAMES[k]) for k, c in sorted(tally.items(), key=lambda x: -x[1])]
    if moments:
        out += ["", "Time      Lasted  Speed  Signal  Lost  Repaired  Decoder  Pause   Cause"]
    for m in moments[:60]:
        e = m["e"]
        out.append("%s  %4d s  %4d%%  %6s  %4d  %8d  %7s  %6s  %s%s" % (
            time.strftime("%H:%M:%S", time.localtime(when + m["t"])), m["secs"], e["speed"],
            "?" if e["sig"] is None else round(e["sig"]), e["abort"] + e["dropped"], e["retry"],
            "stuck" if e["stuck"] else "ok", "-" if not e["gap"] else "%d ms" % e["gap"], CAUSE_NAMES[m["cause"]],
            "" if m["sure"] else " (possibly)"))
    if len(moments) > 60:
        out.append("... and %d more" % (info["total"] - 60))
    return "\n".join(out) + "\n"


def for_pc(when, rows, faults, info):
    """The recording itself, for the Windows app to lay over its own timeline.
    Readings, times and causes only: no network names, addresses or serial numbers."""
    src, sig = (PC, PC_SIG) if info["source"] == "pc" else (HOME, HOME_SIG)
    rows = [list(r) + [None] * (11 - len(r)) for r in rows]
    signal = steadied([r[sig] for r in rows])
    return {"kind": "wifi-congestion-recording", "format": 1, "version": VERSION, "when": round(when, 2),
            "source": info["source"], "channel": info.get("channel") or 0,
            "rows": [[r[T], r[src], v, r[SCAN], r[GAP], r[OTHERS], r[CPU], r[HOT]] for r, v in zip(rows, signal)],
            "faults": [{"t": t, "kind": k} for t, k in faults],
            "moments": [{k: m[k] for k in ("t", "secs", "cause", "sure")} for m in info["moments"]]}


def read_number(path):
    try:
        with open(path) as f:
            return int(f.read().split()[0])
    except (OSError, ValueError, IndexError):
        return None


class Share:
    """Lets the Windows app fetch recordings over the headset's own link to the PC adapter.

    That link is a private network between the headset and the adapter. This listens there and
    nowhere else, hands out recordings only (see for_pc), and can't be told to do anything."""
    PORT = 47815
    KEEP = 5

    def __init__(self, scanner):
        self.scanner, self.srv, self.at = scanner, None, None

    @staticmethod
    def address(dev):
        code, out, _ = run(["ip", "-4", "-o", "addr", "show", "dev", dev], 3)
        m = None if code else re.search(r"\binet (\d+\.\d+\.\d+\.\d+/\d+)", out)
        return m.group(1) if m else None

    def loop(self):
        while True:
            try:
                info = self.scanner.pc_link()
                addr = self.address(info["iface"]) if info else None
                want = (info["iface"], addr) if addr else None
                if want != self.at:
                    self.close()
                    if want:
                        self.open(*want)
            except Exception as e:      # the link comes and goes; the next round tries again
                print("PC sharing:", e, flush=True)
            time.sleep(10)

    def close(self):
        if self.srv:
            self.srv.shutdown()
            self.srv.server_close()
        self.srv = self.at = None

    def open(self, dev, addr):
        net = ipaddress.ip_interface(addr)
        recorder = self.scanner.recorder

        class Server(ThreadingHTTPServer):
            daemon_threads = True

            def server_bind(self):
                try:                    # refuse anything that arrives by another network
                    self.socket.setsockopt(socket.SOL_SOCKET, socket.SO_BINDTODEVICE, dev.encode() + b"\0")
                except OSError:
                    pass
                super().server_bind()

        class Handler(BaseHTTPRequestHandler):
            timeout = 5

            def log_message(self, *a):
                pass

            def do_GET(self):
                # The extra header keeps web pages out: a browser won't send it across sites.
                ok = (ipaddress.ip_address(self.client_address[0]) in net.network and not self.headers.get("Origin")
                      and self.headers.get("Host") == "%s:%d" % (net.ip, Share.PORT) and self.headers.get("X-Wifi-Congestion") == "1")
                m = re.fullmatch(r"/recording/(\d+)", self.path)
                val = None
                if ok and self.path == "/recordings":
                    val = {"app": "wifi-congestion-vr", "recordings": recorder.offered()}
                elif ok and m:
                    val = recorder.hand_over(int(m.group(1)))
                body = json.dumps(val, separators=(",", ":")).encode() if val else b""
                self.send_response(200 if val else 404 if ok else 403)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

        self.srv = Server((str(net.ip), self.PORT), Handler)
        self.at = (dev, addr)
        threading.Thread(target=self.srv.serve_forever, daemon=True).start()


class Recorder:
    """Watches a PC stream from the headset's side: once a second for most readings,
    twenty times a second for gaps in the data. It sends nothing over the network."""

    def __init__(self, scanner):
        self.scanner = scanner
        old = load_json("recording.json", {})
        self.rows, self.when = old.get("rows", []), old.get("when")
        self.faults, self.log = old.get("faults", []), old.get("log")
        self.events = old.get("events", False)
        self.on = self.busy = self.auto = False     # auto: started by itself, so it stops by itself
        self.thread = None
        self.cache = (None, None)
        self.watch, self.gap = None, None
        self.sent = None        # the last finished recording that the Windows app fetched
        self.channel = old.get("channel")
        self.past = [p for p in load_json("history.json", []) if isinstance(p, dict) and p.get("when")]
        if self.rows and all(p["when"] != self.when for p in self.past):
            self._remember()

    def _remember(self):
        res = analyse(self.rows, self.faults, bool(self.log))
        if res["typical"]:
            self.past = [p for p in self.past if p["when"] != self.when]
            self.past = sorted(self.past + [summary(res, self.when, self.channel)], key=lambda p: -p["when"])[:10]
            save_json("history.json", self.past)

    def _pc_files(self):
        """Finished recordings kept for the Windows app, newest first: {start: path}."""
        found = {}
        for p in glob.glob(os.path.join(DATA, "for-pc-*.json")):
            m = re.search(r"for-pc-(\d+)-(\d+)\.json$", p)
            if m:
                found[int(m.group(1))] = (p, int(m.group(2)))
        return dict(sorted(found.items(), reverse=True))

    def _keep_for_pc(self):
        res = self.info()
        if not res["typical"]:
            return      # nothing was streamed, so there's nothing to line up with
        for p, _ in [f for w, f in self._pc_files().items() if w == int(self.when)]:
            os.remove(p)
        save_json("for-pc-%d-%d.json" % (self.when, len(self.rows)), for_pc(self.when, self.rows, self.faults, res))
        for p, _ in list(self._pc_files().values())[Share.KEEP:]:
            os.remove(p)

    def offered(self):
        out = [{"when": w, "rows": n, "on": False} for w, (p, n) in self._pc_files().items() if not (self.on and w == int(self.when))]
        if self.on and self.rows:
            out.insert(0, {"when": int(self.when), "rows": len(self.rows), "on": True})
        return out

    def hand_over(self, when):
        """One recording for the Windows app. The PC asks once its stream has ended."""
        if self.on and self.when and when == int(self.when):
            val = for_pc(self.when, list(self.rows), list(self.faults), self.info())
        else:
            p = self._pc_files().get(when)
            val = load_json(os.path.basename(p[0]), {}) if p else {}
            if val:
                self.sent = when
        return val or None

    def report(self):
        """Save the report where the person can find it, and say where."""
        code, out, _ = run(["xdg-user-dir", "DOWNLOAD"])
        folder = out.strip() if not code and os.path.isdir(out.strip()) else os.path.expanduser("~/Downloads")
        os.makedirs(folder, exist_ok=True)
        path = os.path.join(folder, "stutter-report-%s.txt" % time.strftime("%Y-%m-%d-%H%M", time.localtime(self.when)))
        with open(path, "w") as f:
            f.write(report_text(self.info(), dict(self.scanner.state.get("pc") or {}, **({"channel": self.channel} if self.channel else {}))))
        data = path.replace("stutter-report-", "stutter-recording-").replace(".txt", ".json")
        with open(data, "w") as f:
            json.dump(for_pc(self.when, self.rows, self.faults, self.info()), f, separators=(",", ":"))
        return path

    def start(self, auto=False):
        if self.on:
            return
        self.finish()
        self.auto = auto
        self.rows, self.faults, self.log, self.channel = [], [], None, None
        self.when, self.on, self.events = time.time(), True, False
        self.thread = threading.Thread(target=self._run, daemon=True)
        self.thread.start()

    def stop(self):
        self.on = False

    def finish(self):
        """Wait until the recording is on disk."""
        if self.thread:
            self.thread.join(15)

    def _listen(self, proc):
        """The headset's own Wi-Fi scans are a known cause of stutter, so note when they run."""
        for line in proc.stdout:
            if "scan started" in line:
                self.busy = True
            elif "scan finished" in line or "scan aborted" in line:
                self.busy = False

    @staticmethod
    def _bytes(dev):
        return read_number("/sys/class/net/%s/statistics/rx_bytes" % dev)

    def _gaps(self):
        """Longest pause in incoming data during each second, in milliseconds."""
        dev = count = None
        moved = last = time.monotonic()
        while self.on:
            time.sleep(0.05)
            now = time.monotonic()
            if self.watch != dev:
                dev, count = self.watch, None
            new = self._bytes(dev) if dev else None
            if new is None or now - last > 0.12:    # we were held up ourselves, so this can't be trusted
                count, moved = new, now
            elif count is None or new - count > 1500:
                if count is not None:
                    self.gap = max(self.gap or 0, round((now - moved) * 1000))
                count, moved = new, now
            elif now - moved < 5:
                self.gap = max(self.gap or 0, round((now - moved) * 1000))
            last = now

    @staticmethod
    def _cpu():
        try:
            with open("/proc/stat") as f:
                v = [int(x) for x in f.readline().split()[1:9]]
            return sum(v), v[3] + v[4]
        except (OSError, ValueError, IndexError):
            return None

    @staticmethod
    def _throttle():
        """How hard the headset is slowing itself down because of heat. None if it doesn't say."""
        level = None
        for d in glob.glob("/sys/class/thermal/cooling_device*"):
            try:
                with open(d + "/type") as f:
                    kind = f.read().lower()
            except OSError:
                continue
            if any(k in kind for k in ("cpu", "gpu", "devfreq")):
                state = read_number(d + "/cur_state")
                if state is not None:
                    level = (level or 0) + state
        return level

    @staticmethod
    def _airtime(dev, was):
        """Share of time the channel was used by somebody else: (percent or None, counters)."""
        code, out, _ = run(["iw", "dev", dev, "survey", "dump"], 3)
        for block in out.split("Survey data")[1:] if not code else []:
            if "[in use]" not in block:
                continue
            def ms(name):
                m = re.search(r"channel %s time:\s*(\d+) ms" % name, block)
                return int(m.group(1)) if m else None
            now = [ms("active"), ms("busy"), ms("receive"), ms("transmit")]
            if None in now:
                return None, None
            if was:
                d = [a - b for a, b in zip(now, was)]
                if d[0] >= 100 and min(d) >= 0:
                    return max(0, min(100, round(100 * (d[1] - d[2] - d[3]) / d[0]))), now
            return None, now
        return None, None

    def _run(self):
        mine, proc = self.when, None
        try:
            cmd = ["iw", "event"]
            if shutil.which("stdbuf"):
                cmd = ["stdbuf", "-oL"] + cmd
            proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
            threading.Thread(target=self._listen, args=(proc,), daemon=True).start()
        except OSError:
            pass
        self.busy, self.gap = False, None
        threading.Thread(target=self._gaps, daemon=True).start()
        log = StreamLog()
        begin = time.monotonic()
        last, pc, home, n = {}, None, None, 0
        air = others = None
        cpu = self._cpu()
        while self.on and self.when == mine and time.monotonic() - begin < REC_LIMIT:
            tick = time.monotonic()
            if n % 10 == 0:     # the PC link may only appear once streaming starts
                info = self.scanner.pc_link()
                pc = info["iface"] if info else None
                if info and info.get("freq"):
                    self.channel = info["channel"]
                try:
                    home = self.scanner.state["iface"] or self.scanner.interface()
                except RuntimeError:
                    home = None
            if n == 2:
                self.events = bool(proc and proc.poll() is None)
            speeds, now = [], time.time()
            for dev in (pc, home):
                count, mbit = self._bytes(dev) if dev else None, None
                if count is not None:
                    was = last.get(dev)
                    if was and 0 < now - was[0] < 5 and count >= was[1]:
                        mbit = round((count - was[1]) * 8 / 1e6 / (now - was[0]), 2)
                    last[dev] = (now, count)
                speeds.append(mbit)
            self.watch = pc if (speeds[0] or 0) >= (speeds[1] or 0) else home
            gap, self.gap = self.gap, None
            sig = rate = None
            if pc:
                code, out, _ = run(["iw", "dev", pc, "station", "dump"], 3)
                if not code:
                    sig = station_signal(out)
                    found = re.findall(r"(?m)^\s*rx bitrate:\s*([\d.]+) MBit/s", out)
                    rate = max(map(float, found)) if found else None
            if self.watch and n % 2 == 0:
                others, air = self._airtime(self.watch, air)
            link = self.scanner.link()
            new, load = self._cpu(), None
            if cpu and new and new[0] > cpu[0]:
                load = round(100 * (1 - (new[1] - cpu[1]) / (new[0] - cpu[0])))
            cpu = new
            if n:
                self.rows.append([round(tick - begin, 1), speeds[0], speeds[1], sig, link["dbm"] if link else None,
                                  int(self.busy), gap, rate, others, load, self._throttle()])
            self._note(log)
            n += 1
            if n % 60 == 0:
                self._save()
            time.sleep(max(0.05, 1 - (time.monotonic() - tick)))
        log.next_journal = 0
        self._note(log)
        if proc:
            proc.terminate()
        if self.when == mine:
            self._save()
            self._remember()
            try:
                self._keep_for_pc()
            except OSError as e:
                print("Can't keep the recording for the PC:", e, flush=True)
            self.on = False

    def _note(self, log):
        self.faults += [[round(at - self.when, 1), kind] for at, kind in log.poll() if at >= self.when]
        self.log = log.source

    def _save(self):
        save_json("recording.json", {"when": self.when, "events": self.events, "log": self.log,
                                     "channel": self.channel,
                                     "faults": self.faults, "rows": self.rows})

    def info(self):
        rows, faults = list(self.rows), list(self.faults)
        key = (self.when, len(rows), len(faults))
        if self.cache[0] != key:
            self.cache = (key, analyse(rows, faults, bool(self.log)))
        return dict(self.cache[1], on=self.on, when=self.when, events=self.events, log=bool(self.log), sent=bool(self.when) and self.sent == int(self.when),
                    channel=self.channel, past=[p for p in self.past if p["when"] != self.when], secs=round(rows[-1][0]) if rows else 0)


class StreamWatch:
    """Notices a running stream from the amount of data coming in, so scans can stay out of its way."""
    HOLD = 30               # keep waiting this long after it stops: a loading screen can look like the end
    # Mbit/s, and for how many checks in a row. A still desktop streams at about 3.4, and the idle PC link is under 0.7.
    RULES = {"pc": (1.5, 2), "home": (15, 5)}

    def __init__(self):
        self.was, self.count, self.until = {}, {}, {}

    def check(self, devices, now, read=None):
        """devices: {"pc": interface or None, "home": interface or None}. Returns "pc", "home" or None."""
        for kind, dev in devices.items():
            total = (read or Recorder._bytes)(dev) if dev else None
            old, self.was[kind] = self.was.get(kind), (dev, now, total)
            if total is None or not old or old[0] != dev or old[2] is None or total < old[2] or now <= old[1]:
                self.count[kind] = 0
                continue
            limit, needed = self.RULES[kind]
            fast = (total - old[2]) * 8 / 1e6 / (now - old[1]) >= limit
            self.count[kind] = self.count.get(kind, 0) + 1 if fast else 0
            if self.count[kind] >= needed:
                self.until[kind] = now + self.HOLD
        return next((k for k in ("pc", "home") if self.until.get(k, 0) > now), None)


class Scanner:
    def __init__(self):
        self.lock = threading.Lock()
        self.wake = threading.Event()
        self.state = {"aps": [], "survey": {}, "error": None, "iface": None, "pc": None}
        self.last_scan = self.last_try = 0.0
        self.scans = 0      # finished scans, so the page can tell a new one from the same one again
        self.last_client = 0.0
        self.paused = self.scanning = self.want = False
        self.totals = {}
        self.link_cache = (0.0, None)
        self.last_lag = 0.0
        self.lag = {"seq": 0, "ms": None, "got": 0, "sent": 0, "error": None}
        self.heard = {}         # method -> it has worked at least once
        self.updates = self.recorder = None
        self.quit = threading.Event()   # set by the Quit app button
        self.stream, self.streaming, self.devices, self.looked = StreamWatch(), None, {}, None
        self.checking = threading.Lock()
        self.auto = bool(load_json("settings.json", {}).get("autorec"))    # record every PC stream
        self.taken, self.seen_pc = False, -1e9      # this stream has had its recording; when it was last seen

    def interface(self):
        code, out, err = run(["nmcli", "-t", "-f", "DEVICE,TYPE,STATE", "device"])
        if code:
            raise RuntimeError("Can't read Wi-Fi: " + (err or "nmcli failed"))
        rows = [split_terse(l) for l in out.splitlines()]
        rows = [r for r in rows if len(r) >= 3 and r[1] == "wifi"]
        if not rows:
            raise RuntimeError("No Wi-Fi radio was found on this device")
        # wlanap is the Steam Frame's own link to the PC adapter, not a network to survey from.
        rows.sort(key=lambda r: (r[0] == "wlanap", not r[2].startswith("connected"), r[0]))
        return rows[0][0]

    def scan(self, fresh=True):
        dev = self.interface()
        base = "IN-USE,SSID,BSSID,FREQ,SIGNAL,SECURITY"
        tail = ["device", "wifi", "list", "ifname", dev, "--rescan", "yes" if fresh else "no"]
        has_width = True
        code, out, err = run(["nmcli", "-t", "-f", base + ",BANDWIDTH"] + tail, 45)
        if code and "invalid field" in err.lower():
            has_width = False      # NetworkManager older than 1.46
            code, out, err = run(["nmcli", "-t", "-f", base] + tail, 45)
        if code:
            tail[-1] = "no"        # a refused scan can still have a recent list
            fields = base + (",BANDWIDTH" if has_width else "")
            code, out, err2 = run(["nmcli", "-t", "-f", fields] + tail)
            if code:
                raise RuntimeError("Wi-Fi scan failed: " + (err or err2 or "unknown error"))
        aps = parse_nmcli(out, has_width)
        code, dump, _ = run(["iw", "dev", dev, "scan", "dump"])
        aps = merge(aps, parse_iw_scan(dump) if not code else {})
        code, text, _ = run(["iw", "dev", dev, "survey", "dump"])
        survey = {} if code else self.busy(parse_survey(text))
        pc = self.pc_link()
        if pc:
            aps = [a for a in aps if a["bssid"] != pc["bssid"]]
        with self.lock:
            self.state = {"aps": aps, "survey": survey, "error": None, "iface": dev, "pc": pc}
            self.last_scan = time.monotonic()
            self.scans += 1

    def pc_link(self):
        code, out, _ = run(["iw", "dev"])
        pc = None if code else parse_pc_link(out)
        if pc:
            code, out, _ = run(["iw", "dev", pc["iface"], "station", "dump"])
            pc["connected"] = None if code else len(re.findall(r"(?m)^Station ", out))
        return pc

    def measure_lag(self):
        dev = self.state["iface"] or self.interface()
        _, out, _ = run(["ip", "-4", "route", "show", "default", "dev", dev])
        gw = re.search(r"default via ([\d.]+)", out)
        if not gw:
            raise RuntimeError("No router found on this network")
        for method in (ping, knock):
            if self.heard.get(knock) and method is ping and not self.heard.get(ping):
                continue        # this router ignores ping; don't keep trying it
            try:
                ms, got, sent = method(gw.group(1))
            except RuntimeError:
                continue
            if got:
                self.heard[method] = True
            if got or self.heard.get(method):
                return ms, got, sent
        raise RuntimeError("Your router doesn't answer latency tests")

    def lag_loop(self):
        while True:
            if time.monotonic() - self.last_lag > LAG_IDLE:
                time.sleep(0.2)
                continue
            clean = not self.scanning
            try:
                ms, got, sent = self.measure_lag()
                new = {"ms": None if ms is None else round(ms, 1), "got": got, "sent": sent, "error": None}
            except Exception as e:
                new = {"ms": None, "got": 0, "sent": 0, "error": str(e)}
                time.sleep(1)
            # Scanning takes the radio away for a moment, which would look like lag.
            if clean and not self.scanning:
                self.lag = dict(new, seq=self.lag["seq"] + 1)

    def busy(self, survey):
        """Counters only ever grow, so use the change since the last scan when there is one."""
        out = {}
        for f, s in survey.items():
            if not s.get("active") or s.get("busy") is None:
                continue
            pa, pb = self.totals.get(f, (0, 0))
            da, db = s["active"] - pa, s["busy"] - pb
            if da <= 0 or db < 0:
                da, db = s["active"], s["busy"]
            self.totals[f] = (s["active"], s["busy"])
            if da >= 10:
                out[f] = round(min(1, db / da), 3)
        return out

    def look_for_stream(self, now):
        if self.looked is None or (now - self.looked > 30 and None in self.devices.values()):
            self.looked = now
            pc = self.pc_link()
            try:
                home = self.state["iface"] or self.interface()
            except RuntimeError:
                home = None
            self.devices = {"pc": pc["iface"] if pc else None, "home": home}
        self.streaming = self.stream.check(self.devices, now)

    def auto_record(self, now):
        """At most one recording for each PC stream, so pressing Stop is respected until the next one."""
        rec = self.recorder
        if self.streaming == "pc":
            self.seen_pc = now
        if now - self.seen_pc > AUTO_WAIT:
            self.taken = False
            if rec.on and rec.auto:
                rec.stop()
        elif rec.on:
            self.taken = True
        elif self.auto and not self.taken and self.stream.count.get("pc", 0) >= AUTO_AFTER:
            self.taken = True
            rec.start(auto=True)

    def set_auto(self, on):
        self.auto = on
        save_setting("autorec", on)
        if on:
            self.taken = False
        elif self.recorder.on and self.recorder.auto:
            self.recorder.stop()

    def loop(self):
        while True:
            now = time.monotonic()
            # The browser may slow the page down in the background, so recording by itself can't rely on it.
            if self.auto or (now - self.last_client < IDLE_AFTER and self.last_client):
                self.look_for_stream(now)
                if self.recorder:
                    self.auto_record(now)
            watched = now - self.last_client < IDLE_AFTER
            due = not self.last_try or now - self.last_try >= SCAN_EVERY
            # Hold routine scans while they would disturb a measurement.
            measuring = (now - self.last_lag < LAG_IDLE or (self.recorder and self.recorder.on)) and self.last_scan
            # Give a stream that is already running a moment to be noticed before the first scan.
            settled = self.looked is not None and now - self.looked > 3 or self.last_try
            if watched and (self.want or (due and settled and not self.paused and not measuring
                                          and not (self.streaming and self.last_scan))):
                # Opened during a stream: show what the headset already knows instead of scanning.
                fresh = self.want or not self.streaming
                self.want, self.scanning = False, True
                try:
                    self.scan(fresh)
                except Exception as e:
                    with self.lock:
                        self.state = dict(self.state, error=str(e))
                self.last_try = time.monotonic()
                self.scanning = False
            self.wake.wait(1)
            self.wake.clear()

    def snapshot(self):
        with self.lock:
            s = dict(self.state, scans=self.scans)
        s.update(paused=self.paused, scanning=self.scanning, streaming=self.streaming, version=VERSION, autorec=self.auto,
                 age=round(time.monotonic() - self.last_scan) if self.last_scan else None)
        if self.updates:
            s["update"] = self.updates.info()
        if self.recorder:
            s["recording"] = self.recorder.on
        return s

    def check(self):
        """Readings for Check my setup. The page judges them, next to what the last scan heard."""
        with self.checking:
            pc = self.pc_link()
            try:
                home = self.state["iface"] or self.interface()
            except RuntimeError:
                home = None
            with self.lock:
                self.state = dict(self.state, pc=pc, iface=home)
            devs = {"pc": pc["iface"] if pc else None, "home": home}
            count = lambda: {k: Recorder._bytes(d) if d else None for k, d in devs.items()}
            was, begin, near, wifi = count(), time.monotonic(), [], []
            for _ in range(CHECK_SECS):
                time.sleep(1)
                code, out, _err = run(["iw", "dev", devs["pc"], "station", "dump"], 3) if pc else (1, "", "")
                near.append(None if code else station_signal(out))
                link = self.link()
                wifi.append(link["dbm"] if link else None)
            now, secs = count(), time.monotonic() - begin
            mbit = {k: None if was[k] is None or now[k] is None or now[k] < was[k] else round((now[k] - was[k]) * 8 / 1e6 / secs, 1) for k in devs}
            mid = lambda vals: statistics.median_low([v for v in vals if v is not None] or [None])
            # Scan only if the last one is old, and never while something is being streamed or recorded.
            quiet = not (self.streaming or (self.recorder and self.recorder.on)) and all((mbit[k] or 0) < StreamWatch.RULES[k][0] for k in mbit)
            if quiet and (not self.last_scan or time.monotonic() - self.last_scan > 60):
                tried, end = self.last_try, time.monotonic() + 60
                self.want = True
                self.wake.set()
                while self.last_try == tried and time.monotonic() < end:
                    time.sleep(0.1)
            return dict(mbit, near=mid(near), wifi=mid(wifi))

    def link(self):
        """Live signal of the connected network. Cheap, and does not start a scan."""
        at, val = self.link_cache
        if time.monotonic() - at < 0.4:
            return val
        dev, val = self.state["iface"], None
        if dev:
            code, out, _ = run(["iw", "dev", dev, "link"], 3)
            sig = re.search(r"signal: (-?\d+)", out)
            bss = re.search(r"Connected to ([0-9a-f:]{17})", out)
            if not code and sig and bss:
                freq = re.search(r"freq: ([\d.]+)", out)
                val = {"dbm": int(sig.group(1)), "bssid": bss.group(1),
                       "freq": float(freq.group(1)) if freq else None}
        self.link_cache = (time.monotonic(), val)
        return val


def make_handler(scanner, port):
    hosts = {"localhost:%d" % port, "127.0.0.1:%d" % port}

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *a):
            pass

        def reply(self, code, body, kind="application/json"):
            if not isinstance(body, bytes):
                body = json.dumps(body).encode()
            self.send_response(code)
            self.send_header("Content-Type", kind)
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(body)

        def allowed(self):
            # Refuse other websites that try to reach this server through the browser.
            origin = self.headers.get("Origin")
            ok = self.headers.get("Host") in hosts and (
                origin is None or origin.replace("http://", "", 1) in hosts)
            if not ok:
                self.reply(403, {"error": "forbidden"})
            return ok

        def do_GET(self):
            if not self.allowed():
                return
            if self.path == "/":
                with open(os.path.join(HERE, "index.html"), "rb") as f:
                    return self.reply(200, f.read(), "text/html; charset=utf-8")
            if self.path == "/api/ping":
                return self.reply(200, {"app": "wifi-congestion-vr", "quitting": scanner.quit.is_set()})
            if self.path == "/api/state":
                scanner.last_client = time.monotonic()
                return self.reply(200, scanner.snapshot())
            if self.path == "/api/link":
                return self.reply(200, {"link": scanner.link()})
            if self.path == "/api/rec":
                return self.reply(200, scanner.recorder.info())
            if self.path == "/api/lag":
                scanner.last_lag = time.monotonic()
                return self.reply(200, scanner.lag)
            self.reply(404, {"error": "not found"})

        def do_POST(self):
            if not self.allowed():
                return
            if self.path == "/api/scan":
                scanner.want = True
                scanner.wake.set()
            elif self.path in ("/api/pause", "/api/resume"):
                scanner.paused = self.path == "/api/pause"
            elif self.path in ("/api/updates/on", "/api/updates/off"):
                scanner.updates.set(self.path.endswith("on"))
            elif self.path in ("/api/autorec/on", "/api/autorec/off"):
                scanner.set_auto(self.path.endswith("on"))
            elif self.path == "/api/updates/install":
                scanner.updates.install()
            elif self.path == "/api/check":
                return self.reply(200, scanner.check())
            elif self.path == "/api/quit":
                scanner.taken = True        # don't start another one on the way out
                scanner.recorder.stop()
                self.reply(200, {})
                return scanner.quit.set()
            elif self.path == "/api/rec/report":
                try:
                    return self.reply(200, {"path": scanner.recorder.report()})
                except (OSError, TypeError, KeyError) as e:
                    print("Report failed:", e, flush=True)
                    return self.reply(500, {"error": "report"})
            elif self.path == "/api/rec/start":
                scanner.recorder.start()
                return self.reply(200, scanner.recorder.info())
            elif self.path == "/api/rec/stop":
                scanner.recorder.stop()
                return self.reply(200, scanner.recorder.info())
            else:
                return self.reply(404, {"error": "not found"})
            self.reply(200, scanner.snapshot())

    return Handler


PROFILE = "~/.var/app/%s/config/wifi-congestion-vr" % CHROMIUM


def close_browser(proc):
    """The window closes itself when you quit. If it doesn't, ask only our own browser to stop,
    never the Chromium used for normal browsing."""
    ours = ("--user-data-dir=" + os.path.expanduser(PROFILE)).encode()
    for wrappers in (False, True):      # the browser first, so it can shut down tidily
        end = time.monotonic() + 3
        while time.monotonic() < end:
            if proc.poll() is not None:
                return
            time.sleep(0.1)
        for d in glob.glob("/proc/[0-9]*/cmdline"):
            try:
                with open(d, "rb") as f:
                    args = f.read().split(b"\0")
                wrapper = os.path.basename(args[0]) in (b"bwrap", b"flatpak")
                if ours in args and (wrappers or not wrapper) and not any(a.startswith(b"--type=") for a in args):
                    os.kill(int(d.split("/")[2]), signal.SIGTERM)
            except (OSError, ValueError):
                pass


def open_browser(port):
    url = "http://localhost:%d/" % port
    if not shutil.which("flatpak"):
        sys.exit("flatpak is missing, so Chromium can't be started. Open %s yourself." % url)
    # A separate profile keeps this window apart from normal browsing.
    profile = os.path.expanduser(PROFILE)
    return subprocess.Popen(["flatpak", "run", CHROMIUM, "--user-data-dir=" + profile,
                             "--enable-features=OpenXR", "--no-first-run",
                             "--no-default-browser-check", "--app=" + url])


def main():
    ap = argparse.ArgumentParser(description="Wi-Fi Congestion VR")
    ap.add_argument("--no-browser", action="store_true", help="only run the scanner")
    ap.add_argument("--port", type=int, default=PORT)
    ap.add_argument("--check", action="store_true", help="scan once, print what was found, and exit")
    ap.add_argument("--version", action="version", version=VERSION)
    args = ap.parse_args()
    scanner = Scanner()
    if args.check:
        try:
            scanner.scan()
        except RuntimeError as e:
            sys.exit(str(e))
        s = scanner.state
        print("Interface %s, %d networks, airtime data for %d channels" % (s["iface"], len(s["aps"]), len(s["survey"])))
        for a in sorted(s["aps"], key=lambda a: -a["dbm"]):
            print("%5d dBm  ch %-3d %3d MHz  %s" % (a["dbm"], a["channel"], a["width"], a["ssid"] or "(hidden)"))
        pc = s["pc"]
        print("PC link: " + ("not found" if not pc else "%s, channel %d, %d MHz, connected: %s" % (
            pc["iface"], pc["channel"], pc["width"], pc["connected"]) if pc["freq"] else pc["iface"] + ", off"))
        try:
            ms, got, sent = scanner.measure_lag()
            print("Latency to router: %s, %d of %d answered" % ("none" if ms is None else "%.1f ms" % ms, got, sent))
        except RuntimeError as e:
            print("Latency to router: " + str(e))
        log = next((f for f in map(os.path.expanduser, LOG_FILES) if os.path.isfile(f)), None)
        code, out, _ = run(["journalctl", "-t", "vrlink", "-n", "1", "--no-pager", "-q"])
        print("Streaming log: " + ("found" if log else "found in the system journal" if not code and out.strip()
                                   else "not found yet (stream from a PC once, then check again)"))
        return
    for attempt in range(40):
        try:
            srv = ThreadingHTTPServer(("127.0.0.1", args.port), make_handler(scanner, args.port))
            break
        except OSError:
            seen = {}
            try:
                with urllib.request.urlopen("http://127.0.0.1:%d/api/ping" % args.port, timeout=2) as r:
                    seen = json.load(r)
            except Exception:
                pass
            if seen.get("quitting") or (not seen and attempt < 6):
                time.sleep(0.5)         # it was just quit, and is still saving
                continue
            if seen.get("app") != "wifi-congestion-vr":
                sys.exit("Port %d is in use by another program." % args.port)
            if not args.no_browser:
                open_browser(args.port)     # already running: just bring up the window
            return
    else:
        sys.exit("The app is still closing. Try again in a moment.")
    srv.daemon_threads = True
    scanner.updates, scanner.recorder = Updates(), Recorder(scanner)
    threading.Thread(target=scanner.loop, daemon=True).start()
    threading.Thread(target=scanner.lag_loop, daemon=True).start()
    threading.Thread(target=Share(scanner).loop, daemon=True).start()
    if args.no_browser:
        print("Open http://localhost:%d/" % args.port)
        threading.Thread(target=srv.serve_forever, daemon=True).start()
        try:
            scanner.quit.wait()
            scanner.recorder.finish()
        except KeyboardInterrupt:
            pass
        return
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    try:
        browser = open_browser(args.port)
        while browser.poll() is None and not scanner.quit.wait(0.3):
            pass
        # A recording carries on without the window. Reopening the app reconnects to it.
        closed = time.monotonic()
        while not scanner.quit.is_set() and (scanner.recorder.on or (scanner.last_client > closed + 5 and time.monotonic() - scanner.last_client < 90)):
            scanner.quit.wait(1)
        if scanner.quit.is_set():
            close_browser(browser)
        scanner.recorder.finish()
        sys.exit(browser.poll() if not scanner.quit.is_set() else 0)
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
