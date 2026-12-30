# Wi-Fi Congestion VR

See the Wi-Fi around you, map it across your room in VR, and find out why your PC streaming stutters. A free, open-source app for the Steam Frame that runs on the headset itself, with no PC or Developer Mode needed.

![The app's window: what to fix, then a chart of the networks on each Wi-Fi band, with a colour strip showing how crowded each channel is](docs/window.png)

*All screenshots use made-up networks and streams.*

**[Install](#install)** · **[What it does](#what-it-does)** · **[Windows app](#windows-app)** · **[The VR menu](#the-vr-menu)** · **[Limits](#limits)** · **[Privacy](#privacy)** · **[Troubleshooting](#troubleshooting)**

## At a glance

| | |
| --- | --- |
| **See** | Every nearby network on 2.4, 5 and 6 GHz, with its channel, width and signal |
| **Fix** | Plain advice on what to change on your router and headset |
| **Map** | Your signal and latency across the room, with the best spot to play marked |
| **Compare** | Before and after you move your router or change its channel |
| **Stream** | A quick check before you play, and whether other networks share your PC adapter's channel |
| **Diagnose** | The most likely cause of each stutter while streaming from your PC, with an optional [Windows app](#windows-app) for the PC's side |

## Install

You need a Steam Frame with SteamOS 0.5 or newer. In desktop mode, open Konsole and run:

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/owca6666/wifi-congestion-vr/main/install-wifi-congestion-vr.sh)
```

Then open **Wi-Fi Congestion VR** from the application menu. It opens in a normal window. Only the room map uses VR.

The installer adds or updates Chromium (157 or newer) from Flathub if needed, installs the app into your home folder, and tries to add it to your Steam library. It doesn't use sudo.

**To update,** turn on the update check under **Settings** and press **Update now** when a new version is out, or close the app and run the same command again. The version you're running is shown under **Settings**.

**To remove it:**

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/owca6666/wifi-congestion-vr/main/install-wifi-congestion-vr.sh) --uninstall
```

This also takes it out of your Steam library. Steam shows the change after you restart the headset.

## What it does

### See the networks around you

**Networks** has a chart for each Wi-Fi band. Each network is a shape. Wider shapes use more channels, and taller ones are stronger. Your own router is green on every band. The strip underneath runs from blue (quiet) to red (crowded), and each band is rated Clear, Light, Busy or Crowded.

Point at any network for its channel, width and signal, plus how busy it is and how many devices it has, if its router reports them.

### Get plain advice

**What to fix**, at the top of the window, lists up to three things to change, most important first, such as moving your router to a quieter channel or switching the headset to 5 GHz.

It judges the last ten scans together, because a single scan can miss a weak network. If your channel is already clear, or another is only a little quieter, it leaves you where you are. If you change channel, give it a few minutes before you judge the new one.

### Map your room

Open **Room map** and press **Map my room**. You'll see your real room, with a menu in front of you. Walk around, and the floor colours in with your own Wi-Fi signal and latency at each spot. The app marks the best place to play. Stand still for about two seconds per spot for a good latency reading.

![Floor tiles coloured by signal strength, with the best spot marked](docs/room-map.png)

### Compare before and after

Press **Save map** before you leave VR. Saved maps also show in the window. To see what a change did, save a map, move your router or change its channel, then map the room again. **Compare** shows which spots got better or worse, and by how much. It keeps your five newest maps.

To compare with a map from an earlier session, stand where you stood when you saved it, facing the same way.

![Green floor tiles got better, red ones got worse](docs/compare.png)

### Check your PC streaming link

**PC link** shows whether other networks share the channels your headset uses to talk to its PC adapter, and compares the 6 GHz channels it could use instead. You make the change in the Frame's own settings (Settings > Remote Play > Wireless Streaming Adapter), and the app shows the steps.

Before you play, press **Check my setup** on the same page. It checks the signal, the channel and whether the headset is downloading something, then says **Ready** or names the one thing to fix.

### Find out why streaming stutters

Open **Stutters** and press **Start recording**, then stream from your PC and leave the app open in the background. When you come back, it lists each stutter with its most likely cause, the readings behind it and what to try. Point at the chart for details, or click a stutter to pick it.

**Don't want to press it each time?** Turn on **Record every PC stream** under **Settings**. The app then starts and stops a recording with each stream over the PC adapter, as long as it's open. It's off until you turn it on.

<img src="docs/stutter-cause.png" width="760" alt="Four stutters on a timeline and in a list. The first has its likely cause and the readings behind it">

| Cause it can find | What it points to |
| --- | --- |
| The headset was scanning for Wi-Fi | SteamOS doing its own background scan |
| The signal dropped | Where the adapter is, or something in the way |
| Other networks were using the channel | Neighbours, so try another PC channel |
| The headset was downloading something | Updates or downloads running on the headset |
| The headset's video decoder got stuck | A problem on the headset itself |
| The headset was hot or overloaded | Heat, or other apps running |
| A Wi-Fi hiccup | Brief interference |
| The PC sent less video | A loading screen, the game, or the PC holding back after a Wi-Fi hiccup. The Windows app can tell these apart |

Change one thing, record again and look at **Compared with** to see if it helped. **Save files** puts two files in Downloads: a report to read or post, and a recording for the [Windows app](#see-both-sides-together). Neither has network names, addresses or serial numbers. The recorder also warns you if video seems to be sent over the adapter and home Wi-Fi at the same time.

The app's own Wi-Fi scans wait while a PC stream or a recording is running, so it stays out of the way.

## Windows app

**Wi-Fi Congestion for PC** is an optional companion for the PC you stream from. The headset can see that the PC sent less video, but not why. This app shows whether each rough patch came from the Wi-Fi link, the game, the graphics card, video compression or the headset, and what to try.

![A 15-minute stream summed up as mostly smooth, with the game's name, one tip, and a chart of late frames coloured by cause that also marks the SteamVR menu and game loading. Below it is a chart of the game's frame times](docs/pc-overview.png)

### How to use it

1. Download `wifi-congestion-pc.zip` from the [latest release](https://github.com/owca6666/wifi-congestion-vr/releases/latest), unzip it and open `wifi-congestion-pc.exe`. There's nothing to install. Windows may warn about an unknown publisher, because the app isn't signed.
2. Leave its window open or minimised, and stream to your Steam Frame as usual. The first results appear about 15 seconds after the stream starts.
3. When you finish, read the summary at the top. If it says **Smooth. Nothing to fix.**, you're done. Otherwise, try the first tip.
4. Play the same game again for at least 5 minutes and check **Compared with the session before**.

Closing the window quits the app. It saves what it has recorded so far.

**Don't want to open it each time?** Turn on **Start with SteamVR** at the top of the app. It then records every stream by itself, without a window, and quits when SteamVR does. Open the app any time to see the results.

### What it shows

**Moments to look at** lists each rough patch and noticeable pause, with its main cause and how busy your PC was at the time. It also says if the SteamVR menu was open, or the game was starting, loading or closing. The chart marks those too. Point at any chart to see the details of that moment, or drag across it to zoom in. Click a time in the list to see it on the charts. If the headset restarts the stream, as it can when a game starts, the app says so and doesn't count it as a stutter. Pauses while the SteamVR menu was open are shown but don't affect the result, unless it was open for most of the stream, as when you only show your desktop. Taking the headset off freezes the picture too, so pauses as it goes into standby and wakes up don't count either. Nor do pauses while a level loads.

<img src="docs/pc-moments.png" width="760" alt="A table of rough moments. Some were caused by the Wi-Fi link, others by the graphics card at 99%. Notes say when the SteamVR menu was open or the game was loading, and whether the game kept up">

**The game's frame times** shows how long the game worked on each frame, and how long it had. For each pause, it says whether the game kept up or was slow, and whether the processor or the graphics card took the time. If the game kept up, the pause came after it, most likely on the Wi-Fi link. It also gives the average FPS and the 1% low, which is the FPS over the slowest 1% of frames. These are the game's own: its first 30 seconds, loading, menus and pauses in the stream aren't counted. None of this makes a result worse. It needs the app to be open while you play.

<img src="docs/pc-frames.png" width="760" alt="A chart of the game's frame times at 90 Hz. The game kept up at 6 of 7 pauses, and had 3 slow moments of its own">

**Compared with the session before** shows whether your change helped. To compare with an older session, such as one at another bitrate, pick it from the list there. The lists name the game, so you can compare like with like. If the resolution changed, it says so.

<img src="docs/pc-compare.png" width="760" alt="Late frames fell from about 1% to 0.1% after lowering the bitrate from 300 to 180 Mbit/s">

**Bitrates you've used** appears once you've played a game at two or more bitrates. It adds up late frames and pauses at each one, and names the smoothest if there's a clear winner. Each needs about 20 minutes of play first.

<img src="docs/pc-bitrates.png" width="760" alt="A game played for 30 minutes at each of two bitrates. 180 Mbit/s had fewer late frames and pauses than 300">

**How did it feel?** Press **Good** or **Bad**, and add a short note such as "moved the adapter". Both are kept with the session and never change its result.

### See both sides together

Record a stream in the headset app too, and you can put both on one timeline. The PC knows a pause came from the Wi-Fi link. The headset knows whether it was scanning, lost signal or shared the channel at that moment.

![Late frames on the PC above the headset's signal, channel use and scans, with three pauses lining up with scans](docs/pc-both.png)

1. Keep both apps open, and use the wireless adapter that came with the Steam Frame.
2. In the headset app, press **Start recording** under **Stutters**, or turn on **Record every PC stream** under **Settings**. Then stream as usual.
3. Stop streaming. A few seconds later, the headset's side appears in the Windows app by itself.

The app finds the right stream by its time, and lines up the two clocks if they differ. Nothing is copied while you stream. If the Windows app wasn't open, it picks up your last five recordings the next time both apps are.

**Streaming over home Wi-Fi without the adapter?** Copy it by hand: press **Save files** in the headset app, move the `stutter-recording` file from Downloads to your PC, and choose it with **Open a file**.

### What the causes mean

| Cause | What it means |
| --- | --- |
| Wi-Fi link | Frames sent late, sent again, or held back after a hiccup |
| Game ran late | The game didn't finish its picture in time |
| Graphics card | The graphics card was too busy |
| Compressing video | The PC was slow to pack the video |
| Headset | The headset was slow to unpack the video |
| Unclear | SteamVR gave no useful reason |

### Good to know

- It keeps your last 100 sessions. Pick an older one from the list at the top.
- **Copy report** gives a summary that's safe to post: it has no network addresses or serial numbers. **Open a file** also reads a `driver_vrlink.txt` from someone else.
- Its results come from SteamVR's own streaming log. It also notes how busy your processor, memory and graphics card are (NVIDIA cards only), and when the adapter loses the headset. While you stream, it also asks SteamVR how long each frame took. SteamVR's main log tells it which game was running. Only the game's name is kept, and it's in the report too. Your notes aren't.
- It needs no admin rights and sends nothing to the internet. It only talks to the headset, to fetch your recordings. The update check, at the top of the app, is off unless you turn it on, and only reads a version number from GitHub. The only setting it can change is **Start with SteamVR**, which is off until you turn it on. To remove the app, turn that off, quit it, then delete the `.exe` and the folder `%LOCALAPPDATA%\WifiCongestionPC`.

## The VR menu

The room map opens in VR, with this menu:

- **Move it:** hold the trigger on the **Hold to move** bar, or hold the grip button while pointing at the menu. The thumbstick brings it nearer or further. It remembers its place, and **Recentre** puts it back.
- **Small menu:** a wrist-sized version attached to your left controller. Move it with your right hand, the same way as the big one.
- **Room:** in the room view, dims, clears or hides your real room behind the networks. In the room map it can be clear or dimmed, and starts clear so you can see where you walk. If you started without the room view, **See my room** turns it on.
- **Scan now** and **Pause scans:** the app scans every 30 seconds unless you pause it.
- **Networks:** in VR, each network is a shape on a ring around you.
- **More:** hide network names before you share a screenshot, record every PC stream by itself, turn the update check on or off, or replay the guide.
- **Exit VR** goes back to the app's window. **Quit app** closes everything, and saves a recording if one is running.

## Limits

- The app shows problems and suggests changes. It doesn't change your router or headset settings for you.
- The headset can't tell where a signal comes from. A network's position shows its channel, not where the router is.
- Congestion scores are estimates from channel overlap, signal strength and reported load. "Airtime in use" is a real reading, but not every router reports it.
- Latency is the time to your router and back. It doesn't cover your internet connection or the direct link to a PC adapter. The headset's Wi-Fi power saving can add a few milliseconds.
- The stutter recorder works from the headset's side: its streaming log, plus signal, channel use and load. It gives the most likely cause, not proof. It can tell that the PC sent less video, but not why. The Windows app can.
- The Windows app groups SteamVR's own labels into causes. Valve doesn't document them, so the grouping is our best reading, and a SteamVR update could change the log.
- Frame times show what the game was doing at a pause. That's strong evidence, not proof. So far they've only been tried with Half-Life: Alyx and Beat Saber.
- Wi-Fi scans can interrupt streaming from a PC. The app's own scans wait while a stream or recording is running, or the room map is open. SteamOS also scans on its own, and the app can't stop that.

## Privacy

The scanner listens on `localhost` only. One thing can leave the headset: the Windows app can fetch stutter recordings over the headset's own link to its PC adapter. That's a private network, so your home Wi-Fi and the internet can't reach it. Recordings hold readings, times and causes, never network names or addresses. The latency test only contacts your own router. Saved maps, your recent recordings and your settings are stored on the headset, and uninstalling removes them. They don't contain network names. From the headset's streaming log, the recorder keeps only the time and type of each fault.

The update check is off unless you turn it on. It downloads one version number from GitHub when the app opens. **Update now** downloads the new version from there.

## Troubleshooting

- **No Map my room button:** check for SteamOS 0.5 or newer and Chromium 157 or newer.
- **No networks:** run `python3 ~/.local/share/wifi-congestion-vr/server.py --check` to see the error. It also shows whether the PC link, latency test and streaming log work.
- **Stutter causes look vague:** `--check` should say `Streaming log: found`. Without that log, the recorder has less to go on.
- **Anything else:** the log is `~/.local/share/wifi-congestion-vr/log.txt`. It doesn't list networks, but `--check` does, so remove names you'd rather not share. Then [open an issue](https://github.com/owca6666/wifi-congestion-vr/issues).

## Development

| Path | What it is |
| --- | --- |
| `src/server.py` | Scanner (`nmcli`, `iw` and `ping`) and local web server, Python standard library only |
| `src/index.html` | The VR scene, plain WebGL 2 and WebXR |
| `build.sh` | Packs `src/` into `install-wifi-congestion-vr.sh`. Run it after every change |
| `pc/` | The Windows app, in Go with only the standard library. `build-pc.sh` builds it, and `pc/res` draws its icon |
| `test/` | Simulated `nmcli`, `iw`, `ip`, `ping` and `flatpak`, a page test with a simulated headset, and a test of the stutter diagnosis |
| `.github/workflows/test.yml` | Runs all the tests on GitHub after each push |

Open `src/index.html` directly in a browser for a preview with example data.

## Licence

[MIT](LICENSE). This is an unofficial app, not affiliated with Valve.
