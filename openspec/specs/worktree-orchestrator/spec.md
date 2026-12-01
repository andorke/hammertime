# worktree-orchestrator Specification

## Purpose

Определяет оркестратор изоляции **Worktree vs Local** для терминальных сессий в Hammertime: управление изолированными `git worktree` (по умолчанию в `<repo>/.worktrees/<branch-slug>` с автоматическим `.git/info/exclude`), диалог создания и переноса в worktree с предзаполненной папкой текущего терминала, сквозную визуальную индикацию и фильтрацию `WT` vs `Local`, безопасный `Squash & Merge` с очисткой worktree и отображение активных worktree-сессий прямо в `Git Log Tree`.

## Requirements

### Requirement: Git Worktree Lifecycle and Safe Path Containment

Система SHALL управлять жизненным циклом изолированных `git worktree` (чтение списка, создание, удаление, очистка устаревших записей) вне главного потока со строгой валидацией имён веток и проверкой расположения каталогов worktree.

#### Scenario: Listing active worktrees parses porcelain output accurately
- **WHEN** система запрашивает список worktree для Git-репозитория
- **THEN** парсер `git worktree list --porcelain` возвращает основной чекаут и все привязанные worktree с их стандартизированными путями, текущим `HEAD`, именем ветки и признаками detached/prunable/locked

#### Scenario: Creating an isolated worktree enforces naming, safe paths, and local git exclude
- **WHEN** пользователь создаёт новую worktree-сессию для репозитория `<repo>` (определённого по рабочей папке активного терминала) с веткой `<branch>` и целевым путём `<path>` (по умолчанию `<repo>/.worktrees/<branch-slug>` или отредактированный пользователем путь) от базовой ревизии `<baseRef>`
- **THEN** система валидирует имя ветки (отклоняя пустые, содержащие `..`, пробелы, управляющие символы или ведущий `-`), проверяет безопасность пути `<path>` (отклоняя `/`, `$HOME`, сам корень репозитория и его предков, а также пути внутри `.git`), для пути внутри репозитория идемпотентно дописывает правило (`/.worktrees/` или точный `/<relPath>/`) в `<git-common-dir>/info/exclude` без правки `.gitignore` до создания папок и создаёт worktree командой `git worktree add -b <branch> <path> <baseRef>` (сохраняя обратную совместимость для явного создания в управляемом корне `~/.hammertime/wt/<repo-slug>/<branch-slug>`)

#### Scenario: Removing a worktree cleans up directory and prunes stale metadata
- **WHEN** worktree удаляется после мержа или по явному действию пользователя
- **THEN** система допускает удаление только для управляемых (`~/.hammertime/wt/`), repo-local (`<repo>/.worktrees/`) или зарегистрированных в `git worktree list` linked worktree (отклоняя основной чекаут и чужие каталоги), проверяет наличие незакоммиченных изменений (запрашивая подтверждение при необходимости), выполняет `git worktree remove` и очищает метаданные, не затрагивая основной чекаут и соседние worktree

### Requirement: Worktree Creation Dialog, Isolation Badges, and Session Filter

Система SHALL предоставлять диалог создания и переноса в worktree с предзаполненной папкой текущего терминала, сквозные визуальные бейджи `WT` / `Local` и фильтр сессий в сайдбаре, а также экспортировать `HAMMERTIME_ISOLATION` и `HAMMERTIME_WORKTREE_PATH` в окружение терминала.

#### Scenario: Worktree creation dialog pre-fills branch and terminal repository path with live slug sync
- **WHEN** пользователь открывает создание worktree (`New Worktree…` или `→ В Worktree`) для активной терминальной сессии
- **THEN** система вне главного потока определяет корень Git-репозитория по текущей рабочей папке терминала и открывает диалог с двумя редактируемыми полями (уникальное имя ветки и целевая папка `<repo>/.worktrees/<branch-slug>`); пока пользователь не редактировал путь вручную, изменение ветки обновляет `<branch-slug>` в пути, а кнопка выбора папки позволяет задать другой базовый каталог

