# Proposal

## Why

В Hammertime уже есть боковая панель локальных Git-изменений (status, diff, staging, branches, stashes), но полностью отсутствует история коммитов, визуальный граф веток, инспектор коммитов и операции над ревизиями. Разработчику приходится переключаться в Android Studio или внешние Git-клиенты, чтобы понять топологию веток, посмотреть изменения в коммите или выполнить cherry-pick/reset/revert. Добавление нативного Git Log Tree на базе архитектуры IntelliJ Platform / Android Studio (сборка 261) закрывает этот пробел в 120fps на Swift 6 + AppKit без JVM и создаёт фундамент для последующей визуализации worktree и живых AI-агентов прямо на графе.

## What Changes

- Добавление ядра истории Git и графа коммитов в `HammertimeCore`:
  - Двухфазная асинхронная загрузка истории через `GitService` (мгновенный первый блок `HEAD --branches --remotes` без тормозящего `--tags`, фоновая догрузка полного DAG и тегов, ленивая оконная подгрузка метаданных через `--no-walk --stdin`, загрузка полных деталей коммита и суммарного diff при мультивыборе коммитов).
  - Неизменяемый граф `GitPermanentGraph` с DFS-раскладкой дорожек по первому родителю (`GitGraphLayoutBuilder`), каскадом режимов отображения `GitVisibleGraph` (`normal`, `intelliSort`, `firstParent`, фильтрация с пунктирными рёбрами, сворачивание линейных веток) и генератором печатных элементов `GitGraphPrintElementGenerator` (обрезка длинных рёбер со стрелками перехода, взвешенная ширина колонки, кэш видимых строк, расчёт `containingBranches`).
  - Операции над ревизиями и ветками в `GitService`: `checkoutRevision`, `createBranchFromCommit`, `createTag`, `cherryPick`, `revertCommit`, `resetBranch(mode:)`, `diffBetweenCommits`, `diffCommitWithLocal`, а также структурированный список веток/тегов (`local`, `remote`, `tags`, `HEAD`) с группировкой по `/`.
  - Точки расширения для будущих worktree и агентских оверлеев (виртуальные WIP-узлы и аннотации веток) без зависимостей от ещё не реализованного оркестратора.
- Добавление 4-панельного UI **Git Log Tree** в `HammertimeApp` (`Sources/HammertimeApp/GitLog/`) в эстетике 90/8/2 Islands:
  - Нижний док в основном окне: в свёрнутом состоянии — тонкая статус-полоса (`28pt`) с кратким статусом репозитория и последним коммитом; по клику или `Cmd+Shift+9` раскрывается на рабочую высоту с возможностью разворота на всю основную область окна.
  - Левая сворачиваемая панель веток (`Branches`): `HEAD`, `Favorites`, `Local`, `Remote`, `Tags`, группировка по `/`, быстрый поиск, два режима клика (`Filter` / `Navigate`).
  - Центральная панель: строка 6 фильтров (`Text` с Regex/Match Case/SHA, `Branch`, `User`, `Date`, `Paths`, `Graph Options`), тулбар (`Refresh`, `Cherry-Pick`, `Focus HEAD`, `Go to Hash/Ref`, меню настроек презентации «глаз») и таблица графа `NSTableView` (`Commit [Graph + Refs + Subject]`, `Author`, `Date`, `Hash`) с 120fps CoreGraphics-отрисовкой по пропорциям IntelliJ `PaintParameters` (бесшовные удвоенные диагонали, двухслойное выделение ветки, узлы `fill`/`head`/`outline`, стрелки длинных рёбер, ref-пилюли `LabelPainter` с объединением `local & origin/local`, `Compact References View`, `Show Tag Names`, `Align Labels Right`).
  - Правая панель инспектора (`0.7 / 0.3` вертикальный сплит): сверху дерево/список изменённых файлов с группировкой по директориям и поддержкой суммарного diff для нескольких выделенных коммитов; снизу карточка деталей коммита (сообщение с кликабельными SHA-ссылками, автор/коммиттер, хеш с копированием, ветки/теги и раскрывающийся список `Contained in branches`).
  - Встроенный сворачиваемый `Diff Preview` справа (переиспользует `DiffContentView` в режиме просмотра коммита без кнопок staging/revert) и контекстное меню коммита (`Checkout Revision`, `New Branch...`, `New Tag...`, `Cherry-Pick`, `Revert Commit`, `Reset Current Branch to Here...`, `Compare Revisions`, `Show Diff with Local`, `Copy Hash`).
  - Клавиатурная навигация (`Right` = Go to Parent, `Left` = Go to Child, `Cmd+L` = фокус в поиск внутри Git Log, история переходов `Back`/`Forward`), пункты в меню `View` / `Git` и обновление шпаргалки `KeymapsWindowController`.
- **Вне скоупа (последующие OpenSpec changes)**:
  - Интерактивный rebase, reword, drop, fixup, squash-редактирование истории (v2-расширение).
  - Пересборка левого сайдбара на карточки-контейнеры и перекомпоновка всего окна на острова (`unified-sidebar-and-islands-shell`).
  - Создание/управление `git worktree` и живые бейджи агентов на ветках (`worktree-orchestrator`).
  - Универсальная правая панель Stage с `WKWebView` (`right-stage-panel`).

## Capabilities

### New Capabilities
- `git-log-tree`: Нативный 4-панельный Git Log Tree в стиле Android Studio / IntelliJ Platform 261 (двухфазная загрузка истории, движок графа DAG с дорожками, длинными рёбрами и режимами сортировки, 6 фильтров, дерево веток, инспектор коммита с мульти-диффом, Diff Preview, контекстные операции над ревизиями и нижний док с разворотом на основную область).

### Modified Capabilities
<!-- Требования существующих спецификаций `app-identity-and-cli` и `islands-design-system` не изменяются; новый UI использует готовые токены и примитивы `islands-design-system` как потребитель. -->

## Impact

- **`Sources/HammertimeCore/Git/`**: новые файлы `GitLogModels.swift`, `GitLogParser.swift`, `GitLogGraphEngine.swift`, `GitService+Log.swift`; расширение `GitService` без нарушения существующих публичных API и чистой границы Swift/Foundation.
- **`Sources/HammertimeApp/GitLog/`**: новая подсистема UI (`GitLogGeometry.swift`, `GitLogGraphCellView.swift`, `GitLogBranchesViewController.swift`, `GitLogTableViewController.swift`, `GitLogInspectorViewController.swift`, `GitLogDockViewController.swift`).
- **Интеграция в `Sources/HammertimeApp/`**: точечное подключение в `AppMain.swift` (контейнер основной области + нижний док, меню `View -> Git Log` `Cmd+Shift+9` и `Git -> Git Log`, обновление при git-событиях/смене воркспейса), поддержка read-only commit diff режима в `DiffContentView.swift`, добавление хоткеев в `KeymapsWindowController.swift` и при необходимости новых иконок в `HammertimeIcons.swift`.
- **`Tests/HammertimeCoreTests/`**: новые тестовые наборы `GitLogParserTests.swift`, `GitLogGraphEngineTests.swift`, `GitServiceLogTests.swift` на Swift Testing (`import Testing`), включая интеграционные тесты на временных Git-репозиториях и бенчмарк-проверку производительности парсера/графа.
- **Документация и контракты**: обновление `Sources/HammertimeCore/AGENTS.md`, `Sources/HammertimeApp/AGENTS.md`, `docs/ARCHITECTURE.md` (после реализации).
