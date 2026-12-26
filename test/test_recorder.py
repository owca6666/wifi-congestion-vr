"""Checks the stutter diagnosis on made-up recordings. Run from the repo root: python3 test/test_recorder.py"""
import os, random, sys, tempfile, time
sys.path.insert(0, "src")
sys.dont_write_bytecode = True
import server as s
bad = 0


def ck(name, ok, info=""):
    global bad
    bad += not ok
    print("ok  " if ok else "FAIL", name, info if not ok else "")


def rec(n=400):
    random.seed(3)
    return [[i + 1.0, 150 + random.uniform(-15, 15), .3, -46, -50, 0, 16, 1200, 9, 45, 0] for i in range(n)]


def one(name, want, change, faults=(), log=True, sure=None):
    rows = rec()
    for i in range(200, 204):
        change(rows[i])
    m = s.analyse(rows, [[201.5, k] for k in faults], log)["moments"]
    ck(name, len(m) == 1 and m[0]["cause"] == want and (sure is None or m[0]["sure"] == sure), m)


def put(**kw):
    def f(r):
        for k, v in kw.items():
            r[getattr(s, k)] = v
    return f


one("scan", "scan", put(SCAN=1, PC=60), ["abort"], sure=True)
one("weak signal", "weak", put(PC_SIG=-74, PC=70), ["retry"], sure=True)
one("slow link rate", "weak", put(RATE=300, PC=70), ["abort"])
one("slow link rate, nothing lost", "pc", put(RATE=300, PC=70), sure=True)
one("link rate falls because little is sent", "loss", put(RATE=24, PC=8), ["retry"], sure=True)
rows = rec()
for i in range(200, 204):
    rows[i][s.PC], rows[i][s.PC_SIG] = 10, -64 if i == 202 else -47
m = s.analyse(rows, [[201.5, "retry"]], True)["moments"]
ck("one low second is not a weak signal", len(m) == 1 and m[0]["cause"] == "loss", m)
ck("signal for the PC app is evened out", s.steadied([-50, -50, -66, -51, None, -49, -65, -66, -50]) == [-50, -50, -51, -51, None, -49, -65, -65, -50],
   s.steadied([-50, -50, -66, -51, None, -49, -65, -66, -50]))
one("busy channel", "busy", put(OTHERS=55, PC=80), ["abort"], sure=True)
one("download", "download", put(HOME=90, PC=80), ["dropped"], sure=True)
one("decoder", "decoder", put(), ["stuck"], sure=True)
one("decoder and heat", "hot", put(HOT=4), ["stuck"])
one("overloaded", "hot", put(CPU=99, PC=60))
one("lost in the air", "loss", put(), ["abort", "retry"], sure=True)
one("PC sent less", "pc", put(PC=20), sure=True)
rows = rec()
for i in range(200, 204):
    rows[i][s.PC] = 20
m = s.analyse(rows, [[198.0, "retry"]], True)["moments"]
ck("PC held back after a hiccup", len(m) == 1 and (m[0]["cause"], m[0]["sure"]) == ("loss", False), m)
one("lost in the air, signal not reported", "loss", put(PC_SIG=None), ["abort"], sure=True)
dump = "Station 02:00:00:00:00:99 (on wlanap)\n\tsignal:  \t%s dBm\n\tsignal avg:\t%s dBm\n\tlast ack signal:%s dBm\n"
ck("reads the signal", s.station_signal(dump % ("-40 [-42, -44]", -41, -50)) == -40)
ck("0 dBm is not a reading", s.station_signal(dump % (0, 0, 0)) is None and s.station_signal("") is None)
ck("uses another reading if there is one", s.station_signal(dump % (0, 0, -52)) == -52 and s.station_signal(dump % (0, -47, -52)) == -47)
rows = [r[:3] + [None] + r[4:] for r in rec()]
rows[200][s.PC] = 20
m = s.analyse(rows, [[201, "abort"]], True)
ck("works with no signal at all", m["moments"][0]["cause"] == "loss" and m["norm"]["sig"] is None and m["moments"][0]["e"]["sig"] is None, m["moments"])
one("same without the log", "unknown", put(PC=20), log=False)
one("freeze only", "unknown", put(GAP=220))
ck("smooth", not s.analyse(rec(), [[50, "retry"], [90, "late"]], True)["moments"])
ck("counts repaired", s.analyse(rec(), [[50, "retry"], [90, "retry"]], True)["repaired"] == 2)
rows = rec()
for x in rows[300:]:
    x[s.PC] = 0
