# islands-design-system Specification

## Purpose

Определяет трёхслойную дизайн-систему **90/8/2 Islands** для Hammertime: 4-ступенчатую модель поверхностей и семантические сигналы в ядре, встроенные светлый и тёмный пресеты по умолчанию с обратной совместимостью кастомных тем и набор переиспользуемых AppKit-примитивов с живым обновлением оформления.

## Requirements

### Requirement: Four-Step Surface Luminance Ladder and Semantic Signals

Модель цветовой палитры SHALL определять 4-ступенчатую лестницу поверхностей (`canvasFrame`, `islandSurface`, `islandElevated`, `terminalWell`), цвет выделения поверхности (`selectionSurface`) и 3 семантических сигнала (`signalAttention`, `signalError`, `signalLive`), поддерживая визуальное соотношение 90% нейтральных поверхностей, 8% структурированной хромировки и 2% акцентов.

#### Scenario: Built-in Islands Dark and Islands Light presets expose distinct surface steps
- **WHEN** приложение резолвит палитру для встроенного пресета `islands-dark` или `islands-light`
- **THEN** палитра предоставляет валидные hex-цвета для всех 4 ступеней поверхности, где `canvasFrame`, `islandSurface`, `islandElevated` и `terminalWell` образуют согласованный контрастный профиль (в `islands-dark`: `#0e1014`, `#16181e`, `#1c1f26`, `#111318`, акцент `#528bff`; в `islands-light`: `#e5e8ee`, `#ffffff`, `#f5f6f9`, `#fafbfc`, акцент `#2f66d0`), а сигнальные токены `signalAttention`, `signalError` и `signalLive` определены явно

#### Scenario: Default system, dark, and light themes use Islands palettes
- **WHEN** в конфигурации выбрана тема `system`, `dark` или `light` без стороннего пресета
- **THEN** для тёмного системного оформления применяются токены `islands-dark`, а для светлого — токены `islands-light`

### Requirement: Backward-Compatible Surface Derivation for Existing and Custom Themes

Для всех существующих встроенных пресетов (`ayu-dark`, `tokyo-night`, `catppuccin-*`, `gruvbox-dark`, `nord`, `solarized-light`), пользовательских `[[themes]]` в TOML и тем Ghostty система SHALL детерминированно вычислять отсутствующие поля лестницы поверхностей и семантических сигналов из базовых цветов палитры.

#### Scenario: Custom TOML theme specifying only legacy color fields
- **WHEN** пользователь объявляет `[[themes]]` в `config.toml` или `.hammertime.toml` только с полями `id`, `name` и `background` (без новых полей `canvas_frame`, `island_surface`, `island_elevated`, `terminal_well`, `signal_*`)
- **THEN** загрузчик без ошибок формирует полную палитру, детерминированно выводя все 4 поверхности и 3 семантических сигнала с учётом светлой или тёмной ориентации `background`

#### Scenario: Custom TOML theme overriding explicit Islands surface tokens
- **WHEN** пользователь явно указывает `canvas_frame`, `island_surface`, `island_elevated`, `terminal_well` или `signal_attention` в `[[themes]]`
- **THEN** итоговая палитра использует переданные валидные hex-значения вместо вычисленных по умолчанию

#### Scenario: Theme precedence across built-in, plugin, global, and project layers
- **WHEN** доступны встроенные пресеты (`islands-dark`, `islands-light`, `hammer-forge` и классические пресеты), темы плагинов, глобальные `[[themes]]`, проектные `[[themes]]` и тема Ghostty
- **THEN** список доступных тем и разрешение активной палитры сохраняют порядок приоритета: встроенные пресеты -> глобальные плагины -> глобальный конфиг -> проектные плагины -> проектный конфиг, с откатом на Ghostty при выборе `theme = "ghostty"`

### Requirement: Reusable Islands UI Primitives

Слой дизайн-системы приложения SHALL предоставлять переиспользуемые AppKit-примитивы для «островной» композиции с чёткими, легко различимыми границами островов, сплиттеров, карточек воркспейсов, строк терминалов и панелей `Split`/`Swarm` (радиус острова `11pt`, динамические контрастные рамки, чип изоляции `WT`/`Local`, индикатор статуса `6pt`, сегментированный переключатель и кнопки ролей), сохраняя 4-ступенчатые hex-поверхности встроенных палитр.

