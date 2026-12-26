"""Checks the readings behind Check my setup, with a simulated radio.

Run from the repo root: python3 test/test_check.py
"""
import sys, tempfile, threading, time
sys.path.insert(0, "src")
sys.dont_write_bytecode = True
import server as s
bad = 0


def ck(name, ok, info=""):
    global bad
    bad += not ok
    print("ok  " if ok else "FAIL", name, info if not ok else "", flush=True)


s.DATA, s.CHECK_SECS = tempfile.mkdtemp(), 2
speed, start, scans = {"wlanap": 0.3, "wlan0": 0.2}, time.monotonic(), []
total, at, signal = {}, {}, [-52]


def count(dev):
    now = time.monotonic()
    total[dev] = total.get(dev, 0) + (now - at.get(dev, now)) * speed[dev] * 1e6 / 8
    at[dev] = now
    return int(total[dev])


def run(cmd, timeout=10):
    if cmd[-2:] == ["station", "dump"]:
        return 0, "Station 02:00:00:00:00:99 (on wlanap)\n\tsignal: %d dBm\n" % signal[0], ""
    if cmd[-1] == "link":
        return 0, "Connected to aa:bb:cc:00:00:01 (on wlan0)\n\tfreq: 5180\n\tsignal: -48 dBm\n", ""
    return 1, "", ""


def scan(fresh=True):
    scans.append(fresh)
    with sc.lock:
        sc.state = dict(sc.state, iface="wlan0", pc=link)
        sc.last_scan = time.monotonic()


s.run, s.Recorder._bytes = run, staticmethod(count)
sc, link = s.Scanner(), {"iface": "wlanap", "freq": 6135.0, "channel": 37}
sc.pc_link, sc.interface, sc.scan, sc.paused = lambda: link, lambda: "wlan0", scan, True
sc.recorder = s.Recorder(sc)


def awake():        # the page asks for the state every two seconds
    while True:
        sc.last_client = time.monotonic()
        time.sleep(1)


threading.Thread(target=awake, daemon=True).start()
time.sleep(0.1)
threading.Thread(target=sc.loop, daemon=True).start()

r = sc.check()
ck("signals", (r["near"], r["wifi"]) == (-52, -48), r)
ck("quiet", r["home"] < 1 and r["pc"] < 1, r)
ck("scans if there was no scan yet, even with scans paused", scans == [True], scans)
ck("nothing private", set(r) == {"pc", "home", "near", "wifi"}, r)
sc.check()
ck("uses a recent scan", scans == [True], scans)
sc.last_scan -= 100
sc.check()
ck("scans again if it's old", scans == [True, True], scans)

speed["wlan0"], sc.last_scan = 80, sc.last_scan - 100
r = sc.check()
ck("sees a download", 60 < r["home"] < 100, r)
ck("no scan during it", len(scans) == 2, scans)
speed["wlan0"], speed["wlanap"] = 0.2, 200
r = sc.check()
ck("no scan during a PC stream", len(scans) == 2 and r["pc"] > 150, (scans, r))
speed["wlanap"], sc.streaming, sc.stream.until = 0.3, None, {}
sc.recorder.on = True
sc.check()
ck("no scan during a recording", len(scans) == 2, scans)
sc.recorder.on = False

signal[0] = 0       # what the Steam Frame gives when it has no reading
ck("no made-up signal", sc.check()["near"] is None)
link = None
r = sc.check()
ck("works without a PC link", r["pc"] is None and r["near"] is None and r["wifi"] == -48 and sc.snapshot()["pc"] is None, r)
print("FAILED" if bad else "all good")
