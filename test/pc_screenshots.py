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
def paced(s, slow):
    """Adds the game's frame times, a tenth of a second at a time, by the same rules as pc/frames.go."""
    R, need, step = random.Random(5), 1000 / s["hz"], 4
    away = [(0, 31)] + [(m["t"], m["to"]) for m in s["marks"] if m["kind"] == "load"]
    T = [None if any(a <= i / 10 < b for a, b in away) else (R.uniform(7.6, 8.4), R.uniform(8.5, 10.4), "gpu") for i in range(s["secs"] * 10)]
    for a, b, ms, by in slow:
        for i in range(int(a * 10), int(b * 10)):
            T[i] = (R.uniform(10.8, 12.2), R.uniform(17, ms), by)
    def work(a, b):
        L = [x for x in T[max(0, int(a * 10)):int(b * 10)] if x]
        if not L: return None
        top = max(L, key=lambda x: x[1]); late = [x[1] > need * 1.5 for x in L]
        n = sum(x and not any(late[max(0, i - 5):i]) for i, x in enumerate(late))
        return dict(ms=round(top[1], 1), by=top[2], **(dict(slow=n) if n else {}))
    for w in s["windows"]:
        if w["bad"] and (g := work(w["t"] - w["len"], w["t"])): w["game"] = g
    for h in s["hiccups"]:
        if g := work(h["t"] - .35, h["t"] + .05): h["game"] = g
    judged = [h for h in s["hiccups"] if "game" in h and not any(m["kind"] == "menu" and m["t"] - 1 < h["t"] < m["to"] + 1 for m in s["marks"])]
    late = sum("slow" in h["game"] for h in judged); own = []
    for a, b, ms, by in slow:
        if any(a - 1 < h["t"] < b + 1 for h in s["hiccups"]): continue
        i = max(range(int(a * 10), int(b * 10)), key=lambda i: T[i][1]); own.append(dict(t=i / 10, ms=round(T[i][1], 1), by=by))
    pts = []
    for i in range(0, len(T), step * 10):
        L = [x for x in T[i:i + step * 10] if x]
        pts.append([round(sum(x[0] for x in L) / len(L), 1), round(max(x[1] for x in L), 1)] if L else [-1, -1])
    s["pace"] = dict(need=round(need, 1), step=step, pts=pts, kept=len(judged) - late, late=late, own=own, fps=dict(avg=89.6, low=66.3, frames=70000))
GAME = "Moon Orchard"    # invented, like everything here
before = session("2026-12-19T19:30:00Z", 900, 300, {1: ("game", 40), 10: ("wifi", 118), 11: ("wifi", 64), 24: ("wifi", 96), 37: ("gpu", 88), 38: ("gpu", 132), 39: ("gpu", 74), 50: ("wifi", 110)},
                 [(97, 24), (142, 134), (158, 72), (262, 31), (352, 118), (430, 22), (612, 28), (741, 96)], [(343, 357)], feel="bad")
paced(before, [(543, 549, 19.5, "gpu"), (554, 562, 22, "gpu"), (566, 571, 18.6, "gpu"), (611.8, 612, 24, "cpu")])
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
        shot("pc-overview.png", None, "Moments to look at"); shot("pc-moments.png", "Moments to look at", "Compared with")
        a, b = g.evaluate("(()=>{const c=document.querySelector(\"svg[aria-label^='How long the game']\");return [c.previousElementSibling.getBoundingClientRect().y+scrollY-12,c.nextElementSibling.nextElementSibling.getBoundingClientRect().bottom+scrollY+12]})()")
        g.screenshot(path="docs/pc-frames.png", full_page=True, clip=dict(x=21, y=a, width=998, height=b - a))
finally:
    app.kill()
