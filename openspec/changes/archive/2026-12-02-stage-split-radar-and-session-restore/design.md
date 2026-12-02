# Design

## Context

Мотивация и список проблем описаны в `proposal.md`. Текущая архитектура Hammertime разделена на pure-Swift ядро (`HammertimeCore`, без AppKit) и AppKit UI (`HammertimeApp`, `@MainActor`, дизайн-система 90/8/2 Islands). По итогам исследования кода и локальных БД (`~/.gemini/antigravity-cli/conversation_summaries.db`, `~/.codex/sessions/`) выявлены конкретные первопричины всех проблем:

1. `MainPaneNode` не умеет удалять пустую группу (`.tabs([])`), а `MainTabGroupViewController` не имеет кнопки закрытия панели.
2. `RightStagePanelViewController` использует фиксированный переключатель `Diff & Source | Preview` без модели вкладок; в `AppMain.handleStageDrop` ветка `.projectTree` не монтирует дерево файлов.
3. В `MainTabGroupViewController.update` неактивные вкладки получают `targetView.isHidden = true`; при заимствовании в `TerminalStageDeckViewController` (`borrowTerminalView`) флаг `isHidden` не сбрасывается в `false`, поэтому неактивный терминал в `Split`/`Swarm` рисуется пустым.
4. `WorkspacePodsListViewController` вычисляет подсветку слотов независимо от `TerminalStageDeckViewController` (игнорируя автовыбор второго слота в `Split`, слоты `Swarm` и мульти-сплит `Terminal`).
5. В `WorkspacePodCardView` метка ветки (`branchLabel`) привязана к `chipsStack.leadingAnchor`, но не к `hoverActionsStack.leadingAnchor`, поэтому при hover наезжает на иконку агента.
6. `AgentSessionStoreScanner.scanAgyDatabase` открывает WAL-базу через `SQLITE_OPEN_READONLY` без fallback на URI `?mode=ro&immutable=1` → при отсутствии `-shm` `sqlite3_prepare_v2` возвращает `14` (`SQLITE_CANTOPEN`) и пустой массив. `scanCodexSessions` проверяет только папки последних 2 дней, теряя продолженные старые сессии. В `AppMain.refreshSessionRadar` отмена `Task` не сбрасывает `isRadarScanning`.
7. `SavedTabItem(tab:)` отбрасывает все `.terminal` вкладки (`return nil`), поэтому при перезапуске Hammertime терминалы и сессии агентов полностью теряются.

## Goals / Non-Goals

**Goals:**
- Сделать правую панель Stage полноценным многовкладочным контейнером (`Diff/Source`, `Files`, `Preview`) с понятным закрытием каждой вкладки и поддержкой drag-and-drop `Files`.
- Добавить предсказуемое закрытие пустых и непустых сплит-панелей в основной области (`×` и `⌘W`) и адаптивное пустое состояние.
- Гарантировать видимость всех слотов в `Split`/`Swarm` и единую визуальную маркировку активных/side-by-side терминалов в сайдбаре.
- Починить отказоустойчивость радара (`agy` WAL, рекурсивный `codex`, неблокирующий поллинг), перевести порядок «Возможных сессий» на время последнего использования и сделать секцию сворачиваемой.
- Реализовать надёжное сохранение и простое восстановление терминальных вкладок и CLI-сессий агентов после перезапуска Hammertime (в 1 клик по умолчанию + опциональный автозапуск в настройках).

**Non-Goals:**
- Сохранение и восстановление содержимого scrollback-буфера PTY или произвольных неинтерактивных фоновых команд (например, `npm run dev`) без явного протокола `resume`.
- Изменение внешнего формата БД `agy` / `codex` / `claude` (строго read-only доступ).
- Выход за архитектурный инвариант pure-Swift `HammertimeCore`.

## Decisions

### 1. Многовкладочный Right Stage с поддержкой `Files`

```
+-------------------------------------------------------------------+
| [Files x] [AppMain.swift (Diff) x] [Preview x] [+] ... [<->] [x]  | <-- Header (36pt)
+-------------------------------------------------------------------+
| Sources/AppMain.swift              [Diff | Source] [Open in Main] | <-- Sub-bar (30pt, only for Diff/Source)
+-------------------------------------------------------------------+
|                                                                   |
|   Active Stage Tab Content:                                       |
|   - DiffContentView / EditorDocumentViewController                |
|   - ProjectTreeViewController (Files)                             |
|   - StageWebPreviewViewController (lazy WKWebView)                |
|                                                                   |
+-------------------------------------------------------------------+
```

