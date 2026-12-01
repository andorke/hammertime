# Design

## Context

Мотивация и границы фичи описаны в [proposal.md](proposal.md), а поведенческий контракт — в [specs/git-log-tree/spec.md](specs/git-log-tree/spec.md).

Текущая архитектура Hammertime:
- `HammertimeCore` — pure Swift 6 / Foundation (`Sendable`, `actor GitService` в `Sources/HammertimeCore/Git/GitService.swift`, парсеры `GitStatusParser` и `GitDiffParser`, аудит команд `GitCommandLogEntry` -> `GitConsoleWindowController`).
- `HammertimeApp` — AppKit UI (`@MainActor`), где `MainWindowController` в `AppMain.swift` (~4.8k LOC) собирает `RootContainerViewController(toolRail:splitViewController:)`, а `splitViewController` делит окно на `leftItem` (`LeftSidebarViewController`) и `mainItem` (`MainAreaViewController`).
- В `Sources/HammertimeApp/DesignSystem/` уже реализованы примитивы 90/8/2 Islands (`HTColors`, `HTTypography`, `HTDesignTokens`, `HTIslandView`, `HTActionButton`, `HTSegmentedPillView`, `HTSplitView`, `HTThemeRefreshable` + `refreshHTThemeHierarchy`).
- Существующий хоткей `Cmd+9` уже закреплён за боковой панелью `Git` (`toggleGitSidebar` в `AppMain.swift` и `KeymapsWindowController.swift`).
- Референсная архитектура: исходники IntelliJ Platform 261 (`platform/vcs-log/{api,graph-api,graph,impl}` и `plugins/git4idea`), идентично работающие в установленной сборке Android Studio 2026.1.4 (`AI-261.26222.65.2614.16204760`).

## Goals / Non-Goals

**Goals:**
- Обеспечить мгновенный первый показ истории (до ~1000 коммитов без `--tags`), а затем фоновую загрузку полного DAG для репозиториев на 10k+ коммитов с прокруткой в 120fps на нативном `NSTableView` + `CGContext`.
- Воспроизвести проверенные алгоритмы IntelliJ Platform 261: DFS-раскладку дорожек по `first-parent` (`GraphLayoutBuilder`), сокращение длинных рёбер (`LONG_EDGE_SIZE = 30` / `1000`) со стрелками перехода, каскад режимов `VisibleGraph` (`Normal`, `IntelliSort`, `First Parent`, фильтрация с пунктирными рёбрами, сворачивание веток), бесшовные удвоенные диагонали `SimpleGraphCellPainter`, группировку рефов `LabelPainter` и 4-панельную композицию `MainFrame`.
- Изолировать новый код в новых файлах (`Sources/HammertimeCore/Git/` и `Sources/HammertimeApp/GitLog/`), минимизировав правки в `AppMain.swift`.
- Заложить чистые точки расширения под будущие changes (`worktree-orchestrator` — WIP-узлы и аннотации веток; `right-stage-panel` — перенаправление `Diff Preview`; `unified-sidebar-and-islands-shell` — готовые `HT*` поверхности).

**Non-Goals:**
- Построение персистентного дискового полнотекстового индекса коммитов (как Lucene/VcsLogIndex в IntelliJ): в zero-LSP IDE достаточно быстрого потокового `git log` и in-memory кэшей на активный репозиторий.
- Интерактивное переписывание истории (`rebase -i`, `reword`, `fixup`, `drop`, `squash`) — отложено в v2.
- Многорепозиторный объединённый граф с колонкой `Root` — в v1 Git Log Tree привязан к активному воркспейсу (`appState.activeWorkspace?.rootURL`), как и остальной Git-сайдбар.

## Decisions

### 1. Граница модулей и файловая структура

Вся новая логика выносится в выделенные файлы без раздувания существующих god-файлов:

