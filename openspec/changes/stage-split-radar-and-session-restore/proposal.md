# Proposal

## Why

В реальной ежедневной работе с несколькими параллельными CLI-агентами («молотилками») накопился ряд критичных проблем в Stage, Split-режиме, радаре сессий и сохранении состояния: пустые сплит-панели и открытые вкладки в Right Stage невозможно закрыть; перетаскивание вкладки `Files` в Right Stage не работает; в режиме side-by-side (`Split`) неактивный ранее терминал отображается пустым, а в левом сайдбаре не видно, какие терминалы сейчас открыты рядом; подсекция «возможные сессии» в сайдбаре пропадает из-за ошибки чтения SQLite WAL без `-shm` и отсортирована не по последнему использованию; а при закрытии/перезапуске Hammertime все живые терминалы и агентские сессии теряются и их приходится поднимать вручную.

## What Changes

1. **Закрываемые вкладки в Right Stage и закрытие сплит-панелей в основной области**
   - В `RightStagePanelViewController` появляется полноценная горизонтально прокручиваемая полоса вкладок (`Diff/Source`, `Files`, `Preview`) с индивидуальной кнопкой `×` на каждой вкладке, контекстным меню (`Открыть в основном окне`, `Закрыть`, `Закрыть остальные`, `Закрыть все`) и кнопкой `+` для добавления нового источника, при сохранении кнопки скрытия всей панели Stage (`×` / `⌘E`).
   - В `MainPaneNode` / `WorkspaceContext` добавляется операция `closeGroup(id:)`, а в заголовке каждой сплит-панели `MainTabGroupViewController` (при `allTabGroups.count > 1`) появляется кнопка закрытия панели `×`; `⌘W` на пустой сплит-панели также закрывает её; `MainEmptyStateView` обрезает и адаптирует кнопки для узких колонок без наезда на соседнюю панель.
2. **Поддержка вкладки `Files` в Right Stage (drag-and-drop, контекстное меню, пикер)**
   - Перетаскивание вкладки `Files` (`.projectTree`) в Right Stage или на кнопку `Stage` в тулбаре, пункт `Open in Right Stage` в контекстном меню вкладки и пункт `Дерево файлов (Files)` в меню `+` Stage открывают живой `ProjectTreeViewController` как отдельную вкладку внутри Stage с полной синхронизацией воркспейса, Git-статусов и действий.
3. **Исправление отображения и индикации режима Side-by-Side (`Split`) и `Swarm`**
   - Исправляется репарентинг заимствованных терминалов в `TerminalStageDeckViewController` / `MainAreaViewController.borrowTerminalView` (принудительный сброс `isHidden = false` и корректный выбор пары слотов, даже если активна не-терминальная вкладка или кликнут уже открытый слот).
   - В `HammertimeCore` вводится единый источник правды `AppWorkspaceState.visibleStageTerminalSlots()` для сопоставления терминалов со слотами (`Split`: `Слева` / `Справа`, `Swarm`: `1`–`4`, мульти-сплит в режиме `Terminal`: `Панель 1` / `2`).
   - В левом сайдбаре (`WorkspacePodTerminalRowView`) каждый открытый на экране терминал получает наглядный бейдж слота (`Слева` / `Справа` / `1`–`4` / `Открыт`) и различимую подсветку активного фокуса; одновременно исправляется наложение длинного имени ветки на hover-иконки (`+`, `🤖`) в заголовке карточки воркспейса (`WorkspacePodCardView`).
4. **Надёжность, сворачивание и сортировка «Возможных сессий» (Live CLI Session Radar)**
   - Чтение SQLite-БД `agy` (`conversation_summaries.db`) получает автоматический read-only fallback на URI `?mode=ro&immutable=1` при `SQLITE_CANTOPEN (14)` на WAL-базе без активного `-shm`, а также фильтрацию внутренних субагентов (`nesting_depth > 0`).
   - Сканер `codex` рекурсивно обходит дерево `~/.codex/sessions/` по реальному `mtime` (не теряя сессии, созданные ранее и продолженные сегодня), а окно актуальности расширяется с 24 часов до 7 дней с форматированием возраста в днях.
   - Устраняется вечная блокировка `isRadarScanning` при отмене `radarScanTask` (переход на поколение `radarScanGeneration`) и добавляется мгновенное обновление радара при смене проекта или открытии воркспейса.
   - Внешние и недавние сессии сортируются строго **по времени последнего использования** (`lastActivityAt` по убыванию, с учётом `max(last_modified_time, last_user_input_time)` для `agy`, `mtime` для `codex`/`claude` и `now` для активных живых процессов).
   - В карточке воркспейса подсекция переименовывается в «Возможные сессии (N)» и становится сворачиваемой/разворачиваемой по клику с сохранением состояния в `UserDefaults` (при этом кнопка `+ Терминал` остаётся доступной, если открытых терминалов нет).
   - В заголовке **Live CLI Session Radar HUD** (рядом с `Обновить`) и в остальных плавающих HUD-панелях (`QuickOpen`, `FindInFiles`, `CommandPalette`) появляется явная кнопка закрытия `×` (tooltip «Закрыть (Esc)»), а закрытие по `Esc` и `⌘W` гарантированно срабатывает при фокусе на любом элементе внутри HUD (таблица, фильтр, кнопка, поле поиска).
   - Уточняется сопоставление путей для домашней папки (`~`): воркспейс, указывающий на сам домашний каталог пользователя, матчит только точное совпадение `cwd == ~` и не забирает в себя сторонние репозитории (`~/tinode`, `~/pet_projects/...`).
