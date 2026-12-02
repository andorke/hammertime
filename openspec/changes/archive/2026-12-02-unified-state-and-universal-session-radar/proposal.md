# Proposal

## Why

Сейчас в ежедневной работе с `Hammertime` (Release) и `Hammertime-Dev` одновременно ломаются три связанные вещи:
1. **Разрыв состояния между Dev и Release**: `Hammertime-Dev` хранит проекты, открытые воркспейсы, сохранённые терминальные сессии и часть UI-настроек (`UserDefaults.standard`) отдельно от релизного `Hammertime` (`~/Library/Application Support/Hammertime-Dev` vs `~/Library/Application Support/Hammertime`). Закрытие `Hammertime-Dev` и открытие `Hammertime` не подхватывает открытые там проекты и историю терминалов.
2. **Невидимость сессий из других проектов и инстансов**: сайдбар `Workspaces` показывает «Возможные сессии» только для уже открытых в текущем окне папок, а запущенный параллельно второй инстанс Hammertime (Dev ↔ Release) виден в радаре как анонимный внешний процесс без пользовательских имён вкладок, `sessionID` и веток worktree.
3. **Потеря и деградация доступных к продолжению сессий**: при живых процессах `agy`/`codex`/`claude`, запущенных без явного флага `--conversation`/`resume` или из подкаталога/worktree, текущее сопоставление по точному равенству `cwd` и в недетерминированном порядке PID теряет `sessionID` (кнопка деградирует в «Терминал» вместо «Подхватить»), глобальный `LIMIT 40` в сканере вытесняет недавние сессии открытых репозиториев, подавление по `focusedAgentKeys` скрывает соседние сессии того же агента в репозитории, а при открытии через «Продолжить» метаданные `detectedResumeSessionID` не записываются сразу на вкладку.
4. **Строка сессии не переименовывается по-русски относительно происходящего**: `TerminalSmartTitleResolver` игнорирует `detectedSessionSummary` и при отсутствии хуков оставляет заголовок на `[agy] <папка>`, а `agy` сохраняет `title` в БД на английском, хотя реальный русский запрос пользователя лежит в `transcript.jsonl` / `preview` (и в JSONL `codex`/`claude`). Кроме того, в узких строках радара префикс `agy · ` съедает ширину до 2–3 букв.
5. **Слабые визуальные разделения интерфейса**: в `HTColors` и `HTSplitView` рамки островов и сплиттеры рисуются в `white @ 0.08`, карточки воркспейсов лежат поверх сайдбара тем же цветом `.islandSurface`, из-за чего сливаются секции `Workspaces`/`Git`, карточки воркспейсов, строки терминалов, переход к «Возможным сессиям» и границы панелей в `Split`/`Swarm`.

*(Факт из текущей диагностики на Mac: установленные `/Applications/Hammertime.app` и `/Applications/Hammertime-Dev.app` также всё ещё собраны из коммита `ffb8f86` до фиксов `3d7e3ca`, поэтому пересборка бандлов после реализации change сразу объединит оба слоя исправлений.)*

## What Changes

