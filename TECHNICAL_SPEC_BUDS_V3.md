# TECHNICAL_SPEC_BUDS_V3: Каталог ошибок модуля Buds и концепция увеличения иконок плеера без расширения окна

- **Репозиторий**: `/Users/vlad/notch-workspace/boring.notch`
- **Контекст**: Сборка от `2026-12-01 13:00` заработала — наушники отображаются в чёлке. Данный документ собирает все ошибки и узкие места, выявленные при аудите текущей реализации модуля `Buds` и компактного сплит-плеера (`NotchHomeView`), а также предлагает готовые варианты редизайна плеера для увеличения кнопок и иконок **без увеличения ширины окна (`576 pt`)**.

---

## ЧАСТЬ 1. Найденные ошибки и недочёты

### Сводная таблица

| ID | Приоритет | Подсистема | Краткое описание | Файл(ы) |
|---|---|---|---|---|
| `BUDS-ERR-01` | **High** | Settings / State | `BudsSettingsView` проверяет `connectedModel != nil` вместо `isConnected`; после `handOffToPhone`, сна или закрытия кейса блокируется `connectionPicker` и не работает fallback «Вернуть на Mac» | `BudsSettingsView.swift`, `BudsManager.swift` |
| `BUDS-ERR-02` | **High** | Layout / Player UI | Переполнение левого столбца плеера в режиме Яндекс Музыки (`239 pt` кнопок в колонке `221–231 pt`), двойные боковые поля (`86–96 pt` пустого отступа) и слишком мелкие иконки (`11.5–14.5 pt`) | `NotchHomeView.swift`, `ContentView.swift`, `BoringViewModel.swift`, `matters.swift` |
| `BUDS-ERR-03` | **Medium** | Bluetooth / Protocol | Ошибка парсера `extractMessage()`: при повреждённом заголовке с `size == 0` (`frameLength == 4 < 5`) буфер RX застревает на первом байте навсегда | `BudsManager.swift` |
| `BUDS-ERR-04` | **Medium** | Bluetooth / Protocol | Декодеры `SppMessage` (`0xFE`, `0xFD`, `0xFC`) не проверяют `CRC16`, хотя энкодер добавляет `CRC16.ccitt` | `SppMessage.swift` |
| `BUDS-ERR-05` | **Medium** | Bluetooth / Auto-Connect | Избыточный тернарник в `preferredPairedBuds()` возвращает устройство даже при `isConnected() == false`, из-за чего фоновый поллинг пытается открывать RFCOMM для выключенных в кейсе наушников каждые `15с` | `BudsManager.swift` |
| `BUDS-ERR-06` | **Medium** | Bluetooth / State | `handOffToPhone()` не сбрасывает `connectGeneration`, `connectedDevice`, `connectedModel` и `receiveBuffer` | `BudsManager.swift` |
| `BUDS-ERR-07` | **Medium** | Bluetooth / Connect | `connect(to:model:silent:)` записывает `connectedModel`/`Name`/`Address` и `Defaults[.budsSavedAddress]` до фактического успеха RFCOMM; `failConnect()` их не очищает | `BudsManager.swift` |
| `BUDS-ERR-08` | **Medium** | Bluetooth / Timeouts | `connectViaRFCOMM` игнорирует `IOReturn` синхронного отказа `openRFCOMMChannelAsync`, а `resolveChannel` спит до `8с` в `Thread.sleep` без проверки отмены / поколения | `BudsManager.swift` |
| `BUDS-ERR-09` | **Low** | Settings / Find Buds | Локальные `@State muteLeft/muteRight` в `BudsSettingsView` не сбрасываются при остановке поиска через `stopTransientModes()` или разрыв связи | `BudsSettingsView.swift`, `BudsManager.swift` |
| `BUDS-ERR-10` | **Low** | UI / Localization | Смешанный язык интерфейса в модуле Buds (`Normal`, `Noise control`, `Single`/`Multipoint` рядом с русскими подписями) | `EqualizerPreset.swift`, `TouchControls.swift`, `NoiseControlMode.swift`, `BudsControlCardView.swift` |

---

### Подробный разбор ошибок

