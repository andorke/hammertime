# Tasks

## 1. Модели и потоковый парсер Git Log (`HammertimeCore`)

- [x] 1.1 Создать `Sources/HammertimeCore/Git/GitLogModels.swift` с `Sendable`-моделями истории (`GitLogCommit`, `GitLogCommitMetadata`, `GitLogCommitDetails`, `GitLogChangedFile`, `GitLogRef`, `GitLogRefKind`, `GitLogBranchTreeNode`, `GitLogFilter`, `GitLogGraphMode`, `GitLogOverlayNode`, `GitResetMode`, `GitLogPrintElement`) и убедиться, что `swift build --target HammertimeCore` собирается без предупреждений.
- [x] 1.2 Создать `Sources/HammertimeCore/Git/GitLogParser.swift` для парсинга записей `git log` с бинарными разделителями (`%x1e`/`%x1f`), `--decorate=full` (включая объединение парных `local` + `origin/<name>`), `--name-status -M` с декодированием C-экранированных путей, а также построения иерархического дерева веток по `/`, и проверить через `swift test --filter GitLogParserTests` (покрыв юнит-тестами декорации, переименования, спецсимволы в путях, пустой вывод и группировку веток).

## 2. Движок графа DAG по архитектуре IntelliJ 261 (`HammertimeCore`)

- [x] 2.1 Реализовать в `Sources/HammertimeCore/Git/GitLogGraphEngine.swift` неизменяемый `GitPermanentGraph` и итеративный DFS-алгоритм `GitGraphLayoutBuilder` (сортировка голов `HEAD` -> `main`/`master` -> `local` -> `remote` -> `tags`, стабильное назначение `layoutIndex` и цвета вдоль цепочки `first-parent`, вычисление `containingBranches`), подтвердив корректность юнит-тестами в `Tests/HammertimeCoreTests/GitLogGraphEngineTests.swift`.
- [x] 2.2 Реализовать в `GitLogGraphEngine.swift` `GitVisibleGraph` (`normal`, `intelliSort` / Bek-сортировка блоков, `firstParent`, фильтрация по веткам и диапазонам `A..B`, фильтрация по множеству совпавших коммитов с синтезом пунктирных рёбер, сворачивание/разворачивание линейных фрагментов) и `GitGraphPrintElementGenerator` (обрезка длинных рёбер с порогами `30` и `1000` + стрелки перехода `targetRowIndex`, взвешенная `recommendedWidth`, LRU-кэш на 128 строк, встраивание виртуальных `GitLogOverlayNode` WIP-узлов), подтвердив работу тестами `swift test --filter GitLogGraphEngineTests`, включая стресс-тест на 10 000 коммитов.

## 3. Двухфазная загрузка и операции ревизий в `GitService` (`HammertimeCore`)

- [x] 3.1 Создать `Sources/HammertimeCore/Git/GitService+Log.swift` с двухфазной загрузкой (`readLogFirstBlock` без `--tags`, `readLogFullGraph` с тегами), ленивой подгрузкой метаданных батчами (`readCommitMetadata` через `--no-walk=unsorted --stdin`), загрузкой деталей одного и нескольких коммитов (`readCommitDetails`, `readMultiCommitChanges`, `readCommitFileDiff`), получением инвентаря веток/тегов (`readBranchInventory`) и фильтрацией путей (`matchingCommitHashes`), подтвердив работу интеграционными тестами на временном Git-репозитории в `Tests/HammertimeCoreTests/GitServiceLogTests.swift` (включая пустой репозиторий без коммитов и не-git каталог).
- [x] 3.2 Добавить в `GitService+Log.swift` безопасные операции ревизий (`checkoutRevision`, `createBranchFromCommit`, `createTag`, `cherryPick`, `revertCommit`, `resetBranch(mode:)`, `diffBetweenCommits`, `diffCommitWithLocal`) с валидацией входных имён и защитой через `--`, покрыв их тестами в `GitServiceLogTests.swift` и задокументировав новые контракты в `Sources/HammertimeCore/AGENTS.md` (проверить `swift test --filter GitServiceLogTests`).

## 4. Геометрия, CoreGraphics-рендерер графа и Ref-пилюли (`HammertimeApp/GitLog`)

- [x] 4.1 Создать `Sources/HammertimeApp/GitLog/GitLogGeometry.swift` с масштабируемыми константами `PaintParameters` (шаг дорожки, радиус узлов, толщина обычных/выбранных линий, выравнивание по физическим пикселям) и палитрой дорожек, адаптирующейся к `HTColors` (Islands Dark/Light), и убедиться, что `swift build` проходит без предупреждений.
- [x] 4.2 Создать `Sources/HammertimeApp/GitLog/GitLogGraphCellView.swift` с CoreGraphics-отрисовкой бесшовных удвоенных диагональных рёбер, двухслойной подсветки выбранной ветки (`2.5pt`/`1.5pt`), узлов `fill`/`head`/`outline`/WIP, пунктирных рёбер, стрелок длинных рёбер, hit-test `elementUnderCursor(at:)`, а также рендерером ref-пилюль `GitLogLabelPainter` (`HEAD`, объединённый `local & origin/local`, `Compact References View`, `Show Tag Names`, `Align Labels Right`, усечение >22 символов, тултип) с поддержкой `HTThemeRefreshable`, проверив сборку `swift build`.

