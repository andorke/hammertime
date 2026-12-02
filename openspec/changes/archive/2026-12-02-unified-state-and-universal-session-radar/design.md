# Design

## Context

См. мотивацию и диагностированные факты в [proposal.md](proposal.md).

Текущая архитектура опирается на два инварианта репозитория (`AGENTS.md`):
- `HammertimeCore` — чистый Swift 6 / Foundation (плюс Darwin/SQLite3) без AppKit и сторонних пакетов;
- `HammertimeApp` — AppKit UI на `@MainActor`, вся тяжёлая работа (I/O, сканирование процессов, чтение SQLite/JSONL) выполняется в фоне вне главного потока.

Сейчас на машине одновременно существуют два изолированных хранилища (`~/Library/Application Support/Hammertime` и `~/Library/Application Support/Hammertime-Dev`), 4 набора UI-флагов в `UserDefaults.standard` (изолированных по `CFBundleIdentifier`), а `SessionRadarEngine` и сайдбар `WorkspacePodsListViewController` ограничивают выдачу открытыми воркспейсами, точным совпадением `cwd` и глобальным `LIMIT 40`.

```mermaid
flowchart LR
  subgraph Instances["Инстансы Hammertime на Mac"]
    HT["Hammertime (Release)\nPID A · dev.hammertime.app\nSocket: Caches/Hammertime"]
    HTD["Hammertime-Dev\nPID B · dev.hammertime.app.dev\nSocket: Caches/Hammertime-Dev"]
  end

  subgraph Shared["Общее хранилище ~/Library/Application Support/Hammertime"]
    PROJ["projects/*.json + session.json\n(storeRevision + flock)"]
    UI["ui-state.json\n(свёрнутые секции, избранные ветки)"]
    LIVE["live-instances/pid-*.json\n(реестр живых терминалов)"]
    BAK["backups/pre-dev-merge-*/\n+ migrated-from-dev-v1.json"]
  end

  subgraph External["Внешние источники на Mac"]
    PROC["Darwin libproc / sysctl\n(agy, codex, claude, opencode, dev CLI)"]
    STORES["agy SQLite (+ WAL snapshot)\nCodex JSONL · Claude JSONL (кэш по mtime)"]
  end

  HT <--> PROJ
  HTD <--> PROJ
  HT <--> UI
  HTD <--> UI
  HT <--> LIVE
  HTD <--> LIVE
  PROC --> HT
  STORES --> HT
  PROC --> HTD
  STORES --> HTD
```

## Goals / Non-Goals

**Goals:**
1. Сделать переключение между `Hammertime-Dev` и `Hammertime` полностью бесшовным: проекты, воркспейсы, сохранённые терминалы (`SavedTerminalSession`), раскладка `Split`/`Swarm` и UI-предпочтения разделяются по умолчанию без потери данных при первом объединении.
2. Исключить порчу или тихую перезапись состояния при одновременной работе `Hammertime` и `Hammertime-Dev` (файловая координация, монотонные ревизии, неразрушающее слияние, reload при активации окна).
3. Сделать так, чтобы любой запущенный Hammertime (Dev или Release, с любыми открытыми папками) видел **все** живые и недавние сессии CLI-агентов на Mac — как внутри открытых воркспейсов, так и в отдельной секции «Другие сессии на Mac» в сайдбаре и в HUD `⌘⇧A` — с точным `sessionID`, пользовательскими именами из параллельного инстанса и продолжением в один клик.
4. Закрыть системные баги в `AgentSessionStoreScanner` и `SessionRadarEngine` (голодание `LIMIT 40`, exact-only `cwd` для живых процессов, случайный порядок PID, агрессивный `focusedAgentKeys`, uncheckpointed WAL без `-shm`, незаполненные `detectedResumeSessionID` после «Продолжить»).
5. Автоматически давать понятные русские названия сессиям по сути происходящей задачи — как в открытых терминальных вкладках (даже без установленных хуков), так и в секциях «Возможные сессии» / «Другие сессии на Mac» и HUD.
6. Сделать визуальные разделения в интерфейсе Hammertime чёткими и мгновенно считываемыми (острова, `Workspaces` ↔ `Git`, карточки воркспейсов, строки терминалов vs радар, `Split`/`Swarm`, шапка терминала), не ломая 4-ступенчатые hex-константы `islands-dark` / `islands-light`.