ck("end of stream is not a stutter", not s.analyse(rows, [[300.5, "abort"], [301, "stuck"]], True)["moments"])
rows = rec()
for x in rows:
    x[s.GAP] = 400
ck("counters that update slowly are not freezes", not s.analyse(rows, [], True)["moments"])
ck("old recordings still open", len(s.analyse([x[:6] for x in rec()])["buckets"]) == 220 and s.analyse([])["moments"] == [])
# a real one: a still desktop sent over both links, and 20 seconds of downloading over home Wi-Fi
both = [[i + 1.0, 3.4, 600.0 if 60 <= i < 80 else 3.4, -50, -44, 0, 50, 1200, None, 20, 0] for i in range(170)]
got = s.analyse(both, [], True)
ck("a download doesn't change the link", got["source"] == "pc" and got["norm"]["sig"] == -50, (got["source"], got["norm"]))
ck("a still desktop is a stream", got["typical"] == 3 and got["stream"] == 170 and not got["moments"], (got["typical"], got["stream"]))
ck("the PC gets the right link", s.for_pc(1.8e9, both, [], got)["source"] == "pc" and s.for_pc(1.8e9, both, [], got)["rows"][70][1:3] == [3.4, -50])
home = [[i + 1.0, 0.3, 150.0, None, -50, 0, 16, None, 9, 45, 0] for i in range(170)]
got = s.analyse(home, [], True)
ck("a stream over home Wi-Fi", got["source"] == "home" and got["typical"] == 150, got["source"])
ck("no stream, only a download", s.analyse([[i + 1.0, 0.3, 90.0 if i < 20 else 0.1, None, -50, 0, 16, None, 9, 45, 0] for i in range(170)], [], True)["source"] == "home")
ck("an idle link isn't a stream", s.analyse([[i + 1.0, 0.7, 0.1, -50, -50, 0, 50, None, 9, 5, 0] for i in range(170)], [], True)["typical"] is None)
ck("nothing streaming", not s.analyse([[i, None, .1, None, -50, 0, None, None, None, 5, None] for i in range(60)], [[30, "abort"]], True)["moments"])
rows = rec(10800)
t = time.time()
s.analyse(rows, [[i * 3.0, "retry"] for i in range(3000)] + [[i * 40.0, "abort"] for i in range(200)], True)
ck("three hours is quick enough", time.time() - t < 3, time.time() - t)

rows = rec()
ck("video sent once", s.analyse(rows, [], True)["double"] is False)
for x in rows:
    x[s.HOME] = 130
ck("video sent twice", s.analyse(rows, [], True)["double"] is True)
rows = rec()
for x in rows[100:180]:
    x[s.HOME] = 200
ck("one download is not video sent twice", s.analyse(rows, [], True)["double"] is False)
rows = rec()
rows[200][s.PC] = 20
res = s.analyse(rows, [[201, "abort"]], True)
txt = s.report_text(dict(res, on=False, when=1.8e9, events=True, log=True, secs=400), {"freq": 6135, "channel": 37, "width": 160, "bssid": "aa:bb"})
ck("report", "Stutters: 1" in txt and "Video lost" in txt and "channel 37" in txt and "aa:bb" not in txt, txt)
d = s.for_pc(1.8e9, [[1.0, 200, 1, -50, -48, 0, 20, 1900, 5, 30, 0], [2.0, 190, 1, -51]], [[1.5, "retry"]], dict(res, channel=37))
ck("file for the PC app", d["kind"] == "wifi-congestion-recording" and len(d["rows"][0]) == len(d["rows"][1]) == 8 and d["rows"][0][:3] == [1.0, 200, -50]
   and d["faults"] == [{"t": 1.5, "kind": "retry"}] and set(d["moments"][0]) == {"t", "secs", "cause", "sure"}, d)