#### `BUDS-ERR-01` (High) — Сломанная логика отображения состояния подключения в `BudsSettingsView`
- **Где**:
  - `boringNotch/Buds/Views/BudsSettingsView.swift:44-62`
  - `boringNotch/Buds/BudsManager.swift:213-227`, `:279-294`, `:1484-1503`
- **В чём ошибка**:
  1. `disconnect()` (`BudsManager.swift:190`) очищает `connectedModel = nil`, а `handOffToPhone()` (`L213-227`), `prepareForSleep()` (`L279-294`) и `rfcommChannelClosed` (`L1484-1503`) сбрасывают `isConnected = false`, **но оставляют `connectedModel` ненулевым**.
  2. `BudsSettingsView.swift:44` проверяет только `if let model = manager.connectedModel` (без `manager.isConnected`).
- **Последствия**:
  - Когда наушники убраны в кейс, Mac ушёл в сон или нажата кнопка «Передать на телефон» (`iphone`), окно **Настройки → Galaxy Buds** продолжает рисовать `connectedCard(model:)` со старым зарядом батареи и кнопкой «Отключить».
  - Блок «Наушники переданы на телефон» + «Вернуть на Mac» на `BudsSettingsView.swift:47-60` в `else`-ветке оказывается недостижимым после `handOffToPhone()`, а `connectionPicker` (список устройств и кнопка «Сканировать») становится недоступен, пока вручную не нажать «Отключить».
- **Как исправить**:
  - В `BudsSettingsView.swift:44` использовать `if manager.isConnected, let model = manager.connectedModel`.
  - В `BudsManager.swift` сбрасывать `connectedModel = nil` (и при необходимости `connectedName`/`connectedAddress`) в `handOffToPhone()`, `prepareForSleep()`, `rfcommChannelClosed` и `failConnect()`.

---

#### `BUDS-ERR-02` (High) — Переполнение ширины компактного плеера и двойные поля
- **Где**:
  - `boringNotch/models/BoringViewModel.swift:281` (`width = showsBudsInHome ? 576 : 520`)
  - `boringNotch/ContentView.swift:179-185` + `boringNotch/sizing/matters.swift:20`
  - `boringNotch/components/Notch/NotchHomeView.swift:54-85`, `:265-483`
- **Точная математика проблемы**:
  - При ширине чёлки `576 pt` `ContentView` забирает снаружи по `19 + 10 = 29 pt` с каждой стороны при включённом `cornerRadiusScaling` (или `24 + 10 = 34 pt`, если выключен) — итого **`58–68 pt`**.
  - `NotchHomeView.swift:82` добавляет ещё `.padding(.horizontal, 14)` — ещё **`28 pt`** пустого отступа.
  - Суммарно **`86–96 pt`** уходит только на боковые поля внутри чёрной шторки.
  - Карточка наушников (`234 pt`) + разделитель (`1 pt`) + два `spacing: 12` (`24 pt`) забирают **`259 pt`**.
  - Левой колонке плеера остаётся **`231 pt`** (или **`221 pt`** без `cornerRadiusScaling`).
  - При этом в режиме Яндекс Музыки (`isYandexPlaying == true`, 8 кнопок: `list.bullet` `24`, `shuffle` `24`, `backward` `26`, `play` `34`, `forward` `26`, `heart` `24`, `plus` `24`, `laptopcomputer` `24` + интервалы и внутренний `.padding(.horizontal, 2)`) нижний ряд `playerControlsRow` требует **`239 pt`** — на **`8–18 pt` больше**, чем доступно.
  - Все кнопки в `isCompactPlayer` ужаты до `24–26 pt` с иконками `11.5–12 pt` (`play` `34 pt` / `14.5 pt`), из-за чего целиться в них неудобно и визуально они проигрывают правому блоку Buds.

---

