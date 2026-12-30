#!/bin/bash
# Wi-Fi Congestion VR installer for Steam Frame (SteamOS 0.5 or newer).
#   Install or update:  bash install-wifi-congestion-vr.sh
#   Remove:             bash install-wifi-congestion-vr.sh --uninstall
# Installs into your home folder only. Never asks for a password or uses sudo.
set -u
APP=wifi-congestion-vr
DIR="$HOME/.local/share/$APP"
DESKTOP="$HOME/.local/share/applications/$APP.desktop"
CHROMIUM=org.chromium.Chromium

# Double-clicked without a terminal: open one so the progress is visible.
# WCV_UPDATE is set by the Update now button: replace the files and nothing else.
if [ ! -t 1 ] && [ -z "${WCV_TERM:-}${WCV_UPDATE:-}" ] && [ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ] && command -v konsole >/dev/null; then
  WCV_TERM=1 exec konsole -e bash "$(readlink -f "$0")" "$@"
fi
finish() { [ -n "${WCV_TERM:-}" ] && read -rp "Press Enter to close." _; exit "$1"; }
say() { printf '\n%s\n' "$*"; }
fail() { printf '\nNot installed: %s\n' "$*" >&2; finish 1; }

[ "$(id -u)" != 0 ] || fail "run this as your normal user, without sudo."

steam_list() { python3 - "$1" 2>/dev/null <<'__WCV_END__'
# Finds this app's entries in Steam's list of non-Steam games (shortcuts.vdf).
#   count: print how many   tidy: keep one   remove: keep none
# tidy and remove print how many they took out. Prints "?" if the list can't be read safely.
import glob, os, shutil, struct, sys

OURS = ("/.local/share/wifi-congestion-vr/run.sh", "/applications/wifi-congestion-vr.desktop")


def parse(b):
    """Steam's binary format: a type byte, a name, then the value. 8 ends a group."""
    pos = 0

    def text():
        nonlocal pos
        end = b.index(b"\0", pos)
        out, pos = b[pos:end], end + 1
        return out

    def group():
        nonlocal pos
        out = []
        while True:
            kind = b[pos]
            pos += 1
            if kind == 8:
                return out
            name = text()
            if kind == 0:
                value = group()
            elif kind == 1:
                value = text()
            elif kind in (2, 7):
                size = 4 if kind == 2 else 8
                value, pos = b[pos:pos + size], pos + size
            else:
                raise ValueError("unknown type")
            out.append((kind, name, value))
    out = group()
    if b[pos:]:
        raise ValueError("extra data")
    return out


def dump(items):
    out = b""
    for kind, name, value in items:
        out += bytes([kind]) + name + b"\0" + (dump(value) if kind == 0 else value + b"\0" if kind == 1 else value)
    return out + b"\x08"


def ours(entry):
    fields = {n.lower(): v for k, n, v in entry[2] if k == 1}
    return any(o.encode() in fields.get(f, b"") for f in (b"exe", b"shortcutpath", b"launchoptions") for o in OURS)


def played(entry):
    return max([struct.unpack("<I", v)[0] for k, n, v in entry[2] if k == 2 and n.lower() == b"lastplaytime"] or [0])


def main(job):
    paths = {os.path.realpath(p) for r in ("~/.local/share/Steam", "~/.steam/steam", "~/.steam/root")
             for p in glob.glob(os.path.expanduser(r + "/userdata/*/config/shortcuts.vdf"))}
    total, unsure = 0, False
    for path in sorted(paths):
        try:
            with open(path, "rb") as f:
                raw = f.read()
            if not raw:
                continue
            tree = parse(raw)
            # Only touch a file that this can write back exactly as it was.
            if dump(tree) != raw or len(tree) != 1 or tree[0][0] != 0 or any(e[0] != 0 for e in tree[0][2]):
                raise ValueError("unexpected layout")
            entries = tree[0][2]
            mine = [e for e in entries if ours(e)]
            if job == "count":
                total += len(mine)
                continue
            keep = max(mine, key=played) if mine and job == "tidy" else None
            left = [e for e in entries if not ours(e) or e is keep]
            if len(left) == len(entries):
                continue
            new = dump([(0, tree[0][1], [(0, str(i).encode(), e[2]) for i, e in enumerate(left)])])
            shutil.copy2(path, path + ".wcv-backup")
            tmp = path + ".wcv-tmp"
            with open(tmp, "wb") as f:
                f.write(new)
            shutil.copymode(path, tmp)
            os.replace(tmp, path)
            total += len(entries) - len(left)
        except (OSError, ValueError, IndexError):
            unsure = True
    print("?" if unsure and not total else total)


main(sys.argv[1])
__WCV_END__
}
STEAM_RESTART="Restart the headset to see the change in Steam. If an old entry is still there, select it in Steam, then Manage > Remove non-Steam game."

if [ "${1:-}" = "--uninstall" ]; then
  rm -rf "$DIR" "$DESKTOP" "$HOME/.var/app/$CHROMIUM/config/$APP"
  say "Removed. Chromium was left installed."
  case "$(steam_list remove)" in
    0) ;;
    [1-9]*) echo "Also removed from your Steam library. $STEAM_RESTART" ;;
    *) echo "Steam's list couldn't be read. If the app is in your Steam library, select it there, then Manage > Remove non-Steam game." ;;
  esac
  finish 0
fi

for tool in python3 flatpak nmcli; do
  command -v $tool >/dev/null || fail "$tool is missing. This needs to run on the Steam Frame itself, in desktop mode."
done

OS=$(. /etc/os-release 2>/dev/null; echo "${ID:-} ${VERSION_ID:-}")
case "$OS" in
  "steamos 0."[0-4]|"steamos 0."[0-4].*) say "Warning: this headset runs SteamOS ${OS#* }. VR in the browser needs 0.5 or newer, so update in Settings > System." ;;
esac

if [ -z "${WCV_UPDATE:-}" ]; then
major() { flatpak info $CHROMIUM 2>/dev/null | sed -n 's/^ *Version: *\([0-9]*\).*/\1/p' | head -1; }
V=$(major)
if [ -z "$V" ]; then
  say "Installing Chromium from Flathub (a large download)..."
  flatpak install -y --noninteractive flathub $CHROMIUM || {
    flatpak remote-add --user --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo &&
    flatpak install --user -y --noninteractive flathub $CHROMIUM
  } || fail "Chromium could not be installed. Use the Install Chromium shortcut in the headset's + menu, then run this again."
  V=$(major)
elif [ "$V" -lt 157 ]; then
  say "Updating Chromium (you have $V, VR needs 157)..."
  flatpak update -y --noninteractive $CHROMIUM
  V=$(major)
fi
if [ "${V:-0}" -lt 157 ]; then
  say "Warning: Chromium is version ${V:-unknown}. VR needs 157 or newer, so update it in Discover."
fi

OLD=$(sed -n 's/^VERSION = "\(.*\)"/\1/p' "$DIR/server.py" 2>/dev/null)
fi

