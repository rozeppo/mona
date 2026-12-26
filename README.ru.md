<div align="center">

<img src="assets/icon_1024.png" width="148" alt="Mona">

<a href="README.md"><img src="https://img.shields.io/badge/English-2b2f36?style=for-the-badge" alt="English"></a> <a href="README.ru.md"><img src="https://img.shields.io/badge/%D0%A0%D1%83%D1%81%D1%81%D0%BA%D0%B8%D0%B9-e6c987?style=for-the-badge" alt="Русский"></a>

# Mona

**Убирает хрип, обрывы и «робота» в микрофоне десктопного Discord на macOS с USB-аудиокартами.**

[![Build](https://github.com/rozeppo/mona/actions/workflows/ci.yml/badge.svg)](https://github.com/rozeppo/mona/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/rozeppo/mona?color=e6c987)](https://github.com/rozeppo/mona/releases/latest)
[![Downloads](https://img.shields.io/github/downloads/rozeppo/mona/total?color=50684f)](https://github.com/rozeppo/mona/releases)
![macOS](https://img.shields.io/badge/macOS-11%2B-black?logo=apple)
![Apple Silicon & Intel](https://img.shields.io/badge/Apple%20Silicon%20%26%20Intel-universal-555)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue)](LICENSE)

<a href="https://github.com/rozeppo/mona/releases/latest/download/Mona.pkg"><img src="assets/download-ru.svg" width="352" alt="Скачать для macOS"></a>

[Все версии](https://github.com/rozeppo/mona/releases) · [Как это работает](#как-это-работает) · [Вопросы](#вопросы)

</div>

---

Десктопный Discord на macOS часто **хрипит, обрывается или звучит «роботом»** с USB-аудиокартами:
Focusrite, Audient, Topping, MOTU, SSL, Arturia и другими. Хуже всего с картами, у которых много входов
или loopback-каналы. Discord в своей справке пишет, что аудиоинтерфейсы на macOS не поддерживает. В браузере проблемы нет.

**Mona** даёт Discord то, с чем он работает хорошо: обычный **одноканальный микрофон 48 кГц**. Звук в него
идёт с выбранного входа, например с XLR, куда подключён ваш микрофон. Не нужны ни BlackHole, ни Loopback,
ни виртуальные микшеры.

## Возможности

- **Любая карта и любой канал.** Выбор карты и входа (с названиями вроде «Analogue 1») прямо в строке меню.
- **Смесь двух входов** в один, например микрофон и гитара.
- **Усиление и мягкий лимитер**, чтобы тихий микрофон работал даже с шумодавом Krisp.
- **Без щелчков в долгих звонках.** Ресэмплер подстраивается под расхождение часов карты и виртуального микрофона.
- **Лёгкая.** Работает, только пока микрофоном пользуется какая-то программа, и не трогает настройки карты, так что ваш DAW в безопасности.
- **Чистое удаление** одной командой, без следов в системе.
- Интерфейс на русском и английском. Одна программа для Apple Silicon и Intel.

## Установка

1. Скачайте **[Mona.pkg](https://github.com/rozeppo/mona/releases/latest/download/Mona.pkg)** и откройте его.
2. Установщик пока не заверен Apple, поэтому macOS может его заблокировать. Откройте
   **Системные настройки → Конфиденциальность и безопасность**, нажмите **«Всё равно открыть»** рядом с Mona
   и запустите установщик снова.
3. Когда macOS спросит доступ к микрофону для Mona, нажмите **«Разрешить»**.
4. Нажмите на значок <img src="assets/MonaTemplate@2x.png" height="14" alt="значок Mona"> в строке меню
   и выберите **Источник** и **Канал**.
5. В Discord: **Настройки → Голос и видео → Устройство ввода → Mona**.

После входа в систему Mona запускается сама.

## Меню

<table>
  <tr>
    <td><strong>Состояние</strong></td>
    <td>Работает · Готова · Выключена · Карта не подключена</td>
  </tr>
  <tr>
    <td><strong>Уровень</strong></td>
    <td>Индикатор входа в реальном времени, видно, что голос доходит</td>
  </tr>
  <tr>
    <td><strong>Источник / Канал</strong></td>
    <td>Любое устройство ввода на Маке и любой его канал</td>
  </tr>
  <tr>
    <td><strong>Смешать с</strong></td>
    <td>Подмешивает второй канал в моно-сигнал</td>
  </tr>
  <tr>
    <td><strong>Усиление</strong></td>
    <td>От –6 до +30 dB</td>
  </tr>
  <tr>
    <td><strong>Лимитер</strong></td>
    <td>Мягкий ограничитель пиков на –1 dBFS</td>
  </tr>
  <tr>
    <td><strong>Включена</strong></td>
    <td>Выключено — Mona молчит и не трогает карту</td>
  </tr>
</table>

## Как это работает

<p align="center"><img src="docs/how-it-works.svg" alt="Как работает Mona" width="860"></p>

- **Mona.driver** — небольшой драйвер CoreAudio (AudioServerPlugIn) на чистом C. Песочница coreaudiod не даёт драйверу
  читать другое железо, поэтому он создаёт два устройства с общими часами: скрытый выход и видимый
  одноканальный вход. Что звучит в первом, бит в бит выходит из второго.
- **Мост** — фоновый процесс без интерфейса. Он берёт выбранный канал, применяет усиление и лимитер
  и передаёт звук через lock-free SPSC-буфер в кубический ресэмплер. Ресэмплером управляет PI-регулятор по заполнению
  буфера. Он переводит любую частоту источника (от 44.1 до 192 кГц) и гасит дрейф часов, из-за которого
  обычно появляются периодические щелчки.
- **Меню** — отдельный процесс. С мостом оно общается только через `~/.config/mona/config.json` и `status.json`.
  macOS приглушает звук приложений с интерфейсом, когда другое приложение работает с голосом,
  поэтому звук идёт только через процесс без интерфейса.

Mona добавляет около **35 мс** задержки. Это немного по сравнению с собственными 100–200 мс Discord.

## Вопросы

<details>
<summary><b>Krisp режет голос, а «Стандартное» шумоподавление работает</b></summary>

Слишком тихий вход. Discord запускает Krisp *до* автоусиления, поэтому тихую речь он принимает за шум.
Прибавьте ручку Gain на карте или выберите в меню Mona **Усиление → +12 dB**.
</details>

<details>
<summary><b>В меню написано «Нет сигнала с карты»</b></summary>

Нет доступа к микрофону: включите **Системные настройки → Конфиденциальность и безопасность → Микрофон → Mona**.
</details>

<details>
<summary><b>Нет значка Mona в строке меню</b></summary>

Откройте Mona из Launchpad. Затем проверьте, что в **Системные настройки → Основные → Объекты входа и расширения** Mona включена.
</details>

<details>
<summary><b>Работает с OBS, Zoom, Telegram…?</b></summary>

Да. Mona — обычное устройство ввода, им может пользоваться любая программа.
</details>

<details>
<summary><b>Звук куда-то отправляется?</b></summary>

Нет. Всё остаётся на вашем Маке: сетевого кода в Mona нет.
</details>

## Командная строка

Установщик также добавляет команду `mona`:

```sh
mona list                                   # карты, названия каналов, частоты
mona set --device "Scarlett" --channel 2    # имя (или его часть) или UID
mona set --mix 1 --gain 6 --limiter on
mona status                                 # состояние моста, заполнение буфера, дрейф, обрывы
mona meter 10                               # 10 секунд записи с Mona и уровни
mona on | off
```

## Сборка из исходников

Нужны только Xcode Command Line Tools (`xcode-select --install`).

```sh
git clone https://github.com/rozeppo/mona && cd mona
make test       # симуляция DSP (дрейф, смена частоты, щелчки) + драйвер с имитацией HAL
./install.sh    # сборка и установка (спросит пароль)
make dist       # build/Mona-x.y.z.pkg
```

Релизы собирает GitHub Actions, когда отправляется тег `v*`.

## Удаление

Выполните в Терминале:

```sh
sudo /Applications/Mona.app/Contents/Resources/uninstall.sh
```

## Участие

Сообщения об ошибках и pull request'ы приветствуются. Подробнее — в [CONTRIBUTING.md](CONTRIBUTING.md).
Сообщая о проблеме, приложите вывод `mona status`.

## Лицензия

[MIT](LICENSE)

Сделано с помощью [Claude Code](https://claude.com/claude-code).
