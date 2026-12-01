# Design

## Context

Мотивация и границы описаны в [proposal.md](proposal.md), поведенческий контракт — в [specs/unified-sidebar-and-islands-shell/spec.md](specs/unified-sidebar-and-islands-shell/spec.md).

Текущее состояние:
- `Sources/HammertimeApp/DesignSystem/` уже предоставляет `HTIslandView`, `HTStatusDotView`, `HTSegmentedPillView`, `HTActionButton`, `HTColors` (4 ступени `canvasFrame` / `islandSurface` / `islandElevated` / `terminalWell` + 3 сигнала) и `HTThemeRefreshable`.
- `LeftSidebarViewController.swift` (~2.7k LOC) сейчас держит три раздельных секции (`workspaces`, `terminals`, `git`) с отдельными таблицами `workspacesTableView` и `terminalsTableView`.
- `ToolRailView.swift` отображает 4 навигационные иконки (`Project`, `Workspaces`, `Terminals`, `Git`) и `Search`.
- `AppWorkspaceState.swift` и `HammertimeProject` (`ProjectStore.swift`) сохраняют `visibleSections: [SidebarSection]` и `sectionHeightRatios: [String: Double]`, а `TerminalSession` (`WorkspaceState.swift`) хранит `title`, `workingDirectory`, `foregroundProcess`, `activity`, `agentState`.
- Хоткей `Cmd+J` (`jumpToNextAttentionTerminal`) уже подключён в меню `Terminal` (`AppMain.swift:1474`).
- Предшествующий change `git-log-tree` вводит `MainWorkspaceHostViewController` (вертикальный `HTSplitView` над `MainAreaViewController` + `GitLogDockViewController` + полоса `28pt`).

## Goals / Non-Goals

**Goals:**
- Реализовать выбранный пользователем дизайн **Карточки-контейнеры (Workspace Pods)** (`research/workspace-terminals-sidebar/concepts.html`, Вариант 2) нативно в AppKit с плавной прокруткой и нулевым визуальным джиттером.
- Разгрузить `LeftSidebarViewController.swift`, вынеся карточки-контейнеры и строки терминалов в отдельные контроллеры/вьюхи в `Sources/HammertimeApp/Sidebar/`.
- Смонтировать `HTIslandView` и верхний `MainShellToolbarView` в главное окно так, чтобы переключение `Terminal / Split / Swarm` переиспользовало существующие `TerminalTabContentView` без перезапуска PTY.
- Подготовить чистые слоты расширения для `worktree-orchestrator` (чип `HTIsolationChipView` и фильтр `Все / WT / Local` в шапке секции Workspaces) и `right-stage-panel` (кнопка `Stage` в `MainShellToolbarView`).

**Non-Goals:**
- Удаление многовкладочного редактора файлов/диффов из `MainAreaViewController`: режим `Terminal` сохраняет полноценную работу вкладок `.file`, `.diff`, `.projectTree`, `.terminal` внутри `MainAreaViewController`, а `Split`/`Swarm` представляют собой быстрые терминальные раскладки поверх существующих терминальных сессий.
- Изменение протоколов хуков `Claude` / `Agy` / `Codex` (используем существующий `AgentSessionState`).

## Decisions

### 1. Реализация «Карточек-контейнеров» (`Sources/HammertimeApp/Sidebar/`)

- Создаём `WorkspacePodsListViewController` + `WorkspacePodCardView` + `WorkspacePodTerminalRowView`:
  - Внутренняя вёрстка строится на `NSScrollView` + вертикальном `NSStackView` карточек (при типичном числе 1–12 воркспейсов на проект `NSStackView` с переиспользованием вьюх по `workspace.id` даёт идеальные скруглённые границы `HTIslandView`, плавное сворачивание, отсутствие хаков `NSTableRowView` для межкартoчных отступов и нативный Auto Layout переменной высоты).
  - Каждая `WorkspacePodCardView` наследует/оборачивает `HTIslandView(surface: .islandElevated)` для активного воркспейса с акцентной hairline-обводкой или `.islandSurface` для неактивных.
  - **Заголовок карточки (`34pt`)**:
    - слева: иконка папки (закрытая/открытая), название воркспейса, компактный моноширинный тег ветки;
    - справа в покое: при свёрнутой карточке — кликабельные чипы (`! N` error, `? N` needsInput, `● N` working, или нейтральный счётчик); при раскрытой — спокойный счётчик терминалов + шеврон;
    - справа при hover (`NSTrackingArea`): кнопки `+` (новый терминал), иконка агента (pop-up меню `activeConfig.agents`) и шеврон.
  - **Тело карточки**: список `WorkspacePodTerminalRowView` + вложенные строки `AgentSubagentState` (если развёрнуты); при 0 терминалах — строка `Нет терминалов` + компактная кнопка `+ Терминал`.
  - **Диффинг обновлений**: `WorkspacePodsListViewController` обновляет карточки и строки по `UUID` на месте (без уничтожения и пересоздания `NSView` при тиках таймеров или смене статуса), чтобы сохранялись hover-состояния и скролл.
  - **Слот под `worktree-orchestrator`**: в шапке секции `Workspaces` закладывается контейнер `headerFilterAccessoryView`, а в `WorkspacePodTerminalRowView` — опциональный слот `isolationAccessorySlot` слева от имени агента/тикера.

### 2. Модель 3-слойного умного заголовка (`TerminalSmartTitleResolver` в `HammertimeCore`)