- **`Sources/HammertimeCore/Git/`** (чистый Swift/Foundation, `Sendable`):
  - `GitLogModels.swift` — структуры данных (`GitLogCommit`, `GitLogCommitMetadata`, `GitLogCommitDetails`, `GitLogChangedFile`, `GitLogRef`, `GitLogRefKind`, `GitLogBranchTreeNode`, `GitLogFilter`, `GitLogGraphMode`, `GitLogOverlayNode`, `GitResetMode`, `GitLogGraphRow`, `GitLogPrintElement`).
  - `GitLogParser.swift` — потоковый парсер вывода `git log` с однозначными бинарными разделителями (`\u{1e}` запись, `\u{1f}` поле, `\u{00}` для путей), парсер `--decorate=full`, парсер `--name-status -M` / `--numstat` с декодированием путей через `GitStatusParser.unquoteGitPath(_:)`.
  - `GitLogGraphEngine.swift` — порт движка графа IntelliJ 261: `GitPermanentGraph`, `GitGraphLayoutBuilder`, `GitBekSorter` (IntelliSort), `GitVisibleGraph` (режимы `normal`/`intelliSort`/`firstParent`, фильтрация с пунктирами, сворачивание линейных веток), `GitGraphPrintElementGenerator` (`LONG_EDGE_SIZE = 30`, `VERY_LONG_EDGE_SIZE = 1000`, `recommendedWidth`, LRU-кэш видимых строк) и расчёт `containingBranches`.
  - `GitService+Log.swift` — расширение `actor GitService` для двухфазной загрузки, ленивых метаданных, деталей/мульти-диффа, дерева веток и операций над ревизиями.
- **`Sources/HammertimeApp/GitLog/`** (`@MainActor`, AppKit, `HTThemeRefreshable`):
  - `GitLogGeometry.swift` — константы `PaintParameters` (база `rowHeight = 26pt`, масштаб `scale = rowHeight / 22.0`, `laneWidth = 16 * scale`, `circleRadius = 4 * scale`, `lineWidth = 1.5 * scale`, `selectedLineWidth = 2.5 * scale`) и палитра дорожек с адаптацией под `HTColors` (Islands Dark/Light).
  - `GitLogGraphCellView.swift` — кастомный `NSView` отрисовки графа + `GitLogLabelPainter` (ref-пилюли `HEAD`, `local`, `remote`, объединённый `local & origin/local`, теги, `Compact References View`, `Align Labels Right`, тултип, hit-test `elementUnderCursor(at:)`).
  - `GitLogBranchesViewController.swift` — левая сворачиваемая панель веток (`NSOutlineView`: `HEAD`, `Favorites`, `Local`, `Remote`, `Tags`, группировка по `/`, быстрый поиск, тумблер `Filter` / `Navigate`).
  - `GitLogTableViewController.swift` — 6-фильтровый бар, тулбар, `NSTableView` (`Commit`, `Author`, `Date`, `Hash`), контекстное меню коммита, клавиатурная навигация `Left`/`Right`/`Cmd+L`, история `Back`/`Forward`, меню «глаз» Presentation Settings.
  - `GitLogInspectorViewController.swift` — правый вертикальный сплит (`0.7 / 0.3`): сверху дерево/список файлов (`NSOutlineView` с группировкой по папкам и плоским режимом), снизу карточка деталей коммита (`NSTextView` с кликабельными SHA-ссылками, автор/коммиттер, хеш + копирование, рефы и раскрывающийся список `Contained in branches`).
  - `GitLogDockViewController.swift` — корневой 4-панельный контроллер (`Branches | Table | Inspector | Diff Preview`) + свёрнутая `28pt` полоса дока + режим разворота на всю основную область.

*Альтернатива*: добавить всё в `LeftSidebarViewController` или `AppMain.swift`. Отклонено из-за уже критического размера этих файлов (см. `docs/TECH_DEBT.md`) и для обеспечения чистой тестируемости ядра в `HammertimeCoreTests`.

### 2. Двухфазная загрузка из Git и формат команд

