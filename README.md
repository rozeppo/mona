<div align="center">

<img src="assets/icon_1024.png" width="148" alt="Mona">

# Mona

**A clean mono microphone for Discord on macOS, made from any channel of any audio interface.**

[![Build](https://github.com/taksovpallo/mona/actions/workflows/ci.yml/badge.svg)](https://github.com/taksovpallo/mona/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/taksovpallo/mona?color=e6c987)](https://github.com/taksovpallo/mona/releases/latest)
[![Downloads](https://img.shields.io/github/downloads/taksovpallo/mona/total?color=50684f)](https://github.com/taksovpallo/mona/releases)
![macOS](https://img.shields.io/badge/macOS-11%2B-black?logo=apple)
![Apple Silicon & Intel](https://img.shields.io/badge/Apple%20Silicon%20%26%20Intel-universal-555)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue)](LICENSE)

[**Download**](https://github.com/taksovpallo/mona/releases/latest) · [How it works](#how-it-works) · [FAQ](#faq)

</div>

---

<details>
<summary><b>🇷🇺 Русский</b> — нажмите, чтобы читать на русском</summary>

<p align="center"><a href="https://github.com/taksovpallo/mona/releases/latest"><b>Скачать Mona</b></a></p>

Десктопный Discord на macOS часто **хрипит, обрывается или звучит «роботом»** с USB-аудиокартами
(Focusrite, Audient, Topping, MOTU, SSL, Arturia и другими). Хуже всего с картами, у которых много входов
или loopback-каналы. Discord сам пишет, что аудиоинтерфейсы на macOS не поддерживает. В браузере проблемы нет.

**Mona** даёт Discord то, с чем он работает хорошо: обычный **одноканальный микрофон 48 кГц**. Звук в него
идёт с выбранного входа карты, например с XLR, куда подключён ваш микрофон. Не нужны ни BlackHole,
ни Loopback, ни виртуальные микшеры.

### Возможности

- 🎙️ **Любая карта и любой канал.** Выбор прямо в строке меню, с названиями каналов вроде «Analogue 1».
- 🎚️ **Смесь двух входов**, например микрофон и гитара.
- 🔊 **Усиление и мягкий лимитер.** Тихий микрофон нормально работает даже с шумодавом Krisp.
- 🧊 **Без щелчков в долгих звонках.** Ресэмплер подстраивается под расхождение часов карты и Мака.
- 🪶 **Лёгкая.** Работает, только пока микрофоном кто-то пользуется. Настройки карты не трогает, ваш DAW в безопасности.
- 🧹 **Чистое удаление** одной командой, без следов в системе.
- 🌍 Интерфейс на русском и английском. Работает на Apple Silicon и Intel.

### Установка

1. Скачайте **`Mona-x.y.z.pkg`** со [страницы релизов](https://github.com/taksovpallo/mona/releases/latest) и откройте его.
2. Установщик пока не заверен Apple, поэтому macOS может его заблокировать. Откройте
   **Системные настройки → Конфиденциальность и безопасность**, нажмите **«Всё равно открыть»** и запустите установщик снова.
3. Когда macOS спросит доступ к микрофону для Mona, нажмите **«Разрешить»**.
4. Нажмите на значок <img src="assets/MonaTemplate@2x.png" height="14" alt="значок Mona"> в строке меню
   и выберите **Источник** и **Канал**.
5. В Discord: **Настройки → Голос и видео → Устройство ввода → Mona**.

После входа в систему Mona запускается сама.

### Как это работает

<p align="center"><img src="docs/how-it-works.svg" alt="Как работает Mona" width="860"></p>

- **Mona.driver** — небольшой драйвер CoreAudio (AudioServerPlugIn) на C. Песочница coreaudiod не даёт драйверу
  читать другое железо. Поэтому он создаёт два устройства с общими часами: скрытый выход и видимый
  одноканальный вход. Что звучит в первом, бит в бит выходит из второго.
- **Мост** — фоновый процесс без интерфейса. Он берёт нужный канал, применяет усиление и лимитер и передаёт
  звук через lock-free буфер в ресэмплер, который подстраивается под дрейф часов.
- **Меню** работает отдельным процессом. macOS приглушает звук приложений с интерфейсом, когда другое
  приложение работает с голосом, поэтому звук идёт только через процесс без интерфейса.

Задержка Mona около **35 мс**. Для сравнения: у самого Discord она 100–200 мс.

### Вопросы

<details>
<summary><b>Krisp режет голос, а «Стандартное» шумоподавление работает</b></summary>

Слишком тихий вход: в Discord Krisp работает *до* автоусиления. Прибавьте ручку Gain на карте
или выберите в меню Mona **Усиление → +12 dB**.
</details>

<details>
<summary><b>В меню написано «Нет сигнала с карты»</b></summary>

Нет доступа к микрофону. Включите его в **Системных настройках → Конфиденциальность и безопасность → Микрофон → Mona**.
</details>

<details>
<summary><b>Нет значка Mona в строке меню</b></summary>

Откройте Mona из Launchpad. Проверьте, что в **Системных настройках → Основные → Объекты входа и расширения** переключатель Mona включён.
</details>

<details>
<summary><b>Работает с OBS, Zoom, Telegram?</b></summary>

Да. Mona — обычное устройство ввода, им может пользоваться любая программа.
</details>

<details>
<summary><b>Звук куда-то отправляется?</b></summary>

Нет. Всё остаётся на вашем Маке: сетевого кода в Mona нет.
</details>

### Командная строка

```sh
mona list                                   # карты, названия каналов, частоты
mona set --device "Scarlett" --channel 2    # имя (или часть имени) или UID
mona status                                 # состояние, заполнение буфера, дрейф, обрывы
mona meter 10                               # 10 секунд записи с Mona и уровни
mona on | off
```

### Сборка из исходников

Нужны только Xcode Command Line Tools (`xcode-select --install`).

```sh
git clone https://github.com/taksovpallo/mona && cd mona
make test && ./install.sh
```

### Удаление

Выполните в Терминале:

```sh
sudo /Applications/Mona.app/Contents/Resources/uninstall.sh
```

### Лицензия

[MIT](LICENSE)

Сделано с помощью [Claude Code](https://claude.com/claude-code).

</details>

<details open>
<summary><b>🇬🇧 English</b></summary>

The Discord desktop app on macOS often **crackles, cuts out or sounds robotic** with USB audio interfaces:
Focusrite, Audient, Topping, MOTU, SSL, Arturia and others. Interfaces with many inputs or loopback channels
are hit hardest. Discord's help center says audio interfaces are not supported on macOS. The browser version is fine.

**Mona** gives Discord what it handles well: a plain **1-channel, 48 kHz microphone**, fed from the input you pick,
for example the XLR jack your mic is plugged into. It needs no BlackHole, no Loopback and no virtual mixer.

### Features

- 🎙️ **Any interface, any channel.** Choose the device and the input (shown with names like "Analogue 1") from the menu bar.
- 🎚️ **Mix two inputs** into one, for example mic plus guitar.
- 🔊 **Gain and a soft limiter**, so a quiet mic still works with Krisp noise suppression.
- 🧊 **No clicks over long calls.** A drift-compensating resampler keeps the interface clock and the virtual mic in sync.
- 🪶 **Lightweight.** It runs only while an app is using the mic and never changes your interface's settings, so your DAW is safe.
- 🧹 **Clean uninstall** with one command, which leaves nothing behind.
- 🌍 English and Russian interface. Universal binary for Apple Silicon and Intel.

### Install

1. Download **`Mona-x.y.z.pkg`** from the [latest release](https://github.com/taksovpallo/mona/releases/latest) and open it.
2. The package is not notarized yet, so macOS may block it. Open **System Settings → Privacy & Security**,
   click **Open Anyway** next to Mona, and run the installer again.
3. Click **Allow** when macOS asks for Microphone access for Mona.
4. Click the <img src="assets/MonaTemplate@2x.png" height="14" alt="Mona icon"> icon in the menu bar,
   then pick your **Input** and **Channel**.
5. In Discord: **Settings → Voice & Video → Input Device → Mona**.

When you log in, Mona starts on its own.

### The menu

| | |
|---|---|
| **Status** | Running · Ready · Off · Interface not connected |
| **Level** | Live input meter, so you can see your voice arriving |
| **Input / Channel** | Any input device on your Mac and any of its channels |
| **Mix with** | Average a second channel into the mono signal |
| **Gain** | −6 to +30 dB |
| **Limiter** | Soft peak limiter at −1 dBFS |
| **Enabled** | Off = Mona is silent and leaves the interface alone |

### How it works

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

### FAQ

<details>
<summary><b>Krisp cuts my voice, but "Standard" noise suppression works</b></summary>

Your input is too quiet. Discord runs Krisp *before* its automatic gain, so quiet speech gets treated as noise.
Turn up the gain knob on your interface, or set **Gain → +12 dB** in Mona's menu.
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

### Command line

The installer also adds `mona`:

```sh
mona list                                   # devices, channel names, sample rates
mona set --device "Scarlett" --channel 2    # name (or part of it) or UID
mona set --mix 1 --gain 6 --limiter on
mona status                                 # bridge state, buffer fill, drift, dropouts
mona meter 10                               # record Mona for 10 s and print levels
mona on | off
```

### Build from source

Needs only the Xcode Command Line Tools (`xcode-select --install`).

```sh
git clone https://github.com/taksovpallo/mona && cd mona
make test       # DSP simulation (drift, rate conversion, clicks) + the driver loaded with a mock HAL
./install.sh    # build and install (asks for your password)
make dist       # build/Mona-x.y.z.pkg
```

Releases are built by GitHub Actions when a `v*` tag is pushed.

### Uninstall

Run in Terminal:

```sh
sudo /Applications/Mona.app/Contents/Resources/uninstall.sh
```

### Contributing

Bug reports and pull requests are welcome. See [CONTRIBUTING.md](CONTRIBUTING.md).
When reporting a problem, please attach the output of `mona status`.

### License

[MIT](LICENSE)

Built with [Claude Code](https://claude.com/claude-code).

</details>