- Добавляем в `TerminalSession` поле `public var manualTitle: String? = nil` (персистится в `SavedTerminalTab` / `ProjectStore`, при декодировании старых файлов `nil`).
- Создаём чистую функцию `TerminalSmartTitleResolver.resolve(session:branchName:)` в `Sources/HammertimeCore/Workspace/TerminalSmartTitleResolver.swift`, возвращающую `TerminalDisplayPresentation`:
  - `primaryTitle: String` (каскад: trimmed `manualTitle` → нормализованный и усечённый до 48 символов `agentState.currentTask` → ветка `branchName`, если она не совпадает с дефолтной `main`/`master` и заголовок шаблонный → `foregroundProcess` / `session.title`).
  - `tickerText: String?` (`agentState.attentionReason` при `.needsInput`/`.error`, иначе активный инструмент/статус или длительность).
  - `severity: TerminalBadgeSeverity` (`.error`, `.attention`, `.working`, `.done`, `.idle`).
- Ручное переименование вызывается из контекстного меню строки (`Rename Session...` через `HammertimeNamePrompt`, пустая строка сбрасывает `manualTitle = nil`).

### 3. Режимы центральной сцены (`Terminal` / `Split` / `Swarm`) без перезапуска PTY

- В `AppWorkspaceState` добавляем `stageLayoutMode: MainStageLayoutMode` (`.terminal`, `.split`, `.swarm`) и `secondarySplitTerminalID: UUID?`.
- **Критическое архитектурное решение (сохранение живых Ghostty PTY)**:
  - `MainAreaViewController` уже владеет пулом смонтированных `TerminalTabContentView` по `tabID` (кешированные NSView поверх `TerminalControllerPool`).
  - Чтобы переключение `Terminal ↔ Split ↔ Swarm` **никогда не убивало и не пересоздавало PTY**, создаём `TerminalStageDeckViewController` (в `Sources/HammertimeApp/Shell/`), который заимствует (`reparent`) уже существующие `TerminalTabContentView` из пула `MainAreaViewController` в 2-колоночный `HTSplitView` (`Split`, 1×2) или сетку `2×2` (`Swarm`, до 4 приоритетных терминалов из активного проекта: сначала активный, затем `needsInput`/`error`, затем `working`, затем последние открытые) и возвращает их обратно при выходе в `.terminal`.
  - В `Swarm` у каждой ячейки 2×2 есть компактная шапка (`28pt`) с `HTStatusDotView`, `primaryTitle` и кнопкой фокуса/разворота в `Terminal`; клик внутрь ячейки передаёт first responder её `GhosttyTerminal`.
  - При нажатии ховер-кнопки `Split` на строке терминала `T` в сайдбаре: если `T` не совпадает с активным терминалом `A`, режим переходит в `.split` с парой `(A, T)`; если `T == A`, подбирается ближайший другой открытый терминал.

### 4. Верхний тулбар (`MainShellToolbarView`) и 90/8/2 Islands компоновка

- `RootContainerViewController` переходит на `HTColors.canvasFrame` фон и раскладку:
  - Верхняя полоса `MainShellToolbarView` (`38pt`, отступ слева `76pt` под macOS traffic lights, фон `canvasFrame`, draggable через `HTTitlebarDragView`):
    - слева: компактный бренд-значок Hammertime + имя текущего проекта;
    - по центру: `HTSegmentedPillView` (`Terminal` | `Split` | `Swarm`);
    - справа: условная кнопка маяка `HTActionButton(.attention)` (`N Input · ⌘J`), слот под будущую кнопку `Stage`, кнопка `Git Log` (`⌘⇧9`), кнопка Command Palette (`⌘⇧P`).
  - Ниже тулбара с отступом `6pt` по краям и между островами:
    - слева `ToolRailView` (упрощён до `Workspaces`, `Git`, `Project`, `Search`, `+ Terminal`, `+ Agent`);
    - `HTIslandView(.islandSurface)` вокруг `LeftSidebarViewController` (2 секции: `Workspaces` с карточками-контейнерами и `Git`);
    - `HTIslandView(.terminalWell)` вокруг `MainAreaViewController` / `TerminalStageDeckViewController`;
    - `HTIslandView(.islandSurface)` вокруг `GitLogDockViewController` (из change №1).

### 5. Обратная совместимость `SidebarSection` и `ProjectStore`

- `SidebarSection` сохраняет `case terminals` как декодируемый legacy-вариант, но `SidebarSection.activeCases` возвращает `[.workspaces, .git]`.
- В `HammertimeProject.restoreAppState()`:
  - если в `visibleSections` был `.terminals`, он включается в `.workspaces`;
  - если в `sectionHeightRatios` были отдельные доли `.workspaces` и `.terminals`, они складываются в итоговую долю `.workspaces` (нормализованную к `1.0` вместе с `.git`);
  - добавляется опциональное поле `collapsedWorkspaceIDs: [UUID]` (при отсутствии в старом JSON декодируется как `[]`).

## Risks / Trade-offs

- **[Reparenting `NSView` с Metal-слоем Ghostty при переключении `Terminal ↔ Split ↔ Swarm`]** → При перемещении `TerminalTabContentView` между контейнерами вызывается `needsLayout = true` и единичный coalesced resize (без разрушения `TerminalSurface`), чтобы избежать мерцания 0×0. Проверить визуально в dev-сборке с активным CLI-выводом.
- **[Большое число воркспейсов (15+) в `NSStackView` карточек]** → Карточки в свёрнутом состоянии имеют минимальную высоту (`34pt`) и не содержат subviews терминалов (тело карточки не монтируется пока `isCollapsed == true`), что удерживает число вьюх малым даже при 20 воркспейсах.
- **[Конфликт `MainShellToolbarView` с существующей tab-bar высотой `titlebarHeight` в `MainTabGroupViewController`]** → При выносе единого `MainShellToolbarView` в верх окна убираем лишний верхний `titlebarHeight`-отступ внутри `LeftSidebarViewController` и `MainTabGroupViewController`, чтобы не терять вертикальное пространство.