По образцу `GitLogProvider.kt` / `GitLogUtil.java`:
1. **Фаза 1 (`readLogFirstBlock(in:limit:)`, по умолчанию `limit = 1000`)**:
   - `git -c core.quotePath=false log HEAD --branches --remotes --date-order --max-count=<limit> --decorate=full --format=%x1e%H%x1f%P%x1f%ct%x1f%at%x1f%an%x1f%ae%x1f%cn%x1f%ce%x1f%D%x1f%s`
   - Намеренно без `--tags` для мгновенного первого отклика. Если в репозитории нет `HEAD` (новый репо без коммитов), возвращает пустой результат без ошибки.
2. **Фаза 2 (`readLogFullGraph(in:)`)**:
   - В фоне выполняет лёгкий запрос всех коммитов с `--branches --remotes --tags --date-order` и минимальным форматом (`%x1e%H%x1f%P%x1f%ct%x1f%D%x1f%an` — без subject/email/body, чтобы снизить объём парсинга на 10k–100k коммитов) + при необходимости инкрементально обновляет refs.
3. **Ленивая догрузка метаданных (`readCommitMetadata(in:hashes:)`)**:
   - При прокрутке за пределы предзагруженного окна (батчами по 64–128 хешей) вызывает `git log --no-walk=unsorted --stdin --format=...` с передачей хешей через `stdinData` (не через argv — избегаем лимита `ARG_MAX` и shell-инъекций).
4. **Детали коммита и мультивыбор (`readCommitDetails(in:hashes:)`)**:
   - Для одного коммита: `git show --no-patch --format=... <hash>` (полное тело + автор/коммиттер/даты) + `git diff-tree --no-commit-id --name-status -r -M -m --first-parent --root <hash>` (изменения относительно первого родителя; для merge-коммита с >1 родителем доступен просмотр diff относительно каждого родителя).
   - Для нескольких выбранных коммитов: если выбрано 2 коммита — для `Compare Revisions` используется `git diff --no-color <older> <newer>`; для мульти-инспектора суммируются изменённые файлы по диапазону/набору выбранных коммитов (объединённый статус по пути с указанием исходных коммитов, а diff файла вычисляется между родителем самого старого и самым новым выбранным коммитом, затрагивающим путь, либо объединением патчей).
5. **Фильтры, требующие Git vs in-memory**:
   - `Branch`, `Text` (по загруженным subject/SHA), `User`, `Date`, `First Parent` работают мгновенно in-memory по уже загруженному `GitPermanentGraph` (с фоновой проверкой полного текста тела/diff только при необходимости).
   - Фильтр `Paths` (и поиск по тексту в незагруженных телах) делегируется `git log --format=%H -- <paths>` для получения `matchingCommitHashes: Set<String>`, которые затем передаются в `GitVisibleGraph` (точно как `VcsLogFiltererImpl` в IntelliJ) — это гарантирует пунктирные рёбра между найденными коммитами при 100% точности Git!

### 3. Порт движка графа IntelliJ Platform 261

```text
[GitLogCommit list (topo/date order)]
              |
              v
  GitPermanentGraph (immutable, int-indexed 0..<N)
   - nodeIndex <-> hash table
   - parents/children adjacency lists
   - GitGraphLayoutBuilder:
       1) collect heads (branch tips + nodes without children)
       2) sort heads: HEAD -> main/master -> local -> remote -> tags -> other
       3) iterative DFS along first-parent: assigns stable layoutIndex & branchColorID
              |
              v
  GitVisibleGraph (rebuilt cheaply on filter/mode/collapse change)
   - Sort/View stage:
       * normal      -> identity order
       * intelliSort -> Bek block reordering (pulls merged branch commits close to merge node)
       * firstParent -> keeps only first-parent chain from visible heads
   - Branch filter   -> BFS/DFS down from selected branch/range heads
   - Collapse stage  -> collapses/expands linear fragments on edge click
   - Commit filter   -> keeps matching nodes + synthesizes dashed edges across hidden ancestors
              |
              v
  GitGraphPrintElementGenerator (row-level, LRU cache 128 rows)
   - active edges per row sorted by layoutIndex
   - long edge truncation (span >= 30 rows, or >= 1000 with Show Long Edges)
     -> keeps visible stub (1 row) + UP/DOWN jump arrow with targetRowIndex
   - weighted recommendedWidth (mean + sigma on top rows)
   - virtual WIP overlay injection above parent node (ready for worktree-orchestrator)
```