**Non-Goals:**
- Вызов внешних LLM API для переименования вкладок (используется быстрый локальный парсинг реальных запросов пользователя из хуков, `transcript.jsonl` и JSONL без сетевых задержек и ключей).
- Живой стрим PTY-вывода между двумя разными процессами Hammertime (каждый процесс держит свои Ghostty PTY; межоконный перехват выполняется через существующий безопасный поток `SIGTERM` + `resume <id>` или переход в окно-владелец).
- Удаление каталога `~/Library/Application Support/Hammertime-Dev` (остаётся нетронутым на диске как страховка, плюс создаётся явный бэкап).
- Объединение управляющих сокетов `hammertime-<pid>.sock` или разрешение Dev перезаписывать глобальные хуки в `~/.claude`/`~/.gemini`/`~/.codex` — они намеренно остаются изолированными.
- Изменение логики `Stage` / `Files` / `Split` / `Swarm` из уже реализованного change `stage-split-radar-and-session-restore`.

## Decisions

### 1. Общее хранилище по умолчанию + opt-in изоляция (`--isolated-dev`)
- **Выбор:** `HammertimeAppDelegate.projectStore` всегда указывает на `~/Library/Application Support/Hammertime`, если только в dev-режиме явно не передан флаг `--isolated-dev` или переменная `HAMMERTIME_DEV_ISOLATED=1|true`.
- **Почему:** Пользователь использует `Hammertime-Dev` и `Hammertime` на одной машине как две сборки одного рабочего окружения. Разделять нужно только runtime-идентичность (bundle ID, `ControlSocketServer` в `Caches/Hammertime-Dev`, запрет автообновления глобальных хуков из Dev), а не пользовательские проекты и историю терминалов.
- **Альтернатива:** Явная кнопка «Импортировать из Dev» или фоновый синк двух директорий. Отклонено: ручной импорт нарушает UX («закрыл Dev → открыл Release и работаю дальше»), а двусторонний синк двух директорий сложнее и уязвимее к рассинхрону, чем единый источник правды.

### 2. Неразрушающая одноразовая миграция `DevReleaseStoreMigrator` (в `HammertimeCore`)
- **Выбор:** При старте в общем режиме (до загрузки `session.json` и открытия окон) запускается чистый синхронный сервис `DevReleaseStoreMigrator.migrateIfNeeded(sharedBaseDirectory:legacyDevBaseDirectory:)`:
  1. Если отсутствует `legacyDevBaseDirectory` или уже существует `sharedBaseDirectory/migrated-from-dev-v1.json` — мгновенный no-op.
  2. Под файловой блокировкой `.store.lock` создаётся резервная копия обоих каталогов в `sharedBaseDirectory/backups/pre-dev-merge-<ISO8601>/` (`shared/` и `legacy-dev/`).
  3. Загружаются проекты из `shared/projects/*.json` и `legacy-dev/projects/*.json`.
  4. Для каждого проекта из `legacy-dev`:
     - Если в `shared` уже есть проект с тем же `id` → неразрушающее слияние воркспейсов и сохранённых терминалов (побеждает более свежий `updatedAt` по скалярным полям раскладки).
     - Иначе, если в `shared` есть проект с тем же нормализованным `name` (как текущие `19089726` в Release и Dev) → объединяются `workspaces` по каноническому `rootPath` (сохраняя порядок Release, дописывая недостающие воркспейсы из Dev вроде `hammertime`, `tinode`, `personal_fedotov_page`; внутри совпавших воркспейсов объединяются сохранённые вкладки `SavedTabItem` по `id` и `recentFilePaths`), `storeRevision` инкрементируется.
     - Иначе → копируется как отдельный проект в `shared/projects/<id>.json`.
  5. Если `shared/session.json` отсутствовал, переносится `legacy-dev/session.json` (с перепривязкой `projectID`, если проект был слит в существующий `id`). Если `shared/session.json` уже существует, он сохраняется, а при слиянии Dev-проекта его воркспейсы уже попадают в активный проект Release.
  6. Атомарно записывается маркер `migrated-from-dev-v1.json` (с отчётом: какие проекты слиты/перенесены и путь к бэкапу). Исходный `Hammertime-Dev/` не удаляется.