#### Scenario: Isolation chip visually distinguishes Worktree and Local modes
- **WHEN** чип изоляции отображает режим `worktree` vs режим `local`
- **THEN** для `worktree` используется акцентная заливка/обводка (сплошная рамка и метка `WT`), а для `local` — нейтральная поверхность с пунктирной обводкой и меткой `Local`, позволяя различить режим даже без восприятия цвета

#### Scenario: Status indicator reflects agent activity without layout jitter
- **WHEN** состояние индикатора переключается между `idle`, `running`, `attention` и `error`
- **THEN** индикатор сохраняет фиксированную геометрию (`6pt`), применяет соответствующий семантический токен (`textTertiary`, `signalLive`, `signalAttention`, `signalError`) и включает мягкую анимацию прозрачности только в активных состояниях с уважением к системной настройке уменьшения движения (`accessibilityDisplayShouldReduceMotion`)

#### Scenario: Action button enforces role hierarchy
- **WHEN** отображаются кнопки с ролями `neutral`, `primary`, `accent` и `attention`
- **THEN** каждая роль использует детерминированный набор цветов фона, границы и текста из текущей палитры и обновляет hover/pressed-состояние без жёстко зашитых констант

#### Scenario: Clear visual separation between major panels and sidebar sections
- **WHEN** пользователь работает в окне Hammertime в тёмной или светлой теме с открытым сайдбаром (`Workspaces` и `Git`), главным окном, правым `Stage` или нижним `Git Log`
- **THEN** границы островов, разделители сплиттеров (включая границу между `Workspaces` и `Git` с ручкой-пилюлей и подсветкой акцентом при наведении/перетаскивании) и шапки секций SHALL иметь повышенный читаемый контраст, позволяющий мгновенно отличать области интерфейса друг от друга

#### Scenario: Distinct workspace cards, terminal rows, and radar divider inside sidebar
- **WHEN** в сайдбаре `Workspaces` отображаются несколько карточек проектов, несколько строк терминалов внутри карточки и подсекция «Возможные сессии»
- **THEN** карточки воркспейсов SHALL визуально отделяться от фона сайдбара повышенной ступенью поверхности и рамкой (с усиленным акцентным контуром у активного воркспейса), строки терминалов — явным разделителем и выраженным выделением активного/видимого слота, а переход к подсекции «Возможные сессии» — заметной горизонтальной линией с отступом

#### Scenario: Clear focus boundary in Split, Swarm, and terminal chrome
- **WHEN** открыты 2+ терминала в режиме `Split` или `Swarm`, либо активна одиночная вкладка терминала с таб-баром и контекстной полосой
- **THEN** сфокусированная панель `Split`/`Swarm` SHALL выделяться акцентным контуром и шапкой относительно несфокусированных панелей на контрастном зазоре `canvasFrame`, а таб-бар и контекстная полоса — чёткой горизонтальной границей перед полем терминала

### Requirement: Live Theme Refresh Without Restart

Все UI-примитивы дизайн-системы и подписанные контейнеры окна SHALL обновлять цвета поверхностей, рамок, текста и CALayer-слоёв немедленно при смене темы в конфиге или переключении системного оформления macOS Dark/Light без перезапуска приложения.

#### Scenario: Switching theme preset at runtime updates mounted primitives
- **WHEN** пользователь переключает активную тему (например, с `islands-dark` на `islands-light` или `hammer-forge`) при открытом окне приложения
- **THEN** все смонтированные `HT*`-примитивы и корневые поверхности окна пересчитывают `CGColor`/динамические цвета под актуальную палитру и `effectiveAppearance` в текущем цикле отрисовки без пересоздания окна

#### Scenario: System appearance change updates dynamic hairline borders
- **WHEN** выбрана тема `system` и macOS переключается между Dark Mode и Light Mode
- **THEN** все островные контейнеры и примитивы обновляют фоны и `1pt` hairline-границы в `viewDidChangeEffectiveAppearance` в соответствии с новым системным оформлением
