# Spec Delta

## Purpose

Определяет оркестратор изоляции **Worktree vs Local** для агентских терминальных сессий в Hammertime: управление изолированными `git worktree`, диалог запуска `+ Agent` с явным выбором режима и предупреждением о локальных конфликтах, вынос локальной сессии в worktree в 1 клик, безопасный `Squash & Merge` с очисткой worktree и отображение активных worktree-агентов прямо в `Git Log Tree`.

## ADDED Requirements

### Requirement: Git Worktree Lifecycle and Safe Path Containment

Система SHALL управлять жизненным циклом изолированных `git worktree` (чтение списка, создание, удаление, очистка устаревших записей) вне главного потока со строгой валидацией имён веток и проверкой расположения каталогов worktree.

#### Scenario: Listing active worktrees parses porcelain output accurately
- **WHEN** система запрашивает список worktree для Git-репозитория
- **THEN** парсер `git worktree list --porcelain` возвращает основной чекаут и все привязанные worktree с их стандартизированными путями, текущим `HEAD`, именем ветки и признаками detached/prunable/locked

#### Scenario: Creating an isolated worktree enforces naming and managed directory containment
- **WHEN** пользователь запускает новую сессию в режиме `Worktree` для репозитория `<repo>` с веткой `<branch>` от базовой ревизии `<baseRef>`
- **THEN** система валидирует имя ветки (отклоняя пустые, содержащие `..`, пробелы, управляющие символы или ведущий `-`), формирует путь строго внутри `~/.hammertime/wt/<repo-slug>/<branch-slug>` с проверкой symlink-containment и создаёт worktree командой `git worktree add -b <branch> <path> <baseRef>`

#### Scenario: Removing a worktree cleans up directory and prunes stale metadata
- **WHEN** worktree удаляется после мержа или по явному действию пользователя
- **THEN** система проверяет наличие незакоммиченных изменений (запрашивая подтверждение при необходимости), выполняет `git worktree remove` и очищает метаданные, не затрагивая основной чекаут и соседние worktree

### Requirement: Explicit Worktree vs Local Spawn Dialog and Conflict Guard

Система SHALL предоставлять диалог запуска `+ Agent` с явным выбором между режимами `В Git Worktree` и `Без worktree · Local`, предпросмотром выполняемой команды и предупреждением о конфликте параллельных локальных сессий.

#### Scenario: Spawn dialog previews exact command and defaults safely by agent type
- **WHEN** пользователь открывает диалог `+ Agent` и переключает агента (`Claude`, `Codex`, `Antigravity`, `zsh`), репозиторий, режим изоляции (`Worktree` / `Local`), `Smart Title` и ветку
- **THEN** диалог в реальном времени обновляет путь рабочего каталога и предпросмотр точной команды запуска; для CLI-агентов по умолчанию предлагается `В Git Worktree`, а при выборе `zsh` — `Без worktree · Local`

#### Scenario: Selecting Local mode warns when another local session runs in the same repository
- **WHEN** пользователь выбирает режим `Без worktree · Local` в репозитории, где уже активна другая локальная сессия
- **THEN** диалог отображает явное предупреждение о риске конфликта файлов с указанием конкурирующей сессии и её ветки, позволяя либо переключиться на `В Git Worktree`, либо осознанно продолжить локально

#### Scenario: Isolation badges and session filter distinguish Worktree and Local everywhere
- **WHEN** в проекте запущены одновременно `Worktree` и `Local` сессии
- **THEN** каждая сессия отображает `HTIsolationChipView` (сплошной акцентный `WT` против пунктирного нейтрального `Local`) в карточках сайдбара, шапке терминала, `Split`/`Swarm` и нижней полосе статуса, а фильтр `Все / WT / Local` в шапке секции Workspaces мгновенно отбирает нужный класс сессий

### Requirement: One-Click Local-to-Worktree Promotion

Система SHALL позволять вынести уже запущенную локальную сессию вместе с незакоммиченными изменениями в новый изолированный worktree в один клик без потери данных пользователя.

#### Scenario: Promoting a dirty local checkout moves uncommitted changes cleanly into new worktree
- **WHEN** пользователь нажимает `→ В Worktree` в шапке локальной сессии, в основном чекауте которой есть изменённые и/или untracked файлы
- **THEN** система создаёт новый изолированный worktree на новой ветке, переносит туда незакоммиченные (включая untracked) изменения, возвращает основной чекаут в чистое состояние, переводит сессию в режим `.worktree` с новым рабочим каталогом и обновляет бейджи и Git-статус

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

Система SHALL связывать активные worktree-сессии и их AI-агентов с графом `Git Log Tree` и позволять запускать агентов в `WT` или `Local` непосредственно от любого коммита или ветки.

#### Scenario: Active worktree sessions render WIP nodes and agent badges in Git Log Tree
- **WHEN** открыт `Git Log Tree` для репозитория, в котором работают изолированные worktree-сессии
- **THEN** на соответствующих ветках графа отображаются метки `WT`, виртуальные WIP-узлы для worktree с незакоммиченными изменениями и точки статуса живого агента, а клик по WIP/worktree-узлу позволяет перейти к связанному терминалу; фильтры `Worktrees` и `Без WT` корректно отбирают коммиты

#### Scenario: Spawning an agent from a commit or branch in Git Log Tree
- **WHEN** пользователь выбирает `+ Agent (WT)...` или `+ Agent (Local)...` в контекстном меню коммита или ветки в `Git Log Tree`
- **THEN** открывается диалог `+ Agent` с предвыбранным режимом изоляции и базовой ревизией (`baseRef`) выбранного коммита/ветки
