<p align="center">
  <img src="docs/images/banner.svg" alt="MultiCast: play your Mac's audio on several Bluetooth devices at once" width="100%">
</p>

<p align="center">
  <a href="https://github.com/chiragpc2004/Multicast/actions/workflows/ci.yml"><img alt="CI" src="https://github.com/chiragpc2004/Multicast/actions/workflows/ci.yml/badge.svg"></a>
  <img alt="macOS 14+" src="https://img.shields.io/badge/macOS-14%2B-111?logo=apple&logoColor=white">
  <img alt="Swift 5.9" src="https://img.shields.io/badge/Swift-5.9-F05138?logo=swift&logoColor=white">
  <img alt="Apple Silicon and Intel" src="https://img.shields.io/badge/Apple%20Silicon%20%2B%20Intel-universal-5b5bd6">
  <a href="LICENSE"><img alt="MIT License" src="https://img.shields.io/badge/license-MIT-2ea44f"></a>
</p>

<p align="center">
  <a href="#-quick-start">Quick start</a> •
  <a href="#-user-guide">User guide</a> •
  <a href="#-troubleshooting">Troubleshooting</a> •
  <a href="#-how-it-stays-in-sync">How it works</a> •
  <a href="#-building-from-source">Build from source</a>
</p>

---

**MultiCast** is a small menu-bar app that plays everything your Mac plays, including music, films, calls and games, on **two or more audio devices at the same time**. Use it for a party across two rooms, two people watching a film on separate headphones, or a speaker plus earbuds. Every device gets its own volume and delay, and MultiCast keeps them in sync for as long as you listen.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/ui-panel-dark.png">
    <img src="docs/images/ui-panel-light.png" alt="The MultiCast panel playing on two Bluetooth devices, each with its own volume and delay" width="460">
  </picture>
</p>
<p align="center"><sub>Interface illustrations are drawn from the app's layout; device names are examples.</sub></p>

## Why MultiCast?

macOS can already combine outputs with a *Multi-Output Device* in Audio MIDI Setup. It's fiddly to set up, it has no per-device delay, and Bluetooth devices slowly drift out of sync. MultiCast takes care of all of that:

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/how-it-works-dark.svg">
  <img alt="Your Mac's audio goes into MultiCast, which sends a separately delayed, volume-adjusted and drift-corrected copy to each device" src="docs/images/how-it-works-light.svg" width="100%">
</picture>

## ✨ Features

| | Feature | What it means for you |
|---|---|---|
| 🎧 | **Any number of outputs** | Tick two, three or more devices: Bluetooth headphones, speakers, AirPods, USB or built-in. |
| 🔊 | **Per-device volume** | Turn the kitchen down without touching the living room. |
| ⏱️ | **Per-device delay (±200 ms)** | Line up speakers that sound slightly out of step. Remembered for each device. |
| 🎯 | **Automatic drift correction** | Every device has its own clock; MultiCast measures each one and keeps them together, inaudibly. |
| 🔇 | **Nothing plays twice** | System audio is silenced at the source and comes *only* from the devices you pick. |
| 🔁 | **Auto-reconnect** | If a speaker drops out, you're told; when it's back, it rejoins by itself. |
| ⭐ | **Presets** | Save "Living room + Kitchen" once and switch with one click. |
| 🛟 | **Crash-safe** | Your normal output comes back on Stop, on quit, and even after a crash. |
| 🌙 | **Sleep-aware** | Pauses when the Mac sleeps and resumes when it wakes. |

## 📋 Requirements

- A Mac running **macOS 14 Sonoma or later**. **macOS 14.2+** is recommended, because that's when Apple added the system-audio tap MultiCast uses by default.
- Apple Silicon or Intel.
- To build it: **Xcode 15 or later** (free on the Mac App Store).
- Two or more audio devices, already paired in System Settings.

## 🚀 Quick start