- **Альтернатива:** Всегда копировать Dev-проект как второй проект `"19089726 (Dev)"`. Отклонено: при первом запуске Release пользователь всё равно не увидит свои Dev-воркспейсы без ручного переключения проекта.

### 3. Общие UI-предпочтения `SharedUIStateStore` (`ui-state.json` в `HammertimeCore`)
- **Выбор:** Заменить прямые вызовы `UserDefaults.standard` для доменных UI-флагов (`collapsedGitSections`, `collapsedSidebarSections`, `collapsedRadarWorkspaceIDs`, `favoriteGitBranches`, `hasCompletedOnboarding`, новый `isOtherSessionsRadarCollapsed`) на потокобезопасный `SharedUIStateStore` в `baseDirectory/ui-state.json` (под тем же advisory lock + atomic write). При первом создании `ui-state.json` значения однократно подхватываются из текущего `UserDefaults.standard` в `HammertimeApp` (миграционный seed), чтобы не сбросить текущие свёрнутые секции и не показать заново онбординг.
- **Почему:** `UserDefaults.standard` привязан к `CFBundleIdentifier` (`dev.hammertime.app` vs `dev.hammertime.app.dev`) и всегда разъезжается между Dev и Release.

### 4. Конкурентная безопасность `HammertimeProjectStore`: `storeRevision` + `flock` + reload при активации
- **Выбор:**
  - В `HammertimeProject` добавляется обратно-совместимое поле `public var storeRevision: Int` (`decodeIfPresent ?? 0`).
  - В `HammertimeProjectStore` операции чтения/записи `projects/*.json`, `session.json` и `ui-state.json` защищаются лёгкой POSIX-блокировкой `flock` на файле `baseDirectory/.store.lock` (pure Darwin/Foundation в `HammertimeCore`, без AppKit).
  - `saveProjectMerged(_:baseRevision:)` под `flock`:
    1. Читает текущий файл проекта на диске (если есть).
    2. Если `disk.storeRevision > baseRevision` (проект успел изменить другой инстанс Hammertime): выполняет детерминированный merge — сохраняет воркспейсы/вкладки с диска, добавленные другим инстансом и отсутствующие в локальном снимке, поверх применяет локально изменённые/живые терминалы текущего окна (не перезатирая чужие сохранённые вкладки в неактивных для текущего окна воркспейсах) и записывает `storeRevision = disk.storeRevision + 1`.
    3. Если `disk.storeRevision <= baseRevision`: инкрементирует `storeRevision = max(baseRevision, disk.storeRevision) + 1` и атомарно записывает JSON.
    4. Возвращает обновлённый `HammertimeProject` (с новым `storeRevision`), который контроллер окна сохраняет как `lastSyncedRevision`.
  - В `HammertimeApp`:
    - `MainWindowController` отслеживает `hasLocalUnsavedChanges` и `lastSyncedProjectRevision`.
    - На `NSApplication.didBecomeActiveNotification` (и с лёгким дебаунсом через `DispatchSourceFileSystemObject` на `projects/` и `ui-state.json`, если другой PID изменил файлы): перечитывает `ui-state.json` и проверяет `diskProject.storeRevision > lastSyncedProjectRevision`. Если на диске появилась более свежая ревизия (например, пользователь только что закрыл `Hammertime-Dev`), выполняет неразрушающее слияние в `appState` (новые воркспейсы и сохранённые вкладки из закрытого инстанса появляются сразу с панелью восстановления, а живые PTY текущего окна остаются нетронутыми).
    - При закрытии неактивного окна без локальных правок оно не перезаписывает более свежий `session.json` / проект с диска.