mkdir -p "$DIR" "$(dirname "$DESKTOP")" || fail "can't write to $DIR."
cat > "$DIR/server.py" <<'__WCV_END__' || fail "can't write to $DIR."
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
__WCV_END__
cat > "$DIR/index.html" <<'__WCV_END__' || fail "can't write to $DIR."
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>Wi-Fi Congestion VR</title>
<style>
:root{color-scheme:dark}
*{box-sizing:border-box}
html,body{margin:0;height:100%;overflow:hidden;background:#0b111a;color:#eaf1f7;font:16px/1.45 "Noto Sans",system-ui,sans-serif}
canvas#gl{position:fixed;inset:0;width:100%;height:100%;touch-action:none;cursor:grab}
canvas#gl.hit{cursor:pointer}
#bar{position:fixed;left:0;right:0;top:0;padding:16px;display:flex;flex-wrap:wrap;gap:12px;align-items:center;pointer-events:none}
#bar>*{pointer-events:auto}
button{font:inherit;font-weight:600;border:0;border-radius:8px;padding:12px 20px;min-height:48px;cursor:pointer;background:#5ef0c0;color:#06231a}
button.alt{background:#22344a;color:#eaf1f7}
button:hover{filter:brightness(1.1)}
button:focus-visible{outline:3px solid #fff;outline-offset:2px}
button[hidden]{display:none}
#msg{max-width:62ch;margin:0;background:#0b111acc;padding:8px 12px;border-radius:8px}
#app{position:fixed;inset:0;overflow:auto;background:#0b111a;font-size:17px;line-height:1.5}
#app[hidden],#app [hidden]{display:none!important}
#app .in{max-width:1500px;margin:0 auto;padding:20px 28px 48px}
#app header{display:flex;flex-wrap:wrap;gap:10px 14px;align-items:center;margin-bottom:18px}
#app header h1{font-size:19px;margin:0 auto 0 0}
#app button{min-height:44px;padding:9px 18px;font-weight:400;background:#22344a;color:#eef4f9}
#app button:hover{filter:none;background:#2c435e}
#app button.go{background:#5ef0c0;color:#06231a;font-weight:600}#app button.go:hover{background:#7ff5cf}
#app button:focus-visible{outline:3px solid #5ef0c0;outline-offset:2px}
#app nav{display:flex;flex-wrap:wrap;gap:6px;border-bottom:1px solid #26394f;margin-bottom:26px}
#app nav button{background:none;border-radius:8px 8px 0 0;border-bottom:3px solid transparent;color:#a9bbcc}
#app nav button:hover{background:#16243a;color:#eef4f9}#app nav button[aria-current=page]{color:#eef4f9;border-color:#5ef0c0;font-weight:600}
#app h2{font-size:32px;line-height:1.2;margin:0 0 6px;font-weight:650}#app h3{font-size:20px;margin:34px 0 10px}
#app p{margin:0 0 10px}.dim{color:#a9bbcc;max-width:78ch}
.row{display:flex;flex-wrap:wrap;gap:10px;margin:18px 0 0}
#app dl{display:flex;flex-wrap:wrap;gap:10px 40px;margin:20px 0 0}#app dt{color:#a9bbcc;font-size:15px}#app dd{margin:0;font-size:21px;font-weight:600;font-variant-numeric:tabular-nums}
#app ol{list-style:none;margin:18px 0 0;padding:0;counter-reset:a}#app ol li{counter-increment:a;position:relative;padding:12px 0 12px 48px;border-top:1px solid #26394f}
#app ol li::before{content:counter(a);position:absolute;left:0;top:13px;width:30px;height:30px;border-radius:50%;background:#22344a;display:grid;place-items:center;font-weight:600}
#app ol.advice li:first-child::before{background:#5ef0c0;color:#06231a}#app ol b{display:block}#app ol span{color:#a9bbcc}
.card{background:#101b2a;border-radius:12px;padding:14px 18px;margin:0 0 14px;position:relative}
.card.set{display:flex;gap:18px;align-items:center;max-width:900px}.card.set>div{flex:1}.card.set b{display:block}.card.set span{color:#a9bbcc}
.card svg{display:block;width:100%;height:auto;overflow:visible}
.top{display:flex;flex-wrap:wrap;gap:4px 14px;align-items:baseline;margin-bottom:6px}.top b{font-size:19px}.top span{color:#a9bbcc}.top .say{color:#eef4f9;font-weight:600}
.dot{display:inline-block;width:12px;height:12px;border-radius:50%;margin-right:8px}
.wrap{overflow-x:auto}#app table{width:100%;border-collapse:collapse;font-variant-numeric:tabular-nums}
#app th{text-align:left;font-weight:500;color:#a9bbcc;font-size:15px}#app th,#app td{padding:9px 16px 9px 0;border-bottom:1px solid #26394f;vertical-align:top}
#app tr.hot td{background:#16243a}#app .good{color:#5ef0c0}#app .bad{color:#f2b233}
#app td button{min-height:0;padding:0;background:none;border-radius:3px;text-decoration:underline;text-decoration-color:#6d86a0;text-underline-offset:3px}#app td button[aria-pressed=true]{color:#5ef0c0}
.meter{display:inline-block;width:150px;height:14px;border-radius:4px;background:#22364e;overflow:hidden;vertical-align:-1px;margin-right:12px}.meter i{display:block;height:100%}
#tip,.tip{position:absolute;z-index:2;width:max-content;max-width:min(340px,60%);background:#1d2f45;border:1px solid #4a617b;border-radius:8px;padding:8px 12px;font-size:15px;line-height:1.4;pointer-events:none;box-shadow:0 4px 16px #0008}#tip b,.tip b{display:block}
.key{display:flex;flex-wrap:wrap;gap:4px 20px;margin-top:10px;color:#a9bbcc;font-size:15px}.key i{display:inline-block;width:12px;height:12px;border-radius:3px;margin-right:7px;vertical-align:-1px}
@media(min-width:1150px){.cols{display:grid;grid-template-columns:minmax(0,1.6fr) minmax(0,1fr);gap:0 44px;align-items:start}#app .cols>div>h3:first-child{margin-top:0}}
@media(max-width:1149px){.cols>div+div{margin-top:34px}}
</style>
</head>
<body>
<canvas id="gl" aria-label="Wi-Fi networks around you, drawn as humps on a ring. Drag to look around."></canvas>
<div id="bar">
  <button id="vr" hidden>Enter VR</button>
  <button id="ar" class="alt" hidden>Enter VR and see my room</button>
  <p id="msg" role="status">Checking for a headset…</p>
</div>
<div id="app" hidden><div class="in">
<header><h1>Wi-Fi Congestion VR</h1><button data-act="quit">Quit app</button></header>
<nav id="tabs" aria-label="Pages"></nav>
<p id="status" class="dim" role="status"></p>
<main id="body"></main>
</div></div>
<script>
"use strict";
const flat3d=location.hash==="#3d";
/* ---------- constants ---------- */
const RAD=Math.PI/180, R=3;
const BANDS=[
  {id:"5",name:"5 GHz",lo:5150,hi:5895,a0:-52,a1:52,ticks:[36,44,52,60,100,108,116,124,132,140,149,157,165],
   blocks:[[36,48],[52,64],[100,112],[116,128],[149,161]]},
  {id:"2",name:"2.4 GHz",lo:2397,hi:2489,a0:-138,a1:-64,ticks:[1,6,11],blocks:[[1,1],[6,6],[11,11]]},
  {id:"6",name:"6 GHz",lo:5935,hi:7125,a0:64,a1:178,ticks:[5,21,37,53,69,85,101,117,133,149,165,181,197,213,229],
   blocks:[[1,13],[17,29],[33,45],[49,61],[65,77],[81,93]]}];
const chFreq=(b,c)=>b.id==="2"?(c===14?2484:2407+5*c):b.id==="5"?5000+5*c:5950+5*c;
const bandOf=f=>f<2500?BANDS[1]:f<5925?BANDS[0]:BANDS[2];
const bearing=(b,f)=>(b.a0+(f-b.lo)/(b.hi-b.lo)*(b.a1-b.a0))*RAD;
const clamp=(x,a,b)=>Math.min(b,Math.max(a,x));
const quality=d=>clamp((d+92)/57,0,1);
const hex=h=>[1,3,5].map(i=>parseInt(h.slice(i,i+2),16)/255);
const YOU=hex("#5ef0c0"),WHITE=[1,1,1],PANEL=hex("#0e1826");
const NETS=["#6aa9e9","#b09af0","#e79ac4","#9fb3c8"].map(hex),mix=(a,b,k)=>a.map((v,i)=>v*(1-k)+b[i]*k);
let netColor=new Map();
function ramp(t){ // quiet -> crowded: dark blue, amber, red
  const s=[[0,hex("#24517d")],[.35,hex("#4d8fc4")],[.62,hex("#f2b233")],[1,hex("#ec4b4f")]];
  t=clamp(t,0,1);
  for(let i=1;i<s.length;i++)if(t<=s[i][0]){const k=(t-s[i-1][0])/(s[i][0]-s[i-1][0]);return s[i][1].map((v,j)=>s[i-1][1][j]*(1-k)+v*k)}
  return s[3][1];
}
const css=c=>"rgb("+c.map(v=>Math.round(v*255)).join()+")";
const verdict=l=>l<.2?"Clear":l<.45?"Light":l<.7?"Busy":"Crowded";
const pct=v=>Math.round(v*100)+"%";

/* ---------- data ---------- */
let S={aps:[],survey:{},error:null,paused:false,scanning:false,age:null},link=null,demo=false,loaded=false;
let mode="spectrum",metric="signal",lag=null,hover=null,tiles=new Map(),dirty=true,notice="";
/* menu: which tab is open, and which page inside it */
let tab="net",page="",small=false,tour=-1,tourFrom=0,rec=null,cmp=null,count=null,picked=0;
const memory=(k,d)=>{try{const v=JSON.parse(localStorage.getItem(k));return v==null?d:v}catch(e){return d}};
const remember=(k,v)=>{try{localStorage.setItem(k,JSON.stringify(v));return true}catch(e){return false}};
let hideNames=memory("hideNames",false),maps=memory("maps",[]);
if(!Array.isArray(maps))maps=[];
/* with names hidden, each network keeps one number for as long as the app is open */
const numbers=new Map();
function nameOf(a){
  if(!hideNames)return a.ssid||"Hidden network";
  if(sameRouter(a,mine()))return "My network";
  const k=a.ssid||a.bssid;if(!numbers.has(k))numbers.set(k,numbers.size+1);return "Network "+numbers.get(k);
}
function demoRec(){
  const buckets=[],E=o=>({abort:0,retry:0,dropped:0,stuck:0,audio:0,speed:92,sig:-46,rate:1200,scan:false,others:9,cpu:48,home:.4,hot:false,gap:null,...o});
  const moments=[{t:288,secs:9,cause:"scan",sure:true,seen:true,e:E({speed:38,scan:true,abort:3,retry:14,gap:210})},
    {t:612,secs:2,cause:"weak",sure:true,seen:true,e:E({speed:51,sig:-73,rate:410,abort:1,retry:6})},
    {t:864,secs:10,cause:"scan",sure:true,seen:true,e:E({speed:41,scan:true,abort:2,retry:9,gap:180})},
    {t:1130,secs:4,cause:"pc",sure:true,seen:false,e:E({speed:22})}];
  for(let i=0;i<220;i++){const t=i*1440/220,w=Math.sin(i*.9)*6+Math.sin(i*.37)*5,m=moments.find(m=>m.t<t+6.6&&m.t+m.secs>t);
    buckets.push([m?150*m.e.speed/100:128+w,m?150*m.e.speed/100+15:150+w,i%44===0&&i>40||m&&m.cause==="scan"?1:0,m?1:0])}
  return {on:false,when:Date.now()/1000-4000,secs:1440,events:true,log:true,source:"pc",typical:150,buckets,moments,total:4,repaired:23,stream:1440,double:false,channel:37,past:[{when:Date.now()/1000-90000,stream:1320,typical:148,total:11,bad:64,causes:{loss:6,scan:3,weak:2},channel:5}],
    norm:{speed:150,sig:-46,gap:16,rate:1200,others:9,cpu:48,home:.3,hot:0}};
}
function demoState(){
  const A=(ssid,freq,width,centre,dbm,util,stations,inuse)=>({ssid,bssid:"02:00:"+((freq*7+dbm*-13)%89+10)+":"+(ssid.length+10)+":"+(-dbm)+":0"+(inuse?1:2),
    freq,width,centre,dbm,util,stations,inuse:!!inuse,channel:Math.round((freq-(freq<2500?2407:freq<5950?5000:5950))/5)});
  return {aps:[A("Lantern House",5180,80,5210,-47,.38,9,1),A("Flat 12",5200,80,5210,-66,.31,4),A("BeechRoad-5G",5220,40,5230,-73,null,null),
    A("Number 9",5500,160,5570,-70,.12,3),A("Attic Router",5745,80,5775,-79,.06,1),A("Lantern House",2437,20,2437,-44,.52,6),
    A("Flat 12",2437,20,2437,-61,.47,5),A("BeechRoad",2412,20,2412,-58,.63,11),A("Printer-Setup",2437,20,2437,-69,null,null),A("Corner Cafe",2462,20,2462,-74,.41,8),
    A("Number 9",2422,40,2432,-77,.35,3),A("",2412,20,2412,-82,null,null),A("Number 9",6135,160,6185,-62,.24,1),A("Lantern House",5975,80,5985,-55,.05,2)],
    survey:{"5180":.44},pc:{iface:"wlanap",freq:6135,width:160,centre:6185,channel:37,connected:1},error:null,paused:false,scanning:false,age:4};
}
const bandNets=b=>S.aps.filter(a=>bandOf(a.freq)===b);
const mine=()=>S.aps.find(a=>link&&a.bssid===link.bssid)||S.aps.find(a=>a.inuse)||null;
function sameRouter(a,m){ // one router often uses neighbouring addresses for each band
  if(!m)return false;
  if(a.bssid===m.bssid||(a.ssid&&a.ssid===m.ssid))return true;
  return !demo&&a.bssid.slice(3,14)===m.bssid.slice(3,14);
}
/* One scan can miss a weak network, and readings wobble, so channels are judged over the last ten scans together.
   Your own router counts only where it is now, or its old channel would look busy after you change it. */
const KEEP=10,SETTLED=4;let past=[],heardAt=null;
function heard(){
  if(S.scans==null||!S.aps.length)return [S.aps];
  if(!past.length||past[past.length-1].id!==S.scans){
    const here=new Set(S.aps.map(a=>a.bssid));
    past=past.filter(p=>p.aps.some(a=>here.has(a.bssid))).concat({id:S.scans,aps:S.aps}).slice(-KEEP); // somewhere else: start again
  }
  const m=mine(),key=S.scans+(m?m.bssid:"");
  if(!heardAt||heardAt.key!==key||heardAt.now!==S.aps){
    const own=S.aps.filter(a=>sameRouter(a,m));
    heardAt={key,now:S.aps,list:past.map((p,i)=>i===past.length-1?S.aps:p.aps.filter(a=>!sameRouter(a,m)).concat(own))};
  }
  return heardAt.list;
}
const earlyNote=()=>{const n=heard().length;return S.scans==null||n>=SETTLED?"":"This is an early reading, from "+n+(n===1?" scan":" scans")+". It settles after "+SETTLED+"."};
/* Is another channel worth the trouble? Not if this one is clear, or the other is only a little quieter. */
const worthIt=(cur,best)=>cur.l>=.2&&cur.l-best.l>=.15;
/* Estimated competition on a 20 MHz slice, 0..1. Strong and busy networks count for more. */
function load(b,f,skipMine){const H=heard();let t=0;for(const aps of H)t+=loadOf(aps,b,f,skipMine);return t/H.length}
function loadOf(aps,b,f,skipMine){
  const m=skipMine?mine():null;let sum=0;
  for(const a of aps){
    if(bandOf(a.freq)!==b||(m&&sameRouter(a,m)))continue;
    const over=Math.min(f+10,a.centre+a.width/2)-Math.max(f-10,a.centre-a.width/2);
    if(over<=0)continue;
    const use=a.util!=null?.25+1.5*a.util:.6;
    sum+=over/20*(.15+.85*quality(a.dbm))*use;
  }
  return 1-Math.exp(-sum);
}
function blockLoad(b,k,skip){let t=0,n=0;for(let c=k[0];c<=k[1];c+=4){t+=load(b,chFreq(b,c),skip);n++}return t/n}
const inBlock=(k,c)=>c>=k[0]&&c<=k[1];
const blockName=k=>k[0]===k[1]?"channel "+k[0]:"channels "+k[0]+"–"+k[1];
function advise(b){
  const m=mine(),nets=bandNets(b);
  let ks=b.blocks;
  // Channels 149+ are restricted in some countries, so suggest them only if someone nearby uses them.
  if(b.id==="5"&&!nets.some(a=>a.channel>=149))ks=ks.slice(0,4);
  const list=ks.map(k=>({k,l:blockLoad(b,k,true)}));
  const best=list.reduce((x,y)=>y.l<x.l-1e-6?y:x);
  const own=nets.find(a=>m&&sameRouter(a,m)),cur=own&&list.find(x=>inBlock(x.k,own.channel));
  const l=cur?cur.l:nets.length?Math.max(...nets.map(a=>load(b,a.freq,false))):0;
  let text;
  if(!nets.length)text="No networks heard here";
  else if(cur&&!worthIt(cur,best))text=cur.l>=.45?"The other channels are no better":"You're already in a good spot";
  else text=(own?"Better: ":"Quietest: ")+blockName(best.k);
  return {l,text,n:nets.length,own,best,cur,move:!!cur&&worthIt(cur,best)};
}
/* the Frame's own radio link to the PC adapter, checked against everything heard nearby */
function pcLink(){
  const p=S.pc;
  if(!p||!p.freq)return {off:true,text:p?"Off until you stream from a PC":"Not found on this headset"};
  const lo=p.centre-p.width/2,hi=p.centre+p.width/2,b=bandOf(p.freq);let t=0,n=0;
  const hits=S.aps.filter(a=>Math.min(hi,a.centre+a.width/2)-Math.max(lo,a.centre-a.width/2)>1).sort((x,y)=>y.dbm-x.dbm);
  for(let f=lo+10;f<hi;f+=20){t+=load(b,f,false);n++}
  const m=mine(),own=hits.find(a=>m&&sameRouter(a,m)),top=hits[0];
  return {p,b,lo,hi,hits,l:n?t/n:0,text:p.connected===0?"On, but no PC is connected":own?"Your own router overlaps it":!top?"Nobody else heard on it":
    "Shared with "+nameOf(top).slice(0,14)+(nameOf(top).length>14?"…":"")+(hits.length>1?" +"+(hits.length-1):"")};
}
/* Channels the PC link could use instead, at its current width. Everything nearby counts, your own router too. */
function pcOptions(){
  const p=S.pc;if(!p||!p.freq||p.freq<5925)return null;
  const w=p.width>=160?160:80,step=w/5,b=BANDS[2],list=[];
  // Above channel 93 is closed to Wi-Fi in some countries, so list it only if someone nearby uses it.
  const top=Math.max(p.centre+p.width/2,...S.aps.filter(a=>a.freq>6425).map(a=>a.centre+a.width/2),6425);
  for(let ch=5,lo=5945;lo+w<=Math.min(top+1,7125);ch+=step,lo+=w){
    let t=0,n=0;for(let f=lo+10;f<lo+w;f+=20){t+=load(b,f,false);n++}
    list.push({ch,l:t/n,now:p.freq>=lo&&p.freq<lo+w});
  }
  const cur=list.find(x=>x.now),best=list.reduce((x,y)=>y.l<x.l-1e-6?y:x),move=!!cur&&worthIt(cur,best);
  const title=move?"Channel "+best.ch+" looks quieter than "+p.channel:cur&&cur.l>=.45?"Channel "+p.channel+" is busy, but the others are no better":"Channel "+p.channel+" is already a good choice";
  return {w,cur,title,best:move||!cur?best:cur,move,list:list.length>6?[...list].sort((x,y)=>y.now-x.now||x.l-y.l).slice(0,6):list};
}
const airtime=a=>{ // measured, if the router or the radio reports it
  if(a.util!=null)return {v:a.util,by:"reported by the router"};
  const s=S.survey[String(Math.round(a.freq))];
  return s!=null?{v:s,by:"measured by the headset"}:null;
};

/* Plain advice, most important first */
function fixes(){
  const m=mine(),out=[],pc=pcLink(),o=pcOptions();
  if(!m)return [{t:"The headset isn't connected to Wi-Fi",how:"Join your home network in the headset's Wi-Fi settings, then scan again."}];
  const d=link?link.dbm:m.dbm,b=bandOf(m.freq),five=advise(BANDS[0]),two=advise(BANDS[1]);
  if(d<-70)out.push({t:"Your Wi-Fi signal is weak here ("+d+" dBm)",how:"Move closer to your router, or use the Room map to find a better spot."});
  if(b.id==="2")out.push({t:"The headset is on the slower 2.4 GHz band",how:five.own?"Join your router's 5 GHz network in the headset's Wi-Fi settings.":"Turn on 5 GHz on your router if it has it, then join that network."});
  if(b.id==="6"&&!pc.off&&pc.p.freq>5925)out.push({t:"Home Wi-Fi and the PC link are both on 6 GHz",how:"Connect the headset to your 5 GHz network, so the PC adapter has 6 GHz to itself."});
  const others=(a)=>S.aps.filter(x=>bandOf(x.freq)===bandOf(a.freq)&&!sameRouter(x,m)&&Math.min(x.centre+x.width/2,a.centre+a.width/2)-Math.max(x.centre-x.width/2,a.centre-a.width/2)>1).sort((x,y)=>y.dbm-x.dbm);
  const shared=a=>{const h=others(a);return h.length?" with "+nameOf(h[0])+(h.length>1?" and "+(h.length-1)+" more":""):""};
  if(five.move)out.push({t:"Your 5 GHz shares channel "+five.own.channel+shared(five.own),how:"In your router's settings, change 5 GHz to channel "+five.best.k[0]+"."});
  if(o&&o.move)out.push({t:"The PC link shares its channels"+(pc.hits.length?" with "+nameOf(pc.hits[0]):""),how:"Channel "+o.best.ch+" looks quieter. Open PC link for the steps."});
  if(two.own&&two.own.width>20)out.push({t:"Your 2.4 GHz network is too wide for a busy band",how:"In your router's settings, set the 2.4 GHz width to 20 MHz."});
  if(two.move)out.push({t:"Your 2.4 GHz shares channel "+two.own.channel+shared(two.own),how:"In your router's settings, change 2.4 GHz to channel "+two.best.k[0]+"."});
  return out;
}

/* Check my setup: is anything likely to spoil a PC stream right now? Same limits as the rest of the app. */
let chk=null;
async function runCheck(){
  tab="pc";page="check";if(chk&&chk.busy)return;
  chk={busy:true};
  try{
    if(demo){await new Promise(r=>setTimeout(r,900));chk={pc:.3,home:.4,near:-46,wifi:-47}}
    else{const c=await call("api/check",true);S=await call("api/state");chk=c}
  }catch(e){chk={failed:true}}
  rebuild();
}
function setup(){ // {bad: what to fix, most important first, rows: [name, reading, true good / false bad / null can't tell], sure, old}
  const c=chk,pc=pcLink(),o=pcOptions(),bad=[],rows=[],on=!pc.off&&pc.p.connected!==0;let sure=true;
  if(c.home==null){rows.push(["Downloads","Couldn't be read",null]);sure=false}
  else{const busy=c.home>=15,v=c.home<1?"None":Math.round(c.home)+" Mbit/s";rows.push(["Downloads",busy?v+" over home Wi-Fi":c.home<1?v:v+", not enough to matter",!busy]);
    if(busy)bad.push({t:"The headset is downloading something",how:"Pause downloads and updates on the headset before you play."+(c.pc>=10?" If there are none, try streaming with home Wi-Fi off.":on?"":" If it's your PC stream over home Wi-Fi, that's fine.")})}
  const d=on?c.near:c.wifi,name=on?"PC adapter signal":"Home Wi-Fi signal";
  if(d==null){rows.push([name,on?"The headset doesn't give a reading":"Not connected",null]);if(!on)sure=false}
  else{const weak=d<-70;rows.push([name,d+" dBm, "+(weak?"weak":"good"),!weak]);
    if(weak)bad.push(on?{t:"The PC adapter's signal is weak",how:"Put the adapter in the open, where it can see the headset, or play closer to it."}
      :{t:"Your home Wi-Fi signal is weak here",how:"Move closer to your router, or use the Room map to find a better spot."})}
  const scanned=!S.error&&S.age!=null;
  if(pc.off||!scanned){rows.push(["PC channel",pc.off?"Can't tell, the PC link is off":"The Wi-Fi scan didn't work",null]);sure=false}
  else{const l=o&&o.cur?o.cur.l:pc.l,better=!!(o&&o.move),move=better&&l>=.45; // a clear channel is fine to play on, even if another is clearer still
    rows.push(["PC channel",pc.p.channel+", "+verdict(l).toLowerCase()+(better?". "+o.best.ch+" looks quieter":l>=.45&&o?", but the others are no better":""),!move]);
    if(move)bad.push({t:"The PC link is on a busy channel",how:(pc.hits.length?"Shared with "+nameOf(pc.hits[0])+(pc.hits.length>1?" and "+(pc.hits.length-1)+" more":"")+". ":"")+"Channel "+o.best.ch+" looks quieter. Press PC channel for the steps."})}
  return {bad,rows,sure,off:pc.off,old:!pc.off&&scanned&&S.age>120?Math.round(S.age/60):0};
}

/* ---------- networking ---------- */
async function call(path,post){
  const r=await fetch(path,{method:post?"POST":"GET",cache:"no-store"});
  if(!r.ok)throw Error(r.status);
  return r.json();
}
function useDemo(){demo=true;loaded=true;S=demoState();link={dbm:-47,bssid:S.aps[0].bssid,freq:5180};lag={ms:4.2,got:5,sent:5};rec=demoRec();S.update={on:false};rebuild()}
let stateKey="",misses=0;
async function pollState(){
  if(!demo)try{
    S=await call("api/state");misses=0;
    if(S.age!=null||S.error)loaded=true;
    if(S.version)document.title="Wi-Fi Congestion VR "+S.version;
    const key=JSON.stringify([S.scans,S.aps,S.error,S.paused,S.scanning,S.streaming,S.update,S.recording,S.autorec]);
    if(key!==stateKey){stateKey=key;heard();rebuild()}
  }catch(e){
    if(!loaded&&!misses&&location.protocol==="file:")useDemo();
    else if(++misses>2){loaded=true;S={...S,error:"The scanner stopped. Close this window and open the app again."};rebuild()}
  }
  setTimeout(pollState,2000);
}
async function pollLink(){
  if(!demo&&loaded)try{
    const was=JSON.stringify(link);link=(await call("api/link")).link;
    const m=S.aps.find(a=>a.inuse);
    if(!link&&m)link={dbm:m.dbm,bssid:m.bssid,freq:m.freq};
    if(JSON.stringify(link)!==was)dirty=true;
  }catch(e){}
  setTimeout(pollLink,700);
}
async function pollLag(){
  if(!demo&&loaded&&mode==="map")try{
    const n=await call("api/lag");
    if(!lag||n.seq!==lag.seq){lag=n;lag.fresh=true;dirty=true}
  }catch(e){}
  setTimeout(pollLag,400);
}
async function pollRec(){
  if(!demo&&loaded&&(!xr&&!flat3d?wtab==="rec":tab==="pc"&&page.startsWith("rec")&&(page==="rec"||!rec)))try{rec=await call("api/rec");dirty=true}catch(e){}
  clearTimeout(pollRec.t);pollRec.t=setTimeout(pollRec,1500);
}
pollRec.now=()=>{clearTimeout(pollRec.t);pollRec()};
async function act(id){
  notice="";
  if(id==="mode")id=tab==="map"?"tab:net":"tab:map";
  if(id.startsWith("tab:")){tab=id.slice(4);page="";count=null;mode=tab==="map"?"map":"spectrum"}
  if(id.startsWith("page:"))page=id.slice(5);
  if(id.startsWith("pick:"))picked=+id.slice(5);
  if(id==="clear")tiles.clear();
  if(id==="check")runCheck();
  if(id==="mprev"||id==="mnext"){const n=rec.moments.length;moment=(moment+(id==="mnext"?1:n-1))%n}
  if(id==="olderrec")older=(older+1)%rec.past.length;
  if(id==="report")try{if(!demo){await call("api/rec/report",true);notice="Saved a report and a PC app file to Downloads"}else notice="This is a preview, so that button does nothing here"}catch(e){notice="The report couldn't be saved"}
  if(id==="install"&&!demo)try{S=await call("api/updates/install",true)}catch(e){}
  if(id==="recstart")moment=0;
  if(id==="names"){hideNames=!hideNames;remember("hideNames",hideNames)}
  if(id==="small")small=!small;
  if(id==="tour")tour=tourFrom=0;
  if(id==="tournext")tour++;
  if(id==="tourskip"||id==="upyes"||id==="upno"){tour=-1;remember("toured",true)}
  if(id==="save"){if(tiles.size)countdown("save",saveMap);else notice="Walk around first, then save the map"}
  if(id==="compare"){const m=maps[picked];if(m){if(m.sid===sid)startCompare(m,m.pose);else countdown("line up",p=>startCompare(m,p))}}
  if(id==="delete"){maps.splice(picked,1);remember("maps",maps);picked=0;if(!maps.length)page=""}
  if(id==="stopcmp")cmp=null;
  if(id==="cmpview")cmp.view={change:"before",before:"after",after:"change"}[cmp.view];
  if(id==="cancel")count=null;
  if(id==="metric")metric=metric==="lag"?"signal":"lag";
  if(id==="room"){
    if(!see){toAR=true;xr.end();return}
    if(mode==="map"){mapDim=1-mapDim;remember("mapDim",mapDim)}else{dimStep=(dimStep+1)%3;remember("dim",dimStep)}
  }
  if(id==="centre"){wantCentre=true;panel=[...DESK0];look=null;wristAt=null;try{localStorage.removeItem("desk");localStorage.removeItem("wrist")}catch(e){}}
  if(id==="exit"&&xr)xr.end();
  if(id==="demo")useDemo();
  if(id==="quit"){
    if(demo)notice="This is a preview, so that button does nothing here";
    else{
      if(xr)try{await xr.end()}catch(e){}
      try{await call("api/quit",true)}catch(e){}
      document.body.textContent="The app has closed. You can close this window.";document.body.style.padding="24px";window.close();return;
    }
  }
  if((id==="scan"||id==="pause")&&!demo)try{S=await call(id==="scan"?"api/scan":S.paused?"api/resume":"api/pause",true)}catch(e){}
  if(!demo&&(id==="recstart"||id==="recstop"))try{rec=await call(id==="recstart"?"api/rec/start":"api/rec/stop",true);S.recording=rec.on}catch(e){}
  if(!demo&&(id==="upyes"||id==="upno"||id==="updates")){const on=id==="upyes"||(id==="updates"&&!(S.update&&S.update.on));
    try{S=await call("api/updates/"+(on?"on":"off"),true)}catch(e){}}
  if(!demo&&id==="autorec")try{S=await call("api/autorec/"+(S.autorec?"off":"on"),true)}catch(e){}
  if(demo&&/^(recst|up|autorec)/.test(id))notice="This is a preview, so that button does nothing here";
  if(demo&&id==="pause")S.paused=!S.paused;
  rebuild();
}

/* ---------- small maths ---------- */
const mul=(a,b)=>{const o=new Float32Array(16);for(let c=0;c<4;c++)for(let r=0;r<4;r++)for(let k=0;k<4;k++)o[c*4+r]+=a[k*4+r]*b[c*4+k];return o};
const persp=(fy,as,n,f)=>{const t=1/Math.tan(fy/2);return new Float32Array([t/as,0,0,0,0,t,0,0,0,0,(f+n)/(n-f),-1,0,0,2*f*n/(n-f),0])};
const sub=(a,b)=>[a[0]-b[0],a[1]-b[1],a[2]-b[2]],add=(a,b,k=1)=>[a[0]+b[0]*k,a[1]+b[1]*k,a[2]+b[2]*k];
const dot=(a,b)=>a[0]*b[0]+a[1]*b[1]+a[2]*b[2],cross=(a,b)=>[a[1]*b[2]-a[2]*b[1],a[2]*b[0]-a[0]*b[2],a[0]*b[1]-a[1]*b[0]];
const norm=a=>{const l=Math.hypot(...a)||1;return a.map(v=>v/l)};
const xf=(m,p,w)=>[0,1,2].map(i=>m[i]*p[0]+m[4+i]*p[1]+m[8+i]*p[2]+m[12+i]*w);
const pol=(r,a,y)=>[r*Math.sin(a),y,-r*Math.cos(a)];
/* The ring has its own frame: placed where you stood, turned the way you faced. */
let ring={p:[0,0,0],yaw:0,eye:1.6},desk={p:[0,0,0],yaw:0},wantCentre=false;
const place=(f,y=0)=>{const c=Math.cos(f.yaw),s=Math.sin(f.yaw);return new Float32Array([c,0,-s,0,0,1,0,0,s,0,c,0,f.p[0],y,f.p[2],1])};
const toLocal=(f,p,w)=>{const q=w?sub(p,f.p):p,c=Math.cos(f.yaw),s=Math.sin(f.yaw);return [q[0]*c-q[2]*s,q[1],q[0]*s+q[2]*c]};
const baseY=()=>ring.eye-.62;

/* ---------- WebGL ---------- */
const cv=document.getElementById("gl"),real=cv.getContext("webgl2",{antialias:true,alpha:false,xrCompatible:true});
/* without 3D only the room map is lost, so the window gets one that does nothing */
const gl=real||new Proxy({},{get:()=>()=>1});
if(!real&&flat3d){document.getElementById("msg").textContent="This browser can't draw 3D. Turn on hardware acceleration and reload.";throw Error("no webgl2")}
function prog(v,f){
  const p=gl.createProgram();
  for(const [t,s] of [[gl.VERTEX_SHADER,v],[gl.FRAGMENT_SHADER,f]]){const h=gl.createShader(t);gl.shaderSource(h,"#version 300 es\nprecision highp float;"+s);gl.compileShader(h);if(!gl.getShaderParameter(h,gl.COMPILE_STATUS))throw Error(gl.getShaderInfoLog(h));gl.attachShader(p,h)}
  gl.bindAttribLocation(p,0,"p");gl.bindAttribLocation(p,1,"c");gl.linkProgram(p);return p;
}
const PC=prog("in vec3 p;in vec4 c;uniform mat4 m;out vec4 v;void main(){v=c;gl_Position=m*vec4(p,1.);}","in vec4 v;out vec4 o;void main(){o=vec4(v.rgb*v.a,v.a);}");
const PT=prog("in vec3 p;in vec4 c;uniform mat4 m;out vec2 u;void main(){u=c.xy;gl_Position=m*vec4(p,1.);}","in vec2 u;uniform sampler2D t;out vec4 o;void main(){o=texture(t,u);}");
const uC=gl.getUniformLocation(PC,"m"),uT=gl.getUniformLocation(PT,"m");
class Mesh{
  constructor(){this.v=[];this.n=0;this.vao=gl.createVertexArray();this.b=gl.createBuffer();gl.bindVertexArray(this.vao);gl.bindBuffer(gl.ARRAY_BUFFER,this.b);
    gl.enableVertexAttribArray(0);gl.vertexAttribPointer(0,3,gl.FLOAT,false,28,0);gl.enableVertexAttribArray(1);gl.vertexAttribPointer(1,4,gl.FLOAT,false,28,12)}
  quad(a,b,c,d,ca,cb,cc,cd){for(const [p,k] of [[a,ca],[b,cb],[c,cc],[a,ca],[c,cc],[d,cd]])this.v.push(p[0],p[1],p[2],k[0],k[1],k[2],k[3]);return this}
  up(){gl.bindBuffer(gl.ARRAY_BUFFER,this.b);gl.bufferData(gl.ARRAY_BUFFER,new Float32Array(this.v),gl.DYNAMIC_DRAW);this.n=this.v.length/7;this.v=[];return this}
  draw(){if(this.n){gl.bindVertexArray(this.vao);gl.drawArrays(gl.TRIANGLES,0,this.n)}}
}
const rgba=(c,a)=>[c[0],c[1],c[2],a];
function texture(canvas,old){
  const t=old||gl.createTexture();gl.bindTexture(gl.TEXTURE_2D,t);
  gl.pixelStorei(gl.UNPACK_PREMULTIPLY_ALPHA_WEBGL,true);
  gl.texImage2D(gl.TEXTURE_2D,0,gl.RGBA,gl.RGBA,gl.UNSIGNED_BYTE,canvas);gl.generateMipmap(gl.TEXTURE_2D);
  gl.texParameteri(gl.TEXTURE_2D,gl.TEXTURE_MIN_FILTER,gl.LINEAR_MIPMAP_LINEAR);
  gl.texParameteri(gl.TEXTURE_2D,gl.TEXTURE_WRAP_S,gl.CLAMP_TO_EDGE);gl.texParameteri(gl.TEXTURE_2D,gl.TEXTURE_WRAP_T,gl.CLAMP_TO_EDGE);
  return t;
}
const FONT='"Noto Sans",system-ui,sans-serif',labels=new Map();
function label(text,color,bg){
  const k=text+"|"+color+"|"+bg;let l=labels.get(k);
  if(!l){
    if(labels.size>300){for(const o of labels.values())gl.deleteTexture(o.t);labels.clear()}
    const c=document.createElement("canvas"),x=c.getContext("2d");x.font="600 56px "+FONT;
    c.width=Math.ceil(x.measureText(text).width)+44;c.height=84;
    if(bg){x.fillStyle=bg;x.beginPath();x.roundRect(0,0,c.width,84,18);x.fill()}
    x.font="600 56px "+FONT;x.fillStyle=color;x.textBaseline="middle";x.fillText(text,22,45);
    l={t:texture(c),r:c.width/84};labels.set(k,l);
  }
  return l;
}
/* text quads: rebuilt with the scene, drawn one texture at a time */
class Texts{
  constructor(){this.m=new Mesh();this.t=[]}
  add(l,c,right,up,h){const w=h*l.r/2,g=h/2,P=(s,t)=>add(add(c,right,s*w),up,t*g);
    this.m.quad(P(-1,-1),P(1,-1),P(1,1),P(-1,1),[0,1,0,0],[1,1,0,0],[1,0,0,0],[0,0,0,0]);this.t.push(l.t)}
  up(){this.m.up();this.d=this.t;this.t=[]}
  draw(){gl.bindVertexArray(this.m.vao);(this.d||[]).forEach((t,i)=>{gl.bindTexture(gl.TEXTURE_2D,t);gl.drawArrays(gl.TRIANGLES,i*6,6)})}
}
const ringMesh=new Mesh(),ringText=new Texts(),floorMesh=new Mesh(),tileMesh=new Mesh(),tileText=new Texts(),rayMesh=new Mesh(),deskMesh=new Mesh();

/* ---------- spectrum ring ---------- */
const topOf=a=>.1+1.15*quality(a.dbm);
function profile(a,f){const h=a.width/2,s=Math.min(a.width*.14,6),d=Math.abs(f-a.centre);if(d>=h+s)return 0;if(d<=h-s)return 1;const k=(h+s-d)/(2*s);return k*k*(3-2*k)}
function tangent(a){return [Math.cos(a),0,Math.sin(a)]}
function paintNets(aps,me){netColor=new Map();let nc=0;for(const a of aps){const k=a.ssid||a.bssid;if(!netColor.has(k))netColor.set(k,sameRouter(a,me)?YOU:NETS[nc++%NETS.length])}}
function buildRing(){
  const y0=baseY(),me=mine(),aps=[...S.aps].sort((a,b)=>b.dbm-a.dbm),taken=[];
  // colours go by network name, so one router keeps its colour on every band
  paintNets(aps,me);
  const wall=(p,q,lo,hi,c,r=R+.03)=>ringMesh.quad(pol(r,p,lo),pol(r,q,lo),pol(r,q,hi),pol(r,p,hi),c,c,c,c);
  for(const b of BANDS){
    // solid panel, so nothing in the room shows through behind the networks
    const A=(b.a0-3)*RAD,Z=(b.a1+3)*RAD,N=40,back=rgba(PANEL,1),edge=rgba(hex("#3b536d"),1);
    for(let i=0;i<N;i++){
      const p=A+(Z-A)*i/N,q=A+(Z-A)*(i+1)/N;
      wall(p,q,y0-.32,y0+1.92,back);wall(p,q,y0+1.905,y0+1.92,edge);wall(p,q,y0-.32,y0-.305,edge);
      for(const d of [-50,-70])wall(p,q,y0+topOf({dbm:d})-.003,y0+topOf({dbm:d})+.003,rgba(hex("#2a3d52"),1),R+.02);
    }
    wall(A,A+.005,y0-.32,y0+1.92,edge);wall(Z-.005,Z,y0-.32,y0+1.92,edge);
    for(const [d,t] of [[-50,"Strong"],[-70,"Weak"]])ringText.add(label(t,"#a9bbcc","#0e1826"),pol(R,Z-.085,y0+topOf({dbm:d})),tangent(Z-.085),[0,1,0],.085);
    // congestion strip under the humps, coloured per 5 MHz
    for(let f=b.lo;f<b.hi;f+=5){
      const e=Math.min(b.hi,f+5),l=load(b,f+2.5,false),c=rgba(l<.02?hex("#1d3550"):ramp(l),1),p=bearing(b,f),q=bearing(b,e);
      ringMesh.quad(pol(R,p,y0-.14),pol(R,q,y0-.14),pol(R,q,y0-.01),pol(R,p,y0-.01),c,c,c,c);
    }
    for(const t of b.ticks){const a=bearing(b,chFreq(b,t));ringText.add(label(String(t),"#eaf1f7"),pol(R,a,y0-.225),tangent(a),[0,1,0],.125)}
    const v=advise(b),mid=(b.a0+b.a1)/2*RAD,tag=label(v.n?verdict(v.l):"Empty",v.n&&v.l>=.45?"#0b111a":"#ffffff",v.n?css(ramp(v.l)):"#2a3d52"),
      name=label(b.name,"#ffffff"),cnt=label(v.n+(v.n===1?" network":" networks"),"#c3d2e0"),h=.17,w=[name,tag,cnt].map(l=>l.r*h),gap=.05;
    let x=-(w[0]+w[1]+w[2]+2*gap)/2;
    [name,tag,cnt].forEach((l,i)=>{const at=mid+(x+w[i]/2)/R;ringText.add(l,pol(R,at,y0+1.76),tangent(at),[0,1,0],h);x+=w[i]+gap});
  }
  const pc=pcLink();
  if(!pc.off){ // PC link: a white bracket spanning its channels
    const p=bearing(pc.b,Math.max(pc.b.lo,pc.lo)),q=bearing(pc.b,Math.min(pc.b.hi,pc.hi)),N=16,c=rgba(WHITE,1),bg=rgba(hex("#22364e"),1);
    for(let i=0;i<N;i++){const u=p+(q-p)*i/N,v=p+(q-p)*(i+1)/N;wall(u,v,y0,y0+1.42,bg,R+.01);wall(u,v,y0+1.405,y0+1.42,c,R)}
    wall(p-.0025,p+.0025,y0,y0+1.42,c,R);wall(q-.0025,q+.0025,y0,y0+1.42,c,R);
    const l=label("PC link","#0b111a","#ffffff"),mid=(p+q)/2;ringText.add(l,pol(R-.02,mid,y0+1.49),tangent(mid),[0,1,0],.115);
    taken.push({a:mid,w:.115*l.r/R/2,y:y0+1.49});
  }
  const spanOf=a=>a.width/2+Math.min(a.width*.14,6);
  const outline=(a,r,col,lw)=>{const b=bandOf(a.freq),lo=Math.max(b.lo,a.centre-spanOf(a)),hi=Math.min(b.hi,a.centre+spanOf(a)),H=topOf(a),N=36,c=rgba(col,1),P=[];
    for(let j=0;j<=N;j++){const f=lo+(hi-lo)*j/N;P.push([bearing(b,f),y0+profile(a,f)*H])}
    for(let j=0;j<N;j++){ // offset along the normal, so steep sides are as thick as the top
      const [p,yp]=P[j],[q,yq]=P[j+1],dx=(q-p)*R,dy=yq-yp,L=Math.hypot(dx,dy)||1,nx=-dy/L*lw/R,ny=dx/L*lw;
      ringMesh.quad(pol(r,p-nx,yp-ny),pol(r,q-nx,yq-ny),pol(r,q+nx,yq+ny),pol(r,p+nx,yp+ny),c,c,c,c)}};
  // tallest at the back, so every top edge stays visible even though the shapes are solid
  aps.forEach((a,i)=>{
    const b=bandOf(a.freq),r=R-.012*(i+1),own=me&&a.bssid===me.bssid,hot=hover===a.bssid,col=own?YOU:netColor.get(a.ssid||a.bssid),H=topOf(a);
    const lo=Math.max(b.lo,a.centre-spanOf(a)),hi=Math.min(b.hi,a.centre+spanOf(a)),N=36,top=rgba(mix(PANEL,col,hot?.72:.52),1),bot=rgba(mix(PANEL,col,hot?.5:.3),1);
    for(let j=0;j<N;j++){
      const f=lo+(hi-lo)*j/N,g=lo+(hi-lo)*(j+1)/N,p=bearing(b,f),q=bearing(b,g);
      ringMesh.quad(pol(r,p,y0),pol(r,q,y0),pol(r,q,y0+profile(a,g)*H),pol(r,p,y0+profile(a,f)*H),bot,bot,top,top);
    }
    outline(a,r,hot?WHITE:col,hot?.014:.01);
  });
  const hotAp=aps.find(a=>a.bssid===hover);if(hotAp)outline(hotAp,R-.2,WHITE,.014);
  // names: strongest first, moved up when they would collide, dropped if there is no room
  for(const a of [...aps].sort((x,y)=>(y.bssid===hover)-(x.bssid===hover))){
    const b=bandOf(a.freq),own=me&&a.bssid===me.bssid,hot=a.bssid===hover,ang=bearing(b,clamp(a.centre,b.lo,b.hi));
    let name=nameOf(a);if(name.length>20)name=name.slice(0,19)+"…";
    const l=label(name+"  "+a.dbm,hot||own?"#06231a":"#ffffff",hot?"#ffffff":own?"#5ef0c0":"#0b111a"),h=.105,w=h*l.r/R/2+.008;
    let y=y0+topOf(a)+.08,ok=false;
    for(let t=0;t<6&&!ok;t++){ok=!taken.some(k=>Math.abs(k.a-ang)<k.w+w&&Math.abs(k.y-y)<h+.008);if(!ok)y+=.045}
    if((!ok||y>y0+1.6)&&!hot)continue;
    y=Math.min(y,y0+1.6);
    taken.push({a:ang,w,y});
    ringText.add(l,pol(R-.25,ang,y),tangent(ang),[0,1,0],h);
  }
  ringMesh.up();ringText.up();
}
function buildFloor(){
  const c=rgba(hex("#38506a"),.55),z=rgba(hex("#38506a"),0),w=.006;
  for(let i=-6;i<=6;i++){const g=i*.5,k=Math.abs(i)>5?z:c;
    floorMesh.quad([g-w,0,-3],[g+w,0,-3],[g+w,0,0],[g-w,0,0],z,z,k,k).quad([g-w,0,0],[g+w,0,0],[g+w,0,3],[g-w,0,3],k,k,z,z);
    floorMesh.quad([-3,0,g-w],[-3,0,g+w],[0,0,g+w],[0,0,g-w],z,z,k,k).quad([0,0,g-w],[0,0,g+w],[3,0,g+w],[3,0,g-w],k,k,z,z)}
  floorMesh.up();
}

/* ---------- room map: half-metre floor tiles of your own signal ---------- */
const CELL=.5,sigColor=d=>ramp(1-quality(d)*1.05);
const lagColor=ms=>ramp(Math.log(Math.max(ms,3)/3)/Math.log(20)); // 3 ms blue, 60 ms red
const median=a=>{const s=[...a].sort((x,y)=>x-y),m=s.length>>1;return s.length%2?s[m]:(s[m-1]+s[m])/2};
function tileAt(x,z){
  const i=Math.round(x/CELL),j=Math.round(z/CELL),k=i+","+j;let t=tiles.get(k);
  if(!t)tiles.set(k,t={i,j,d:null,n:0,lags:[],got:0,sent:0});
  return t;
}
function sampleSignal(x,z,d){const t=tileAt(x,z);t.n=Math.min(t.n+1,12);t.d=t.d==null?d:t.d+(d-t.d)/t.n;dirty=true}
function sampleLag(x,z,l){const t=tileAt(x,z);t.got+=l.got;t.sent+=l.sent;if(l.ms!=null){t.lags.push(l.ms);if(t.lags.length>9)t.lags.shift()}dirty=true}
const latencyOf=t=>t.lags.length?median(t.lags):null;
function tileLook(t){
  if(metric==="signal")return t.d==null?null:{c:sigColor(t.d),s:String(Math.round(t.d))};
  if(!t.sent)return null;
  if(!t.lags.length)return {c:ramp(1),s:"lost"};
  const ms=latencyOf(t);return {c:t.got/t.sent<.8?ramp(1):lagColor(ms),s:ms<10?ms.toFixed(1):String(Math.round(ms))};
}
/* best place to play: strong signal and low latency count equally */
const bestSpot=()=>bestOf(tiles.values());
function bestOf(tiles){
  let best=null,n=0;
  for(const t of tiles){
    if(t.d==null)continue;n++;
    const ms=latencyOf(t);if(t.sent&&(ms==null||t.got/t.sent<.8))continue;
    const q=ms==null?quality(t.d)*.8:.5*quality(t.d)+.5*(1-clamp(Math.log(Math.max(ms,3)/3)/Math.log(20),0,1));
    if(!best||q>best.q)best={t,q};
  }
  return n>=4&&best?best.t:null;
}
/* Saved maps are stored relative to where you stood and faced, so they can be lined up again later. */
const newSid=()=>Math.random().toString(36).slice(2);
let sid=newSid();
function countdown(why,fn){count={why,fn,until:performance.now()+4000,shown:0}}
function tickCount(pose){
  if(!count)return;
  const left=Math.ceil((count.until-performance.now())/1000);
  if(left<=0){const f=count.fn;count=null;f(pose);dirty=true}
  else if(left!==count.shown){count.shown=left;dirty=true}
}
function saveMap(pose){
  const f={p:[pose.p[0],0,pose.p[2]],yaw:pose.yaw},t=[...tiles.values()].map(t=>{const q=toLocal(f,[t.i*CELL,0,t.j*CELL],1),ms=latencyOf(t);
    return [+q[0].toFixed(2),+q[2].toFixed(2),t.d==null?null:+t.d.toFixed(1),ms==null?null:+ms.toFixed(1),t.sent?+(t.got/t.sent).toFixed(2):null]});
  maps.unshift({when:Date.now(),sid,pose:f,t});const dropped=maps.length>5;maps.length=Math.min(maps.length,5);picked=0;
  notice=!remember("maps",maps)?"This map couldn't be saved on the headset":dropped?"Map saved. The oldest one was removed to make room.":"Map saved";
}
function startCompare(m,pose){
  const at=place({p:[pose.p[0],0,pose.p[2]],yaw:pose.yaw});
  cmp={when:m.when,view:"change",pts:m.t.map(([x,z,d,ms,ok])=>{const w=xf(at,[x,0,z],1);return {x:w[0],z:w[2],d,ms,ok}})};page="";
}
function before(t){ // the old reading closest to this tile, if there is one
  let b=null,far=CELL*.75;for(const p of cmp.pts){const l=Math.hypot(p.x-t.i*CELL,p.z-t.j*CELL);if(l<far){far=l;b=p}}return b;
}
function change(t){
  const b=before(t);if(!b)return null;
  if(metric==="signal"){if(b.d==null||t.d==null)return null;const v=t.d-b.d;return {v,r:Math.abs(v)<3?0:v>0?1:-1}}
  const ms=latencyOf(t);
  if(b.ok!=null&&t.sent&&(b.ms==null)!==(ms==null))return {v:null,r:ms==null?-1:1};
  if(b.ms==null||ms==null)return null;const v=ms-b.ms;return {v,r:Math.abs(v)<Math.max(3,b.ms*.2)?0:v<0?1:-1};
}
const BETTER=hex("#1f9e78"),WORSE=hex("#d0454a"),SAME=hex("#5c7088");
function shownTiles(){
  if(cmp&&cmp.view==="before"){const m=new Map();
    for(const p of cmp.pts){const i=Math.round(p.x/CELL),j=Math.round(p.z/CELL);m.set(i+","+j,{i,j,d:p.d,lags:p.ms==null?[]:[p.ms],sent:p.ok==null?0:100,got:(p.ok||0)*100})}
    return [...m.values()].map(t=>[t,tileLook(t)])}
  if(cmp&&cmp.view==="change")return [...tiles.values()].map(t=>{const c=change(t);
    return [t,c&&{c:c.r>0?BETTER:c.r<0?WORSE:SAME,s:c.v==null?(c.r>0?"fixed":"lost"):(Math.round(c.v)>0?"+":"")+(Math.round(c.v)||0)}]});
  return [...tiles.values()].map(t=>[t,tileLook(t)]);
}
function buildTiles(){
  const g=CELL/2-.02;
  for(const [t,look] of shownTiles()){
    const k=look||{c:hex("#33475c"),s:"?"},x=t.i*CELL,z=t.j*CELL,c=rgba(k.c,.96);
    tileMesh.quad([x-g,.012,z+g],[x+g,.012,z+g],[x+g,.012,z-g],[x-g,.012,z-g],c,c,c,c);
    const a=ring.yaw,rt=[Math.cos(a),0,-Math.sin(a)],up=[-Math.sin(a),0,-Math.cos(a)];
    tileText.add(label(k.s,"#ffffff","#0b111a"),[x,.02,z],rt,up,.16);
  }
  const best=!cmp&&bestSpot();
  if(best){
    const x=best.i*CELL,z=best.j*CELL,c=rgba(YOU,1),e=CELL/2,w=.035,a=desk.yaw,rt=[Math.cos(a),0,-Math.sin(a)];
    for(const [x0,x1,z0,z1] of [[-e,e,-e,-e+w],[-e,e,e-w,e],[-e,-e+w,-e,e],[e-w,e,-e,e]])
      tileMesh.quad([x+x0,.016,z+z1],[x+x1,.016,z+z1],[x+x1,.016,z+z0],[x+x0,.016,z+z0],c,c,c,c);
    tileText.add(label("Best spot","#06231a","#5ef0c0"),[x,.32,z],rt,[0,1,0],.13);
  }
  tileMesh.up();tileText.up();
}
function demoWalk(){for(let i=-4;i<=4;i++)for(let j=-6;j<=1;j++)if((i+j*3)%7&&!(i>2&&j<-4)){
  const d=-44-Math.hypot(i+4,j+6)*4.4-(i>1?6:0);tiles.set(i+","+j,{i,j,n:1,d,lags:[2.6+Math.max(0,-d-52)**1.5*.2+((i*5+j*3)&3)],got:5,sent:5})}}

/* ---------- control desk ---------- */
const DW=1200,PH=920,DH=996,dw=1.02,dh=dw*DH/DW,dc=document.createElement("canvas"),dx=dc.getContext("2d");dc.width=DW;dc.height=DH;
/* how dark the camera view is behind the networks; the button offers the next step */
const DIM=[.6,.0,.95],MAPDIM=[0,.45];let dimStep=clamp(memory("dim",0)|0,0,2),mapDim=memory("mapDim",0)?1:0;
let buttons=[],deskTex=null,hotBtn=null;
function fit(t,w){if(dx.measureText(t).width<=w)return t;while(t.length>1&&dx.measureText(t+"…").width>w)t=t.slice(0,-1);return t+"…"}
function text(t,x,y,size,color="#eaf1f7",weight=400,w=9999){dx.font=weight+" "+size+"px "+FONT;dx.fillStyle=color;dx.fillText(fit(t,w),x,y)}
function wrap(t,x,y,size,w,color){dx.font="400 "+size+"px "+FONT;dx.fillStyle=color;let line="";for(const k of t.split(" ")){if(dx.measureText(line+k).width>w){dx.fillText(line,x,y);y+=size*1.35;line=""}line+=k+" "}dx.fillText(line,x,y);return y+size*1.35}
function box(k,fill,ink,size){dx.fillStyle=fill;dx.beginPath();dx.roundRect(k.x,k.y,k.w,k.h,16);dx.fill();
  dx.textAlign="center";text(k.t,k.x+k.w/2,k.y+k.h/2+size*.36,size,ink,600,k.w-16);dx.textAlign="left"}
function button(id,t,x,y,w,h=90,size=35,on=false){const k={id,t,x,y,w,h},hot=hotBtn===id;buttons.push({...k,y:y+dx.getTransform().f});box(k,hot?"#5ef0c0":on?"#eaf1f7":"#2c435e",hot?"#06231a":on?"#0b111a":"#ffffff",size)}
function buttonRow(L,y){if(!L.length)return;const n=Math.max(L.length,3),w=(DW-96-(n-1)*16)/n;L.forEach(([id,t],i)=>button(id,t,48+i*(w+16),y,w,90,n>4?30:35))}
const dateOf=t=>new Date(t).toLocaleString(undefined,{day:"numeric",month:"short",hour:"2-digit",minute:"2-digit"});
const signed=(v,u)=>(Math.round(v)>0?"+":"")+(Math.round(v)||0)+" "+u;
const DIMTEXT="#c3d2e0";
function drawReading(){ // the big live number, shared by the full and the small menu
    const d=link&&link.dbm,L=metric==="lag",lit=c=>css(mix(c,WHITE,.4));
    if(L){
      const bad=lag&&lag.error,ms=lag&&lag.ms,lost=lag&&lag.sent&&!lag.got;
      text(bad?"No latency reading":lost?"No reply":ms!=null?(ms<10?ms.toFixed(1):Math.round(ms))+" ms":"Measuring…",48,190,84,ms!=null?lit(lagColor(ms)):"#ffffff",600,680);
      text(bad?lag.error:lost?"The router didn't answer here":ms==null?"":ms<8?"Excellent here":ms<20?"Good here":ms<40?"Slow here: you may notice it when streaming":"Poor here: expect stutter",48,246,34,"#eaf1f7",400,690);
    }else{
      text(d!=null?d+" dBm":"Not connected",48,190,84,d!=null?lit(sigColor(d)):DIMTEXT,600);
      if(d!=null)text(d>-55?"Excellent here":d>-65?"Good here":d>-73?"Weak here: expect slower speeds":"Poor here: expect drop-outs",48,246,34);
    }
}
function drawMap(dim){
  const L=metric==="lag",unit=L?"ms":"dB";
  if(count){
    text(count.why==="save"?"Saving this map":"Lining up the old map",48,84,44,"#ffffff",600);
    text(String(count.shown||3),48,230,120,"#5ef0c0",600);
    wrap(count.why==="save"?"Look straight ahead and stand still. Remember this spot and where you're facing: you'll stand here again to compare."
      :"Stand where you stood when you saved it, facing the same way. Look straight ahead.",220,180,36,920,"#eaf1f7");
    return buttonRow([["cancel","Cancel"]],540);
  }
  if(page==="saves"){
    text("Saved maps",48,84,44,"#ffffff",600);text("Pick one to compare with the map you have now",48,132,30,dim);
    maps.forEach((m,i)=>button("pick:"+i,dateOf(m.when)+"   ·   "+m.t.length+" spots",48,162+i*66,1104,58,30,i===picked));
    return buttonRow([["compare","Compare"],["delete","Delete"],["page:","Back"]],540);
  }
  if(cmp){
    text("Compared with "+dateOf(cmp.when),48,84,40,"#ffffff",600);
    const c=[...tiles.values()].map(change).filter(Boolean),n=k=>c.filter(x=>x.r===k).length,v=c.filter(x=>x.v!=null).map(x=>x.v);
    if(!c.length)wrap("Walk around to map the room again. Each spot you covered before will show how much it changed.",48,150,34,1080,dim);
    else{
      const avg=v.length?v.reduce((a,b)=>a+b,0)/v.length:0;
      [["Better",n(1),BETTER],["Same",n(0),SAME],["Worse",n(-1),WORSE]].forEach(([t,k,col],i)=>{const x=48+i*250;dx.fillStyle=css(col);dx.beginPath();dx.roundRect(x,140,230,150,16);dx.fill();text(String(k),x+24,222,72,"#ffffff",600);text(t,x+24,268,32,"#ffffff",600)});
      text("On average",830,176,30,dim);text(signed(avg,unit),830,236,54,"#ffffff",600);text(L?"lower is better":"higher is better",830,280,28,dim);
      wrap(cmp.view==="change"?"Green spots improved and red ones got worse. Small changes are normal, so they count as the same.":cmp.view==="before"?"Showing the old map.":"Showing the map you have now.",48,350,32,1080,dim);
    }
    return buttonRow([["cmpview",{change:"See before",before:"See now",after:"See change"}[cmp.view]],["metric",L?"Show signal":"Show latency"],["save","Save map"],["stopcmp","Done"]],540);
  }
  text("Room map",48,84,44,"#ffffff",600);drawReading();
  wrap(L?"Time to your router and back. Stand still for two seconds on each spot. Signal is recorded too.":"Walk around slowly to colour in the floor. Latency is recorded too.",48,336,32,620,dim);
  const b=bestSpot(),ms=b&&latencyOf(b);
  text("Spots mapped: "+tiles.size,48,440,32,dim);
  if(b)text("Best spot so far: "+Math.round(b.d)+" dBm"+(ms!=null?", "+(ms<10?ms.toFixed(1):Math.round(ms))+" ms":""),48,484,34,"#5ef0c0",600);
  (L?[3,8,16,32,60]:[-40,-51,-62,-73,-84]).forEach((v,i)=>{dx.fillStyle=css(L?lagColor(v):sigColor(v));dx.fillRect(760+i*78,150,74,60);text(L&&i===4?"60+":String(v),776+i*78,250,28,dim)});
  text(L?"Fast":"Strong",762,134,30);dx.textAlign="right";text(L?"Slow":"Weak",1148,134,30);dx.textAlign="left";
  text(L?"milliseconds":"dBm",762,290,28,dim);
  const row=[["metric",L?"Show signal":"Show latency"],["save","Save map"]];if(maps.length)row.push(["page:saves","Compare"]);row.push(["clear","Clear map"]);
  buttonRow(row,540);
}
/* what each cause means, and what to do about it */
const CAUSES={
  scan:["The headset was scanning for Wi-Fi","SteamOS does this by itself. A stronger home Wi-Fi signal may make it scan less often."],
  weak:["The signal dropped","Put the PC adapter in the open, where it can see the headset, and keep your body out of the way."],
  busy:["Other networks were using the channel","Press PC channel to find a quieter one."],
  download:["The headset was downloading something","Pause downloads and updates on the headset while you play."],
  decoder:["The headset's video decoder got stuck","Try a lower bitrate in the streaming settings. If it keeps happening, restart the headset."],
  hot:["The headset was hot or overloaded","Close other apps on the headset, and let it cool down."],
  loss:["A Wi-Fi hiccup","Looks like brief interference. Try another PC channel, a lower bitrate, or another USB port for the adapter."],
  pc:["The PC sent less video","Could be a loading screen, the game, or the PC holding back after a Wi-Fi hiccup. The headset can't tell which."],
  unknown:["No clear cause","Nothing stood out on the headset. It could be brief interference, the PC or the game."]};
const clock=t=>Math.floor(t/60)+":"+String(Math.floor(t%60)).padStart(2,"0");
let moment=0;
function drawTimeline(q,y,h,sel){
  const top=Math.max(20,...q.buckets.map(b=>b[1]))*1.1,w=1104/Math.max(q.buckets.length,60);
  dx.fillStyle="#16263a";dx.fillRect(48,y,1104,h);
  q.buckets.forEach((b,i)=>{const x=48+i*w,k=(h-10)*b[b[3]?0:1]/top;dx.fillStyle=b[3]?"#ec4b4f":"#4d8fc4";dx.fillRect(x,y+h-k,Math.max(1.5,w-.8),k);if(b[2]){dx.fillStyle="#f2b233";dx.fillRect(x,y+h+4,w+.5,10)}});
  if(sel&&q.secs){const x=48+1104*Math.min(1,(sel.t+sel.secs/2)/q.secs)*Math.min(1,q.buckets.length/60);dx.fillStyle="#ffffff";dx.fillRect(x-2,y-8,4,h+8);dx.beginPath();dx.moveTo(x-14,y-22);dx.lineTo(x+14,y-22);dx.lineTo(x,y-4);dx.fill()}
}
/* the readings at one stutter: name, value, and whether it stands out */
function momentRows(q,m){
  const e=m.e,n=q.norm||{},L=[["Lasted",m.secs+" s",0],["Stream speed",e.speed+"% of normal",e.speed<60]];
  if(q.log)L.push(["Video lost",e.abort+e.dropped?(e.abort+e.dropped===1?"once":(e.abort+e.dropped)+" times"):e.retry?"repaired in time":"none",e.abort+e.dropped],["Video decoder",e.stuck?"got stuck":"fine",e.stuck]);
  if(e.gap)L.push(["Data paused for",e.gap+" ms",1]);
  if(e.sig!=null)L.push(["Signal",Math.round(e.sig)+" dBm"+(n.sig!=null&&Math.abs(n.sig-e.sig)>=3?", usually "+Math.round(n.sig):""),m.cause==="weak"]);
  if(q.events)L.push(["Headset scanning",e.scan?"yes":"no",e.scan]);
  if(e.others!=null)L.push(["Others on channel",e.others+"%"+(n.others!=null&&Math.abs(n.others-e.others)>=5?", usually "+Math.round(n.others)+"%":""),m.cause==="busy"]);
  if(e.home!=null)L.push(["Downloads",Math.round(e.home)+" Mbit/s",m.cause==="download"]);
  if(e.cpu!=null)L.push(["Headset load",e.cpu+"%"+(e.hot?", slowed by heat":""),m.cause==="hot"]);
  return L;
}
function drawMoment(dim){
  const q=rec,m=q.moments[moment=clamp(moment,0,q.moments.length-1)],[title,fix]=CAUSES[m.cause];
  text("Stutter "+(moment+1)+" of "+q.moments.length+",  "+clock(m.t)+" into the recording",48,64,32,dim,600);
  drawTimeline(q,100,70,m);
  text((m.cause==="unknown"?"":m.sure?"Very likely: ":"Possibly: ")+title,48,238,40,"#ffffff",600,1104);
  wrap(fix,48,284,29,1104,"#eaf1f7");
  const bad="#f2b233",L=momentRows(q,m);
  L.slice(0,10).forEach(([k,v,hot],i)=>{const x=48+(i%2)*560,y=370+(i>>1)*35;text(k,x,y,28,dim);text(v,x+260,y,28,hot?bad:"#ffffff",600,290)});
  buttonRow([["mprev","Previous"],["mnext","Next"],["page:rec","Back"]],540);
}
let older=0;
/* the latest recording next to an earlier one, per 10 minutes */
function recCompare(q,p){
  const by={};q.moments.forEach(m=>by[m.cause]=(by[m.cause]||0)+1);
  const now={when:q.when,stream:q.stream||0,typical:q.typical,total:q.total||0,bad:q.moments.reduce((a,m)=>a+m.secs,0),causes:by,channel:q.channel};
  const rate=x=>x.stream?x.total/(x.stream/600):0,a=rate(p),b=rate(now),short=Math.min(p.stream,now.stream)<300,good=!short&&b<=a*.7&&a-b>=.5,bad=!short&&!good&&b>=a*1.4&&b-a>=.5;
  const top=x=>{const k=Object.entries(x.causes).sort((a,b)=>b[1]-a[1])[0];return k?SHORT[k[0]]:"none"};
  return {p,short,good,bad,word:short?"Too short to be sure":good?"Fewer stutters than before":bad?"More stutters than before":"About the same as before",
    note:short?"Stream for at least 5 minutes each time for a fair comparison.":"Counted per 10 minutes, so different lengths compare fairly.",
    rows:[["Stutters per 10 min",a.toFixed(1),b.toFixed(1),b-a],["Time affected",...[p,now].map(x=>(x.stream?100*x.bad/x.stream:0).toFixed(1)+"%"),(now.stream?now.bad/now.stream:0)-(p.stream?p.bad/p.stream:0)],
      ["Main cause",top(p),top(now),0],["Usual speed",p.typical+" Mbit/s",now.typical+" Mbit/s",0],["PC channel",p.channel||"?",now.channel||"?",0],["Streamed",...[p,now].map(x=>Math.round(x.stream/60)+" min"),0]]};
}
function drawRecCompare(dim){
  const P=rec.past,{p,short,good,bad,word,note,rows}=recCompare(rec,P[older=clamp(older,0,P.length-1)]);
  text(word,48,84,44,short||bad?"#f2b233":good?"#5ef0c0":"#ffffff",600);
  text(note,48,130,29,dim);
  text(dateOf(p.when*1000),620,186,30,dim,600);text("Latest",920,186,30,dim,600);
  rows.forEach(([k,x,y,d],i)=>{const h=238+i*50;text(k,48,h,32,dim);text(String(x),620,h,32,"#ffffff",600,280);text(String(y),920,h,32,!short&&d<0?"#5ef0c0":!short&&d>0?"#f2b233":"#ffffff",600,240)});
  buttonRow((P.length>1?[["olderrec","Pick another"]]:[]).concat([["page:rec","Back"]]),540);
}
const SHORT={scan:"Headset scans",weak:"Weak signal",busy:"Busy channel",download:"Downloads",decoder:"Decoder",hot:"Headset load",loss:"Wi-Fi hiccups",pc:"Less from PC",unknown:"Unclear"};
function drawRecorder(dim){
  const q=rec,min=t=>t<60?t+" s":Math.round(t/60)+" min",row=[["page:","PC channel"],q&&q.on?["recstop","Stop"]:["recstart",q&&q.when?"Record again":"Start recording"]];
  text("Stutter recorder",48,84,44,"#ffffff",600);
  if(q&&q.when&&(q.on||q.buckets.length)){
    const M=q.moments||[],total=q.total||M.length;
    text((q.on?"Recording: ":"Last recording: ")+min(q.secs)+(q.typical?", usually "+q.typical+" Mbit/s":"")+(q.typical&&q.source==="home"?" over home Wi-Fi":""),48,132,30,q.on?"#5ef0c0":dim,600,1100);
    drawTimeline(q,156,140);
    [["#4d8fc4","Stream speed"],["#ec4b4f","Stutter"],["#f2b233","Headset scanning"]].forEach(([c,t],i)=>{dx.fillStyle=c;dx.fillRect(48+i*290,326,24,24);text(t,82+i*290,348,28,dim)});
    const L=[];
    if(!q.typical)L.push(q.on?"No PC stream seen yet. Start one and leave this app open.":"No PC stream was running, so there's nothing to judge.");
    else if(!M.length)L.push(q.on?"No stutters so far.":"No stutters seen. If you felt some, look at the PC or the game.");
    else{
      const by={};M.forEach(m=>by[m.cause]=(by[m.cause]||0)+1);
      Object.entries(by).sort((a,b)=>b[1]-a[1]).slice(0,3).forEach(([k,n])=>L.push(n+" ×  "+CAUSES[k][0]));
      row.push(["page:recd","Details"]);
    }
    if(!q.on&&q.typical){if((q.past||[]).length)row.push(["page:reccmp","Compare"]);row.push(["report","Save files"])}
    if(q.double)L.push("Video may be sent twice. Try streaming with home Wi-Fi off.");
    else if(q.typical&&!q.log&&q.secs>20)L.push("The headset's streaming log wasn't available, so causes are less certain.");
    else if(q.typical&&!M.length&&q.repaired)L.push("Lost data was repaired in time "+q.repaired+" times.");
    if(q.sent&&!q.on)L.splice(3,0,"Copied to the app on your PC.");
    L.slice(0,4).forEach((t,i)=>text(t,48,398+i*40,32,"#eaf1f7",i?400:600,1100));
    if(M.length)text(total+(total===1?" stutter":" stutters"),1152-150,84,32,"#ffffff",600);
  }else wrap("Finds out why PC streaming stutters. Press Start recording, then play from your PC as usual and leave this app open in the background. When you come back, you'll see each stutter and what caused it. The app can also record every stream by itself: turn that on under More.",48,150,34,1090,dim);
  buttonRow(row,540);
}
const READY="Nothing here should get in the way of your stream.",CHECKOFF="The PC link is off. To check its channel too, start streaming, then check again.",CHECKMORE="Some of it couldn't be checked. Try again in a moment.",
  PCNOT6="The PC link is not on 6 GHz right now. Put the headset's home Wi-Fi on 5 GHz, so the adapter can use 6 GHz.",PCFINE="You don't need to change anything. If streaming still stutters, check that the adapter has a clear view of the headset.";
const pcSteps=ch=>["Steam Settings > Remote Play","Wireless Streaming Adapter","Advanced: set Channel to "+ch,"Restart the Steam Frame","Come back here to check it"];
function drawCheck(dim){
  const row=[["page:","PC channel"],["check",chk&&chk.busy?"Checking…":"Check again"]];
  if(!chk||chk.busy){text("Checking your setup",48,84,44,"#ffffff",600);wrap("This can take up to 20 seconds.",48,150,34,1090,dim)}
  else if(chk.failed){text("The check didn't finish",48,84,44,"#ffffff",600);wrap("Try again in a moment.",48,150,34,1090,dim)}
  else{
    const {bad,rows,sure,off,old}=setup(),f=bad[0];
    text(f?f.t:sure?"Ready":"Nothing to fix so far",48,84,44,f?"#f2b233":sure?"#5ef0c0":"#ffffff",600,1104);
    wrap(f?f.how:sure?READY:off?CHECKOFF:CHECKMORE,48,138,32,1104,"#eaf1f7");
    rows.forEach(([k,v,ok],i)=>{const y=276+i*68;dx.fillStyle=ok==null?"#4a6480":ok?"#5ef0c0":"#f2b233";dx.beginPath();dx.roundRect(48,y-34,14,48,7);dx.fill();text(k,84,y,34,dim,400,380);text(v,480,y,34,"#ffffff",600,672)});
    if(old)text("The channel reading is "+old+" minutes old, because scans wait during a stream.",48,490,28,dim,400,1104);
  }
  buttonRow(row,540);
}
/* name, what it does, button, what the button says */
function settings(){
  const u=S.update||{};
  return [["Network names","Swap real names for numbers, so screenshots and clips are safe to share.","names",hideNames?"Show names":"Hide names"],
    ["Record every PC stream",S.autorec?"On. Starts and stops with each stream over the PC adapter. Leave this app open.":"Off. If on, streams over the PC adapter are recorded by themselves while this app is open.","autorec",S.autorec?"Turn off":"Turn on"],
    ["Update check",u.state==="done"?"Version "+(u.new||"")+" is installed. Press Quit app, then open it again to use it.":u.state==="failed"?"The update didn't work: "+u.problem+".":u.new?"Version "+u.new+" is out. It takes a few seconds and keeps your saved maps.":u.on?(u.failed?"Couldn't reach GitHub.":u.checked?"You have the newest version.":"Checking…")+" Looks on GitHub each time the app opens.":"Off. If on, the app looks for a new version on GitHub when it opens.",u.new&&u.state!=="done"?"install":"updates",u.new&&u.state!=="done"?(u.state==="working"?"Updating…":u.state==="failed"?"Try again":"Update now"):u.on?"Turn off":"Turn on"],
    ["Quick guide","A one-minute tour of what everything means.","tour","Show guide"]];
}
function drawMore(dim){
  settings().forEach(([t,sub,id,b],i)=>{const y=70+i*152;text(t,48,y,38,"#ffffff",600);wrap(sub,48,y+44,30,700,dim);button(id,b,820,y-26,332,88)});
}
const TOUR=[["Each shape is a Wi-Fi network","Wider shapes use more channels. Taller ones are stronger. Yours is green. Point at any shape for details."],
  ["Colour shows how crowded it is","The strip under the shapes goes from blue, which is quiet, to red, which is crowded. The numbers are Wi-Fi channels."],
  ["Map your room by walking","Open Room map and walk around. The floor shows how good your own Wi-Fi is at each spot, and marks the best one."],
  ["Put the menu where you like","Hold the trigger on the bar underneath, or hold grip while pointing at the menu. The Room button changes how much of your real room you see."],
  ["Check for new versions?","If you say yes, the app looks at a version number on GitHub when it opens. Nothing about you or your Wi-Fi is sent. You can change this under More."]];
function drawTour(){
  const [t,sub]=TOUR[tour],last=tour===TOUR.length-1;
  text((tour+1-tourFrom)+" of "+(TOUR.length-tourFrom),48,84,30,DIMTEXT);text(t,48,148,50,"#ffffff",600,1100);wrap(sub,48,218,38,1090,"#eaf1f7");
  const hump=(x,w,h,c)=>{dx.beginPath();dx.moveTo(x,690);dx.bezierCurveTo(x+w*.15,690,x+w*.1,690-h,x+w*.25,690-h);dx.lineTo(x+w*.75,690-h);dx.bezierCurveTo(x+w*.9,690-h,x+w*.85,690,x+w,690);dx.fillStyle=css(mix(PANEL,c,.5));dx.fill();dx.strokeStyle=css(c);dx.lineWidth=8;dx.stroke()};
  if(tour===0){hump(200,460,250,YOU);hump(520,260,150,NETS[0]);hump(840,160,190,NETS[1])}
  if(tour===1){for(let i=0;i<60;i++){dx.fillStyle=css(ramp(i/59));dx.fillRect(150+i*15,480,15.5,80)}text("Quiet",150,620,38);dx.textAlign="right";text("Crowded",1050,620,38);dx.textAlign="left"}
  if(tour===2)[-44,-49,-55,-61,-68,-47,-52,-58,-66,-74].forEach((d,i)=>{const x=270+i%5*136,y=430+(i/5|0)*136;dx.fillStyle=css(sigColor(d));dx.fillRect(x,y,128,128);if(!i){dx.strokeStyle="#5ef0c0";dx.lineWidth=10;dx.strokeRect(x+5,y+5,118,118)}text(String(d),x+32,y+78,40,"#ffffff",600)});
  if(tour===3){dx.strokeStyle="#4a6480";dx.lineWidth=6;dx.beginPath();dx.roundRect(400,420,400,210,24);dx.stroke();dx.fillStyle="#5ef0c0";dx.beginPath();dx.roundRect(490,650,220,46,23);dx.fill()}
  buttonRow(last?[["upno","No thanks"],["upyes","Yes, check"]]:[["tourskip","Skip"],["tournext","Next"]],760);
}
function drawSmall(){ // wrist-sized: one reading, two buttons, a bar to move it
  dx.fillStyle="#0e1826";dx.strokeStyle="#4a6480";dx.lineWidth=6;dx.beginPath();dx.roundRect(3,3,SW-6,SH-6,36);dx.fill();dx.stroke();
  const me=mine();
  if(mode==="map"){dx.save();dx.beginPath();dx.rect(0,0,SW-20,SH);dx.clip();dx.translate(-10,-86);drawReading();dx.restore();
    text(count?"Look ahead: "+(count.shown||3):"Spots mapped: "+tiles.size,38,236,32,count?"#5ef0c0":DIMTEXT)}
  else{text(me?nameOf(me):"Not connected",38,80,44,"#5ef0c0",600,560);
    const v=me&&advise(bandOf(me.freq));if(me){text((link?link.dbm:me.dbm)+" dBm",38,164,64,"#ffffff",600);text("Channel "+me.channel+": "+verdict(v.l).toLowerCase(),38,228,34,DIMTEXT)}}
  {const on=grab||hotBtn==="move";dx.fillStyle=on?"#5ef0c0":"#0e1826";dx.beginPath();dx.roundRect(SX,SH+12,SW-2*SX,58,29);dx.fill();dx.stroke();
    dx.textAlign="center";text(grab?"Let go to place":"Hold to move",SW/2,SH+52,32,on?"#06231a":"#ffffff",600);dx.textAlign="left"}
  button("small","Bigger",30,274,280,116,40);
  if(mode==="map")button("metric",metric==="lag"?"Signal":"Latency",330,274,280,116,40);else button("tab:map","Room map",330,274,280,116,40);
}
function statusText(){const u=S.update||{};return demo?"Example data, not your Wi-Fi":S.error&&S.aps.length?S.error:u.state==="done"?"Updated. Press Quit app, then open it again.":u.new?"Version "+u.new+" is available. See "+(xr||flat3d?"More":"Settings")+".":S.recording?"Recording streaming quality. Wi-Fi scans wait.":mode==="map"?"Wi-Fi scans wait while the room map is open":S.paused?"Scans paused. Signal strength stays live.":S.streaming==="pc"?"PC stream running, so Wi-Fi scans wait":S.streaming?"Busy download or stream, so Wi-Fi scans wait":S.age==null?"":"Scans every 30 seconds"}
function buildDesk(){
  dx.setTransform(1,0,0,1,0,0);dx.clearRect(0,0,DW,DH);dx.textBaseline="alphabetic";dx.textAlign="left";buttons=[];
  if(isSmall()){drawSmall();deskTex=texture(dc,deskTex);return}
  dx.fillStyle="#0e1826";dx.strokeStyle="#4a6480";dx.lineWidth=5;dx.beginPath();dx.roundRect(3,3,DW-6,PH-6,36);dx.fill();dx.stroke();
  if(xr){const on=grab||hotBtn==="move";dx.fillStyle=on?"#5ef0c0":"#0e1826";dx.beginPath();dx.roundRect(HX,PH+12,DW-2*HX,60,30);dx.fill();dx.stroke();
    dx.textAlign="center";text(grab?"Let go to place":"Hold to move",DW/2,PH+53,31,on?"#06231a":"#ffffff",600);dx.textAlign="left"}
  if(tour>=0){drawTour();deskTex=texture(dc,deskTex);return}
  const me=mine(),a=S.aps.find(z=>z.bssid===hover)||me,dim=DIMTEXT,u=S.update||{},noData=S.error&&!S.aps.length;
  [["net","Networks"],["map","Room map"],["pc","PC link"],["more",u.new?"More •":"More"]].forEach(([k,t],i)=>button("tab:"+k,t,24+i*291,24,279,78,35,tab===k));
  dx.save();dx.translate(0,96);
  if(tab==="more")drawMore(dim);
  else if(tab==="pc"&&page==="recd"&&rec&&rec.moments&&rec.moments.length)drawMoment(dim);
  else if(tab==="pc"&&page==="reccmp"&&rec&&(rec.past||[]).length)drawRecCompare(dim);
  else if(tab==="pc"&&page.startsWith("rec"))drawRecorder(dim);
  else if(tab==="pc"&&page==="check")drawCheck(dim);
  else if(noData){text("Can't scan for Wi-Fi",48,90,44,"#eaf1f7",600);wrap(S.error,48,150,32,1100,dim);if(!demo)buttonRow([["scan","Try again"],["demo","Show an example"]],540)}
  else if(!loaded||(!S.aps.length&&S.scanning))text("Scanning for networks. This takes up to 15 seconds.",48,90,34);
  else if(tab==="map")drawMap(dim);
  else if(tab==="pc"){
    const o=pcOptions();
    text("PC adapter channel",48,84,44,"#ffffff",600);
    if(!o)wrap(!S.pc||!S.pc.freq?"The PC link is off. Start streaming from your PC, then press Scan now to compare channels."
      :PCNOT6,48,150,34,1090,dim);
    else{
      text(o.title,48,136,34,o.move?"#5ef0c0":dim,600,1100);
      o.list.forEach((x,i)=>{const y=204+i*52;
        text(String(x.ch),48,y,34,"#ffffff",600);dx.fillStyle="#22364e";dx.fillRect(120,y-25,220,28);dx.fillStyle=css(ramp(x.l));dx.fillRect(120,y-25,Math.max(8,220*x.l),28);
        text(verdict(x.l)+(x.now?", now":o.move&&x===o.best?", best":""),358,y,30,x.now||(o.move&&x===o.best)?"#ffffff":dim,x.now||(o.move&&x===o.best)?600:400,215)});
      if(o.move)pcSteps(o.best.ch).forEach((t,i)=>text(i+1+". "+t,610,204+i*52,31,"#eaf1f7",400,550));
      else wrap(PCFINE,610,204,32,530,dim);
    }
    const row=[["check","Check my setup"],["page:rec","Stutter recorder"]];if(!demo)row.push(["scan",S.scanning?"Scanning…":"Scan now"]);buttonRow(row,540);
  }else if(page==="fix"){
    const f=fixes();text(f.length?"What to fix"+(f.length>1?", most important first":""):"Nothing needs fixing",48,84,44,f.length?"#ffffff":"#5ef0c0",600);
    if(!f.length)wrap("Your signal is good and your channels are about as quiet as they get here. If something still feels slow, try the stutter recorder under PC link.",48,150,34,1090,dim);
    f.slice(0,3).forEach((x,i)=>{const y=150+i*118;dx.fillStyle=i?"#2c435e":"#5ef0c0";dx.beginPath();dx.arc(74,y+14,26,0,7);dx.fill();dx.textAlign="center";text(String(i+1),74,y+26,32,i?"#ffffff":"#06231a",600);dx.textAlign="left";
      text(x.t,122,y+4,35,"#ffffff",600,1030);text(x.how,122,y+48,31,dim,400,1030)});
    buttonRow([["page:","Back"]].concat(demo?[]:[["scan",S.scanning?"Scanning…":"Scan again"]]),540);
  }else{
    if(a){
      text(nameOf(a),48,82,44,a===me?"#5ef0c0":"#ffffff",600,500);
      text(a===me?"Your network":"Pointed at",48,124,28,dim);
      const air=airtime(a),rows=[["Channel",a.channel+"  ("+bandOf(a.freq).name+")"],["Width",(a.widthAssumed?"probably ":"")+a.width+" MHz"],["Signal",(a.dbmEstimated?"about ":"")+(a===me&&link?link.dbm:a.dbm)+" dBm"],
        ["Airtime in use",air?pct(air.v):"not reported"],["Devices",a.stations!=null?String(a.stations):"not reported"]];
      rows.forEach(([k,v],i)=>{text(k,48,190+i*58,34,dim);text(v,300,190+i*58,34,"#ffffff",600,270)});
      if(air)text(air.by[0].toUpperCase()+air.by.slice(1),48,480,26,dim);
    }else{text("Not connected to Wi-Fi",48,82,40,"#eaf1f7",600);wrap("Point at a hump to see its details.",48,140,32,480,dim)}
    dx.fillStyle="#2a3c50";dx.fillRect(584,48,2,440);
    const pc=pcLink(),row=(i,name,l,head,sub)=>{const y=82+i*114;
      dx.fillStyle=l==null?"#2a3c50":css(ramp(l));dx.beginPath();dx.roundRect(624,y-32,16,88,8);dx.fill();
      text(name,664,y,38,"#ffffff",600);text(head,850,y,34,"#ffffff",600);text(sub,664,y+44,31,dim,400,492)};
    const say=l=>verdict(l)+" ("+pct(l)+")";
    [BANDS[1],BANDS[0],BANDS[2]].forEach((b,i)=>{const v=advise(b);row(i,b.name,v.n?v.l:null,v.n?say(v.l):"Empty",v.text)});
    row(3,"PC link",pc.off?null:pc.l,pc.off?"":say(pc.l),pc.text);
    buttonRow([["page:fix","What should I fix?"]].concat(demo?[]:[["scan",S.scanning?"Scanning…":"Scan now"],["pause",S.paused?"Resume scans":"Pause scans"]]),540);
  }
  dx.restore();
  buttonRow(xr?[["room",!see?"See my room":mode==="map"?["Room clear","Room dimmed"][mapDim]:["Room dimmed","Room clear","Room hidden"][dimStep]],["small","Small menu"],["centre","Recentre"],["exit","Exit VR"],["quit","Quit app"]].filter(k=>k[0]!=="room"||see||arOK)
    :[["names",hideNames?"Show names":"Hide names"],["tour","Show guide"],["quit","Quit app"]],742);
  const st=notice||statusText();
  text(st,48,874,30,!notice&&(demo||S.error||u.new)?"#f2b233":dim,400,840);
  if(S.version){dx.textAlign="right";text("Version "+S.version,DW-48,874,30,dim);dx.textAlign="left"}
  deskTex=texture(dc,deskTex);
}
/* Where the desk sits, measured from your eyes: right, up, back. It always turns to face you. */
const HX=330,DESK0=[0,-.76,-1];
const SW=640,SH=420,SF=496,SX=170,sw=.26,NOWHERE={p:[0,0,0],yaw:0};
let panel=[...DESK0],look=null,grab=null,wrist=null,hand=null;
/* where the small menu sits, measured from the left controller and turning with it; null is the usual place above it */
const goodSpot=v=>Array.isArray(v)&&v.length===3&&v.every(Number.isFinite)&&Math.hypot(...v)<=.61;
let wristAt=memory("wrist",null);if(!goodSpot(wristAt))wristAt=null;
function wristPlace(head){const c=wristAt?xf(hand,wristAt,1):[hand[12],hand[13]+.17,hand[14]];return facing(c,head)}
const isSmall=()=>small&&!!xr&&tour<0;
const deskFrame=()=>isSmall()&&wrist?NOWHERE:desk; // the wrist panel is placed in room coordinates
const deskSize=()=>isSmall()?{w:sw,h:sw*SF/SW,pw:SW,ph:SF}:{w:dw,h:dh,pw:DW,ph:DH};
function facing(c,at){const n=norm(sub(at,c)),flat=Math.hypot(n[0],n[2]),r=flat>.08?[n[2]/flat,0,-n[0]/flat]:[1,0,0];return {c,r,u:cross(n,r)}}
try{const v=JSON.parse(localStorage.getItem("desk"));if(Array.isArray(v)&&v.length===3&&v.every(Number.isFinite)&&Math.hypot(...v)<3)panel=v}catch(e){}
function deskPlane(){
  if(isSmall()&&wrist)return wrist;
  const o=xr?panel:DESK0;return facing([o[0],ring.eye+o[1],o[2]],xr&&look||[0,ring.eye,0]);
}
/* The desk hangs off the controller at the spot where it was grabbed. */
function startGrab(src,m){
  const k=deskPlane(),c=xf(place(deskFrame()),k.c,1),d=sub(c,[m[12],m[13],m[14]]);
  grab={src,wrist:!!(isSmall()&&wrist),at:[0,1,2].map(i=>m[i*4]*d[0]+m[i*4+1]*d[1]+m[i*4+2]*d[2])};desk.go=false;dirty=true;
}
function moveGrab(m,head,yaw){
  const ax=grab.src.gamepad&&grab.src.gamepad.axes,y=ax?(ax.length>3?ax[3]:ax[1])||0:0; // stick: nearer or further
  if(Math.abs(y)>.2){const l=Math.hypot(...grab.at)||.01,k=clamp(l*(1-y*.02),grab.wrist?.08:.35,2.4)/l;grab.at=grab.at.map(v=>v*k)}
  const c=xf(m,grab.at,1);
  if(grab.wrist){ // keep it within reach of the hand it belongs to
    if(!hand)return;
    let d=sub(c,[hand[12],hand[13],hand[14]]);const l=Math.hypot(...d);if(l>.6)d=d.map(v=>v*.6/l);
    wristAt=[0,1,2].map(i=>hand[i*4]*d[0]+hand[i*4+1]*d[1]+hand[i*4+2]*d[2]);wrist=wristPlace(head);buildDeskMesh();return;
  }
  c[1]=clamp(c[1],.25,2.6);
  let v=sub(c,head);const l=Math.hypot(...v);
  if(l<.35)v=l>.01?v.map(x=>x*.35/l):[0,0,-.35];else if(l>2.5)v=v.map(x=>x*2.5/l);
  desk={p:[head[0],0,head[2]],yaw}; // measure from where you are now, so it opens in the same place next time
  const q=toLocal(desk,add(head,v),1);panel=[q[0],q[1]-ring.eye,q[2]];look=toLocal(desk,head,1);buildDeskMesh();
}
function endGrab(){if(!grab)return;const w=grab.wrist;grab=null;dirty=true;if(w){remember("wrist",wristAt);return}try{localStorage.setItem("desk",JSON.stringify(panel.map(v=>+v.toFixed(3))))}catch(e){}}
function buildDeskMesh(){const d=deskPlane(),z=deskSize(),P=(s,t)=>add(add(d.c,d.r,s*z.w/2),d.u,t*z.h/2),U=z.pw/DW,V=z.ph/DH;deskMesh.quad(P(-1,-1),P(1,-1),P(1,1),P(-1,1),[0,V,0,0],[U,V,0,0],[U,0,0,0],[0,0,0,0]).up()}

let xr=null;
function rebuild(){if(hover&&!S.aps.some(a=>a.bssid===hover))hover=null;dirty=true}
function refresh(){buildRing();buildTiles();buildDesk();buildDeskMesh();dirty=false}

/* ---------- pointing ---------- */
function pick(o,d){
  const f=deskFrame(),z=deskSize(),lo=toLocal(f,o,1),ld=toLocal(f,d,0),k=deskPlane(),n=cross(k.r,k.u),den=dot(ld,n);
  if(den<-1e-4){const t=dot(sub(k.c,lo),n)/den;if(t>0){const q=sub(add(lo,ld,t),k.c),x=(dot(q,k.r)/z.w+.5)*z.pw,y=(.5-dot(q,k.u)/z.h)*z.ph,edge=isSmall()?SH:PH;
    const inset=isSmall()?SX:HX;if(xr&&y>edge&&y<=z.ph&&x>=inset&&x<=z.pw-inset)return {t,btn:"move",desk:true};
    if(x>=0&&x<=z.pw&&y>=0&&y<=edge){const b=buttons.find(b=>x>=b.x&&x<=b.x+b.w&&y>=b.y&&y<=b.y+b.h);return {t,btn:b?b.id:null,desk:true}}}}
  if(mode==="map")return {t:3};
  const p=toLocal(ring,o,1),v=toLocal(ring,d,0),A=v[0]*v[0]+v[2]*v[2],B=p[0]*v[0]+p[2]*v[2],C=p[0]*p[0]+p[2]*p[2]-R*R,D=B*B-A*C;
  if(A<1e-6||D<0)return {t:3};
  const t=(-B+Math.sqrt(D))/A;if(t<0)return {t:3};
  const h=add(p,v,t),ang=Math.atan2(h[0],-h[2])/RAD,y=h[1]-baseY(),b=BANDS.find(b=>ang>=b.a0&&ang<=b.a1);let best=null;
  if(b&&y>-.02){const f=b.lo+(ang-b.a0)/(b.a1-b.a0)*(b.hi-b.lo);
    for(const a of S.aps)if(bandOf(a.freq)===b){const top=profile(a,f)*topOf(a);if(top+.02>=y&&(!best||top<best.top))best={top,a}}} // lowest hump that still covers the point
  return {t,ap:best&&best.a.bssid};
}
function setHover(hits){
  const h=hits.find(x=>x.ap),b=hits.find(x=>x.btn),nh=h?h.ap:hits.some(x=>x.desk)?hover:null,nb=b?b.btn:null;
  if(nh!==hover||nb!==hotBtn){hover=nh;hotBtn=nb;dirty=true}
}

/* ---------- drawing ---------- */
function drawScene(vp,see){
  gl.enable(gl.BLEND);gl.blendFunc(gl.ONE,gl.ONE_MINUS_SRC_ALPHA);gl.disable(gl.CULL_FACE);gl.disable(gl.DEPTH_TEST);
  const rm=mul(vp,place(ring)),dm=mul(vp,place(deskFrame()));
  gl.useProgram(PC);
  if(!see){gl.uniformMatrix4fv(uC,false,rm);floorMesh.draw()}
  if(mode==="map"){gl.uniformMatrix4fv(uC,false,vp);tileMesh.draw();gl.useProgram(PT);gl.uniformMatrix4fv(uT,false,vp);tileText.draw()}
  else{gl.uniformMatrix4fv(uC,false,rm);ringMesh.draw();gl.useProgram(PT);gl.uniformMatrix4fv(uT,false,rm);ringText.draw()}
  gl.useProgram(PT);gl.uniformMatrix4fv(uT,false,dm);gl.bindTexture(gl.TEXTURE_2D,deskTex);deskMesh.draw();
  gl.useProgram(PC);gl.uniformMatrix4fv(uC,false,vp);rayMesh.draw();
}

/* ---------- flat window ---------- */
let yaw=0,pitch=-.2,drag=null,mouse=null,flatEye=[0,1.6,0];
function flatView(){
  const as=cv.width/cv.height,fy=2*Math.atan(Math.tan(50*RAD)/Math.max(as,1)),fyy=clamp(fy,60*RAD,95*RAD);
  const c=Math.cos(yaw),s=Math.sin(yaw),e=Math.cos(pitch),g=Math.sin(pitch);
  const right=[c,0,s],fwd=[s*e,g,-c*e],up=cross(right,fwd);
  const V=new Float32Array([right[0],up[0],-fwd[0],0,right[1],up[1],-fwd[1],0,right[2],up[2],-fwd[2],0,-dot(right,flatEye),-dot(up,flatEye),dot(fwd,flatEye),1]);
  return {vp:mul(persp(fyy,as,.05,50),V),right,fwd,up,ty:Math.tan(fyy/2),as};
}
function flatRay(ev){const f=flatView(),x=ev.clientX/innerWidth*2-1,y=1-ev.clientY/innerHeight*2;return norm(add(add(f.fwd,f.right,x*f.ty*f.as),f.up,y*f.ty))}
function flatFrame(){
  if(xr||!flat3d)return;
  const dpr=Math.min(devicePixelRatio||1,2),w=Math.round(innerWidth*dpr),h=Math.round(innerHeight*dpr);
  if(cv.width!==w||cv.height!==h){cv.width=w;cv.height=h}
  if(mouse&&!drag){const p=pick(flatEye,flatRay(mouse));setHover([p]);cv.classList.toggle("hit",!!(p.btn||p.ap))}
  if(wantCentre){yaw=0;pitch=-.2;wantCentre=false}
  tickCount({p:[0,0,0],yaw:0});
  if(mode==="map"&&demo&&!tiles.size)demoWalk(),dirty=true;
  if(dirty)refresh();
  gl.bindFramebuffer(gl.FRAMEBUFFER,null);gl.viewport(0,0,w,h);gl.clearColor(.043,.067,.102,1);gl.clear(gl.COLOR_BUFFER_BIT);
  drawScene(flatView().vp,false);
  requestAnimationFrame(flatFrame);
}
cv.addEventListener("pointerdown",e=>{drag={x:e.clientX,y:e.clientY,yaw,pitch,moved:false};cv.setPointerCapture(e.pointerId)});
cv.addEventListener("pointermove",e=>{mouse=e;if(!drag)return;const x=e.clientX-drag.x,y=e.clientY-drag.y;if(Math.hypot(x,y)>6)drag.moved=true;
  if(drag.moved){yaw=drag.yaw-x*.004;pitch=clamp(drag.pitch+y*.004,-1.3,1)}});
cv.addEventListener("pointerup",e=>{const d=drag;drag=null;mouse=e;if(d&&!d.moved){const p=pick(flatEye,flatRay(e));setHover([p]);if(p.btn)act(p.btn)}});
addEventListener("keydown",e=>{if(!flat3d)return;const k={ArrowLeft:[-.1,0],ArrowRight:[.1,0],ArrowUp:[0,.1],ArrowDown:[0,-.1]}[e.key];if(k){yaw+=k[0];pitch=clamp(pitch+k[1],-1.3,1)}if(e.key==="m")act("mode")});

/* ---------- headset ---------- */
const msg=document.getElementById("msg"),bV=document.getElementById("vr"),bA=document.getElementById("ar");
let space=null,see=false,arOK=false,toAR=false,lastSample=0,lagFrom=null;
async function enter(kind){
  try{
    const s=await navigator.xr.requestSession(kind,{optionalFeatures:["local-floor","hand-tracking"]});
    await gl.makeXRCompatible();
    const layer=new XRWebGLLayer(s,gl,{antialias:true});
    if("fixedFoveation" in layer&&layer.fixedFoveation!=null)layer.fixedFoveation=.4;
    s.updateRenderState({baseLayer:layer,depthNear:.05,depthFar:50});
    let floor=true;
    try{space=await s.requestReferenceSpace("local-floor")}
    catch(e){floor=false;space=(await s.requestReferenceSpace("local")).getOffsetReferenceSpace(new XRRigidTransform({x:0,y:-1.6,z:0}))}
    space.addEventListener("reset",()=>{wantCentre=true;sid=newSid();cmp=count=null;if(tiles.size){tiles.clear();notice="The headset reset its position, so the room map was cleared"}dirty=true});
    xr=s;see=kind==="immersive-ar";wantCentre=true;tiles.clear();cmp=count=wrist=null;sid=newSid();hover=hotBtn=null;notice=floor?"":"Floor height is a guess on this device";if(!memory("toured",false))tour=tourFrom=flat3d?0:2;
    s.addEventListener("end",()=>{endGrab();look=null;xr=null;ring={p:[0,0,0],yaw:0,eye:1.6};desk={p:[0,0,0],yaw:0};wantCentre=false;notice="";tiles.clear();cmp=count=wrist=null;tour=-1;rayMesh.up();hover=hotBtn=null;dirty=true;requestAnimationFrame(flatFrame);
      if(toAR){toAR=false;enter("immersive-ar")}else leaveMap()});
    const start=e=>{
      const p=e.frame.getPose(e.inputSource.targetRaySpace,space);if(!p)return;
      const m=p.transform.matrix,h=pick(xf(m,[0,0,0],1),norm(xf(m,[0,0,-1],0)));
      if(e.type==="squeezestart"?h.desk:h.btn==="move"){startGrab(e.inputSource,m);grab.by=e.type}
    },stop=e=>{if(grab&&grab.src===e.inputSource&&grab.by===(e.type==="squeezeend"?"squeezestart":"selectstart"))endGrab()};
    for(const t of ["selectstart","squeezestart"])s.addEventListener(t,start);
    for(const t of ["selectend","squeezeend"])s.addEventListener(t,stop);
    s.addEventListener("select",e=>{if(grab)return;const p=e.frame.getPose(e.inputSource.targetRaySpace,space);if(!p)return;const m=p.transform.matrix,h=pick(xf(m,[0,0,0],1),norm(xf(m,[0,0,-1],0)));if(h.btn)act(h.btn)});
    s.requestAnimationFrame(xrFrame);
  }catch(e){msg.textContent=kind==="immersive-ar"?"The room view didn't start. Press "+bA.textContent+" to try again.":"VR didn't start: "+(e.message||e)+". Close other VR apps and try again.";if(xr)xr.end();else leaveMap()}
}
/* The room map holds Wi-Fi scans and keeps asking the router for latency, so only VR has it open. */
function leaveMap(){if(!flat3d){tab="net";page="";mode="spectrum";small=false;wkey="";dirty=true}}
function openMap(kind){if(!flat3d)act("tab:map");enter(kind)}
function yawOf(m){const f=xf(m,[0,0,-1],0),u=xf(m,[0,1,0],0),v=Math.hypot(f[0],f[2])>.3?f:f[1]<0?u:[-u[0],0,-u[2]];return Math.atan2(-v[0],-v[2])}
function xrFrame(t,fr){
  if(!xr)return;
  xr.requestAnimationFrame(xrFrame);
  const layer=xr.renderState.baseLayer,pose=fr.getViewerPose(space);
  gl.bindFramebuffer(gl.FRAMEBUFFER,layer.framebuffer);
  if(see)gl.clearColor(0,0,0,mode==="map"?MAPDIM[mapDim]:DIM[dimStep]);else gl.clearColor(.043,.067,.102,1);
  gl.clear(gl.COLOR_BUFFER_BIT|gl.DEPTH_BUFFER_BIT);
  if(!pose)return;
  const m=pose.transform.matrix,head=[m[12],m[13],m[14]],hy=yawOf(m);
  if(wantCentre){ring={p:[head[0],0,head[2]],yaw:hy,eye:clamp(head[1],.8,2.1)};desk={p:[...ring.p],yaw:hy};wantCentre=false;dirty=true}
  tickCount({p:head,yaw:hy});
  if(isSmall()){ // the small menu rides above the left hand, turned towards you
    const s=[...xr.inputSources].find(s=>s.handedness==="left"),p=s&&fr.getPose(s.gripSpace||s.targetRaySpace,space),was=wrist;
    hand=p?p.transform.matrix:null;wrist=p?wristPlace(head):null;if(grab&&(grab.wrist!==!!wrist||grab.src===s))endGrab();
    if(wrist||was)buildDeskMesh();
  }else{wrist=hand=null;if(grab&&grab.wrist)endGrab()}
  if(mode==="map"){
    // the desk trails behind you while you walk
    const dy=Math.atan2(Math.sin(hy-desk.yaw),Math.cos(hy-desk.yaw)),far=Math.hypot(head[0]-desk.p[0],head[2]-desk.p[2]);
    if(!grab&&(far>.5||Math.abs(dy)>1.0)){desk.go=true;look=null}
    if(desk.go){desk.p[0]+=(head[0]-desk.p[0])*.06;desk.p[2]+=(head[2]-desk.p[2])*.06;desk.yaw+=dy*.06;if(far<.05&&Math.abs(dy)<.08)desk.go=false}
    if(link&&t-lastSample>700){lastSample=t;sampleSignal(head[0],head[2],link.dbm)}
    if(lag&&lag.fresh){ // skip readings taken while moving to another spot
      lag.fresh=false;if(!lag.error&&lag.sent&&lagFrom&&Math.hypot(head[0]-lagFrom[0],head[2]-lagFrom[2])<CELL)sampleLag(head[0],head[2],lag);lagFrom=head}
  }
  if(grab&&![...xr.inputSources].includes(grab.src))endGrab();
  const hits=[];
  for(const s of xr.inputSources){
    const p=fr.getPose(s.targetRaySpace,space);if(!p||s.targetRayMode==="screen")continue;
    const q=p.transform.matrix,o=xf(q,[0,0,0],1),d=norm(xf(q,[0,0,-1],0));if(grab&&grab.src===s)moveGrab(q,head,hy);
    const h=pick(o,d);if(!grab)hits.push(h);
    const end=add(o,d,h.t),c=h.btn||h.ap?rgba(YOU,.95):rgba(WHITE,.6),fade=rgba(WHITE,.7);
    if(s.targetRayMode==="tracked-pointer")for(const w of [norm(cross(d,[0,1,.01])),norm(cross(cross(d,[0,1,.01]),d))])
      rayMesh.quad(add(o,w,-.003),add(o,w,.003),add(end,w,.003),add(end,w,-.003),c,c,fade,fade);
    const rt=norm(cross(sub(end,head),[0,1,.01])),up=norm(cross(rt,sub(end,head))),z=.009*Math.max(1,h.t);
    rayMesh.quad(add(end,rt,-z),add(end,up,-z),add(end,rt,z),add(end,up,z),c,c,c,c);
  }
  rayMesh.up();if(!grab)setHover(hits);
  if(dirty)refresh();
  for(const v of pose.views){const p=layer.getViewport(v);if(!p)continue;gl.viewport(p.x,p.y,p.width,p.height);drawScene(mul(v.projectionMatrix,v.transform.inverse.matrix),see)}
}
bV.onclick=()=>openMap("immersive-vr");bA.onclick=()=>openMap("immersive-ar");
async function detect(){
  const has=k=>navigator.xr?navigator.xr.isSessionSupported(k).catch(()=>false):false;
  const v=await has("immersive-vr"),a=await has("immersive-ar");
  arOK=a&&!!real;bV.hidden=!v||!real;bA.hidden=!arOK;
  if(!flat3d){msg.textContent=v||a?"":"VR isn't available in this browser. It needs SteamOS 0.5 or newer and Chromium 157 or newer. Everything else works without it.";dirty=true;return}
  if(v||a)msg.textContent="Or look around here first: drag to turn, point at a hump for details.";
  else if(location.protocol==="file:")msg.textContent="Preview with example data. Drag to look around and point at a hump for details.";
  else msg.textContent="VR isn't available in this browser. It needs SteamOS 0.5 or newer and Chromium 157 or newer. You can still look around here.";
}
if(navigator.xr)navigator.xr.addEventListener("devicechange",detect);
/* ---------- the window: everything but the room map, as ordinary pages ---------- */
/* Opened with #3d, the window shows the VR scene instead. The tests and pictures use that. */
const $=i=>document.getElementById(i),TABS=[["net","Networks"],["pc","PC link"],["rec","Stutters"],["map","Room map"],["more","Settings"]];
const el=(t,a,...k)=>{const e=document.createElement(t);for(const x in a||{})if(a[x]!=null)x==="class"?e.className=a[x]:e.setAttribute(x,a[x]);e.append(...k);return e};
const sv=(t,a,...k)=>{const e=document.createElementNS("http://www.w3.org/2000/svg",t);for(const x in a)e.setAttribute(x,a[x]);e.append(...k);return e};
let wtab="net",wkey="",rkey="",lit=null;
const actB=(id,t,go)=>el("button",{id:"b-"+id,"data-act":id,class:go?"go":null},t),facts=L=>el("dl",null,...L.map(([k,v])=>el("div",null,el("dt",null,k),el("dd",null,v))));
const tableOf=(head,rows)=>el("div",{class:"wrap"},el("table",null,...(head?[el("thead",null,el("tr",null,...head.map(t=>el("th",null,t))))]:[]),el("tbody",null,...rows)));
const cells=(L,a)=>el("tr",a||null,...L.map(c=>c instanceof Node&&c.tagName==="TD"?c:el("td",null,c)));
const tips=L=>el("ol",{class:"advice"},...L.map(f=>el("li",null,el("b",null,f.t),el("span",null,f.how))));
const scanB=()=>demo?[]:[actB("scan",S.scanning?"Scanning…":"Scan now"),actB("pause",S.paused?"Resume scans":"Pause scans")];
const about=a=>{const air=airtime(a);return [["Channel",a.channel+" ("+bandOf(a.freq).name+")"],["Width",(a.widthAssumed?"probably ":"")+a.width+" MHz"],["Signal",(a.dbmEstimated?"about ":"")+a.dbm+" dBm"],["Airtime in use",air?pct(air.v):"Not reported"],["Devices",a.stations!=null?String(a.stations):"Not reported"]]};

/* one band: a shape for each network, on the channels it uses, over a strip that shows how crowded they are */
function bandChart(b){
  const W=940,H=232,L=66,B=178,X=f=>L+(W-L-8)*clamp((f-b.lo)/(b.hi-b.lo),0,1),Y=q=>B-150*q,me=mine(),pc=pcLink();
  const g=sv("svg",{viewBox:`0 0 ${W} ${H}`,role:"img","aria-label":b.name+": each network's channels and signal. The table below has the same details"});
  for(const [d,t] of [[-50,"Strong"],[-70,"Weak"]]){const y=Y(quality(d));g.append(sv("line",{x1:L,x2:W-8,y1:y,y2:y,stroke:"#26394f"}),sv("text",{x:L-8,y:y+4,fill:"#a9bbcc","font-size":17,"text-anchor":"end"},t))}
  if(!pc.off&&pc.b===b){const x=X(pc.lo);g.append(sv("rect",{x,y:8,width:X(pc.hi)-x,height:B-8,fill:"#22364e",stroke:"#fff","stroke-width":1.5}),sv("text",{x:x+8,y:26,fill:"#fff","font-size":17,"font-weight":600},"PC link"))}
  const list=bandNets(b).sort((x,y)=>y.dbm-x.dbm),taken=[],names=[];
  for(const a of list){
    const s=a.width/2+Math.min(a.width*.14,6),lo=Math.max(b.lo,a.centre-s),hi=Math.min(b.hi,a.centre+s),own=me&&a.bssid===me.bssid,c=css(own?YOU:netColor.get(a.ssid||a.bssid)||NETS[0]);let d="M"+X(lo)+" "+B;
    for(let i=0;i<=30;i++){const f=lo+(hi-lo)*i/30;d+="L"+X(f).toFixed(1)+" "+Y(quality(a.dbm)*profile(a,f)).toFixed(1)}
    g.append(sv("path",{d:d+"L"+X(hi)+" "+B+"Z",fill:c,"fill-opacity":.28,stroke:c,"stroke-width":2,"data-ap":a.bssid}));
    let n=nameOf(a);if(n.length>18)n=n.slice(0,17)+"…";
    const w=n.length*4.9+5,x=clamp(X(a.centre),L+w,W-8-w);let y=Y(quality(a.dbm))-7,ok=false;
    for(let i=0;i<6&&!ok;i++){ok=y>15&&!taken.some(k=>Math.abs(k.x-x)<k.w+w&&Math.abs(k.y-y)<21);if(!ok)y-=21}
    if(ok){taken.push({x,y,w});names.push(sv("text",{x,y,fill:own?"#5ef0c0":"#eef4f9","font-size":17,"font-weight":own?600:400,"text-anchor":"middle","pointer-events":"none",stroke:"#101b2a","stroke-width":4,"paint-order":"stroke"},n))}
  }
  g.append(...names);
  for(let f=b.lo;f<b.hi;f+=5){const l=load(b,f+2.5,false);g.append(sv("rect",{x:X(f),y:B+4,width:X(Math.min(b.hi,f+5))-X(f)+.4,height:14,fill:l<.02?"#1d3550":css(ramp(l))}))}
  let end=-99;for(const c of b.ticks){const x=X(chFreq(b,c));if(x-end>38){g.append(sv("text",{x,y:B+40,fill:"#a9bbcc","font-size":17,"text-anchor":"middle"},String(c)));end=x}}
  return g;
}
function netPage(){
  const f=fixes(),me=mine(),L=[...S.aps].sort((x,y)=>y.dbm-x.dbm);paintNets(L,me);
  const out=[el("h2",{class:f.length?null:"good"},f.length?"What to fix":"Nothing needs fixing"),
    f.length?tips(f.slice(0,3)):el("p",{class:"dim"},"Your signal is good and your channels are about as quiet as they get here. If something still feels slow, record a stream under Stutters."),...(earlyNote()?[el("p",{class:"dim",style:"margin-top:12px"},earlyNote())]:[])];
  const bands=[BANDS[1],BANDS[0],BANDS[2]].map(b=>{const v=advise(b);return el("div",{class:"card"},el("div",{class:"top"},el("b",null,b.name),el("span",{class:"say"},el("i",{class:"dot",style:"background:"+(v.n?css(ramp(v.l)):"#2a3c50")}),v.n?verdict(v.l)+" ("+pct(v.l)+")":"Empty"),el("span",null,v.text)),...(v.n?[bandChart(b)]:[]))});
  const pc=pcLink(),right=el("div",null,el("h3",null,"Your network"),me?el("p",null,el("b",{class:"good"},nameOf(me))):el("p",null,"Not connected to Wi-Fi"));
  if(me)right.append(tableOf(null,about(me).map(([k,v])=>cells([k,k==="Signal"?el("span",{id:"now"}):v]))));
  right.append(el("h3",null,"PC link"),el("p",null,...(pc.off?[]:[el("i",{class:"dot",style:"background:"+css(ramp(pc.l))}),verdict(pc.l)+" ("+pct(pc.l)+"). "]),pc.text+"."),
    el("h3",null,"Networks nearby"),tableOf(["Name","Channel","Signal"],L.map(a=>cells([el("td",null,el("i",{class:"dot",style:"background:"+css(me&&a.bssid===me.bssid?YOU:netColor.get(a.ssid||a.bssid))}),nameOf(a)),a.channel+" ("+bandOf(a.freq).name+")",a.dbm+" dBm"],{"data-ap":a.bssid}))));
  out.push(el("div",{class:"row"},...scanB(),actB("names",hideNames?"Show names":"Hide names")),
    el("div",{class:"cols",style:"margin-top:30px"},el("div",null,...bands,el("div",{class:"key"},el("span",null,"Wider shapes use more channels. Taller ones are stronger. Yours is green. Point at one for details."),el("span",null,el("i",{style:"background:#24517d"}),"Quiet"),el("span",null,el("i",{style:"background:#ec4b4f"}),"Crowded"))),right));
  return out;
}
function checkBox(){
  const c=[el("h3",null,"Check my setup")];
  if(!chk)c.push(el("p",{class:"dim"},"Before you play, check the signal, the channel and whether the headset is downloading something."));
  else if(chk.busy)c.push(el("p",null,"Checking your setup. This can take up to 20 seconds."));
  else if(chk.failed)c.push(el("p",null,"The check didn't finish. Try again in a moment."));
  else{const {bad,rows,sure,off,old}=setup(),f=bad[0];
    c.push(el("p",{class:f?"bad":sure?"good":null,style:"font-size:24px;font-weight:600",role:"status"},f?f.t:sure?"Ready":"Nothing to fix so far"),el("p",{class:"dim"},f?f.how:sure?READY:off?CHECKOFF:CHECKMORE),
      tableOf(null,rows.map(([k,v,ok])=>cells([el("td",null,el("i",{class:"dot",style:"background:"+(ok==null?"#4a6480":ok?"#5ef0c0":"#f2b233")}),k),v]))));
    if(old)c.push(el("p",{class:"dim"},"The channel reading is "+old+" minutes old, because scans wait during a stream."))}
  c.push(el("div",{class:"row"},actB("check",chk&&chk.busy?"Checking…":chk?"Check again":"Check my setup",!chk)));return el("div",null,...c);
}
function pcPage(){
  const o=pcOptions(),L=el("div");
  if(!o)L.append(el("p",{class:"dim"},!S.pc||!S.pc.freq?"The PC link is off. Start streaming from your PC, then press Scan now to compare channels.":PCNOT6));
  else{
    L.append(el("h3",null,"Channels it could use"),tableOf(["Channel","How crowded",""],o.list.map(x=>cells([el("b",null,String(x.ch)),el("td",null,el("span",{class:"meter"},el("i",{style:"width:"+Math.max(4,100*x.l)+"%;background:"+css(ramp(x.l))})),verdict(x.l)),x.now?"In use now":o.move&&x===o.best?el("b",{class:"good"},"Best"):""]))));
    L.append(...(o.move?[el("h3",null,"How to change it"),el("ol",null,...pcSteps(o.best.ch).map(t=>el("li",null,t)))]:[el("p",{class:"dim",style:"margin-top:16px"},PCFINE)]));
  }
  L.append(el("div",{class:"row"},...scanB()));
  return [el("h2",null,!o?"PC adapter channel":o.title),el("p",{class:"dim"},"The headset talks to its PC adapter on a channel of its own. This checks who else is using it."),...(o&&earlyNote()?[el("p",{class:"dim"},earlyNote())]:[]),el("div",{class:"cols",style:"margin-top:26px"},L,checkBox())];
}
const recTime=(q,k)=>k*Math.max(q.secs,1);      // from a share of the recording to seconds
function recChart(q){
  const W=940,L=84,H=216,B=160,n=q.buckets.length,top=Math.max(20,...q.buckets.map(b=>b[1]))*1.1,w=(W-L-8)/n,X=t=>L+(W-L-8)*clamp(t/Math.max(q.secs,1),0,1),step=[15,30,60,120,300,600,1200,1800,3600].find(v=>q.secs/v<=9)||7200;
  const g=sv("svg",{id:"rec",viewBox:`0 0 ${W} ${H}`,role:"img","aria-label":"Stream speed through the recording, with stutters and Wi-Fi scans marked"});
  for(const k of [0,.5,1]){const y=B-(B-12)*k;g.append(sv("line",{x1:L,x2:W-8,y1:y,y2:y,stroke:"#26394f"}),sv("text",{x:L-8,y:y+4,fill:"#a9bbcc","font-size":17,"text-anchor":"end"},Math.round(top*k)+(k===1?" Mbit":"")))}
  q.buckets.forEach((b,i)=>{const x=L+i*w,h=(B-12)*b[b[3]?0:1]/top;g.append(sv("rect",{x,y:B-h,width:Math.max(1.5,w-.8),height:h,fill:b[3]?"#ec4b4f":"#4d8fc4"}));if(b[2])g.append(sv("rect",{x,y:B+6,width:Math.max(2.5,w),height:9,fill:"#f2b233"}))});
  const m=q.moments[moment];if(m){const x=X(m.t+m.secs/2);g.append(sv("path",{d:`M${x-8} 0h16l-8 11z`,fill:"#fff"}),sv("line",{x1:x,x2:x,y1:8,y2:B,stroke:"#fff","stroke-width":1.5}))}
  for(let t=0;t<=q.secs;t+=step)g.append(sv("text",{x:X(t),y:H-12,fill:"#a9bbcc","font-size":17,"text-anchor":t?"middle":"start"},clock(t)));
  g.append(sv("line",{id:"cur",y1:0,y2:B+16,stroke:"#eef4f9",visibility:"hidden"}),sv("rect",{width:W,height:H-28,fill:"transparent",style:"cursor:crosshair"}));return g;
}
function recPage(){
  const q=rec,has=q&&q.when&&(q.on||q.buckets.length),M=has?q.moments||[]:[],total=has?q.total||M.length:0,row=el("div",{class:"row"},q&&q.on?actB("recstop","Stop recording"):actB("recstart",has?"Record again":"Start recording",!has));
  if(!has)return [el("h2",null,"Find out why streaming stutters"),el("p",{class:"dim"},"Press Start recording, then play from your PC as usual and leave this app open in the background. When you come back, you'll see each stutter and what caused it."),el("p",{class:"dim"},"The app can also record every stream by itself. Turn that on under Settings."),row];
  if(!q.on&&q.typical)row.append(actB("report","Save files"));
  const head=!q.typical?(q.on?"Recording":"Nothing to judge"):total?total+(total===1?" stutter":" stutters"):q.on?"No stutters so far":"No stutters seen",N=[];
  if(!q.typical)N.push(q.on?"No PC stream seen yet. Start one and leave this app open.":"No PC stream was running.");
  else if(!M.length&&!q.on)N.push("If you felt some, look at the PC or the game.");
  if(q.double)N.push("Video may be sent twice. Try streaming with home Wi-Fi off.");
  else if(q.typical&&!q.log&&q.secs>20)N.push("The headset's streaming log wasn't available, so causes are less certain.");
  if(q.typical&&!M.length&&q.repaired)N.push("Lost data was repaired in time "+q.repaired+" times.");
  if(q.sent&&!q.on)N.push("Copied to the app on your PC.");
  moment=clamp(moment,0,Math.max(0,M.length-1));
  const by={};M.forEach(m=>by[m.cause]=(by[m.cause]||0)+1);const why=Object.entries(by).sort((a,b)=>b[1]-a[1]);
  const left=el("div",null,el("h3",null,"Through the recording"),el("div",{class:"card",id:"plot"},el("div",{id:"tip",hidden:""}),recChart(q),el("div",{class:"key"},...[["#4d8fc4","Stream speed"],["#ec4b4f","Stutter"],["#f2b233","Headset scanning"]].map(([c,t])=>el("span",null,el("i",{style:"background:"+c}),t)))));
  const right=el("div");
  if(M.length){
    const m=M[moment];
    left.append(el("h3",null,"Stutters"),tableOf(["When","Lasted","Most likely cause"],M.map((m,i)=>cells([el("button",{id:"m"+i,"data-moment":i,"aria-pressed":String(i===moment)},clock(m.t)),m.secs+" s",CAUSES[m.cause][0]+(m.sure||m.cause==="unknown"?"":" (possibly)")]))));
    if(total>M.length)left.append(el("p",{class:"dim"},"Only the first "+M.length+" are listed."));
    right.append(el("h3",null,"The stutter at "+clock(m.t)),el("p",null,el("b",null,(m.cause==="unknown"?"":m.sure?"Very likely: ":"Possibly: ")+CAUSES[m.cause][0])),el("p",{class:"dim"},CAUSES[m.cause][1]),tableOf(null,momentRows(q,m).map(([k,v,hot])=>cells([k,el("td",{class:hot?"bad":null},v)]))));
  }
  const P=q.past||[];
  if(!q.on&&q.typical&&P.length){const c=recCompare(q,P[older=clamp(older,0,P.length-1)]);
    right.append(el("h3",null,"Compared with "+dateOf(c.p.when*1000)),el("p",{class:c.good?"good":c.bad?"bad":null},el("b",null,c.word)),tableOf(["","Then","Latest"],c.rows.map(([k,x,y,d])=>cells([k,String(x),el("td",{class:!c.short&&d<0?"good":!c.short&&d>0?"bad":null},String(y))]))),
      el("p",{class:"dim",style:"margin-top:10px"},c.note),...(P.length>1?[el("div",{class:"row"},actB("olderrec","Pick another"))]:[]))}
  return [el("h2",{class:q.typical&&!total?"good":null,role:"status"},head),...(why.length?[el("p",null,why.slice(0,3).map(([k,n])=>n+" × "+CAUSES[k][0].toLowerCase().replace(/wi-fi/g,"Wi-Fi").replace("pc ","PC ")).join(", "))]:[]),...N.map(t=>el("p",{class:"dim"},t)),
    facts([[q.on?"Recording for":"Length",clock(q.secs)],...(q.typical?[["Usual speed",q.typical+" Mbit/s"+(q.source==="home"?" over home Wi-Fi":"")]]:[]),...(q.channel?[["PC channel",String(q.channel)]]:[]),["Started",dateOf(q.when*1000)]]),row,el("div",{class:"cols",style:"margin-top:30px"},left,right)];
}
/* a saved map from above, turned the way the room was measured. The triangle is where you stood and faced */
function mapPlan(m){
  const at=place({p:[m.pose.p[0],0,m.pose.p[2]],yaw:m.pose.yaw}),T=m.t.map(([x,z,d,ms,ok])=>{const w=xf(at,[x,0,z],1);return {x:w[0]/CELL,z:w[2]/CELL,d,lags:ms==null?[]:[ms],sent:ok==null?0:100,got:(ok||0)*100}}),K=56;
  const x0=Math.min(...T.map(t=>t.x)),z0=Math.min(...T.map(t=>t.z)),W=(Math.max(...T.map(t=>t.x))-x0+1)*K,H=(Math.max(...T.map(t=>t.z))-z0+1)*K,best=bestOf(T);
  const g=sv("svg",{viewBox:`-4 -4 ${W+8} ${H+8}`,style:`max-width:${W*1.1}px;max-height:70vh`,role:"img","aria-label":"Your room from above, coloured by "+(metric==="lag"?"latency":"signal")});
  for(const t of T){const k=tileLook(t)||{c:hex("#33475c"),s:"?"},x=(t.x-x0)*K,y=(t.z-z0)*K;g.append(sv("rect",{x:x+1.5,y:y+1.5,width:K-3,height:K-3,rx:5,fill:css(k.c),...(t===best?{stroke:"#5ef0c0","stroke-width":5}:{})}),sv("text",{x:x+K/2,y:y+K/2+6,fill:"#fff","font-size":19,"font-weight":600,"text-anchor":"middle",stroke:"#0b111a","stroke-width":3,"paint-order":"stroke"},k.s))}
  const px=(m.pose.p[0]/CELL-x0+.5)*K,py=(m.pose.p[2]/CELL-z0+.5)*K;g.append(sv("path",{d:"M0 -15L11 11L0 5L-11 11Z",fill:"#fff",stroke:"#0b111a","stroke-width":2,transform:`translate(${px} ${py}) rotate(${-m.pose.yaw/RAD})`}));
  return {g,best};
}
function mapPage(){
  const out=[el("h2",null,"Room map"),el("p",{class:"dim"},"Put the headset on and walk around. The floor colours in with your Wi-Fi signal and latency at each spot, and the best place to play is marked. This part needs VR, because it follows where you walk."),
    el("p",{class:"dim"},"Press Save map before you leave VR to keep it and see it here."),el("div",{class:"row"},bA,bV),msg];
  if(maps.length){
    const m=maps[picked=clamp(picked,0,maps.length-1)],{g,best}=mapPlan(m),L=metric==="lag",ms=best&&latencyOf(best);
    out.push(el("div",{class:"cols",style:"margin-top:34px"},el("div",null,el("h3",null,"Map from "+dateOf(m.when)),el("div",{class:"card"},g,el("div",{class:"key"},el("span",null,L?"Latency in milliseconds":"Signal in dBm, closer to zero is stronger"),el("span",null,el("i",{style:"background:"+css(ramp(0))}),L?"Fast":"Strong"),el("span",null,el("i",{style:"background:"+css(ramp(1))}),L?"Slow":"Weak"))),el("p",{class:"dim"},"The arrow shows where you stood and faced when you saved it.")),
      el("div",null,el("h3",null,"Saved maps"),...(best?[el("p",null,"Best spot: ",el("b",{class:"good"},Math.round(best.d)+" dBm"+(ms!=null?", "+(ms<10?ms.toFixed(1):Math.round(ms))+" ms":"")))]:[]),tableOf(["Saved","Spots"],maps.map((m,i)=>cells([el("button",{id:"b-pick:"+i,"data-act":"pick:"+i,"aria-pressed":String(i===picked)},dateOf(m.when)),String(m.t.length)]))),
        el("div",{class:"row"},actB("metric",L?"Show signal":"Show latency"),actB("delete","Delete this map")),el("p",{class:"dim",style:"margin-top:16px"},"To see what changed after moving your router, map the room again and press Compare there."))));
  }
  return out;
}
function morePage(){return [el("h2",null,"Settings"),el("div",{style:"margin-top:20px"},...settings().filter(r=>r[2]!=="tour").map(([t,sub,id,b])=>el("div",{class:"card set"},el("div",null,el("b",null,t),el("span",null,sub)),actB(id,b,id==="install")))),...(S.version?[el("p",{class:"dim"},"Version "+S.version)]:[])]}
function drawWindow(){
  const u=S.update||{},noData=S.error&&!S.aps.length,wait=!loaded||(!S.aps.length&&S.scanning),d=link&&link.dbm,needs=wtab==="net"||wtab==="pc";
  const st=notice||statusText();$("status").textContent=st;$("status").className=!notice&&(demo||S.error||u.new)?"bad":"dim";
  const k=JSON.stringify([wtab,loaded,demo,S.scans,S.aps,S.pc,S.survey,S.error,S.paused,S.scanning,S.autorec,u,hideNames,wtab==="net"&&fixes(),wtab==="pc"&&chk,wtab==="rec"&&[rec,moment,older],wtab==="map"&&[maps.map(m=>m.when),picked,metric,bV.hidden,bA.hidden]]);
  if(k!==wkey){wkey=k;
    for(const b of $("tabs").children)b.dataset.tab===wtab?b.setAttribute("aria-current","page"):b.removeAttribute("aria-current");
    const was=document.activeElement,back=$("body").contains(was)&&was.id;
    $("body").replaceChildren(...(needs&&noData?[el("h2",null,"Can't scan for Wi-Fi"),el("p",{class:"dim"},S.error),...(demo?[]:[el("div",{class:"row"},actB("scan","Try again",true),actB("demo","Show an example"))])]
      :needs&&wait?[el("h2",null,"Scanning for networks"),el("p",{class:"dim"},"This takes up to 15 seconds.")]:{net:netPage,pc:pcPage,rec:recPage,map:mapPage,more:morePage}[wtab]()));
    if(back&&$(back))$(back).focus({preventScroll:true});
  }
  if($("now"))$("now").textContent=(d!=null?d:(mine()||{}).dbm)+" dBm";
}
function show(t){wtab=t;notice="";$("app").scrollTop=0;dirty=true;if(t==="rec")pollRec.now()}
/* The scene for VR isn't drawn here, so the window costs next to nothing while you stream. */
function windowLoop(){if(!$("body"))return;if(!xr&&dirty){dirty=false;drawWindow()}setTimeout(windowLoop,100)}
if(!flat3d){
  $("app").hidden=false;$("bar").remove();msg.remove();cv.style.display="none"; // the Room map page takes the buttons and the message
  $("tabs").append(...TABS.map(([k,t])=>el("button",{"data-tab":k},t)));
  $("app").addEventListener("click",e=>{const b=e.target.closest("button");if(!b)return;const D=b.dataset;
    if(D.tab)show(D.tab);else if(D.act==="check"){runCheck();dirty=true}else if(D.act)act(D.act);else if(D.moment!=null){moment=+D.moment;dirty=true}});
  $("app").addEventListener("pointermove",e=>{
    const a=e.target.closest("[data-ap]"),id=a&&a.dataset.ap,old=$("nettip");
    if(id!==lit||!id){lit=id;for(const x of $("app").querySelectorAll("[data-ap]")){const on=x.dataset.ap===id;if(x.tagName==="TR")x.className=on?"hot":"";else{x.setAttribute("fill-opacity",on?.6:.28);x.setAttribute("stroke-width",on?3.5:2)}}if(old)old.remove()}
    const p=a&&a.closest(".card"),n=p&&S.aps.find(x=>x.bssid===id);
    if(n){let t=$("nettip");if(!t){t=el("div",{id:"nettip",class:"tip"},el("b",null,nameOf(n)),...about(n).map(([k,v])=>el("div",null,k+": "+v)));p.append(t)}tipAt(t,p,e)}
    const g=e.target.closest("#rec"),c=$("cur"),t=$("tip");
    if(!c)return;if(!g){c.setAttribute("visibility","hidden");t.hidden=true;return}
    const r=g.getBoundingClientRect(),v=clamp(((e.clientX-r.left)/r.width*940-84)/848,0,1),q=rec,b=q.buckets[Math.min(q.buckets.length-1,Math.floor(v*q.buckets.length))],s=recTime(q,v),m=q.moments.find(m=>s>=m.t-q.secs/220&&s<=m.t+m.secs+q.secs/220);
    c.setAttribute("x1",84+848*v);c.setAttribute("x2",84+848*v);c.setAttribute("visibility","visible");
    t.replaceChildren(el("b",null,clock(s)),...["About "+Math.round(b[1])+" Mbit/s"+(b[0]<b[1]*.7?", down to "+Math.round(b[0]):""),...(m?["Stutter: "+CAUSES[m.cause][0]]:[]),...(b[2]?["The headset was scanning for Wi-Fi"]:[])].map(x=>el("div",null,x)));t.hidden=false;tipAt(t,$("plot"),e)});
  $("app").addEventListener("pointerleave",()=>{if($("nettip"))$("nettip").remove();if($("cur")){$("cur").setAttribute("visibility","hidden");$("tip").hidden=true}});
  // a click on the chart picks the stutter there
  $("app").addEventListener("click",e=>{const g=e.target.closest("#rec");if(!g||!rec.moments.length)return;const r=g.getBoundingClientRect(),s=recTime(rec,((e.clientX-r.left)/r.width*940-84)/848);let b=0;rec.moments.forEach((m,i)=>{if(Math.abs(m.t+m.secs/2-s)<Math.abs(rec.moments[b].t+rec.moments[b].secs/2-s))b=i});moment=b;dirty=true});
  windowLoop();
}
function tipAt(t,box,e){const r=box.getBoundingClientRect(),x=e.clientX-r.left,right=x>r.width/2;t.style.left=right?"auto":x+16+"px";t.style.right=right?r.width-x+16+"px":"auto";t.style.top=Math.max(4,e.clientY-r.top-20)+"px"}
if(!flat3d){bA.textContent="Map my room";bA.className="go";bV.textContent="Map without seeing the room";bV.className=""}
buildFloor();detect();pollState();pollLink();pollLag();pollRec();requestAnimationFrame(flatFrame);
</script>
</body>
</html>
__WCV_END__
cat > "$DIR/icon.svg" <<'__WCV_END__'
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 256 256"><rect width="256" height="256" rx="48" fill="#0b111a"/><path d="M28 176C52 176 48 116 76 116h28c28 0 24 60 48 60z" fill="#8fb4d9" fill-opacity=".5" stroke="#8fb4d9" stroke-width="8"/><path d="M84 176c28 0 24-116 56-116h28c32 0 28 116 56 116z" fill="#5ef0c0" fill-opacity=".5" stroke="#5ef0c0" stroke-width="8"/><path d="M28 200h64" stroke="#4d8fc4" stroke-width="18"/><path d="M92 200h64" stroke="#ec4b4f" stroke-width="18"/><path d="M156 200h72" stroke="#f2b233" stroke-width="18"/></svg>
__WCV_END__
cat > "$DIR/run.sh" <<'__WCV_END__'
#!/bin/bash
cd "$(dirname "$(readlink -f "$0")")" || exit 1
unset LD_PRELOAD LD_LIBRARY_PATH PYTHONHOME PYTHONPATH
exec python3 server.py "$@" > log.txt 2>&1
__WCV_END__
chmod +x "$DIR/run.sh"
cat > "$DESKTOP" <<__WCV_END__
[Desktop Entry]
Type=Application
Name=Wi-Fi Congestion VR
Comment=See the Wi-Fi networks crowding the air around you
Exec="$DIR/run.sh"
Icon=$DIR/icon.svg
Terminal=false
Categories=Utility;Network;
__WCV_END__
chmod +x "$DESKTOP"

if [ -n "${WCV_UPDATE:-}" ]; then echo "Updated to $(python3 "$DIR/server.py" --version)"; finish 0; fi

say "Checking the Wi-Fi scanner (up to 45 seconds)..."
if ! python3 "$DIR/server.py" --check; then
  say "The app is installed, but this first scan failed. The message above says why."
fi

# Add it to Steam only the first time. Steam would happily list it again on every update.
ADDED=""; TIDIED=$(steam_list tidy); IN_STEAM=$(steam_list count)
case "$IN_STEAM" in
  [1-9]*) ADDED=1 ;;
  *) if [ -z "$OLD" ] && command -v steamos-add-to-steam >/dev/null && [ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ]; then
       steamos-add-to-steam "$DESKTOP" >/dev/null 2>&1 && ADDED=1
     fi ;;
esac
NEW=$(python3 "$DIR/server.py" --version)
if [ -n "$OLD" ] && [ "$OLD" != "$NEW" ]; then say "Updated from version $OLD to $NEW. If the app was open, close it first."; else say "Version $NEW."; fi
say "Installed. Open \"Wi-Fi Congestion VR\" from the desktop's application menu."
if [ -n "$ADDED" ]; then
  echo "It should also appear in your Steam library, under Non-Steam."
else
  echo "To have it in your Steam library: in Steam, choose Games > Add a Non-Steam Game and tick it."
fi
case "$TIDIED" in
  1) say "Removed a duplicate entry from your Steam library. $STEAM_RESTART" ;;
  [1-9]*) say "Removed $TIDIED duplicate entries from your Steam library. $STEAM_RESTART" ;;
esac
finish 0