- **Единое хранилище Dev и Release по умолчанию**: перевести `Hammertime-Dev` на общий каталог данных `~/Library/Application Support/Hammertime` (проекты, `session.json`, сохранённые терминалы) и вынести разбросанные по `UserDefaults.standard` UI-состояния (свёрнутые секции сайдбара/Git/радара, избранные ветки Git Log, флаг онбординга) в общий `ui-state.json`. Прежний изолированный режим перевести на явный opt-in (`--isolated-dev` / `HAMMERTIME_DEV_ISOLATED=1`). Управляющий сокет (`Library/Caches/Hammertime-Dev`) и запрет автоперезаписи глобальных хуков из Dev сохраняются изолированными.
- **Безопасная одноразовая миграция `Hammertime-Dev` → `Hammertime`**: при первом запуске в общем режиме создавать резервную копию обоих каталогов в `~/Library/Application Support/Hammertime/backups/pre-dev-merge-<timestamp>/`, объединять проекты с одинаковым именем (в частности текущие проекты `19089726` с разными наборами воркспейсов) без потери воркспейсов и сохранённых терминалов, переносить уникальные проекты из Dev и ставить маркер завершённой миграции без удаления исходной папки `Hammertime-Dev`.
- **Защита от гонок и синхронизация параллельных инстансов**: добавить монотонную ревизию (`storeRevision`) в `HammertimeProject`, file-level координацию (`flock`) при записи, проверку актуальности диска перед сохранением и автоматический неразрушающий подхват обновлений при активации окна (и при изменении файлов в `projects/`/`ui-state.json`), чтобы закрытие Dev и переключение в Release не теряло и не перезатирало свежие терминалы.
- **Реестр живых инстансов Hammertime (`live-instances/pid-*.json`)**: каждый запущенный процесс Hammertime (Dev или Release) публикует компактный атомарный манифест своих открытых терминалов (имя, `manualTitle`, `cwd`, ветка/worktree, `agentKind`, `resumeSessionID`, статус, дочерние PID) и очищает его при выходе; соседние инстансы проверяют живость PID и обогащают записи радара точными именами, `sessionID` и бейджами `HT Dev` / `HT`.
- **Надёжное обнаружение и сопоставление всех CLI-сессий на Mac**:
  - убрать голодание из-за глобального `perStoreLimit = 40` (поднять бюджет до `200`, добавить кэш неизменённых JSONL-файлов по `(path, mtime, size)`, парсить все URI из `agy.workspace_uris`);
  - при ошибке `SQLITE_OPEN_READONLY` на WAL-базе `agy` без `-shm` и при наличии непустого `-wal` (до лимита 16 MB) читать свежие WAL-фреймы через временную read-only копию `.db` + `-wal` перед откатом на `?mode=ro&immutable=1`;
  - детерминированно сопоставлять живые процессы с записями хранилищ в 2 прохода (сначала явные `extractedSessionID`, затем по точному `cwd` и по вложенности подкаталог/worktree с учётом активности и времени старта), исключая случайный порядок обхода PID;
  - подавлять в «недавних» только конкретный активный `sessionID` сфокусированной вкладки, не скрывая остальные сессии того же агента в том же репозитории;
  - при подхвате/продолжении сессии сразу проставлять `detectedAgentKind`, `detectedResumeSessionID` и `detectedSessionSummary` на созданной вкладке `TerminalSession`.
- **Видимость всех сессий на Mac в сайдбаре и HUD независимо от открытых папок**:
  - добавить внизу списка `Workspaces` сворачиваемую секцию **«Другие сессии на Mac (N)»** для живых и недавних агентских сессий вне текущих воркспейсов окна (включая живые вкладки из другого инстанса Hammertime Dev/Release, Android Studio, Warp, VS Code и др.) с указанием папки проекта, бейджа источника (`HT Dev`, `HT`, `AS`, `Warp`, `VSC`, `История`) и действием в 1 клик (автооткрытие воркспейса + продолжение/перехват);
  - поднять лимит непривязанных недавних сессий в `SessionRadarEngine` (с `6` до `20`, без обрезания живых процессов) и добавить удобную фильтрацию в `SessionRadarHUD`.
- **Автоматические русские названия сессий по сути происходящего**:
  - добавить локальный `SessionTitleFormatter` и bounded-чтение `USER_INPUT` из `agy` `transcript.jsonl` (с кэшем по `(mtime, size)`) + последний содержательный `user_message`/`lastPrompt` из `Codex`/`Claude` JSONL, пропуская короткие подтверждения (`ок`, `да`, `го`, `накати`, `го apply`) и очищая теги/слэш-команды/шум;
  - включить `session.detectedSessionSummary` в каскад `TerminalSmartTitleResolver` (`manualTitle` → `agentState.currentTask` → `detectedSessionSummary` → ветка/процесс с распознаванием `[agy] <папка>` как служебного заголовка), чтобы строки открытых терминалов и радара автоматически назывались по-русски даже без установленных хуков;
  - разгрузить основную строку терминалов и «Возможных сессий» (вынести тег агента в бейдж/подзаголовок), чтобы не резать название задачи до 2–3 букв.
- **Явные визуальные разделения в Hammertime (dark + light)**:
  - усилить контраст рамок и линий (`islandBorder`, `panelBorder`, `hairline`, `focusBorder`, новый `strongDivider`) и добавить в `HTSplitView` заметную линию с центрированной ручкой-пилюлей и акцентной подсветкой при наведении/перетаскивании;
  - визуально разделить секции `Workspaces` и `Git` (приподнятые шапки + чёткий сплиттер), перевести карточки воркспейсов `WorkspacePodCardView` на `.islandElevated` (отдельно от `.islandSurface` сайдбара) с выраженной `1.5pt` акцентной рамкой активного воркспейса, добавить разделители между строками терминалов и явную линию перед «Возможными сессиями», а в `Split`/`Swarm` — чёткую акцентную обводку и шапку сфокусированной панели.

## Capabilities

### New Capabilities
- `dev-release-state-sync`: единое хранилище проектов и UI-состояния между `Hammertime` и `Hammertime-Dev`, безопасная одноразовая миграция с бэкапом, конкурентная защита записей и реестр живых инстансов Hammertime для межоконного обмена метаданными терминалов.