### 5. Реестр живых инстансов `LiveInstanceSessionRegistry` (`live-instances/pid-<pid>.json`)
- **Выбор:** Новый чистый сервис в `Sources/HammertimeCore/SessionRadar/LiveInstanceSessionRegistry.swift`:
  - Модель `LiveInstanceManifest: Codable, Sendable`: `pid: Int32`, `uid: UInt32`, `appDisplayName: String`, `bundleIdentifier: String?`, `isDevMode: Bool`, `updatedAt: Date`, `terminals: [LivePublishedTerminal]`.
  - `LivePublishedTerminal`: `tabID`, `workspaceID`, `workspaceName`, `workspaceRootPath`, `title`, `manualTitle`, `workingDirectoryPath`, `branchName`, `isWorktree`, `agentKind`, `resumeSessionID`, `summary`, `status` (`RadarSessionStatus`), `lastActivityAt`, `isPendingRestore`.
  - Каждый инстанс публикует свой `pid-<pid>.json` атомарно после каждого обновления радара/состояния (если состав изменился, с дебаунсом ≥ 1с) и удаляет файл в `applicationWillTerminate`.
  - При чтении `readPeerManifests(excludingPID:currentUID:)`: фильтрует по `uid == currentUID`, проверяет `MacOSProcessScanner.isProcessAlive(pid:)` и свежесть `updatedAt` (или валидирует, что имя процесса — Hammertime); протухшие файлы от мёртвых PID тихо удаляются.
  - Интеграция в `SessionRadarEngine.aggregate(...)`:
    - Новый опциональный параметр `peerInstances: [LiveInstanceManifest] = []` (чистая детерминированная функция остаётся 100% юнит-тестируемой!).
    - Для каждого живого внешнего процесса с `parentAppPID == peer.pid`: ищется соответствующий `LivePublishedTerminal` по `extractedSessionID` → точному `workingDirectory` → вложенному `workingDirectory` (и `agentKind`). При совпадении запись обогащается `manualTitle`/именем вкладки пира (`"исправления"` вместо `"agy · hammertime"`), `resumeSessionID`, `branchName`, `summary`, а `origin` получает точный `parentBundleID` пира для мгновенного `Перейти в Hammertime Dev` / `Перейти в Hammertime`.
    - Если у пира есть живой терминал агента (не `isPendingRestore`), чей процесс временно не совпал (например, агент в процессе перезапуска или shell-вкладка с определённым агентом), но есть валидный `resumeSessionID` — он также может быть показан без дублирования с OS-процессами.
    - В `RadarSessionOrigin.shortBadge` добавляется явное распознавание `"Hammertime Dev"` / `dev.hammertime.app.dev` → `"HT Dev"` и `"Hammertime"` / `dev.hammertime.app` → `"HT"`.

### 6. Надёжное обнаружение и матчинг в `AgentSessionStoreScanner` и `SessionRadarEngine`
- **Повышение лимита и кэш JSONL (`AgentSessionStoreScanner`):**
  - Дефолтный `perStoreLimit` поднимается с `40` до `200` (и `maxUnmatchedRecent` в `SessionRadarEngine.aggregate` — с `6` до `20`, при этом живые процессы никогда не обрезаются).
  - Внутренний потокобезопасный кэш (`NSLock` + словарь `URL -> (mtime: Date, fileSize: UInt64, record: StoredAgentSessionRecord?)`, ограниченный ~500 записями) в `AgentSessionStoreScanner` исключает повторный парсинг неизменённых `.jsonl` файлов Codex и Claude на каждом 5-секундном тике радара.
  - Для `agy` парсятся **все** file-URI из `workspace_uris` (`parseWorkspaceURIs`), сохраняя первый как `workingDirectory` и остальные в `additionalWorkingDirectories` (для мульти-корневых сессий).
- **WAL snapshot fallback для `agy` без `-shm`:**
  - Порядок чтения `conversation_summaries.db`:
    1. Стандартный `SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX` (читает живые WAL-фреймы при наличии `-shm`, без копирования).
    2. Если шаг 1 вернул `nil` И рядом есть непустой `-wal` файл, а суммарный размер `.db + -wal <= 16 MB`: копируем `.db` и `-wal` в уникальную временную папку `FileManager.default.temporaryDirectory/ht-agy-snap-<UUID>/`, открываем копию в `SQLITE_OPEN_READWRITE` (SQLite безопасно проигрывает `-wal` в изолированной временной копии, не касаясь `~/.gemini/...`), читаем строки и в `defer` удаляем временную папку.
    3. Если шаг 2 не применим или не удался — прежний fallback `?mode=ro&immutable=1`.
