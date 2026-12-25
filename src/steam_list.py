# Finds this app's entries in Steam's list of non-Steam games (shortcuts.vdf).
#   count: print how many   tidy: keep one   remove: keep none
# tidy and remove print how many they took out. Prints "?" if the list can't be read safely.
import glob, os, shutil, struct, sys

OURS = ("/.local/share/wifi-congestion-vr/run.sh", "/applications/wifi-congestion-vr.desktop")


def parse(b):
    """Steam's binary format: a type byte, a name, then the value. 8 ends a group."""
    pos = 0

    def text():
        nonlocal pos
        end = b.index(b"\0", pos)
        out, pos = b[pos:end], end + 1
        return out

    def group():
        nonlocal pos
        out = []
        while True:
            kind = b[pos]
            pos += 1
            if kind == 8:
                return out
            name = text()
            if kind == 0:
                value = group()
            elif kind == 1:
                value = text()
            elif kind in (2, 7):
                size = 4 if kind == 2 else 8
                value, pos = b[pos:pos + size], pos + size
            else:
                raise ValueError("unknown type")
            out.append((kind, name, value))
    out = group()
    if b[pos:]:
        raise ValueError("extra data")
    return out


def dump(items):
    out = b""
    for kind, name, value in items:
        out += bytes([kind]) + name + b"\0" + (dump(value) if kind == 0 else value + b"\0" if kind == 1 else value)
    return out + b"\x08"


def ours(entry):
    fields = {n.lower(): v for k, n, v in entry[2] if k == 1}
    return any(o.encode() in fields.get(f, b"") for f in (b"exe", b"shortcutpath", b"launchoptions") for o in OURS)


def played(entry):
    return max([struct.unpack("<I", v)[0] for k, n, v in entry[2] if k == 2 and n.lower() == b"lastplaytime"] or [0])


def main(job):
    paths = {os.path.realpath(p) for r in ("~/.local/share/Steam", "~/.steam/steam", "~/.steam/root")
             for p in glob.glob(os.path.expanduser(r + "/userdata/*/config/shortcuts.vdf"))}
    total, unsure = 0, False
    for path in sorted(paths):
        try:
            with open(path, "rb") as f:
                raw = f.read()
            if not raw:
                continue
            tree = parse(raw)
            # Only touch a file that this can write back exactly as it was.
            if dump(tree) != raw or len(tree) != 1 or tree[0][0] != 0 or any(e[0] != 0 for e in tree[0][2]):
                raise ValueError("unexpected layout")
            entries = tree[0][2]
            mine = [e for e in entries if ours(e)]
            if job == "count":
                total += len(mine)
                continue
            keep = max(mine, key=played) if mine and job == "tidy" else None
            left = [e for e in entries if not ours(e) or e is keep]
            if len(left) == len(entries):
                continue
            new = dump([(0, tree[0][1], [(0, str(i).encode(), e[2]) for i, e in enumerate(left)])])
            shutil.copy2(path, path + ".wcv-backup")
            tmp = path + ".wcv-tmp"
            with open(tmp, "wb") as f:
                f.write(new)
            shutil.copymode(path, tmp)
            os.replace(tmp, path)
            total += len(entries) - len(left)
        except (OSError, ValueError, IndexError):
            unsure = True
    print("?" if unsure and not total else total)


main(sys.argv[1])