ck("summary", s.summary(res, 1, 37)["causes"] == {"loss": 1} and s.summary(res, 1, 37)["stream"] >= 399)
d = tempfile.mkdtemp()
path = os.path.join(d, "vrlink.txt")
s.LOG_FILES = (path,)
s.run = lambda *a, **k: (1, "", "")
stamp = lambda t: time.strftime("%a %b %d %Y %H:%M:%S", time.localtime(t)) + ".250000 [Info] - "
open(path, "w").write(stamp(time.time() - 500) + "HardReset: Called\n")
w = s.StreamLog()
ck("skips what was there before", w.poll() == [] and w.source is None)
now = time.time()
with open(path, "a") as f:
    f.write(stamp(now - 3) + "stream 2: too many packets were missing\n" + stamp(now - 2) + "hello\n" + stamp(now - 1) + "substantive ret")
got = w.poll()
ck("reads new faults", [k for _, k in got] == ["abort"] and abs(got[0][0] - now + 3) < 1.3 and w.source == "file", got)
with open(path, "a") as f:
    f.write("ry (12 packets)\n" + stamp(now - 7200) + "frame 9 was entirely dropped\n")
got = w.poll()
ck("joins split lines, copes with another time zone", [k for _, k in got] == ["retry", "dropped"] and abs(got[1][0] - time.time()) < 2, got)
os.rename(path, path + ".old")
open(path, "w").write(stamp(time.time()) + "SVLCodecV4L2::CheckStuck: > 300ms between our last forward progress\n")
ck("follows a new log file", [k for _, k in w.poll()] == ["stuck"])
s.LOG_FILES = (path + ".none",)
w = s.StreamLog()
s.run = lambda *a, **k: (0, "%.6f frame vrlink[9]: - Aborting: too many packets were missing\n" % (time.time() + .01), "")
ck("falls back to the journal", [k for _, k in w.poll()] == ["abort"] and w.source == "journal")


def feed(kind, rates):
    w, total, out = s.StreamWatch(), 0, []
    for t, mbit in enumerate(rates):
        total += mbit * 1e6 / 8
        out.append(w.check({"pc": "a" if kind == "pc" else None, "home": "b" if kind == "home" else None}, t, lambda d: total))
    return out


got = feed("pc", [0] * 5 + [100] * 20 + [0] * 60)
ck("notices a PC stream within 3 s", got[4] is None and got[7] == "pc", got)
ck("waits through a short pause, then lets go", got[45] == "pc" and got[60] is None, got)
ck("a still picture counts as streaming", all(x == "pc" for x in feed("pc", [0] * 5 + [6] * 200)[7:]))
ck("ignores the idle PC link", not any(feed("pc", [.06] * 60)))
ck("ignores one burst", not any(feed("pc", [0] * 5 + [80] + [0] * 20)))
ck("ignores light home traffic", not any(feed("home", [5] * 60)))
ck("notices heavy home traffic", feed("home", [40] * 20)[-1] == "home")

# the scanning loop itself, with time sped up
import threading
s.SCAN_EVERY, s.StreamWatch.HOLD = 1, 3
for busy, name in ((True, "open during a stream: one look at known networks, no scans"), (False, "no stream: scans as usual")):
    sc, calls, base = s.Scanner(), [], time.monotonic()
    sc.pc_link = lambda: {"iface": "wlanap"}
    sc.interface = lambda: "wlan0"

    def scan(fresh=True):
        calls.append(fresh)
        sc.last_scan = time.monotonic()
    sc.scan = scan
    s.Recorder._bytes = staticmethod(lambda d: int((time.monotonic() - base) * (15e6 if busy and d == "wlanap" else 1e3)))
    threading.Thread(target=sc.loop, daemon=True).start()
    for _ in range(100):
        sc.last_client = time.monotonic()
        time.sleep(0.1)
    ck(name, calls == [False] if busy else len(calls) >= 3 and all(calls), calls)
    if busy:
        sc.want = True
        sc.wake.set()
        time.sleep(1.5)
        ck("Scan now still works", calls == [False, True], calls)
        busy = False
        for _ in range(80):
            sc.last_client = time.monotonic()
            time.sleep(0.1)
        ck("scans again after the stream", len(calls) > 2 and all(calls[1:]), calls)
    sc.last_client = -1e9
sys.exit(bool(bad))
