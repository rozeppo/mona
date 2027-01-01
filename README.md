<div align="center">

<img src="assets/icon_1024.png" width="148" alt="Mona">

<a href="README.md"><img src="https://img.shields.io/badge/English-e6c987?style=for-the-badge" alt="English"></a> <a href="README.ru.md"><img src="https://img.shields.io/badge/%D0%A0%D1%83%D1%81%D1%81%D0%BA%D0%B8%D0%B9-2b2f36?style=for-the-badge" alt="Русский"></a>

# Mona

**Fixes crackling, dropouts and robotic microphone sound in the Discord desktop app on macOS with USB audio interfaces.**

[![Build](https://github.com/rozeppo/mona/actions/workflows/ci.yml/badge.svg)](https://github.com/rozeppo/mona/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/rozeppo/mona?color=e6c987)](https://github.com/rozeppo/mona/releases/latest)
[![Downloads](https://img.shields.io/github/downloads/rozeppo/mona/total?color=50684f)](https://github.com/rozeppo/mona/releases)
![macOS](https://img.shields.io/badge/macOS-11%2B-black?logo=apple)
![Apple Silicon & Intel](https://img.shields.io/badge/Apple%20Silicon%20%26%20Intel-universal-555)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue)](LICENSE)

<a href="https://github.com/rozeppo/mona/releases/latest/download/Mona.pkg"><img src="assets/download.svg" width="352" alt="Download for macOS"></a>

[All releases](https://github.com/rozeppo/mona/releases) · [How it works](#how-it-works) · [FAQ](#faq)

</div>

---

The Discord desktop app on macOS often **crackles, cuts out or sounds robotic** with USB audio interfaces:
Focusrite, Audient, Topping, MOTU, SSL, Arturia and others. Interfaces with many inputs or loopback channels
are hit hardest. Discord's help center says audio interfaces are not supported on macOS. The browser version is fine.

**Mona** gives Discord what it handles well: a plain **1-channel, 48 kHz microphone**, fed from the input you pick,
for example the XLR jack your mic is plugged into. It needs no BlackHole, no Loopback and no virtual mixer.

## Features

- **Any interface, any channel.** Choose the device and the input (shown with names like "Analogue 1") in the window.
- **Mix two inputs** into one, for example mic plus guitar.
- **Gain and a soft limiter**, so a quiet mic still works with Krisp noise suppression.
- **No clicks over long calls.** A drift-compensating resampler keeps the interface clock and the virtual mic in sync.
- **Lightweight.** It runs only while an app is using the mic and never changes your interface's settings, so your DAW is safe.
- **Clean uninstall** with one command, which leaves nothing behind.
- English and Russian interface. Universal binary for Apple Silicon and Intel.

## Install

1. Download **[Mona.pkg](https://github.com/rozeppo/mona/releases/latest/download/Mona.pkg)** and open it.
2. The package is not notarized yet, so macOS may block it. Open **System Settings → Privacy & Security**,
   click **Open Anyway** next to Mona, and run the installer again.
3. Click **Allow** when macOS asks for Microphone access for Mona.
4. Click the <img src="assets/MonaTemplate@2x.png" height="14" alt="Mona icon"> icon in the menu bar → **Open Mona** →
   **Input & output**, then pick your **Interface** and **Voice channel**.
5. In Discord: **Settings → Voice & Video → Input Device → Mona Mono**.
   For OBS or recording pick **Mona Stereo**: your voice in the centre, apps in real stereo.

When you log in, Mona starts on its own.

**Updates.** Mona checks GitHub for a new release soon after it starts and twice a day. When there is one,
the menu shows **Update Mona to …**: Mona downloads the package, checks its SHA-256 against the one GitHub
publishes, and runs the installer (macOS asks for your password). The same button is in **Input & output → Tools**,
and `mona update` does it from the terminal.

<p align="center"><img src="assets/screenshots/voice.png" width="860" alt="The Mona window: microphone page"></p>
<p align="center"><img src="assets/screenshots/app.png" width="860" alt="An app page"></p>
<p align="center"><img src="assets/screenshots/setup.png" width="860" alt="Input & output"></p>

## The menu

The menu keeps what you reach for often. Everything you set once is in the window.

<p align="center"><img src="assets/screenshots/menu.png" width="320" alt="The Mona menu"></p>

<table>
  <tr>
    <td><strong>Status</strong></td>
    <td>Running · Ready · Off · Interface not connected</td>
  </tr>
  <tr>
    <td><strong>Microphone</strong></td>
    <td>A live meter of what Mona's microphone sends: your voice plus the apps you send into it, named underneath ("+ Google Chrome")</td>
  </tr>
  <tr>
    <td><strong>Open Mona</strong></td>
    <td>The window with every setting (below)</td>
  </tr>
  <tr>
    <td><strong>Mute voice</strong></td>
    <td>Mutes your voice everywhere, apps keep playing. Global shortcut <kbd>⌃⌥M</kbd>; the icon gets a slash</td>
  </tr>
  <tr>
    <td><strong>Enabled</strong></td>
    <td>Turns the bridge off; Mona stays silent and the interface is untouched</td>
  </tr>
  <tr>
    <td><strong>App volume</strong></td>
    <td>A slider (0–200 %, white up to 100 %, blue above) and a mute button for every app with sound, right in the menu. macOS 14.2+</td>
  </tr>
  <tr>
    <td><strong>Stop recording</strong></td>
    <td>Shown while a recording runs</td>
  </tr>
</table>

## The window

<table>
  <tr>
    <td><strong>Input &amp; output</strong></td>
    <td>Interface, voice channel, a second channel mixed in (a guitar, or the loopback for the whole Mac sound), gain (–12 to +36 dB), limiter, voice also in Mona Stereo, input meter. <b>Hear yourself</b>: your processed voice in headphones. <b>Recorder</b>: Mona Stereo to a 32-bit WAV in Music → Mona. <b>Oscilloscope</b>: XY scope in the style of osci-render: Mona Stereo, the whole Mac sound, a single app or a channel pair; green or blue phosphor; hide panels <kbd>⌘B</kbd>, full screen with a double click</td>
  </tr>
  <tr>
    <td><strong>Microphone</strong></td>
    <td>Hand-tune the microphone and every app separately: noise gate, high-pass, an EQ in the style of Pro-Q 3 (24 bands of nine shapes from 5 Hz to 30 kHz, slopes 6–96 dB/oct and brickwall, dynamics with auto threshold, per-band L/R/M/S on apps, Natural Phase, solo; analyser with pre/post, an external spectrum with collisions, Spectrum Grab and EQ Match; piano display, text entry, zoom), high-pass and low-pass up to brickwall, de-esser, compressor (threshold, ratio, attack, release, knee, makeup), tube compressor (model, drive, mix), voice pitch, lo-fi, chorus/flanger, delay, reverb, output level. Plus <strong>your own plugins</strong>: any Audio Unit effect installed on the Mac (up to 10 in a chain; drag them, and the built-in modules, into any order), each opened in its own editor. The window looks like a rack strip with knobs, a VU meter, a spectrum and level meters. Saved to <code>~/.config/mona/chains.conf</code>, applied live</td>
  </tr>
  <tr>
    <td><strong>Each app</strong></td>
    <td>On its own page: into <b>Mona Mono</b>, <b>Mona Stereo</b> or both, with its own level, and which output you hear it on (it goes silent elsewhere). Also the whole Mac sound via the interface loopback. macOS 14.2+; its volume on the Mac (0–200 %) and mute</td>
  </tr>
</table>

## How it works

<p align="center"><img src="docs/how-it-works.svg" alt="How Mona works" width="860"></p>

- **Mona.driver** is a small CoreAudio AudioServerPlugIn in plain C. The coreaudiod sandbox does not let a plug-in
  read other hardware, so the driver publishes two devices on one clock: a hidden output and the visible
  1-channel input. Whatever plays into the first comes out of the second, bit for bit.
- **The bridge** is a background process with no UI. It captures the chosen channel, applies gain and the limiter,
  and passes the audio through a lock-free SPSC ring to a cubic resampler. A PI loop on the ring's fill level steers
  the resampler. It converts any source rate (44.1 to 192 kHz) and absorbs clock drift, which is what usually causes
  periodic clicks.
- **The menu bar app** is a separate process. It talks to the bridge only through `~/.config/mona/config.json` and
  `status.json`. macOS turns down audio coming from GUI apps while another app does voice processing,
  so the audio path stays in a non-GUI process.

Mona adds about **35 ms** of latency, which is small next to Discord's own 100–200 ms.

## FAQ

<details>
<summary><b>Krisp cuts my voice, but "Standard" noise suppression works</b></summary>

Your input is too quiet. Discord runs Krisp *before* its automatic gain, so quiet speech gets treated as noise.
Turn up the gain knob on your interface, or set **Gain** to +12 dB in **Open Mona → Input & output**.
</details>

<details>
<summary><b>The menu says "No signal from the interface"</b></summary>

Microphone permission is missing: turn on **System Settings → Privacy & Security → Microphone → Mona**.
</details>

<details>
<summary><b>The Mona icon is not in the menu bar</b></summary>

Open Mona from Launchpad. Then check that **System Settings → General → Login Items & Extensions → Mona** is on.
</details>

<details>
<summary><b>Does it work with OBS, Zoom, Telegram…?</b></summary>

Yes. Mona is an ordinary input device, and any app can use it.
</details>

<details>
<summary><b>Is my audio sent anywhere?</b></summary>

No. Everything stays on your Mac: Mona has no network code.
</details>

## Command line

The installer also adds `mona`:

```sh
mona list                                   # devices, channel names, sample rates
mona set --device "Scarlett" --channel 2    # name (or part of it) or UID
mona set --mix 1 --gain 6 --limiter on
mona status                                 # bridge state, buffer fill, drift, dropouts
mona meter 10                               # record Mona for 10 s and print levels
mona on | off
mona update [--check]                       # get the latest GitHub release
```

## Build from source

Needs only the Xcode Command Line Tools (`xcode-select --install`).

```sh
git clone https://github.com/rozeppo/mona && cd mona
make test       # DSP simulation (drift, rate conversion, clicks) + the driver loaded with a mock HAL
./install.sh    # build and install (asks for your password)
make dist       # build.noindex/Mona-x.y.z.pkg
```

Releases are built by GitHub Actions when a `v*` tag is pushed.

## Uninstall

Run in Terminal:

```sh
sudo /Applications/Mona.app/Contents/Resources/uninstall.sh
```

## Contributing

Bug reports and pull requests are welcome. See [CONTRIBUTING.md](CONTRIBUTING.md).
When reporting a problem, please attach the output of `mona status`.

## License

[MIT](LICENSE)

Built with [Claude Code](https://claude.com/claude-code).