#### `BUDS-ERR-03` (Medium) — Залипание RX-буфера при битом SPP-фрейме с нулевой длиной
- **Где**: `boringNotch/Buds/BudsManager.swift:1118-1145` (`extractMessage()`)
- **В чём ошибка**:
  - Для преамбулы `0xFE`/`0xFD`/`0xFC` вычисляется `frameLength = size + 4`.
  - Если из-за шума на канале байт преамбулы совпал, но вычисленный `size == 0`, то `frameLength == 4`, и проверка `guard frameLength >= 5, receiveBuffer.count >= frameLength` возвращает `nil` **без удаления мусорного байта** (`receiveBuffer.removeFirst()`).
  - Буфер `receiveBuffer` навсегда застревает на этом байте, пока канал не будет закрыт.
  - Также рекурсивный `return extractMessage()` при длинном потоке битых байтов стоит заменить на цикл `while`.
- **Как исправить**:
  - При `frameLength < 5` сдвигать буфер (`receiveBuffer.removeFirst()`) и продолжать цикл разбора вместо `return nil`.

---

#### `BUDS-ERR-04` (Medium) — Отсутствие проверки `CRC16` при декодировании входящих пакетов
- **Где**: `boringNotch/Buds/Protocol/SppMessage.swift:96-156` (`decodeLegacy`, `decodeStandard`, `decodeSmep`)
- **В чём ошибка**:
  - При отправке `encodeLegacy` / `encodeStandard` считают `CRC16.ccitt(...)` и прикладывают 2 байта контрольной суммы, однако при приёме ни один `decode*` CRC не проверяет.
  - Случайное совпадение стартового/конечного маркеров (`0xFD...0xDD`) в сдвинутом буфере способно записать некорректные значения батареи, ANC или эквалайзера.
- **Как исправить**:
  - Проверять `CRC16.ccitt` по `msgId + payload` в `decodeLegacy`, `decodeStandard` и `decodeSmep` и возвращать `nil` при несовпадении.

---

#### `BUDS-ERR-05` (Medium) — Мёртвая ветка в `preferredPairedBuds()` и фоновый поллинг отключённых наушников
- **Где**: `boringNotch/Buds/BudsManager.swift:453-469`
- **В чём ошибка**:
  ```swift
  if let saved = Defaults[.budsSavedAddress],
     let match = paired.first(where: { $0.addressString == saved }) {
      return match.isConnected()
          ? match
          : paired.first(where: { $0.addressString == saved })
  }
  ```
  Обе ветки тернарного оператора возвращают один и тот же `match`. В результате таймер `pollAutoConnect` каждые `15с` (`autoConnectCooldown`) пытается открыть соединение через `resolveChannel` -> `openConnection()` даже когда наушники реально выключены в закрытом кейсе.
- **Как исправить**:
  - Убрать дублирующую проверку и для тихого таймерного опроса (`!force`) дополнительно проверять, что либо `match.isConnected()` `true`, либо устройство присутствует среди активных аудиоустройств `AudioOutputDeviceManager` (чтобы не ломать случаи, где `IOBluetoothDevice.isConnected()` ложно возвращает `false`, пока звук уже подключён).

---

#### `BUDS-ERR-06` (Medium) — Неполный сброс состояния в `handOffToPhone()`
- **Где**: `boringNotch/Buds/BudsManager.swift:213-227`
- **В чём ошибка**:
  - В отличие от `disconnect()` (`L174-198`), `handOffToPhone()` не делает `connectGeneration &+= 1`, не обнуляет `connectedDevice = nil`, `connectedModel = nil` и не очищает `receiveBuffer = Data()`.
  - Если в момент нажатия «Передать на телефон» в фоне выполнялась попытка подключения, её отложенный результат не отсекается сменой `connectGeneration`.

---

#### `BUDS-ERR-07` (Medium) — Преждевременная запись `connectedModel` и `budsSavedAddress` до установления связи
- **Где**: `boringNotch/Buds/BudsManager.swift:613-618`, `:838-850`
- **В чём ошибка**:
  - `connect(to:model:silent:)` записывает `connectedModel`, `connectedName`, `connectedAddress` и сохраняет `Defaults[.budsSavedAddress]` / `Defaults[.budsSavedModelRaw]` ещё до того, как RFCOMM фактически открылся.
  - `failConnect()` сбрасывает `isConnecting`, но оставляет `connectedName`/`connectedAddress`/`connectedModel`.
