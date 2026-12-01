# Design

## Context

См. мотивацию и скоуп в `proposal.md`.

Текущее состояние кодовой базы:
- SwiftPM-пакет `Phasm` состоит из трёх исходных таргетов (`PhasmCore` — чистый Swift/Foundation; `PhasmApp` — AppKit + `GhosttyTerminal` + `STTextView`/`STPluginNeon`; `PhasmCLI` — бинарник `phasm`) и тестов `PhasmCoreTests`. Во всех трёх исходных таргетах `Package.swift` явно исключает `AGENTS.md`.
- Брендовые идентификаторы `Phasm` / `phasm` / `PHASM_` пронизывают `Package.swift`, `Packaging/Info.plist`, `Scripts/build-app.sh`, `Scripts/install.sh`, `.github/workflows/release.yml`, `ProjectStore` (`Library/Application Support/Phasm` и `Phasm-Dev`), `PhasmConfig` (`~/.config/phasm/config.toml`, `.phasm.toml`), `PhasmPlugin`, `ControlSocketServer` (`phasm.sock`, `com.phasm.*`), `PhasmCLIParser` и установщики хуков `Claude` / `Agy` / `Codex`.
- Иконка приложения собирается `Scripts/make-icns.sh` из `Packaging/AppIcon.png` (1024×1024) через `sips` + `iconutil`. Готовые упрощённые SVG-логотипы `HT01`–`HT05` уже находятся в `research/molotilka-concepts/logos/` (гитигнор).
- Палитра тем `PhasmColorPalette` в `Sources/PhasmCore/Config/PhasmTheme.swift` содержит только 2 уровня фона (`background` и `elevatedBackground`).
- `Sources/PhasmApp/DesignTokens.swift` (1053 строки) смешивает размеры, динамические цвета `PhasmColors`, расширения `NSColor`/`NSAlert`, hover-кнопки, titlebar-хелперы и HUD-панели.

Архитектурные ограничения (из `AGENTS.md`):
- `HammertimeCore` обязан оставаться чистым Swift/Foundation без зависимостей от AppKit, Ghostty и `STTextView`.
- Swift 6 strict concurrency: модели тем и конфига — `Sendable`, все AppKit-примитивы — `@MainActor`.
- Сборка `swift build` должна проходить без warning'ов, включая unhandled-file warning'и.

## Goals / Non-Goals

**Goals:**
- Выполнить чистый однопроходный ребрендинг (Вариант A) всех таргетов, путей, CLI, сокета, переменных окружения, бандлов, скриптов, CI и документации на `Hammertime` / `hammer`, сохранив `upstream` (`yushman/phasm`) только для чтения.
- Внедрить `HT01 · Bifrost Split` в стандартный пайплайн `Packaging/AppIcon.{svg,png,icns}` с воспроизводимой растеризацией SVG -> 1024×1024 PNG.
- Построить трёхслойную дизайн-систему **90/8/2 Islands**:
  1. Ядро (`HammertimeCore`): 4-ступенчатая лестница поверхностей + 3 семантических сигнала + встроенные пресеты `Islands Dark`, `Islands Light`, `Hammer Forge` + детерминированный fallback для всех существующих и пользовательских тем.
  2. Слой токенов (`HammertimeApp/DesignSystem/`): модульные `HTDesignTokens`, `HTColors`, `HTTypography` вместо монолитного `DesignTokens.swift`.
  3. Слой переиспользуемых AppKit-примитивов (`HTIslandView`, `HTIsolationChipView`, `HTStatusDotView`, `HTSegmentedPillView`, `HTActionButton`) с единым протоколом живого обновления `HTThemeRefreshable`.
- Подготовить стабильный фундамент для следующих OpenSpec changes Flagship-интерфейса (`terminal-first-shell`, `worktree-orchestrator`, `right-stage-panel`, `git-log-tree`) без повторного переименования файлов и API.

