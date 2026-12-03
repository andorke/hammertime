<p align="center">
  <img src="Packaging/AppIcon.png" width="96" height="96" alt="Иконка Hammertime">
</p>

<h1 align="center">Hammertime</h1>

<p align="center">
  <a href="README.md">English</a> | Русский · <a href="https://andorke.github.io/hammertime/ru/">Сайт</a>
</p>

<p align="center">
  Лёгкая, полностью нативная IDE для macOS 15+ на AppKit и Swift, построенная вокруг CLI AI-агентов: встроенный GPU-ускоренный терминал <a href="https://ghostty.org/">Ghostty</a>, редактор <a href="https://github.com/krzyzanowskim/STTextView">STTextView</a> с подсветкой Tree-sitter, мультиворкспейсы, быстрая клавиатурная навигация и inline-ревью в Git.
</p>

<p align="center">
  <img src="docs/assets/screenshot.png" alt="Скриншот Hammertime">
</p>

## Почему Hammertime

- **Лёгкость и нативность** — 100% нативный стек macOS 15+ на AppKit и Swift без Electron и WebView. Мгновенный запуск, GPU-ускоренный встроенный терминал Ghostty, редактор STTextView с подсветкой синтаксиса Tree-sitter и автоматическая LRU-очистка немодифицированных вкладок.
- **Быстрая и удобная навигация** — всё под рукой с клавиатуры: Quick Open (`⌘⇧O`), выдвижная правая панель Stage (`⌘E` — Diff/Source + нативный `WKWebView` Preview и CLI `hammer open-stage`), недавние и изменённые агентами файлы (`⌘⇧E`), поиск через ripgrep (`⌘⇧F`), Command Palette (`⌘⇧P`), 4-панельный док Git Log Tree (`⌘⇧9`), единый сайдбар Workspace Pods (`⌘2`), режимы `Terminal | Split | Swarm`, Worktree Orchestrator (`WT` vs `Local`) и мгновенный переход (`⌘J`) к следующему терминалу или агенту, ждущему внимания.
- **Несколько воркспейсов одновременно** — открывайте несколько репозиториев рядом в одном окне, отслеживайте все терминалы и задачи агентов в реальном времени по всем проектам и задавайте локальные переопределения через `.hammertime.toml`.
- **Глубокая интеграция с CLI AI-агентами** — нативная поддержка хуков для **Claude Code**, **Codex** и **Antigravity** через встроенный CLI `hammer`, встроенный пресет для **OpenCode**, произвольные CLI-агенты через конфиг, живые статусы активности (`Working`, `Needs Input`, `Done`, `Error`, `Idle`), `⌘⇧L` / **Send to Terminal** (`@path:L10` или `@path`), отправка inline-комментариев к диффу Git напрямую в активный терминал агента и live-бейджи на изменённых агентом файлах.

## Возможности

### Мультиворкспейсы и живой мониторинг терминалов

Открывайте несколько репозиториев в одном окне и работайте с ними параллельно. Боковая панель отображает состояние всех запущенных терминалов и AI-агентов во всех воркспейсах в реальном времени, а `⌘J` сразу переносит к следующему терминалу, требующему ответа.

<p align="center">
  <img src="Sources/HammertimeApp/Resources/Onboarding/workspaces-terminal-works.png" width="360" alt="Воркспейсы и терминалы">
</p>

### Единые вкладки и навигация с клавиатуры