- **Как исправить**:
  - Сохранять `Defaults[.budsSavedAddress]` / `Defaults[.budsSavedModelRaw]` в `markConnected()` (либо только при явном выборе пользователя), а в `failConnect()` очищать `connectedModel`, `connectedName`, `connectedAddress` (и при неуспехе не оставлять старые метаданные).

---

#### `BUDS-ERR-08` (Medium) — Игнорирование синхронной ошибки `openRFCOMMChannelAsync` и неотменяемый `Thread.sleep` в `resolveChannel`
- **Где**: `boringNotch/Buds/BudsManager.swift:718-753`, `:777-806`
- **В чём ошибка**:
  - В `connectViaRFCOMM` (`L784`) возвращаемый статус `openRFCOMMChannelAsync` отбрасывается (`_ = ...`). Если вызов сразу вернул ошибку и `channel == nil`, цикл всё равно ждёт до `10с` (`100` итераций по `100ms`), прежде чем заметить сбой (если не пришёл delegate).
  - В `resolveChannel` (`L744-750`) цикл `for _ in 0..<40 { Thread.sleep(forTimeInterval: 0.2) }` не проверяет отмену или смену `connectGeneration`, блокируя фоновый поток до `8с` даже после `cancelInFlightConnect()` или `prepareForSleep()`.

---

#### `BUDS-ERR-09` (Low) — Рассинхрон галочек `Mute L/R` в настройках поиска наушников
- **Где**: `boringNotch/Buds/Views/BudsSettingsView.swift:24-25`, `:113-116`, `:585-594`
- **В чём ошибка**:
  - Флаги `muteLeft` и `muteRight` хранятся в локальном `@State` View и не сбрасываются при автоматическом выключении звонка (`stopTransientModes()`, закрытие чёлки, разрыв RFCOMM).
- **Как исправить**:
  - Перенести `isLeftMuted` / `isRightMuted` в `BudsManager` (или сбрасывать в `onChange(of: manager.isFindingBuds)`).

---

#### `BUDS-ERR-10` (Low) — Смешение языков в UI Buds
- **Где**: `EqualizerPreset.swift`, `TouchControls.swift`, `NoiseControlMode.swift`, `BudsControlCardView.swift`, `BudsSettingsView.swift`
- **В чём ошибка**:
  - Основные заголовки, тосты и подписи на русском («В кейсе», «Касания выкл», «Определение диалогов», «Найти»), а значения пикеров и статусов — на английском (`Normal`, `Noise control`, `Single`/`Multipoint`, `Bass Boost`). Краткие термины вроде `ANC` / `EQ` допустимы в компактной карточке, но пункты в `BudsSettingsView` лучше привести к единому языку.

---

## ЧАСТЬ 2. Концепция интерфейса: как увеличить значки плеера без расширения окна (`<= 576 pt`)

### Главная причина проблемы

Окно **не нужно расширять**: проблема не в нехватке общей ширины `576 pt`, а в двух вещах:
1. **`86–96 pt` ширины просто сгорает в пустых боковых полях** из-за дублирования `.padding(.horizontal)` в `ContentView.swift` (`29–34 pt` с каждой стороны) + `NotchHomeView.swift:82` (ещё по `14 pt` с каждой стороны) + внутренних паддингов.
2. **В одну строку плеера запихнули 8 кнопок** (`list.bullet`, `shuffle`, `backward`, `play`, `forward`, `heart`, `plus`, `laptopcomputer`). В ширину `~230 pt` 8 кнопок физически помещаются только в микроформате `24×24 pt` с иконками `11.5 pt`.

### Базовый шаг (обязательный для любого варианта ниже): вернуть `~34–38 pt` без изменения ширины окна

1. **Убрать двойные горизонтальные поля в `NotchHomeView.swift`:**
   - В `NotchHomeView.swift:82` уменьшить `.padding(.horizontal, 14)` до **`4 pt`** (внешний `ContentView` уже отступает `29–34 pt`, что больше радиуса нижнего скругления `24 pt` — клиппинг углов невозможен, чистый отступ до края остаётся `33–38 pt`).
   - Убрать лишние `.padding(.horizontal, 4)` / `.padding(.horizontal, 2)` внутри `playerHeader`, `isolatedProgressSlider` и `playerControlsRow`.
   - Это сразу бесплатно возвращает **`+20 pt`** ширины.
