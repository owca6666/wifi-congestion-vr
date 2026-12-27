"""The Windows app with a headset recording, and starting with SteamVR. Needs playwright and Go.

Run from the repo root: python3 test/test_pc_both.py [folder for screenshots]
"""
import json, os, random, signal, subprocess, sys, tempfile, time, urllib.request as u
from playwright.sync_api import sync_playwright
sys.path.insert(0, "src"); import server
u.install_opener(u.build_opener(u.ProxyHandler({})))
random.seed(7); OUT = sys.argv[1] if len(sys.argv) > 1 else None
H = tempfile.mkdtemp(); D = H + "/.local/share/wifi-congestion-pc"; LOGS = H + "/.local/share/Steam/logs"; os.makedirs(D); os.makedirs(LOGS)
bad = 0
def ck(n, ok, i=""):
    global bad; bad += not ok; print("ok  " if ok else "FAIL", n, "" if ok else i, flush=True)
P = "http://127.0.0.1:47814/"
def get(q="state?id="): return json.load(u.urlopen(P + q, timeout=3))
env = dict(os.environ, HOME=H, WCPC_TEST_VR=H + "/vr", WCPC_TEST_LIST=H + "/list")
subprocess.run(["go", "build", "-o", H + "/app", "."], cwd="pc", check=True)
def go(*a): p = subprocess.Popen([H + "/app", *a], env=env); time.sleep(1.3); return p
def gone(p, s):
    t = time.time()
    while p.poll() is None and time.time() - t < s: time.sleep(.1)
    return p.poll() == 0 and time.time() - t

# one 15-minute stream, seen from the PC
start = 1766170200; pauses = [(143, 134), (158.4, 72), (352.2, 118), (430.1, 24), (612.7, 31), (741.5, 96)]
plan = {10: ("wifi", 118), 11: ("wifi", 64), 24: ("wifi", 96), 37: ("gpu", 88), 38: ("gpu", 132), 39: ("gpu", 74), 50: ("wifi", 110)}
W = []
for i in range(1, 61):
    kind, b = plan.get(i, ("wifi" if i % 3 else "game", random.choice([0, 0, 1, 2, 3])))
    W.append(dict(t=i * 15, len=15, frames=1350, bad=b, out={}, by={kind: b} if b else {}, cause=kind if b else "", start=i == 1,
                  pc=dict(cpu=random.randint(28, 46), ram=61, gpu=99 if kind == "gpu" else random.randint(71, 86), vram=74, gpuTemp=66)))
json.dump([dict(when=time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(start)), secs=900, hz=90, bitrate=300, auto=0, ping=2.4, game="Moon Orchard", windows=W,
                marks=[dict(t=0, to=21, kind="menu"), dict(t=24, to=24, kind="start", name="Moon Orchard"), dict(t=24, to=31, kind="load"), dict(t=574, to=579, kind="load")], frames=59 * 1350, bad=sum(w["bad"] for w in W[1:]),
                hiccups=[dict(t=t, ms=ms, ping=3, kind="hiccup", pc=dict(cpu=38, ram=61, gpu=80, vram=74, gpuTemp=66)) for t, ms in pauses])], open(D + "/sessions.json", "w"))
# the same stream seen from the headset, whose clock is 2.6 s ahead: scans at three pauses, a signal dip at one
begin, ahead = 25, 2.6; rows = []; faults = []
for i in range(1, 860):
    t = i + begin; scan = any(abs(t - x) < 3 for x in (143, 158, 352)) or 520 < t < 524; dip = abs(t - 741.5) < 3
    hit = any(abs(t - p) < 1 for p, _ in pauses[:3] + pauses[-1:])
    rows.append([i, 90 if hit else 296 + random.randint(-9, 9), 0.4, (-74 if dip else -51) + random.randint(-2, 2), -48, int(scan), 210 if hit else random.randint(18, 40), 1900, random.randint(4, 11), 35, 0])