- **Детерминированный 2-проходный матчинг живых процессов (`SessionRadarEngine.aggregate` и `matchInternalTerminalSessions`):**
  - В `MacOSProcessScanner` и `SessionRadarEngine` входные `liveProcesses` сортируются детерминированно перед матчингом:
    - **Проход 1**: процессы с явным `extractedSessionID` — сразу резервируют свой `storeByKey` в `claimedStoreKeys`.
    - **Проход 2**: оставшиеся агентские процессы (`agentKind.supportsResume`), отсортированные по `(isRunningActively DESC, startedAt DESC, pid ASC)`:
      1. Сначала ищется незанятая запись с точным совпадением `resolvedCwd` (приоритет: запись со статусом `.working`, затем новейшая по `lastModifiedAt`).
      2. Если точного совпадения нет — ищется незанятая запись того же `agentKind` по вложенности пути (`procCwd` внутри `recordCwd` или `recordCwd` внутри `procCwd`, **исключая** широкие корни `~` и `/`, либо оба пути в одном открытом воркспейсе/его worktree!), снова с приоритетом `.working` и самой свежей `lastModifiedAt`.
  - Такой же каскад (точный `cwd` → вложенный подкаталог/worktree) применяется в `matchInternalTerminalSessions` для собственных вкладок Hammertime.
- **Точечное подавление сфокусированной вкладки:**
  - `RadarInternalTerminalSnapshot` получает опциональное поле `resumeSessionID: String?` (пробрасывается из `work.session.detectedResumeSessionID`).
  - В `SessionRadarEngine.aggregate` вместо `focusedAgentKeys` (скрывавшего ВСЕ сессии того же агента в репозитории за 120с) используем:
    1. `focusedSessionKeys`: точное скрытие `"<agent>::<sessionID>"` для сфокусированных вкладок с известным `resumeSessionID`.
    2. Для сфокусированной вкладки без `resumeSessionID` — бюджет скрытия **ровно 1** самой свежей записи того же `(agent, resolvedCwd)` с возрастом `< 120s`, не трогая остальные сессии в этом репозитории.

### 7. Сайдбар «Другие сессии на Mac (N)» и автооткрытие воркспейса
- **Модель (`SessionRadarSnapshot`):**
  - Добавить вычисляемое свойство `unmatchedExternalAndRecentItems: [RadarSessionItem]` (`origin.isExternalOrHistory && matchedWorkspaceID == nil`).
- **UI (`WorkspacePodsListViewController` + новый компактный `OtherSessionsPodCardView` или режим карточки):**
  - Внизу `cardsStack` (после всех карточек открытых воркспейсов) при `!radarSnapshot.unmatchedExternalAndRecentItems.isEmpty` отображается сворачиваемая карточка **«Другие сессии на Mac (N)»**:
    - Заголовок со стрелкой сворачивания (`▸`/`▾`), счётчиком живых/всех сессий и кнопкой открытия полного HUD (`⌘⇧A`).
    - Внутри — до 8 строк (живые сверху по `lastActivityAt`, затем свежие из истории; если больше — строка «Показать все N в радаре (⌘⇧A)»).
    - Каждая строка показывает: точку статуса, `agent · заголовок`, подпись папки (`hammertime`, `tinode`, `personal_fedotov_page`), бейдж источника (`HT Dev`, `HT`, `AS`, `Warp`, `VSC`, `История`), краткий статус и кнопку (`Подхватить` / `Продолжить` / `Терминал`).
    - Состояние сворачивания хранится в `SharedUIStateStore.isOtherSessionsRadarCollapsed`.
