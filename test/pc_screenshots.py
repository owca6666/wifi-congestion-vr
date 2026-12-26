"""Makes the Windows app's screenshots in docs/ from invented sessions. Needs playwright and Go.

Run from the repo root: python3 test/pc_screenshots.py
"""
import json, os, random, subprocess, tempfile, time
from playwright.sync_api import sync_playwright
random.seed(4)
H = tempfile.mkdtemp(); D = H + "/.local/share/wifi-congestion-pc"; os.makedirs(D)
def session(when, secs, bitrate, plan, pauses, menu=(), **more):
    W, P = [], []
    for i in range(1, secs // 15 + 1):
        kind, bad = plan.get(i, ("wifi" if i % 3 else "game", random.choice([0, 0, 1, 2, 3])))
        gpu = 99 if kind == "gpu" else random.randint(71, 86)
        load = dict(t=i * 15 - 15, cpu=random.randint(28, 46), ram=61, gpu=gpu, vram=74, gpuTemp=71 if kind == "gpu" else 66)
        W.append(dict(t=i * 15, len=15, frames=1350, bad=bad, out={}, by={kind: bad} if bad else {}, cause=kind if bad else "", start=i == 1, pc=load))
    for t, ms in pauses:
        P.append(dict(t=t, ms=ms, ping=3, kind="hiccup", pc=dict(t=t, cpu=random.randint(30, 44), ram=61, gpu=random.randint(72, 84), vram=74, gpuTemp=66)))
    M = [dict(t=0, to=21, kind="menu"), dict(t=24, to=24, kind="start", name=GAME), dict(t=24, to=31, kind="load"), *(dict(t=a, to=b, kind="menu") for a, b in menu), dict(t=574, to=579, kind="load")]
    return dict(game=GAME, res="3000x3000", marks=M, **more, when=when, secs=secs, version="", gpu="", hz=90, bitrate=bitrate, auto=0, ping=2.4, windows=W, hiccups=P,
                frames=sum(w["frames"] for w in W if not w["start"]), bad=sum(w["bad"] for w in W if not w["start"]))
GAME = "Moon Orchard"    # invented, like everything here
before = session("2026-12-19T19:30:00Z", 900, 300, {1: ("game", 40), 10: ("wifi", 118), 11: ("wifi", 64), 24: ("wifi", 96), 37: ("gpu", 88), 38: ("gpu", 132), 39: ("gpu", 74), 50: ("wifi", 110)},
                 [(97, 24), (142, 134), (158, 72), (262, 31), (352, 118), (430, 22), (612, 28), (741, 96)], [(343, 357)], feel="bad")
after = session("2026-12-20T19:30:00Z", 900, 180, {1: ("game", 36), 31: ("game", 22)}, [(203, 26), (466, 58), (688, 21)], [(690, 702)], feel="good", note="lower bitrate")
older = [session("2026-12-18T19:30:00Z", 900, 180, {1: ("game", 31), 40: ("wifi", 30)}, [(301, 24)], feel="good"),
         session("2026-12-17T19:30:00Z", 900, 300, {1: ("game", 44), 15: ("wifi", 92), 33: ("wifi", 121)}, [(221, 88), (490, 140), (655, 61)])]
json.dump([after, before, *older], open(D + "/sessions.json", "w"))
subprocess.run(["go", "build", "-o", H + "/app", "."], cwd="pc", check=True)
app = subprocess.Popen([H + "/app", "--no-window"], env=dict(os.environ, HOME=H, WCPC_TEST_LIST=H + "/list")); time.sleep(1.5)
try:
    with sync_playwright() as pw:
        g = pw.chromium.launch().new_page(viewport=dict(width=1040, height=900), device_scale_factor=1.5, locale="en-GB", timezone_id="Europe/London")
        g.goto("http://127.0.0.1:47814/"); g.wait_for_selector("#verdict"); g.wait_for_timeout(1500)
        def shot(name, first, last):  # from one heading to just above another
            top = 0 if first is None else g.locator("h2", has_text=first).bounding_box()["y"] - 20
            end = g.locator("h2", has_text=last).bounding_box()["y"] - 16
            g.screenshot(path="docs/" + name, full_page=True, clip=dict(x=0, y=top, width=1040, height=end - top))
        shot("pc-compare.png", "Compared with", "Bitrates you"); shot("pc-bitrates.png", "Bitrates you", "What the causes")
        g.select_option("#pick", index=1); g.wait_for_timeout(500)
        print(g.inner_text("#verdict"), "|", g.inner_text("#sub"))
        shot("pc-overview.png", None, "Moments to look at"); shot("pc-moments.png", "Moments to look at", "What the causes")
finally:
    app.kill()
