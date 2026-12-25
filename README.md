# Wi-Fi Congestion VR

See the Wi-Fi networks crowding the air around you, in VR on the Steam Frame. It runs on the headset itself, with no PC or Developer Mode.

![Networks shown as humps on a ring, with a control desk below](docs/spectrum.png)

*Screenshots use made-up networks.*

## Install

You need SteamOS 0.5 or newer. In desktop mode on the Frame, open Konsole and run:

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/owca6666/wifi-congestion-vr/main/install-wifi-congestion-vr.sh)
```

Then open **Wi-Fi Congestion VR** from the application menu and press **Enter VR**.

The installer adds or updates Chromium (157 or newer) from Flathub if needed, installs the app into your home folder, and tries to add it to your Steam library. It doesn't use sudo. Run the same command again to update. The version you are running is shown at the bottom right of the control desk.

To remove the app:

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/owca6666/wifi-congestion-vr/main/install-wifi-congestion-vr.sh) --uninstall
```

## What you see

- **Networks:** each network is a hump on a ring around you. Width is the channels it uses, height is signal strength. Your own network is green. The strip underneath runs from blue (quiet) to red (crowded).
- **Control desk:** your network's details, plus a quieter channel for each band if there is one. Point at a hump to see that network instead. To move the desk, hold the trigger on the **Hold to move** bar, or hold the grip button while pointing anywhere on it. The thumbstick brings it nearer or further. It remembers where you put it, and **Recentre** puts it back.
- **PC link:** a white frame marks the channels the headset uses to talk to its PC adapter, and the desk says whether another network shares them.
- **PC channel:** compares the 6 GHz channels the PC adapter could use and shows where to change it. The change is made in the Frame's own settings (Settings > Remote Play > Wireless Streaming Adapter), because SteamOS has no documented way for an app to do it.
- **Room map:** walk around, and floor tiles colour in with your own Wi-Fi signal or latency at each spot. Both are recorded in one walk, and **Show latency** or **Show signal** switches the view. Stand still for two seconds per spot for a good latency reading. **Enter VR and see my room** shows this over your real room, if the browser supports it.
- **Room brightness:** when you can see your room, the **Room** button switches between dimmed, clear and hidden. The room map always shows the room undimmed, so you can see where you walk.

![Floor tiles coloured by latency](docs/latency-map.png)

## Limits

- The headset can't tell where a signal comes from. A hump's position shows its channel, not where the router is.
- Congestion scores are estimates from channel overlap, signal strength and reported load. "Airtime in use" is a real reading, but not every router reports it.
- Latency is the time to your router and back. It doesn't cover your internet connection or the direct link to a PC adapter. The headset's Wi-Fi power saving can add a few milliseconds.
- Wi-Fi scans can interrupt streaming from a PC. The app scans every 30 seconds while open, so press **Pause scans** or close it when streaming. Scans wait by themselves while the room map is open.

## Privacy

The scanner listens on `localhost` only. Network names and readings stay on the headset, and nothing is saved or uploaded. The latency test only contacts your own router.

## Troubleshooting

- **No Enter VR button:** check for SteamOS 0.5 or newer and Chromium 157 or newer.
- **No networks:** run `python3 ~/.local/share/wifi-congestion-vr/server.py --check` to see the error. It also shows whether the PC link and latency test work.
- **Anything else:** the log is `~/.local/share/wifi-congestion-vr/log.txt`. It doesn't list networks, but `--check` does, so remove names you'd rather not share.

## Development

| Path | What it is |
| --- | --- |
| `src/server.py` | Scanner (`nmcli`, `iw` and `ping`) and local web server, Python standard library only |
| `src/index.html` | The VR scene, plain WebGL 2 and WebXR |
| `build.sh` | Packs `src/` into `install-wifi-congestion-vr.sh`. Run it after every change |
| `test/` | Simulated `nmcli`, `iw`, `ip`, `ping` and `flatpak`, and a page test with a simulated headset |

Open `src/index.html` directly in a browser for a preview with example data.

## Licence

[MIT](LICENSE)
