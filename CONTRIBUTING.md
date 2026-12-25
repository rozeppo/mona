# Contributing to Mona

Thanks for helping! Mona is small on purpose: plain C for the driver and the audio path, Objective-C only for
the menu bar, no third-party dependencies.

## Layout

| Path | What |
|---|---|
| `driver/MonaDriver.c` | CoreAudio AudioServerPlugIn: the hidden "Mona Feed" output and the "Mona" input, one clock, one ring buffer |
| `bridge/main.c` | Background bridge (no AppKit) and the CLI |
| `bridge/dsp.h` | Real-time code: SPSC ring, gain/limiter, drift-compensating resampler |
| `bridge/menubar.m` | Menu bar UI, a separate process that talks to the bridge via `config.json` / `status.json` |
| `tests/` | `test_dsp.c` (60 s simulations with clock drift), `test_driver.c` (driver loaded with a mock HAL) |
| `packaging/` | Info.plist, LaunchAgent, pre/postinstall scripts of the installer package |
| `scripts/make_icons.swift` | Vector logo → app icon and menu bar template |

## Rules for the audio path

- Never lock, allocate, log or call Objective-C inside an IOProc or `DoIOOperation`.
- Keep the bridge free of AppKit. macOS turns down audio coming from GUI apps while another app does
  voice processing, so the audio path stays in a non-GUI process.

## Before a pull request

```sh
make test        # must pass
./install.sh     # try it on a real interface
mona status      # underruns should stay at 0
```
