# Spec Delta

## MODIFIED Requirements

### Requirement: CLI Binary and Subcommand Contract

Система SHALL предоставлять исполняемый CLI-бинарник `hammer`, поддерживающий команды `event`, `hook <claude|agy|codex>`, `install-hooks`, `open`, `open-stage`, `diff` и `notify`.

#### Scenario: CLI reports Hammertime identity and supported commands
- **WHEN** пользователь запускает `hammer --help`
- **THEN** команда завершается с кодом `0` и выводит справку по командам `event`, `hook`, `install-hooks`, `open`, `open-stage`, `diff` и `notify` под именем `hammer`

#### Scenario: Control socket resolution for general CLI commands
- **WHEN** выполняется команда `hammer open`, `hammer open-stage`, `hammer diff` или `hammer notify` без явного `--socket`
- **THEN** CLI сначала проверяет переменную окружения `HAMMERTIME_SOCKET`, а при её отсутствии использует дефолтный симлинк управляющего сокета `hammertime.sock` текущего пользователя

#### Scenario: Control socket resolution for event command outside a session
- **WHEN** выполняется команда `hammer event` при пустой переменной окружения `HAMMERTIME_SOCKET`
- **THEN** CLI не использует дефолтный симлинк управляющего сокета `hammertime.sock` и завершается с кодом `0` без отправки события в стороннее окно

#### Scenario: Parsing and validating hammer open-stage arguments
- **WHEN** пользователь или агент запускает `hammer open-stage <url-or-path> [--tab preview|diff|source|web] [--session <uuid>]`
- **THEN** парсер разрешает относительные пути относительно текущей директории, валидирует допустимые URL-схемы (`http`, `https`, локальный путь) и отклоняет небезопасные схемы (`javascript:`, `data:`) или неизвестные значения `--tab` с кодом возврата, отличным от `0`
