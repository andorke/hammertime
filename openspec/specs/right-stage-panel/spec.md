# right-stage-panel Specification

## Purpose

Определяет выезжающую по требованию правую панель **Stage** в Hammertime: просмотр кода и diff (`Diff & Source`), встроенный нативный `WKWebView`-превьювер (`localhost`, локальные HTML/SVG/Markdown-артефакты, веб-страницы, переключение Desktop / Mobile 390pt) и двусторонний мост между браузером и терминалом CLI-агента (перехват ошибок консоли, DOM Inspect и открытие контента через `hammer open-stage`).

## Requirements

### Requirement: On-Demand Slide-Out Stage Panel

Приложение SHALL предоставлять правую панель `Stage`, свёрнутую по умолчанию для сохранения пространства терминала, с мгновенным открытием/скрытием, переключением ширины и живым обновлением темы.

#### Scenario: Stage opens via toolbar button or Cmd+E and toggles Wide mode
- **WHEN** пользователь нажимает кнопку `Stage` в верхнем тулбаре или клавиши `Cmd+E`
- **THEN** справа от центральной сцены плавно открывается островная панель `Stage` (не перезапуская активные терминалы), кнопка `Wide` переключает панель между стандартной и расширенной шириной, а повторный `Cmd+E` скрывает её и возвращает фокус в активную сцену

#### Scenario: Stage respects live theme refresh and terminal key routing
- **WHEN** активная тема приложения или системный Dark/Light режим macOS переключаются при открытой панели `Stage`
- **THEN** хром панели, встроенный Diff/Source и фон/стиль Markdown-превью обновляются без перезапуска окна, а при фокусе внутри Ghostty-терминала `Esc` и `Ctrl+*` по-прежнему передаются в PTY

### Requirement: Diff and Source Review Inside Stage

Панель `Stage` SHALL включать вкладку `Diff & Source`, переиспользующую существующие редакторы и diff-вьювер Hammertime для быстрого просмотра правок активной сессии или коммита из `Git Log Tree`.

#### Scenario: Viewing working-tree diff with inline review or switching to Source
- **WHEN** пользователь открывает файл или дифф во вкладке `Diff & Source` панели `Stage`
- **THEN** в режиме `Diff` отображается унифицированный или side-by-side дифф с поддержкой `Stage Hunk` и инлайн-комментариев (`Cmd+Shift+L` в PTY) для рабочих изменений (либо read-only дифф для коммита из `Git Log Tree`), а переключатель `Source` показывает полный файл с подсветкой синтаксиса

### Requirement: Native WKWebView Preview, Artifacts, and Responsive Viewport

Панель `Stage` SHALL включать вкладку `Preview / Web` на базе встроенного `WKWebView` для просмотра локальных dev-серверов, веб-страниц и локальных артефактов без добавления внешних бинарных движков.

#### Scenario: Loading localhost, web URLs, and local HTML or Markdown artifacts
- **WHEN** пользователь вводит `http://`/`https://` URL в адресной строке или открывает локальный файл (`.html`, `.svg`, `.md`, `.pdf`, изображение)
- **THEN** `WKWebView` отображает страницу с рабочими кнопками `Back`, `Forward`, `Reload`, локальные Markdown-файлы рендерятся в безопасный стилизованный HTML с учётом текущей темы, а небезопасные URL-схемы (`javascript:`, `data:`) отклоняются

#### Scenario: Toggling Desktop and Mobile 390pt viewport modes
- **WHEN** пользователь включает режим `Mobile` в адресной строке панели `Stage`
- **THEN** viewport встроенного превью переключается на фиксированную мобильную ширину (`390pt`) по центру панели для проверки адаптивной вёрстки, а повторное нажатие возвращает полную ширину

### Requirement: Browser-to-Agent Console and DOM Inspect Bridge

Панель `Stage` SHALL обеспечивать безопасную передачу диагностического контекста из `WKWebView` в терминал CLI-агента через сворачиваемую консоль ошибок и опциональный режим DOM Inspect.

#### Scenario: Runtime JS error appears in Console and sends stack trace to agent PTY
- **WHEN** на странице в `Preview` возникает ошибка выполнения (`console.error`, `window.onerror` или `unhandledrejection`)
- **THEN** она фиксируется в сворачиваемой панели `Console` с бейджем количества ошибок, а нажатие `Fix Error → Agent` отправляет сообщение и стектрейс в активный/предпочтительный терминал через bracketed paste без перезаписи системного буфера обмена

#### Scenario: Opt-in DOM Inspect captures element context without interfering with normal browsing
- **WHEN** режим `DOM Inspect` выключен (состояние по умолчанию)
- **THEN** клики по странице работают как обычная навигация; при явном включении `DOM Inspect` наведение подсвечивает элемент DOM, а клик отправляет его компактный CSS-селектор, размеры и текстовый фрагмент в терминал агента через bracketed paste

### Requirement: Programmatic Stage Opening via Control Socket

Приложение SHALL принимать запросы `open_stage` через защищённый управляющий Unix-сокет `hammertime.sock` и открывать переданный URL или файл в панели `Stage`.

#### Scenario: CLI agent opens localhost preview or artifact in Stage via hammer open-stage
- **WHEN** агент или пользователь выполняет `hammer open-stage <url-or-file>` (с опциональным `--tab preview|diff|source|web`)
- **THEN** приложение валидирует цель (отклоняя небезопасные схемы), раскрывает панель `Stage`, переключается на соответствующую вкладку и загружает указанный ресурс
