# Tasks

## 1. Закрытие сплит-панелей и многовкладочный Right Stage с поддержкой `Files`

- [x] 1.1 Добавить `MainPaneNode.closeGroup(id:)` и `WorkspaceContext.closeGroup(id:)` в `Sources/HammertimeCore/Workspace/AppWorkspaceState.swift`, а также чистую модель вкладок `StageTabStripState` в `HammertimeCore` (добавление, дедупликация, закрытие, выбор соседа, закрытие остальных/всех); подтвердить юнит-тестами в `HammertimeCoreTests` (`swift test --filter HammertimeCore`).
- [x] 1.2 Добавить кнопку закрытия панели `×` в заголовок `MainTabGroupViewController` (при `totalGroups > 1`), обработчик `closeGroup(id:)` с подтверждением для dirty-файлов и живых терминалов, закрытие пустой панели по `⌘W` в `AppMain.swift` и адаптивный неперекрывающий `MainEmptyStateView` (клиппинг `masksToBounds = true` + вертикальная раскладка при узкой панели); проверить сборкой `swift build`.
- [x] 1.3 Перевести `RightStagePanelViewController` на закрываемые вкладки (`StageTabPillView` с `×` и контекстным меню, кнопка `+`, sub-bar `Diff | Source` для файловых вкладок, сохранение ленивого `WKWebView`), добавить тип вкладки `.projectTree` (`Files`) с живым `ProjectTreeViewController` и пробросить дроп/меню `Open in Right Stage` для `Files` в `MainAreaViewController`, `StageDragAndDrop` и `AppMain.swift`; обновить контракты в `Sources/HammertimeCore/AGENTS.md` и `Sources/HammertimeApp/AGENTS.md`, проверить сборкой `swift build`.

## 2. Исправление Side-by-Side (`Split`/`Swarm`) и индикация открытых терминалов слева

- [x] 2.1 Добавить единый резолвер видимых слотов `AppWorkspaceState.visibleStageTerminalSlots()` (и `StageTerminalSlotBadge`) в `Sources/HammertimeCore/Workspace/AppWorkspaceState.swift`, корректно покрывающий `.split` (`Слева`/`Справа`), `.swarm` (`1`–`4`) и мульти-сплит `.terminal` (`Панель 1`/`2`), и покрыть его тестами в `HammertimeCoreTests` (`swift test --filter HammertimeCore`).
- [x] 2.2 Починить репарентинг в `MainAreaViewController.borrowTerminalView` и `TerminalStageDeckViewController` (`terminalView.isHidden = false` и `setSurfaceActive(true)` при заимствовании, стабильный выбор пары в `openTerminalInSplitMode` и `focusTerminalWork` без перестановки уже открытых слотов); проверить сборкой `swift build`.
- [x] 2.3 Перевести `WorkspacePodsListViewController` и `WorkspacePodTerminalRowView` на `visibleStageTerminalSlots()` с явными бейджами слотов (`Слева`/`Справа`/`1`–`4`/`П1`) и акцентным индикатором фокуса, а в `WorkspacePodCardView` исправить наложение длинного имени ветки на hover-иконки (`+`, `🤖`); обновить `Sources/HammertimeApp/AGENTS.md` и проверить сборкой `swift build`.

## 3. Надёжность, сворачивание и сортировка «Возможных сессий» (Live CLI Session Radar)

- [x] 3.1 Добавить в `AgentSessionStoreScanner.swift` read-only fallback на SQLite URI `?mode=ro&immutable=1` при ошибке `prepare` на WAL-базе `agy` без `-shm`, фильтрацию внутренних субагентов (`nesting_depth == 0`) и `max(last_modified_time, last_user_input_time)`, рекурсивный обход `~/.codex/sessions/` по `mtime`, расширить окно по умолчанию до 7 дней и добавить дни в `formatRussianAge`; покрыть WAL-fallback и старую папку Codex с новым `mtime` тестами в `SessionRadarTests` (`swift test --filter SessionRadar`).
- [x] 3.2 Обновить сортировку в `SessionRadarEngine.aggregate` строго по `lastActivityAt` по убыванию (с актуальным временем для активных живых процессов), ограничить матчинг домашней папки (`~`) в `WorkspacePathMatcher` только точным совпадением `cwd == ~` (не поглощая вложенные репозитории), заменить липкий `isRadarScanning` в `AppMain.swift` на поколение `radarScanGeneration` и запускать `refreshSessionRadar(force: true)` при смене проекта/воркспейса; подтвердить тестами сортировки и домашнего каталога в `SessionRadarTests`.
- [x] 3.3 Переименовать подсекцию в `WorkspacePodCardView` в «Возможные сессии (N)», сделать её сворачиваемой/разворачиваемой по клику с сохранением состояния в `UserDefaults`, сохранить доступность `+ Терминал` при отсутствии открытых терминалов, добавить явную кнопку закрытия `×` и гарантированное закрытие по `Esc`/`⌘W` (при любом фокусе внутри панели) в `SessionRadarHUDController`, `QuickOpenPanelController`, `FindInFilesPanelController` и `CommandPalettePanelController`, и обновить `Sources/HammertimeCore/AGENTS.md` / `Sources/HammertimeApp/AGENTS.md`; проверить сборкой `swift build`.

## 4. Восстановление терминалов и агентских сессий («молотилок») после перезапуска

- [x] 4.1 Расширить `TerminalSession` (`lastInteractedAt`, `restoredMetadata`), `SavedTabItem.Kind` (`.terminal(SavedTerminalSession)`), `HammertimeProject` (`stageLayoutMode`, `secondarySplitTerminalID`) и `HammertimeConfig` / `HammertimeConfigWriter` (`session_restore_mode = "prompt" | "auto"`) с полной обратной совместимостью старых JSON и TOML; покрыть round-trip и декодирование legacy-снапшотов тестами в `ProjectStoreTests` и `HammertimeCoreTests` (`swift test --filter ProjectStore`).
- [x] 4.2 Реализовать в `MacOSProcessScanner` / `SessionRadarEngine` и `AppMain.swift` сбор живых метаданных терминалов (живой `cwd`, `manualTitle`, worktree, `agentKind` и уникальный `resumeSessionID` по каскаду: `initialCommand` → дочерние процессы текущего PID → хуки → уникальное сопоставление со стором) с debounced сохранением в процессе работы и синхронным flush при выходе.
- [x] 4.3 Реализовать в `TerminalTabContentView`, `MainAreaViewController`, `SettingsWindowController` и `AppMain.swift` восстановление терминальных вкладок на старте (режим по умолчанию `prompt`: вкладки, имена, worktree и `Split`/`Swarm` на месте, внутри карточка `▶ Продолжить сессию` / `>_ Открыть shell` + баннер `▶ Восстановить все (N)`; режим `auto` в `Settings → General`: автоматический запуск `resume` с валидацией ID и безопасным fallback при удалённом worktree); обновить `Sources/HammertimeCore/AGENTS.md` и `Sources/HammertimeApp/AGENTS.md`.

## 5. Интеграционная проверка

- [x] 5.1 Прогнать полный `swift build` (0 warning'ов) и полный `swift test` (все сьюты зелёные), при необходимости собрать `dist/Hammertime-Dev.app` и проверить сценарии Stage/Split/Radar/Restore вживую.

## Workflow follow-up

- После `apply`, проверок и ревью диффа выполнить `openspec verify` и заархивировать change с синхронизацией delta-спек в `openspec/specs/`.