Файлы проекта, редакторы кода с Tree-sitter, диффы Git и терминалы с агентами живут в общем пространстве вкладок с гибким разделением панелей (`⌘\` вправо, `⌘⇧\` вниз), перетаскиванием вкладок между сплитами и автоматической LRU-очисткой давно не используемых немодифицированных вкладок. Боковые панели переключаются по `⌘1` (Files), `⌘2` (Terminals) и `⌘9` (Git).

| Шорткат | Действие |
| --- | --- |
| `⌘⇧O` | Quick Open |
| `⌘E` | Правая панель Stage (`Diff & Source` / `Preview`) |
| `⌘⇧E` | Recent & Agent Files |
| `⌘⇧9` | Нижний док Git Log Tree |
| `⌘⇧F` | Find in Files (`ripgrep`) |
| `⌘⇧P` | Command Palette |
| `⌘J` | Следующий терминал, ждущий внимания |
| `⌘⇧L` | Отправить выделение агенту |
| `⌘\` / `⌘⇧\` | Разделить панель вправо / вниз |

<p align="center">
  <img src="Sources/HammertimeApp/Resources/Onboarding/unified-tabs.png" width="360" alt="Единое пространство вкладок">
</p>

### CLI AI-агенты и хуки

Следите за активностью агентов во всех воркспейсах с нативной поддержкой хуков для **Claude Code**, **Codex** и **Antigravity** (`hammer install-hooks <claude|agy|codex>`), встроенным пресетом для **OpenCode**, а также поддержкой любых собственных CLI-агентов:

- **Working** — агент выполняет задачу
- **Needs Input** — ожидает подтверждения или ответа (янтарная строка; переход по `⌘J`)
- **Done** — задача завершена
- **Error** — команда или хук сообщили об ошибке
- **Idle** — готов к следующему запросу

Нажмите `⌘⇧L` или выберите в контекстном меню выделения в редакторе, диффе, дереве файлов или списке Git пункт **Send to Terminal**, чтобы вставить `@path:L10` или `@path` прямо в терминал агента. Файлы, изменённые агентом, отмечаются live-бейджами.

<p align="center">
  <img src="Sources/HammertimeApp/Resources/Onboarding/agent-hooks.png" width="360" alt="Терминалы и хуки агентов">
</p>

### Git и inline-ревью кода

Просматривайте диффы, индексируйте или откатывайте отдельные ханки, работайте со stash, переключайте ветки и выполняйте fetch/pull/push прямо из панели Git (`⌘9`). Клик по любой строке диффа позволяет написать inline-комментарий и отправить его напрямую в активный терминал агента с точным контекстом файла и строки.

<p align="center">
  <img src="Sources/HammertimeApp/Resources/Onboarding/git-inline-review.png" width="360" alt="Git и inline-ревью кода">
</p>

### Конфигурация, плагины и темы

Настраивайте глобальные параметры в `~/.config/hammertime/config.toml` или локальные правила проекта в `.hammertime.toml`: добавляйте собственных CLI-агентов, форматтеры при сохранении, декларативные действия плагинов (`~/.config/hammertime/plugins/` и `.hammertime/plugins/`) и встроенные или пользовательские темы (`Islands Dark`, `Islands Light`, `Hammer Forge` и живая синхронизация тем Ghostty).

> Полный список горячих клавиш всегда доступен в приложении через **Help → Keyboard Shortcuts**.

## Требования

- macOS 15.0+ (Apple Silicon / `arm64`)
- Опционально: [`rg` (ripgrep)](https://github.com/BurntSushi/ripgrep) для **Find in Files**
- Для сборки из исходников: Xcode / тулчейн Swift 6.0+

## Установка

### Установка готовой сборки

Скачайте архив со страницы [GitHub Releases](../../releases) в браузере и распакуйте. Установите локальный бандл:

```bash
./Scripts/install.sh --bundle /путь/к/Hammertime.app
```

Установщик ничего не скачивает и не требует Homebrew. Он проверяет бандл, готовит копию рядом с целевым приложением и сохраняет предыдущую сборку для восстановления. `--dir` задаёт каталог установки; dev-сборка устанавливается отдельно как `Hammertime-Dev.app`.

### Обновление с сохранением работы

1. Выйдите из Hammertime через `⌘Q`. Приложение сохранит окна и открытые буферы. Shell, агенты и команды продолжат работать в штатном tmux.
2. Установите новую локальную сборку.
3. Откройте Hammertime. Он восстановит окна, Split/Swarm, фокус и несохранённый UTF-8 текст и подключится к прежним терминалам.

```bash
/путь/к/новому/Hammertime.app/Contents/MacOS/hammer update \
  --bundle /путь/к/новому/Hammertime.app --target /Applications/Hammertime.app
```

Команда устанавливает закрытое приложение без запуска. Несохранённые изменения открываются в редакторе, а внешние изменения файла показываются как конфликт. История Undo не переносится. Чтобы завершить сессию, закройте её терминальную вкладку или окно.

При первом переходе со старой версии с прямыми PTY нужно завершить текущую работу и выйти обычным способом. Несовместимый runtime, старый параллельный экземпляр с общим хранилищем или выполняющаяся внутри GUI операция Git/formatter/плагина откладывают обновление. Пропавшие сессии переносятся как placeholders даже при автоматическом восстановлении. Живой терминал или неизвестный владелец не подменяются автоматическим запуском `resume`.

Если запустить `hammer update` при открытой совместимой версии, команда сама согласует выход и запуск. Журнал такой установки и её снимок находятся в `~/Library/Application Support/Hammertime/updates/<transaction-id>/`. После выхода обоих интерфейсов `hammer recover-update --transaction <uuid>` позволяет вернуть совместимую предыдущую сборку и подключиться к прежним процессам.

## Сборка из исходников

```bash
swift build
swift test
./Scripts/build-app.sh --release --no-install
./Scripts/build-app.sh --debug --dev --no-install
```

Штатные tmux 3.8, libevent 2.1.13 и jemalloc 5.4.0 собираются офлайн из проверенных архивов в `Vendor/terminal-runtime-sources/`, без патчей стороннего кода. Зависимости приложения разрешает SwiftPM. `--no-install` только готовит бандл: если приложение запущено из выходного каталога, оно сохраняется, а скрипт печатает путь новой сборки. `--install` использует согласованное переключение; `--out` и `--install-dir` задают другие каталоги. Принудительного завершения GUI нет. Номер сборки растёт по времени UTC либо задаётся числом через `HAMMERTIME_BUILD_NUMBER`.

В `PATH` persistent-сессии находится совместимый неизменяемый `hammer`. `HAMMERTIME_ROUTE_ID`, `HAMMERTIME_NAMESPACE_ID` и `HAMMERTIME_STORE_PATH` указывают на текущий GUI; явный `--socket` имеет приоритет. События хуков сохраняются в журнале, доставляются по порядку и не повторяются. Во время переключения `open`/`diff`/`notify` сообщают о временной недоступности и не попадают в очередь. Ошибочный маршрут не переключается на сокет другого приложения.

## Конфигурация

Hammertime читает глобальные настройки из `~/.config/hammertime/config.toml` и необязательные переопределения для конкретного проекта из `.hammertime.toml` в корне воркспейса.

```toml
theme = "system" # "system", "dark", "light", "ghostty", "islands-dark", "islands-light", "hammer-forge", ...
editor_font_name = "SFMono-Regular"
editor_font_size = 13
tab_width = 4
left_sidebar_width = 250
right_terminal_width = 420
ignored_directories = [".DS_Store", ".build", ".git", ".swiftpm", "node_modules"]
large_file_threshold_bytes = 1048576

[[agents]]
name = "Claude Code"
command = "claude"

[[agents]]
name = "Codex"
command = "codex"
```

Встроенные пресеты агентов по умолчанию: `Claude Code` (`claude`), `Codex` (`codex`), `Antigravity` (`agy`) и `OpenCode` (`opencode`).

## Лицензия

[MIT](LICENSE)