**Non-Goals:**
- Переделка геометрии главного окна (`MainWindowController` / `MainAreaViewController` / `LeftSidebarViewController`) под Terminal-First Flagship layout — это отдельный change `terminal-first-shell`.
- Реализация `git worktree` оркестрации, промоушна Local -> Worktree, правой панели `WKWebView` или нижнего дока Git Log Tree — это отдельные changes (`worktree-orchestrator`, `right-stage-panel`, `git-log-tree`).
- Автоматическая миграция или удаление пользовательских файлов `~/.config/phasm/` и старых записей `phasm` в конфигах хуков Claude/Agy/Codex.
- Изменение логики `Vendor/libghostty-spm` (`GhosttyTerminal` остаётся сторонним вендорным модулем с текущим именем пакета).

## Decisions

### 1. Чистый ребрендинг (Вариант A) без скрытого dual-branding в коде
- **Решение**: Переименовать пакет (`Hammertime`), директории и таргеты (`HammertimeCore`, `HammertimeApp`, `HammertimeCLI`, `HammertimeCoreTests`), исполняемый CLI (`hammer`), публичные типы (`PhasmConfig` -> `HammertimeConfig`, `PhasmTheme` -> `HammertimeTheme`, `PhasmColorPalette` -> `HammertimeColorPalette`, `PhasmProject` -> `HammertimeProject`, `PhasmProjectStore` -> `HammertimeProjectStore`, `PhasmPlugin` -> `HammertimePlugin`, `PhasmCLIParser` -> `HammertimeCLIParser`, `PhasmColors` -> `HTColors`, `PhasmAppDelegate` -> `HammertimeAppDelegate`), пути конфигов/сокета и переменные `HAMMERTIME_*`.
- **Почему**: При активном развитии собственной архитектуры (Flagship shell, worktree-оркестратор, Stage) двойные имена (`Phasm*` внутри `Hammertime`) создают постоянную когнитивную нагрузку и усложняют поиск/тесты. Полный ребрендинг до начала фич стоит ровно один чистый коммит/PR.
- **Альтернатива**: Оставить `PhasmCore` внутри и сменить только `CFBundleDisplayName` + иконку. Отклонено: расхождение между именем продукта, CLI `hammer`, конфигами и кодом будет мешать на всех следующих слайсах.
- **Исключение**: Вендорный пакет `Vendor/libghostty-spm` (`GhosttyKit_GhosttyTerminal.bundle`) не переименовываем — это внешняя интеграция Ghostty. Ресурсный бандл приложения обновляется на `Hammertime_HammertimeApp.bundle` (включая проверку в `.github/workflows/release.yml`).

### 2. Недеструктивное сосуществование со старыми конфигами и хуками `phasm`
- **Решение**: `Hammertime` читает только `~/.config/hammertime/`, `.hammertime.toml`, `~/Library/Application Support/Hammertime` (`Hammertime-Dev`), слушает `hammertime.sock` и ставит хуки под ключом `"hammertime"` с командой `hammer hook ...`. Старые конфиги `~/.config/phasm/` и старые хуки `phasm` не удаляются и не перезаписываются.
- **Почему**: Исключает потерю пользовательских настроек и позволяет запускать старый `Phasm.app` параллельно с `Hammertime-Dev.app` во время обкатки.
- **Альтернатива**: Неявный fallback-чтения `~/.config/phasm/config.toml` и переменных `PHASM_*`. Отклонено: неявный fallback маскирует неполный ребрендинг в тестах и приводит к трудноотлавливаемым коллизиям при совместном запуске двух приложений.

