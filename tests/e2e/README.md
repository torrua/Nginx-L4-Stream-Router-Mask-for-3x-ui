# Docker E2E-стенд (ручной и автоматический режимы)

Стенд запускает чистые контейнеры **Ubuntu 24.04** и **Debian 12** с настоящим `systemd` (PID 1) и проверяет:

- готовность `systemd` внутри контейнера;
- CLI-флаги (`--help`, `--version`, `--gen-config` + `bash -n`);
- **автоматический режим** (`--auto --non-interactive`) для `web-stack` и `awg-only`;
- **ручной (интерактивный) режим** через настоящий PTY (`pexpect`): проверку невалидного ввода (`9` → ошибка → `3`), ввод параметров AmneziaWG, подтверждение плана и сохранение конфигурации;
- опционально (`E2E_REAL_INSTALL=1`) — **полную реальную установку** + `nginx -t` + `systemctl is-active nginx` + `uninstall.sh`.

> Файл назван `verify_modes.py`, чтобы не попадать в обычный прогон `python -m unittest discover -s tests -p "test_*.py"`.

## Быстрый запуск (локально или на тестовом VPS)

```bash
# 1. Поднять чистые systemd-контейнеры
docker compose -f tests/e2e/docker-compose.yml up -d --build target-ubuntu target-debian

# 2. Запустить E2E-тесты (ручной + автоматический режимы)
docker compose -f tests/e2e/docker-compose.yml --profile run run --build --rm runner

# 3. Убрать стенд
docker compose -f tests/e2e/docker-compose.yml --profile run down -v
```

## Полный прогон с реальной установкой (на тестовом VPS)

```bash
E2E_REAL_INSTALL=1 E2E_DOMAIN=test.example.com E2E_EMAIL=admin@example.com \
  docker compose -f tests/e2e/docker-compose.yml --profile run run --rm runner
```

## Проверка уже развёрнутого сервера (standalone)

Скрипт [verify_state.py](verify_state.py) можно запускать напрямую на VPS после **ручной или автоматической** установки — он проверяет права на конфиг, сохранённые настройки, открытые/закрытые порты (что внутренние порты панели/подписок не торчат наружу), `nginx -t`, HTTP-ответ сервера и отсутствие упавших `systemd`-юнитов:

```bash
python3 tests/e2e/verify_state.py --config /etc/server-setup.env --profile web
# или для автономного AmneziaWG:
python3 tests/e2e/verify_state.py --config /etc/server-setup.env --profile awg
# для машиночитаемого отчёта:
python3 tests/e2e/verify_state.py --config /etc/server-setup.env --profile web --json
```

## Ограничения Docker

Контейнер делит ядро с хостом, поэтому **DKMS-модуль AmneziaWG**, **реальную перезагрузку VPS** и **Dokploy (требует DinD)** финально проверяйте на тестовом VPS / KVM VM.
