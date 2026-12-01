# Design

## Context

Мотивация и границы описаны в [proposal.md](proposal.md), поведенческий контракт — в [specs/worktree-orchestrator/spec.md](specs/worktree-orchestrator/spec.md).

Опора на предыдущие changes:
- `hammertime-foundation` уже предоставил `HTIsolationChipView` (сплошной `WT` vs пунктирный `Local` на `CAShapeLayer`) и `HTActionButton`.
- `git-log-tree` (change №1) заложил в `GitLogModels.swift` и `GitGraphPrintElementGenerator` поддержку `GitLogOverlayNode` (виртуальные WIP-узлы и аннотации веток) и расширение фильтров.
- `unified-sidebar-and-islands-shell` (change №2) заложил слот `headerFilterAccessoryView` в `WorkspacePodsListViewController` и `isolationAccessorySlot` в `WorkspacePodTerminalRowView`, а также `manualTitle` в `TerminalSession`.

## Goals / Non-Goals

**Goals:**
- Сделать изоляцию в `git worktree` управляемой, предсказуемой и безопасной для данных пользователя (ноль потерянных правок при промоушне и мерже).
- Хранить все управляемые worktree централизованно в `~/.hammertime/wt/<repo-slug>/<branch-slug>`, не засоряя родительский каталог проектов пользователя.
- Обеспечить полную видимость режима (`WT` vs `Local`) без зависимости от одного только цвета (форма рамки + текст `WT`/`Local`).

**Non-Goals:**
- Автоматическое разрешение merge-конфликтов внутри UI `Squash & Merge`: при конфликте worktree сохраняется, а пользователь разрешает конфликт в редакторе/терминале.
- Копирование или симлинкирование тяжёлых артефактов сборки (`.build`, `DerivedData`, `node_modules`) при создании worktree — оставлено для отдельного проектного хука.

## Decisions

### 1. Структура `HammertimeCore/Git/GitWorktree*`

- **`GitWorktreeModels.swift`** (`Sendable`, `Codable`, `Equatable`):
  - `GitWorktreeEntry`: `path: URL`, `headSHA: String?`, `branch: String?`, `isBare: Bool`, `isDetached: Bool`, `isLocked: Bool`, `isPrunable: Bool`, `isMainCheckout: Bool`.
  - `WorktreeSessionMetadata`: `worktreePath: URL`, `branch: String`, `baseBranch: String`, `mainRepositoryURL: URL`.
  - `TerminalIsolationMode`: `.local` vs `.worktree(WorktreeSessionMetadata)`.
  - `WorktreePromotionResult` и `WorktreeSquashResult`.
- **`GitWorktreeService.swift`** (`actor` или расширение `GitService` с использованием того же `runGit` и `onCommandExecuted`):
  - Дефолтный корень worktree: `FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".hammertime/wt", isDirectory: true)`.
  - Генерация пути: нормализация `repoSlug` и `branchSlug` (только `[a-zA-Z0-9._-]`, защита от `.`/`..`/пустых сегментов) + проверка `FileTreeOperations.isContained(targetURL, in: managedRootURL)` перед созданием и перед удалением.
  - Валидация имени ветки через `git check-ref-format --branch <name>` + запрет ведущего `-` и пустых строк.

### 2. Безопасный алгоритм `promoteLocalToWorktree` (без потери данных)

```text
[Local checkout (possibly dirty + untracked)]
  1. Validate branch name & target worktree path (must not exist, branch must not exist)
  2. Inspect git status --porcelain:
       hasChanges = !entries.isEmpty
  3. If hasChanges:
       stashRef = git stash push --include-untracked -m "hammertime-promote-<branch>"
       (verify stash was created and main checkout is now clean)
  4. git worktree add -b <branch> <wtPath> <baseRef>
       ON FAILURE -> if stashRef was created: git stash pop (restore main checkout!) -> rethrow error
  5. If hasChanges:
       run in <wtPath>: git stash apply --index <stashRef> (fallback: git stash apply <stashRef>)
       ON FAILURE -> remove <wtPath> + delete <branch> + restore stash in main checkout -> rethrow error
       ON SUCCESS -> git stash drop <stashRef>
  6. Return WorktreeSessionMetadata(wtPath, branch, baseBranch, mainRepoURL)
```

*Альтернатива*: `git diff > patch` и ручное копирование untracked-файлов. Отклонено: `git stash push --include-untracked` атомарно сохраняет staged/unstaged/binary/untracked/permissions и позволяет 100% откатить состояние основного чекаута при любой ошибке на шагах 4–5.

### 3. Безопасный алгоритм `squashAndMergeWorktree`

