# Релиз v9.8.0 — Комплексный харденинг безопасности, продакшн-доработка `prepare-server.sh`, улучшения протоколов и Docker systemd E2E CI

**Дата:** 27 декабря 2026 г.  
**Версия:** v9.8.0

Релиз v9.8.0 объединяет 36 коммитов после v9.7.4: масштабный многоэтапный аудит и укрепление безопасности всего стека, продакшн-переработку `prepare-server.sh` с сохранением состояния и откатом SSH, обновления маскировки Hysteria 2 / xHTTP / REALITY, валидатор AmneziaWG 3.1 и автоматизированные Docker systemd E2E-тесты в CI.

---

## 🔒 Ключевые изменения по безопасности

* **Защита от инъекции и LPE:** усилена загрузка `.env`/конфигураций, заблокированы риски CWD/sibling/`sys.path` при запуске от `root`.
* **Безопасная работа с временными файлами и загрузками:** убраны предсказуемые пути в `/tmp`, используется безопасный `mktemp`, проверяются коды выхода `tar`, удалено неподтверждённое зеркало `ghfast.top`, закреплены SHA-256 хеши для `sing-box-masque`, `caddy-naive`, `dnstt-server` и `mita`.
* **Безопасная инициализация 3X-UI:** учётные данные передаются через переменные окружения (`XUI_NONINTERACTIVE=1`, `XUI_USERNAME`, `XUI_PASSWORD`, `XUI_PANEL_PORT`, `XUI_WEB_BASE_PATH`) вместо передачи через stdin; владелец статического webroot установлен в `root`.
* **Изоляция подписок Mieru:** встраивание общих учётных данных Mieru в `subClashTemplate` отключено по умолчанию для предотвращения утечки пароля между подписчиками (для single-user включается явно через `MIERU_SHARE_IN_CLASH=1`).
* **Харденинг Nginx диагностики:** для `/__diag_auth` и `diag` ограничены HTTP-методы (`limit_except GET HEAD`), зафиксирован `proxy_method GET` и добавлен перехват статуса `306`.
* **Права доступа и fail-closed:** усилены проверки `lock.sh`, `checkpoint`, `backup`, `node-token`, `AdGuardHome`, `awg0` hooks, `mieru-mgr`/`mita`, `mtr-backend.py`, `log-export.sh`, `uninstall.sh` и `reality_scanner`.
* **Сетевой харденинг:** отключён MPTCP (`net.mptcp.enabled = 0`) и заблокирован модуль ядра `sctp`.

---

## ⚙️ Новые возможности и улучшения

### 1. Продакшн-доработка `prepare-server.sh`
* Поддержка сохранения состояния и продолжения после сбоя: `--resume`, `--reset-state`, `--state-file` (по умолчанию `/var/lib/vpn-stack/prepare-server.state`).
* Неинтерактивный и проверочный режимы: `--non-interactive`, `-y/--yes`, `--dry-run` и полный набор CLI-флагов для SSH, UFW, Fail2ban, Zapret и 3X-UI.
* Атомарное применение настроек SSH с валидацией ключей и автоматическим откатом (rollback) при ошибке до включения UFW.
* Покрытие тестами в `tests/test_prepare_server.py`.

### 2. Протоколы и маскировка
* **Hysteria 2:** masquerade перенесён на выделенный локальный эндпоинт `http://127.0.0.1:8088` без ACME-обработчика; добавлена опциональная обфускация `salamander` через `HYSTERIA2_OBFS_PASSWORD`.
* **VLESS xHTTP:** добавлены заголовки паддинга `xPaddingPlacement: header`, `xPaddingHeader: X-Amz-Meta-Trace`, `xPaddingMethod: tokenish`.
* **REALITY Scanner:** добавлены ограничение размера leaf-сертификата (`7500` байт) и резервный список B2B/видеоконференц-доменов (`B2B_FALLBACK_CANDIDATES`).
* **AmneziaWG:** добавлен валидатор параметров v3.1 (`tests/test_awg_validator.py`) и сборка DKMS с `-j1` на VPS с малым объёмом RAM.

### 3. Стабильность и CI
* В `src/system/optimize.sh` сохранены `getty@tty1`, заголовки ядра DKMS и `g++`, сужена очистка `authorized_keys` в cloud-init.
* Улучшена совместимость с Alpine Linux / OpenRC и атомарная работа с `clientsTable`.
* Добавлен workflow `.github/workflows/e2e-docker.yml` с E2E-тестами systemd в Docker (Debian/Ubuntu).
* Исправлены 4 падающих теста в CI.

---

## 📦 Обновление до v9.8.0

```bash
curl -sSL "https://raw.githubusercontent.com/torrua/Nginx-L4-Stream-Router-Mask-for-3x-ui/main/setup.sh?v=$(date +%s)" | sudo bash
```

> При использовании общего `subClashTemplate` в single-user режиме с Mieru задайте `MIERU_SHARE_IN_CLASH=1`.
