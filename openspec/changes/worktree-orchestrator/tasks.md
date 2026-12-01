# Tasks

## 1. Ядро управления Git Worktrees и модель изоляции (`HammertimeCore`)

- [x] 1.1 Создать `Sources/HammertimeCore/Git/GitWorktreeModels.swift` (`GitWorktreeEntry`, `WorktreeSessionMetadata`, `TerminalIsolationMode`, `WorktreePromotionResult`, `WorktreeSquashResult`) и расширить `TerminalSession`, `AppWorkspaceState` (детекция конфликта параллельных локальных сессий `conflictingLocalSessions(in:)`) и `ProjectStore` (сохранение `isolationMode` с откатом на `.local` для старых проектов), проверив `swift test --filter ProjectStoreTests`.
- [x] 1.2 Создать `Sources/HammertimeCore/Git/GitWorktreeService.swift` (парсер `git worktree list --porcelain`, валидация имён веток и containment путей внутри `~/.hammertime/wt/<repo-slug>/<branch-slug>`, `createWorktree`, `removeWorktree`, `pruneWorktrees`, атомарный `promoteLocalToWorktree` с откатом при сбое и безопасный `squashAndMergeWorktree` с защитой от грязного базового чекаута и merge-конфликтов), покрыть интеграционными тестами в `Tests/HammertimeCoreTests/GitWorktreeServiceTests.swift` и обновить `Sources/HammertimeCore/AGENTS.md` (проверить `swift test --filter GitWorktreeServiceTests`).

## 2. Диалог запуска `+ Agent` и сквозная индикация `WT / Local` (`HammertimeApp/Worktrees`)

- [x] 2.1 Создать `Sources/HammertimeApp/Worktrees/AgentSpawnSheetController.swift` (выбор агента и репозитория, карточки `В Git Worktree` vs `Без worktree · Local` на `HTIsolationChipView`, предупреждение о конфликте параллельной локальной сессии, авто-slug ветки `wt/<slug>`, живой предпросмотр команды запуска, проброс `HAMMERTIME_WORKTREE_PATH` и `HAMMERTIME_ISOLATION`) и подключить его к кнопке `+ Agent` в `ToolRailView`, карточках воркспейсов и Command Palette, проверив `swift build`.
- [x] 2.2 Подключить `HTIsolationChipView` (`WT` / `Local`) в слот `isolationAccessorySlot` карточек `WorkspacePodTerminalRowView`, в шапку терминала (`MainAreaViewController` / `TerminalStageDeckViewController`) и нижнюю полосу статуса, а также смонтировать фильтр `Все / WT / Local` в `headerFilterAccessoryView` `WorkspacePodsListViewController`, проверив `swift build`.

## 3. Промоушн в Worktree, Squash & Merge и связка с Git Log Tree (`HammertimeApp/Worktrees`)

- [x] 3.1 Добавить кнопку `→ В Worktree` в шапку локальной терминальной сессии (промоушн через `GitWorktreeService.promoteLocalToWorktree`, переключение на новую worktree-сессию и откат без потерь при сбое) и создать `Sources/HammertimeApp/Worktrees/WorktreeMergeSheetController.swift` для безопасного `Squash & Merge` с очисткой worktree, проверив `swift build`.
- [x] 3.2 Создать `Sources/HammertimeApp/Worktrees/WorktreeOverlayBridge.swift` и подключить его к `GitLogDockViewController` / `GitLogTableViewController` (виртуальные WIP-узлы worktree, точки статуса живых агентов на ветках графа, переход в терминал по клику, фильтры `Worktrees` / `Без WT`, контекстные действия `+ Agent (WT)...` и `+ Agent (Local)...` от коммита/ветки), обновив `Sources/HammertimeApp/AGENTS.md` и `docs/ARCHITECTURE.md`; проверить `swift build`.

## 4. Сквозная верификация

- [x] 4.1 Прогнать `swift build` (0 ошибок, 0 предупреждений) и `swift test` (включая все интеграционные тесты `GitWorktreeServiceTests`).
- [x] 4.2 Собрать dev-бандл `./Scripts/build-app.sh --debug --dev --no-install` и проверить на тестовом Git-репозитории создание worktree-сессии, предупреждение при втором локальном запуске, промоушн `→ В Worktree`, `Squash & Merge` и отображение WIP/агента в `Git Log Tree`.

## Workflow follow-up

- После реализации и верификации выполнить `/openspec-verify-change worktree-orchestrator` и заархивировать change с синхронизацией спецификации.
- Перейти к реализации следующего change `right-stage-panel`.
