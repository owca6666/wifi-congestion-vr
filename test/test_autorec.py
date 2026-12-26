"""Checks that PC streams are recorded by themselves, with the page asleep in the background and time sped up.

Run from the repo root: python3 test/test_autorec.py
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


s.DATA, s.AUTO_AFTER, s.AUTO_WAIT, s.StreamWatch.HOLD = tempfile.mkdtemp(), 2, 5, 1
s.run = lambda *a, **k: (1, "", "")
s.save_setting("updates", False)
flow = {"on": True, "total": 0, "at": time.monotonic()}


def count(dev):
    now = time.monotonic()
    flow["total"] += (now - flow["at"]) * (0.25e6 if flow["on"] else 0.03e6)      # 2 Mbit/s, less than a still desktop, then a busy idle link
    flow["at"] = now
    return int(flow["total"]) if dev == "wlanap" else 0


def until(f, secs):
    end = time.monotonic() + secs
    while time.monotonic() < end and not f():
        time.sleep(0.05)
    return bool(f())


s.Recorder._bytes = staticmethod(count)
sc = s.Scanner()
sc.pc_link, sc.interface = lambda: {"iface": "wlanap"}, lambda: "wlan0"
r = sc.recorder = s.Recorder(sc)
threading.Thread(target=sc.loop, daemon=True).start()
ck("off by default", sc.auto is False and not until(lambda: r.on, 4))
sc.set_auto(True)
ck("remembered, other settings kept", s.load_json("settings.json", {}) == {"updates": False, "autorec": True} and s.Scanner().auto)
ck("starts by itself during a stream", until(lambda: r.on, 8) and r.auto)
first = r.when
flow["on"] = False
time.sleep(1.5)
flow["on"] = True
ck("a dropout doesn't split it", not until(lambda: not r.on, 8) and r.when == first)
r.stop()
ck("Stop is respected for the rest of the stream", not until(lambda: r.on, 5))
flow["on"] = False
time.sleep(9)
flow["on"] = True
ck("records the next stream", until(lambda: r.on, 8) and r.when != first)
time.sleep(3)
flow["on"] = False
ck("stops by itself", until(lambda: not r.on, 12))
r.finish()
ck("and is saved", len(s.load_json("recording.json", {}).get("rows", [])) >= 3)
r.start()
flow["on"] = True
time.sleep(4)
flow["on"] = False
ck("a recording you started is left alone", not until(lambda: not r.on, 9))
r.stop()
r.finish()
flow["on"] = True
ck("starts again", until(lambda: r.on and r.auto, 8))
sc.set_auto(False)
ck("turning it off stops it, and it stays off", not r.on and not until(lambda: r.on, 4))
r.finish()
sys.exit(bool(bad))
