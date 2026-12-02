# Tasks

## 1. Модели умных заголовков, состояния карточек и миграции (`HammertimeCore`)

- [x] 1.1 Добавить `manualTitle: String?` в `TerminalSession` (`Sources/HammertimeCore/Workspace/WorkspaceState.swift`), `MainStageLayoutMode` (`.terminal`, `.split`, `.swarm`) и `collapsedWorkspaceIDs: Set<UUID>` в `AppWorkspaceState.swift`, а также мягкую миграцию `SidebarSection.terminals` -> `.workspaces` и сохранение `manualTitle` / `collapsedWorkspaceIDs` в `ProjectStore.swift`; проверить юнит-тестами обратной совместимости в `Tests/HammertimeCoreTests/ProjectStoreTests.swift` (`swift test --filter ProjectStoreTests`).
- [x] 1.2 Создать `Sources/HammertimeCore/Workspace/TerminalSmartTitleResolver.swift` (каскад `manualTitle` → `currentTask` → `branchName` → `foregroundProcess`/`title`, живой тикер и приоритетная агрегация статусов воркспейса для чипов свёрнутой карточки), покрыть тестами в `Tests/HammertimeCoreTests/TerminalSmartTitleTests.swift` и обновить `Sources/HammertimeCore/AGENTS.md` (проверить `swift test --filter TerminalSmartTitleTests`).

## 2. Карточки-контейнеры (Workspace Pods) и упрощение ToolRail (`HammertimeApp/Sidebar`)

- [x] 2.1 Создать `Sources/HammertimeApp/Sidebar/WorkspacePodCardView.swift` и `WorkspacePodTerminalRowView.swift` (скруглённая карточка-остров с заголовком папки, веткой, ховер-кнопками `+` и запуска агента, кликабельными чипами статуса в свёрнутом виде `! N` / `? N` / `● N`, 3-слойной строкой терминала с `HTStatusDotView`, раскрываемыми сабагентами, контекстным `Rename Session...`, ховер-кнопкой `Split`, пустым состоянием `+ Терминал` и слотом под `HTIsolationChipView`), проверив компиляцию `swift build`.
- [x] 2.2 Создать `Sources/HammertimeApp/Sidebar/WorkspacePodsListViewController.swift` (diffing обновлений карточек по `workspace.id`, сохранение скролла и hover, слот `headerFilterAccessoryView`, авто-раскрытие карточки при прыжке к приоритетному терминалу) и подключить в `LeftSidebarViewController.swift`, удалив дублирующую секцию `Terminals`, и упростить `ToolRailView.swift` до единой кнопки `Workspaces` (с бейджем внимания при скрытом сайдбаре) и `Git`; проверить `swift build`.

## 3. Островная оболочка 90/8/2, верхний тулбар и режимы сцены (`HammertimeApp/Shell`)

- [x] 3.1 Создать `Sources/HammertimeApp/Shell/MainShellToolbarView.swift` (интеграция в titlebar с traffic lights, бренд Hammertime + имя проекта, `HTSegmentedPillView` для `Terminal` | `Split` | `Swarm`, глобальный маяк `HTActionButton(.attention)` `N Input · ⌘J`, кнопки `Git Log` и `Command Palette`, точка расширения для кнопки `Stage`) с `HTThemeRefreshable`; проверить `swift build`.
- [x] 3.2 Создать `Sources/HammertimeApp/Shell/TerminalStageDeckViewController.swift` (раскладки `Split` 1×2 и `Swarm` 2×2 с безопасным reparenting живых `TerminalTabContentView` без перезапуска PTY, шапками слотов с `HTStatusDotView` и возвратом в `Terminal`), подключить его, `MainShellToolbarView` и островные обёртки `HTIslandView` поверх `HTColors.canvasFrame` в `AppMain.swift` и `MainAreaViewController.swift`, связать `Cmd+J` с маяком и раскрытием свёрнутых карточек; проверить `swift build`.
- [x] 3.3 Обновить `Sources/HammertimeApp/KeymapsWindowController.swift`, `Sources/HammertimeApp/AGENTS.md` и `docs/ARCHITECTURE.md` под объединённый сайдбар и режимы сцены, проверив `swift build` без предупреждений.

## 4. Сквозная верификация

- [x] 4.1 Прогнать `swift build` (0 ошибок, 0 предупреждений) и `swift test` (все тесты, включая `TerminalSmartTitleTests` и миграцию `ProjectStoreTests`, зелёные).
- [x] 4.2 Собрать dev-бандл `./Scripts/build-app.sh --debug --dev --no-install` и проверить переключение тем (`islands-dark`, `islands-light`, `hammer-forge`, `system`), сворачивание/чипы карточек и переход `Terminal ↔ Split ↔ Swarm` без перезапуска PTY.

## Workflow follow-up

- После реализации и верификации выполнить `/openspec-verify-change unified-sidebar-and-islands-shell` и заархивировать change с синхронизацией спецификации.
- Перейти к реализации следующего change `worktree-orchestrator`.
