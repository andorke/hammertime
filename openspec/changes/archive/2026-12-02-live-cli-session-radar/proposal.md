# Proposal

## Why

При работе сразу с несколькими репозиториями и CLI AI-агентами (`agy`, `codex`, `claude`, `opencode`) активные и недавние сессии часто живут вне фокуса: в свёрнутых вкладках других воркспейсов Hammertime, во внешних терминалах (Android Studio, VS Code, Warp, Ghostty, Terminal) или в локальной истории агентов после закрытия окна. Сейчас пользователь не видит единой картины «кто сейчас дубасит относительно открытых воркспейсов» и не может одним нажатием перенести и продолжить такую сессию прямо внутри Hammertime.

## What Changes

- Добавить в `HammertimeCore` чистый движок обнаружения и сопоставления CLI-сессий (**Live CLI Session Radar**):
  - фоновый нативный macOS-сканер живых интерактивных CLI-процессов (`libproc` / `sysctl`, без root-прав и без спама `ps`) с определением PID, TTY, рабочего каталога (`cwd`), `argv`, родительского приложения и исключения собственных Ghostty PTY Hammertime;
  - read-only индексеры локальных хранилищ CLI-агентов: **Antigravity (`agy`)** (`~/.gemini/antigravity-cli/conversation_summaries.db`), **Codex** (`~/.codex/sessions/YYYY/MM/DD/*.jsonl` + UUID из `argv`), **Claude Code** (`~/.claude/projects/<encoded-cwd>/*.jsonl`) и **OpenCode** (`opencode -s <id>`);
  - привязка найденных сессий к открытым воркспейсам Hammertime (включая подкаталоги и связанные git worktree) и вычисление безопасной shell-команды продолжения (`agy --conversation <id>`, `codex resume <id>`, `claude --resume <id>`, `opencode -s <id>`).
- Объединить в UI две дополняющие точки входа (**Концепт 1 + Концепт 3**):
  - **В сайдбаре `Workspaces`**: под открытыми терминалами каждого воркспейса появляется компактный пунктирный блок обнаруженных внешних и недавних CLI-сессий с источником (`AS`, `VSC`, `Warp`, `История`), живым русским статусом и кнопкой `Продолжить` / `Подхватить`.
  - **В верхнем тулбаре и по хоткею `⌘⇧A`**: компактный бейдж-пульс активных/внешних сессий + плавающий **Session Radar HUD** с фильтром (`Все`, `Снаружи`, `Ждут`, `Недавние`), превью последнего контекста сессии и горячими клавишами (`↵` продолжить во вкладке, `⌘↵` открыть в Split, `⌥↵` перейти в исходное приложение).
- Реализовать безопасный **1-click handoff**:
  - фоновая вкладка внутри Hammertime → мгновенный фокус/Split без перезапуска PTY;
  - закрытая/недавняя сессия из истории → мгновенный запуск `resume` в новой вкладке нужного воркспейса;
  - живая внешняя сессия в другом терминале → диалог выбора: **«Перехватить в Hammertime»** (мягкий `SIGTERM` внешнему CLI-процессу того же UID + `resume`), **«Открыть параллельно»** или **«Перейти в `<App>`»**;
  - прочий CLI без `resume` (например `next dev`, `gradle`) → «Терминал тут» в его `cwd` или переход в родительское приложение.
- Добавить действие `open_session_radar` (`⌘⇧A`) в систему настраиваемых шорткатов (`KeybindingAction`).

## Capabilities

### New Capabilities
- `live-cli-session-radar`: Обнаружение живых внешних и недавних CLI-сессий относительно открытых воркспейсов, отображение в сайдбаре `Workspaces` и плавающем HUD (`⌘⇧A`), а также безопасный подхват и продолжение сессий в Hammertime.

### Modified Capabilities
<!-- Нет изменений существующих требований в openspec/specs/. -->

## Impact

- **`HammertimeCore`**: новые модели и сервисы в `Sources/HammertimeCore/SessionRadar/` (`SessionRadarModels.swift`, `MacOSProcessScanner.swift`, `AgentSessionStoreScanner.swift`, `SessionRadarEngine.swift`) + новое действие `KeybindingAction.openSessionRadar` в `HammertimeKeybindings.swift`.
- **`HammertimeApp`**: новые компоненты `Sources/HammertimeApp/SessionRadar/SessionRadarHUDController.swift` и строки внешних сессий в `WorkspacePodCardView.swift` / `WorkspacePodsListViewController.swift`, бейдж-пульс в `MainShellToolbarView.swift`, периодический опрос off-main-actor и handoff-координатор в `AppMain.swift`.
- **`HammertimeCoreTests`**: юнит-тесты парсинга сторов (`agy`, `codex`, `claude`), сопоставления `cwd` (включая worktree и симлинки), формирования POSIX-квотированных команд `resume` и фильтрации.
- **Документация и контракты**: обновление `Sources/HammertimeCore/AGENTS.md` и `Sources/HammertimeApp/AGENTS.md`.
- **Зависимости**: внешние пакеты не добавляются (используются только системные `Darwin` / `libproc` и `SQLite3` из macOS SDK).
