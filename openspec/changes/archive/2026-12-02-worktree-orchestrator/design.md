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
- По умолчанию создавать worktree внутри папки репозитория активного терминала (`<repo>/.worktrees/<branch-slug>`) с редактируемым путём и автоматической записью в `<git-common-dir>/info/exclude` (без правки `.gitignore`), сохраняя обратную совместимость с существующими worktree в `~/.hammertime/wt/<repo-slug>/<branch-slug>`.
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
- **`GitWorktreeService.swift`** (`Sendable` сервис поверх `GitService` с тем же `runGit` и `onCommandExecuted`):
  - Резолв корня репозитория от рабочей папки терминала: `resolveRepositoryRoot(for:)` (`git rev-parse --show-toplevel`) и `resolveMainRepositoryRoot(for:)` (возвращает основной чекаут из `git worktree list`, предотвращая создание вложенных `.worktrees` внутри другого worktree).
  - Генерация путей:
    - repo-local по умолчанию для UI: `resolveRepoLocalWorktreePath(repoURL:branch:)` -> `<repo>/.worktrees/<branch-slug>` с проверкой containment внутри `<repo>/.worktrees`;
    - редактируемый пользовательский путь: `resolveCustomWorktreePath(_:relativeTo:)` (раскрывает `~` и разрешает относительные пути от корня репозитория);
    - обратная совместимость при `targetPath == nil`: `resolveWorktreePath(repoURL:branch:)` внутри `managedRootURL` (`~/.hammertime/wt/<repo-slug>/<branch-slug>`).
  - Валидация безопасности `validateTargetWorktreePath(_:in:)`: отклоняет `/`, `$HOME`, контейнеры `managedRootURL` / `.worktrees`, сам корень репозитория, предков репозитория и пути внутри `<git-common-dir>` / `.git`.
  - Автоматический локальный ignore `ensureLocalGitExclude(for:in:)`: если целевой путь лежит внутри дерева репозитория, находит `<git-common-dir>/info/exclude` через `git rev-parse --git-common-dir` и идемпотентно дописывает `/.worktrees/` (для стандартного контейнера) либо точный `/<relativePath>/` (для кастомного пути, никогда не игнорируя родительские папки с исходниками) без изменения `.gitignore`. Выполняется до создания каталогов на диске.
  - Защита удаления и мержа `isAllowedWorktreePath(_:in:)`: разрешает операции только для путей внутри `managedRootURL`, `<repo>/.worktrees` или зарегистрированных в `git worktree list --porcelain` linked worktree (`!isMainCheckout`), всегда отклоняя основной чекаут и несвязанные каталоги.
  - Валидация имени ветки через `git check-ref-format --branch <name>` + запрет ведущего `-` и пустых строк.

### 2. Безопасный алгоритм `promoteLocalToWorktree` (без потери данных)

```text
[Local checkout (possibly dirty + untracked)]
  1. Resolve main repo root from active terminal cwd; validate branch name & targetPath (must be safe, must not exist, branch must not exist)
  2. Inspect git status --porcelain:
       hasChanges = !entries.isEmpty
  3. If hasChanges:
       stashRef = git stash push --include-untracked -m "hammertime-promote-<branch>"
       (verify stash was created and main checkout is now clean)
  4. createWorktree(in: repo, branch: branch, baseRef: baseRef, targetPath: targetPath):
       - if targetPath is inside repo -> append pattern to <git-common-dir>/info/exclude BEFORE mkdir
       - git worktree add -b <branch> <wtPath> <baseRef>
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

### 4. Диалог создания и промоушна Worktree (`WorktreePromptSheetController`)

- **`WorktreePromptSheetController`** (`Sources/HammertimeApp/Worktrees/WorktreePromptSheetController.swift`) используется при нажатии `→ В Worktree` (справа вверху полоски терминала в `TerminalTabContentView`, в `DeckTerminalSlotView` и контекстном меню сайдбара) и `New Worktree…` (ToolRail, карточка воркспейса, Git Log):
  1. До показа диалога `MainWindowController` берёт живую рабочую папку активного терминала (`MainAreaViewController.activeWorkingDirectory(forTab:)` с fallback на `session.workingDirectory` / `workspace.rootURL`) и вне `MainActor` резолвит корень его Git-репозитория + уникальное имя ветки.
  2. Показывает два редактируемых поля — **Ветка** и **Рабочая папка Worktree** (предзаполненная как `<repo>/.worktrees/<branch-slug>`), плюс кнопку **Обзор…** (`NSOpenPanel`) и подсказку о репозитории и `.git/info/exclude`.
  3. Пока пользователь не правил поле пути вручную, оно синхронно обновляет `<branch-slug>` при вводе имени ветки; ручная правка пути сохраняется без перезаписи.
- После создания worktree и запуска новой `TerminalSession`:
  - `session.workingDirectory` указывает на `wtPath`, `session.isolationMode = .worktree(metadata)`.
  - Окружение терминала получает стандартные `HAMMERTIME_SOCKET`, `HAMMERTIME_SESSION_ID`, `HAMMERTIME_WORKSPACE_ID` плюс `HAMMERTIME_WORKTREE_PATH` и `HAMMERTIME_ISOLATION=worktree|local`.

### 5. Мост к `Git Log Tree` (`WorktreeOverlayBridge`)

- `WorktreeOverlayBridge` собирает все активные `TerminalSession` проекта, привязанные к текущему репозиторию (`mainRepositoryURL == activeWorkspace.rootURL`):
  - для worktree-сессий формирует `GitLogOverlayNode` (виртуальный WIP-узел над `headSHA` ветки worktree, если в worktree есть изменения, плюс аннотацию ветки с `agentState.status`, именем агента и `tabID`);
  - передаёт список оверлеев в `GitLogDockViewController`, который перерисовывает граф без повторного `git log`;
  - клик по WIP/агентскому бейджу в `Git Log Tree` вызывает `focusTerminalWork(workspaceID, tabID)`;
  - в `GitLogTableViewController` и `GitLogBranchesViewController` добавлены быстрые фильтры `Worktrees Only (WT)` / `Local Only (Без WT)` и контекстные пункты `New Worktree from Commit…` / `New Worktree from Branch…` с предзаполненным `baseRef`.

## Risks / Trade-offs

- **[Активный CLI-агент в локальной сессии при нажатии `→ В Worktree`]** → Running-процесс в PTY не может сменить `cwd` извне. При промоушне уже запущенного терминала Hammertime создаёт worktree, переносит правки и запускает обновлённую вкладку/сессию в новом `wtPath` (или предлагает закрыть старую локальную сессию после подтверждения), чтобы пользователь сразу продолжал работу в изолированном каталоге.
- **[Осиротевшие папки worktree после аварийного закрытия или ручного удаления]** → При открытии проекта выполняется фоновая сверка `git worktree list --porcelain` для актуального статуса worktree (как в `<repo>/.worktrees/`, так и в legacy `~/.hammertime/wt/`), а если каталог сохранённой worktree-сессии исчез с диска, сессия деградирует до безопасного состояния с уведомлением, не падая.
- **[Конфликт имени ветки `wt/<slug>` при быстром повторном запуске]** → При коллизии имени ветки `GitWorktreeService` предлагает уникальный суффикс (`-2`, `-3`) в превью диалога ещё до запуска команды.
