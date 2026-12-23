# Roblox Luau MCP (Dex-мост + Luau-хелперы)

MCP-сервер на чистом Python 3.10+ (только стандартная библиотека), два транспорта:

```
OpenCode (MCP-клиент)
  └─ stdio JSON-RPC ──► server.py ──┬─ офлайн-инструменты: шаблоны читов, Luau-линтер, API-лукап
                                     └─ HTTP long-poll 127.0.0.1:8393 ──► bridge.luau в экзекьюторе (Xeno)
                                            └─ читает живую DataModel клиента (то же дерево, что показывает Dex++)
```

## Важная поправка про Dex

- У твоего **Dex++ (AZYsGithub/DexPlusPlus)** встроенного MCP **нет** — это только UI-экcплорер. Напрямую MCP к нему не подключится, и выделение в его окне MCP не видит.
- Встроенный Dex MCP есть у форка `wooxps/dex-explorer` (Rust + Node, отдельная сборка). Этот проект его не использует.
- Здесь мост (`bridge.luau`) сам ходит по `game` в клиенте и отвечает на те же вопросы, что Dex++ показывает глазами: дети инстансов, свойства, поиск по имени/классу, исходники читаемых скриптов. Dex++ при этом можно держать открытым как визуальное зеркало.

Видна только клиентская (реплицированная) часть DataModel. `ServerStorage`/`ServerScriptService` и серверные значения недоступны. Изменения клиентами не трогаем: инструменты чтения — основная поверхность, `dex_run_luau` выключен по умолчанию (см. ниже).

## Запуск

Ничего собирать не нужно. Зависимостей pip нет (Python ≥ 3.10; проверялось на 3.14.7).

1. Подключи сервер в OpenCode — см. `opencode.mcp.jsonc` (V2: `mcp.servers.roblox-luau`, `type: "local"`, `protocol: "legacy"`). Перезапусти OpenCode.
2. В запущенном Roblox во вкладке Xeno выполни лоадер (порт совпадает с `RBX_BRIDGE_PORT`, по умолчанию 8393):

```lua
loadstring(game:HttpGet("http://127.0.0.1:8393/bridge.luau"))()
```

Сервер при отдаче файла подставляет в `bridge.luau` текущий порт и токен моста, поэтому токен руками знать не нужно. Токен хранится в `data/bridge-token.txt` (создаётся при первом старте) и переживает рестарты — если видишь 401, мост протух: останови старый и заново выполни лоадер.

3. Спроси у агента: «вызови bridge_status» → `connected: true`, дальше `dex_status`, `dex_get_root`, поиск и т.д.

Если запускать `bridge.luau` вставкой текста из файла (а не через URL), сначала задай в экзекьюторе `getgenv().RBX_BRIDGE_PORT` и `getgenv().RBX_BRIDGE_TOKEN` (значение токена — из `data/bridge-token.txt`).

## Инструменты

Живой плейс (нужен подключённый мост):

| Инструмент | Что делает |
|---|---|
| `bridge_status` | Процессы Roblox на машине, подключённые мосты, лоадер-строка, флаги. Токен не отдаёт. |
| `dex_status` | placeId, имя игры, jobId, локальный игрок, экзекьютор, capabilities (`request`, `loadstring`, `decompile`, `websocket`). |
| `dex_get_root` | Сервисы верхнего уровня (`game:GetChildren()`). |
| `dex_get_children` | Прямые дети по точечному пути (`game.Workspace`…), фильтр по классу, лимит/флаг truncated. |
| `dex_get_by_path` | Резолв пути в `{name, className, path, pathSegments}`. |
| `dex_get_properties` | Свойства + атрибуты инстанса. Без явного списка мост пробует широкий набор кандидатов и возвращает только читаемые (Luau не умеет перечислять все свойства). |
| `dex_search` | Рекурсивный поиск по подстроке имени (+ класс), `rootPath`, `limit` (≤500), `maxDepth`, потолок 50000 посещённых инстансов, флаг truncated. |
| `dex_get_source` | `Source` скрипта, если читается на клиенте; иначе попытка через `decompile()` экзекьютора. Серверные скрипты честно вернут `readable=false`. |
| `dex_run_luau` | Произвольный Luau через `loadstring`, возврат энкодится в JSON. **Выключен**, пока не задан `RBX_MCP_ALLOW_RUN_LUAU=true`. Бесконечный цикл прервать нельзя. |

