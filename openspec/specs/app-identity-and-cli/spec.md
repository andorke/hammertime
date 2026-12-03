# app-identity-and-cli Specification

## Purpose

Определяет внешнюю идентичность приложения **Hammertime** (macOS-бандлы, иконка, CLI `hammer`), иерархию конфигураций и плагинов, протокол управляющего сокета, переменные окружения и установщики хуков CLI-агентов.

## Requirements

### Requirement: App Bundle and Dev Isolation

Система SHALL собирать релизный macOS-бандл `Hammertime.app` с идентификатором `dev.hammertime.app` и отдельный dev-бандл `Hammertime-Dev.app` с идентификатором `dev.hammertime.app.dev`, изолируя их bundle identifier, управляющие сокеты и запрещая dev-сборке перезаписывать глобальные хуки агентов, но разделяя по умолчанию пользовательское хранилище проектов и сессий `~/Library/Application Support/Hammertime` с возможностью явного включения изолированного dev-хранилища.

#### Scenario: Release and dev bundles run side by side without state collision
- **WHEN** разработчик собирает dev-сборку (`--dev`) и запускает `Hammertime-Dev.app` при установленном `/Applications/Hammertime.app`
- **THEN** dev-бандл SHALL использовать отдельный bundle identifier `dev.hammertime.app.dev`, собственный управляющий сокет в `~/Library/Caches/Hammertime-Dev` и не перезаписывать релизный `.app` и глобальные хуки, а при работе с общим каталогом `~/Library/Application Support/Hammertime` — координировать записи по ревизиям без коллизий и потери состояния

#### Scenario: Dev mode activation via CLI flag or environment variable
- **WHEN** приложение запускается с флагом `--dev` или переменной окружения `HAMMERTIME_DEV=1` (либо `true`)
- **THEN** приложение SHALL активировать dev-режим (заголовок окна `Hammertime Dev`, изолированный управляющий сокет, отключение автоперезаписи глобальных хуков) независимо от пути запуска бинарника

#### Scenario: Opt-in isolated storage for dev experiments
- **WHEN** приложение в dev-режиме запускается с флагом `--isolated-dev` или переменной окружения `HAMMERTIME_DEV_ISOLATED=1` (либо `true`)
- **THEN** оно SHALL переключить каталог данных на изолированный `~/Library/Application Support/Hammertime-Dev` и не затрагивать общее хранилище релизной сборки

### Requirement: Vector App Icon Pipeline

Приложение SHALL поставляться с векторной иконкой `HT01 · Bifrost Split` в качестве исходного макета и генерировать многоразмерный `.icns` из растрированного 1024×1024 PNG без ручного редактирования бандла.

#### Scenario: Generating icns asset from canonical icon source
- **WHEN** выполняется сборка иконки приложения из исходного SVG/PNG-макета
- **THEN** формируется валидный файл `AppIcon.icns`, включающий стандартные macOS-размеры вплоть до `1024×1024` (`512×512@2x`), и подключается в `Contents/Resources/AppIcon.icns` собранного `.app`

### Requirement: CLI Binary and Subcommand Contract

Система SHALL предоставлять исполняемый CLI-бинарник `hammer` с командами `event`, `hook <claude|agy|codex>`, `install-hooks`, `open`, `open-stage`, `diff`, `notify`, `update` и `recover-update`.

#### Scenario: CLI reports Hammertime identity and supported commands
- **WHEN** пользователь запускает `hammer --help`
- **THEN** команда завершается с кодом `0` и выводит справку по указанным командам под именем `hammer`

#### Scenario: Control socket resolution for general CLI commands
- **WHEN** выполняется `hammer open`, `hammer open-stage`, `hammer diff` или `hammer notify` без явного `--socket` и без `HAMMERTIME_ROUTE_ID`
- **THEN** CLI сначала проверяет переменную окружения `HAMMERTIME_SOCKET`, а при её отсутствии использует дефолтный симлинк управляющего сокета `hammertime.sock` текущего пользователя

#### Scenario: Control socket resolution for event command outside a session
- **WHEN** `hammer event` вызван без явного сокета, `HAMMERTIME_SOCKET` и `HAMMERTIME_ROUTE_ID`
- **THEN** CLI не использует дефолтный симлинк управляющего сокета `hammertime.sock` и завершается с кодом `0` без отправки события в стороннее окно

