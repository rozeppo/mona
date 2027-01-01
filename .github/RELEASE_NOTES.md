**Что нового в 1.5.1**

- Индикаторы INPUT / OUTPUT: одна полоска = 1 dB, между числами 36 30 24 18 12 6 0 ровно 6 полосок — уровень считается от ближайшего числа (−20 = вторая полоска после 24)

**В 1.5.0**

- Индикаторы INPUT / OUTPUT как на студийном железе: числа через каждые 6 dB (42 36 30 24 18 12 6 0), каждая ячейка — своё число (2 dB), при −18 полоса кончается ровно на 18
- Жёлтый от −6, красный только 0 и выше
- На странице программы индикаторам хватает места на все числа: меню пресетов и кнопки стали компактнее

**В 1.4.9**

- Лог Mona больше не растёт без конца: не больше ~4 МБ на диске
- Проверка громкости по петле карты выключена по умолчанию (включается файлом ~/.config/mona/level-check)

**В 1.4.8**

- Исправлено: после 1.4.7 пропадал звук программы, идущей через Mona (например Chrome с компрессором). Если звук не вернулся — перезапусти эту программу
- Громкость программ на картах с несколькими выходами (например Topping E2x2) теперь честная: раньше Mona брала звук программы на 9,6 dB тише, и через Mona он звучал тише. Проверено по петле самой карты — цифры совпадают
- Новую версию видно сразу: синяя точка на значке Mona и строка «Вышла Mona … — обновить» первой в меню
- Обновление больше не перезапускает звук Мака без нужды (раньше звук мог пропасть на несколько минут)

**В 1.4.7**

- Компрессор программы больше не делает её громче: подъём MAKEUP у программ начинается с 0 dB (у голоса остаётся +6)
- Ручки MAKEUP и DRIVE: 0 теперь строго наверху
- Меню: живой индикатор микрофона в стиле строк громкости, виден всегда; под ним — какие программы идут в микрофон
- «Вход и выход» показывает программы, которые идут в микрофон
- Двойной клик по верху окна разворачивает его, как в любой программе Mac
- График компрессора больше не залезает под подписи

**В 1.4.6**

- Проверка обновлений в меню больше не пропадает: после «последняя версия» есть «Проверить снова», а при открытии меню Mona сама проверяет обновления
- Обновления находятся, даже когда GitHub ограничивает число запросов с твоего адреса

**В 1.4.5**

- Громкость каждой играющей программы видна слева в реальном времени — даже без эффектов (звук программы при этом не меняется)
- Исправлено: цифры уровня в шапке обрезались в узком окне

**В 1.4.4**

- Исправлено: прибор лампового компрессора светился, когда модуль выключен (щелчок по GR / OUTPUT зажигал его). Теперь он горит и двигается только при включённом компрессоре

**И всё из 1.4.3**

- Модули и плагины — одна цепочка: перетаскивай что угодно в любой порядок, звук обрабатывается именно так (⌘Z отменяет)
- До 10 своих плагинов в цепочке; длинные имена сокращаются, полное имя — в подсказке; значок AU отличает твои плагины от встроенных
- Плагины можно копировать, вырезать, дублировать и вставлять — с настройками, в том числе на другую страницу (правый щелчок или ⌘C / ⌘V / ⌘D)
- Новая версия видна сама: окно проверяет GitHub, показывает «что нового» и значок «↑» в списке слева
- Индикаторы как на пульте: шкала dB под INPUT / OUTPUT, цифры уровня больше не прыгают, у порога гейта — кольцо светодиодов
- Всё выровнено по центру: надписи, крестики, стрелки, шапки панелей
- Исправлено: MUTE и TO MIC на странице программы не нажимались; в списке слева понятно, кто слышит программу

**What's new in 1.5.1**

- INPUT / OUTPUT meters: one LED = 1 dB, exactly six LEDs between the numbers 36 30 24 18 12 6 0, so a level is counted off the nearest number (−20 = two past 24)

**In 1.5.0**

- INPUT / OUTPUT meters as on studio hardware: numbers every 6 dB (42 36 30 24 18 12 6 0), each LED is one number (2 dB), at −18 the bar ends right on 18
- Yellow from −6, red only at 0 and over
- On an app page the meters have room for every number: the preset menu and buttons are more compact

**In 1.4.9**

- Mona's log no longer grows without end: at most ~4 MB on disk
- The level check against the interface's loopback is off by default (turn it on with the file ~/.config/mona/level-check)

**In 1.4.8**

- Fixed: after 1.4.7 an app played through Mona (e.g. Chrome with its compressor on) could go silent. If it stays silent, restart that app
- App levels on interfaces with more than two outputs (e.g. Topping E2x2) are now right: Mona took an app's sound 9.6 dB low, so it also played quieter through Mona. Checked against the interface's own loopback: the numbers match
- A new version shows at once: a blue dot on the Mona icon and "Mona … is out — update" first in the menu
- An update no longer restarts the Mac's sound without need (sound could drop out for minutes)

**In 1.4.7**

- An app's compressor no longer makes it louder: an app's MAKEUP starts at 0 dB (the voice keeps +6)
- MAKEUP and DRIVE knobs: 0 is straight up
- Menu: a live microphone meter styled as the volume rows, always shown, with the apps sent into the mic
- "Input & output" shows the apps sent to the microphone
- Double-clicking the top of the window zooms it, as in any Mac app
- The compressor display no longer runs under its legend

**In 1.4.6**

- The menu's update check no longer disappears: after "up to date" there is "Check again", and opening the menu checks by itself
- Updates are found even when GitHub rate-limits your address

**In 1.4.5**

- Every playing app's level shows live in the sidebar, also with no effects on (its sound is not changed)
- Fixed: the level numbers in the header were cut in a narrow window

**In 1.4.4**

- Fixed: the tube compressor's meter lit up with the module off (clicking GR / OUTPUT switched it on). It now glows and moves only while the compressor is on

**Plus everything from 1.4.3**

- Modules and plugins are one chain: drag anything into any order, and the sound is processed in that order (⌘Z undoes)
- Up to 10 of your plugins per chain; long names shorten, the full name is in the tooltip; an AU badge tells your plugins from the built-in ones
- Copy, cut, duplicate and paste plugins with their settings, also to another page (right click or ⌘C / ⌘V / ⌘D)
- New versions show up by themselves: the window asks GitHub, shows what is new and a "↑" badge in the sidebar
- Meters like a desk: a dB scale under INPUT / OUTPUT, level numbers no longer jump, an LED ring on the gate threshold
- Everything is centred: labels, ×, arrows, panel headers
- Fixed: MUTE and TO MIC on app pages did not click; the sidebar says who hears an app

Mona 1.3.0 and older cannot update themselves: install this version by hand once.

Download **Mona.pkg** below · macOS 11+ (app sound: macOS 14.2+) · full list in [CHANGELOG.md](https://github.com/rozeppo/mona/blob/main/CHANGELOG.md)