*Почему итеративный DFS, а не рекурсивный*: на репозиториях с 10k–50k коммитов в одной линейной ветке рекурсивный DFS переполнит стек Swift; явный массив-стек `[Int]` работает за `O(V + E)` без риска stack overflow и укладывается в десятки миллисекунд.

### 4. Пиксельная отрисовка графа и Ref-пилюль

- **Точная геометрия `GitLogGeometry`** (прямой порт `PaintParameters.java` и `SimpleGraphCellPainter.kt`):
  - При `rowHeight = 26pt` (`scale = 26 / 22`): `laneWidth = 18.9 -> alignToPixel`, `circleRadius = 4.5pt`, `lineWidth = 1.75pt`, `selectedLineWidth = 3.0pt`.
  - **Бесшовные диагонали**: невертикальные рёбра рисуются отрезком от `(x1, midY)` до `(x2, midY ± rowHeight)` внутри `CGContext.clip(to: bounds)` (удвоенная длина за границу ячейки), полностью устраняя антиалиасинговый разрыв на стыке двух соседних строк `NSTableView`.
  - **Двухслойное выделение**: для элементов с `isSelected == true` сначала проход с `selectedLineWidth` и контрастным ореолом (адаптированным под dark/light фон строки), затем второй проход с `lineWidth` и цветом дорожки.
  - **Hit-testing**: `elementUnderCursor(at:)` проверяет сначала узлы (`hypot <= circleRadius + 2`), затем рёбра (расстояние точки до отрезка `<= lineWidth + 2.5`) и стрелки длинных рёбер.
- **Ref-пилюли (`GitLogLabelPainter`)**:
  - Порядок приоритетов: `HEAD` -> `local` (и объединённый `local & origin/local`) -> `remote` -> `tag` -> внешние аннотации (`WT` / агент).
  - При `compactReferencesView == true` отображается первая метка (или иконки-флажки) + счётчик `+N`; при `alignLabelsRight == true` блок пилюль прижимается к правому краю колонки `Commit`; имена длиннее `22` символов усекаются в середине/конце с `…`, полный список рефов доступен в `toolTip`.

### 5. Встраивание в окно и хоткеи

В `MainWindowController` вместо прямой передачи `mainAreaController` в `mainItem` вводится лёгкий контейнер `MainWorkspaceHostViewController` (вертикальный `HTSplitView` + нижняя полоса `28pt`):

```text
MainWindowController -> RootContainerViewController
  +-- ToolRailView (left rail)
  +-- HammertimeSplitViewController (horizontal)
        +-- leftItem: LeftSidebarViewController (Workspaces / Terminals / Git Changes, Cmd+9)
        +-- mainItem: MainWorkspaceHostViewController
              +-- vertical HTSplitView
              |     +-- top: MainAreaViewController (terminals / editors / diffs)
              |     +-- bottom (collapsible): GitLogDockViewController (4-pane Android Studio Git Log)
              +-- bottom strip (28pt, always accessible): GitLogDockStripView
```

- **Режимы отображения дока**:
  - `.collapsed` (по умолчанию): скрыт нижний pane, видна только полоса `28pt` с веткой, счётчиком коммитов/статусом и subject последнего коммита.
  - `.docked`: открыт нижний pane (по умолчанию ~38% высоты окна, с сохранением высоты при переключении в текущей сессии).
  - `.maximized`: верхний pane (`MainAreaViewController`) временно скрывается, Git Log занимает 100% основной области; повторное нажатие кнопки разворота или `Esc` (вне текстового поля) возвращает `.docked`.