for p, _ in pauses: faults += [[round(p - begin + d, 1), "retry"] for d in (0, .1)]
info = dict(server.analyse(rows, faults, True), channel=37)
recording = server.for_pc(start + begin + ahead, rows, faults, info); text = json.dumps(recording)
ck("file has nothing private", not any(k in text.lower() for k in ("ssid", "bssid", "iface", "192.168", "serial")) and set(recording) == {"kind", "format", "version", "when", "source", "channel", "rows", "faults", "moments"})
print("     file size for %d min: %d KB" % (len(rows) // 60, len(text) // 1024))
wrong = dict(recording, when=start - 90000)

p = go("--no-window")
with sync_playwright() as pw:
    g = pw.chromium.launch().new_page(viewport=dict(width=1040, height=900), device_scale_factor=1.5, locale="en-GB", timezone_id="Europe/London")
    g.on("pageerror", lambda e: ck("no page errors", False, e)); g.goto(P); g.wait_for_selector("#verdict")
    ck("invites a headset file", "Record your streams in the headset app too" in g.inner_text("#body"))
    put = lambda b: (g.set_input_files("#file", {"name": "x.json", "mimeType": "application/json", "buffer": b.encode()}), g.wait_for_timeout(700), g.inner_text("#toast"))[2]
    ck("another day's recording", put(json.dumps(wrong)).startswith("No stream on this PC between"), g.inner_text("#toast"))
    ck("some other json", put('{"a":1}') == "That isn't a recording from the headset app.")
    ck("newer format", "Update this app" in put(json.dumps(dict(recording, format=2))))
    ck("added", put(text) == "Headset recording added", g.inner_text("#toast"))
    h = get()["session"]["headset"]; ck("clocks lined up", abs(h["shift"] + ahead) < .1 and h["matched"] == 6, (h["shift"], h["matched"]))
    ck("reasons", h["reasons"] == [{"cause": "scan", "n": 3}, {"cause": "weak", "n": 1}] and h["rough"] == 4, h["reasons"])
    body = g.inner_text("#body"); ck("first tip names the scans", g.inner_text(".advice li >> nth=0").startswith("The headset was scanning for Wi-Fi"), body[:600])
    ck("sentence", "Of 4 noticeable pauses, 3 came while the headset was scanning for Wi-Fi, 1 came when the headset's signal dropped." in body and "2.6 s apart" in body, body)
    ck("table shows the headset", "Scanning for Wi-Fi, signal" in body and "Signal dropped, signal -7" in body)
    ck("report too", g.evaluate("report(st.session)").count("headset: Scanning for Wi-Fi") >= 3)
    ck("same time scale", g.evaluate("(()=>{const [a,b]=document.querySelectorAll('.chart svg');const x=[...a.querySelectorAll('circle[r=\"6\"]')].map(c=>+c.getAttribute('cx')),y=[...b.querySelectorAll('line:not(.cur)')].map(c=>+c.getAttribute('x1'));return JSON.stringify(x)===JSON.stringify(y)&&x.length===4&&a.getBoundingClientRect().width===b.getBoundingClientRect().width})()"))
    g.wait_for_timeout(4000)
    if OUT:
        b = g.locator(".chart").bounding_box(); g.screenshot(path=OUT + "/pc-both.png", full_page=True, clip=dict(x=0, y=b["y"] - 12, width=1040, height=b["height"] + 24))
    g.set_viewport_size(dict(width=420, height=800)); g.wait_for_timeout(300); ck("fits a narrow window", g.evaluate("document.documentElement.scrollWidth<=420")); g.set_viewport_size(dict(width=1040, height=900))
    # the switch. The app sits in a temporary folder here, which it refuses, as it does inside a zip.
    g.click("#autobtn"); g.wait_for_timeout(1500); ck("refuses inside a zip", "out of the zip" in g.inner_text("#auto") and not os.path.exists(H + "/list"), g.inner_text("#auto"))
    g.click("#quit"); ck("quits", gone(p, 4))
    env["TMPDIR"] = H + "/tmp"
    p = go("--no-window"); g.goto(P); g.wait_for_timeout(1500); ck("recording remembered", get()["session"]["headset"]["rough"] == 4); ck("starts off", g.inner_text("#autobtn") == "Turn on")
    g.click("#autobtn"); g.wait_for_timeout(1500); m = json.load(open(H + "/list"))["applications"][0]
    ck("turns on", g.inner_text("#autobtn") == "Turn off" and m["binary_path_windows"] == H + "/app" and m["arguments"] == "--steamvr", m)
    g.close(); ck("closing still quits", gone(p, 8))
    # started by SteamVR, with a stream running
    open(H + "/vr", "w").close(); stamp = lambda t: time.strftime("%a %b %d %Y %H:%M:%S", time.localtime(t)) + ".%03d" % (t % 1 * 1000)
    now = time.time(); f = open(LOGS + "/driver_vrlink.txt", "w"); say = lambda t, x: (f.write("%s [Info] - %s\n" % (stamp(t), x)), f.flush())
    say(now - 40, "vrserver 2.19.7 startup"); say(now - 32, "Connection active at 1"); [say(now - 32 + 15 * k, "[ProblemAttribution] 1350 frames, outcomes: NotDisplayed 2") for k in (1, 2)]
    p = go("--steamvr"); ck("runs without a window", p.poll() is None)
    for _ in range(14): time.sleep(1); say(time.time(), "Link BW: Est 200.0 Mbit/s (auto: 1)")
    ck("stays while SteamVR runs", p.poll() is None and get()["streaming"])
    say(time.time(), "[ProblemAttribution] 1350 frames, outcomes: NotDisplayed 3"); time.sleep(2)
    p.send_signal(signal.SIGKILL); p.wait()  # as if Windows ended it without warning
    d = json.load(open(D + "/sessions.json")); ck("a running stream is on disk", len(d) == 2 and not d[0]["live"], len(d))
    p = go("--steamvr"); s = get(); ck("carries on after that", s["streaming"] and len(s["sessions"]) == 2)
    say(time.time(), "Connection inactive at 9"); os.remove(H + "/vr"); t = gone(p, 20); ck("quits after SteamVR does", t and t < 13, t); print("     after %.1f s" % (t or 0))
    # opening the window on a quiet copy, then closing it, quits
    open(H + "/vr", "w").close(); p = go("--steamvr"); q = go("--no-window"); g = pw.chromium.launch().new_page(); g.goto(P); g.wait_for_timeout(4500)
    ck("window opens on the quiet copy", q.poll() == 0 and g.inner_text("#autobtn") == "Turn off")
    g.click("#autobtn"); g.wait_for_timeout(1500); ck("turns off", not os.path.exists(H + "/list") and not os.path.exists(D + "/steamvr.vrmanifest"))
    g.close(); ck("closing it quits", gone(p, 9))
    r = subprocess.run([H + "/app", "--steamvr-list", "crash"], env=env, capture_output=True); ck("a crash there stays there", r.returncode not in (10, 11, 12))
print("FAILED" if bad else "all good")
