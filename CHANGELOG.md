# Changelog

## 1.0.1 — 2026-12-26

- Updates no longer restart the macOS audio service when the driver is unchanged.
- The release file is now always called `Mona.pkg`, so the download link stays the same.

## 1.0.0 — 2026-12-26

- The audio bridge runs in a background process without UI, and the menu bar is a separate process.
  macOS turned down the audio of GUI apps while Discord was in a call, which made Mona nearly silent.

First public release.

- Virtual microphone **Mona**: 1 channel, Float32, 44.1/48 kHz. It works with any CoreAudio input device.
- Menu bar app with:
  - pickers for the input device, channel, two-channel mix, gain and limiter;
  - an input level meter;
  - an on/off switch;
  - Quit.
- Sample-rate conversion and clock-drift compensation: no clicks or dropouts over long calls.
- On first launch Mona picks the current system input automatically.
- English and Russian interface, following the system language.
- Installer package, and installation from source (`./install.sh`).
