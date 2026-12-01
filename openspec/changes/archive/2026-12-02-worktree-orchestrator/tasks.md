# Tasks

## 1. Ядро управления Git Worktrees и модель изоляции (`HammertimeCore`)

- [x] 1.1 Создать `Sources/HammertimeCore/Git/GitWorktreeModels.swift` (`GitWorktreeEntry`, `WorktreeSessionMetadata`, `TerminalIsolationMode`, `WorktreePromotionResult`, `WorktreeSquashResult`) и расширить `TerminalSession`, `AppWorkspaceState` (детекция конфликта параллельных локальных сессий `conflictingLocalSessions(in:)`) и `ProjectStore` (сохранение `isolationMode` с откатом на `.local` для старых проектов), проверив `swift test --filter ProjectStoreTests`.
- [x] 1.2 Создать `Sources/HammertimeCore/Git/GitWorktreeService.swift` (парсер `git worktree list --porcelain`, резолв корня репозитория от `cwd` терминала, валидация имён веток и путей, repo-local `<repo>/.worktrees/<branch-slug>` + редактируемый `targetPath` с идемпотентной записью в `<git-common-dir>/info/exclude` без правки `.gitignore` и обратной совместимостью с `~/.hammertime/wt/`, `createWorktree`, `removeWorktree`, `pruneWorktrees`, атомарный `promoteLocalToWorktree` с откатом при сбое и безопасный `squashAndMergeWorktree` с защитой от грязного базового чекаута и merge-конфликтов), покрыть интеграционными тестами в `Tests/HammertimeCoreTests/GitWorktreeServiceTests.swift` и обновить `Sources/HammertimeCore/AGENTS.md` (проверить `swift test --filter GitWorktreeServiceTests`).

## 2. Диалог создания Worktree и сквозная индикация `WT / Local` (`HammertimeApp/Worktrees`)

- [x] 2.1 Подключить `New Worktree…` в `ToolRailView`, карточках воркспейсов (`WorkspacePodCardView`) и Git Log через `WorktreePromptSheetController`, пробросить переменные окружения `HAMMERTIME_WORKTREE_PATH` и `HAMMERTIME_ISOLATION` при запуске терминалов, проверив `swift build`.
- [x] 2.2 Подключить `HTIsolationChipView` (`WT` / `Local`) в слот `isolationAccessorySlot` карточек `WorkspacePodTerminalRowView` и в шапку терминала (`TerminalTabContentView` / `TerminalStageDeckViewController`), а также смонтировать фильтр `Все / WT / Local` в `headerFilterAccessoryView` `WorkspacePodsListViewController`, проверив `swift build`.

## 3. Промоушн в Worktree, Squash & Merge и связка с Git Log Tree (`HammertimeApp/Worktrees`)

- [x] 3.1 Добавить кнопку `→ В Worktree` справа вверху шапки локальной терминальной сессии (`TerminalTabContentView` с `isolationActionsStack`), создать `Sources/HammertimeApp/Worktrees/WorktreePromptSheetController.swift` (два редактируемых поля — ветка и папка worktree, предзаполняемая как `<repo>/.worktrees/<branch-slug>` от живой рабочей папки текущего терминала из `MainAreaViewController.activeWorkingDirectory(forTab:)`, с кнопкой `Обзор…` и подсказкой про `.git/info/exclude`), подключить его к `promoteTerminalToWorktree` и `promptNewWorktreeTerminal` в `AppMain.swift` и создать `Sources/HammertimeApp/Worktrees/WorktreeMergeSheetController.swift` для безопасного `Squash & Merge` с очисткой worktree, проверив `swift build`.
- [x] 3.2 Создать `Sources/HammertimeApp/Worktrees/WorktreeOverlayBridge.swift` и подключить его к `GitLogDockViewController` / `GitLogTableViewController` / `GitLogBranchesViewController` (виртуальные WIP-узлы worktree, точки статуса живых агентов на ветках графа, переход в терминал по клику, фильтры `Worktrees Only (WT)` / `Local Only (Без WT)`, контекстные действия `New Worktree from Commit…` и `New Worktree from Branch…`), обновив `Sources/HammertimeApp/AGENTS.md` и `docs/ARCHITECTURE.md`; проверить `swift build`.

## 4. Сквозная верификация

- [x] 4.1 Прогнать `swift build` (0 ошибок, 0 предупреждений) и `swift test` (включая все интеграционные тесты `GitWorktreeServiceTests`).

## Workflow follow-up

- После реализации и верификации выполнить `/openspec-verify-change worktree-orchestrator` и заархивировать change с синхронизацией спецификации.
- Перейти к реализации следующего change `right-stage-panel`.
