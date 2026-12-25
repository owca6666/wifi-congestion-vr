"""Quits the app in a real Chromium window. Needs playwright and a display.

Run from the repo root: xvfb-run -a python3 test/test_quit.py
"""
import glob, json, os, shutil, subprocess, sys, tempfile, time, urllib.request as u
from playwright.sync_api import sync_playwright
u.install_opener(u.build_opener(u.ProxyHandler({})))
ROOT = os.getcwd(); H = tempfile.mkdtemp(); B = H + "/bin"; shutil.copytree(ROOT + "/test/bin", B)
bad = 0
def ck(n, ok, i=""):
    global bad; bad += not ok; print("ok  " if ok else "FAIL", n, "" if ok else i, flush=True)
def up():
    try: return json.load(u.urlopen("http://127.0.0.1:47813/api/ping", timeout=1))
    except Exception: return None
def until(f, s):
    t = time.time()
    while time.time() - t < s:
        if f(): return time.time() - t
        time.sleep(.1)
def browsers(prof): return [p for p in glob.glob("/proc/[0-9]*/cmdline") if prof.encode() in (open(p, "rb").read() if os.path.exists(p) else b"")]
with sync_playwright() as pw:
    chrome = pw.chromium.executable_path
    open(B + "/flatpak", "w").write('#!/bin/bash\nshift 2\n"%s" --no-sandbox --enable-unsafe-swiftshader --ignore-gpu-blocklist --remote-debugging-port=9333 "$@" 2>/dev/null\n' % chrome)
    env = dict(os.environ, HOME=H, PATH=B + ":" + os.environ["PATH"])
    normal = subprocess.Popen([chrome, "--no-sandbox", "--no-first-run", "--user-data-dir=" + H + "/normal", "about:blank"], stderr=subprocess.DEVNULL)
    start = lambda: subprocess.Popen([sys.executable, ROOT + "/src/server.py"], env=env)
    def page():
        until(lambda: up(), 10)
        for _ in range(40):
            try:
                b = pw.chromium.connect_over_cdp("http://127.0.0.1:9333", timeout=2000); g = [p for c in b.contexts for p in c.pages if "47813" in p.url]
                if g: g[0].wait_for_function("loaded&&!demo", timeout=8000); return g[0]
            except Exception: pass
            time.sleep(.3)
    def press(g):
        try: g.evaluate("void act('quit')")
        except Exception: pass
    p = start(); g = page(); g.screenshot(path=H + "/a.png"); press(g)
    t = until(lambda: p.poll() is not None, 15); ck("quits by itself", t is not None and t < 3 and p.returncode == 0, (t, p.poll())); print("     took", t and round(t, 1))
    ck("window gone, port free", until(lambda: not browsers("wifi-congestion-vr"), 3) is not None and not up(), browsers("wifi-congestion-vr"))
    ck("normal Chromium untouched", normal.poll() is None)
    # the window won't close, with a recording running
    p = start(); g = page(); g.evaluate("window.close=()=>{};void act('recstart')"); time.sleep(5); press(g); time.sleep(.3)
    q = start()  # opened again straight away
    t = until(lambda: p.poll() is not None, 20); ck("stubborn window is closed", t is not None and p.returncode == 0, (t, p.poll())); print("     took", t and round(t, 1))
    g = page(); ck("opened again straight away works", g is not None and q.poll() is None, q.poll())
    r = json.load(u.urlopen("http://127.0.0.1:47813/api/rec")); ck("recording was saved", not r["on"] and (r.get("secs") or 0) >= 3, {k: r.get(k) for k in ("on", "secs", "when")})
    # closing the window the usual way still works
    g.close(); t = until(lambda: q.poll() is not None, 100); ck("closing the window still quits", t is not None, q.poll()); print("     took", t and round(t, 1))
    ck("normal Chromium still untouched", normal.poll() is None); normal.terminate()
print("FAILED" if bad else "all good")