- **Решение**: ввести внутреннюю модель `StageTabItem` (`.diffSource(fileURL, title, mode, staged, ...)`, `.projectTree(workspaceID, rootURL)`, `.preview(StageTarget, title)`), горизонтальную полосу `StageTabPillView` с кнопкой `×` на каждой вкладке и контекстным меню (`Открыть в основном окне`, `Закрыть`, `Закрыть остальные`, `Закрыть все`). Кнопка `+` заменяет текстовую кнопку «Выбрать» в шапке и предлагает Git Changes, открытые файлы, `Дерево файлов (Files)` и `Веб-превью (URL…)`.
- **Почему не оставили переключатель `Diff & Source | Preview`**: статичный сегментник не позволял закрывать отдельный открытый элемент, не вмещал 3-й тип (`Files`) и перезатирал предыдущий diff при открытии нового файла.
- **Корнер-кейсы**:
  - Ленивая инициализация `WKWebView` сохраняется: `StageWebPreviewViewController` создаётся только при открытии `.preview`-вкладки и отключается при закрытии всех `.preview`-вкладок.
  - При перетаскивании `Files` (`.projectTree`) или любого файла/diff поверх `ProjectTreeViewController` внутри Stage убедиться, что `ProjectOutlineView` не перехватывает внутренние pasteboard-типы Stage.
  - Дедупликация вкладок: повторное открытие того же `(fileURL, staged)` или `.projectTree` активирует существующую вкладку Stage.

### 2. Закрытие сплит-панелей в основной области (`MainPaneNode.closeGroup`)

- **Решение**: добавить `MainPaneNode.closeGroup(id: UUID) -> Bool` и `WorkspaceContext.closeGroup(id: UUID) -> Bool` в `HammertimeCore`. В `MainTabGroupViewController` при `showActiveGroupBorder == true` (`totalGroups > 1`) справа от `splitDownButton` показывать кнопку `closePaneButton` (`×`).
- **Корнер-кейсы**:
  - Пустая сплит-панель закрывается без диалогов одним кликом по `×` или нажатием `⌘W`.
  - Непустая панель поочерёдно валидирует dirty-файлы и живые терминалы через существующие алерты; при «Отмена» закрытие прерывается, оставшиеся вкладки не теряются.
  - `MainEmptyStateView` переводится в вертикальную компактную раскладку кнопок при ширине панели `< 340pt`, а `contentContainer` получает `masksToBounds = true`, полностью исключая наезд кнопок на соседние сплиты (как на скриншоте 1).

### 3. Единый резолвер видимых слотов и фикс `Split`/`Swarm`

```
                   AppWorkspaceState.visibleStageTerminalSlots()
                         (Single Source of Truth in Core)
                                   /            \
                                  v              v
              TerminalStageDeckViewController   WorkspacePodsListViewController
              (renders Split / Swarm slots)     (badges: Слева / Справа / 1..4 / Панель N)
```

- **Решение**:
  1. В `MainAreaViewController.borrowTerminalView` и `DeckTerminalSlotView.setupUI` явно выставлять `terminalView.isHidden = false` и `terminalView.setSurfaceActive(true)`.
  2. Добавить `StageTerminalSlotBadge` и `AppWorkspaceState.visibleStageTerminalSlots() -> [StageVisibleTerminalSlot]` в `HammertimeCore`:
     - `.split`: стабильно вычисляет `(primary, secondary)` — сначала `activeTab` если это `.terminal`, иначе `preferredTerminalTabID()`, иначе первый терминал; второй слот — `secondarySplitTerminalID` (если жив и `!= primary`), иначе следующий терминал того же воркспейса, иначе любой другой терминал.
     - `.swarm`: до 4 слотов из `swarmTerminalCandidates(limit: 4)`.
     - `.terminal`: активные терминальные вкладки всех видимых `MainTabGroup` (при `groups.count > 1` нумеруются как `Панель 1`, `Панель 2`, …).
  3. В `AppMain.focusTerminalWork` при `stageLayoutMode == .split`: если выбранный терминал уже занимает правый слот (`secondarySplitTerminalID == tabID`), мы фокусируем его слот и сохраняем пару слотов стабильной без случайной перестановки; если кликнут третий терминал — он заменяет неактивный слот (или становится primary, сдвигая предыдущий primary в secondary).
  4. В `WorkspacePodTerminalRowView` добавить компактный `slotBadgeLabel` (`Слева` / `Справа` / `1`–`4` / `П1`) и чёткую левую акцентную полосу (`2.5pt`) для текущего сфокусированного терминала.
  5. В `WorkspacePodCardView` переподключать trailing-констрейнты `nameLabel` и `branchLabel` к `hoverActionsStack.leadingAnchor` при hover и к `chipsStack.leadingAnchor` в обычном состоянии.