5. **Восстановление терминалов и агентских сессий («молотилок») после закрытия Hammertime**
   - `SavedTabItem` и `HammertimeProject` начинают сохранять открытые терминальные вкладки (включая `manualTitle`, актуальный `cwd`, `isolationMode` с worktree-метаданными, определённый `agentKind`, `resumeSessionID`, краткий контекст и `stageLayoutMode` / `secondarySplitTerminalID`) с периодическим фоновым обновлением (защита от крашей/ребутов) и финальным flush при закрытии.
   - При перезапуске Hammertime автоматически восстанавливает структуру терминальных вкладок, имена, worktree и режим `Split`/`Swarm`. Для агентских сессий поддерживается два режима восстановления (настраивается в `Settings → General`): по умолчанию — **восстановление в 1 клик** (карточка `▶ Продолжить сессию` / `>_ Просто shell` внутри вкладки + общая кнопка `▶ Восстановить все (N)` без сжигания ресурсов в фоне), и опциональный режим **автоматического продолжения** (`autoResumeSessionsOnLaunch`) для мгновенного запуска `resume` при старте.

## Capabilities

### New Capabilities
- `stage-and-split-ux`: Закрываемые вкладки в Right Stage (включая дерево файлов `Files`), закрытие пустых и заполненных сплит-панелей в основной области, корректный рендер неактивных терминалов в `Split`/`Swarm`, явная индикация открытых слотов в левом сайдбаре и защита заголовка карточки воркспейса от наложения элементов.
- `session-restore`: Сохранение открытых терминалов, их кастомных имён, `cwd`, worktree-изоляции, раскладки `Split`/`Swarm` и привязки к сессиям CLI-агентов (`agy`, `codex`, `claude`, `opencode`) между перезапусками и аварийными завершениями Hammertime, с простым восстановлением в один клик или опциональным автозапуском.

### Modified Capabilities
- `live-cli-session-radar`: Добавляются требования к отказоустойчивому чтению SQLite WAL без `-shm`, рекурсивному сканированию сессий Codex по `mtime` за 7 дней, фильтрации субагентов, сортировке по времени последнего использования (а не создания) и сворачиваемой секции «Возможные сессии» в карточке воркспейса.

## Impact

- **HammertimeCore**: `AppWorkspaceState.swift` (`closeGroup`, `visibleStageTerminalSlots`, `lastInteractedAt`, `TerminalRestoreDescriptor`), `ProjectStore.swift` (обратно совместимое расширение `SavedTabItem.Kind.terminal` и раскладки `stageLayoutMode`/`secondarySplitTerminalID`), `HammertimeConfig.swift` / `HammertimeConfigWriter.swift` (`session_restore_mode`), `AgentSessionStoreScanner.swift`, `SessionRadarEngine.swift`, `SessionRadarModels.swift`, `MacOSProcessScanner.swift`.
- **HammertimeApp**: `RightStagePanelViewController.swift`, `StageDragAndDrop.swift`, `MainAreaViewController.swift`, `TerminalTabContentView.swift`, `TerminalStageDeckViewController.swift`, `WorkspacePodCardView.swift`, `WorkspacePodTerminalRowView.swift`, `WorkspacePodsListViewController.swift`, `SessionRadarHUDController.swift`, `QuickOpenPanelController.swift`, `FindInFilesPanelController.swift`, `CommandPalettePanelController.swift`, `SettingsWindowController.swift`, `AppMain.swift`.
- **Tests & Docs**: расширение `HammertimeCoreTests`, `SessionRadarTests`, `ProjectStoreTests`, плюс обновление `Sources/HammertimeCore/AGENTS.md` и `Sources/HammertimeApp/AGENTS.md`.
- **Обратная совместимость**: все новые поля в `HammertimeProject` / `SavedTabItem` / `HammertimeConfig` декодируются с дефолтными значениями, старые сохранённые проекты и конфиги открываются без миграции и потерь.