## 5. 4-панельный UI Git Log Tree и read-only Diff Preview (`HammertimeApp/GitLog`)

- [x] 5.1 Расширить `Sources/HammertimeApp/DiffContentView.swift` режимом `isReadOnly` (`.commitPreview`), скрывающим кнопки staging/revert и полосу инлайн-ревью при сохранении `Unified`/`Side-by-Side`, подсветки и `HTThemeRefreshable`, и проверить сборку `swift build`.
- [x] 5.2 Создать `Sources/HammertimeApp/GitLog/GitLogBranchesViewController.swift` (сворачиваемая левая панель веток `HEAD`, `Favorites`, `Local`, `Remote`, `Tags` с группировкой по `/`, быстрым поиском и переключением режимов клика `Filter` / `Navigate`) с `HTThemeRefreshable`, проверив сборку `swift build`.
- [x] 5.3 Создать `Sources/HammertimeApp/GitLog/GitLogTableViewController.swift` (строка 6 фильтров `Text [Regex/Case/SHA]`, `Branch`, `User`, `Date`, `Paths`, `Graph Options`; тулбар с `Refresh`, `Cherry-Pick`, `Focus HEAD`, `Go to Hash/Ref`, меню презентации «глаз»; таблица `NSTableView` с колонками `Commit`, `Author`, `Date`, `Hash`, ленивой догрузкой при скролле, кликами по стрелкам/рёбрам графа, контекстным меню коммита и клавиатурной навигацией `Right`/`Left`/`Cmd+L`/`Back`/`Forward`), проверив сборку `swift build`.
- [x] 5.4 Создать `Sources/HammertimeApp/GitLog/GitLogInspectorViewController.swift` (вертикальный сплит `0.7 / 0.3`: дерево/список изменённых файлов с группировкой по папкам и поддержкой мультивыбора коммитов + карточка деталей коммита с кликабельными SHA-ссылками, автором/коммиттером, копированием хеша, рефами и раскрывающимся списком `Contained in branches`), проверив сборку `swift build`.
- [x] 5.5 Создать `Sources/HammertimeApp/GitLog/GitLogDockViewController.swift` (4-панельный `MainFrame`-сплит `Branches | Table | Inspector | Diff Preview`, координация двухфазной загрузки с генерациями/отменой, выполнение контекстных Git-операций с подтверждением деструктивных действий, свёрнутая `28pt` полоса дока и переключение режимов `.collapsed` / `.docked` / `.maximized`), проверив сборку `swift build`.

## 6. Интеграция в окно, хоткеи, шпаргалка и документация (`HammertimeApp`)

- [x] 6.1 Встроить `MainWorkspaceHostViewController` (вертикальный `HTSplitView` для `MainAreaViewController` + `GitLogDockViewController` + нижняя полоса `28pt`) в `Sources/HammertimeApp/AppMain.swift`, добавить меню `View -> Git Log` (`Cmd+Shift+9`) и `Git -> Git Log`, связать обновления при смене воркспейса, git-операциях и смене темы (`HTThemeRefreshable`), а также пропустить `Cmd+Shift+9` в `Sources/HammertimeApp/TerminalTabContentView.swift` без затрагивания `Esc`/`Ctrl+*`, проверив `swift build`.
- [x] 6.2 Обновить шпаргалку `Sources/HammertimeApp/KeymapsWindowController.swift` (добавить `Cmd+Shift+9` и навигацию Git Log `Left`/`Right`/`Cmd+L`), а также обновить контракты в `Sources/HammertimeApp/AGENTS.md` и архитектурный обзор в `docs/ARCHITECTURE.md`, проверив `swift build` без предупреждений.

## 7. Сквозная верификация

- [x] 7.1 Прогнать полную сборку `swift build` (0 ошибок, 0 предупреждений) и весь набор тестов `swift test` (все существующие и новые наборы `GitLogParserTests`, `GitLogGraphEngineTests`, `GitServiceLogTests` зелёные).
- [x] 7.2 Собрать изолированный dev-бандл `./Scripts/build-app.sh --debug --dev --no-install` и проверить отсутствие необработанных файлов/регрессий сборки.

## Workflow follow-up

- После реализации и верификации выполнить `/openspec-verify-change git-log-tree` и ревью диффа.
- Заархивировать change `git-log-tree` с синхронизацией спецификации в `openspec/specs/git-log-tree/spec.md`.
- Перейти к `propose` следующего change `unified-sidebar-and-islands-shell` (с выбранным стилем «Карточки-контейнеры / Workspace Pods»).
