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

- **Networks:** each network is a hump on a ring around you. Width is the channels it uses, height is signal strength. Your own network is green. The strip underneath runs from blue (quiet) to red (crowded). Point at a hump for its details.
- **What should I fix?** Plain advice for your router and headset, most important first.
- **Room map:** walk around, and floor tiles colour in with your own Wi-Fi signal and latency at each spot. The best spot to play is marked. Stand still for two seconds per spot for a good latency reading.
- **Before and after:** save a map, move your router or change its channel, map the room again and press **Compare** to see which spots got better or worse. To line up a map from an earlier session, stand where you stood when you saved it, facing the same way.
- **PC link:** checks whether other networks share the channels the headset uses to talk to its PC adapter, and compares the 6 GHz channels it could use. You make the change in the Frame's own settings (Settings > Remote Play > Wireless Streaming Adapter), because SteamOS has no documented way for an app to do it.
- **Stutter recorder:** press **Start recording**, stream from your PC and leave the app open in the background. Afterwards it lists every stutter with its most likely cause: a Wi-Fi scan by the headset, weak signal, other networks on the channel, a download on the headset, a stuck video decoder, an overloaded headset, video lost to interference, or the PC sending less. **See each one** shows the readings behind each answer and what to try.

![Before and after: floor tiles show how much each spot changed](docs/compare.png)

## The menu

- **Move it:** hold the trigger on the **Hold to move** bar, or hold the grip button while pointing at the menu. The thumbstick brings it nearer or further. **Recentre** puts it back.
- **Room:** switches your real room between dimmed, clear and hidden. If you started without the room view, **See my room** turns it on. The room map starts undimmed so you can see where you walk.
- **Smaller menu:** a wrist-sized version attached to your left controller. Move it with your right hand, the same way as the big one, and it stays where you put it on your hand.
- **More:** hide network names for screenshots, turn the update check on or off, or see the quick guide again.

![Floor tiles coloured by latency](docs/latency-map.png)

## Limits

- The headset can't tell where a signal comes from. A hump's position shows its channel, not where the router is.
- Congestion scores are estimates from channel overlap, signal strength and reported load. "Airtime in use" is a real reading, but not every router reports it.
- Latency is the time to your router and back. It doesn't cover your internet connection or the direct link to a PC adapter. The headset's Wi-Fi power saving can add a few milliseconds.
- The stutter recorder works from the headset's side: its streaming log, plus signal, channel use and load. It gives the most likely cause, not proof. It can tell that the PC sent less video, but not why.
- Wi-Fi scans can interrupt streaming from a PC. The app scans every 30 seconds while open, but waits by itself while a stream is running. SteamOS also scans on its own, and the app can't stop that. Scans wait by themselves while the room map is open or a recording is running.

## Privacy

The scanner listens on `localhost` only, and your Wi-Fi data never leaves the headset. The latency test only contacts your own router. Saved maps, your last recording and your settings are stored on the headset, and uninstalling removes them. They don't contain network names. From the headset's streaming log, the recorder keeps only the time and type of each fault.

The update check is off unless you turn it on. It downloads one version number from GitHub when the app opens.

## Troubleshooting

- **No Enter VR button:** check for SteamOS 0.5 or newer and Chromium 157 or newer.
- **No networks:** run `python3 ~/.local/share/wifi-congestion-vr/server.py --check` to see the error. It also shows whether the PC link, latency test and streaming log work.
- **Anything else:** the log is `~/.local/share/wifi-congestion-vr/log.txt`. It doesn't list networks, but `--check` does, so remove names you'd rather not share.

## Development

| Path | What it is |
| --- | --- |
| `src/server.py` | Scanner (`nmcli`, `iw` and `ping`) and local web server, Python standard library only |
| `src/index.html` | The VR scene, plain WebGL 2 and WebXR |
| `build.sh` | Packs `src/` into `install-wifi-congestion-vr.sh`. Run it after every change |
| `test/` | Simulated `nmcli`, `iw`, `ip`, `ping` and `flatpak`, a page test with a simulated headset, and a test of the stutter diagnosis |

Open `src/index.html` directly in a browser for a preview with example data.

## Licence

[MIT](LICENSE)