### Modified Capabilities
- `app-identity-and-cli`: обновление требования `App Bundle and Dev Isolation` — `Hammertime-Dev.app` сохраняет отдельный bundle ID и изолированный управляющий сокет, но разделяет каталог проектов/сессий с релизом по умолчанию; полная изоляция хранилища включается флагом `--isolated-dev` или `HAMMERTIME_DEV_ISOLATED=1`.
- `live-cli-session-radar`: универсальное обнаружение и отображение всех живых и недавних сессий CLI-агентов на Mac (включая другие проекты и параллельные инстансы Hammertime), исправление сопоставления `cwd`/подкаталогов/нескольких процессов, снятие голодания лимита `40`, чтение uncheckpointed WAL, секция «Другие сессии на Mac» и автоматическое русское именование сессий по сути задачи (включая открытые терминалы без хуков).
- `islands-design-system`: повышение визуальной читаемости границ островов, сплиттеров (`Workspaces`/`Git`, `Stage`, `Git Log`), карточек воркспейсов, разделителей строк терминалов и фокуса панелей `Split`/`Swarm` без изменения базовых 4-ступенчатых hex-цветов встроенных палитр.

## Impact

- **`Sources/HammertimeCore/`** (чистый Swift/Foundation, без AppKit):
  - `Workspace/ProjectStore.swift` — ревизия проекта (`storeRevision`), file-lock координация (`flock`), безопасный merge/reload.
  - `Workspace/TerminalSmartTitleResolver.swift` и новый `Workspace/SessionTitleFormatter.swift` — нормализация русских названий задач, учёт `detectedSessionSummary` и распознавание служебных `[agy]`/`[codex]`/`[claude]` заголовков.
  - Новые чистые сервисы: `Workspace/DevReleaseStoreMigrator.swift`, `Workspace/SharedUIStateStore.swift`, `SessionRadar/LiveInstanceSessionRegistry.swift`.
  - `SessionRadar/SessionRadarModels.swift`, `AgentSessionStoreScanner.swift`, `SessionRadarEngine.swift`, `MacOSProcessScanner.swift` — бейджи `HT Dev`/`HT`, `unmatchedExternalAndRecentItems`, кэш JSONL и `agy transcript.jsonl`, WAL snapshot fallback, 2-проходный детерминированный матчинг с подкаталогами/worktree и интеграция реестра живых инстансов.
- **`Sources/HammertimeApp/`** (`@MainActor` AppKit):
  - `AppMain.swift` — общий `projectStore` (с `--isolated-dev`), запуск миграции при старте, публикация/очистка живого манифеста, reload при активации окна, немедленная запись `detectedAgentKind`/`detectedResumeSessionID` в `openResumedRadarSession`, корректное разрешение корня воркспейса при автооткрытии из радара.
  - `DesignSystem/HTColors.swift`, `DesignSystem/HTChromeControls.swift` — повышенные контрастные токены границ, `strongDivider` и улучшенный `HTSplitView` с ручкой-пилюлей и hover-подсветкой.
  - `LeftSidebarViewController.swift`, `Sidebar/WorkspacePodsListViewController.swift`, `Sidebar/WorkspacePodCardView.swift`, `Sidebar/WorkspacePodTerminalRowView.swift`, `Shell/TerminalStageDeckViewController.swift`, `MainAreaViewController.swift`, `GitLog/GitLogBranchesViewController.swift`, `OnboardingWindowController.swift` — переключение персистентности UI-состояния на `SharedUIStateStore`, секция «Другие сессии на Mac (N)», перекомпоновка строк радара/терминалов под русские названия и чёткие визуальные разделения.
  - `SessionRadar/SessionRadarHUDController.swift` — отображение бейджей `HT Dev`/`HT`, русских названий задач и всех сессий из других проектов/инстансов.
- **`Tests/HammertimeCoreTests/`**:
  - Новые модульные тесты на миграцию Dev→Release, конкурентные ревизии/merge, `SharedUIStateStore`, `LiveInstanceSessionRegistry`, `SessionTitleFormatter`, `TerminalSmartTitleResolver`, чтение `agy transcript.jsonl`, детерминированный матчинг нескольких живых процессов и подкаталогов, снятие лимита `40`, WAL snapshot fallback и focused suppression.
- **Документация и контракты**:
  - Обновление `Sources/HammertimeCore/AGENTS.md`, `Sources/HammertimeApp/AGENTS.md`, `docs/ARCHITECTURE.md` (по факту реализации при `apply`).
