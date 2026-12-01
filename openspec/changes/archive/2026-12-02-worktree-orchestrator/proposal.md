# Proposal

## Why

При параллельном запуске нескольких CLI-агентов (Claude Code, Codex, Antigravity) в одном репозитории они неизбежно мешают друг другу в общем рабочем каталоге: перетирают файлы, путают индекс Git и ломают сборку. При этом не каждой быстрой задаче нужен отдельный `git worktree` — иногда разработчик осознанно хочет быстрый локальный запуск без дублирования `.build` / `node_modules`. Нужен прозрачный оркестратор изоляции **Worktree vs Local**: создание и вынос локальной сессии в worktree с предзаполненной папкой текущего терминала, визуальное отличие `WT` и `Local` по всему интерфейсу, безопасный `Squash & Merge` с очисткой worktree и живая привязка активных worktree-сессий прямо к графу `Git Log Tree`.

## What Changes

- **Ядро управления Git Worktrees в `HammertimeCore` (`GitWorktreeService` + `GitWorktreeModels`)**:
  - Парсинг `git worktree list --porcelain` и управление изолированными worktree: по умолчанию в repo-local каталоге `<repo>/.worktrees/<branch-slug>` (с автоматическим идемпотентным добавлением пути в `<git-common-dir>/info/exclude` без правки `.gitignore`), с поддержкой редактируемого пользовательского пути, определением корня репозитория от `cwd` активного терминала и обратной совместимостью с существующими worktree в `~/.hammertime/wt/<repo-slug>/<branch-slug>`.
  - Валидация имён веток (`git check-ref-format --branch`) и защита целевых путей при создании/удалении/мерже (запрет `/`, `$HOME`, самого корня репо и его предков, `.git` и чужих незарегистрированных каталогов).
  - Безопасное создание worktree (`git worktree add -b <branch> <path> <baseRef>`), удаление (`git worktree remove`) и очистка осиротевших ссылок (`git worktree prune`).
  - Операция промоушна локальных правок в worktree (`promoteLocalToWorktree`): атомарный перенос незакоммиченных (включая untracked) изменений из основного чекаута в новый worktree (с записью `.git/info/exclude` до создания папок внутри репо), возвратом основного каталога в чистое состояние и откатом при ошибке.
  - Операция завершения worktree (`squashAndMergeWorktree`): проверка чистоты целевой ветки, `git merge --squash <branch>`, коммит с сообщением пользователя и последующее удаление worktree/ветки только после успешного коммита.
- **Модель изоляции терминальных сессий (`TerminalIsolationMode`)**:
  - Расширение `TerminalSession` и `ProjectStore` полями режима изоляции (`.local` vs `.worktree(WorktreeSessionMetadata)` с `worktreePath`, `branch`, `baseBranch`, `mainRepoURL`) с обратной совместимостью старых проектов (по умолчанию `.local`).
  - Автоматическое определение конфликта параллельных локальных сессий в одном репозитории.
- **UI оркестратора Worktree vs Local в `HammertimeApp` (`Sources/HammertimeApp/Worktrees/`)**:
  - Диалог создания и переноса в worktree (`WorktreePromptSheetController`) для `→ В Worktree` и `New Worktree…`: два редактируемых поля — уникальное имя ветки и рабочая папка worktree, предзаполненная на основе `cwd` активного терминала (`<repo>/.worktrees/<branch-slug>`, с живой синхронизацией slug, кнопкой `Обзор…` и подсказкой про `.git/info/exclude`).
  - Сквозные бейджи `HTIsolationChipView` (`WT` сплошной акцентный vs `Local` пунктирный нейтральный) в карточках-контейнерах сайдбара, шапке терминала и `Split` / `Swarm`.
  - Фильтр **`Все / WT / Local`** в шапке объединённой секции Workspaces (монтируется в слот `headerFilterAccessoryView` из `unified-sidebar-and-islands-shell`).
  - Кнопка **`→ В Worktree`** справа вверху шапки локальной терминальной сессии (промоушн в worktree с предзаполненной папкой текущего терминала и открытием терминала в новом worktree) и кнопка **`Squash & Merge`** для готовой worktree-сессии.
- **Живая интеграция с `Git Log Tree`**:
  - Передача активных worktree-сессий в `GitLogDockViewController` через слот `GitLogOverlayNode` (виртуальные WIP-узлы над базовыми коммитами и индикаторы живых агентов на ветках графа).
  - Быстрые фильтры `Worktrees Only (WT)` и `Local Only (Без WT)` в строке фильтров `Git Log Tree`.
  - Пункты **`New Worktree from Commit…`** и **`New Worktree from Branch…`** в контекстном меню коммита и панели веток `Git Log Tree` (открывают `WorktreePromptSheetController` с предзаполненным `baseRef`).
- **Вне скоупа**:
  - Отдельный комбинированный диалог запуска агента с карточками `WT`/`Local` (`AgentSpawnSheetController`).
  - Автоматическая синхронизация или копирование кэшей `.build`/`node_modules` в новые worktree (покрывается пользовательскими хуками или отдельным будущим расширением).
  - Правая выезжающая панель `Stage` и `WKWebView` браузер (`right-stage-panel`).

## Capabilities

### New Capabilities
- `worktree-orchestrator`: Изоляция терминальных сессий в режиме Worktree (`WT`) против основного чекаута (`Local`), диалог `WorktreePromptSheetController` с редактируемой папкой текущего терминала и автозаписью в `.git/info/exclude`, вынос локальной сессии в worktree, `Squash & Merge` с автоочисткой worktree и живая связка worktree/агентов с графом `Git Log Tree`.

### Modified Capabilities
<!-- Расширяет существующие слоты (`HTIsolationChipView`, `headerFilterAccessoryView`, `GitLogOverlayNode`), не изменяя принятые требования `app-identity-and-cli` и `islands-design-system`. -->

## Impact

- **`Sources/HammertimeCore/Git/`**: новые файлы `GitWorktreeModels.swift`, `GitWorktreeService.swift`.
- **`Sources/HammertimeCore/Workspace/`**: расширение `TerminalSession` (`isolationMode`), `ProjectStore` (сохранение/миграция `isolationMode`), хелпер обнаружения параллельных локальных сессий в `AppWorkspaceState.swift`.
- **`Sources/HammertimeApp/Worktrees/`**: новые файлы `WorktreePromptSheetController.swift`, `WorktreeMergeSheetController.swift`, `WorktreeOverlayBridge.swift`.
- **Интеграция в `Sources/HammertimeApp/`**: подключение `HTIsolationChipView` и фильтра `Все / WT / Local` в `WorkspacePodsListViewController` / `WorkspacePodTerminalRowView`, кнопка `→ В Worktree` в шапке терминала (`TerminalTabContentView` / `MainAreaViewController` / `TerminalStageDeckViewController`), подключение `WorktreeOverlayBridge` и пунктов `New Worktree from Commit…` / `New Worktree from Branch…` в `GitLogDockViewController` / `GitLogTableViewController` / `GitLogBranchesViewController`, проброс команд через `AppMain.swift`.
- **`Tests/HammertimeCoreTests/`**: новые юнит- и интеграционные тесты `GitWorktreeServiceTests.swift` (на временных Git-репозиториях: `add`, `list --porcelain`, `promote`, `squash & merge`, `remove`, откат при сбое, валидация путей/имён).
- **Документация и контракты**: обновление `Sources/HammertimeCore/AGENTS.md`, `Sources/HammertimeApp/AGENTS.md`, `docs/ARCHITECTURE.md`.
