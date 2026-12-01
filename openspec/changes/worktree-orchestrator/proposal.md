# Proposal

## Why

При параллельном запуске нескольких CLI-агентов (Claude Code, Codex, Antigravity) в одном репозитории они неизбежно мешают друг другу в общем рабочем каталоге: перетирают файлы, путают индекс Git и ломают сборку. При этом не каждой быстрой задаче нужен отдельный `git worktree` — иногда разработчик осознанно хочет быстрый локальный запуск без дублирования `.build` / `node_modules`. Нужен прозрачный оркестратор изоляции **Worktree vs Local**: явный выбор режима при запуске агента, визуальное отличие `WT` и `Local` по всему интерфейсу, вынос локальной задачи в worktree в 1 клик, безопасный `Squash & Merge` с очисткой worktree и живая привязка активных worktree-сессий прямо к графу `Git Log Tree`.

## What Changes

- **Ядро управления Git Worktrees в `HammertimeCore` (`GitWorktreeService` + `GitWorktreeModels`)**:
  - Парсинг `git worktree list --porcelain` и управление изолированными worktree под управляемым каталогом `~/.hammertime/wt/<repo-slug>/<branch-slug>` с жёсткой проверкой containment и валидацией имён веток.
  - Безопасное создание worktree (`git worktree add -b <branch> <path> <baseRef>`), удаление (`git worktree remove`) и очистка осиротевших ссылок (`git worktree prune`).
  - Операция промоушна локальных правок в worktree (`promoteLocalToWorktree`): атомарный перенос незакоммиченных (включая untracked) изменений из основного чекаута в новый worktree с возвратом основного каталога в чистое состояние и откатом при ошибке.
  - Операция завершения worktree (`squashAndMergeWorktree`): проверка чистоты целевой ветки, `git merge --squash <branch>`, коммит с сообщением пользователя и последующее удаление worktree/ветки только после успешного коммита.
- **Модель изоляции терминальных сессий (`TerminalIsolationMode`)**:
  - Расширение `TerminalSession` и `ProjectStore` полями режима изоляции (`.local` vs `.worktree(WorktreeSessionMetadata)` с `worktreePath`, `branch`, `baseBranch`, `mainRepoURL`) с обратной совместимостью старых проектов (по умолчанию `.local`).
  - Автоматическое определение конфликта параллельных локальных сессий в одном репозитории.
- **UI оркестратора Worktree vs Local в `HammertimeApp` (`Sources/HammertimeApp/Worktrees/`)**:
  - Диалог запуска **`+ Agent`** (`AgentSpawnSheetController`): выбор агента (`Claude`, `Codex`, `Antigravity`, `zsh` + плагинные/кастомные), выбор репозитория/воркспейса, две наглядные карточки режима (`В Git Worktree` vs `Без worktree · Local` на базе `HTIsolationChipView`), поля `Smart Title` и `Branch`, живой предпросмотр выполняемой команды и предупреждение о риске конфликта файлов, если в этом же репозитории уже работает другая локальная сессия.
  - Сквозные бейджи `HTIsolationChipView` (`WT` сплошной акцентный vs `Local` пунктирный нейтральный) в карточках-контейнерах сайдбара, баннере/шапке терминала, `Split` / `Swarm` и нижней полосе статуса.
  - Фильтр **`Все / WT / Local`** в шапке объединённой секции Workspaces (монтируется в слот `headerFilterAccessoryView` из `unified-sidebar-and-islands-shell`).
  - Кнопка **`→ В Worktree`** в шапке локальной терминальной сессии (промоушн в 1 клик с переключением/открытием терминала в новом worktree) и кнопка **`Squash & Merge`** для готовой worktree-сессии.
- **Живая интеграция с `Git Log Tree`**:
  - Передача активных worktree-сессий в `GitLogDockViewController` через слот `GitLogOverlayNode` (виртуальные WIP-узлы над базовыми коммитами и индикаторы живых агентов на ветках графа).
  - Быстрые фильтры `Worktrees` и `Без WT` в строке фильтров `Git Log Tree`.
  - Пункты **`+ Agent (WT)...`** и **`+ Agent (Local)...`** в контекстном меню коммита и панели веток `Git Log Tree` (открывают `AgentSpawnSheetController` с предзаполненным `baseRef`).
- **Вне скоупа**:
  - Автоматическая синхронизация или копирование кэшей `.build`/`node_modules` в новые worktree (покрывается пользовательскими хуками или отдельным будущим расширением).
  - Правая выезжающая панель `Stage` и `WKWebView` браузер (`right-stage-panel`).

## Capabilities

### New Capabilities
- `worktree-orchestrator`: Изоляция агентских сессий в режиме Worktree (`WT`) против основного чекаута (`Local`), диалог запуска `+ Agent` с защитой от конфликтов, вынос локальной сессии в worktree в 1 клик, `Squash & Merge` с автоочисткой worktree и живая связка worktree/агентов с графом `Git Log Tree`.

### Modified Capabilities
<!-- Расширяет существующие слоты (`HTIsolationChipView`, `headerFilterAccessoryView`, `GitLogOverlayNode`), не изменяя принятые требования `app-identity-and-cli` и `islands-design-system`. -->

## Impact

- **`Sources/HammertimeCore/Git/`**: новые файлы `GitWorktreeModels.swift`, `GitWorktreeService.swift`.
- **`Sources/HammertimeCore/Workspace/`**: расширение `TerminalSession` (`isolationMode`), `ProjectStore` (сохранение/миграция `isolationMode`), хелпер обнаружения параллельных локальных сессий в `AppWorkspaceState.swift`.
- **`Sources/HammertimeApp/Worktrees/`**: новые файлы `AgentSpawnSheetController.swift`, `WorktreeMergeSheetController.swift`, `WorktreeOverlayBridge.swift`.
- **Интеграция в `Sources/HammertimeApp/`**: подключение `HTIsolationChipView` и фильтра `Все / WT / Local` в `WorkspacePodsListViewController` / `WorkspacePodTerminalRowView`, кнопка `→ В Worktree` в шапке терминала (`MainAreaViewController` / `TerminalStageDeckViewController`), подключение `WorktreeOverlayBridge` и пунктов `+ Agent (WT)` / `+ Agent (Local)` в `GitLogDockViewController` / `GitLogTableViewController`, проброс команд через `AppMain.swift`.
- **`Tests/HammertimeCoreTests/`**: новые юнит- и интеграционные тесты `GitWorktreeServiceTests.swift` (на временных Git-репозиториях: `add`, `list --porcelain`, `promote`, `squash & merge`, `remove`, откат при сбое, валидация путей/имён).
- **Документация и контракты**: обновление `Sources/HammertimeCore/AGENTS.md`, `Sources/HammertimeApp/AGENTS.md`, `docs/ARCHITECTURE.md`.
