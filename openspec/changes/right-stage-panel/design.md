# Design

## Context

Мотивация и границы описаны в [proposal.md](proposal.md), поведенческий контракт — в [specs/right-stage-panel/spec.md](specs/right-stage-panel/spec.md) и [specs/app-identity-and-cli/spec.md](specs/app-identity-and-cli/spec.md).

Опора на существующую архитектуру и предыдущие changes:
- `MainWindowController` уже умеет инъектировать текст в терминал через `pasteTextToTerminal(_:tabID:in:)` (Ghostty bracketed paste без затирания `NSPasteboard`).
- `DiffContentView` (с `isReadOnly` режимом из `git-log-tree`) и `EditorDocumentViewController` (`STTextView` + `STPluginNeon`) уже реализованы и поддерживают `HTThemeRefreshable`.
- `MainShellToolbarView` (из `unified-sidebar-and-islands-shell`) зарезервировал слот для кнопки `Stage`, а `MainWorkspaceHostViewController` управляет центральной областью и нижним доком `Git Log Tree`.
- `ControlProtocol.swift`, `ControlSocketServer.swift` (same-UID проверка через `getpeereid`), `HammertimeCLIParser.swift` и `Sources/HammertimeCLI/main.swift` уже реализуют `open`, `diff`, `notify`.
- В `Package.swift` `HammertimeApp` линкуется с системными фреймворками macOS, включая `WebKit` (`WKWebView`, +0 MB к размеру приложения).

## Goals / Non-Goals

**Goals:**
- Сохранять терминал главным героем: при закрытой `Stage` панель не занимает ни одного пикселя и не создаёт `WKWebView` до первого открытия вкладки `Preview / Web` (lazy init, 0 MB RAM в простое).
- Переиспользовать `DiffContentView` и `EditorDocumentViewController` во вкладке `Diff & Source` без дублирования логики редактора и инлайн-ревью.
- Сделать мост JS ⇄ Swift (`WKScriptMessageHandler`) безопасным: никаких `eval` пользовательских строк, строгая валидация URL-схем и жёсткое экранирование при рендере Markdown-артефактов.

**Non-Goals:**
- Интеграция Chromium Embedded Framework (CEF) или запуск внешнего CDP-порта :9222 в v1.
- Полноценный многовкладочный браузер, история посещений между сессиями и менеджер расширений.

## Decisions

### 1. Размещение `RightStagePanelViewController` в окне

В `MainWorkspaceHostViewController` верхний ряд (над нижним доком `Git Log Tree`) оборачивается в горизонтальный `HTSplitView`:

```text
MainWorkspaceHostViewController
  +-- vertical HTSplitView
  |     +-- topRow (horizontal HTSplitView)
  |     |     +-- left: MainAreaViewController / TerminalStageDeckViewController
  |     |     +-- right (collapsible, hidden by default): RightStagePanelViewController (HTIslandView)
  |     +-- bottom (collapsible): GitLogDockViewController
  +-- bottom strip (28pt): GitLogDockStripView
```

- Ширина панели `Stage`:
  - `.normal`: ~`40%` от ширины `topRow` (минимум `360pt`, максимум `640pt`);
  - `.wide`: ~`60%` от ширины `topRow` (минимум `480pt`);
  - пользовательский ресайз мышью сохраняется в текущей сессии.
- Хоткей **`Cmd+E`** (`View -> Stage Panel`) свободен в `AppMain.swift` и добавляется в `HammertimeTerminalSurfaceView.shouldYieldToMainMenu` (не затрагивая `Esc` и `Ctrl+*`).

### 2. Внутренняя структура `Sources/HammertimeApp/Stage/`

- **`RightStagePanelViewController.swift`** (`@MainActor`, `HTThemeRefreshable`):
  - Верхняя шапка (`34pt`): `HTSegmentedPillView` (`Diff & Source` | `Preview`), кнопка `Wide`, кнопка `Close (✕)`.
  - Лениво создаёт `StageDiffSourceHost` (переиспользующий `DiffContentView` + `EditorDocumentViewController` с подпереключателем `Diff` / `Source`) и `StageWebPreviewViewController` (только при первом обращении к `Preview`).
  - Принимает делегатские вызовы от `GitLogDockViewController` (открытие файла/диффа коммита в `Stage`, если `Stage` открыта или пользователь нажал `Open in Stage`) и от `MainWindowController` (при `ControlRequest.openStage`).
