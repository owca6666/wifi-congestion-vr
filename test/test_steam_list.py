"""Runs the real installer against a made-up Steam list. Run: python3 test/test_steam_list.py"""
import glob, os, shutil, struct, subprocess, tempfile
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
H = tempfile.mkdtemp(); B = H + "/bin"; os.makedirs(B)
for f in glob.glob(ROOT + "/test/bin/*"):
    shutil.copy(f, B)
CFG = H + "/.local/share/Steam/userdata/123/config"; os.makedirs(CFG); os.makedirs(H + "/.steam"); os.symlink(H + "/.local/share/Steam", H + "/.steam/steam")
V = CFG + "/shortcuts.vdf"; APP = H + "/.local/share/wifi-congestion-vr"
def entry(i, name, exe, played=0, opts="", app=None):
    s = lambda k, v: b"\x01" + k.encode() + b"\0" + v.encode() + b"\0"
    n = lambda k, v: b"\x02" + k.encode() + b"\0" + struct.pack("<I", v)
    return b"\0" + str(i).encode() + b"\0" + n("appid", 0x80000808 + (i if app is None else app)) + s("AppName", name) + s("Exe", '"%s"' % exe) + s("StartDir", '"/x"') + s("icon", "") + s("LaunchOptions", opts) + n("IsHidden", 0) + n("LastPlayTime", played) + b"\0tags\0" + s("0", "fav") + b"\x08\x08"
def wrap(es): return b"\0shortcuts\0" + b"".join(es) + b"\x08\x08"
RUN = APP + "/run.sh"
other = lambda i, t=5: entry(i, "Zelda é", "/games/zelda", t); lookalike = lambda i: entry(i, "Wi-Fi Congestion VR", "/usr/bin/firefox")
open(B + "/steamos-add-to-steam", "w").write("#!/bin/bash\necho \"$1\" >> %s/added\n" % H); os.chmod(B + "/steamos-add-to-steam", 0o755)
def run(*a, **e):
    env = dict(os.environ, HOME=H, PATH=B + ":" + os.environ["PATH"], DISPLAY=":9", WCV_TERM="", **e); open(H + "/added", "a").close()
    before = len(open(H + "/added").readlines())
    r = subprocess.run(["bash", ROOT + "/install-wifi-congestion-vr.sh", *a], env=dict(env, WCV_TERM="1"), capture_output=True, text=True, stdin=subprocess.DEVNULL, timeout=120)
    return r.stdout + r.stderr, len(open(H + "/added").readlines()) - before
read = lambda: open(V, "rb").read()
def write(b): open(V, "wb").write(b)
bad = 0
def ck(n, ok, info=""):
    global bad; bad += not ok; print("ok  " if ok else "FAIL", n, "" if ok else info)
one = wrap([other(0), lookalike(1)]); write(one)
o, n = run(); ck("first install adds it once", n == 1 and read() == one, (n, o))
write(wrap([other(0), entry(1, "Wi-Fi Congestion VR", RUN, 9), lookalike(2)])); b = read()
o, n = run(); ck("update adds nothing and leaves the file alone", n == 0 and read() == b, (n, o))
write(wrap([entry(0, "Wi-Fi Congestion VR", RUN, 1), other(1), entry(2, "Wi-Fi Congestion VR", RUN, 9), lookalike(3), entry(4, "Wi-Fi Congestion VR", RUN, 3)])); b = read()
o, n = run(); want = wrap([entry(0, "Zelda é", "/games/zelda", 5, app=1), entry(1, "Wi-Fi Congestion VR", RUN, 9, app=2), entry(2, "Wi-Fi Congestion VR", "/usr/bin/firefox", app=3)])
ck("duplicates go, the one last used stays, others untouched", n == 0 and read() == want and "Removed 2 duplicate" in o, (n, o))
ck("a backup is kept", open(V + ".wcv-backup", "rb").read() == b)
write(one); o, n = run(); ck("taken out by hand: an update doesn't put it back", n == 0 and read() == one, (n, o))
write(wrap([entry(0, "Wi-Fi Congestion VR", RUN), other(1), lookalike(2)]))
o, n = run("--uninstall"); want = wrap([entry(0, "Zelda é", "/games/zelda", 5, app=1), entry(1, "Wi-Fi Congestion VR", "/usr/bin/firefox", app=2)])
ck("uninstall removes it, keeps the rest", read() == want and "Also removed" in o and not os.path.exists(APP), o)
write(one); o, n = run("--uninstall"); ck("nothing to remove, nothing said", read() == one and "library" not in o, o)
for name, junk in ("cut short", one[:-30]), ("unknown type", one.replace(b"\x01icon", b"\x05icon")), ("extra data", one + b"x"):
    junk = junk.replace(b"/games/zelda", RUN.encode()); write(junk); o, n = run("--uninstall"); ck("damaged list left alone: " + name, read() == junk and "couldn't be read" in o, o)
os.remove(V); o, n = run("--uninstall"); ck("no list at all", "Removed." in o and "couldn't" not in o, o)
shutil.rmtree(H); print("FAILED" if bad else "all good")
