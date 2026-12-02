# Spec Delta

## MODIFIED Requirements

### Requirement: App Bundle and Dev Isolation

Система SHALL собирать релизный macOS-бандл `Hammertime.app` с идентификатором `dev.hammertime.app` и отдельный dev-бандл `Hammertime-Dev.app` с идентификатором `dev.hammertime.app.dev`, изолируя их bundle identifier, управляющие сокеты и запрещая dev-сборке перезаписывать глобальные хуки агентов, но разделяя по умолчанию пользовательское хранилище проектов и сессий `~/Library/Application Support/Hammertime` с возможностью явного включения изолированного dev-хранилища.

#### Scenario: Release and dev bundles run side by side without state collision
- **WHEN** разработчик собирает dev-сборку (`--dev`) и запускает `Hammertime-Dev.app` при установленном `/Applications/Hammertime.app`
- **THEN** dev-бандл SHALL использовать отдельный bundle identifier `dev.hammertime.app.dev`, собственный управляющий сокет в `~/Library/Caches/Hammertime-Dev` и не перезаписывать релизный `.app` и глобальные хуки, а при работе с общим каталогом `~/Library/Application Support/Hammertime` — координировать записи по ревизиям без коллизий и потери состояния

#### Scenario: Dev mode activation via CLI flag or environment variable
- **WHEN** приложение запускается с флагом `--dev` или переменной окружения `HAMMERTIME_DEV=1` (либо `true`)
- **THEN** приложение SHALL активировать dev-режим (заголовок окна `Hammertime Dev`, изолированный управляющий сокет, отключение автоперезаписи глобальных хуков) независимо от пути запуска бинарника

#### Scenario: Opt-in isolated storage for dev experiments
- **WHEN** приложение в dev-режиме запускается с флагом `--isolated-dev` или переменной окружения `HAMMERTIME_DEV_ISOLATED=1` (либо `true`)
- **THEN** оно SHALL переключить каталог данных на изолированный `~/Library/Application Support/Hammertime-Dev` и не затрагивать общее хранилище релизной сборки