### 3. Пайплайн иконки `HT01 · Bifrost Split` (SVG -> 1024×1024 PNG -> ICNS)
- **Решение**:
  1. Зафиксировать канонический SVG `HT01 · Bifrost Split` в `Packaging/AppIcon.svg` (скопированный из утверждённого прототипа `hammertime-01-chrono-bifrost.svg`).
  2. Добавить шаг воспроизводимой растеризации `Packaging/AppIcon.svg` -> `Packaging/AppIcon.png` (`1024×1024`, sRGB RGBA с альфа-каналом) средствами встроенных утилит macOS (например, `qlmanage -t -s 1024` или компактный Swift/WebKit/CoreGraphics скрипт в `Scripts/make-icns.sh`, с проверкой фактических размеров `1024×1024` через `sips -g pixelWidth -g pixelHeight`).
  3. Вызывать существующий пайплайн `sips` + `iconutil` в `Scripts/make-icns.sh` для генерации `Packaging/AppIcon.icns`.
- **Почему**: На целевом Mac нет `rsvg-convert`/`inkscape`, но доступны `qlmanage`, `sips`, `iconutil` и `swift`. Сохранение `AppIcon.svg` + `AppIcon.png` + `AppIcon.icns` гарантирует, что смена логотипа на `HT02`–`HT05` в будущем потребует только замены `Packaging/AppIcon.svg` и перезапуска `Scripts/make-icns.sh`.
- **Альтернатива**: Вручную экспортировать PNG вне репозитория без воспроизводимого скрипта. Отклонено: легко получить расхождение между SVG и `.icns`.

### 4. Трёхслойная архитектура дизайн-системы 90/8/2 Islands
Граница ответственности между таргетами:

```text
+-----------------------------------------------------------------------+
| HammertimeCore (pure Swift/Foundation, Sendable, zero AppKit)         |
|  - HammertimeColorPalette:                                            |
|      4 surfaces: canvasFrame, islandSurface, islandElevated,          |
|                  terminalWell (+ selectionSurface)                    |
|      3 signals:  signalAttention, signalError, signalLive             |
|      legacy + syntax + 16 ANSI colors                                 |
|  - Deterministic fallback derivation via ColorPalette.blend(...)      |
|  - Built-in presets: islands-dark, islands-light, hammer-forge, ...   |
+-----------------------------------+-----------------------------------+
                                    | activePalette: HammertimeColorPalette?
                                    v
+-----------------------------------------------------------------------+
| HammertimeApp/DesignSystem/ (@MainActor, AppKit)                      |
|  Layer 1 (Tokens):                                                    |
|    HTDesignTokens.swift   - spacing, radii (11pt island), metrics     |
|    HTColors.swift         - dynamic NSColor resolving activePalette   |
|                             or Islands Dark/Light system defaults     |
|    HTTypography.swift     - SF Pro hierarchy + tabular monospaced     |
|    HTThemeRefreshable.swift - protocol + recursive refresh helper     |
|  Layer 2 (Primitives):                                                |
|    HTIslandView.swift        - rounded 11pt card + 1pt dynamic border |
|    HTIsolationChipView.swift - solid accent [WT] vs dashed [Local]    |
|    HTStatusDotView.swift     - 6pt status dot + opacity pulse         |
|    HTSegmentedPillView.swift - compact mode switcher pill             |
|    HTActionButton.swift      - neutral / primary / accent / attention |
|  Layer 3 (Legacy bridge during transition):                           |
|    HTChromeControls.swift    - existing HoverButton, TitlebarDragView,|
|                                FloatingHUDPanel, NSAlert helpers      |
+-----------------------------------------------------------------------+
```

- **Палитры по умолчанию (90/8/2)**:
  - `islands-dark`: `canvasFrame #0e1014`, `islandSurface #16181e`, `islandElevated #1c1f26`, `terminalWell #111318`, `selectionSurface #232834`, `accent #528bff`, `signalAttention #d99b26`, `signalError #dc5959`, `signalLive #47a86a`.
  - `islands-light`: `canvasFrame #e5e8ee`, `islandSurface #ffffff`, `islandElevated #f5f6f9`, `terminalWell #fafbfc`, `selectionSurface #e8eef9`, `accent #2f66d0`, `signalAttention #b57a14`, `signalError #c43d3d`, `signalLive #237a45`.
  - `hammer-forge`: тёмная палитра с нейтральными поверхностями `#0e1014`/`#16181e` и тёплым янтарным акцентом `#e6a23c`.
