# Changelog

## 1.3.0 — 2026-12-31

- Two microphones: **Mona Mono** (1 channel, for Discord and calls; keeps the old device UID, so apps keep their choice) and the new **Mona Stereo** (2 channels, for OBS and recording). The hidden Mona Feed now has 3 channels (1 = mono, 2–3 = stereo). Installing restarts coreaudiod once.
- Apps: per running app, send it into Mona Mono, Mona Stereo or both with its own level (one Core Audio process tap per app, mixed after the voice processing), and pick the output it is heard on (muted elsewhere while routed). Choices come back when the app starts again.
- Voice processing: presets Natural / Stream / Podcast / Radio and single effects — 80 Hz high-pass (4th order), warmth, presence, air, de-esser, compressor 3:1 / 6:1. Off by default; bit-transparent when off.
- Sound settings window (menu → Open Mona ⌘O; `mona settings [voice|setup|bundle]`): every stage of the processing chain hand-tuned for the microphone and for each app — noise gate (mic only), high-pass, 5-band EQ (low shelf, three peaks, high shelf; frequency, gain, Q), de-esser, compressor (threshold, ratio, attack, release, knee, makeup), tube compressor (model, drive, mix), output level. Stored in `~/.config/mona/chains.conf`, picked up by the bridge within a second without a restart; app chains run in stereo both on the way into Mona Mono / Mona Stereo and on routed outputs. `fx`, `tube`, `gate_db` are no longer in config.json.
- Effects in the same chain (voice and every app): reverb (Freeverb: size, damping, pre-delay, mix; the right channel of apps gets its own tuning for width), delay/echo up to 2 s (time, feedback, repeat tone, mix), chorus/flanger (rate, depth, feedback, mix), voice pitch shift ±12 semitones (adds ~20 ms latency, mic only), lo-fi (bit depth, sample rate).
- Your own plugins: up to 8 Audio Unit effects installed on the Mac per chain (voice and every app), after the built-in processing (voice: before the limiter). «+ Plugin» lists them by maker; the lamp switches one off without unloading it, the name opens the plugin's own editor (or a generic one), × removes it. The bridge plays its own instance; knob moves in the editor reach it at once through the shared meters file, and the full state is saved to `~/.config/mona/plugins/<id>.plist` when the editor rests for 2 s or closes. Stored as `plugin = <id> <type> <subtype> <maker> <on>` lines in `chains.conf`. A missing plugin is skipped.
- The settings window looks like a hardware rack: charcoal modules with screws, faceted black knobs with a light pointer and a long shadow, printed scales with end values (−0+ on centred knobs), round lamp buttons with a chrome bezel, a backlit GR meter (20…0) for the tube compressor, a draggable EQ curve over the live voice spectrum, a compressor transfer curve with the live operating point, LED level meters. Drag or scroll a knob (⇧ for fine), double-click to reset, double-click the value to type one.
- Compressor display in the style of Pro-C 2: the last 4 s scroll from right to left — input level as a dark area, output as a light area with a light edge, gain reduction as a red line from the top — on one dB scale (0 … −60) with the threshold dashed; the transfer curve with the live dot sits in a small window in the corner on the same scale, with threshold and ratio; legend and GR read-out in a strip on top. When you stop talking the picture keeps moving left (silence adds empty points); it is cleared only when you switch pages. For apps the input is worked back from the output, gain reduction and makeup. `MONA_SNAPSHOT_DEMO=1` (or the older `MONA_SNAPSHOT_COMPDEMO=1`) shows one made-up moment of speech on every meter for snapshots: compressor history, EQ analyser (pre or post), input/output meters, tube needle, de-esser LEDs and the sidebar level.
- Sidebar: the highlight moves at once when you pick a page. Before, it was drawn only on the list's next redraw (a level change or the app list refresh), so the page changed but the old row stayed lit for up to a few seconds.
- Faster page switching in the window: the audio device list and channel names are cached (refreshed when macOS reports a device change) instead of asked from coreaudiod on every switch; the VU meter keeps its face for lamp on and off as ready bitmaps; app names and icons are cached and the list of apps with sound is read off the main thread (it stalled the window ~20 ms every 3 s). A switch went from ~11 ms to ~2.5 ms of work before drawing. `MONA_BENCH=1` reports page switches, a full redraw per page, draw time by view class; `MONA_BENCH_LOOP=1` switches pages in a loop for a profiler.
- The menu is short now: status, level, Open Mona, Mute voice, Enabled, App volume, Quit (and Stop recording while one runs). Everything you set once moved to the window.
- Window: a new "Input & output" page at the top of the sidebar — interface, voice channel, a second channel mixed in, gain, limiter, voice to Mona Stereo, a big input meter; Hear yourself (monitor output); Recorder with time and Show files; whole Mac sound via the loopback and Reset all apps; Oscilloscope and Website. Bridge settings stay out of the chain undo history; gain is written when the knob is released.
- Window, app pages: where the app goes in the mic (MONO / STEREO / BOTH; choosing turns TO MIC on), MIC LEVEL knob in the header, and HEARD ON — the output the app plays on (as usual, or only on one device).
- `MONA_MENU_SNAPSHOT=file.png mona menu-dump` renders the real menu items offscreen (README screenshot). Layout checker covers the Input & output page; wrapped labels count as cut only when their lines do not fit.
- Menu bar: an "App volume" section at the bottom of the menu, above Quit — each app with sound gets a slider (0–200 %, filled white up to 100 % and blue above it, snaps to 100 %, double-click = 100 %), its value and a mute button; the menu stays open while you adjust.
- Per-app volume on the Mac's own output (speakers / headphones), which macOS itself does not have: app pages get a VOLUME knob (0–200 %) and a MUTE switch. Away from 100 % (or muted) the bridge taps that app — macOS silences the original while it is tapped — and plays it to the current default output with that volume (20 ms glide, follows a change of output device). At 100 % nothing is tapped, so no added latency. If Mona stops, the tap ends and the app plays as before. What goes into the mic is not affected. The app's EQ / effects apply to this playback too. `mona routes` prints the routes the bridge would run.
- App pages have a TO MIC switch (ON / OFF): sends that app's sound into the Mona mic (Mona Mono + Stereo) straight from the window. The sidebar marks apps that go to the mic in gold ("в микрофоне"); "играет" alone means the app is playing on the Mac, not into Mona.
- DEFAULT button on every module (EQ with its cuts, compressor, gate, de-esser, tube compressor, and the open effect): puts only that module back to factory values, one undoable step (⌘Z). "Reset" in the header still resets the whole source.
- The settings window shows live levels even when no app uses the Mona mic: while it is open (and visible) the bridge opens the microphone, as it does for Discord or OBS, and lets it go about 3 s after the window closes. Before, the meters, VU and analyser stayed still until some app recorded from Mona. (Meters file version 5: the UI writes a heartbeat.)
- Bigger windows zoom the whole panel evenly (designed at 1440 x 900, up to 2x) instead of stretching modules apart; the VU meter keeps a real size and its group sits centred; the EQ band knobs read left to right.
- Header fits any width: the heading and subtitle get the room they need, the meters and the preset menu narrow first; shorter subtitles.
- `MONA_LAYOUTCHECK=1 mona settings` draws the window at five sizes (1320 x 820 … 2560 x 1440), for the mic and an app, on every effects tab, and reports text over text, text over controls, text out of its view and cut labels. `MONA_SNAPSHOT_SIZE=WxH` sets the snapshot size. Test modes no longer touch the saved window frame.
- Knob values show above the knob in a small readout while you hover or turn it; the knob's name below stays visible.
- Knobs drawn as solid objects seen slightly from above: skirt and tall fluted grip with their lit upper side walls, spun-aluminium cap, white index that the grip hides when it passes behind; a scale is printed on the panel around every knob.
- VU card printed in Futura with fine lines, shaded edges; panels held by Phillips screws in the corners.
- `MONA_SNAPSHOT_HOVER=<key>` renders a snapshot with that knob hovered.
- Undo / redo for every change in the window (⌘Z, ⇧⌘Z, or the arrows next to Reset), up to 100 steps; one knob drag is one step. Reset, presets, plugin add / remove / reorder can be undone too.
- Own presets: "Save as preset…" in the preset menu keeps the whole chain of a source, AU plugins with their settings included (`~/.config/mona/presets/`); saved presets are listed under the built-in ones and can be deleted (to the Trash).
- Plugin chain: drag a plugin left or right to change its place in the chain; a click still opens its window.
- Labels use the terms printed on studio gear, in English (Threshold, Ratio, Attack, Release, Makeup, Mix, HPF / LPF, ON / OFF…); every knob explains itself on hover; the master knob reads OUTPUT with its value in dB.
- Realism: studio knobs with a skirt and white index, fluted grip and spun-aluminium cap (the light stays put as the knob turns); VU meter with screws, a chamfered window, paper grain, curved glass, a zero-adjust screw and a tapered needle; faceplates lit from above with folded edges.
- `MONA_SELFTEST=1 mona settings` checks history, presets and plugin order against the window code; `MONA_SNAPSHOT_SCALE=2` renders snapshots at Retina size.
- Equalizer: 6 bands, each a bell, low shelf or high shelf (Q on shelves too), 16 Hz – 21 kHz, plus a high-pass and a low-pass at 12 / 24 / 48 dB per octave. Every band can be dynamic: range (−18…+18 dB, 0 = static), threshold, attack, release — when the band's own frequencies get louder than the threshold its gain moves toward gain + range (1 dB per 2 dB over); the moving curve and band positions are drawn live. Hold SOLO to hear only the selected band. Bands have their own colours and fills; tabs HP · 1–6 · LP under the display select the band shown in the strip (on/off, type, frequency, Q, gain, range, threshold, attack, release). Analyser: post or pre processing (or off), peak or average, fast or slow, peak hold. Old `chains.conf` files keep their sound (band 5 stays a high shelf, band 6 starts off).
- Switch lamps say ON / OFF next to them; effect tabs only open their page, each effect has its own ON / OFF switch.
- Smooth dragging: the panel grain was an image redrawn dot by dot (~19 ms per panel), and every knob or EQ move redrew two panels and the side list, so dragging ran at ~17 fps. The grain is now a bitmap, a move redraws only what changed (≈3 ms worst case), meters and the needle follow the display rate (120 Hz on ProMotion, macOS 14+). `MONA_BENCH=1 mona settings` prints the timings.
- More realistic instruments: the VU meter sits behind glass in a thick bezel, its cream scale lit by a lamp behind the top centre, with a black shroud over the pivot and the needle casting a shadow; knobs have height (side wall, contact shadow), a dished top, a sheen and an engraved pointer; screens are set back behind glass; LED meters have lenses.
- Tube compressor: an opto model (two-stage release with cell memory) and a variable-mu model (ratio grows with level), followed by an asymmetric valve stage (2nd harmonic) and a DC blocker. Presets: Opto gentle, Opto limit, Vari-mu warm, Vari-mu on air, Valve drive.
- Mute voice: global ⌃⌥M, slashed menu bar icon, 10 ms ramp, apps keep playing.
- Noise gate ("Тишина между словами"): off / −60 / −50 / −40 dBFS, 250 ms hold.
- Hear yourself: the processed voice on any output device, drift-corrected.
- Record: Mona Stereo to a 32-bit float WAV in ~/Music/Mona, header refreshed every second.
- Oscilloscope: Mona Stereo as a source; green phosphor has the same thin-line look as blue; while the window is open Mona has a Dock icon, ⌘Tab and a menu (Stay on top ⌘T, on by default; Minimize; Close), a Dock click brings the window back, and Quit from the Dock only closes the window. The window is black like the tube (transparent title bar); Hide panels ⌘B removes the bottom bar and window buttons (drag the tube to move it); full screen with ⌃⌘F or a double click, Esc to leave.
- The menu stays open after a setting is picked (custom rows; titles and check marks update in place); only items that open a window or quit close it.
- Opening Mona from Launchpad or Finder opens the Mona window (the running menu bar gets a distributed notification); a Dock click brings it back, Quit from the Dock only closes it.
- Mute, gate, apps, routes, stereo voice, recording and monitoring apply live without restarting the bridge.

## 1.2.0 — 2026-12-31

- Oscilloscope window (menu → Oscilloscope…, or `mona scope`): XY display with the default look of osci-render's visualiser — audio upsampled x6 (Lanczos), thin Gaussian beam whose brightness follows beam speed with a white-hot core, afterglow, tight glow and wide scatter, black screen with a graticule; a Blue phosphor option (thin blue beam, faint glow, dim tube face, no graticule); smooth auto gain and zoom.
- Scope sources: all Mac sound, any single running app (Core Audio process tap, macOS 14.2+; asks for the audio recording permission once), or a channel pair of the interface.

## 1.1.0 — 2026-12-31

- Quick modes in the menu: Voice only, Voice + Mac sound, Mac sound only. Shown when the interface has a loopback channel; Mona finds it by name.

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
