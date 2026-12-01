# Tasks

## 1. Протокол `hammer open-stage` и валидатор целей (`HammertimeCore` + `HammertimeCLI`)

- [x] 1.1 Создать `Sources/HammertimeCore/Control/StageTargetValidator.swift` (`StageTabKind`, `StageTarget`, валидация `http`/`https`/локальных путей с отклонением `javascript:`/`data:` и NUL-байтов, автовыбор вкладки `.auto`), расширить `ControlProtocol.swift` (`ControlRequest.openStage`), `HammertimeCLIParser.swift` (`HammertimeCLICommand.openStage`, резолв сокета как у `open`/`diff`/`notify`) и `Sources/HammertimeCLI/main.swift` (исполнение и `--help`), покрыв тестами в `Tests/HammertimeCoreTests/StageTargetValidatorTests.swift` и `HammertimeCLIParserTests.swift` и обновив `Sources/HammertimeCore/AGENTS.md` и `Sources/HammertimeCLI/AGENTS.md` (проверить `swift test --filter StageTargetValidatorTests` и `swift test --filter HammertimeCLIParserTests`).

## 2. Базовая правая панель `Stage` и вкладка `Diff & Source` (`HammertimeApp/Stage`)

- [x] 2.1 Создать `Sources/HammertimeApp/Stage/RightStagePanelViewController.swift` (остров `HTIslandView`, шапка с `HTSegmentedPillView` `Diff & Source` | `Preview`, кнопками `Wide` и `Close`, ленивый хостинг `DiffContentView` и `EditorDocumentViewController` с подпереключателем `Diff`/`Source` и поддержкой рабочих и read-only коммитных диффов, живой `HTThemeRefreshable`) и проверить сборку `swift build`.

## 3. Нативный `WKWebView` Preview, Markdown-рендер и мост к агенту (`HammertimeApp/Stage`)

- [x] 3.1 Создать `Sources/HammertimeApp/Stage/StageMarkdownRenderer.swift` (безопасный Markdown -> HTML с экранированием сырого HTML и CSS-переменными из `HTColors`) и `Sources/HammertimeApp/Stage/StageBridgeScript.swift` (слабый `WeakScriptMessageHandler`, перехват `console.error` / `window.onerror` / `unhandledrejection`, dormant-инспектор `DOM Inspect` с подсветкой и сбором селектора/размеров/текста, санитизация payload до 8 KB); проверить `swift build`.
- [x] 3.2 Создать `Sources/HammertimeApp/Stage/StageWebPreviewViewController.swift` (адресная строка с `Back`/`Forward`/`Reload`, `WKWebView` с workspace-scoped `WKWebsiteDataStore` и блокировкой небезопасных схем в `WKNavigationDelegate`, тумблер `Desktop / Mobile (390pt)`, сворачиваемая панель `Console` с кнопкой `Fix Error → Agent`, переключатель `DOM Inspect` с отправкой контекста в PTY через bracketed paste); проверить `swift build`.

## 4. Интеграция в окно, хоткей `Cmd+E`, сокет и документация (`HammertimeApp`)

- [x] 4.1 Встроить `RightStagePanelViewController` в горизонтальный верхний сплит `MainWorkspaceHostViewController` (скрыта по умолчанию, режимы `.normal` / `.wide`), подключить кнопку `Stage` в `MainShellToolbarView`, меню `View -> Stage Panel` (`Cmd+E`), обработчик `ControlRequest.openStage` в `AppMain.swift`, связку с `GitLogDockViewController` (открытие диффа в `Stage`) и пропуск `Cmd+E` в `TerminalTabContentView.swift` (сохраняя `Esc`/`Ctrl+*` в PTY); проверить `swift build`.
- [x] 4.2 Обновить `Sources/HammertimeApp/KeymapsWindowController.swift`, `Sources/HammertimeApp/AGENTS.md`, `docs/ARCHITECTURE.md`, `README.md` и `README.ru.md` (документировать `Stage`, `Cmd+E` и `hammer open-stage`), проверив `swift build` без предупреждений.

## 5. Сквозная верификация

- [x] 5.1 Прогнать `swift build` (0 ошибок, 0 предупреждений) и весь набор `swift test` (включая `StageTargetValidatorTests` и `HammertimeCLIParserTests`).
- [x] 5.2 Собрать dev-бандл `./Scripts/build-app.sh --debug --dev --no-install` и проверить `hammer --help`, открытие `Stage` по `Cmd+E`, вкладки `Diff & Source` и `Preview` (`localhost` + локальный `.html`/`.md`), режим `Mobile 390pt`, `Fix Error → Agent`, `DOM Inspect` и `hammer open-stage`.

## Workflow follow-up

- После реализации и верификации выполнить `/openspec-verify-change right-stage-panel` и заархивировать change с синхронизацией спецификаций (`right-stage-panel` и обновлённой `app-identity-and-cli`).
