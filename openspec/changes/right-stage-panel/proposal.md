# Proposal

## Why

В Terminal-First рабочем процессе терминал должен занимать ~75–80% окна, но разработчику постоянно нужно быстро заглянуть в код или diff, открыть локальный веб-интерфейс (`localhost`), просмотреть HTML/Markdown-артефакт, сгенерированный агентом, или передать ошибку из браузерной консоли / DOM-селектор обратно в терминал агента — не переключаясь между окнами и не дробя терминальную область постоянными панелями. Выезжающая по требованию правая панель **`Stage`** (`Cmd+E`, скрыта по умолчанию) объединяет `Diff & Source` и нативный `WKWebView` (+0 MB к размеру приложения) с двусторонним мостом к CLI-агентам через `hammer open-stage`.

## What Changes

- **Выезжающая правая панель `Stage` (`Sources/HammertimeApp/Stage/`)**:
  - Свёрнута по умолчанию; раскрывается и скрывается в 1 клик по кнопке `Stage` в `MainShellToolbarView` или по хоткею **`Cmd+E`**, поддерживает переключение ширины (`Normal` / `Wide`) и оформлена как отдельный остров `HTIslandView` с живым обновлением `HTThemeRefreshable`.
  - **Вкладка `Diff & Source`**: монтирует существующие `DiffContentView` (с полным инлайн-ревью `Cmd+Shift+L` для рабочих изменений или read-only для коммита) и `EditorDocumentViewController` (`STTextView` + `STPluginNeon`), синхронизируясь с активным терминалом и `Git Log Tree` (клик по файлу коммита может открываться прямо в `Stage`).
  - **Вкладка `Preview / Web` на нативном `WKWebView`** (+0 MB к весу приложения):
    - адресная строка с поддержкой `http://`, `https://`, локальных файлов (`file://` для HTML, SVG, изображений, PDF) и безопасного встроенного рендера Markdown-артефактов;
    - кнопки `Back`, `Forward`, `Reload`, тумблер viewport **`Desktop / Mobile (390pt)`** и изолированное `WKWebsiteDataStore` по воркспейсу.
  - **Мост браузера с агентом (`WKUserContentController` + `WKScriptMessageHandler`)**:
    - сворачиваемая панель **Console** (перехват `console.error`, `window.onerror`, `unhandledrejection` с кнопкой **`Fix Error → Agent`**, отправляющей стектрейс в активный/предпочтительный терминал через bracketed paste);
    - опциональный режим **DOM Inspect** (перекрестие в адресной строке, выключен по умолчанию): при включении наведение подсвечивает DOM-узел, а клик отправляет компактный контекст (`@dom:<selector>` + размеры/текст) в PTY агента без перехвата кликов в обычном режиме.
- **Новая CLI-команда `hammer open-stage` и протокол сокета (`HammertimeCore` + `HammertimeCLI`)**:
  - Расширение `HammertimeCLICommand` и `ControlRequest` командой `hammer open-stage <url-or-path> [--tab preview|diff|source|web] [--session <uuid>]`.
  - Разрешение управляющего сокета по правилам общих CLI-команд (`HAMMERTIME_SOCKET` → дефолтный `hammertime.sock` симлинк), same-UID проверка и строгая валидация схем URL (разрешены только `http`, `https` и существующие локальные файлы; `javascript:` и `data:` отклоняются).
- **Вне скоупа**:
  - Подключение альтернативного движка CEF / Chromium с внешним CDP (~180 MB C++ зависимость) — рассматривается как отдельный опциональный модуль в будущем.
  - Полноценный менеджер закладок, расширений браузера или многовкладочный браузер внутри `Stage`.

## Capabilities

### New Capabilities
- `right-stage-panel`: Выезжающая правая панель `Stage` (Diff & Source, нативный `WKWebView` для `localhost`/Web/HTML/Markdown-артефактов, переключатель Desktop/Mobile 390pt, перехват ошибок консоли и режим DOM Inspect с отправкой контекста в PTY агента).

### Modified Capabilities
- `app-identity-and-cli`: Расширение контракта CLI `hammer` и управляющего сокета новой командой `open-stage <url-or-path>` (с сохранением существующего резолва сокета, same-UID проверки и справки `hammer --help`).

## Impact

- **`Sources/HammertimeCore/Control/`**: расширение `ControlProtocol.swift` (`ControlRequest.openStage`), `HammertimeCLIParser.swift` (`HammertimeCLICommand.openStage`, валидация URL/пути и вкладок), новый хелпер `StageTargetValidator.swift`.
- **`Sources/HammertimeCLI/main.swift`**: обработка и справка `--help` для подкоманды `open-stage`.
- **`Sources/HammertimeApp/Stage/`**: новые файлы `RightStagePanelViewController.swift`, `StageWebPreviewViewController.swift`, `StageBridgeScript.swift` (инъекция Console/DOM Inspect JS и `WKScriptMessageHandler`), `StageMarkdownRenderer.swift`.
- **Интеграция в `Sources/HammertimeApp/`**: монтирование правого выезжающего pane в `MainWorkspaceHostViewController` / `AppMain.swift`, кнопка `Stage` в `MainShellToolbarView`, меню `View -> Stage Panel` (`Cmd+E`), обработка `ControlRequest.openStage` в `AppMain.swift`, пропуск `Cmd+E` в `TerminalTabContentView.swift` (без затрагивания `Esc`/`Ctrl+*`), обновление `KeymapsWindowController.swift`.
- **`Tests/HammertimeCoreTests/`**: тесты парсера CLI, протокола сокета и валидации целей `StageTargetValidatorTests.swift` / расширение `HammertimeCLIParserTests.swift`.
- **Документация и контракты**: обновление `Sources/HammertimeCore/AGENTS.md`, `Sources/HammertimeApp/AGENTS.md`, `Sources/HammertimeCLI/AGENTS.md`, `docs/ARCHITECTURE.md`, `README.md`, `README.ru.md`.