2. **Чуть уплотнить правую часть и зазор:**
   - Разделитель `HStack(spacing: 12)` (`NotchHomeView.swift:54`) уменьшить до `spacing: 10` (**`+4 pt`**).
   - Ширину `BudsControlCardView` (`L73`) поставить **`222 pt`** вместо `234 pt` (**`+12 pt`**; в первой версии карточка вообще была `214 pt`, так что `222 pt` свободно вмещает все 3 сегмента режима, `Galaxy Buds3`, ползунок ANC и 3 нижние пилюли).
- **Итог без расширения `576 pt`**: левая колонка вырастает с **`221–231 pt`** до **`257–267 pt`** (`+36 pt`)! При желании окно можно даже немного ужать (например, до `564–570 pt`) и всё равно остаться в плюсе.

---

### Три варианта перекомпоновки плеера (выбор за пользователем)

#### Вариант 1 (Рекомендуемый) — Разгрузить нижний ряд: 5–6 крупных кнопок вместо 8

Идея: перенести редкие/вторичные действия с треком из нижнего ряда наверх в строку трека (`playerHeader`), где уже есть круглая кнопка **`•••`**, а нижний ряд оставить только для управления воспроизведением и быстрых дроверов.

- **Что меняется в `playerHeader` (верхняя строка):**
  - **«Добавить в плейлист» (`plus`)** переносится внутрь уже существующего меню **`•••`** (рядом с `Open Music App` и `Copy Track Title`).
  - **«Лайк» (`heart`)** ставится в шапке трека **рядом с `•••`** (кнопки `24×24` и `24×24`, расстояние `5 pt`), либо тоже в меню при желании максимально чистой шапки.
  - Название трека и артист при этом всё ещё имеют `~155–165 pt` ширины (`marquee` / `.lineLimit(1)`), что вполне читаемо.
- **Что остаётся в нижнем ряду `playerControlsRow`:**
  - **Подвариант 1А (6 кнопок в ряд):** `[Очередь] [Шаффл]`  ·  `[Назад] [PLAY] [Вперёд]`  ·  `[Устройства]`
    - Размеры кнопок:
      - Вторичные (`list.bullet`, `shuffle`, `laptopcomputer`): **`28×28 pt`**, иконка **`13 pt`** (как в широком плеере!).
      - Транспорт (`backward`, `forward`): **`30×30 pt`**, иконка **`13.5 pt`**.
      - Главная кнопка (`play`/`pause`): **`38×38 pt`**, иконка **`16 pt`**.
    - Суммарная ширина при отступах `4 / 8 / 6 pt`: `28 + 4 + 28 + 8 + 30 + 6 + 38 + 6 + 30 + 8 + 28 = 214 pt` при доступных **`257–267 pt`** (свободный запас `43–53 pt`, ничего не жмётся к разделителю!).
  - **Подвариант 1Б (5 кнопок в ряд — максимальный размер как в полном плеере!):**
    Если **`shuffle`** также перенести наверх рядом с `•••` (или внутрь drawer «Очередь», либо оставить внизу `list.bullet` + `shuffle` убрав `plus`+`heart`), то для 5 кнопок `[Очередь] · [Назад] [PLAY] [Вперёд] · [Устройства]` помещаются **полноразмерные кнопки широкого плеера 1-в-1**:
    - Вторичные: **`30×30 pt`** (иконка **`13 pt`**)
    - `backward` / `forward`: **`32×32 pt`** (иконка **`14 pt`**)
    - `play` / `pause`: **`40–42×40–42 pt`** (иконка **`16.5–17 pt`**)
    - Общая ширина: `~204–212 pt` из `257–267 pt` — визуально ощущается как полноценный, не урезанный плеер.

- **Плюсы**: окно не расширяется ни на пиксель (`576 pt`), высота чёлки тоже не растёт (`168 pt`), кнопки вырастают до размеров обычного плеера, уходит теснота у разделителя.
- **Минусы**: кнопка `plus` («В плейлист») становится на 1 клик глубже (в меню `•••`), кнопка `heart` уезжает вверх к `•••`.

