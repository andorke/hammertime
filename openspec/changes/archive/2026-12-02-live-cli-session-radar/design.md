# Design

## Context

Мотивация и состав фичи описаны в `proposal.md`. В текущей архитектуре `HammertimeCore` — чистый Swift/Foundation без AppKit, все I/O-операции выполняются вне `@MainActor`, а UI построен на AppKit + Islands 90/8/2 (`HTIslandView`, `HTHudPanelContainerView`, `HTStatusDotView`, `WorkspacePodCardView`, `MainShellToolbarView`).

На macOS 15 доступны системные вызовы `Darwin`/`libproc` (`proc_listallpids`, `proc_pidinfo(PROC_PIDVNODEPATHINFO)`, `proc_pidbsdinfo`, `sysctl(KERN_PROCARGS2)`) и встроенный `SQLite3` (`import SQLite3`), что позволяет инспектировать процессы текущего пользователя и read-only базу `agy` (`~/.gemini/antigravity-cli/conversation_summaries.db`) без внешних пакетов и без запуска подпроцессов `ps`/`lsof` каждые 2 секунды.

## Goals / Non-Goals

**Goals:**
- Дешёвый фоновый опрос (интервал ~3 сек, только пока приложение активно, с отложенным/приостановленным таймером в фоне) с нулевой нагрузкой на `@MainActor`.
- Точное сопоставление `cwd` с открытыми воркспейсами, их подкаталогами и связанными worktree (через symlink-нормализацию).
- Единая модель `RadarSessionItem` для трёх источников: фоновые вкладки Hammertime, живые внешние процессы и недавние сессии из локальных сторов (`agy`, `codex`, `claude`, `opencode`).
- Два UI-представления поверх одного снапшота: компактная подсекция в `WorkspacePodCardView` (Концепт 1) и плавающий `SessionRadarHUDController` по `⌘⇧A` + бейдж в `MainShellToolbarView` (Концепт 3).
- Строгая безопасность handoff: проверка UID и валидация `sessionID` + POSIX single-quoting команд, запрет посылать `SIGTERM` родительским приложениям.

**Non-Goals:**
- Инъекция PTY или «перехват файлового дескриптора» чужого терминала на уровне ядра (невозможно/небезопасно на macOS; используем штатные `resume`-протоколы CLI-агентов).
- Удалённые SSH-сессии или индексация всей истории старше 24 часов (ограничиваем недавние сессии окном свежести и лимитом на воркспейс).
- Автоматическое убийство чужих процессов без явного выбора пользователя.

## Decisions

