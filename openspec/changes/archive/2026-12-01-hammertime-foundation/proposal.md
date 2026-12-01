# Proposal

## Why

Форк `Phasm` переходит в самостоятельный продукт **Hammertime** (внутреннее разговорное название — Молотилка) — нативную macOS-IDE для оркестрации CLI AI-агентов в терминалах с изолированными git worktree. Сейчас вся кодовая база, сборка, CLI, конфиги и пути хранения жёстко привязаны к бренду `Phasm`, а визуальный слой сосредоточен в одном 1053-строчном файле `DesignTokens.swift` с двухступенчатой палитрой без готовых примитивов под «островной» интерфейс. Если сначала сделать чистый ребрендинг и ввести трёхслойную дизайн-систему **90/8/2 Islands**, все последующие фичи Flagship-интерфейса будут строиться сразу на финальных именах таргетов, CLI `hammer` и единых UI-токенах без двойной миграции.

## What Changes

- **BREAKING**: Полный чистый ребрендинг пакета, таргетов и публичных идентификаторов из `Phasm` в `Hammertime`:
  - SwiftPM-пакет `Hammertime`, таргеты и продукты: `HammertimeCore`, `HammertimeApp`, `HammertimeCLI` (исполняемый CLI `hammer`), `HammertimeCoreTests`.
  - macOS-бандл и идентификаторы: `Hammertime.app` (`dev.hammertime.app`) и изолированный dev-бандл `Hammertime-Dev.app` (`dev.hammertime.app.dev`), хранилища `~/Library/Application Support/Hammertime` и `Hammertime-Dev`, очереди `com.hammertime.*`.
  - Конфигурация, плагины, IPC и окружение: `~/.config/hammertime/config.toml`, `~/.config/hammertime/plugins/*/plugin.toml`, проектный `.hammertime.toml`, `.hammertime/plugins/`, сокет `hammertime.sock`, переменные `HAMMERTIME_SOCKET`, `HAMMERTIME_SESSION_ID`, `HAMMERTIME_WORKSPACE_ID`, `HAMMERTIME_DEV`, `HAMMERTIME_FILE`, `HAMMERTIME_LINE`, `HAMMERTIME_SELECTION`, `HAMMERTIME_WORKSPACE`, `HAMMERTIME_PLUGIN_DIR`, `HAMMERTIME_CLI`.
  - Установщики хуков агентов (`hammer install-hooks` / `hammer hook <claude|agy|codex>`) используют ключ `"hammertime"` и бинарник `hammer`, не затрагивая чужие хуки пользователей.
  - Скрипты сборки/установки (`Scripts/build-app.sh`, `Scripts/install.sh`), релизные workflow `.github/workflows/*.yml`, документация (`AGENTS.md`, `Sources/*/AGENTS.md`, `docs/ARCHITECTURE.md`, `README.md`, `README.ru.md`, `openspec/config.yaml`) переведены на `Hammertime` и репозиторий `andorke/hammertime`.
- Внедрение новой векторной иконки приложения **`HT01 · Bifrost Split`** (`Packaging/AppIcon.svg` → `Packaging/AppIcon.png` 1024×1024 → `Packaging/AppIcon.icns`) с сохранением возможности замены через стандартный пайплайн.
- Введение трёхслойной дизайн-системы **90/8/2 Islands**:
  - Расширение `ColorPalette` в `HammertimeCore` 4-ступенчатой лестницей поверхностей (`canvasFrame`, `islandSurface`, `islandElevated`, `terminalWell`, плюс `selectionSurface`) и 3 семантическими сигналами (`signalAttention`, `signalError`, `signalLive`) с детерминированным расчётом fallback-значений для всех существующих пресетов и Ghostty-тем.
  - Добавление встроенных пресетов по умолчанию **Islands Dark** (`islands-dark`) и **Islands Light** (`islands-light`), а также альтернативного тёплого пресета `hammer-forge`.
  - Декомпозиция монолитного `DesignTokens.swift` в модульный слой `Sources/HammertimeApp/DesignSystem/` с переиспользуемыми AppKit-примитивами (`HTIslandView`, `HTIsolationChipView`, `HTStatusDotView`, `HTSegmentedPillView`, `HTActionButton`) и единым механизмом живого обновления темы (`HTThemeRefreshable`) без перезапуска окна.
- **Вне скоупа (последующие OpenSpec changes)**: пересборка главного shell под Terminal-First layout (`terminal-first-shell`), оркестратор Worktree vs Local и промоушн в worktree (`worktree-orchestrator`), выезжающая правая панель Code / Diff / WKWebView Preview (`right-stage-panel`) и нижний док Git Log Tree (`git-log-tree`).

## Capabilities

### New Capabilities

- `app-identity-and-cli`: Идентичность приложения Hammertime (SwiftPM-таргеты, App/Dev бандлы, иконка `HT01`, CLI `hammer`, иерархия конфигов и плагинов, control socket, `HAMMERTIME_*` окружение и адаптеры хуков CLI-агентов).
- `islands-design-system`: Трёхслойная дизайн-система 90/8/2 Islands (4-ступенчатая палитра поверхностей и семантические сигналы в `HammertimeCore`, встроенные пресеты `Islands Dark`/`Islands Light` с обратной совместимостью кастомных и Ghostty-тем, а также набор переиспользуемых AppKit-примитивов `HT*` с живым обновлением темы).

### Modified Capabilities

<!-- Существующих спецификаций в openspec/specs/ на момент создания change нет. -->

## Impact

- **Сборка и манифест**: `Package.swift`, `Packaging/Info.plist`, `Packaging/AppIcon.{svg,png,icns}`, `Scripts/build-app.sh`, `Scripts/make-icns.sh`, `Scripts/install.sh`, `.github/workflows/ci.yml`, `.github/workflows/release.yml`, `.github/workflows/pages.yml`.
- **Исходный код и тесты**:
  - `Sources/PhasmCore/` → `Sources/HammertimeCore/` (переименование типов, конфига, плагинов, control protocol, парсера CLI, установщиков хуков, `ProjectStore`, расширение `ColorPalette` и пресетов тем).
  - `Sources/PhasmCLI/` → `Sources/HammertimeCLI/` (исполняемый бинарник `hammer`).
  - `Sources/PhasmApp/` → `Sources/HammertimeApp/` (импорты, делегат/dev-режим, иконки, декомпозиция `DesignTokens.swift` в `DesignSystem/`).
  - `Tests/PhasmCoreTests/` → `Tests/HammertimeCoreTests/` (обновление существующих тестов и новые тесты для 4-ступенчатых палитр, fallback-деривации и пресетов Islands).
- **Документация и контракты**: `AGENTS.md`, `Sources/*/AGENTS.md`, `docs/ARCHITECTURE.md`, `docs/ROADMAP.md`, `README.md`, `README.ru.md`, `openspec/config.yaml`.
- **Границы совместимости**: существующие конфиги `~/.config/phasm/` и хуки `phasm` не удаляются и не перезаписываются автоматически; пользователи явно переходят на `~/.config/hammertime/` и `hammer install-hooks`. `upstream` remote (`yushman/phasm`) остаётся только для чтения.