- **Действие в 1 клик (`AppMain.openResumedRadarSession`):**
  - Если `item.matchedWorkspaceID == nil`: определяем корень проекта для `item.workingDirectory` (если это подпапка git-репозитория или worktree, корректно находим git top-level, либо открываем `item.workingDirectory` как воркспейс) и открываем/выбираем его через `openOrSelectWorkspace(..., openDefaultTreeIfEmpty: false)`.
  - Созданному `TerminalSession` сразу проставляем:
    - `detectedAgentKind: item.agentKind.supportsResume ? item.agentKind : nil`
    - `detectedResumeSessionID: item.sessionID`
    - `detectedSessionSummary: item.previewText ?? item.title`
  - Благодаря этому закрытие Hammertime даже через 1 секунду после нажатия «Продолжить» гарантированно сохранит `resumeSessionID` на диске.

### 8. Автоматические русские названия сессий (`SessionTitleFormatter` + `transcript.jsonl` + `TerminalSmartTitleResolver`)
- **Извлечение реального русского контекста (`AgentSessionStoreScanner`):**
  - В `agy` `conversation_summaries.db` колонка `title` всегда на английском, тогда как реальный запрос пользователя хранится в `preview` (для части завершённых сессий) и в `~/.gemini/antigravity-cli/brain/<conversation_id>/.system_generated/logs/transcript.jsonl` в записях `type == "USER_INPUT"` (`content` с тегом `<USER_REQUEST>...</USER_REQUEST>`).
  - При сканировании `agy` (через `locations.agyBrainDirectory`, по умолчанию `~/.gemini/antigravity-cli/brain`): если `preview` пустой, равен `title` или не содержит кириллицы — выполняем bounded-чтение (до `24 KB` с конца и `16 KB` с начала, кэшируемое по `(URL, mtime, fileSize)`) файла `transcript.jsonl` и извлекаем последний содержательный `USER_INPUT` (если он слишком короткий/служебный — берём предыдущий или первый содержательный).
  - В `Codex JSONL` и `Claude JSONL` аналогично берём последний содержательный `user_message` / `lastPrompt` с откатом на `firstPrompt`, чтобы название отражало текущую задачу, а не старую реплику трёхдневной давности.
- **Нормализация (`SessionTitleFormatter` в `HammertimeCore`):**
  - Удаляет обёртки `<USER_REQUEST>`/`</USER_REQUEST>`, `<CONTEXT_SUMMARY>`, `<ADDITIONAL_METADATA>`, префиксы слэш-команд (`/openspec`, `/plan`, `/goal`, `/commit`), ведущую нумерацию (`1. `, `2) `, `- `) и ведущие сырые URL (`https://...`), если после них идёт осмысленный текст.
  - Отсеивает короткие реплики-подтверждения (`ок`, `да`, `давай`, `го`, `накати`, `го apply`, `подтверждаю`, `поставь туда`, `< 6` букв/цифр) как кандидаты на заголовок, чтобы название не превращалось в `«Го»` или `«Ок»`.
  - Приводит первую букву к заглавной, схлопывает пробелы и переводы строк, обрезает по границе слова до `44` символов (с `…`).
  - При наличии кириллического кандидата всегда предпочитает его автогенерированному английскому `title` от Antigravity; если вся сессия на английском — аккуратно использует очищенный английский промпт/заголовок.
- **Обновлённый каскад `TerminalSmartTitleResolver.resolve(...)`:**
  1. `manualTitle` (ручное имя пользователя никогда не перезаписывается).
  2. `SessionTitleFormatter.format(session.agentState.currentTask)` (живой промпт из хука `PreInvocation` / `UserPromptSubmit`).
  3. **`SessionTitleFormatter.format(session.detectedSessionSummary)`** (автоматически подтягивается и обновляется на каждом скане радара из `agy transcript.jsonl` / `preview`, `Codex` или `Claude` JSONL — работает даже без установленных хуков!).
  4. Не-дефолтная ветка git / процесс, при этом заголовки вида `[agy] <folder> ...`, `[codex] ...`, `[claude] ...` теперь распознаются `isGenericTitle` как служебные заглушки, а не пользовательское имя.
