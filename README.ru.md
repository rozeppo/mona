<div align="center">

<img src="assets/icon_1024.png" width="148" alt="Mona">

<a href="README.md"><img src="https://img.shields.io/badge/English-2b2f36?style=for-the-badge" alt="English"></a> <a href="README.ru.md"><img src="https://img.shields.io/badge/%D0%A0%D1%83%D1%81%D1%81%D0%BA%D0%B8%D0%B9-e6c987?style=for-the-badge" alt="Русский"></a>

# Mona

**Чистый моно-микрофон для Discord на macOS из любого канала любой аудиокарты.**

[![Build](https://github.com/taksovpallo/mona/actions/workflows/ci.yml/badge.svg)](https://github.com/taksovpallo/mona/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/taksovpallo/mona?color=e6c987)](https://github.com/taksovpallo/mona/releases/latest)
[![Downloads](https://img.shields.io/github/downloads/taksovpallo/mona/total?color=50684f)](https://github.com/taksovpallo/mona/releases)
![macOS](https://img.shields.io/badge/macOS-11%2B-black?logo=apple)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue)](LICENSE)

<a href="https://github.com/taksovpallo/mona/releases/latest/download/Mona.pkg"><img src="https://img.shields.io/badge/%D0%A1%D0%BA%D0%B0%D1%87%D0%B0%D1%82%D1%8C%20%D0%B4%D0%BB%D1%8F%20macOS-Mona.pkg-e6c987?style=for-the-badge&logo=apple&logoColor=white" alt="Скачать для macOS"></a>

[Все версии](https://github.com/taksovpallo/mona/releases) · [Как это работает](#как-это-работает) · [Вопросы](#вопросы)

</div>

---

Десктопный Discord на macOS часто **хрипит, обрывается или звучит «роботом»** с USB-аудиокартами
(Focusrite, Audient, Topping, MOTU, SSL, Arturia и другими). Хуже всего с картами, у которых много входов
или loopback-каналы. Discord сам пишет, что аудиоинтерфейсы на macOS не поддерживает. В браузере проблемы нет.

**Mona** даёт Discord то, с чем он работает хорошо: обычный **одноканальный микрофон 48 кГц**. Звук в него
идёт с выбранного входа карты, например с XLR, куда подключён ваш микрофон. Не нужны ни BlackHole,
ни Loopback, ни виртуальные микшеры.

## Возможности

- **Любая карта и любой канал.** Выбор прямо в строке меню, с названиями каналов вроде «Analogue 1».
- **Смесь двух входов**, например микрофон и гитара.
- **Усиление и мягкий лимитер.** Тихий микрофон нормально работает даже с шумодавом Krisp.
- **Без щелчков в долгих звонках.** Ресэмплер подстраивается под расхождение часов карты и Мака.
- **Лёгкая.** Работает, только пока микрофоном кто-то пользуется. Настройки карты не трогает, ваш DAW в безопасности.
- **Чистое удаление** одной командой, без следов в системе.
- Интерфейс на русском и английском. Работает на Apple Silicon и Intel.

## Установка

1. Скачайте **[Mona.pkg](https://github.com/taksovpallo/mona/releases/latest/download/Mona.pkg)** и откройте его.
2. Установщик пока не заверен Apple, поэтому macOS может его заблокировать. Откройте
   **Системные настройки → Конфиденциальность и безопасность**, нажмите **«Всё равно открыть»** и запустите установщик снова.
3. Когда macOS спросит доступ к микрофону для Mona, нажмите **«Разрешить»**.
4. Нажмите на значок <img src="assets/MonaTemplate@2x.png" height="14" alt="значок Mona"> в строке меню
   и выберите **Источник** и **Канал**.
5. В Discord: **Настройки → Голос и видео → Устройство ввода → Mona**.

После входа в систему Mona запускается сама.

## Как это работает

<p align="center"><img src="docs/how-it-works.svg" alt="Как работает Mona" width="860"></p>

- **Mona.driver** — небольшой драйвер CoreAudio (AudioServerPlugIn) на C. Песочница coreaudiod не даёт драйверу
  читать другое железо. Поэтому он создаёт два устройства с общими часами: скрытый выход и видимый
  одноканальный вход. Что звучит в первом, бит в бит выходит из второго.
- **Мост** — фоновый процесс без интерфейса. Он берёт нужный канал, применяет усиление и лимитер и передаёт
  звук через lock-free буфер в ресэмплер, который подстраивается под дрейф часов.
- **Меню** работает отдельным процессом. macOS приглушает звук приложений с интерфейсом, когда другое
  приложение работает с голосом, поэтому звук идёт только через процесс без интерфейса.

Задержка Mona около **35 мс**. Для сравнения: у самого Discord она 100–200 мс.

## Вопросы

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

## Командная строка

```sh
mona list                                   # карты, названия каналов, частоты
mona set --device "Scarlett" --channel 2    # имя (или часть имени) или UID
mona status                                 # состояние, заполнение буфера, дрейф, обрывы
mona meter 10                               # 10 секунд записи с Mona и уровни
mona on | off
```

## Сборка из исходников

Нужны только Xcode Command Line Tools (`xcode-select --install`).

```sh
git clone https://github.com/taksovpallo/mona && cd mona
make test && ./install.sh
```

## Удаление

Выполните в Терминале:

```sh
sudo /Applications/Mona.app/Contents/Resources/uninstall.sh
```

## Лицензия

[MIT](LICENSE)

Сделано с помощью [Claude Code](https://claude.com/claude-code).
