# Proposal

## Why

Сейчас в Hammertime списки воркспейсов и терминалов разнесены в две отдельные секции сайдбара (`Workspaces` и `Terminals`), из-за чего дублируются имена папок, теряется визуальная связь «проект → запущенные агенты» и легко пропустить ждущего агента в другом проекте. Одновременно готовые примитивы 90/8/2 Islands из `Sources/HammertimeApp/DesignSystem/` ещё не смонтированы в главное окно, несколько однотипных агентов сливаются под одинаковыми заголовками, а работа с 2–4 параллельными терминалами требует ручного построения сплитов. Объединение сайдбара в **карточки-контейнеры (Workspace Pods)** и перевод оболочки окна на **Terminal-First Islands Shell** устраняет визуальный шум и превращает главное окно в удобный пульт управления CLI-агентами.

## What Changes

- **Объединённый левый сайдбар в стиле «Карточки-контейнеры (Workspace Pods)»**:
  - Объединение отдельных секций `Workspaces` и `Terminals` в единую секцию **Workspaces** (в `ToolRailView` остаётся одна иконка `Workspaces` со значком внимания при скрытом сайдбаре и одна иконка `Git`; `Cmd+2` фокусирует объединённую секцию).
  - Представление каждого воркспейса в виде скруглённой тактильной карточки-контейнера (`HTIslandView`-эстетика): заголовок с иконкой папки, названием, текущей веткой Git, ховер-кнопками (`+` новый терминал, иконка запуска агента, шеврон сворачивания) и телом со списком терминалов и их сабагентов (либо компактным пустым состоянием с кнопкой `+ Терминал`).
  - Интерактивное сворачивание карточек с сохранением состояния (`collapsedWorkspaceIDs`): свёрнутая карточка отображает живые кликабельные чипы статуса (`! N` для ошибок, `? N` для `needsInput`, `● N` для активных, либо нейтральный счётчик); клик по чипу раскрывает карточку и фокусирует приоритетный терминал.
  - Обратно-совместимая миграция сохранённых проектов (`HammertimeProject`): старые снимки с раздельной секцией `terminals` мягко объединяют доли высоты в секцию `workspaces` без потери открытых вкладок и терминалов.
- **3-слойный умный Title сессий и живой тикер**:
  - Каскадное вычисление смыслового заголовка терминала (`TerminalSmartTitleResolver` в `HammertimeCore`): явное ручное имя (`manualTitle`, задаётся пользователем через переименование) → краткий summary задачи из хука `AgentSessionState` → активная ветка/контекст → имя процесса/базовый заголовок терминала.
  - Живой тикер второй строки (активный инструмент / `attentionReason` с семантической подсветкой), фиксированный индикатор `HTStatusDotView` (`6pt`) и ховер-кнопка `Split` для мгновенного открытия второго терминала рядом, плюс зарезервированный слот под чип изоляции `WT / Local` (для `worktree-orchestrator`).
- **Пересборка главного окна на 90/8/2 Islands Shell и режимы сцены**:
  - Оформление главного окна поверх `HTColors.canvasFrame` со скруглёнными островами (`HTIslandView`, радиус `11pt`, граница `1pt`) для сайдбара, центральной сцены и нижнего дока `Git Log Tree`, с мгновенным обновлением при смене темы.
  - Компактный верхний тулбар окна (`MainShellToolbarView`) в области titlebar:
    - переключатель режимов центральной сцены `HTSegmentedPillView`: **`Terminal`** (основная сцена), **`Split`** (1×2 два терминала рядом), **`Swarm`** (сетка 2×2 до 4 терминалов одновременно);
    - глобальный маяк внимания **`N Input`** (`HTActionButton(.attention)`), синхронизированный с `Cmd+J` (`jumpToNextAttentionTerminal`) — прыгает к ждущему агенту и автоматически раскрывает его свёрнутую карточку;
    - быстрые кнопки `Git Log` (`Cmd+Shift+9`), Command Palette (`Cmd+Shift+P`) и точка расширения для кнопки `Stage` (для `right-stage-panel`).
- **Вне скоупа**:
  - Создание/управление `git worktree`, модалка `+ Agent` с выбором `WT / Local` и вынос локальной сессии в worktree (`worktree-orchestrator`).
  - Выезжающая правая панель `Stage` и `WKWebView` браузер (`right-stage-panel`).

## Capabilities

### New Capabilities
- `unified-sidebar-and-islands-shell`: Объединённый сайдбар Workspaces + Terminals в формате карточек-контейнеров (Workspace Pods), 3-слойные умные заголовки терминальных сессий и островная оболочка окна (90/8/2 Islands) с режимами `Terminal / Split / Swarm` и глобальным маяком внимания.

### Modified Capabilities
<!-- Требования `islands-design-system` и `app-identity-and-cli` не меняются; новый shell выступает потребителем существующих `HT*`-примитивов и палитр. -->

## Impact

- **`Sources/HammertimeCore/Workspace/`**: расширение `TerminalSession` (`manualTitle: String?`), новый `TerminalSmartTitleResolver.swift`, сохранение `collapsedWorkspaceIDs` и миграция `SidebarSection.terminals` в `AppWorkspaceState.swift` и `ProjectStore.swift`, модель режима сцены `MainStageLayoutMode` (`.terminal`, `.split`, `.swarm`).
- **`Sources/HammertimeApp/Sidebar/`**: новые файлы `WorkspacePodCardView.swift`, `WorkspacePodsListViewController.swift` (вынос и замена раздельных списков из `LeftSidebarViewController.swift` для снижения размера god-файла).
- **`Sources/HammertimeApp/Shell/`**: новые файлы `MainShellToolbarView.swift`, `TerminalSwarmGridViewController.swift`, островная обёртка контейнеров окна.
- **Интеграция в `Sources/HammertimeApp/`**: упрощение `ToolRailView.swift` (одна объединённая кнопка Workspaces с бейджем внимания + Git), обновление `LeftSidebarViewController.swift` (остаётся 2 секции: объединённые `Workspaces` и `Git`), интеграция тулбара и режимов сцены в `AppMain.swift` и `MainAreaViewController.swift`, обновление `KeymapsWindowController.swift`.
- **`Tests/HammertimeCoreTests/`**: новые юнит-тесты `TerminalSmartTitleTests.swift` и тесты миграции `ProjectStore` / режимов `MainStageLayoutMode`.
- **Документация и контракты**: обновление `Sources/HammertimeCore/AGENTS.md`, `Sources/HammertimeApp/AGENTS.md`, `docs/ARCHITECTURE.md`.
