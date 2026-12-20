# Обновление дистрибутива от 20 декабря 2026

Рабочая ветка обоих репозиториев `update/upstream-20261220`. Сверка через ls-remote, releases/latest и теги без prerelease.

| Компонент | База | Цель |
|---|---|---|
| gest0r1/my-opencode | 2ae181756ddd74b9d9e7ed4f145c87f0cafbbea4 | конфигурация и установщики, без копии ядра |
| gest0r1/openchamber-ru | 648629b67fe314a7c52ec72f4a5b4ab65a9631c8 | 2.11.0 |
| openchamber/openchamber | v2.8.0 30c70496a5ca0105e04e60a783964576973edc8f | v2.11.0 aaf3baa8184a00e587bbca199fb94bb32b5fbcd5 |
| anomalyco/opencode | v2.3.2 c0ad18b402eb2827fc1ee71c171b1177b3fc02d1 | v2.6.4 a448ad5c1c124f63b3395a2099a9f19269282247 |

Включение 2.8.0 было однородительским коммитом 2b6b01515. Последний опубликованный RU v2.8.0 указывает на 70ae7f76d и не содержит PR 33–36. Исходный дистрибутив закрепил OpenCode в e383c1a и OpenChamber в 9966ac5. Для воспроизведения сравнения использовать официальные SHA, поскольку тег RU называется так же. Команды для OpenChamber:

```sh
git diff --stat 30c70496 648629b67
git diff --stat 30c70496 aaf3baa8
git merge-tree --write-tree --merge-base=30c70496 648629b67 aaf3baa8
git diff --stat aaf3baa8 HEAD
```

Первое сравнение даёт 404 файла, +24297/-4934, второе 7569 файлов, +598490/-85890. У my-opencode все 557 отслеживаемых файлов принадлежат дистрибутиву. Сравнение с деревом исходников CLI не измеряет его размер.

## Совместимость и риски