### 4. Отказоустойчивый Session Radar и сортировка по последнему использованию

- **SQLite WAL fallback (`AgentSessionStoreScanner`)**:
  1. Попытка открыть через `sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil)` + `sqlite3_prepare_v2`.
  2. При ошибке (`rc != SQLITE_OK`, включая `SQLITE_CANTOPEN = 14` на WAL без `-shm`) — повторное открытие через URI `file:<percentEncodedPath>?mode=ro&immutable=1` с флагами `SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX`.
  3. Динамическая проверка наличия колонок `nesting_depth` и `last_user_input_time` через `PRAGMA table_info(conversation_summaries)` (обратная совместимость с минимальными тестовыми схемами): фильтрация `nesting_depth = 0`, вычисление `lastActivityAt = max(last_modified_time, last_user_input_time)` (отбрасывая Go zero-time `0001-01-01`).
- **Рекурсивный сканер Codex + окно 7 дней**:
  - `FileManager.default.enumerator` по `sessionsDirectory` с чтением `.contentModificationDateKey` и `.isRegularFileKey` (537 файлов проходятся за < 5 мс), фильтрация по `maxAge = 7 * 24 * 3600`, сортировка по `mtime` убыв.
- **Сортировка по последнему использованию**:
  - `SessionRadarEngine.aggregate` сортирует `items` по `lastActivityAt` по убыванию (тай-брейкеры: `isLiveExternalProcess`, `status`, `id`). Для живых активных процессов (`isRunningActively`) без свежего стора `lastActivityAt = max(matchedStore?.lastModifiedAt ?? now, now)`.
  - `formatRussianAge` поддерживает дни (`1 д назад`, `3 д назад`).
- **Неблокирующий поллинг (`AppMain.swift`)**:
  - Замена липкого `isRadarScanning` на `radarScanGeneration: UInt64` + `inFlightRadarGeneration: UInt64?`; отмена предыдущей задачи не мешает запуску новой. Форсированное обновление радара при `switchToProject`, `openOrSelectWorkspace`, `closeWorkspace`.
- **Сворачиваемые «Возможные сессии» (`WorkspacePodCardView`)**:
  - Интерактивный заголовок `PodRadarHeaderButton` с шевроном (`▾`/`▸`) и текстом `Возможные сессии (N)`. Состояние хранится в `UserDefaults` (`Hammertime.collapsedRadarWorkspaces` по `rootPath`). Блок `emptyContainer` (`+ Терминал`) показывается всегда, когда `terminalRows.isEmpty`, независимо от наличия радарных сессий.
- **Точное сопоставление домашней папки (`WorkspacePathMatcher`)**:
  - Если `rootURL` воркспейса равен `FileManager.default.homeDirectoryForCurrentUser` (`~`), правило матчинга ограничивается точным совпадением `resolvedPath == resolvedPrefix` (без префиксного захвата всех вложенных каталогов вроде `~/tinode` или `~/pet_projects/hammertime`).
- **Явная кнопка закрытия `×` и `Esc`/`⌘W` во всех плавающих HUD-окнах**:
  - В `SessionRadarHUDController` (справа от `Обновить`), а также в `QuickOpenPanelController`, `FindInFilesPanelController` и `CommandPalettePanelController` добавляется компактная кнопка `HTHoverButton(symbolName: "xmark", toolTip: "Закрыть (Esc)")`, а в `NSPanel`-подклассе обрабатываются `Esc` (`keyCode == 53`) и `⌘W` на уровне окна (`sendEvent`/`performKeyEquivalent`), чтобы закрытие срабатывало даже после клика по таблице или кнопкам внутри HUD.

