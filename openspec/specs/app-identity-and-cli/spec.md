# app-identity-and-cli Specification

## Purpose

Определяет внешнюю идентичность приложения **Hammertime** (macOS-бандлы, иконка, CLI `hammer`), иерархию конфигураций и плагинов, протокол управляющего сокета, переменные окружения и установщики хуков CLI-агентов.

## Requirements

### Requirement: App Bundle and Dev Isolation

Система SHALL собирать релизный macOS-бандл `Hammertime.app` с идентификатором `dev.hammertime.app` и отдельный dev-бандл `Hammertime-Dev.app` с идентификатором `dev.hammertime.app.dev`, изолируя их хранилища сессий, проектов и управляющие сокеты.

#### Scenario: Release and dev bundles run side by side without state collision
- **WHEN** разработчик собирает dev-сборку (`--dev`) и запускает `Hammertime-Dev.app` при установленном `/Applications/Hammertime.app`
- **THEN** dev-бандл использует отдельный bundle identifier `dev.hammertime.app.dev`, каталог данных `~/Library/Application Support/Hammertime-Dev` и собственный управляющий сокет, не перезаписывая релизный бандл и его состояние

#### Scenario: Dev mode activation via CLI flag or environment variable
- **WHEN** приложение запускается с флагом `--dev` или переменной окружения `HAMMERTIME_DEV=1` (либо `true`)
- **THEN** приложение активирует dev-режим и изолированное хранилище состояния независимо от пути запуска бинарника

### Requirement: Vector App Icon Pipeline

Приложение SHALL поставляться с векторной иконкой `HT01 · Bifrost Split` в качестве исходного макета и генерировать многоразмерный `.icns` из растрированного 1024×1024 PNG без ручного редактирования бандла.

#### Scenario: Generating icns asset from canonical icon source
- **WHEN** выполняется сборка иконки приложения из исходного SVG/PNG-макета
- **THEN** формируется валидный файл `AppIcon.icns`, включающий стандартные macOS-размеры вплоть до `1024×1024` (`512×512@2x`), и подключается в `Contents/Resources/AppIcon.icns` собранного `.app`

### Requirement: CLI Binary and Subcommand Contract

Система SHALL предоставлять исполняемый CLI-бинарник `hammer`, поддерживающий команды `event`, `hook <claude|agy|codex>`, `install-hooks`, `open`, `diff` и `notify`.

#### Scenario: CLI reports Hammertime identity and supported commands
- **WHEN** пользователь запускает `hammer --help`
- **THEN** команда завершается с кодом `0` и выводит справку по командам `event`, `hook`, `install-hooks`, `open`, `diff` и `notify` под именем `hammer`

#### Scenario: Control socket resolution for general CLI commands
- **WHEN** выполняется команда `hammer open`, `hammer diff` или `hammer notify` без явного `--socket`
- **THEN** CLI сначала проверяет переменную окружения `HAMMERTIME_SOCKET`, а при её отсутствии использует дефолтный симлинк управляющего сокета `hammertime.sock` текущего пользователя

#### Scenario: Control socket resolution for event command outside a session
- **WHEN** выполняется команда `hammer event` при пустой переменной окружения `HAMMERTIME_SOCKET`
- **THEN** CLI не использует дефолтный симлинк управляющего сокета `hammertime.sock` и завершается с кодом `0` без отправки события в стороннее окно

### Requirement: Agent Hook Isolation and Non-Destructive Installation

Команда `hammer install-hooks` и обработчики `hammer hook <claude|agy|codex>` SHALL регистрировать хуки под пространством имён `hammertime` с вызовом `hammer`, сохранять посторонние пользовательские записи в файлах настроек агентов и никогда не использовать дефолтный fallback сокета внутри хуков.

#### Scenario: Hook command launched outside a Hammertime terminal session
- **WHEN** внешний CLI-агент вызывает `hammer hook claude`, `hammer hook agy` или `hammer hook codex` при отсутствии `--socket` и пустой переменной `HAMMERTIME_SOCKET`
- **THEN** CLI не пытается подключиться к дефолтному `hammertime.sock`, возвращает ожидаемый агентом ответ (например, `{"decision":"allow"}` для `agy` при соответствующем событии) и завершается с кодом `0`

#### Scenario: Installing Hammertime hooks alongside existing agent hooks
- **WHEN** пользователь запускает `hammer install-hooks` при наличии существующих хуков (включая сторонние или прежние записи `phasm`) в `~/.claude/settings.json`, `~/.gemini/config/hooks.json` или `~/.codex/hooks.json`
- **THEN** установщик добавляет или обновляет только записи `hammertime` (вызывающие `hammer hook ...`), сохраняя все остальные ключи и обработчики нетронутыми

### Requirement: Configuration, Plugin, and Environment Hierarchy

Система SHALL загружать конфигурацию и плагины из путей `hammertime` в порядке возрастания приоритета и пробрасывать контекст сессии и плагинов через переменные `HAMMERTIME_*`.

#### Scenario: Project configuration overrides global configuration
- **WHEN** заданы глобальный `~/.config/hammertime/config.toml` и проектный `<workspace>/.hammertime.toml`, а также плагины в `~/.config/hammertime/plugins/` и `<workspace>/.hammertime/plugins/`
- **THEN** итоговая конфигурация объединяет слои по приоритету: встроенные значения -> глобальные плагины -> глобальный `config.toml` -> проектные плагины -> проектный `.hammertime.toml`

#### Scenario: Terminal and plugin action environment variables
- **WHEN** приложение запускает терминальную сессию агента или пользовательское действие плагина
- **THEN** дочерний процесс получает актуальные переменные `HAMMERTIME_SOCKET`, `HAMMERTIME_SESSION_ID`, `HAMMERTIME_WORKSPACE_ID` (и для действий плагина — `HAMMERTIME_WORKSPACE`, `HAMMERTIME_FILE`, `HAMMERTIME_LINE`, `HAMMERTIME_SELECTION`, `HAMMERTIME_PLUGIN_DIR`, `HAMMERTIME_CLI`)

### Requirement: Control Socket Security and Same-UID Access

Управляющий Unix-сокет `hammertime.sock` SHALL принимать подключения только от процессов с тем же UID текущего пользователя.

#### Scenario: Rejecting unauthorized peer credentials
- **WHEN** к управляющему сокету `hammertime.sock` подключается процесс с UID, отличным от UID владельца приложения
- **THEN** сервер немедленно закрывает соединение без обработки полезной нагрузки

### Requirement: Clean Build Without Unhandled-File Warnings

Все таргеты SwiftPM (`HammertimeCore`, `HammertimeApp`, `HammertimeCLI`, `HammertimeCoreTests`) MUST собираться командой `swift build` без предупреждений о неучтённых файлах и проходить тесты `swift test`, сохраняя границу чистого Swift/Foundation в `HammertimeCore`.

#### Scenario: Building and testing renamed package targets
- **WHEN** разработчик запускает `swift build` и `swift test` в корне репозитория
- **THEN** сборка всех таргетов завершается с кодом `0` без предупреждений об `AGENTS.md` или иных неучтённых файлах, `HammertimeCore` не импортирует AppKit/Ghostty/`STTextView`, а весь набор тестов `HammertimeCoreTests` проходит успешно
