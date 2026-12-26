# My OpenCode Configuration

Конфигурация OpenCode 2.x и канонический установщик OpenCode + OpenChamber RU.

## Документация

- [Pipeline разработки: Issue → PLAN → RUN → PR](project/pipeline.md)
- [Анализ reuse: сбор, выгрузка и решение о развитии/отключении](project/reuse-analysis.md)

## Целевые версии ветки 2.x

- OpenCode: `2.6.4`
- OpenChamber RU: `2.11.0`
- архитектура runtime: Linux x64

Перед установкой проверьте версии и SHA обеих веток по [плану обновления](project/upstream-update-20261220.md). Для установки с `main` сначала дождитесь слияния обоих PR и проверенного пакета OpenChamber.

- `gest0r1/my-opencode@main`
- `gest0r1/openchamber-ru@main`

## Канонические пути OpenCode 2.x

```text
~/.opencode/bin/opencode              # бинарник OpenCode
/usr/local/bin/opencode               # managed launcher
~/.local/share/opencode/opencode.db   # SQLite credentials/sessions (OpenCode V2)
~/.config/opencode/                   # активная конфигурация
~/.config/opencode/agents/            # активные agents
~/.agents/skills/                     # активные skills
~/.config/opencode.env                # общий runtime env
```

Git-зеркала в этом репозитории:

```text
config/opencode/agent/                -> ~/.config/opencode/agents/
config/agents/skills/                 -> ~/.agents/skills/
```

Пользовательские агенты сохраняются из canonical `~/.config/opencode/agents/`. Installer обновляет только свои managed agents; завершённая миграция singular roots больше не входит в установку.

## Credentials и runtime env

LLM credentials настраиваются штатно:

```bash
opencode auth login
opencode auth list
```

Каноническое хранилище:

```text
~/.local/share/opencode/opencode.db
```

Общий runtime-файл:

```text
~/.config/opencode.env
```

OpenCode CLI и OpenChamber используют этот файл. Обновление сохраняет его целиком. Если вы используете штатную авторизацию SQLite, проверьте, что OPENAI_API_KEY и OPENCODE_API_KEY в окружении не перекрывают её.

Legacy `~/.config/opencode-web.env` мигрируется и выводится из использования. OpenChamber UI password при миграции сохраняется отдельно и затем переносится в native startup env.

## Установка только OpenCode + private config

Требуется авторизованный GitHub CLI:

```bash
gh auth login
```

Каноническая команда:

```bash
gh api -H 'Accept: application/vnd.github.raw' \
  'repos/gest0r1/my-opencode/contents/install.sh?ref=main' | bash
```

Для явного выбора config ref:

```bash
gh api -H 'Accept: application/vnd.github.raw' \
  'repos/gest0r1/my-opencode/contents/install.sh?ref=main' \
  | OPENCODE_CONFIG_REF=main bash
```

Standalone `install.sh` делегирует полную установку в `scripts/install-opencode-generation.sh`: устанавливает OpenCode `2.6.4`, атомарно подготавливает и переключает config/skills generation, нормализует OpenCode 2.x paths и сохраняет существующие credentials/runtime secrets. Binary-only fast path используется только из pinned OpenChamber orchestration, когда state подтверждает, что exact config SHA уже активен.

## OpenCode + OpenChamber RU 2.x

### Runtime OpenChamber и независимое подтверждение

Системный `openchamber.service` работает от `opencode`. Он запускает единственный managed OpenCode `2.6.4` от того же пользователя. Проекты, Chats, плагины и данные OpenCode остаются в профиле `opencode`. Дистрибутив хранит проверенные web-пакеты под `/var/lib/my-openchamber/runtime/releases/<package-sha256>` и атомарно переключает `current`. Версия OpenChamber остаётся `2.11.0`.

Подтверждения Passkey обслуживает отдельный HTTPS-адрес. OpenChamber сохраняет свой адрес, OpenCode работает локально. Веб-верификатор работает от `opencode-approval` и принимает HTTP через сокет `/run/my-opencode-verifier/http.sock`.