> MultiCast is distributed as source for now. Building it takes about two minutes. Pre-built downloads will appear under [Releases](https://github.com/chiragpc2004/Multicast/releases).

**1. Get the code and build it**

```bash
git clone https://github.com/chiragpc2004/Multicast.git
cd Multicast
make run          # generates the Xcode project, builds, and launches MultiCast
```

<details>
<summary><b>"xcodebuild requires Xcode" error?</b></summary>

Your Mac is using the Command Line Tools instead of Xcode. Install Xcode, then run:

```bash
sudo xcode-select -s /Applications/Xcode.app/Contents/Developer
sudo xcodebuild -license accept
```
</details>

**2. Find MultiCast in the menu bar.** It has no Dock icon. Look for the speaker icon near the clock and click it.

**3. Allow system-audio capture.** The first time, a short setup checklist appears. Click **Allow…** and approve the macOS prompt. That is how MultiCast receives the sound it sends to your devices; nothing is recorded or stored.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/ui-onboarding-dark.png">
    <img src="docs/images/ui-onboarding-light.png" alt="The first-run setup checklist" width="460">
  </picture>
</p>

**4. Connect your devices** in **System Settings › Bluetooth**. The **Bluetooth…** link in the panel opens it for you.

**5. Tick two or more devices and press ▶ Play.** All system audio now comes from the devices you ticked. 🎉

## 📖 User guide

### The panel at a glance

Each device row shows:

| Element | What it does |
|---|---|
| ☑️ **Checkbox** | Include this device. You can tick or untick it while playing. |
| 🔊 **Volume slider** | This device's volume, 0–100 %. |
| ⏱️ **Delay slider** | Delays this device by up to ±200 ms. **Positive means it plays later.** Double-click the value to reset it. |
| **Status dot** | 🟢 playing · ⚪ starting · 🟠 disconnected / retrying · 🔴 failed |
| **Detail line** | Reported latency, live buffer and clock drift, for the curious. |

### Lining up your speakers

Bluetooth devices add their own delay (often 100–300 ms), and it differs between brands. To line them up:

1. Switch on **Test tone** and press **Play**. MultiCast beeps once a second, alternating left and right.
2. Listen to both devices. Find the one that beeps **first**.
3. Drag *that* device's **delay** slider to the right, a few milliseconds at a time, until the beeps sound like a single beep.
4. Switch **Test tone** off. The setting is saved for that device, so you only do this once.

> 💡 **Tip:** stand roughly halfway between the two speakers while you adjust. Sound travels about 3 ms per metre, so a speaker 3 m further away also needs about 9 ms less delay.

### Presets

**Presets › Save Current Selection…** stores the ticked devices along with their volumes and delays. Pick a preset later to switch to it, even while playing. Delete presets from **Presets › Delete**.

### Stopping

Press **■ Stop**. MultiCast releases the devices and your Mac's sound goes back to exactly how it was.

### Menu-bar icon

| Icon | Meaning |
|---|---|
| 🔈 | Idle |
| 🔊 **2** | Playing on 2 devices |
| ⚠️ | Playing, but a device needs attention (see the message in the panel) |

### Settings

Open from the panel's **Settings…** link.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/ui-settings-dark.png">
    <img src="docs/images/ui-settings-light.png" alt="MultiCast Settings window, Audio tab" width="560">
  </picture>
</p>

| Setting | Default | When to change it |
|---|---|---|
| **Capture method** | Automatic | Leave it on Automatic. *Core Audio tap* is the best (macOS 14.2+). *ScreenCaptureKit* works on 14.0–14.1. *System Multi-Output* is the most compatible fallback. |
| **Sample rate** | 48 kHz | Only affects ScreenCaptureKit and the test tone. |
| **Device buffer size** | 512 frames | Raise it if you hear crackles on an older Mac. |
| **Base latency** | 40 ms | Raise it if you hear dropouts. Lower it for less delay overall. |
| **Clock drift correction** | On | Leave it on. Off is for testing only; devices will slowly separate. |
| **Compensate latency reported by macOS** | On | Uses each device's reported latency as a starting point for alignment. |
| **Launch at login** | Off | Start MultiCast automatically. |
| **Restore previous output on quit** | On | Puts your old output back when MultiCast quits. |

## 🩺 Troubleshooting

| Problem | Fix |
|---|---|
| **No sound at all** | Open **System Settings › Privacy & Security › Screen & System Audio Recording** and make sure **MultiCast** is switched on. If you rebuilt the app, macOS may have reset this permission. |
| **"macOS disconnected …" message** | The Bluetooth link dropped. Reconnect the device in System Settings › Bluetooth; MultiCast picks it up automatically. |
| **A device keeps dropping out** | Many Macs handle 2–3 Bluetooth audio devices comfortably. Move closer, switch off Bluetooth devices you aren't using, and avoid heavy Wi-Fi transfers, which share the same radio. |
| **One device is slightly early or late** | Use that device's **delay** slider; see [Lining up your speakers](#lining-up-your-speakers). |
| **Headphones suddenly sound like a phone call** | An app opened the headset's microphone, which switches it into hands-free mode. Close that app (Zoom, FaceTime…) or pick a different microphone in System Settings › Sound. |
| **Volume keys don't change the level** | In the default mode, use MultiCast's master slider instead. Your keyboard controls the Mac's default output, which MultiCast has taken over. |
| **macOS keeps asking for permission after each build** | Build with your Apple developer team so the app's signature stays the same: `make run DEVELOPMENT_TEAM=YOURTEAMID`. |
| **Something else** | Run `log stream --predicate 'subsystem == "app.multicast.MultiCast"' --level info` in Terminal, reproduce the problem, and [open an issue](https://github.com/chiragpc2004/Multicast/issues/new/choose) with the output. |

## 🎯 How it stays in sync

Every audio device has its own clock crystal, and no two run at exactly the same speed. A difference of just 0.01 % (100 parts per million) moves two speakers **6 ms further apart every minute**. That's audible within a couple of minutes, and an echo within ten.

MultiCast measures how fast each device is really playing and nudges its playback speed by a few millionths to match. The adjustment is far too small to hear as a change in pitch.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/chart-sync-gap-dark.png">
  <img alt="Without correction the two devices drift 114 ms apart in under 8 minutes; with MultiCast the gap stays at zero" src="docs/images/chart-sync-gap-light.png" width="100%">
</picture>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/chart-drift-lock-dark.png">
  <img alt="MultiCast finds each device's true clock difference (−70 ppm and +180 ppm) within about a minute" src="docs/images/chart-drift-lock-light.png" width="100%">
</picture>

<sub>Both charts come from the project's own test harness (`make core-test`). It simulates two devices with drifting clocks, a 48 kHz device at +100 ppm and a 44.1 kHz device at −150 ppm, for 20 minutes. Regenerate them with `docs/scripts/make_charts.py`.</sub>

For the engineering details, see **[ARCHITECTURE.md](ARCHITECTURE.md)**: the real-time engine, the drift controller, latency alignment and failure handling.

## ⚠️ Known limitations

<details>
<summary><b>Bluetooth latency can only be partly compensated</b></summary>

Bluetooth headphones add roughly 100–300 ms of delay, and the figure macOS reports is often off by tens of milliseconds. MultiCast uses the reported value as a starting point; the delay slider covers the rest. You set it once per device.
</details>

<details>
<summary><b>The Bluetooth codec is chosen by macOS</b></summary>

AAC, SBC and LE Audio codecs have different delays, and macOS may switch codec when another device connects. If alignment changes after reconnecting, adjust the delay slider again.
</details>

<details>
<summary><b>How many Bluetooth devices at once?</b></summary>

There's no documented limit. Apple Silicon Macs generally handle 2–3 simultaneous Bluetooth audio streams well; beyond that, or with a busy 2.4 GHz radio, macOS may drop or refuse a stream. MultiCast always tells you when that happens and retries. It never quietly carries on with fewer devices.
</details>

<details>
<summary><b>ScreenCaptureKit and Multi-Output modes</b></summary>

- **ScreenCaptureKit** (macOS 14.0–14.1) can't silence the Mac's own output. One device is played directly by macOS, the others follow about 40 ms later, and that device's delay slider is disabled.
- **System Multi-Output** lets macOS do the mixing. Delays are fixed per device (changing one briefly rebuilds the device), and volume uses each device's own hardware volume.
</details>

<details>
<summary><b>Things macOS doesn't allow any app to do</b></summary>

- **Appear in the Sound menu as an output** without installing a system audio driver. MultiCast gets the same effect without one.
- **Pair or connect Bluetooth devices for you.** That stays in System Settings.
- **Guarantee sample-perfect sync inside wireless earbuds.** Each headset buffers internally, beyond what any Mac app can see. MultiCast keeps *its own* timing exact to microseconds.
- **Measure acoustic delay automatically** without a microphone listening to each speaker. This is on the roadmap.
- **Report battery levels for every device.** MultiCast shows them where macOS makes them available, such as AirPods, Beats and many headsets.
</details>

## 🔒 Privacy & permissions

MultiCast works entirely on your Mac. It doesn't record, store or send audio anywhere, and it makes no network connections.

| Permission | Why |
|---|---|
| **System Audio Recording** | To receive the sound your Mac plays, so it can pass it on to your devices. |
| **Screen Recording** *(only for the ScreenCaptureKit method)* | macOS requires it for ScreenCaptureKit audio. Nothing on screen is captured. |

## 🛠️ Building from source

```bash
make core-test      # real-time engine unit tests + 20-minute two-clock simulation (no Xcode needed)
make core-sanitize  # the same under AddressSanitizer, UBSan and ThreadSanitizer
make project        # generate MultiCast.xcodeproj (installs XcodeGen via Homebrew if needed)
make build          # Release build, universal (arm64 + x86_64)
make test           # XCTest suite
make run            # Debug build and launch
```

The Xcode project is generated from [`project.yml`](project.yml) with [XcodeGen](https://github.com/yonaskolb/XcodeGen), so it is never out of date and never causes merge conflicts.

<details>
<summary><b>Project structure</b></summary>

```
MultiCast/
├── App/             AppModel (orchestration) · MultiCastApp (menu-bar scene)
├── Audio/           device discovery · engine · per-device outputs · sync & alignment
├── Capture/         Core Audio tap · ScreenCaptureKit · test tone (one protocol)
├── Core/            real-time C engine: ring buffers, resampler, drift controller
├── Support/         settings · presets · crash recovery · battery · logging
├── UI/              panel · device rows · onboarding · settings window
└── Resources/       Info.plist · entitlements · app icon
Tests/
├── Core/            C unit tests + two-clock simulation harness
└── MultiCastTests/  XCTest suite
docs/                images and the scripts that generate them
```
</details>

## 🗺️ Roadmap

- [ ] Signed and notarised downloads on the Releases page
- [ ] Automatic delay calibration using the Mac's microphone
- [ ] Per-app routing (e.g. music to the speakers, a call to the headphones)
- [ ] Optional virtual audio driver, so MultiCast appears in the Sound menu

## 🤝 Contributing

Bug reports and pull requests are welcome. Please use the [issue templates](https://github.com/chiragpc2004/Multicast/issues/new/choose), and run `make core-test` before opening a PR.

## 📄 License

MultiCast is released under the [MIT License](LICENSE).

<p align="center">
  Made by <a href="https://github.com/chiragpc2004"><b>Chirag P C</b></a>
</p>
