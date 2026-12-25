#!/bin/bash
# Packs src/ into one installer file.
set -e; cd "$(dirname "$0")"; 
O=install-wifi-congestion-vr.sh
sed -n 's/^VERSION = "\(.*\)"/\1/p' src/server.py > VERSION  # read by the update check
cat > $O <<'H'
#!/bin/bash
# Wi-Fi Congestion VR installer for Steam Frame (SteamOS 0.5 or newer).
#   Install or update:  bash install-wifi-congestion-vr.sh
#   Remove:             bash install-wifi-congestion-vr.sh --uninstall
# Installs into your home folder only. Never asks for a password or uses sudo.
set -u
APP=wifi-congestion-vr
DIR="$HOME/.local/share/$APP"
DESKTOP="$HOME/.local/share/applications/$APP.desktop"
CHROMIUM=org.chromium.Chromium

# Double-clicked without a terminal: open one so the progress is visible.
# WCV_UPDATE is set by the Update now button: replace the files and nothing else.
if [ ! -t 1 ] && [ -z "${WCV_TERM:-}${WCV_UPDATE:-}" ] && [ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ] && command -v konsole >/dev/null; then
  WCV_TERM=1 exec konsole -e bash "$(readlink -f "$0")" "$@"
fi
finish() { [ -n "${WCV_TERM:-}" ] && read -rp "Press Enter to close." _; exit "$1"; }
say() { printf '\n%s\n' "$*"; }
fail() { printf '\nNot installed: %s\n' "$*" >&2; finish 1; }

[ "$(id -u)" != 0 ] || fail "run this as your normal user, without sudo."

steam_list() { python3 - "$1" 2>/dev/null <<'__WCV_END__'
H
cat src/steam_list.py >> $O
cat >> $O <<'H'
__WCV_END__
}
STEAM_RESTART="Restart the headset to see the change in Steam. If an old entry is still there, select it in Steam, then Manage > Remove non-Steam game."

if [ "${1:-}" = "--uninstall" ]; then
  rm -rf "$DIR" "$DESKTOP" "$HOME/.var/app/$CHROMIUM/config/$APP"
  say "Removed. Chromium was left installed."
  case "$(steam_list remove)" in
    0) ;;
    [1-9]*) echo "Also removed from your Steam library. $STEAM_RESTART" ;;
    *) echo "Steam's list couldn't be read. If the app is in your Steam library, select it there, then Manage > Remove non-Steam game." ;;
  esac
  finish 0
fi

for tool in python3 flatpak nmcli; do
  command -v $tool >/dev/null || fail "$tool is missing. This needs to run on the Steam Frame itself, in desktop mode."
done

OS=$(. /etc/os-release 2>/dev/null; echo "${ID:-} ${VERSION_ID:-}")
case "$OS" in
  "steamos 0."[0-4]|"steamos 0."[0-4].*) say "Warning: this headset runs SteamOS ${OS#* }. VR in the browser needs 0.5 or newer, so update in Settings > System." ;;
esac

if [ -z "${WCV_UPDATE:-}" ]; then
major() { flatpak info $CHROMIUM 2>/dev/null | sed -n 's/^ *Version: *\([0-9]*\).*/\1/p' | head -1; }
V=$(major)
if [ -z "$V" ]; then
  say "Installing Chromium from Flathub (a large download)..."
  flatpak install -y --noninteractive flathub $CHROMIUM || {
    flatpak remote-add --user --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo &&
    flatpak install --user -y --noninteractive flathub $CHROMIUM
  } || fail "Chromium could not be installed. Use the Install Chromium shortcut in the headset's + menu, then run this again."
  V=$(major)
elif [ "$V" -lt 157 ]; then
  say "Updating Chromium (you have $V, VR needs 157)..."
  flatpak update -y --noninteractive $CHROMIUM
  V=$(major)
