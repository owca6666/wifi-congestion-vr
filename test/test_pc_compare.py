"""Choosing which session to compare with in the Windows app. Needs playwright and Go.

Run from the repo root: python3 test/test_pc_compare.py
"""
import json, os, subprocess, tempfile, time
from playwright.sync_api import sync_playwright
H = tempfile.mkdtemp(); D = H + "/.local/share/wifi-congestion-pc"; os.makedirs(D); bad = 0
def ck(n, ok, i=""):
    global bad; bad += not ok; print("ok  " if ok else "FAIL", n, "" if ok else i, flush=True)
def session(day, bitrate, late, pauses, secs=900, **more):
    W = [dict(t=i * 15, len=15, frames=1000, bad=late, out={}, by={"wifi": late}, cause="wifi", start=i == 1) for i in range(1, secs // 15 + 1)]
    return dict(when="2026-12-%02dT19:30:00Z" % day, secs=secs, hz=90, bitrate=bitrate, auto=0, ping=2, windows=W, frames=1000 * (len(W) - 1), bad=late * (len(W) - 1),
                hiccups=[dict(t=100 + 60 * i, ms=90, ping=3, kind="hiccup") for i in range(pauses)], **more)
MARKS = [dict(t=0, to=20, kind="menu"), dict(t=30, to=30, kind="start", name="Game A"), dict(t=95, to=110, kind="menu"), dict(t=300, to=301, kind="load"), dict(t=400, to=402, kind="restart"), dict(t=890, to=890, kind="quit", name="Game A")]
PACED = session(19, 300, 5, 2, 1500, game="Game B", marks=[dict(t=500, to=508, kind="load")], pace=dict(need=11.1, fps=dict(avg=89.7, low=71.2, frames=90000), step=4, kept=1, late=1, own=[dict(t=302, ms=31, by="cpu")], pts=[[6, 8]] * 75 + [[6, 31]] + [[6, 8]] * 49 + [[-1, -1]] * 2 + [[6, 8]] * 248))
PACED["hiccups"][0]["game"] = dict(ms=8, by="gpu"); PACED["hiccups"][1]["game"] = dict(ms=24.2, by="gpu", slow=1)
json.dump([session(20, 210, 5, 1, game="Game A", marks=MARKS), PACED, session(18, 350, 20, 6), session(17, 210, 5, 0, 120)], open(D + "/sessions.json", "w"))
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
        ck("names the games", "Game A" in g.inner_text(".facts") and "Game B" in table() and "Game A" in table() and "25 min, Game B, 300 Mbit/s" in opts[0], (table(), opts))
        ck("says they differ", "These were different games" in g.inner_text("#body"))
        ck("notes the menu at the pause", g.locator("td small").all_inner_texts() == ["The SteamVR menu was open."], g.locator("td small").all_inner_texts())
        key = g.locator(".key").first.inner_text(); ck("marks on the chart", all(x in key for x in ("SteamVR menu open", "Game loading", "Game started or closed")) and g.locator(".chart svg title", has_text="SteamVR menu open for 15 s").count() == 1, key)
        ck("explains a restart", all("The headset restarted the stream at 6:40," in x for x in (g.inner_text("#body"), g.evaluate("report(st.session)"))))
        ck("leaves out pauses in the menu", all("don't affect the result" in x for x in (g.inner_text("#body"), g.evaluate("report(st.session)"))) and g.evaluate("st.session.felt") == 0, g.evaluate("st.session.felt"))
        ck("the report has the game", g.evaluate("report(st.session)").count("Game A") == 1 and "The SteamVR menu was open" in g.evaluate("report(st.session)"))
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
        rep = g.evaluate("report(st.session)"); ck("how the game did at each pause", g.locator("td small").all_inner_texts() == ["Game kept up, 8 ms at most", "Game slow: graphics card took 24 ms"] and "Game slow: graphics card took 24 ms" in rep, g.locator("td small").all_inner_texts())
        ck("sums up the frame times", all(x in " ".join(y.split()) for y in (g.inner_text("#body"), rep) for x in ("At 90 Hz, the game has 11 ms for each frame. It kept up at 1 of 2 pauses", "It was slow at the other. The game averaged 90 FPS, and 71 FPS over its slowest 1% of frames.", "one slow moment of its own, 31 ms at 5:02. That came from the game, not the Wi-Fi.")), rep)
        ck("average and 1% low", all(x in g.inner_text("dl.facts").replace("\n", " ") for x in ("Average FPS 90", "1% low 71 FPS")) and "Average FPS, 1% low Not known 90, 71" in " ".join(table().split()), table())
        ck("draws the frame times", g.locator("svg[aria-label^='How long the game']").count() == 1 and g.locator("svg title", has_text="usually 6 ms, 31 ms at most").count() == 1)
        # pointing at the charts, zooming in, and the times in the list
        g.locator(".plot").first.scroll_into_view_if_needed(); r = g.locator(".plot").first.bounding_box(); X = lambda t: r["x"] + r["width"] * (52 + 888 * t / 1500) / 940; Y = r["y"] + 30; tip = lambda: g.inner_text("#tip"); view = lambda: g.evaluate("view")
        g.mouse.move(X(160), Y); ck("details at a pause", all(x in tip() for x in ("90 ms pause at 2:40. Game slow: graphics card took 24 ms", "0.5% late or missing", "Game: usually 6 ms, 8 ms at most")), tip())
        ck("one line on every chart", g.evaluate("(()=>{const L=[...document.querySelectorAll('.plot .cur')].map(l=>l.getAttribute('visibility')+l.getAttribute('x1'));return L.length===2&&L[0]===L[1]&&L[0].startsWith('visible')})()"))
        g.mouse.move(X(504), Y); ck("details of a load", "Game loading" in tip(), tip())
        top = g.evaluate("scrollY"); g.mouse.move(X(300), Y); g.mouse.down(); g.mouse.move(X(450), Y); g.evaluate("key='';draw()"); g.mouse.move(X(600), Y); ck("shows what is chosen", tip().strip() == "4:59 to 10:00" or tip().strip() == "5:00 to 10:00", tip())
        g.mouse.up(); v = view(); ck("zooms in", v and abs(v[0] - 300) < 3 and abs(v[1] - 600) < 3 and "Showing" in g.inner_text("#zoom") and g.evaluate("scrollY") == top, v)
        g.keyboard.press("Escape"); ck("Escape shows all of it", view() is None and not g.is_visible("#tip"))
        g.keyboard.press("ArrowRight"); g.keyboard.press("Enter"); ck("zooms by keyboard", view() and g.evaluate("document.activeElement.id") == "plots", view())
        g.click("#whole"); ck("the button shows all of it", view() is None and g.evaluate("document.activeElement.id") == "plots")
        g.click("#when0"); ck("a time in the list", view() == [70, 130] and "90 ms pause at 1:40" in tip(), (view(), tip()))
        g.evaluate("window.scrollTo(0,0)"); g.mouse.move(5, 5); g.wait_for_timeout(2500); ck("stays zoomed in", view() == [70, 130])
        ck("kept for another session", "18 Dec" in table() and cls() == 2 and len(g.locator("#against option").all()) >= 2, table())
        g.select_option("#pick", index=2); g.wait_for_timeout(500); t = g.inner_text("#body"); ck("another session is shown whole", view() is None)
        ck("never a later one, and no list for just one", "Compared with the session before" in t and "17 Dec" in t and g.locator("#against").count() == 0, t[:300])
        g.select_option("#pick", index=3); g.wait_for_timeout(500); ck("the oldest has nothing to compare with", "Compared with" not in g.inner_text("#body"))
        g.select_option("#pick", index=0); g.wait_for_timeout(500); g.select_option("#against", index=0); ck("back to the one before", head() == "Compared with the session before" and "19 Dec" in table())
        side = "(()=>{const [a,b]=[...document.querySelector('.cols').children].map(e=>e.getBoundingClientRect());return b.left>=a.right&&document.documentElement.scrollWidth<=innerWidth})()"
        ck("one column", not g.evaluate(side))
        for w, h in ((1540, 1000), (2560, 1400), (3440, 1400)): g.set_viewport_size(dict(width=w, height=h)); g.wait_for_timeout(300); ck("side by side at %d" % w, g.evaluate(side))
        g.set_viewport_size(dict(width=420, height=800)); g.wait_for_timeout(300); ck("fits a narrow window", g.evaluate("document.documentElement.scrollWidth<=420"))
    # the bitrates of one game, and what the user says about a session
    app.kill(); app.wait()
    json.dump([session(12, 350, 5, 1, 900, game="Game A", res="3000x3000"), session(11, 210, 5, 1, 1500, game="Game A", res="2000x2000", feel="good"), session(10, 350, 5, 14, 1500, game="Game A"),
               session(9, 100, 5, 0, 300, game="Game A"), session(8, 500, 5, 0, 1500, game="Game B")], open(D + "/sessions.json", "w"))
    app = subprocess.Popen([H + "/app", "--no-window"], env=dict(os.environ, HOME=H, WCPC_TEST_LIST=H + "/list")); time.sleep(1.5)
    with sync_playwright() as pw:
        g = pw.chromium.launch().new_page(viewport=dict(width=1040, height=900), locale="en-GB", timezone_id="Europe/London")
        g.on("pageerror", lambda e: ck("no page errors", False, e)); g.goto("http://127.0.0.1:47814/"); g.wait_for_selector("#rates"); body = lambda: g.inner_text("#body")
        rows = g.locator("#rates tbody tr").all_inner_texts()
        ck("a row for each bitrate", [r.split("\t")[:2] for r in rows] == [["350 Mbit/s", "40 min"], ["210 Mbit/s", "25 min"], ["100 Mbit/s", "5 min"]], rows)
        ck("names the smoothest", "210 Mbit/s has been the smoothest so far." in body(), body()[-900:])
        ck("the resolution, and that it changed", "3000 \u00d7 3000" in g.inner_text(".facts") and "The resolution was different too." in body())
        g.click("#feel-bad"); g.wait_for_selector("#feel-bad[aria-pressed=true]"); ck("bad is kept, and changes nothing else", g.evaluate("st.session.feel+st.session.verdict") == "badsmooth" and g.evaluate("document.activeElement.id") == "feel-bad")
        g.click("#feel-good"); g.wait_for_selector("#feel-good[aria-pressed=true]"); ck("only one at a time", g.locator("[aria-pressed=true]").count() == 1)
        g.fill("#note", "moved the <b>adapter</b>"); g.wait_for_timeout(2500); ck("not lost while typing", g.input_value("#note") == "moved the <b>adapter</b>" and g.evaluate("document.activeElement.id") == "note")
        g.press("#note", "Enter"); g.wait_for_timeout(1000)    # wait_for_function needs eval, which the page doesn't allow
        ck("the note is in the list", g.locator("#pick option").first.inner_text().endswith("Game A (moved the <b>adapter</b>)") and g.locator("#body b", has_text="adapter").count() == 0, g.locator("#pick option").first.inner_text())
        rep = g.evaluate("report(st.session)"); ck("the report has how it felt, not the note", "Felt: good" in rep and "adapter" not in rep, rep)
        disk = json.load(open(D + "/sessions.json"))[0]; ck("both are saved", (disk["note"], disk["feel"]) == ("moved the <b>adapter</b>", "good"), disk.get("note"))
        g.click("#feel-good"); g.wait_for_selector("#feel-good[aria-pressed=false]"); g.reload(); g.wait_for_selector("#note"); ck("can be taken back", g.locator("[aria-pressed=true]").count() == 0 and g.input_value("#note").startswith("moved"))
        g.set_viewport_size(dict(width=420, height=800)); g.wait_for_timeout(300); ck("still fits a narrow window", g.evaluate("document.documentElement.scrollWidth<=420"))
finally:
    app.kill()
print("FAILED" if bad else "all good")