1. **Нативный `libproc` + `sysctl` вместо shell-вызовов `ps`/`lsof`**
   - *Выбор*: прямой вызов `proc_listallpids`, `proc_pidinfo(PROC_PIDTBSDINFO / PROC_PIDVNODEPATHINFO)` и `KERN_PROCARGS2` в `MacOSProcessScanner.swift` (`HammertimeCore`).
   - *Почему*: выполняется за ~2–5 мс без форка подпроцессов, не зависит от `PATH`, легко фильтрует процессы по `euid == geteuid()` и строит карту `pid -> ppid` для мгновенного отсева дочерних процессов текущего `getpid()` (собственные Ghostty-терминалы Hammertime) и определения имени родительского GUI-приложения (`Android Studio`, `Warp`, `Visual Studio Code`, `Ghostty`, `Terminal`, `iTerm2`).
   - *Альтернатива*: `ps` + `lsof` — значительно медленнее (`lsof` занимает 150–400 мс и может подвисать на сетевых mount'ах).

2. **Read-only чтение локальных сторов агентов (`AgentSessionStoreScanner`)**
   - *Antigravity (`agy`)*: `sqlite3_open_v2(..., SQLITE_OPEN_READONLY, nil)` с `sqlite3_busy_timeout(200)` к `~/.gemini/antigravity-cli/conversation_summaries.db` (выборка свежих записей из `conversation_summaries`: `conversation_id`, `title`, `preview`, `workspace_uris`, `status`, `not_fully_idle`, `last_modified_time`).
   - *Codex (`codex`)*: обход свежих `.jsonl` в `~/.codex/sessions/YYYY/MM/DD/` (только за последние 2 дня, чтение первой строки `session_meta` для `id`, `cwd`, `git.branch` + хвоста файла до 8 KB для последнего текста и `mtime`).
   - *Claude Code (`claude`)*: чтение папок `~/.claude/projects/<encoded-cwd>/` для открытых воркспейсов и свежих `.jsonl` (чтение первых/последних ~8 KB для `sessionId`, `cwd`, `gitBranch`, заголовка и `mtime`).
   - *Сопоставление живых процессов со сторами*: если в `argv` уже есть UUID (как `codex --no-daemon resume <uuid>` или `agy -r <uuid>` или `claude --resume <uuid>`), связываем напрямую по `sessionID`; иначе связываем по `(agentKind, resolvedCwd)` с самой свежей сессией этого стора.

3. **Привязка к воркспейсам и worktree (`SessionRadarEngine`)**
   - Для каждого открытого воркспейса строятся сопоставляемые корни: `workspace.rootURL` + пути связанных worktree из `git worktree` (или паттерны `.worktrees/<slug>` и `~/.hammertime/wt/<repo-slug>/`).
   - При наличии нескольких подходящих корней выбирается наиболее специфичный (самый длинный префикс).
   - Сессии вне открытых воркспейсов сохраняются с `matchedWorkspaceID == nil` — в сайдбаре `Workspaces` не захламляют карточки, но видны в HUD (`⌘⇧A`) с возможностью «Открыть папку и продолжить».

4. **Команды `resume` и безопасность**
   - `SessionRadarResumeCommandBuilder` валидирует `sessionID` (запрет NUL/переводов строк/управляющих символов) и квотирует аргументы через `PluginActionService.shellQuote`.
   - Формат команд:
     - `.agy`: `agy --conversation '<id>'`
     - `.codex`: `codex resume '<id>'`
     - `.claude`: `claude --resume '<id>'`
     - `.opencode`: `opencode -s '<id>'`
   - При выборе «Перехватить в Hammertime» для живого внешнего процесса выполняется повторная проверка, что PID всё ещё принадлежит `geteuid()` и соответствует целевому CLI-агенту, затем `kill(pid, SIGTERM)`, короткое ожидание выхода (до 1.2 сек с шагом 100 мс) и запуск новой вкладки терминала с `resume`.

5. **UI-интеграция (Концепт 1 + Концепт 3)**
   - `WorkspacePodCardView` получает массив `radarSessions: [RadarSessionItem]` (ограниченный до 4 строк + ссылка «Ещё N в радаре…» при переполнении, чтобы сайдбар оставался компактным).
   - `MainShellToolbarView` показывает компактную кнопку-пульс `⚡ N` (или скрывается, когда внешних/фоновых активных сессий нет, оставляя доступ через `View -> Session Radar…` / `⌘⇧A`).
   - `SessionRadarHUDController` строится по образцу `QuickOpenPanelController` / `CommandPalettePanelController` (`NSPanel` + `HTHudPanelContainerView`, центрирование через `HTFloatingPanelPositioner`, закрытие по `Esc` / `resignKey`).

## Risks / Trade-offs

- [Формат БД/JSONL CLI-агентов может измениться в будущих версиях] → Все парсеры изолированы в `AgentSessionStoreScanner`, ошибки чтения/декодирования глотаются мягко (degrade gracefully до данных из `libproc`), никогда не падают и не ломают UI.
- [Двойная запись в одну сессию при «Открыть параллельно»] → В диалоге перехвата первым действием идёт безопасный «Перехватить» (мягкий `SIGTERM` внешнему CLI), а «Открыть параллельно» явно помечено как альтернативное.
- [Различие путей при симлинках `/var` vs `/private/var` или worktree] → Все пути нормализуются через `standardizedFileURL.resolvingSymlinksInPath()` и кэшируются на время прохода сканера.
- [Параллельное чтение SQLite во время записи `agy`] → Открытие `conversation_summaries.db` строго в `SQLITE_OPEN_READONLY` с `busy_timeout`, без записи и без блокировки `agy`.