---

#### Вариант 2 — Верхняя панель действий под обложкой (2 компактные зоны слева: утилиты в шапке, весь низ — только транспорт + лайк/шаффл)

Идея: разделить роли по уровням логически:
- **Нижний ряд (`playerControlsRow`)** = только плеерная классика **5 кнопок**:
  `[Shuffle]` · `[Backward] [PLAY 40×40] [Forward]` · `[Heart]`
  Кнопки крупные (`28 / 32 / 40 / 32 / 28`, иконки `13–17 pt`), идеально центрированы под прогресс-баром.
- **Переключатели нижнего дровера (`Очередь` и `Устройства/Громкость`) и `+` (плейлист)** — в компактной группе справа от названия трека (вместо одинокой `•••`: например `[Очередь] [Вывод] [•••]` по `24×24 pt`, или одна общая кнопка дровера + `•••`, а внутри дровера всегда видны вкладки `Очередь | Вывод | Приложения`).
- **Плюсы**: самые частые музыкальные кнопки (`shuffle`, `prev`, `play`, `next`, `like`) в нижнем ряду получаются максимально крупными и симметричными.
- **Минусы**: правая часть `playerHeader` становится чуть шире (`~80 pt`), сокращая ширину текста длинных названий треков примерно до `125–130 pt`.

---

#### Вариант 3 — Коллапс правого блока Buds в мини-полосу / отказ от части текстовых подписей в Buds (для сохранения всех 8 кнопок снизу)

Идея: если важно сохранить **все 7–8 кнопок плеера именно в нижнем ряду**, можно сжать саму карточку `BudsControlCardView` со `234 pt` до **`190–196 pt`**, убрав в `BudsListenModePicker` текстовые подписи в компактном режиме (оставить только крупные понятные иконки с `.help(...)` тултипами: зачёркнутый ear/speaker · ear · ANC) и сделав нижнюю полоску `EQ | bell` чуть плотнее.
- Тогда левая колонка плеера вырастает до **`~293–303 pt`** — туда помещаются все `7–8` кнопок в увеличенном размере (`26–28 / 30 / 38 pt`) **при той же ширине окна `576 pt`** (или даже `560 pt`).
- **Минусы**: карточка Buds без подписей (`Off / Ambient / ANC`) менее самоочевидна при первом взгляде.

---

### Рекомендуемый выбор

Оптимальный баланс по эргономике и визуалу — **Вариант 1 (подвариант 1А или 1Б)**:
1. Убрать дублирующий внутренний `.padding(.horizontal, 14)` -> `4 pt` в `NotchHomeView.swift` и сделать ширину карточки Buds `222 pt` (`+36 pt` левой колонке бесплатно, окно остаётся `576 pt` или даже `570 pt`).
2. Перенести редкий `+` (добавление в плейлист) в меню `•••`, а `heart` (лайк) поднять в шапку слева от `•••` (или вместе с `+`).
3. Увеличить кнопки нижнего ряда (`list`, `shuffle`, `backward`, `play`, `forward`, `laptopcomputer`) с `24/26/34 pt` (`11.5–14.5 pt`) до **`28/30/38 pt`** (`13–16 pt`) — или до полных **`30/32/40 pt`** при `5` кнопках, если перенести и `shuffle` в шапку/меню.

---

## ЧАСТЬ 3. План доработки (следующий шаг после подтверждения варианта UI)

1. Исправить логические и протокольные баги из Части 1 (`BUDS-ERR-01` .. `BUDS-ERR-09`, опционально `BUDS-ERR-10`).
2. Реализовать выбранный вариант редизайна плеера (`BUDS-ERR-02` + Часть 2) с проверкой на кейсах: Яндекс Музыка (`heart` + `plus`), Apple Music/Spotify (без `plus`), включённый и выключенный `cornerRadiusScaling`.
3. Проверить обе сборки (`Debug` и `Release`) с `0` Swift-ворнингов и обновить приложение через `./install.sh`.