#### Scenario: Parsing and validating hammer open-stage arguments
- **WHEN** пользователь или агент запускает `hammer open-stage <url-or-path> [--tab preview|diff|source|web] [--session <uuid>]`
- **THEN** парсер разрешает относительные пути относительно текущей директории, валидирует допустимые URL-схемы (`http`, `https`, локальный путь) и отклоняет небезопасные схемы (`javascript:`, `data:`) или неизвестные значения `--tab` с кодом возврата, отличным от `0`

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

### Requirement: Устойчивая адресация persistent-сессий в hammer

Для persistent-терминалов `hammer` SHALL поддерживать устойчивый контекст `HAMMERTIME_ROUTE_ID`, который сохраняет адресата при смене PID интерфейса. Явный `--socket` SHALL иметь приоритет, затем проверенный маршрут, затем существующие правила `HAMMERTIME_SOCKET`; хуки и события MUST не использовать общий fallback сокета.

#### Scenario: Хук из прежнего процесса после обновления
- **WHEN** агент, переживший обновление, вызывает `hammer hook` с прежним окружением и действующим `HAMMERTIME_ROUTE_ID`
- **THEN** событие приходит в тот же логический терминал и воркспейс нового владельца, несмотря на старый PID в унаследованном `HAMMERTIME_SOCKET`

#### Scenario: Явно выбранный сокет
- **WHEN** пользователь передал `--socket` одновременно с persistent-контекстом
- **THEN** CLI использует указанный адрес без скрытой переадресации по маршруту; ошибка этого адреса не вызывает переход к общему сокету

#### Scenario: Повреждённый или чужой маршрут
- **WHEN** маршрут имеет неизвестную версию, неверный namespace, владельца другого UID либо больше не соответствует указанной сессии
- **THEN** CLI отклоняет доставку и не отправляет событие в другой GUI через старый или общий адрес

#### Scenario: Внешний агент без контекста Hammertime
- **WHEN** внешняя сессия вызывает хук без явного сокета, `HAMMERTIME_SOCKET` и `HAMMERTIME_ROUTE_ID`
- **THEN** сохраняется прежнее безопасное поведение: отсутствие подключения к общему сокету и ожидаемый агентом ответ без изменения его разрешений

#### Scenario: Изоляция Dev и Release при общем хранилище
- **WHEN** persistent-сессии Dev и Release существуют одновременно
- **THEN** событие доставляется только её подтверждённому владельцу; совпадение папки или наличие общего store не позволяет сменить адресата

### Requirement: Доставка событий через окно переключения интерфейса

Во время подтверждённой передачи интерфейса система SHALL сохранять события хуков с идентификатором и порядком для последующей доставки. Ожидание нового GUI MUST не блокировать работу агента; повторная доставка SHALL не повторять побочные эффекты уже обработанного события.

#### Scenario: Событие пришло между завершением старого и запуском нового GUI
- **WHEN** агент сообщает начало, завершение или ожидание ввода в момент передачи интерфейса
- **THEN** событие сохраняется локально и после восстановления попадает в соответствующую сессию в исходном порядке без повторного запуска агентской работы

#### Scenario: Повторное чтение после ошибки восстановления
- **WHEN** новый GUI повторно получает ранее обработанную запись
- **THEN** состояние и уведомления не обновляются повторным побочным действием этой записи

#### Scenario: Ограничение журнала или ошибка его записи
- **WHEN** журнал событий переполнен либо запись не удалась
- **THEN** CLI не зависает, сохраняет обязательный ответ permission-хука, отмечает неполноту состояния, а GUI выполняет сверку после подключения; успешная полная доставка не заявляется

#### Scenario: Управляющая команда во время недоступности GUI
- **WHEN** `hammer open`, `diff` или другая команда управления интерфейсом вызывается без доступного владельца во время переключения
- **THEN** CLI сообщает временную недоступность и не записывает произвольную команду для неожиданного выполнения позже

### Requirement: Доступность hammer для переживших обновление агентов

Команды и hook settings, созданные Hammertime для persistent-сессии, SHALL продолжать вызывать совместимый `hammer` после замены `.app`. Подмена бандла MUST не оставлять работающего агента с отсутствующим helper или жёстко закреплённым устаревшим адресатом.

#### Scenario: Агент вызывает ранее настроенный хук после замены бандла
- **WHEN** работающий агент использует настройки, подготовленные до обновления приложения
- **THEN** указанный helper остаётся исполняемым и поддерживает контекст его сессии; вызов не зависит от существования старого бандла и не требует перезапуска агента

#### Scenario: Обновление настроек не затрагивает посторонние хуки
- **WHEN** подготавливаются маршруты и настройки новых persistent-сессий
- **THEN** сохраняются все сторонние записи хуков, а Dev не изменяет глобальные настройки релизных агентов