- **Читаемость в узких строках сайдбара:**
  - В строках радара («Возможные сессии», «Другие сессии на Mac») и в `WorkspacePodTerminalRowView` убираем дублирующий текстовый префикс `agy · ` / `[agy] ` из основной строки, когда есть понятное название задачи — тег агента (`agy` / `codex` / `claude`) показывается компактным микро-чипом или в подстроке статуса, освобождая полную ширину под русское название задачи.

### 9. Явные визуальные разделения интерфейса (`HTColors`, `HTSplitView`, сайдбар и `Split`/`Swarm`)
- **Сохранение палитры `islands-dark` / `islands-light`:** базовые 4-ступенчатые hex-значения (`#0e1014`, `#16181e`, `#1c1f26`, `#111318`) не меняются, чтобы не нарушать контракт `islands-design-system`. Контраст достигается за счёт правильного использования ступеней лестницы и прозрачности границ/разделителей:
  - **`HTColors` (dark / light):**
    - `islandBorder`: `white @ 0.16` / `black @ 0.14` (было `0.08` / `0.10`)
    - `panelBorder`: `white @ 0.20` / `black @ 0.16` (было `0.10` / `0.11`)
    - `hairline`: `white @ 0.15` / `black @ 0.13` (было `0.08` / `0.09`)
    - `pillBorder`: `white @ 0.17` / `black @ 0.14` (было `0.09` / `0.10`)
    - `focusBorder`: `white @ 0.30` / `black @ 0.26` (было `0.18` / `0.20`)
    - Новый `strongDivider`: `white @ 0.24` / `black @ 0.20` для главных границ секций и сплиттеров.
  - **`HTSplitView` (`HTChromeControls.swift`):**
    - Переопределяет `drawDivider(in:)` + отслеживает hover/drag: в покое рисует заметную линию `strongDivider` и приглушённую центрированную ручку-пилюлю (`28×3pt` для горизонтального / `3×28pt` для вертикального сплита), а при наведении и перетаскивании подсвечивает линию и ручку в `HTColors.accent`.
    - Применяется во всех ключевых стыках: `Workspaces` ↔ `Git` в левом сайдбаре, левый сайдбар ↔ центр, центр ↔ правый `Stage`, центр ↔ нижний `Git Log`.
  - **Сайдбар (`LeftSidebarViewController`, `WorkspacePodCardView`, `WorkspacePodTerminalRowView`):**
    - Шапки секций `Workspaces` и `Git` получают слегка приподнятый фон (`.islandElevated` / `white @ 0.04`) + чёткую нижнюю линию `hairline`, чтобы две секции сразу отделялись визуально.
    - `WorkspacePodCardView` переводится с `.islandSurface` на `.islandElevated` (`#1c1f26` поверх `#16181e` сайдбара в dark и `#f5f6f9` поверх `#ffffff` в light), получает чёткую `1pt` рамку `islandBorder` в покое и **`1.5pt` акцентную рамку (`accent @ 0.72`) + мягкую тонировку шапки** у активного воркспейса, плюс внутренний `1pt` разделитель под заголовком раскрытой карточки.
    - Между соседними строками терминалов (`WorkspacePodTerminalRowView`) рисуется аккуратный `1pt` внутренний контур/разделитель; активная строка выделяется `2.5pt` левой акцентной полосой + `1.5pt` рамкой `accent @ 0.70` + `selectionSurface`, видимый слот в `Split`/`Swarm` — `1pt` рамкой `accent @ 0.42` + бейджем слота.
    - Перед подсекцией «Возможные сессии (N)» ставится явный `1pt` разделитель `hairline` и `6pt` отступ; строки радара получают более заметный контур на `terminalWell` фоне.
  - **`Split` / `Swarm` и шапка терминала (`DeckTerminalSlotView`, `MainAreaViewController`, `TerminalTabContentView`):**
    - Сфокусированный слот в `Split`/`Swarm` получает **`1.5pt` акцентную рамку (`accent @ 0.75`)** и приподнятую шапку с лёгким оттенком акцента; несфокусированные — чёткую `1pt` `panelBorder` на `8pt` зазоре `canvasFrame`.
    - Под таб-баром и контекстной полосой терминала (`Local • Готов, ждёт задачу`) используется обновлённый `HTColors.hairline` (`0.15`), чётко отделяющий хром от поля Ghostty.