1. Проверить статус целевого (основного) чекаута: если есть незакоммиченные изменения — немедленно прервать с ошибкой `WorktreeServiceError.dirtyBaseCheckout`, не трогая worktree.
2. Проверить, есть ли незакоммиченные изменения внутри самого worktree: если есть — предложить пользователю в `WorktreeMergeSheetController` предварительно закоммитить их в ветку worktree (либо отменить операцию).
3. Убедиться, что в основном чекауте выбрана целевая `baseBranch` (или переключить, если чистая).
4. Выполнить `git merge --squash <wtBranch>` в основном чекауте:
   - при конфликте: вернуть `WorktreeServiceError.mergeConflict(conflictedFiles)` и **НЕ удалять** worktree;
   - при успехе: выполнить `git commit -m <message>`.
5. Только после кода выхода `0` у `git commit`: выполнить `git worktree remove <wtPath>` и (если включён чекбокс «Удалить ветку») `git branch -D <wtBranch>`.

### 4. Диалог `+ Agent` (`AgentSpawnSheetController`) и обнаружение конфликтов

- Выносится в отдельный `NSWindowController` / sheet (`Sources/HammertimeApp/Worktrees/AgentSpawnSheetController.swift`), использующий `HTIslandView`, `HTIsolationChipView`, `HTSegmentedPillView` и `HTActionButton`.
- Поля формы:
  1. Выбор агента (`activeConfig.agents` + `zsh Shell`) и выбор воркспейса/репозитория из открытых в проекте.
  2. Две интерактивные карточки режима: **`В Git Worktree`** (`HTIsolationChipView(.worktree)`, по умолчанию для CLI-агентов) и **`Без worktree · Local`** (`HTIsolationChipView(.local)`, по умолчанию для `zsh`).
  3. Баннер предупреждения (`signalAttention`), появляющийся автоматически, когда выбран `.local` и `AppWorkspaceState.conflictingLocalSessions(in: workspaceID)` не пуст.
  4. Поля `Smart Title` и `Branch` (автогенерация slug `wt/<slug>` из `Smart Title` пока пользователь не правил поле `Branch` вручную).
  5. Живой моноширинный предпросмотр команды (`git worktree add -b ... && cd ... && <agent>` vs `cd <local> && <agent>`).
- После создания worktree и запуска новой `TerminalSession`:
  - `session.workingDirectory` указывает на `wtPath`, `session.manualTitle = title`, `session.isolationMode = .worktree(metadata)`.
  - Окружение терминала получает стандартные `HAMMERTIME_SOCKET`, `HAMMERTIME_SESSION_ID`, `HAMMERTIME_WORKSPACE_ID` плюс `HAMMERTIME_WORKTREE_PATH` и `HAMMERTIME_ISOLATION=worktree|local`.

### 5. Мост к `Git Log Tree` (`WorktreeOverlayBridge`)

- `WorktreeOverlayBridge` собирает все активные `TerminalSession` проекта, привязанные к текущему репозиторию (`mainRepositoryURL == activeWorkspace.rootURL`):
  - для worktree-сессий формирует `GitLogOverlayNode` (виртуальный WIP-узел над `headSHA` ветки worktree, если в worktree есть изменения, плюс аннотацию ветки с `agentState.status`, именем агента и `tabID`);
  - передаёт список оверлеев в `GitLogDockViewController`, который перерисовывает граф без повторного `git log`;
  - клик по WIP/агентскому бейджу в `Git Log Tree` вызывает `focusTerminalWork(workspaceID, tabID)`;
  - в `GitLogTableViewController` добавляются быстрые фильтры `Worktrees` / `Без WT` и контекстные пункты `+ Agent (WT)...` / `+ Agent (Local)...` с предзаполненным `baseRef = selectedCommit.hash`.

## Risks / Trade-offs

- **[Активный CLI-агент в локальной сессии при нажатии `→ В Worktree`]** → Running-процесс в PTY не может сменить `cwd` извне. При промоушне уже запущенного терминала Hammertime создаёт worktree, переносит правки и запускает обновлённую вкладку/сессию в новом `wtPath` (или предлагает закрыть старую локальную сессию после подтверждения), чтобы пользователь сразу продолжал работу в изолированном каталоге.
- **[Осиротевшие папки в `~/.hammertime/wt/` после аварийного закрытия или ручного удаления]** → При открытии проекта выполняется фоновая сверка `git worktree list --porcelain` для актуального статуса worktree, а если каталог сохранённой worktree-сессии исчез с диска, сессия деградирует до безопасного состояния с уведомлением, не падая.
- **[Конфликт имени ветки `wt/<slug>` при быстром повторном запуске]** → При коллизии имени ветки `GitWorktreeService` предлагает уникальный суффикс (`-2`, `-3`) в превью диалога ещё до запуска команды.