Офлайн (мост не нужен):

| Инструмент | Что делает |
|---|---|
| `list_templates` / `generate_script` | Каталог из 9 Luau-шаблонов (esp, aimbot, walkspeed, jump, noclip, fly, teleport, fullbright, infinite_jump) с валидацией опций. |
| `validate_luau` | Лёгкий лексер-линтер: незакрытые строки/комментарии, скобки, эвристика блоков, депрекейтед-глобалы, кейс методов, имена сервисов/классов по API-снапшоту. Не парсер и не тайпчекер. |
| `lookup_api` | Поиск по кэшу API-дампа (978 классов/682 enum): классы, мемберы (с наследованием), enum и экзекьюторные глобалы. |

Промпты: `build_luau_cheat`, `inspect_place_with_dex_bridge`, `review_luau_script`.

Пути: точечные строки от `game` (`game.Players.LocalPlayer.Character`). Имена с точками внутри — известное ограничение точечного формата; для таких случаев `dex_search` возвращает `pathSegments` массивом.

## Переменные окружения

| Переменная | По умолчанию | Смысл |
|---|---|---|
| `RBX_BRIDGE_PORT` | `8393` | Порт HTTP-хаба моста (только 127.0.0.1). `0` — эфемерный (для тестов). |
| `RBX_BRIDGE_TOKEN` | файл `data/bridge-token.txt` | Токен моста. Задавать явно — только если понимаешь последствия. |
| `RBX_BRIDGE_TIMEOUT_SEC` | `20` | Сколько MCP-инструмент ждёт ответ моста. |
| `RBX_MCP_ALLOW_RUN_LUAU` | выкл | `true` включает `dex_run_luau`. |
| `RBX_BRIDGE_DISABLE` | выкл | `true` отключает HTTP-хаб (останутся офлайн-инструменты). |
| `RBX_API_DUMP_PATH` | `data/API-Dump.json.gz` | Альтернативный путь к API-дампу для `lookup_api`/`validate_luau`. |

## Обновление API-снапшота

```powershell
python fetch_api_dump.py            # свежий дамп с MaximumADHD/Roblox-Client-Tracker
python fetch_api_dump.py --input path\to\API-Dump.json
```

Снапшот — справочник, а не данные живого клиента: сверяй имена на своём билде.

## Тесты и проверка без Roblox

```powershell
python -m py_compile server.py luau_validate.py api_reference.py templates.py fetch_api_dump.py tests/test_mcp.py
python -m unittest discover -s tests -v
```

Тесты поднимают настоящий HTTP-хаб и настоящий MCP-процесс, а мост фейкают по HTTP: проверяют initialize/tools/prompts, гейт `dex_run_luau`, битый JSON, офлайн-тулы и полный раундтрип `dex_status`. Живой Roblox/Xeno тестами не проверяется.

## Траблшутинг

- **401 от моста** — протухший токен в уже запущенном мосте. Перезапусти лоадер во вкладке Xeno; значение токена подмешивается сервером при отдаче `bridge.luau`.
- **`bridge_status` показывает процесс, но `connected: false`** — мост не запущен или умер. Выполни лоадер, посмотри вывод Xeno (`[RBX_LUAU_MCP] bridge polling ...`).
- **Нет `request()` в экзекьюторе** — мост сразу пишет warn и не стартует. Xeno `request` поддерживает.
- **Инструменты висят до таймаута** — клиент на паузе/не в фокусе или мост мёртв. Подними `RBX_BRIDGE_TIMEOUT_SEC`, проверь, что `dex_status` отвечает.
- **Dex++ не виден MCP** — ожидаемо: Dex++ (AZYsGithub) не экспортирует сокет/выделение наружу. MCP читает DataModel напрямую; выделение в Dex++ нужно смотреть глазами.

## Безопасность

Хаб слушает только `127.0.0.1` и требует токен на `/poll`, `/hello`, `/result`. `dex_run_luau` по умолчанию выключен: это произвольное исполнение кода в твоём клиенте от имени агента — включай осознанно и только локально. Не публикуй `data/bridge-token.txt` и не свети порт наружу без отдельного аудита.