- **Обратная совместимость `[[themes]]` и Ghostty**:
  - Новые поля в `HammertimeColorPalette` имеют опциональные параметры в `init(...)` и соответствующие опциональные ключи в TOML (`canvas_frame`, `island_surface`, `island_elevated`, `terminal_well`, `selection_surface`, `signal_attention`, `signal_error`, `signal_live`).
  - Если поле не задано, `HammertimeColorPalette` вычисляет его детерминированно через `blend(...)`:
    - для тёмных тем: `canvasFrame = blend(background, "#000000", 0.22)`, `islandSurface = elevatedBackground`, `islandElevated = blend(elevatedBackground, foreground, 0.06)`, `terminalWell = background`;
    - для светлых тем: `canvasFrame = blend(background, foreground, 0.08)`, `islandSurface = "#ffffff"` (или `blend(background, "#ffffff", 0.70)`), `islandElevated = blend(background, foreground, 0.03)`, `terminalWell = background`;
    - сигналы по умолчанию берутся из ANSI-слотов палитры (green/yellow/red) либо дефолтов Islands.
  - Для тем `.system`, `.dark`, `.light` метод `resolvePalette` продолжает возвращать `nil` (сохраняя существующий контракт `HammertimeCore`), а `HTColors` в `HammertimeApp` использует динамические `NSColor(name: nil)` с дефолтами `Islands Dark` и `Islands Light`. При выборе `.preset("islands-dark")` / `.preset("islands-light")` возвращается явная `HammertimeColorPalette`.
- **Декомпозиция `DesignTokens.swift`**:
  - Монолитный `DesignTokens.swift` (1053 строки) разбивается на компактные файлы в `Sources/HammertimeApp/DesignSystem/`. Существующие контроллеры (`MainWindowController`, `LeftSidebarViewController`, `MainAreaViewController` и др.) переводятся на `HTColors` / `HTDesignTokens` / `HTChromeControls` с сохранением текущей визуальной работоспособности (подсветка окна, кнопки, HUD-панели), а новые `HT*`-примитивы готовы к немедленному подключению в следующих слайсах и проверены через unit-тесты токенов + сборку dev-бандла.
- **Живое обновление темы (`HTThemeRefreshable`)**:
  - Все `HT*`-примитивы реализуют `@MainActor protocol HTThemeRefreshable { func refreshTheme() }` и дополнительно вызывают `refreshTheme()` из `viewDidChangeEffectiveAppearance()`.
  - При переключении темы в `HammertimeAppDelegate` выполняется обход иерархии view каждого окна с вызовом `refreshTheme()` у всех узлов, реализующих `HTThemeRefreshable`, что гарантирует синхронное обновление `CALayer.backgroundColor`, `CALayer.borderColor` и атрибутированных строк.

### 5. Границы тестируемости
- Чистая логика (парсинг конфига и плагинов, иерархия тем, 4-ступенчатые поверхности, fallback-деривация, парсер CLI `hammer`, установщики хуков `claude`/`agy`/`codex`, сокет и UID-проверка, `ProjectStore`) покрывается unit-тестами в `Tests/HammertimeCoreTests/` (Swift Testing).
- AppKit-слой (`DesignSystem/`) верифицируется чистой сборкой `swift build` (Swift 6 strict concurrency), сборкой dev-бандла `./Scripts/build-app.sh --debug --dev --no-install` и проверкой структуры `dist/Hammertime-Dev.app` (Info.plist, `AppIcon.icns`, ресурсный бандл, CLI `hammer --help`).

## Risks / Trade-offs