## Risks / Trade-offs

- **[Риск] Чтение `transcript.jsonl` для активных `agy`-сессий может задеть большой файл истории** → **Митигация:** строго ограниченное чтение (`head 16 KB` + `tail 24 KB` через `FileHandle.seek`) плюс кэширование по `(URL, mtime, fileSize)` делает повторные сканы мгновенными и независимыми от полного размера транскрипта.
- **[Риск] Слишком контрастные рамки могут сделать интерфейс «клетчатым»** → **Митигация:** сохраняется принцип 90/8/2 (основная площадь — нейтральные поверхности без шума), акцентный цвет применяется только на активном воркспейсе, сфокусированной панели `Split`/`Swarm` и hover-состоянии сплиттера; все цвета динамические и проверены для dark и light тем.

- **[Риск] Совместное редактирование одного проекта в Dev и Release одновременно может создать неожиданный порядок воркспейсов** → **Митигация:** детерминированный merge под `flock` сохраняет локальный порядок открытого окна, добавляя только отсутствующие воркспейсы/вкладки с диска, а при закрытии неактивного окна без локальных правок запрещается перезаписывать более свежую ревизию диска.
- **[Риск] Временная копия `conversation_summaries.db` + `-wal` может сработать в момент частичной записи `agy`** → **Митигация:** копирование происходит только при ошибке обычного `SQLITE_OPEN_READONLY` (когда `agy` уже закрыл `-shm`), ограничено размером 16 MB, выполняется в изолированном временном каталоге с `defer`-удалением, и при любой ошибке SQLite немедленно откатывается к `?mode=ro&immutable=1`.
- **[Риск] Сканирование до 200 записей Codex/Claude JSONL каждые 5 секунд может нагрузить диск** → **Митигация:** in-memory кэш по `(URL, mtime, fileSize)` делает повторные сканы O(stat) без чтения содержимого неизменённых `.jsonl` файлов.
- **[Риск] Несколько живых процессов `agy` без `--conversation` в одной папке (`gigadude-sdk` сейчас имеет 3 живых процесса `agy`) нельзя на 100% точно соотнести с UUID без поддержки со стороны самого CLI** → **Митигация:** для терминалов, запущенных внутри другого инстанса Hammertime, точный `sessionID` передаётся через `LiveInstanceSessionRegistry`; для внешних bare-процессов детерминированный 2-проходный матчинг (приоритет `RUNNING` + свежий `lastActivityAt` + стабильный порядок PID) убирает «прыгающие» заголовки и даёт воспроизводимый результат.
- **[Риск] Откат при неожиданных проблемах после миграции** → **Митигация:** автоматический timestamped бэкап в `~/Library/Application Support/Hammertime/backups/pre-dev-merge-<timestamp>/`, нетронутая исходная папка `Hammertime-Dev/` и флаг `--isolated-dev` позволяют мгновенно вернуться к изолированному режиму без потери данных.

## Migration Plan

1. Реализовать и покрыть тестами (`swift test`) новые сервисы в `HammertimeCore` (`DevReleaseStoreMigrator`, `SharedUIStateStore`, расширенный `HammertimeProjectStore`, `LiveInstanceSessionRegistry`, улучшенные `AgentSessionStoreScanner` и `SessionRadarEngine`).
2. Интегрировать общее хранилище, миграцию, reload при активации окна, публикацию живого манифеста и секцию «Другие сессии на Mac» в `HammertimeApp`.
3. Проверить `swift build` (0 warnings) и `swift test` (все тесты зелёные).
4. По отдельному запросу пользователя пересобрать и установить обновлённые `Hammertime-Dev.app` и `/Applications/Hammertime.app` (что также доставит уже закоммиченные правки `3d7e3ca`) и проверить:
   - создание бэкапа в `~/Library/Application Support/Hammertime/backups/`;
   - объединение проектов `19089726` из Dev и Release без потери воркспейсов;
   - закрытие Dev → открытие Release с сохранением терминалов;
   - отображение всех живых/недавних сессий (включая `HT Dev` / `HT` и «Другие сессии на Mac»).
