# Tasks

## 1. Доменные модели, сканер процессов и сторов в HammertimeCore

- [x] 1.1 Создать `Sources/HammertimeCore/SessionRadar/SessionRadarModels.swift` с `Sendable`-моделями (`RadarAgentKind`, `RadarSessionOrigin`, `RadarSessionStatus`, `RadarSessionItem`, `RadarWorkspaceTarget`, `SessionRadarSnapshot`) и `SessionRadarResumeCommandBuilder` (валидация `sessionID` и POSIX single-quoting команд для `agy`, `codex`, `claude`, `opencode`), добавить `KeybindingAction.openSessionRadar` (`⌘⇧A`) в `HammertimeKeybindings.swift` и проверить юнит-тестами (`swift test --filter SessionRadar`).
- [x] 1.2 Реализовать нативный macOS-сканер живых CLI-процессов `Sources/HammertimeCore/SessionRadar/MacOSProcessScanner.swift` на `Darwin`/`libproc` (`proc_listallpids`, `PROC_PIDTBSDINFO`, `PROC_PIDVNODEPATHINFO`, `KERN_PROCARGS2`) с определением PID, TTY, `cwd`, `argv`, родительского приложения, проверкой UID и отсевом дочерних процессов текущего PID Hammertime; покрыть парсинг `argv`/UUID и классификацию CLI юнит-тестами.
- [x] 1.3 Реализовать read-only сканер локальных сторов `Sources/HammertimeCore/SessionRadar/AgentSessionStoreScanner.swift` (`agy` SQLite `conversation_summaries.db`, `codex` JSONL, `claude` JSONL) и агрегатор `SessionRadarEngine.swift` (сопоставление `cwd` с открытыми воркспейсами, подкаталогами и worktree, склейка живых процессов, фоновых вкладок Hammertime и недавних сессий); покрыть юнит-тестами на временных фикстурах и обновить `Sources/HammertimeCore/AGENTS.md`.

## 2. UI радара в сайдбаре Workspaces, тулбаре и плавающем HUD (`⌘⇧A`)

- [x] 2.1 Расширить `WorkspacePodCardView.swift`, `WorkspacePodsListViewController.swift` и `LeftSidebarViewController.swift` пунктирной подсекцией «Обнаружены снаружи / Недавние» под терминалами воркспейса с индикатором статуса, бейджем источника (`AS`, `VSC`, `Warp`, `История`), кратким русским статусом и кнопкой `Продолжить` / `Подхватить`, проверить сборкой `swift build`.
- [x] 2.2 Реализовать плавающий HUD `Sources/HammertimeApp/SessionRadar/SessionRadarHUDController.swift` (поиск, фильтры `Все` / `Снаружи` / `Ждут` / `Недавние`, список + правая панель превью последнего контекста и команды `resume`, клавиатура `↑↓` / `↵` / `⌘↵` / `⌥↵` / `Esc`) и добавить кнопку-пульс радара в `MainShellToolbarView.swift`.
- [x] 2.3 Подключить фоновый опрос радара (таймер ~3.5 сек off-main-actor), пункт меню `Terminal -> Live CLI Session Radar…` (`⌘⇧A`) и безопасный handoff-координатор в `AppMain.swift` (фокус фоновой вкладки, мгновенный `resume` для закрытых сессий, диалог «Перехватить / Параллельно / Перейти в `<App>`» с UID-проверкой и `SIGTERM` для живых внешних CLI-агентов, «Терминал тут» для прочих CLI), обновить `Sources/HammertimeApp/AGENTS.md` и проверить `swift build`.

## 3. Сквозная проверка

- [x] 3.1 Прогнать `swift build` (0 ошибок и 0 warning'ов) и `swift test` (все тесты зелёные), а также убедиться, что `openspec status --change live-cli-session-radar` и `openspec validate live-cli-session-radar` проходят чисто.

## Workflow follow-up

- После ревью пользователя выполнить `openspec verify` и `openspec archive` для синхронизации delta-спеки в `openspec/specs/live-cli-session-radar/spec.md`.