- **`StageWebPreviewViewController.swift`**:
  - Верхняя браузерная полоса (`32pt`): `Back`, `Forward`, `Reload`, адресная строка (`NSTextField`), перекрестие `DOM Inspect`, переключатель `Desktop / Mobile (390pt)` и кнопка показа/скрытия `Console` с бейджем ошибок.
  - `WKWebView` с non-persistent или workspace-scoped `WKWebsiteDataStore` (изоляция cookies/localStorage между проектами), `WKNavigationDelegate` (блокировка небезопасных схем `javascript:`/`data:` при навигации) и мобильным центрированным контейнером `widthAnchor == 390` в режиме `Mobile`.
  - Для локальных `.html`/`.svg`/изображений используется `loadFileURL(_:allowingReadAccessTo:)` с `readAccessURL`, ограниченным каталогом файла (или корнем активного воркспейса, если файл внутри него).
- **`StageMarkdownRenderer.swift`**:
  - Преобразует локальный `.md` в самодостаточный HTML с экранированием сырого HTML по умолчанию (защита от XSS в чужих README/артефактах) и CSS-переменными из актуального `HTColors` (обновляется при смене темы!).
- **`StageBridgeScript.swift`**:
  - Инжектируемый `WKUserScript` (на `.atDocumentStart`, `forMainFrameOnly: true`) подписывается на `window.addEventListener('error')`, `unhandledrejection` и оборачивает `console.error`, отправляя структурированные JSON-сообщения (`{ kind: "console_error", message, stack, source, line }`) в `WKScriptMessageHandler` (`"hammertimeStage"`).
  - В том же скрипте живёт dormant-инспектор DOM (выключен флагом `window.__htInspectEnabled = false`): при включении показывает тонкую рамку выделения при `mousemove`, а на `click` перехватывает событие (`preventDefault`/`stopPropagation`), вычисляет компактный CSS-селектор + размеры (`width×height`) + до 120 символов `innerText` и шлёт `{ kind: "dom_inspect", selector, rect, text }`.
  - В Swift обработчик форматирует сообщение (например, `@dom:<selector> (<w>x<h>)` или краткий стектрейс ошибки) и отправляет в активный/предпочтительный терминал через существующий `MainWindowController.pasteTextToTerminal(_:tabID:in:)`.

### 3. Протокол `hammer open-stage` (`HammertimeCore` + `HammertimeCLI`)

- **`StageTargetValidator.swift`** (`Sources/HammertimeCore/Control/`):
  - `StageTabKind: String, Codable, Sendable, Equatable` (`.preview`, `.diff`, `.source`, `.web`, `.auto`).
  - `StageTarget`: `.webURL(URL)` (только `http` / `https`) или `.localFile(URL)` (стандартизированный абсолютный путь); отклоняет `javascript:`, `data:`, `vbscript:`, пустые строки и пути с NUL-байтами.
  - Автовыбор вкладки (`.auto`): `http`/`https`/`.html`/`.htm`/`.svg`/`.md`/`.pdf`/изображения → `.preview`; исходный код → `.source` (или `.diff`, если передано `--tab diff`).
- **`ControlProtocol.swift`**:
  - Новый `case openStage(target: String, tab: StageTabKind = .auto, sessionID: UUID? = nil)` в `ControlRequest` (`cmd = "open_stage"`).
- **`HammertimeCLIParser.swift` & `HammertimeCLI/main.swift`**:
  - Парсинг `hammer open-stage <url-or-path> [--tab preview|diff|source|web] [--session <uuid>]`.
  - Разрешение относительных файловых путей относительно `currentDirectory` (не трогая валидные `http://`/`https://` URL).
  - `resolveSocketPath`: обрабатывает `.openStage` наравне с `.open`, `.diff`, `.notify` (`HAMMERTIME_SOCKET` → дефолтный `hammertime.sock`).

## Risks / Trade-offs

- **[Локальные HTML-превью с относительными ресурсами в `WKWebView`]** → `loadFileURL(_:allowingReadAccessTo:)` разрешает доступ только к родительской директории файла (или к `activeWorkspace.rootURL`, если файл находится внутри него), избегая выдачи доступа ко всей файловой системе `/`.
- **[Утечка памяти `WKUserContentController` из-за сильной ссылки на `WKScriptMessageHandler`]** → Используем слабую прокси-обёртку (`WeakScriptMessageHandler`) и явно вызываем `removeScriptMessageHandler(forName:)` в `deinit` / при закрытии окна.
- **[JS-инъекция на сторонних сайтах в режиме `Preview`]** → `DOM Inspect` выключен по умолчанию и активируется только явным кликом по кнопке-прицелу; обработчик сообщений в Swift ограничивает размер принимаемого payload (до 8 KB) и санитизирует управляющие escape-последовательности перед bracketed paste в терминал.
- **[Высокое потребление памяти при открытии тяжёлых SPA в `WKWebView`]** → `WKWebView` создаётся лениво при первом открытии вкладки `Preview`; кнопка очистки/выгрузки или закрытие окна освобождает веб-процесс WebKit.
