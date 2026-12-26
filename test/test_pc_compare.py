"""Choosing which session to compare with in the Windows app. Needs playwright and Go.

Run from the repo root: python3 test/test_pc_compare.py
"""
import json, os, subprocess, tempfile, time
from playwright.sync_api import sync_playwright
H = tempfile.mkdtemp(); D = H + "/.local/share/wifi-congestion-pc"; os.makedirs(D); bad = 0
def ck(n, ok, i=""):
    global bad; bad += not ok; print("ok  " if ok else "FAIL", n, "" if ok else i, flush=True)
def session(day, bitrate, late, pauses, secs=900):
    W = [dict(t=i * 15, len=15, frames=1000, bad=late, out={}, by={"wifi": late}, cause="wifi", start=i == 1) for i in range(1, secs // 15 + 1)]
    return dict(when="2026-12-%02dT19:30:00Z" % day, secs=secs, hz=90, bitrate=bitrate, auto=0, ping=2, links=1, windows=W, frames=1000 * (len(W) - 1), bad=late * (len(W) - 1),
                hiccups=[dict(t=100 + 60 * i, ms=90, ping=3, kind="hiccup") for i in range(pauses)])
json.dump([session(20, 210, 5, 1), session(19, 300, 5, 1), session(18, 350, 20, 6), session(17, 210, 5, 0, 120)], open(D + "/sessions.json", "w"))
subprocess.run(["go", "build", "-o", H + "/app", "."], cwd="pc", check=True)
app = subprocess.Popen([H + "/app", "--no-window"], env=dict(os.environ, HOME=H, WCPC_TEST_LIST=H + "/list")); time.sleep(1.5)
try:
    with sync_playwright() as pw:
        g = pw.chromium.launch().new_page(viewport=dict(width=1040, height=900), locale="en-GB", timezone_id="Europe/London")
        g.on("pageerror", lambda e: ck("no page errors", False, e)); g.goto("http://127.0.0.1:47814/"); g.wait_for_selector("#against")
        head = lambda: g.locator("h2", has_text="Compared with").inner_text()
        table = lambda: g.locator(".against + .tablewrap").inner_text(); cls = lambda: g.locator(".against + .tablewrap td.better").count()
        opts = g.locator("#against option").all_inner_texts()
        ck("the one before, by itself", head() == "Compared with the session before" and "19 Dec" in table() and "300 Mbit/s" in table() and cls() == 0, table())
        ck("lists the earlier ones", len(opts) == 3 and opts[0].startswith("The one before: 19 Dec") and opts[1] == "18 Dec, 19:30, 15 min, 350 Mbit/s", opts)
        g.focus("#against"); g.select_option("#against", index=1); ck("an older one", head() == "Compared with an earlier session" and "18 Dec" in table() and "350 Mbit/s" in table() and cls() == 2, table())
        ck("keeps the keyboard there", g.evaluate("document.activeElement.id") == "against")
        g.wait_for_timeout(2500); ck("stays chosen", "18 Dec" in table())
        # a redraw while the list is open would close it
        g.evaluate("window.was=document.getElementById('against')"); g.focus("#against"); g.dispatch_event("#against", "mousedown"); g.evaluate("key='';draw()")
        ck("not redrawn while choosing", g.evaluate("was===document.getElementById('against')"))
        g.evaluate("was.dispatchEvent(new Event('blur'));key='';draw()"); ck("redrawn after", g.evaluate("was!==document.getElementById('against')"))
        g.select_option("#against", index=2); ck("too short to judge", "at least 5 minutes" in g.inner_text("#body") and cls() == 0)
        g.select_option("#against", index=1); g.select_option("#pick", index=1); g.wait_for_timeout(500)
        ck("kept for another session", "18 Dec" in table() and cls() == 2 and len(g.locator("#against option").all()) >= 2, table())
        g.select_option("#pick", index=2); g.wait_for_timeout(500); t = g.inner_text("#body")
        ck("never a later one, and no list for just one", "Compared with the session before" in t and "17 Dec" in t and g.locator("#against").count() == 0, t[:300])
        g.select_option("#pick", index=3); g.wait_for_timeout(500); ck("the oldest has nothing to compare with", "Compared with" not in g.inner_text("#body"))
        g.select_option("#pick", index=0); g.wait_for_timeout(500); g.select_option("#against", index=0); ck("back to the one before", head() == "Compared with the session before" and "19 Dec" in table())
        g.set_viewport_size(dict(width=420, height=800)); g.wait_for_timeout(300); ck("fits a narrow window", g.evaluate("document.documentElement.scrollWidth<=420"))
finally:
    app.kill()
print("FAILED" if bad else "all good")
