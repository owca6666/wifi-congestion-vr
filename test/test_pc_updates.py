"""The Windows app's update check, against a stand-in for GitHub. Needs playwright and Go.

Run from the repo root: python3 test/test_pc_updates.py [picture]
"""
import http.server, json, os, subprocess, sys, tempfile, threading, time
from playwright.sync_api import sync_playwright
H = tempfile.mkdtemp(); hits = []; site = {"tag": "v9.9", "ver": "1.99\n", "code": 200}; bad = 0
def ck(n, ok, i=""):
    global bad; bad += not ok; print("ok  " if ok else "FAIL", n, "" if ok else i, flush=True)
class G(http.server.BaseHTTPRequestHandler):
    def log_message(s, *a): pass
    def do_GET(s):
        hits.append((s.path, dict(s.headers))); P = "/owca6666/wifi-congestion-vr"
        if s.path == P + "/releases/latest": s.send_response(302); s.send_header("Location", "https://github.com%s/releases/tag/%s" % (P, site["tag"])); s.end_headers()
        elif s.path == "%s/%s/PC_VERSION" % (P, site["tag"]): s.send_response(site["code"]); s.end_headers(); s.wfile.write(site["ver"].encode())
        else: s.send_response(500); s.end_headers()
srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), G); threading.Thread(target=srv.serve_forever, daemon=True).start()
subprocess.run(["go", "build", "-o", H + "/app", "."], cwd="pc", check=True)
env = dict(os.environ, HOME=H, WCPC_TEST_SITE="http://127.0.0.1:%d" % srv.server_port)
def go(): p = subprocess.Popen([H + "/app", "--no-window"], env=env); time.sleep(1.2); return p
with sync_playwright() as pw:
    b = pw.chromium.launch()
    def page():
        g = b.new_page(viewport=dict(width=1040, height=760)); g.on("pageerror", lambda e: ck("no page errors", False, e)); g.goto("http://127.0.0.1:47814/"); g.wait_for_selector("#updbtn", state="visible"); g.wait_for_timeout(2300); return g
    now = open("pc/main.go").read().split('version = "')[1].split('"')[0]
    p = go(); g = page(); T = lambda: g.inner_text("#upd"); time.sleep(1)
    ck("off, and nothing asked", not hits and "check is off" in T() and "You have version " + now in T(), (hits, T()))
    g.click("#updbtn"); g.wait_for_timeout(800); ck("finds a newer one", "Version 1.99 is out" in T() and g.inner_text("#news") == "Version 1.99 is out" and g.is_visible("#updget"), T())
    ck("asks for two pages, says nothing", len(hits) == 2 and not any(k.lower() in ("cookie", "referer", "authorization") for _, h in hits for k in h), hits)
    if len(sys.argv) > 1: g.screenshot(path=sys.argv[1], full_page=True)
    g.reload(); g.wait_for_timeout(2500); ck("not again the same day", len(hits) == 2, len(hits))
    p.kill(); p.wait(); g.close(); site["ver"] = now; p = go(); time.sleep(1); ck("not without a window", len(hits) == 2)
    g = page(); ck("stays on, newest", len(hits) == 4 and "newest one" in T() and not g.is_visible("#news"), T())
    def again(**k): site.update(dict(tag="v9.9", ver=now, code=200)); site.update(k); g.click("#updbtn"); g.wait_for_timeout(500); g.click("#updbtn"); g.wait_for_timeout(800); return T()
    ck("release from before the check", "newest one" in again(code=404)); ck("nonsense version", "Couldn't reach" in again(ver="<script>")); ck("odd tag", "Couldn't reach" in again(tag="../../x"))
    ck("server trouble", "Couldn't reach" in again(code=500)); ck("older one", "newest one" in again(ver="1.0"))
    g.click("#updbtn"); g.wait_for_timeout(400); n = len(hits); p.kill(); p.wait(); g.close(); p = go(); g = page(); ck("off stays off", len(hits) == n and "check is off" in T()); p.kill()
print("FAILED" if bad else "all good")