#### Первый переход на Passkey

**1. Выберите адрес подтверждений.** Создайте DNS-запись для отдельного поддомена, например `approval.example.com`, указывающую на ваш HTTPS-прокси. Подготовьте для него действующий TLS-сертификат. Зафиксируйте имя до регистрации Passkey, поскольку ключи привязываются к этому адресу. Для домена с кириллицей получите ASCII-имя командой `python3 -c 'import sys; print(sys.argv[1].encode("idna").decode())' 'approval.ваш-домен.ru'`. Используйте ASCII-имя в конфигурации прокси и в `OPENCHAMBER_OWNER_APPROVAL_ORIGIN`.

**2. Настройте HTTPS-прокси до запуска установщика.** Следующие команды на VPS выполняйте от `root`. Для Nginx на хосте создайте группу и добавьте в неё учётную запись рабочих процессов. В примере это `www-data`. Уточните свою учётную запись командой `ps -C nginx -o user,args`.

```bash
getent group opencode-approval-proxy || groupadd --system opencode-approval-proxy
usermod -aG opencode-approval-proxy www-data
```

Добавьте в конфигурацию Nginx отдельный виртуальный хост. Замените имя и пути к сертификату своими. `proxy_pass` сохраняет путь запроса, а `proxy_set_header` передаёт исходный `Host`.

```nginx
upstream openchamber_passkey {
    server unix:/run/my-opencode-verifier/http.sock;
}

server {
    listen 443 ssl;
    server_name approval.example.com;
    ssl_certificate /etc/letsencrypt/live/approval.example.com/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/approval.example.com/privkey.pem;

    location / {
        proxy_set_header Host $http_host;
        proxy_pass http://openchamber_passkey;
    }
}
```

Выполните `nginx -t && systemctl reload nginx`. Затем с VPS выполните `curl -sS -D - -o /dev/null https://approval.example.com/healthz` со своим адресом. На первом переходе Nginx обычно вернёт `502`, поскольку установщик ещё не создал сокет. На этом шаге проверьте, что DNS и TLS работают и запрос попадает в новый виртуальный хост. После установки ожидается `204`.

Для прокси в контейнере выполните команду создания группы, затем заранее создайте на хосте `/run/my-opencode-verifier` командой `install -d -o root -g root -m 755 /run/my-opencode-verifier`. Смонтируйте каталог в контейнер по тому же пути и предоставьте процессу прокси дополнительную группу, соответствующую GID из `getent group opencode-approval-proxy` на хосте. Для другого прокси настройте тот же HTTPS-адрес, Unix-сокет и передачу `Host`.

В **Nginx Proxy Manager 2.15.1** создайте отдельный **Proxy Host**. В **Details** укажите ASCII-имя поддомена, **Scheme** `http`, **Forward Hostname / IP** `127.0.0.1`, **Forward Port** `1`, **Access List** `Publicly Accessible`. Поля IP и порта обязательны в форме. В окне редактирования нажмите шестерёнку **Settings** справа от вкладки **SSL**. В открывшееся поле **Custom Nginx Configuration** вставьте блок `location /`:

```nginx
location / {
    proxy_set_header Host $http_host;
    proxy_pass http://unix:/run/my-opencode-verifier/http.sock;
}
```

Во вкладке **SSL** выберите действующий сертификат поддомена или запросите новый и включите **Force SSL**. После сохранения на первом переходе запрос `/healthz` по HTTPS обычно вернёт `502`. После подключения сокета и запуска верификатора ожидается `204`. Учитывайте пользователя рабочего процесса внутри контейнера: директива `user` в `docker exec <контейнер> nginx -T` показывает настроенную учётную запись. `opencode-approval` создаёт установщик для верификатора.

