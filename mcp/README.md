# MCP-конфигурация этого репозитория

Серверы вендорены в `.zcode/config.json` (workspace-скоуп, подключаются автоматически
при открытии этой папки в ZCode). Значения скопированы с рабочей машины — при переносе
на другую машину поправить пути:

| Сервер | Что делает | Что поправить при переносе |
|---|---|---|
| `vanessa` | менеджер тестирования / клиент тестирования | url `http://localhost:48100/mcp` |
| `bsl-platform` | справка по API платформы 8.3.27 | `ONEC_PLATFORM_PATH`, `JAVA_HOME`, путь к `start.mjs` |
| `onec-objects` | точечное создание/чтение объектов через HTTP-сервис базы | `ONEC_HTTP_URL` (сейчас `http://localhost/erp_we`), `ONEC_USER` |
| `bsl-context` | статический контекст конфигурации (валидация BSL) | путь к `bsl-context-rs.exe` и его `config.toml` |

## Важно: приоритет конфигов

Пользовательский конфиг (`~/.zcode/cli/config.json`) **перекрывает** workspace при
совпадении имён серверов. На машине разработки серверы уже настроены глобально —
workspace-определения из этого репо для них игнорируются; они нужны другим машинам.

## Подключение имён конфигурации (bsl-context)

Чтобы валидация BSL шла по исходникам ЭТОГО репо, в **глобальном** конфиге
bsl-context (`C:\Users\sax\.agents\vendor\bsl-context\configs\config.toml`) добавить
источник имён:

```toml
[[symbol_sources]]
repo = "erp-core"
kind = "lite"
root = "Q:/projects/vvp/development/config"      # выгрузка ядра этого репо
db_path = "Q:/projects/vvp/development/artifacts/bsl-context/erp-core.db"
```

После правки — перезапустить сервер или вызвать инструмент `reload_config`.
Шаблон для репозитория с расширениями: `bsl-context.config.toml` рядом.

## Роли серверов в этом контуре

- **Сид** — только через `seeds\seeder.epf` (см. `seeds/README.md`); `onec-objects` —
  точечные справочники и черновики документов в процессе работы агента.
- **vanessa** — приёмочные фичи `features/` (клиент тестирования поднимается на
  тестовой базе автономного сервера).
- **bsl-context** / **bsl-platform** — проверка кода и справка платформы при правке BSL.