- **Хоткеи**:
  - `Cmd+9` сохраняется за `Git` sidebar (рабочие изменения) без breaking change.
  - `Cmd+Shift+9` закрепляется за `View -> Git Log` (и `Git -> Git Log`) — раскрывает/сворачивает док и фокусирует таблицу графа; в `HammertimeTerminalSurfaceView.shouldYieldToMainMenu` добавляется пропуск `Cmd+Shift+9` аналогично `Cmd+,` / `Cmd+1` / `Cmd+9`, не затрагивая `Esc` и `Ctrl+*`.
  - Внутри сфокусированного Git Log: `Right` -> `Go to Parent`, `Left` -> `Go to Child`, `Cmd+L` -> фокус в поле текстового фильтра, `Cmd+[` / `Cmd+]` -> история переходов `Back`/`Forward`.
- **Переиспользование `DiffContentView`**:
  - Добавляем параметр `isReadOnly: Bool = false` (или `DiffPresentationMode`: `.workingTree` vs `.commitPreview`): в `.commitPreview` скрываются кнопки `Stage Hunk` / `Unstage Hunk` / `Revert Hunk`, полоса инлайн-ревью и мутирующие пункты контекстного меню, при этом сохраняются `Unified`/`Side-by-Side`, подсветка синтаксиса, `F7`/`Shift+F7` навигация по ханкам и живое обновление темы.

### 6. Безопасность Git-операций

- Все аргументы (`branchName`, `tagName`, `revision`, `path`) проходят строгую валидацию в `GitService+Log.swift` (запрет пустых строк, NUL-байтов, управляющих символов, ведущих `-` для имён веток/тегов/хешей; обязательный разделитель `--` перед путями).
- Все операции выполняются через существующий `GitService.runGit(...)` (без `/bin/sh`, через `Process.arguments`, с `-c core.quotePath=false` и автоматическим логированием в `GitConsoleWindowController`).
- Деструктивные действия (`Reset --hard`, а также `Checkout Revision` при наличии незакоммиченных изменений) требуют явного подтверждения через `NSAlert`.

## Risks / Trade-offs

- **[Большие репозитории 50k+ коммитов — память и время полного скана]** → Двухфазная загрузка: первый экран готов за десятки миллисекунд на первых 1000 коммитах без `--tags`; фаза 2 читает только минимальные поля графа (`hash`, `parents`, `timestamp`, `refs`, `author`) в фоновой `Task` с отменой при смене воркспейса или закрытии окна; метаданные догружаются только для видимого окна таблицы.
- **[Сложность алгоритма Bek / IntelliSort на сильно переплетённых merge-графах]** → Реализуем детерминированный `GitBekSorter` (разбиение на топологические блоки по `layoutIndex` + сортировка независимых блоков по timestamp) с полным покрытием unit-тестами на ветвления, octopus-мержи, крисс-кросс мержи и сохранение инварианта «родитель всегда ниже потомка».
- **[Производительность отрисовки графа и пилюль в `NSTableView` на 120Hz ProMotion]** → Генератор печатных элементов кэширует строки в LRU (`128` строк), `GitLogGraphCellView` переиспользует subviews/слои без пересоздания на каждый `cellView`, использует прямое рисование в `draw(_:)` по целочисленным пиксельным координатам, а измерение текста для ref-пилюль кэшируется по `(label, font)`.
- **[Взаимодействие с существующим `AppMain.swift` (~4.8k LOC)]** → Новая обёртка `MainWorkspaceHostViewController` и вся логика Git Log выносятся в `Sources/HammertimeApp/GitLog/`; в `AppMain.swift` добавляются только минимальные точки подключения (инициализация контроллера, 2 пункта меню, форвард `refreshActiveGitState` и `refreshTheme`).
- **[Конфликт `Cmd+L` / `Left` / `Right` с редактором и терминалом]** → Навигационные клавиши обрабатываются только когда `firstResponder` принадлежит таблице Git Log (`GitLogTableView`), а `Cmd+L` перехватывается локально внутри `GitLogDockViewController` (`performKeyEquivalent`), не затрагивая терминал или редактор.