Если NPM показывает `Internal Error` при выдаче сертификата, посмотрите строки `Type:` и `Detail:` в `/data/logs/letsencrypt.log` внутри контейнера. При `NXDOMAIN` скопируйте точное ASCII-имя зоны из DNS-панели и сравните с именем в NPM. Сверьте весь суффикс, включая метку `xn--` и домен верхнего уровня. Сначала добейтесь, чтобы публичный DNS возвращал адрес прокси. Если DNS уже возвращает верный адрес, а HTTP-проверка даёт таймаут или отказ соединения, проверьте доступ извне к TCP-порту 80 и публикацию этого порта у NPM. Не повторяйте запрос сертификата до устранения причины.

**3. Проверьте dev-контур, если он зарегистрирован на VPS.** Подготовьте его по разделу [«Подготовка зарегистрированного dev-контура»](#подготовка-зарегистрированного-dev-контура). Команда `/usr/local/sbin/opencode-deploy-target --check-isolation`, запущенная от `root`, должна вывести `Dev deploy isolation: opencode-dev` до перехода.

**4. Установите из `main`.** Когда HTTPS-прокси настроен и проверка зарегистрированного dev-контура прошла, войдите по внешнему SSH как `root`. Проверьте доступ командой `gh auth status`. Замените `https://approval.example.com` на свой HTTPS-адрес Passkey в ASCII-записи. Установщик сам определит точные SHA из `main` в обоих репозиториях. При необходимости задайте `OPENCHAMBER_BIND_HOST` и `OPENCHAMBER_BIND_PORT` для интерфейса OpenChamber. Их значения по умолчанию `0.0.0.0` и `3000`.

```bash
(
  set -e -o pipefail
  gh api -H 'Accept: application/vnd.github.raw' \
    'repos/gest0r1/my-opencode/contents/install-openchamber.sh?ref=main' |
    OPENCHAMBER_OWNER_APPROVAL_ORIGIN=https://approval.example.com \
    OPENCHAMBER_RESTART_MODE=now \
    bash
)
```

Ожидаемый результат — строка `Unified runtime ready` с точными SHA. Проверьте приложение по прежнему адресу и повторите запрос к `/healthz` нового поддомена. В ответе должны быть HTTP `204` и заголовок `X-OpenChamber-Verifier-Id`. Установщик сравнивает этот заголовок с ответом локального сокета. Ошибка проверки вызывает откат активации. При `502` после запуска сокета проверьте доступ рабочих процессов прокси к его группе и путь монтирования. При `403` от верификатора проверьте передаваемый `Host`.

**5. Зарегистрируйте Passkey.** Выполните в административной SSH-сессии:

```bash
python3 /usr/local/lib/my-opencode/opencode-owner-approval-admin.py enroll
```

Откройте выведенную одноразовую ссылку в системном браузере владельца в течение десяти минут. Ожидаемый результат в браузере `Passkey registered.`. Затем откройте **Pipeline Approval** в OpenChamber и проверьте тестовый запрос подтверждения. Для отзыва ключа используйте `opencode-owner-approval-admin.py revoke <credential-id>`.

### Обновление и миграция

Установщик разрешает обе ветки в точные SHA, проверяет manifest Linux-релиза и SHA-256 пакета до остановки сервисов. При неизменной паре SHA и здоровых сервисах повторный запуск ничего не перезапускает. Если поменялись только метаданные исходного SHA, локально сохранённый пакет переиспользуется по digest. Режим `release` обязателен для этого установщика.

Первый переход переносит активный профиль OpenChamber из `/root/.config/openchamber`. При конфликте файлов используется активная копия, уникальные файлы исторического профиля сохраняются. Отчёт о конфликтах и снимок конфигурации находятся в `/var/lib/my-openchamber/install/<transaction>`. Предыдущее пользовательское дерево сохраняется рядом с активным после атомарного переключения. Старый root-профиль, база OpenCode и исторический ledger остаются доступны для восстановления. Если Chrome использовал системное хранилище ключей другого пользователя, может понадобиться повторный вход.

Запускайте активацию с `OPENCHAMBER_RESTART_MODE=now` из внешнего SSH. Из терминала OpenChamber установщик только подготавливает пакет. Если процесс активации был прерван, повторный запуск в режиме `now` сначала восстановит предыдущие сервисы и профиль. После восстановления снова запустите обновление.

Для отдельной установки OpenCode действует user-unit `opencode-web.service`. После перехода OpenChamber отключает старый user-unit.

#### Подготовка зарегистрированного dev-контура

1. Из внешнего root SSH установите helper из того же проверенного SHA my-opencode, с которого будете обновлять OpenChamber. Подставьте этот SHA вместо `VERIFIED_SHA`.

   ```bash
   (
     set -o pipefail
     gh api -H 'Accept: application/vnd.github.raw' \
       'repos/gest0r1/my-opencode/contents/scripts/setup-opencode-deploy-sudo.sh?ref=VERIFIED_SHA' | bash
   )
   ```

   Команда `id opencode-dev` должна показать отдельную учётную запись.
2. Подготовьте клон продуктового репозитория в `/var/lib/opencode-dev/targets/<key>`. Владелец клона и его каталога `.git` — `opencode-dev`. У этой учётной записи должен работать `git fetch` из `origin`.
3. Обновите существующий `/etc/opencode/deploy-targets/<key>.conf`. Владельцем файла должен быть `root`, право записи остаётся у владельца. Укажите в `REPO_DIR` новый путь к клону. Сверьте относительный `INSTALLER`, `ARGS` и `STATUS_ARGS` с контрактом конкретного продукта. Checkout, запуск установщика и чтение статуса выполняются от `opencode-dev` без повышения прав. Если среде нужны системные сервисы или порты, подготовьте их для этой учётной записи отдельно.
4. Выполните `/usr/local/sbin/opencode-deploy-target --check-isolation` от `root`. Ожидаемый результат — `Dev deploy isolation: opencode-dev`. Эта команда проверяет изоляцию, а запуск продукта и чтение его фактического SHA проверяются отдельным прогоном dev-контура.

При использовании `STATUS_ARGS` результат помечается `candidate-reported`. Для независимой проверки администратор указывает абсолютный путь `STATUS_READER` к своему защищённому скрипту. Он получает ключ контура и путь clone, выполняется от `opencode-dev` и возвращает JSON с SHA реально запущенного продукта.

Через `ENV_<NAME>=<value>` задаются несекретные параметры продукта, например его отдельный каталог установки. Для Docker-контуров helper использует принадлежащий `opencode-dev` rootless-сокет `/run/user/<uid>/docker.sock`, если администратор заранее запустил daemon для этого пользователя. Проверка изоляции отклоняет учётную запись с административным `sudo` или привилегированными группами Docker/LXD.

Если образ содержит `org.opencontainers.image.revision`, установите `scripts/opencode-dev-image-status.sh` в защищённый каталог под root и укажите путь как `STATUS_READER`. Задайте `ENV_COMPOSE_PROJECT_NAME` и `ENV_DEV_STATUS_SERVICE`. Проверка читает revision у образа фактически запущенного контейнера в rootless daemon.

В существующих RUN с историческим подтверждением откройте исходную сессию и выполните `stage-cli owner-reauthorize <run-id> --owner-source-session <id>` через установленный `tsx`. Повторите эту же команду после подтверждения каждого запрошенного checkpoint в Pipeline Approval. Брокер свяжет Passkey с имеющимся frozen manifest и точным кандидатом. Исторические записи сохраняются.

## Обновление OpenCode

При обновлении upstream или дистрибутива обязательно выполнить
[процедуру согласования версий](project/opencode-updates.md).

## Проверочная установка upgrade-веток

Для теста перед merge лучше pin-ить обе ветки заранее и запретить source fallback:

```bash
CONFIG_SHA="$(gh api \
  'repos/gest0r1/my-opencode/commits/main' --jq .sha)"
OPENCHAMBER_SHA="$(gh api \
  'repos/gest0r1/openchamber-ru/commits/main' --jq .sha)"

gh api -H 'Accept: application/vnd.github.raw' \
  "repos/gest0r1/my-opencode/contents/install-openchamber.sh?ref=$CONFIG_SHA" \
  | OPENCODE_CONFIG_REF="$CONFIG_SHA" \
    OPENCHAMBER_REF="$OPENCHAMBER_SHA" \
    OPENCHAMBER_PACKAGE_MODE=release \
    OPENCHAMBER_RESTART_MODE=now \
    OPENCHAMBER_OWNER_APPROVAL_ORIGIN=https://approval.example.com \
    bash
```

Так wrapper, core, private config и OpenChamber release относятся к заранее выбранным immutable commits.

Режим `auto` может оставить пакет в состоянии `PENDING APPLY`, если OpenChamber уже работает. Для активации повторите команду из внешнего SSH с `OPENCHAMBER_RESTART_MODE=now`.

## Проверка после установки

```bash
systemctl show openchamber.service opencode-owner-approval.service opencode-owner-verifier.service -p User -p MainPID -p ActiveState
readlink /var/lib/my-openchamber/runtime/current
cat /var/lib/my-openchamber/install/active-sha
curl -fsS http://127.0.0.1:3000/health
```

Ожидаемые версии:

```text
OpenCode 2.6.4
OpenChamber 2.11.0
```

## Повторные обновления

После первого перехода установщик читает сохранённый адрес Passkey. Для повторного обновления запустите из внешнего SSH как `root`:

```bash
(
  set -e -o pipefail
  gh api -H 'Accept: application/vnd.github.raw' \
    'repos/gest0r1/my-opencode/contents/install-openchamber.sh?ref=main' |
    OPENCHAMBER_RESTART_MODE=now bash
)
```

Встроенный `openchamber update` не является каноническим механизмом для нашего fork: установка должна идти через verified release manifest/package из `gest0r1/openchamber-ru`.

## Разработка

Для разработки используется отдельный clone:

```bash
mkdir -p ~/projects
cd ~/projects
gh repo clone gest0r1/my-opencode
cd my-opencode
```

OpenChamber разрабатывается отдельно в `gest0r1/openchamber-ru`. Runtime installer не создаёт dev clone на сервере.

## Сохранение настроек и восстановление

Перед активацией установщик сравнивает активные файлы с двумя чистыми дистрибутивами. SHA предыдущего он берёт из `.runtime-source.json` и загружает архив из того же репозитория. При совпадении SHA повторная загрузка не нужна. Установка без метаданных сохраняет локальные дополнения и останавливается при неразрешимом пересечении с поставкой. Недоступный прежний архив, неверные метаданные, некорректный JSON или символическая ссылка в заменяемых деревьях блокируют обновление. Корневой `node_modules` пересобирается по lockfile. Зависимости локального кода нужно объявлять в манифесте.

- В `opencode.json` отдельно сравниваются настройки, MCP по идентификатору и плагины по пакету. Адрес сервера и его credentials рассматриваются вместе, порядок разрешений сохраняется. Локальные отключения и удаления сохраняются. Несовместимые правки блокируют замену. `opencode.jsonc` переносится отдельным файлом с комментариями. Проектные конфиги установщик не редактирует.
- Существующие MCP, плагины, skills в обоих каталогах, команды, инструменты, дополнительные файлы и секреты остаются на месте при исключении из поставки. Установка не отключает устаревшие пользовательские интеграции и не выдаёт им права. Проверяйте доверие к ним отдельно. На чистой установке их нет.
- Профиль `~/.config/openchamber` хранится отдельно от приложения. Обновление не переустанавливает расширения и не меняет выданные права. Первичный импорт несовпадающих профилей требует разрешения конфликтов. Существующий `chromePath` сохраняется.
- При подготовке скопируйте для разбора только блок `DISTRIBUTION REPORT` до `END DISTRIBUTION REPORT`. В нём есть версии, SHA, категории, количества и состояние MCP. Кроме известного имени Bitrix24, имена локальных MCP заменены порядковыми номерами. Секреты, пути, URL и содержимое настроек в блок не входят. `STAGED` означает подготовку конфигурации. Дождитесь сообщения об успешной активации. Если SHA уже активны или подготовлен только пакет, этап сравнения не запускается.
- При `CONFLICT` устраните причину локально и повторите обновление. При параллельной правке запустите установку заново после её завершения. Не присылайте целиком конфигурацию, резервную копию или журналы.

### Откат

Закрытые резервные копии пользователя `opencode` находятся под `~/.local/state/my-opencode/`. `opencode-backup.*` содержит предыдущее отдельное окружение, `openchamber-cutover-*` также содержит копию профиля OpenChamber после остановки служб. Проверяйте наличие маркера `complete`. Копии содержат секреты и могут занимать значительное место. Они сохраняются до ручной очистки.

При ошибке переключения установщик возвращает предыдущие деревья. Общая транзакция также восстанавливает сервисы и предыдущую версию приложения при провале проверки запуска. Профиль при обычном обновлении остаётся на месте. Для ручного восстановления остановите соответствующие службы, отдельно сохраните текущее состояние и восстановите из одной полной копии нужные каталоги `.config/opencode`, `.agents/skills`, `.config/opencode.env` и `.opencode/bin/opencode` под тем же пользователем с исходными правами. Профиль OpenChamber восстанавливайте выборочно после проверки более свежих данных. Не заменяйте базу сессий OpenCode. После запуска проверьте версии, подключения MCP и расширения.

Выборочные диагностики и временная БД для live-тестов: [контракт тестирования](config/opencode/skills/task-management/gate-testing.md). Аудит остатков v1: [проверка и варианты очистки](project/v1-audit.md).

Исследование документации, библиотек и GitHub встроено в существующие гейты: [механика и права](config/opencode/PIPELINE.md#external-research-within-existing-gates).


### Пользовательские модели и Claude Code (issue #18)

При обновлении дистрибутива сохраняются `model` на уровне глобального `opencode.json` и пользовательские `model`/`variant` в существующих управляемых Markdown-агентах. Отсутствие этих полей в существующем агенте сохраняет наследование вместо закрепления нового дефолта. Установщик обновляет инструкции и разрешения агента, если они не изменялись локально. При одновременных правках он останавливается. Новые агенты получают проектные дефолты. Изменение модели только в открытой сессии OpenCode не переписывает конфигурацию: выбор для следующих сессий нужно сохранить явно в конфиге. Недоступный провайдер/вариант не заменяется установщиком молча — проверяйте доступность через `opencode models`.

`models.txt` больше не поставляется: список доступных моделей определяется OpenCode и подключёнными провайдерами. Начиная с версии 2.2.3, Claude Code поддерживается встроенным провайдером OpenCode без `@openchamber/opencode-claude`. Существующая авторизация `claude` не удаляется; для новой установки CLI опционален (`OPENCODE_INSTALL_CLAUDE_CLI=1`), затем `claude auth login --claudeai`. Перед использованием проверить `claude auth status` и наличие нужных моделей в OpenCode. Учётные данные OpenCode V2 находятся в SQLite (точный путь: `opencode debug paths db`); старый `auth.json` используется только для импорта при миграции.

**Перед публичным доступом:** обязательна отдельная процедура из [протокола очистки истории](project/issue18-security-cleanup-runbook.md). Удаление файлов из `main` не устраняет секреты из старых веток, PR, merge-коммитов и GitHub-кэшей.

При удалении старого Claude-плагина установщик переносит `claude-code/<model>` в `claude-agent/<model>`, сохраняя суффикс модели и `#variant`. Перед переключением конфигурации он сверяет выбранные модели с `opencode models claude-agent`. Если модель или вход не доступны, установка прерывается **до активации** и оставляет прежнюю рабочую конфигурацию. Для старых сессий, где выбор записан только в SQLite и не в файлах настройки, при возобновлении может потребоваться выбрать модель штатным способом; база не переписывается.