- Новейший OpenCode v2.6.6 bd15a6c20e7fc1af357e209f5627f184e644c40c доступен в npm вместе с SDK. Выбор 2.6.4 следует 81641a173, manifests, flake.lock и фактическому main OpenChamber 03e972292. В 2.6.6 нет изменения CLI default/stdio, есть plugin.gui include/revision, переписаны execution/restart и subagent-report. Миграция 20261218030000_session_doorbell обнуляет session_inbox.wake_on_restart после переноса. Без проверки восстановления активных делегирований и очереди не переводить пользователя на этот формат.
- В 2.6.4 уже есть миграции machine, space, artifact, blob, inbox, env_secret и session_asset. Нужна согласованная копия состояния до первого старта. OpenChamber оставляет minimum 2.2.4. Node 24.14+, Bun 1.4.5, undici 8.12.3. Web и Electron собирают общий packages/web/opencode-server, Docker получает его с web. Установщик явно задаёт OPENCODE_BINARY и сохраняет отдельный CLI для команд и плагинов.
- В protocol/src/groups изменены фильтры session, ошибки SkillLoadError, архивирование, contextUsage/raw, assets, session.active, job.cancel, MCP apps, skill.file, speech, push, machine, automation, space, secret и blob. Клиенту нужны актуальные projection/events, восстановление каталога после запуска плагинов, учёт контекстных токенов. В 2.4+ нет ожидания активации плагинов. Простой первый пустой ответ не основание сбрасывать выбор. В plugin/src/promise остались prompt, context, compaction, execute.before/after, добавлены experimental.step, form, push и Code Mode. GUI API сменился, локальные плагины его не импортируют. В core/src/tool/plugin/subagent.ts остались sessionID и status running, изменён текст последующего background-result.
- Проверены anomalyco/opencode [59605](https://github.com/anomalyco/opencode/issues/59605) открыт и [59606](https://github.com/anomalyco/opencode/issues/59606) закрыт. Criteria доступны, глобальный запуск MCP остаётся риском. Сохранить bundled patches для generate, Windows watcher, HEAD, worker threads, MCP cwd/pooling, HTTP/1.1 и SQLite из 3ed2eb4cb. Отдельно проверять Windows restart, iOS 499 при уходе в фон, Copilot при старой истории без credentialID по открытым сообщениям GitHub.
- Upstream изменил восстановление задач и целей 9092d0068, проверку конкурентного редактирования 9fa3e0f2f, паузу в архиве ad09e3ac5, voice d52dd1dd8 и отзыв фоновых заданий 81641a173. Эти изменения затрагивают и автоматически объединяемые участки.

## Реестр

A означает переход на upstream, B частичное покрытие, C отдельное требование, D устранённая причина, E перенос на новую архитектуру, F требуется доказательство. Пути server/lib относятся к packages/web, UI к packages/ui/src. Статус до реализации означает решение по коду, результаты запусков записываются отдельно.

| Доработка | Назначение | Аналог upstream | Покрытие | Решение | Зависимые изменения | Проверка | Статус |
|---|---|---|---|---|---|---|---|
| agent, command, context, profiles, skills, tool | роли, доступ, ContextScout, ручные команды | native agents/permissions и MCP skills | часть | B, оставить правила в конфиге | normalize-opencode-agent-permissions, OpenCode agent.list | agent-models, config-security, test_contextscout_installation | план |
| task-management/scripts, PIPELINE | PLAN, QUICK, REPLAN, RUN, RELEASE, DAG, review/fix, TDD, evidence | workflows и automation без локальных gate contracts | нет | C, не переносить состояние RUN | stage-cli, snapshots, локи, handover, git worktree, reuse | pipeline-contracts, gate-runner, review-result-evidence | план |
| plugins/pipeline-runtime | выбор модели, делегирование, lease, wake, compaction | subagent, wait, synthetic | часть | B, native hooks с проверкой контекста | result-content, dispatch, capability preflight | pipeline-runtime, subagent-result-content | план |
| github-handoff и outbox | связь issue, PR и RUN | ссылки и VCS | часть | B, оставить контролируемую синхронизацию | linkedIssues, composer, queue, parallel | github-handoff-core, pipeline-github-sync, linkedIssues | план |
| config, providers, plugin-policy | личные плагины и ключи | Claude Agent, встроенная авторизация | часть | B, не возвращать opencode-claude, reboot, legacy scheduler, Telegram skill и v1 migration | merge-user-plugins, trusted paths, provider-oauth | test_user_plugins, telegram-skill-retirement, trusted-paths | план |
| install-opencode-agents, preserve-agent-colors | сохранить model, variant, цвет, отсутствие выбора и личных агентов | нет переустановки управляемых файлов | нет | C, замена только управляемых | retire-opencode-agent-copies, staged config | test_agent_installation, incremental | план |
| generation-state, installed-provenance, journal | источник SHA, восстановление, обновление без потери данных | официальный installer ставит CLI | часть | B, сохранить транзакции | install.sh, runtime user, dependency installer, rollback | generation-state, installed-provenance, install_ref, install_rollback | план |
| unified, root, runtime-store | проверенный пакет, UID, quiescence, profile, systemd | npm без связанного manifest | нет | C, сохранить обязательную проверку SHA и digest | install-openchamber.sh, bootstrap, unit env, health | standard_installer, unified_migration, runtime_store | план |
| broker, deploy, package sudo, verifier | passkey, защищённая квитанция и продолжение в той же сессии | обычный login/passkeys | нет | C, PR 85 и 36 | owner-approval, pipeline-approval, socket, owner checkpoints | owner_passkey, owner_broker, service/resume | план |
| i18n RU | выбор, сохранение, поиск, share, walkthrough | 17 других языков | нет | E, включить новые словари и Telegram | store, intl, settings-helpers, bootstrap, Vite | ru-coverage, messages, build | план |
| Telegram watch | opt-in по сессии, адресаты, approvals, неопределённые отправки | push device/session | часть | C, сохранить журнал и исключение дублей | notifications, session-activity, settings, spaces, shutdown | telegram-watch, delivery, routes | план |
| telegram-notifier, shadow | сверка доставки и состояния SDK | guest events | часть | B, сохранить completion proof и migration | service-host, storage, session-events, bridge | integration, reconcile, migration | план |
| root-service, checkout, server-browser | разделение прав расширений, lifecycle, настройки | guests, vault | часть | E, встроить ограничения в install/update | clone, service, updates, service-host-api | root-extension-lifecycle, root-guest-checkout | план |
| worktree, terminal, spaces | git от нужного UID, ожидание bootstrap, запрет root shell | git/service, spaces | часть | B, сохранить boundary и проверку разрешённых путей | worktreeSessionCreator, NewWorktreeDialog, host | worktree-execution-boundary, terminal | план |
| pipeline и Goal | не создавать и не продолжать цель для pipeline-* | Goal Mode, /goal | часть | E, сохранить beforeCommand и guard PR 35 | proxy body, control, sessions, message queue, scheduled, multi-run | routes, runtime, opencode-proxy, useMultiRunStore | план |
| полный Markdown | история с дочерними вызовами и фактическими временами | exportSession | часть | B, сохранить fullSessionExport | session menu, projection, interrupted-turn-recovery, sync | fullSessionExport, exportSession.timing | план |
| цвет subagent, usage, page answers | метки ролей, суммы и ответы инструментов | toolRow, work-status, renderPage | F | сверить поля и обработчики | agent-tool, openchamber-control, chat | ToolPart, usageHeadline, guestLinks | план |
| выпуск RU | собственный feed, разрешённые workflows, Linux tgz и reuse | upstream release для другого владельца | часть | E, сохранить fork policy и fingerprint | CLI, Electron, mobile, CI, docs | release-workflow-contract, web-package-fingerprint, updater-feed | план |
| check-opencode-pins | один SDK в обоих деревьях | 3 manifest pins | часть | B, использовать webServer вместо Docker CLI, проверять lock и --expected | CI, opencode-v2, flake | check-opencode-pins.test, cross-check | план |
| удалённая база 25eebf7b1 | исключить неиспользуемые части | переработанные вызовы upstream | F | смотреть достижимость, не возвращать старый sign-in | knip, usage, session menus, verify | check:changed, tests | план |

## Последовательность и откат

1. Сохранить контрольные результаты исходных тестов и проверить чистый тег из отдельного worktree. Сравнить пины, API и плагины на изолированном HOME.
2. Объединить деревья от фактической базы 30c70496, разобрать конфликты по назначению, перенести потребителей и тесты. Проверить автоматические слияния и состав workflow.
3. Обновить генерацию OpenCode и lock через Bun, устранить дублирование версии в health. Проверить frozen install, cross-check, линт, типы, тесты, сборку, повторную установку, данные, пакет и различия с чистой целью. Независимое ревью до допуска.
4. После одобрения сначала OpenChamber. До слияния проверить триггер release.yml и не инициировать публикацию без отдельного согласования. Дождаться v2-web-package-<merge SHA>, проверить manifest, package_source_sha, SHA-256 и содержимое. Затем my-opencode. До готовности обоих SHA не запускать обновление с плавающих main.
5. Остановить новые RUN, дождаться покоя, остановить службы, сохранить согласованный снимок БД с WAL, XDG data/config/state, credentials, профиля, пользовательских агентов, broker state, systemd, бинарника и старого пакета с владельцами и правами. Проверить восстановление копии. Установить через install-openchamber.sh с OPENCODE_CONFIG_REF и OPENCHAMBER_REF на проверенных SHA. Сверить health, provenance, UID, роли, историю, доставку и approvals.
6. При ошибке остановить службы, отдельно сохранить новые данные, вернуть парные SHA и пакет, восстановить согласованный снимок до миграций, проверить права и health. Не запускать старый CLI на преобразованной рабочей БД. Сверить незавершённые отправки и решения перед повтором.

## Журнал

- PASS до правок. Удалённые main совпали с HEAD, cross-check 2.3.2 / 2.8.0. На 648629b67 прошли 54 проверки RU, полного экспорта, связанных задач и пинов. Чистый aaf3baa81 установился через Bun 1.4.5 с frozen lockfile, 1671 пакет.
- ba46810 зафиксировал план до интеграции. Сравнение старой ветки в отдельных worktree дало 2784 PASS, 2 FAIL и 4 пропуска для web. Условия повтора включают явный umask 022 и изолированные настройки Git. В старом окружении отсутствует sudo. Сценарий смешанного регистра /Pipeline-Run воспроизвёл добавление Goal до правки.
- 8e663f4 синхронизировал дистрибутив и CI. PASS для frozen lock, bash -n, кросс-проверки шести пакетов и трёх версий OpenChamber. Из 14 shell suites прошли 13, test_install_ref_handover.sh требует sudo. Python обнаружил 43 теста, четыре пропуска и две ошибки инициализации окружения без sudo. Не выполнять привилегированные пробы на рабочем сервере.
- PASS для реального CLI на изолированных XDG. Сессия с кириллическим заголовком сохранила ID после 2.3.2 → 2.6.4 → 2.6.4, фиктивный auth.json сохранил содержимое и 0600, PRAGMA integrity_check вернул ok после каждого запуска. На копии 2.6.6 результаты те же и присутствует новый столбец doorbell. NOT RUN для очереди с незавершённой работой и отката активных вызовов. Это ограничивает выводы о 2.6.6.
- 64623d9a6 в openchamber-ru интегрирует aaf3baa81 через явный merge-base 30c70496. A для выбора каталога page answer и воспроизведения прочитанного тела в proxy. Их дают getDirectoryForSession и replayParsedBody. E для маршрутов Goal и отложенного запуска фоновых обработчиков. Новый requireListedDefault предотвращает неявную отправку другой модели. Высвобождённый ранее HandToLeadMenu имеет нового потребителя. Выведенный ClaudeCodeSignIn, скрипт установки upstream и автоматизация issue-intake не включены. Удалён не применимый к форку тест отсутствующего workflow, отсутствие workflow проверяет check-fork-release-policy. Тест changed-gate оставлен со штатной реализацией на ubuntu-24.04.
- PASS для 37 проверок release policy, reuse, fingerprint, changed-gate и Electron menu. Для workflow_run явный null в .github/release-request.json означает отсутствие разрешения на выпуск, проверка несовпадающей версии по-прежнему отклоняет запрос. Ночной Canary ограничен upstream. Дополнительная проверка пользователя перед изменением release-request обязательна. PASS Electron prepare и verify на Node linux-x64. PASS Telegram smoke с CLI 2.6.4 без внешней отправки. PASS для тестовой замены CLI 2.3.2 → 2.6.4 в incremental installer и загрузки OpenCode.make, github-handoff и pipeline-runtime через Bun.
- Независимая сверка выявила четыре риска. В 64623d9a6 учтены нечувствительность pipeline к регистру, изоляция scratch для Git, сохранение portableSources при повторной установке, включение account-core в fingerprint и проверку архива. Ранее изменённый account-core давал прежний fingerprint, после исправления тест зелёный.