- **Объёмный diff переименования (~60+ файлов)** -> Выполнять переименование послойно (`Package.swift` + директории -> `HammertimeCore` -> `HammertimeCLI` -> `HammertimeApp` -> `Tests` -> `Packaging`/`Scripts`/CI/docs), проверяя `swift build` и `swift test` после каждого крупного слоя; в финале прогнать аудит `rg -i phasm` по активным таргетам (исключая `research/` и исторические ссылки на `upstream`).
- **Ресурсный бандл SwiftPM (`Bundle.module`) в `.app` и `release.yml`** -> После переименования `Phasm_PhasmApp.bundle` станет `Hammertime_HammertimeApp.bundle`. Обязательно синхронно обновить `Scripts/build-app.sh` и `.github/workflows/release.yml`, и проверить наличие `Contents/Resources/Hammertime_HammertimeApp.bundle` и `GhosttyKit_GhosttyTerminal.bundle` в собранном `dist/Hammertime-Dev.app`.
- **Растеризация SVG средствами `qlmanage` может добавлять белую подложку или нестандартное имя файла** -> Проверить альфа-канал и геометрию `1024×1024` результата; если `qlmanage` даёт неидеальный рендер SVG, использовать короткий встроенный Swift-скрипт через `WebKit`/`NSBitmapImageRep` (или `CoreGraphics`) внутри `Scripts/make-icns.sh`, проверяя `pixelWidth == 1024`, `pixelHeight == 1024` и наличие alpha-канала.
- **Скрытая регрессия цветов в существующих контроллерах при переходе с `PhasmColors` на `HTColors`** -> Сохранить семантическое соответствие старых геттеров (`windowBackground` -> `canvasFrame`, `sidebarBackground` -> `islandSurface`, `tabBarBackground` -> `islandElevated`, `terminalBackground` -> `terminalWell`), чтобы текущий UI не деградировал до выхода слайса `terminal-first-shell`.
- **Остаточные упоминания `Phasm` в `Info.plist`, меню приложения (`NSMenu`) и `NSUserNotification`/уведомлениях** -> Включить в задачи отдельный аудит строковых литералов в `Sources/HammertimeApp/` и `Packaging/Info.plist`.

## Migration Plan

1. **Реализация `hammertime-foundation`** выполняется в последовательности из `tasks.md`:
   - Слой 0 (ребрендинг): пакет, таргеты, бандлы, иконка `HT01`, ядро, CLI `hammer`, приложение, тесты, скрипты, CI и документация.
   - Слой 1 (дизайн-система): 4-ступенчатая `HammertimeColorPalette`, пресеты `Islands Dark`/`Islands Light`/`Hammer Forge`, unit-тесты палитр, декомпозиция `DesignTokens.swift` в `Sources/HammertimeApp/DesignSystem/` и `HT*`-примитивы с `HTThemeRefreshable`.
2. **Локальная верификация**: `swift build` без warning'ов, `swift test`, `./Scripts/build-app.sh --debug --dev --no-install`, проверка содержимого `dist/Hammertime-Dev.app` и smoke-проверка `hammer --help` / `hammer hook agy`.
3. **Откат**: все изменения локализованы в одном OpenSpec change; до релизного тега `v*` и установки в `/Applications` старый `Phasm.app`, `~/.config/phasm/` и пользовательские хуки остаются нетронутыми.
4. **Разблокировка последующих слайсов Flagship** (отдельные OpenSpec changes после архивации `hammertime-foundation`):
   - `terminal-first-shell` — пересборка окна поверх `HTIslandView`, `HTSegmentedPillView`, `HTStatusDotView`.
   - `worktree-orchestrator` — модель Worktree vs Local поверх `HTIsolationChipView` и `HTActionButton`.
   - `right-stage-panel` — выезжающая правая панель Code / Diff / `WKWebView` Preview.
   - `git-log-tree` — нижний сворачиваемый док истории Git.