#### Scenario: Isolation badges, environment metadata, and session filter distinguish Worktree and Local everywhere
- **WHEN** в проекте запущены одновременно `Worktree` и `Local` сессии
- **THEN** каждая сессия отображает `HTIsolationChipView` (сплошной акцентный `WT` против пунктирного нейтрального `Local`) в карточках сайдбара, шапке терминала и `Split`/`Swarm`, экспортирует `HAMMERTIME_ISOLATION` (и `HAMMERTIME_WORKTREE_PATH` для worktree) в окружение терминала, `AppWorkspaceState` определяет конкурирующие локальные сессии в одном репозитории, а фильтр `Все / WT / Local` в шапке секции Workspaces мгновенно отбирает нужный класс сессий

### Requirement: One-Click Local-to-Worktree Promotion

Система SHALL позволять вынести уже запущенную локальную сессию вместе с незакоммиченными изменениями в новый изолированный worktree в один клик без потери данных пользователя.

#### Scenario: Promoting a dirty local checkout moves uncommitted changes cleanly into new worktree
- **WHEN** пользователь нажимает `→ В Worktree` справа вверху шапки локальной сессии, в основном чекауте которой есть изменённые и/или untracked файлы
- **THEN** система определяет корень Git-репозитория по текущей рабочей папке терминала, открывает диалог с двумя редактируемыми полями (уникальная ветка и целевая папка, предзаполненная как `<repo>/.worktrees/<branch-slug>`), по подтверждению добавляет путь внутри репо в `<git-common-dir>/info/exclude` (не трогая `.gitignore`), создаёт новый изолированный worktree, переносит туда незакоммиченные (включая untracked) изменения, возвращает основной чекаут в чистое состояние, открывает терминал в режиме `.worktree` с новым рабочим каталогом и обновляет бейджи и Git-статус

#### Scenario: Promotion failure rolls back without losing local edits
- **WHEN** во время промоушна в worktree происходит ошибка (например, имя ветки уже существует или каталог занят)
- **THEN** операция отменяется с сохранением всех незакоммиченных изменений пользователя в основном чекауте и выводом понятного предупреждения с причиной сбоя

### Requirement: Squash and Merge Worktree with Cleanup

Система SHALL предоставлять безопасный сценарий завершения worktree-ветки (`Squash & Merge`) в базовую ветку с последующей очисткой worktree только после успешного коммита.

#### Scenario: Squash and Merge commits squashed changes and removes worktree on success
- **WHEN** пользователь запускает `Squash & Merge` для worktree-сессии и подтверждает сообщение итогового коммита при чистом основном чекауте
- **THEN** система выполняет `git merge --squash <wt-branch>` в целевую ветку, создаёт итоговый коммит и только после успешного коммита удаляет worktree (и опционально слитую ветку), обновляя `Git Log Tree` и статус сессии

#### Scenario: Dirty base checkout or merge conflict halts safely without deleting worktree
- **WHEN** основной чекаут содержит незакоммиченные изменения или `git merge --squash` завершается конфликтом
- **THEN** система не удаляет worktree и ветку, сохраняет все правки нетронутыми и информирует пользователя о причине остановки и шагах разрешения

### Requirement: Live Worktree and Agent Integration in Git Log Tree

Система SHALL связывать активные worktree-сессии и их AI-агентов с графом `Git Log Tree` и позволять создавать новые worktree непосредственно от любого коммита или ветки.

#### Scenario: Active worktree sessions render WIP nodes and agent badges in Git Log Tree
- **WHEN** открыт `Git Log Tree` для репозитория, в котором работают изолированные worktree-сессии
- **THEN** на соответствующих ветках графа отображаются метки `WT`, виртуальные WIP-узлы для worktree с незакоммиченными изменениями и точки статуса живого агента, а клик по WIP/worktree-узлу позволяет перейти к связанному терминалу; фильтры `Worktrees Only (WT)` и `Local Only (Без WT)` корректно отбирают коммиты

#### Scenario: Creating a worktree from a commit or branch in Git Log Tree
- **WHEN** пользователь выбирает `New Worktree from Commit…` или `New Worktree from Branch…` в контекстном меню коммита или ветки в `Git Log Tree`
- **THEN** открывается диалог создания worktree с предзаполненным именем ветки, целевой папкой репозитория и базовой ревизией (`baseRef`) выбранного коммита или ветки