fi
if [ "${V:-0}" -lt 157 ]; then
  say "Warning: Chromium is version ${V:-unknown}. VR needs 157 or newer, so update it in Discover."
fi

OLD=$(sed -n 's/^VERSION = "\(.*\)"/\1/p' "$DIR/server.py" 2>/dev/null)
fi

mkdir -p "$DIR" "$(dirname "$DESKTOP")" || fail "can't write to $DIR."
H
for f in server.py index.html; do printf "cat > \"\$DIR/$f\" <<'__WCV_END__' || fail \"can't write to \$DIR.\"\n" >> $O; cat src/$f >> $O; echo __WCV_END__ >> $O; done
cat >> $O <<'H'
cat > "$DIR/icon.svg" <<'__WCV_END__'
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 256 256"><rect width="256" height="256" rx="48" fill="#0b111a"/><path d="M28 176C52 176 48 116 76 116h28c28 0 24 60 48 60z" fill="#8fb4d9" fill-opacity=".5" stroke="#8fb4d9" stroke-width="8"/><path d="M84 176c28 0 24-116 56-116h28c32 0 28 116 56 116z" fill="#5ef0c0" fill-opacity=".5" stroke="#5ef0c0" stroke-width="8"/><path d="M28 200h64" stroke="#4d8fc4" stroke-width="18"/><path d="M92 200h64" stroke="#ec4b4f" stroke-width="18"/><path d="M156 200h72" stroke="#f2b233" stroke-width="18"/></svg>
__WCV_END__
cat > "$DIR/run.sh" <<'__WCV_END__'
#!/bin/bash
cd "$(dirname "$(readlink -f "$0")")" || exit 1
unset LD_PRELOAD LD_LIBRARY_PATH PYTHONHOME PYTHONPATH
exec python3 server.py "$@" > log.txt 2>&1
__WCV_END__
chmod +x "$DIR/run.sh"
cat > "$DESKTOP" <<__WCV_END__
[Desktop Entry]
Type=Application
Name=Wi-Fi Congestion VR
Comment=See the Wi-Fi networks crowding the air around you
Exec="$DIR/run.sh"
Icon=$DIR/icon.svg
Terminal=false
Categories=Utility;Network;
__WCV_END__
chmod +x "$DESKTOP"

if [ -n "${WCV_UPDATE:-}" ]; then echo "Updated to $(python3 "$DIR/server.py" --version)"; finish 0; fi

say "Checking the Wi-Fi scanner (up to 45 seconds)..."
if ! python3 "$DIR/server.py" --check; then
  say "The app is installed, but this first scan failed. The message above says why."
fi

# Add it to Steam only the first time. Steam would happily list it again on every update.
ADDED=""; TIDIED=$(steam_list tidy); IN_STEAM=$(steam_list count)
case "$IN_STEAM" in
  [1-9]*) ADDED=1 ;;
  *) if [ -z "$OLD" ] && command -v steamos-add-to-steam >/dev/null && [ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ]; then
       steamos-add-to-steam "$DESKTOP" >/dev/null 2>&1 && ADDED=1
     fi ;;
esac
NEW=$(python3 "$DIR/server.py" --version)
if [ -n "$OLD" ] && [ "$OLD" != "$NEW" ]; then say "Updated from version $OLD to $NEW. If the app was open, close it first."; else say "Version $NEW."; fi
say "Installed. Open \"Wi-Fi Congestion VR\" from the desktop's application menu, then press Enter VR."
if [ -n "$ADDED" ]; then
  echo "It should also appear in your Steam library, under Non-Steam."
else
  echo "To have it in your Steam library: in Steam, choose Games > Add a Non-Steam Game and tick it."
fi
case "$TIDIED" in
  1) say "Removed a duplicate entry from your Steam library. $STEAM_RESTART" ;;
  [1-9]*) say "Removed $TIDIED duplicate entries from your Steam library. $STEAM_RESTART" ;;
esac
finish 0
H
chmod +x $O
