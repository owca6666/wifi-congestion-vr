#!/usr/bin/env python3
"""Wi-Fi Congestion VR: reads nearby Wi-Fi with nmcli/iw and serves the VR page.

Listens on this device only. Nothing is stored or sent anywhere.
"""
import argparse, json, os, re, shutil, socket, statistics, subprocess, sys, threading, time, urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

VERSION = "1.4"
PORT = 47813
HERE = os.path.dirname(os.path.abspath(__file__))
CHROMIUM = "org.chromium.Chromium"
SCAN_EVERY = 30      # seconds between scans
LAG_IDLE = 3         # stop measuring lag when the page has not asked for this long
IDLE_AFTER = 10      # stop scanning when the page has not asked for this long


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


class Scanner:
    def __init__(self):
        self.lock = threading.Lock()
        self.wake = threading.Event()
        self.state = {"aps": [], "survey": {}, "error": None, "iface": None, "pc": None}
        self.last_scan = self.last_try = 0.0
        self.last_client = 0.0
        self.paused = self.scanning = self.want = False
        self.totals = {}
        self.link_cache = (0.0, None)
        self.last_lag = 0.0
        self.lag = {"seq": 0, "ms": None, "got": 0, "sent": 0, "error": None}
        self.heard = {}         # method -> it has worked at least once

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

    def scan(self):
        dev = self.interface()
        base = "IN-USE,SSID,BSSID,FREQ,SIGNAL,SECURITY"
        tail = ["device", "wifi", "list", "ifname", dev, "--rescan", "yes"]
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

    def loop(self):
        while True:
            now = time.monotonic()
            watched = now - self.last_client < IDLE_AFTER
            due = not self.last_try or now - self.last_try >= SCAN_EVERY
            measuring = now - self.last_lag < LAG_IDLE and self.last_scan
            if watched and (self.want or (due and not self.paused and not measuring)):
                self.want, self.scanning = False, True
                try:
                    self.scan()
                except Exception as e:
                    with self.lock:
                        self.state = dict(self.state, error=str(e))
                self.last_try = time.monotonic()
                self.scanning = False
            self.wake.wait(1)
            self.wake.clear()

    def snapshot(self):
        with self.lock:
            s = dict(self.state)
        s.update(paused=self.paused, scanning=self.scanning, version=VERSION,
                 age=round(time.monotonic() - self.last_scan) if self.last_scan else None)
        return s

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
                return self.reply(200, {"app": "wifi-congestion-vr"})
            if self.path == "/api/state":
                scanner.last_client = time.monotonic()
                return self.reply(200, scanner.snapshot())
            if self.path == "/api/link":
                return self.reply(200, {"link": scanner.link()})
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
            else:
                return self.reply(404, {"error": "not found"})
            self.reply(200, scanner.snapshot())

    return Handler


def open_browser(port):
    url = "http://localhost:%d/" % port
    if not shutil.which("flatpak"):
        sys.exit("flatpak is missing, so Chromium can't be started. Open %s yourself." % url)
    # A separate profile keeps this window apart from normal browsing.
    profile = os.path.expanduser("~/.var/app/%s/config/wifi-congestion-vr" % CHROMIUM)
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
        return
    try:
        srv = ThreadingHTTPServer(("127.0.0.1", args.port), make_handler(scanner, args.port))
    except OSError:
        try:
            with urllib.request.urlopen("http://127.0.0.1:%d/api/ping" % args.port, timeout=2) as r:
                ours = json.load(r).get("app") == "wifi-congestion-vr"
        except Exception:
            ours = False
        if not ours:
            sys.exit("Port %d is in use by another program." % args.port)
        if not args.no_browser:
            open_browser(args.port)     # already running: just bring up the window
        return
    srv.daemon_threads = True
    threading.Thread(target=scanner.loop, daemon=True).start()
    threading.Thread(target=scanner.lag_loop, daemon=True).start()
    if args.no_browser:
        print("Open http://localhost:%d/" % args.port)
        try:
            srv.serve_forever()
        except KeyboardInterrupt:
            pass
        return
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    try:
        sys.exit(open_browser(args.port).wait())
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