### 5. Восстановление терминалов и «молотилок» после перезапуска

```
  [Живая работа / перед выходом]
       |
       v
  resolveLiveTerminalMetadata()
   1) Явный initialCommand (resume UUID)
   2) Дочерние процессы текущего PID (MacOSProcessScanner)
   3) Захваченный из хуков / сопоставленный уникальный StoredAgentSessionRecord
   4) Живой cwd из Ghostty + manualTitle + isolationMode (WT/Local)
       |
       v
  HammertimeProject.snapshot (JSON, periodic + onWillTerminate)
   - SavedTabItem.Kind.terminal(SavedTerminalSession)
   - stageLayoutMode + secondarySplitTerminalTabID
       |
  [Перезапуск Hammertime]
       |
       v
  WorkspaceContext restores terminal tabs with pendingRestore: TerminalRestoreState
       |
       +--> Режим "prompt" (по умолчанию, безопасный 1 клик):
       |      Вкладка сразу на месте (имя, WT, Split/Swarm), PTY не стартует впустую;
       |      внутри аккуратная карточка [▶ Продолжить сессию] [>_ Открыть shell]
       |      + общий баннер в окне [▶ Восстановить все (N)]
       |
       +--> Режим "auto" (включается в Settings -> General):
              При открытии автоматически стартует PTY с resume-командой (или shell)
```

- **Почему по умолчанию `prompt` (1 клик) + переключатель `auto` в настройках**:
  - После перезапуска пользователь мгновенно видит все свои «молотилки» на привычных местах, в нужном `Split`/`Swarm` и с именами (`исправления`, `фичи`), но 6 фоновых агентов не начинают одновременно нагружать CPU/API без желания пользователя; при этом одним кликом по `Восстановить все (N)` или по кнопке в вкладке всё поднимается моментально. Для тех, кто хочет 0 кликов — один чекбокс в `⌘,`.
- **Обратная совместимость `ProjectStore.swift`**:
  - `SavedTabItem.Kind` расширяется новым case `.terminal(SavedTerminalSession)`.
  - В `HammertimeProject` поля `stageLayoutMode: MainStageLayoutMode?` и `secondarySplitTerminalID: UUID?` декодируются через `decodeIfPresent` (дефолт `.terminal` / `nil`).
  - В `SavedTerminalSession` хранятся: `manualTitle`, `workingDirectoryPath`, `isolationMode`, `agentKind`, `resumeSessionID`, `lastSummary`, `lastActiveAt`.
- **Безопасность и валидация при восстановлении**:
  - `resumeSessionID` всегда прогоняется через `SessionRadarResumeCommandBuilder.buildCommand(agentKind:sessionID:)` (строгий allowlist символов + POSIX-квотирование).
  - Если сохранённый `workingDirectoryPath` или `worktreePath` удалён с диска, восстановление безопасно откатывается в `workspaceRoot` (`.local`) с понятным предупреждением на карточке вкладки.

## Risks / Trade-offs

- **[Устаревшая привязка `sessionID` при 2+ терминалах одного агента в одной папке без хуков]** → При сканировании дочерних процессов сначала пытаемся сопоставить по `argv` и `tty`, затем раздаём самые свежие уникальные записи из стора без дублей (каждой вкладке — свой UUID), а на карточке восстановления показываем название/превью сессии, чтобы пользователь видел, какую именно сессию продолжает (и мог открыть чистый shell или выбрать другую из «Возможных сессий»).
- **[Чтение WAL-базы через `?immutable=1` при живом `-wal` без `-shm`]** → `?immutable=1` используется только как fallback, когда обычный `SQLITE_OPEN_READONLY` реально вернул ошибку; если `-shm` присутствует, читаются все актуальные WAL-фреймы.
- **[Рост сложности `RightStagePanelViewController` из-за вкладок]** → Логика управления списком вкладок (добавление, дедупликация, закрытие, выбор соседа) выделяется в чистую тестируемую модель `StageTabStripState` в `HammertimeCore` (unit-тесты в `HammertimeCoreTests`), а `RightStagePanelViewController` только рендерит её.
- **[Непрерывное сохранение `cwd` и метаданных терминалов на диск]** → Запись идёт через существующий debounced `scheduleProjectSave()` и проверку `hasSameLayout(as:)` (и только при фактическом изменении метаданных), поэтому лишних записей на SSD нет.
