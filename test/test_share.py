"""The headset app hands a recording to the Windows app by itself. Needs Go.

Run from the repo root: PATH=$PWD/test/bin:$PATH python3 test/test_share.py
"""
import http.client, json, os, random, signal, subprocess, sys, tempfile, threading, time, urllib.request as u
H = tempfile.mkdtemp(); LOGS = H + "/.local/share/Steam/logs"; os.makedirs(LOGS)
sys.path.insert(0, "src"); import server
server.DATA = H + "/data"; u.install_opener(u.build_opener(u.ProxyHandler({}))); bad = 0
def ck(n, ok, i=""):
    global bad; bad += not ok; print("ok  " if ok else "FAIL", n, "" if ok else i, flush=True)
def until(f, s=12):
    t = time.time()
    while time.time() - t < s:
        try:
            if f(): return True
        except Exception: pass
        time.sleep(.2)
    return False
class Fake:
    recorder = None
    def pc_link(self): return {"iface": "wlanap"}
sc = Fake(); sc.recorder = rec = server.Recorder(sc); sh = server.Share(sc)
ck("reads the address", sh.address("wlanap") == "127.0.0.1/8", sh.address("wlanap"))
threading.Thread(target=sh.loop, daemon=True).start(); until(lambda: sh.srv)
def ask(path="/recordings", method="GET", **h):
    c = http.client.HTTPConnection("127.0.0.1", 47815, timeout=3); hd = {"Host": "127.0.0.1:47815", "X-Wifi-Congestion": "1"}; hd.update({k.replace("_", "-"): v for k, v in h.items()})
    c.putrequest(method, path, skip_host=True); [c.putheader(k, v) for k, v in hd.items() if v is not None]; c.endheaders(); r = c.getresponse(); return r.status, r.read()
ck("empty list", json.loads(ask()[1]) == {"app": "wifi-congestion-vr", "recordings": []})
ck("web pages refused", [ask(X_Wifi_Congestion=None)[0], ask(Origin="http://evil.com")[0], ask(Host="evil.com:47815")[0]] == [403] * 3)
ck("only hands out recordings", [ask(p)[0] for p in ("/", "/api/state", "/recording/1", "/recording/../server.py", "/recording/1;x")] == [404] * 5)
ck("takes no commands", ask(method="POST")[0] == 501 and ask("/api/quit", "POST")[0] == 501)

def rows(n): return [[i, 300 + random.randint(-5, 5), .3, -50, -48, 0, 20, 1900, 6, 30, 0] for i in range(1, n)]
env = dict(os.environ, HOME=H, WCPC_TEST_HEADSET="127.0.0.1:47815", WCPC_TEST_VR=H + "/vr")
subprocess.run(["go", "build", "-o", H + "/app", "."], cwd="pc", check=True)
def go(*a): p = subprocess.Popen([H + "/app", *(a or ("--no-window",))], env=env); time.sleep(1.3); return p
get = lambda i="": json.load(u.urlopen("http://127.0.0.1:47814/state?id=" + i, timeout=3))
f = open(LOGS + "/driver_vrlink.txt", "w")
def say(t, x): f.write(time.strftime("%a %b %d %Y %H:%M:%S", time.localtime(t)) + ".%03d [Info] - %s\n" % (t % 1 * 1000, x)); f.flush()
def frames(t): say(t, "[ProblemAttribution] 1350 frames, outcomes: NotDisplayed 2")
now = time.time(); say(now - 130, "vrserver 2.19.7 startup"); say(now - 120, "Connection active at 1"); [frames(now - 120 + 15 * k) for k in range(1, 9)]
rec.when, rec.on, rec.rows, rec.log = now - 125, True, rows(120), "file"   # the recorder is running on the headset
handed = []; real = rec.hand_over; rec.hand_over = lambda w: (handed.append(w), real(w))[1]
p = go(); say(time.time(), "Link BW: Est 200.0 Mbit/s (auto: 1)"); time.sleep(9)
ck("nothing copied during a stream", not handed and get()["streaming"] and not get()["session"].get("headset"), handed)
say(time.time(), "Connection inactive at 9")
ck("copied by itself when the stream ends", until(lambda: get()["session"]["headset"]["to"] > 100), get()["session"].get("headset"))
ck("connected", get()["linked"]); time.sleep(9); ck("copied once, not again and again", len(handed) == 1, handed)
rec.rows += [[i, 0, .3, -50, -48, 0, 20, 1900, 6, 30, 0] for i in range(120, 150)]; rec._keep_for_pc(); rec.on = False   # Stop pressed later
ck("finished version replaces it", until(lambda: len(handed) == 2 and rec.info()["sent"]), handed)
files = [x for x in os.listdir(H + "/.local/share/wifi-congestion-pc") if x.startswith("headset-")]; ck("one file for it", len(files) == 1, files)
time.sleep(6); ck("then quiet", len(handed) == 2, handed)
p.terminate(); p.wait(); p = go(); time.sleep(6); ck("remembered after a restart", len(handed) == 2 and get()["session"].get("headset"), handed); p.terminate(); p.wait()
# recorded while the PC app was closed, then opened
now = time.time(); say(now - 90, "Connection active at 1"); [frames(now - 90 + 15 * k) for k in range(1, 6)]; say(now - 5, "Connection inactive at 9")
rec.when, rec.rows = now - 95, rows(90); rec._keep_for_pc(); n = len(handed); p = go()
ck("picked up later", until(lambda: len(handed) == n + 1 and get()["session"].get("headset")), handed)
# SteamVR closes during a recording: a quiet copy takes the recording along as it leaves
p.terminate(); p.wait(); open(H + "/vr", "w").close(); now = time.time(); say(now - 70, "Connection active at 1"); [frames(now - 70 + 15 * k) for k in range(1, 5)]
rec.when, rec.rows, rec.on = now - 72, rows(72), True; p = go("--steamvr"); time.sleep(2); os.remove(H + "/vr")
ck("quiet copy leaves", until(lambda: p.poll() == 0, 20)); d = os.listdir(H + "/.local/share/wifi-congestion-pc"); ck("and took it along", "headset-%d.json" % int(rec.when) in d, d)
rec.on = False
for i in range(8): rec.when = 1.7e9 + i * 1000; rec.rows = rows(60); rec._keep_for_pc()
ck("keeps the last five", len(rec._pc_files()) == 5, rec._pc_files()); rec.rows = [[1, 0, 0, -50, -48, 0, 20, 1900, 6, 30, 0]]; rec.when = 1.75e9; rec._keep_for_pc(); ck("skips recordings without a stream", 1750000000 not in rec._pc_files())
os.environ["NOLINK"] = "1"; ck("stops listening when the adapter goes", until(lambda: sh.srv is None, 14))
try: ask(); ck("port closed", False)
except OSError: ck("port closed", True)
del os.environ["NOLINK"]; ck("comes back", until(lambda: ask()[0] == 200, 14))
print("FAILED" if bad else "all good")
