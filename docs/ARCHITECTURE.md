Текущий порядок выполнения: [поток установки](INSTALLATION_FLOW.md). `setup.sh` является единым сценарием установки; установка во время опроса отключена.

[← Назад к главному README](../README.md) | [🚀 Пошаговое руководство для новичков](BEGINNER_GUIDE.md) | [📋 Бэклог задач (РФ)](BACKLOG.md)

---

# 🛡️ Техническая архитектура: Hardened VPS & Nginx L4 Stream Router для 3X-UI (v9.8.0)

> **Полное техническое руководство для системных администраторов и инженеров:**  
> Архитектура L4/L7 маршрутизации, защита от зацикливания пакетов (Anti-Loop 9443), универсальный префлайт-инспектор конфликтов портов, отказоустойчивость через сокеты в оперативной памяти, адаптивный HTTP/2 Nginx, тюнинг буферов xHTTP, DNS-подсистема AdGuard Home, безопасность и динамическая адресация AmneziaWG, ручная настройка инбаундов 3X-UI, правила файрвола UFW, диагностика, бэкапы и эталонные JSON-конфигурации.

---

## 📋 Содержание

1. [Этап 1: Первичная подготовка и укрепление ОС (`prepare-server.sh` / `setup.sh`)](#1-этап-1-первичная-подготовка-и-укрепление-ос-prepare-serversh)
2. [Этап 2: Архитектура маршрутизации Nginx Stream L4/L7 (`setup.sh`)](#2-этап-2-архитектура-маршрутизации-nginx-stream-l4l7-setupsh)
   * [2.1. Сценарий 1: Steal-Oneself REALITY (Anti-Loop 9443 и L4 Failover)](#21-сценарий-1-steal-oneself-reality-anti-loop-9443-и-l4-failover)
   * [2.2. Сценарий 2: Classic External REALITY (Внешний камуфляж)](#22-сценарий-2-classic-external-reality-внешний-камуфляж)
   * [2.3. Шлюз VLESS xHTTP (Stream-One/Up + VLESSENC + XMUX) и адаптивный HTTP/2](#23-шлюз-vless-xhttp-stream-oneup--vlessenc--xmux-и-адаптивный-http2)
   * [2.4. Опциональный модуль AdGuard Home: Приватный DoH + Split-DNS](#24-опциональный-модуль-adguard-home-приватный-doh--split-dns)
   * [2.5. Скоростные UDP-туннели: Hysteria 2 и AmneziaWG (динамический аллокатор и безопасность)](#25-скоростные-udp-туннели-hysteria-2-и-amneziawg-динамический-аллокатор-и-безопасность)
   * [2.6. Межпроцессная связь через Unix Sockets в RAM](#26-межпроцессная-связь-через-unix-sockets-в-ram)
   * [2.7. Подсистема интерактивного мастера, префлайт-инспектор и отказоустойчивость (v7.5.0)](#27-подсистема-интерактивного-мастера-префлайт-инспектор-и-отказоустойчивость-v750)
   * [2.8. Протоколы нового поколения: Shadowsocks 2022, TUIC v5 и Telegram MTProxy](#28-протоколы-нового-поколения-shadowsocks-2022-tuic-v5-и-telegram-mtproxy)
   * [2.9. Автономный шлюз AmneziaWG (awg-mgr) и Pure-Python Curve25519](#29-автономный-шлюз-amneziawg-awg-mgr-и-pure-python-curve25519)
   * [2.10. Протоколы следующего поколения и интеграция с Dokploy (MASQUE, ShadowTLS v4, NaïveProxy, Mieru, Zapret, Wstunnel)](#210-протоколы-следующего-поколения-и-интеграция-с-dokploy)
   * [2.11. Встроенный веб-портал диагностики LibreSpeed + MTR с SSO-авторизацией](#211-встроенный-веб-портал-диагностики-librespeed--mtr-с-sso-авторизацией)
3. [Схема движения сетевого трафика (Mermaid)](#3-схема-движения-сетевого-трафика)
4. [Совместимость клиентских приложений](#4-совместимость-клиентских-приложений)
5. [Настройка брандмауэра UFW (Защита от сканирования)](#5-настройка-брандмауэра-ufw-защита-от-сканирования)
6. [Пошаговая ручная настройка 3X-UI в веб-интерфейсе](#6-пошаговая-ручная-настройка-3x-ui-в-веб-интерфейсе)
   * [6.1. Синхронизация путей панели, подписок и общих параметров](#61-синхронизация-путей-панели-подписок-и-общих-параметров)
   * [6.2. Конфигурирование инбаундов](#62-конфигурирование-инбаундов)
   * [6.3. Синхронизация реестра клиентов (Multi-Table Client Registry Sync)](#63-синхронизация-реестра-клиентов-multi-table-client-registry-sync)
   * [6.4. Движок именования подключений и префикс сервера (`SERVER_PREFIX`)](#64-движок-именования-подключений-и-префикс-сервера-server_prefix)
7. [Клиентские ссылки подписки (External Proxy и раздел «Хосты»)](#7-клиентские-ссылки-подписки-external-proxy-и-раздел-хосты)
8. [Эксплуатация AdGuard Home DoH и подключение роутера](#8-эксплуатация-adguard-home-doh-и-подключение-роутера)
   * [8.1. Доступ к панели управления (Режим 1 vs Режим 2)](#81-доступ-к-панели-управления)
   * [8.2. Подключение домашнего роутера (Keenetic / OpenWrt)](#82-подключение-домашнего-роутера-на-примере-keenetic)
   * [8.3. Фильтрация рекламы внутри VPN (3X-UI)](#83-фильтрация-рекламы-внутри-vpn-3x-ui)
9. [Экспресс-диагностика и проверка узлов (Health Check)](#9-экспресс-диагностика-и-проверка-состояния-узлов)
   * [9.1. Встроенный автоматический аудит (`--check` / `--doctor`)](#91-встроенный-автоматический-аудит---check----doctor)
   * [9.2. Безопасный аудит базы SQLite и Nginx без записи (`--dry-run`)](#92-безопасный-аудит-базы-sqlite-и-nginx-без-записи---dry-run)
   * [9.3. Режим расширенной отладки (`--debug` / `DEBUG_MODE=1`)](#93-режим-расширенной-отладки---debug--debug_mode1)
   * [9.4. Встроенная веб-диагностика сетевого канала (LibreSpeed + MTR)](#94-встроенная-веб-диагностика-сетевого-канала-librespeed--mtr)
   * [9.5. Защищенный мультиканальный экспорт отладочных логов (`log-export.sh`)](#95-защищенный-мультиканальный-экспорт-отладочных-логов-log-exportsh)
   * [9.6. Ручные команды поэлементной диагностики](#96-ручные-команды-поэлементной-диагностики)
10. [Автоматическое продление SSL-сертификатов](#10-автоматическое-продление-ssl-сертификатов)
11. [Транзакционное резервное копирование, безопасное восстановление и откат](#11-транзакционное-резервное-копирование-и-безопасное-восстановление)
   * [11.6. Безопасная деинсталляция и гарантированный откат системы (`uninstall.sh`)](#116-безопасная-деинсталляция-и-гарантированный-откат-системы-uninstallsh)
12. [Эталонные JSON-шаблоны инбаундов Xray](#12-эталонные-json-шаблоны-инбаундов-xray)
13. [Исходящая маршрутизация (Egress): Cloudflare WARP и Smart Routing](#13-исходящая-маршрутизация-egress-cloudflare-warp-и-smart-routing)
14. [Глобальный профиль роутинга и безопасности Xray (`xrayTemplateConfig`)](#14-глобальный-профиль-роутинга-и-безопасности-xray-xraytemplateconfig)
   * [14.1. Архитектурные требования безопасности](#141-архитектурные-требования-безопасности)
   * [14.2. Эталонный фрагмент правил маршрутизации (`routing.rules`)](#142-эталонный-фрагмент-правил-маршрутизации-routingrules)
   * [14.3. Автообновление баз маршрутизации (Geo-Update Timer)](#143-автообновление-баз-маршрутизации-geo-update-timer)
15. [Модульная кодовая база и система сборки (`src/` & `scripts/build.py`)](#15-модульная-кодовая-база-и-система-сборки-src--scriptsbuildpy)

---

## 1. Этап 1: Первичная подготовка и укрепление ОС (`prepare-server.sh`)

Скрипт первичной настройки подготавливает чистую операционную систему (Ubuntu 20.04/22.04/24.04 или Debian 11/12) перед установкой маршрутизатора:

### 1.1. Сетевой стек и BBR
В `/etc/sysctl.d/99-vps-hardening.conf` прописываются оптимизации ядра:
```ini
# Алгоритм BBR от Google и сетевые очереди FQ (Fair Queueing)
net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = bbr

# Полное отключение IPv6 (предотвращает утечки DNS и трафика)
net.ipv6.conf.all.disable_ipv6 = 1
net.ipv6.conf.default.disable_ipv6 = 1
net.ipv6.conf.lo.disable_ipv6 = 1

# Защита таблицы conntrack от зависших сессий (разрывы ТСПУ/DPI без FIN/RST)
net.netfilter.nf_conntrack_max = 262144
net.netfilter.nf_conntrack_tcp_timeout_established = 1800
net.netfilter.nf_conntrack_tcp_timeout_close_wait = 30
net.netfilter.nf_conntrack_tcp_timeout_fin_wait = 30
net.netfilter.nf_conntrack_tcp_timeout_time_wait = 30
```
* **Очистка conntrack от зомби-сессий:** Сокращение таймаута неактивных TCP-сессий со стандартных 5 суток (`432000` с) до 30 минут (`1800` с) исключает исчерпание слотов соединений при тихих разрывах сессий DPI/ТСПУ и мобильных клиентов AmneziaWG.
* **Загрузчик GRUB:** Параметр `ipv6.disable=1` внедряется в `GRUB_CMDLINE_LINUX_DEFAULT` для аппаратного отключения стека IPv6 на этапе инициализации ядра.
* **Защита от сброса параметров облаком:** Добавляется задание Cron (`@reboot sleep 10 && sysctl --system`), повторно накатывающее параметры sysctl через 10 секунд после старта сети виртуализации.

### 1.2. Безопасность SSH
* Перенос порта демона SSH со стандартного 22 на нестандартный порт (по умолчанию в диапазоне `22–65535`, рекомендуется `1984`).
* Генерация или добавление криптостойких ключей Ed25519 (`ssh-keygen -t ed25519`).
* Возможность полного отключения аутентификации по паролю (`PasswordAuthentication no`) после добавления публичного ключа.
* **Атомарный откат (Rollback) и возобновление (`prepare-server.sh` v9.8.0+):** перед включением UFW изменения SSH применяются атомарно с проверкой и автоматическим откатом при ошибке; поддержаны флаги `--resume`, `--dry-run`, `--non-interactive`, `--reset-state`, `--state-file` (state по умолчанию в `/var/lib/vpn-stack/prepare-server.state`), а также отключение MPTCP (`net.mptcp.enabled = 0`) и блокировка неиспользуемого модуля ядра `sctp` (`/etc/modprobe.d/disable-sctp.conf`).

### 1.3. Базовый файрвол (UFW)
* Политика по умолчанию: `ufw default deny incoming` и `ufw default allow outgoing`.
* Разрешение входящих: порт SSH, `80/TCP` (для ACME HTTP-01 challenge), `443/TCP`, `443/UDP`.
* Блокировка ответов на внешние ICMP Echo (Ping) для скрытия VPS от автоматических сканеров подсетей.

### 1.4. Инсталляция 3X-UI, параметры по умолчанию и оптимизация базы данных
* Установка панели 3X-UI на локальный порт без внешнего SSL (терминация TLS делегируется Nginx).
* **Режим WAL (Write-Ahead Logging):** Включение WAL в SQLite для `x-ui.db` исключает взаимные блокировки (`database is locked`) при одновременных запросах клиентов и сборе статистики.
* **Автоматические параметры панели (`settings`):**
  * `timeLocation`: автоматическая синхронизация с часовым поясом хоста (устраняет сдвиг в графиках трафика и сроках действия подписок).
  * `subUpdates = "1"`, `subEncrypt = "true"`: интервал автообновления подписки 1 час и Base64-шифрование содержимого подписки.
  * `subClashEnable = "true"`, `subJsonEnable = "true"`: нативная поддержка профилей Clash/Mihomo и JSON/Sing-box на изолированных путях.
  * `webListen = "127.0.0.1"`, `subListen = "127.0.0.1"`: закрытие веб-панели и эндпоинта подписок на localhost при активном Nginx для исключения прямого обхода защитного прокси.
* **Базовый профиль ядра Xray (`xrayTemplateConfig`):**
  * `queryStrategy: "UseIPv4"`: принудительный IPv4-резолвинг для исключения задержек из-за нестабильных IPv6 маршрутов.
  * `loglevel: "warning"`: минимизация шума в логах с сохранением регистрации ошибок.
  * `outbound: blocked (blackhole)`: правила блокировки исходящего спама на TCP-порт `25` и пресечение SSRF-атак на приватные диапазоны хоста (`127.0.0.0/8`, `10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`, `geoip:private`).

---

## 2. Этап 2: Архитектура маршрутизации Nginx Stream L4/L7 (`setup.sh`)

Скрипт разворачивает Nginx Mainline с модулями `stream` и `http2`, обеспечивая совместимость с **Xray-core 24.9.27+ / 25.x / 26.x**:

### 2.0. Сквозная схема движения трафика (Traffic Flow Architecture)

```mermaid
flowchart TD
    subgraph Clients["📱 Клиенты (iOS, Android, Windows, macOS, Linux, Keenetic / OpenWrt)"]
        BrowserUser["🌐 Обычный браузер / Поисковый бот / Сканер Censys"]
        VpnReality["🛡️ VPN: VLESS REALITY (Happ / v2rayNG / v2rayN)"]
        VpnWeb["🔒 VPN: VLESS xHTTP / Wstunnel (Строгие корпоративные сети)"]
        AmneziaClient["⚡ AmneziaWG v3.1 / v2.0 (Мобильные операторы 4G/5G / Keenetic)"]
        NextGenClient["🚀 Next-Gen: Hysteria 2 / TUIC v5 / MASQUE / Shadowsocks 2022 / MTProxy"]
    end

    subgraph Port443["🚪 Единый входной порт: TCP 443 (Nginx Stream L4 Router)"]
        StreamRouter{"Nginx L4 Stream SNI Router\n(Определение домена без расшифровки TLS)"}
    end

    subgraph DedicatedPorts["📡 Выделенные порты протоколов"]
        PortHy2["UDP 443: Hysteria 2 (QUIC Brutal CC)"]
        PortAWG["UDP 8443 (v3.1) / UDP 8444 (v2.0): 3X-UI AmneziaWG"]
        PortAWGStand["UDP 8445: Автономный сервер AmneziaWG (awg-mgr)"]
        PortTUIC["UDP 8448: TUIC v5 (QUIC 0-RTT BBR)"]
        PortMASQUE["UDP 8449: MASQUE (Sing-box HTTP/3 Datagrams)"]
        PortSS["TCP/UDP 8388: Shadowsocks 2022"]
        PortMTP["TCP 8444: Telegram MTProxy (FakeTLS)"]
        PortNaive["TCP 8446: NaïveProxy (Caddy)"]
        PortDNSTT["UDP 53053: DNSTT DoH Tunnel"]
    end

    subgraph Inbounds["⚙️ Внутренние службы и ядро Xray"]
        NginxL7["Nginx L7 Web-Server\n(unix:/dev/shm/nginx-http.sock)"]
        MirrorSite["🎭 Сайт-маскировка (Decoy Mirror)\n/var/www/html"]
        Panel3XUI["🎛️ Защищенная панель 3X-UI\nПорт 10443 (Секретный путь)"]
        SubService["📋 Сервер подписок\nПорт 55443 (JSON / Base64 / Clash)"]
        XrayRealitySteal["🛡️ Xray: VLESS Steal-Oneself\n(Поддомен cdn.* :45443)"]
        XrayRealityClassic["🕶️ Xray: VLESS Classic External\n(Внешние SNI :46443)"]
        XrayXHTTP["🚀 Xray: VLESS xHTTP Stream\n(:50443 через Nginx H2C/gRPC)"]
        AmneziaCore["⚡ AmneziaWG Kernel DKMS (awg0)"]
        SingBox["📦 Sing-box (MASQUE RFC 9484)"]
        ShadowTLS["🍏 ShadowTLS v4 -> SS-2022 :8388 / Apple Decoy"]
        WstunnelServ["🌐 Wstunnel Server :8080"]
        AdGuard["🛡️ AdGuard Home DNS (:3000 / DoH)"]
    end

    subgraph Outbound["🌍 Умная маршрутизация исходящего трафика (Smart Outbound Routing)"]
        DirectOut["⚡ DIRECT (Прямой выход с IP вашего VPS)\nYouTube, Российские сервисы (.ru, Госуслуги, Банки)"]
        WarpOut["🛡️ Cloudflare WARP Outbound (WireGuard MTU 1280)\nGoogle, OpenAI ChatGPT, Claude, Gemini, Cloudflare Turnstile"]
    end

    %% Маршрутизация соединений
    BrowserUser -->|"HTTPS GET / Сканирование IP"| StreamRouter
    VpnReality -->|"SNI: cdn.domain.com"| StreamRouter
    VpnReality -->|"SNI: gateway.icloud.com"| StreamRouter
    VpnWeb -->|"SNI: domain.com (xHTTP/Wstunnel)"| StreamRouter

    StreamRouter -->|"SNI: основной домен"| NginxL7
    StreamRouter -->|"SNI: cdn.* (Свой сайт)"| XrayRealitySteal
    StreamRouter -->|"SNI: внешний сайт"| XrayRealityClassic
    StreamRouter -->|"SNI: Apple gateway.icloud.com"| ShadowTLS

    NginxL7 -->|"Обычный посетитель / Бот"| MirrorSite
    NginxL7 -->|"/secret-panel-path/"| Panel3XUI
    NginxL7 -->|"/secret-sub-path/"| SubService
    NginxL7 -->|"/secret-xhttp-path/"| XrayXHTTP
    NginxL7 -->|"/wstunnel-prefix/"| WstunnelServ

    AmneziaClient --> PortAWG & PortAWGStand
    NextGenClient --> PortHy2 & PortTUIC & PortMASQUE & PortSS & PortMTP & PortNaive & PortDNSTT

    PortAWG --> AmneziaCore
    PortAWGStand --> AmneziaCore
    PortMASQUE --> SingBox
    WstunnelServ --> AmneziaCore
    PortDNSTT --> PortSS

    %% Исходящий трафик
    XrayRealitySteal & XrayRealityClassic & XrayXHTTP & SingBox & PortSS & PortHy2 & PortTUIC -->|"Умная маршрутизация Xray"| DirectOut
    XrayRealitySteal & XrayRealityClassic & XrayXHTTP & SingBox & PortSS & PortHy2 & PortTUIC -->|"AI & Обход капч"| WarpOut
```

### 2.1. Сценарий 1: VLESS REALITY под собственный поддомен (защита от зацикливания Anti-Loop 9443)
* **Изоляция сертификатов:** Сертификаты Let's Encrypt выпускаются строго под каждый зарегистрированный домен (`--cert-name "$dom"`).
* **Маршрутизация TLS-потока:** Входящий TLS-поток маршрутизируется модулем Nginx Stream на локальный порт Xray REALITY (`127.0.0.1:45443`).
* **Защита Anti-Loop (Порт 9443):** При подключении обычного браузера или сканера DPI ядро Xray перенаправляет (*fallback*) запрос на изолированный порт **`127.0.0.1:9443`** с заголовком PROXY-протокола (`xver: 1`). Этот порт обрабатывается внутренним сервером Nginx в обход внешнего порта 443, полностью исключая зацикливание пакетов.
* **Резервный сокет (L4 Failover Backup):** В апстрим Nginx Stream добавлен резервный сокет `server unix:/dev/shm/nginx-http.sock backup;`. Если сервис Xray временно остановлен или перезагружается, Nginx автоматически перехватывает трафик и отдаёт маск-сайт с валидным сертификатом без ошибки отказа соединения (`Connection Refused`).

#### 2.1.1. Резервный режим VLESS Steal-Oneself Backup (`ENABLE_STEAL_COMPAT`)
* **Инбаунд совместимости (`static.<домен>`, порт `47443`):** Для клиентских сред и сетей, в которых заблокирован или не поддерживается протокол `xtls-rprx-vision`, стек предоставляет выделенный инбаунд Steal-Oneself с `flow: ""` (чистый TCP без Vision).
* **Сквозная изоляция:** Трафик направляется через Nginx Stream Router на локальный порт `127.0.0.1:47443`. При обращении обычного браузера Xray перенаправляет (*fallback*) запрос на изолированный порт `9443` с заголовком PROXY-протокола (`xver: 1`), полностью исключая зацикливание пакетов.
* **Поддержка в подписках:** Инбаунд автоматически включается в подписку как отдельный резервный узел `VLESS Steal Backup (static.<домен>)`.

### 2.2. Сценарий 2: VLESS REALITY под внешние сервисы (внешняя маскировка)
* **Проверенные внешние SNI:** В качестве цели маскировки используется стабильный домен Apple с поддержкой TLS 1.3 и H2 — **`gateway.icloud.com`** *(вместо устаревшего и заблокированного `swdist.microsoft.com`)*.
* **Автономный REALITY сканер и построение пула SNI (`src/xray/reality_scanner.py`):**
  * Чистая реализация на Python без внешних бинарных зависимостей: выполняет TLS 1.3 handshake с ALPN `h2`, Curve `X25519` и измерение RTT-задержки до целевых серверов в миллисекундах.
  * Извлечение Subject Alternative Names (SAN) через SSL-контекст и собственный парсер ASN.1 DER.
  * Интеллектуальная фильтрация служебных поддоменов (`qa`, `test`, `dev`, `stage`, `corp` и др.), очистка wildcard-префиксов `*.` и отбор 3–5 доменов в единый пул с клиентской авторотацией (`shuffle_host=1`).
* **Разделение портов:** Каждому внешнему пулу назначается независимый локальный порт (`46443`, `47443` и т.д.), что исключает взаимные коллизии.

### 2.3. Шлюз VLESS xHTTP (Stream-One/Up + VLESSENC + XMUX)
* **Нативное H2C-проксирование (`proxy_http_version 2`):** В Nginx Mainline проксирование к Xray xHTTP выполняется через честный протокол HTTP/2 без промежуточного преобразования в gRPC или деградации до HTTP/1.1.
* **Тюнинг буфера приёма (`http2_recv_buffer_size 16m`):** Расширенный буфер воркеров Nginx и сокетные Keepalive (`proxy_socket_keepalive on; tcp_nodelay on;`) исключают деградацию скорости при передаче тяжёлых файлов.
* **Поддержка режимов Stream-One и Stream-Up:** Nginx валидирует методы `GET` и `POST` (`if ($request_method !~ ^(GET|POST)$) { return 404; }`). Это обеспечивает работу как полнодуплексного `stream-one`, так и двухпоточного `stream-up` (где входящий поток Downlink использует метод `GET`).
* **Стабилизация буферов (`noSSEHeader: true`):** Отключение заголовков Server-Sent Events исключает задержки буферизации в Nginx и внешних CDN.
* **Сквозное шифрование `vlessenc` (ML-KEM-768):** Полезная нагрузка защищается квантово-устойчивым ключом шифрования на уровне протокола VLESS.
* **Совместимость клиентов (`flow: none`):** В связке с xHTTP протокол `xtls-rprx-vision` отключён (`flow: none`), так как клиенты Sing-box и Happ требуют чистый TCP для Vision. Шифрование и безопасность полностью обеспечиваются механизмом `vlessenc`.
* **Архитектурный пул соединений XMUX:** Параметры `"maxConcurrency": "0"` совместно с явным `"maxConnections": "1-3"`, ротацией `"cMaxReuseTimes": "300-600"` и тайм-аутами ротации объединяют параллельные сессии в 1–3 TCP-соединения, минимизируя заметность хендшейков для систем DPI.
* **Паддинг заголовков:** Случайный шум в HTTP-заголовках (`xPaddingBytes: 100-500`, ключ `X-Amz-Meta-Trace`).
* **Адаптивный синтаксис HTTP/2 (`determine_nginx_http2_mode`):** Движок динамически анализирует версию установленного Nginx: для Nginx >= 1.25.1 активирует директиву `http2 on;`, а для легаси Nginx < 1.25.1 генерирует директиву `listen ... http2;`, обеспечивая валидность синтаксиса и успешное прохождение `nginx -t`.

### 2.4. Опциональный модуль AdGuard Home: Приватный DoH + Split-DNS
* **Два архитектурных режима развёртывания:**
  * **Режим 1 (по умолчанию / на основном домене):** DoH обслуживается по пути `https://yourdomain.online/dns-query/CLIENT_ID` без необходимости создавать отдельный поддомен или выпускать дополнительный SSL-сертификат. Запросы на корень `/dns-query` (без ClientID) сбрасываются правилом Nginx (`return 404;`), а веб-панель AdGuard Home слушает локально на `127.0.0.1:3000` (доступна администратору через SSH-туннель: `ssh -L 3000:127.0.0.1:3000 user@SERVER_IP`), полностью скрывая наличие DNS-сервера от внешних сканеров.
  * **Режим 2 (на отдельном поддомене `dns.yourdomain.online`):** веб-интерфейс проксируется Nginx на `https://dns.yourdomain.online/`, а DoH доступен по адресу `https://dns.yourdomain.online/dns-query/CLIENT_ID`. Требует отдельной DNS A-записи.
* **Защита от перехвата DNS:** Клиентские устройства и роутеры (Keenetic, OpenWrt) обращаются к серверу по протоколу DoH (порт 443, TLS 1.3), исключая блокировку UDP 53 и подмену ответов.
* **Защита от открытого резолвера (ClientID):** Поддержка токена в URL (`/dns-query/SECRET_KEY`). Запросы без валидного токена сбрасываются со статусом `REFUSED` или `404`.
* **Пул апстримов (Split-DNS):**
  * Национальные зоны (`.ru`, `.рф`, `.kz`, `.by`, `.su`) направляются на Яндекс DoH (`77.88.8.8:443`) для корректной работы гео-зависимых сервисов и банков.
  * Видеосерверы YouTube и сервисы Google (`googlevideo.com`, `youtube.com`, `1e100.net`) направляются на HTTP/3-резолвер Google (`h3://dns.google/dns-query`).
  * Остальные мировые запросы обслуживаются через DNS-over-QUIC (DoQ) и HTTP/3 (Quad9, NextDNS, ControlD, Cloudflare).
* **Интеграция с 3X-UI и изоляция портов:** Локальный DNS-резолвер AdGuard Home привязывается к порту `10053` (`PORT_AGH_DNS`, `127.0.0.1:10053`), что полностью предотвращает конфликт с системным резолвером `systemd-resolved` на 53 порту. Трафик всех туннелей автоматически фильтруется локальным AdGuard Home (скрипт `configure-panel.sh` и `reconcile.py` прописывают `[{"address": "127.0.0.1", "port": 10053}]` в DNS шаблона Xray).

### 2.5. Скоростные UDP-туннели: Hysteria 2 и AmneziaWG (динамический аллокатор и безопасность)
* **Hysteria 2 на `443/UDP`:** Сверхскоростной транспорт на базе протокола QUIC (HTTP/3) с маскировкой под веб-сервер и алгоритмом контроля перегрузок BBR.
  * **Скрытный режим по умолчанию (Stealth Mode):** Для исключения видимости сервера в сетевых сканерах (Censys, Shodan) механизм Port Hopping по умолчанию **отключен** (`HY2_PORT_HOPPING=n`), сервер принимает трафик исключительно на стандартном порту `443/udp`.
  * **Опциональный Port Hopping (`20000:50000/udp`):** Может быть включен в мастере настройки при необходимости обхода агрессивного UDP-шейпинга сотовых операторов (открывает диапазон в UFW и генерирует диапазоны портов в ссылках клиентов).
* **AmneziaWG (AWG v3.1 / v2.0):**
  * Параметры обфускации: Junk-пакеты `Jc=2`, `Jmin=20`, `Jmax=50` (минимизация задержки и накладных расходов).
  * Длины сигнатур: `S1=16, S2=20, S3=24, S4=16` (соблюдение жесткого правила AWG 3.0+ $S1..S4 \ge 12$).
  * Фиксированный `MTU=1280` против фрагментации в сетях сотовых операторов РФ.
  * Расширенная клиентская подсеть `/22` (`10.8.0.0/22`, диапазон до 1022 адресов клиентов).
  * Быстрый Anycast DNS от Quad9 и Control D (`9.9.9.9, 76.76.2.0`).
  * `HeaderProtectionKey`: 32-байтный base64-ключ для криптографической защиты служебных пакетов Handshake от ТСПУ/РКН без малейшей просадки скорости трафика.
  * `RandomTrailers`: Отключено (`false`) для исключения 100-кратной деградации пропускной способности при активных смещениях S1..S4.
  * **Подсеть и адресация:** Вычисление свободного клиентского IP выполняется исходя из заданной подсети интерфейса (`10.8.0.0/22`), поддерживая до 1022 клиентов.
  * **Синхронизация профилей клиентов:** Учетные записи клиентов AmneziaWG сохраняются в базе данных 3X-UI и синхронизируются с состоянием инбаунда.

### 2.6. Межпроцессная связь через сокеты Unix в оперативной памяти
* **Nginx L4 Stream ↔ Nginx L7 HTTP Core:** Внутренний обмен выполняется через сокет в оперативной памяти (**`unix:/dev/shm/nginx-http.sock`**), исключая сетевые задержки и накладные расходы виртуального loopback.
* **Nginx HTTP Core ↔ Диагностический бэкенд MTR:** Проксирование запросов сетевой трассировки выполняется через Unix-сокет (**`unix:/dev/shm/mtr-backend.sock`**), обслуживаемый изолированным демоном `vpn-diagnostics.service` на Python.
* Использование директивы `ssl_reject_handshake on` на дефолтном сервере для мгновенного сброса сканеров при прямом обращении по IP без раскрытия SSL-сертификата.

### 2.7. Подсистема интерактивного мастера, префлайт-инспектор и отказоустойчивость (v7.5.0)
* **Универсальный префлайт-инспектор конфликтов (Universal Preflight Conflict Inspector):**
  * Полная независимость от сторонних вендоров и платформ: инспектор опрашивает сетевые порты хоста через `ss -tlpn`, `netstat` или `lsof`.
  * Мониторинг портов 53 (DNS / `systemd-resolved`), 80/443 (HTTP/HTTPS), 3000 (AdGuard Home UI) и внутренних портов стека.
  * Динамический арбитраж порта 3000: при обнаружении занятости порта 3000 сторонним процессом или контейнером (панели управления, веб-сервисы, БД) инспектор автоматически подбирает свободный порт в пуле `3001..3053` и переназначает AdGuard Home без сбоев развертывания.
* **Бережная системная интеграция и недеструктивный UFW/Nginx:**
  * UFW настраивается без вызова `ufw --force reset`, сохраняя правила фаервола, созданные администратором или сторонними сервисами.
  * Nginx точечно размещает конфигурации без удаления сторонних сайтов в `sites-enabled/`.
* **Стартовый выбор Tips vs Expert Mode (`SHOW_TIPS` / `--expert`):**
  * Перед началом настройки мастер предлагает выбор: выводить подробные пояснения `💡 Что это и для чего` к каждому шагу (`SHOW_TIPS=y` по умолчанию) или работать в компактном экспертном режиме (`--expert`, `SHOW_TIPS=n`).
* **Двунаправленная навигация (Back Navigation `b`):**
  * На любом шаге опросника (включая Шаг 1) ввод `b` возвращает на предыдущий шаг или позволяет переключить режим подсказок без перезапуска скрипта.
* **Интеллектуальное возобновление сессии (Smart Session Resume):**
  * При обнаружении сохранённого файла конфигурации (`server-setup.env`) скрипт предлагает моментальный переход к экрану подтверждения `[1] Review`, пошаговую проверку `[2]` с автоподстановкой всех ранее введённых доменов/портов или сброс `[3]`.
  * Реализована строгая нормализация логических флагов (`is_true()`) для исключения ошибок `unbound variable` под `set -u` и защита от затирания ассоциативных массивов маршрутизации.
* **1-Клик рекомендованные настройки (Шаг 4):**
  * На шаге внутренних портов и путей предложен выбор: моментальное назначение безопасных параметров по умолчанию (порты `10443`, `55443`, `50443`, криптостойкие пути `panel-xxxx`, `sub-xxxx`, `vless-xxxx` и сгенерированный пароль) либо детальный ручной ввод каждого значения.
* **Экран проверки конфигурации (Review Screen):**
  * Перед стартом установки выводится сводная таблица всех 13 разделов. Нажатие `Enter` начинает установку, ввод номера `[1-13]` открывает выбранный шаг для редактирования с автоматическим возвратом на экран Review.
* **Smart Retry (Интерактивный перехват сбоев):**
  * Все фоновые этапы (установка утилит, Nginx, Certbot/acme.sh, выпуск сертификатов по каждому домену, применение BBR, инициализация базы 3X-UI) выполняются через обёртку `run_with_spinner`.
  * При ошибке на экран выводится полный дамп лога и интерактивное меню: `[1] Retry`, `[3] Abort`; обязательный этап пропустить нельзя.
* **Checkpoint & Resume Engine:**
  * Состояние установки записывается атомарно в `<конфиг>.state`: имя этапа и подпись параметров; числовые контрольные точки старых версий не используются для пропуска. При повторном запуске после сбоя или обрыва связи предлагается: `[1] Продолжить с шага N` или `[2] Начать заново`.
* **Execution Time Profiling:**
  * Фиксация времени старта, финиша и дельты каждого этапа развёртывания с выводом итоговой таблицы.
* **Разделение интерактивного и CI/CD режимов:**
  * В неинтерактивном режиме (`-y`, `--config`) весь интерактивный движок пропускается функцией `run_non_interactive_setup` для максимальной предсказуемости и стабильности в скриптах автоматизации.

### 2.8. Протоколы нового поколения: Shadowsocks 2022, TUIC v5 и Telegram MTProxy
* **Shadowsocks 2022 (`8388` TCP/UDP):**
  * Современная спецификация протокола Shadowsocks с методом шифрования `2022-blake3-aes-128-gcm`.
  * Индивидуальный 16-байтный Base64-ключ, генерируемый через Blake3.
  * Встроенная криптографическая защита от атак повторного воспроизведения пакетов (Anti-Replay) и минимальные задержки при обработке пакетов.
* **TUIC v5 (`8448/udp`):**
  * Высокоскоростной транспортный протокол поверх UDP/QUIC 0-RTT, оптимизированный для мобильных устройств.
  * Бесшовная миграция соединений (Connection Migration): при смене сотовых вышек или переключении между Wi-Fi и сотовой связью соединение не сбрасывается и сессия не требует повторного установления.
  * Собственные алгоритмы контроля перегрузок на уровне пользователя (BBR / Cubic).
  * Автоматическая привязка доверенного сертификата Let's Encrypt / acme.sh (`alpn: ["spdy/3.1", "h3"]`).
* **Telegram MTProxy с маскировкой FakeTLS (`8444/tcp`):**
  * Встроенный шлюз MTProto для прямого подключения мессенджера Telegram на смартфонах и ПК без необходимости использовать сторонние VPN-клиенты.
  * 16-байтный секрет в шестнадцатеричном формате с префиксом `ee` (FakeTLS) и указанием домена маскировки (по умолчанию: `gateway.icloud.com`).
  * Для систем фильтрации трафик выглядит как стандартное защищенное TLS-соединение с доверенным веб-сайтом.

### 2.9. Автономный шлюз AmneziaWG (`awg-mgr`) и Pure-Python Curve25519
* **Автономное развертывание (`ENABLE_AWG_STANDALONE=1`):**
  * Возможность запуска AmneziaWG в качестве системной службы ядра Linux (`awg-quick@awg0`) без Nginx, веб-сервера и панели управления 3X-UI.
  * Минимальное потребление оперативной памяти (менее 50 МБ) для создания легковесных сетевых шлюзов.
* **Поддержка доменных эндпоинтов без SSL (`--awg-host`):**
  * Протокол WireGuard/AmneziaWG работает поверх UDP и выполняет шифрование на эллиптических кривых Curve25519. Для подключения клиентов достаточно обычной DNS A-записи домена или прямого IP сервера (выпуск веб-сертификатов SSL не требуется).
* **Генератор ключей на чистом Python (Pure-Python Curve25519 RFC 7748):**
  * Генерация ключевых пар Curve25519 не требует компиляторов gcc, заголовочных файлов ядра или сторонних C-библиотек, работая на любой чистой ОС со стандартным интерпретатором Python 3.

### 2.10. Протоколы следующего поколения и интеграция с Dokploy
Подробное пошаговое руководство: [🐳 Настройка VPN и AmneziaWG на сервере с Dokploy](DOKPLOY_SETUP_GUIDE.md).  
Инженерная спецификация протоколов: [🚀 Протоколы следующего поколения и интеграция с Dokploy](NEXTGEN_PROTOCOLS_DOKPLOY.md).

* **MASQUE (RFC 9484 / RFC 9298 via Sing-box 1.14+):**
  * Сверхскоростной транспорт датаграмм поверх HTTP/3 QUIC Datagrams (порт `8449/udp`).
  * Нативная интеграция с iOS 17+ и macOS 14+ через системный `Network.framework`.
* **ShadowTLS v4 + Shadowsocks-2022 (`udp_over_tcp: true`):**
  * Защита от активного сканирования (Active Probing): при попытке зондирования без валидного HMAC соединение прозрачно проксируется на настоящий сервер Apple (`gateway.icloud.com:443`).
  * Инкапсуляция UDP-over-TCP защищает игровой и DNS-трафик от блокировок UDP в мобильных сетях.
* **NaïveProxy с Caddy (Cloudflare DNS-01 ACME):**
  * Сетевой стек Chromium (Google Chrome) с защитой `probe_resistance`.
  * Выпуск сертификатов через Cloudflare DNS-01 API без необходимости занимать порты 80/443.
* **Server-Side Zapret (`nfqws` с iptables connbytes 1:6):**
  * Десинхронизация DPI ТСПУ прямо на VPS без клиентского ПО на хосте (`--dpi-desync=split2 --dpi-desync-fooling=md5sig,badseq`).
  * Перехватываются строго первые 6 пакетов TCP-сессии (`connbytes 1:6`) с опцией `--queue-bypass`, сохраняя 100% проводной скорости (Wire Speed) на передаче данных.
* **Wstunnel поверх Dokploy Traefik (WebSocket / HTTP/3 over port 443):**
  * Нулевой конфликт с Dokploy: Traefik сохраняет порты 80/443, автоматически терминирует TLS и проксирует WebSocket на порт wstunnel.
  * Позволяет подключать WireGuard и AmneziaWG через чистый 443 HTTPS.
* **Mieru Proxy (mita daemon v3.38+):**
  * Протокол с аутентифицированным шифрованием XChaCha20-Poly1305, стойкий к активному зондированию (active probing) и DPI TLS-фингерпринтингу (JA3/JA4).
  * Не использует TLS, работает по TCP и UDP (полное туннелирование).
  * Поддерживает одиночный порт (`8450/tcp,udp` по умолчанию) либо диапазон портов (`8450-8455/tcp,udp` по умолчанию), рандомизирующий порты сессий.
  * Нативная интеграция в шаблон подписки Clash/Mihomo (`/clash/`) и генерация официального клиентского профиля `/root/mieru-client.json`.

### 2.11. Встроенный веб-портал диагностики LibreSpeed + MTR с SSO-авторизацией
* **Единый адрес входа (SSO URL):** Доступ к диагностике осуществляется по ссылке `https://${PRIMARY_DOMAIN}${PANEL_PATH}diag?token=${DIAG_TOKEN}` или с авторизацией по сессионной куке `diag_key`.
* **Шлюз авторизации Nginx (Cookie & Token Gate):**
  * Nginx выполняет сопоставление `$cookie_diag_key` и токена запроса `$arg_token`:
    ```nginx
    map "$http_cookie:$arg_token" $diag_authorized {
        default 0;
        ~*diag_key=${DIAG_TOKEN} 1;
        ~*:${DIAG_TOKEN}$ 1;
    }
    ```
  * При первом входе по валидному токену Nginx устанавливает защищённую куку `diag_key` с атрибутами `Secure; HttpOnly; SameSite=Strict; Max-Age=86400` и перенаправляет браузер на чистый адрес портала `${DIAG_PATH}`.
  * Прямой доступ к API или статике без куки/токена немедленно сбрасывается (`return 404;`), защищая диагностические мощности сервера от сканеров и сторонней нагрузки.
* **Паритет контрактов Speedtest (Speedtest Endpoint Parity):**
  * Для предотвращения 404-ошибок при несовпадении версий фронтенда и бэкенда Nginx и Python-бэкенд поддерживают оба набора эндпоинтов:
    * Загрузка: `/download` и `/down` (отдача тестовых данных);
    * Отдача: `/upload` и `/up` (прием входящего потока данных);
    * Определение IP: `/getIP` и `/getip` (возврат внешнего IP-адреса клиента в текстовом виде);
    * Пинг: `/ping` (мгновенный HTTP 200).
* **Сетевая трассировка (MTR Backend):**
  * Запросы трассировки маршрута проксируются через Unix-сокет `/dev/shm/mtr-backend.sock` к системной службе `vpn-diagnostics.service`.
  * Демон запускает утилиту `mtr` (`mtr-tiny`) в безопасном неблокирующем режиме с ограничением частоты запросов и возвращает результат в JSON.

---

## 3. Схема движения сетевого трафика

```mermaid
graph TD
    Client443TCP[Клиент: 443/TCP] --> NginxStream(Nginx Stream L4 Router)
    ClientUDP[Клиент: 443/UDP / 8443/UDP / 8448/UDP] -->|Напрямую в обход Nginx| XrayUDP[Xray UDP: Hysteria 2 / AWG / TUIC v5]
    ClientDirectTCP[Клиент: 8388/TCP, 8444/TCP] -->|Напрямую в обход Nginx| XrayDirectTCP[Xray TCP: Shadowsocks 2022 / MTProxy]

    NginxStream -->|SNI: Главный / WWW / Доп. домены / Пустой SNI| NginxSock[Unix Socket: /dev/shm/nginx-http.sock]
    NginxStream -->|SNI: Steal-Oneself cdn.yourdomain.online| XrayStealREALITY[Xray REALITY :45443]
    NginxStream -.->|Failover: Xray недоступен / backup| NginxSock
    NginxStream -->|SNI: Внешний SNI gateway.icloud.com| XrayClassicREALITY[Xray REALITY :46443]

    XrayStealREALITY -->|Fallback Ре-REALITY / xver=1| NginxFallbackHTTP[Nginx HTTP :9443 Anti-Loop]
    XrayClassicREALITY -->|Fallback Ре-REALITY / Direct xver=0| ExternalSite[Внешний сайт gateway.icloud.com:443]

    NginxSock --> NginxHTTPCore[Nginx HTTP L7 Engine]
    NginxFallbackHTTP --> NginxHTTPCore

    NginxHTTPCore -->|Корень / на основном домене| DecoySite[Decoy Маскировка 1-3]
    NginxHTTPCore -->|Секретный путь /panel-xxx/| Panel3X[3X-UI Панель управления :10443]
    NginxHTTPCore -->|Путь подписок /sub-xxx/| PanelSub[3X-UI Сервер подписок :55443]
    NginxHTTPCore -->|Путь xHTTP /stream-xxx/ via H2C| XrayXHTTP[Xray VLESS xHTTP :50443]
    NginxHTTPCore -->|Режим 1: Путь /dns-query/CLIENT_ID| AdGuardHomeDoH[AdGuard Home DoH :3000 / DNS :10053]
    NginxHTTPCore -->|Режим 2: Поддомен dns.yourdomain.online| AdGuardHomeWeb[AdGuard Home Web & DoH :3000]
    NginxHTTPCore -->|Путь диагностики /diag-xxx/ via SSO Cookie| DiagPortal[Веб-диагностика: LibreSpeed + MTR via /dev/shm/mtr-backend.sock]
```

---

## 4. Совместимость клиентских приложений

| Платформа | Приложение | Поддерживаемые протоколы | Особенности |
| :--- | :--- | :--- | :--- |
| **Windows** | **v2rayN** / **Happ** / **NekoBox** / **Telegram** | VLESS (xHTTP/REALITY), Hysteria 2, AWG, TUIC v5, SS-2022, MTProxy, DoH | v2rayN v6.40+ (Xray-core v24.11+ / v25+) |
| **Android** | **v2rayNG** / **Happ Proxy** / **NekoBox** / **Telegram** | VLESS (xHTTP/REALITY), Hysteria 2, AWG, TUIC v5, SS-2022, MTProxy, DoH | v2rayNG v1.9.15+, поддержка Частного DNS |
| **iOS / iPadOS** | **Happ Proxy** / **FoXray** / **Streisand** / **Telegram** | VLESS (xHTTP/REALITY), Hysteria 2, AWG, TUIC v5, SS-2022, MTProxy, DoH | Актуальные версии из App Store |
| **macOS** | **FoXray** / **V2RayXS** / **Karing** / **Telegram** | VLESS (xHTTP/REALITY), Hysteria 2, AWG, TUIC v5, SS-2022, MTProxy, DoH | Нативная поддержка Xray-core и MTProxy |
| **Роутеры** | **Keenetic** / **OpenWrt** / **MikroTik** | VLESS REALITY, VLESS xHTTP, AWG v2.0, Shadowsocks, DoH | Нативная поддержка DoH с ClientID |

---

## 5. Настройка брандмауэра UFW (Защита от сканирования)

После завершения работы `setup.sh` и создания инбаундов крайне рекомендуется изолировать внутренние порты от прямого доступа из интернета:

```bash
# 1. Разрешаем внешние рабочие порты: SSH, Веб, Hysteria 2, AmneziaWG, TUIC, Shadowsocks, MTProxy
sudo ufw allow 1984/tcp comment 'Custom SSH'
sudo ufw allow 80/tcp comment 'HTTP ACME'
sudo ufw allow 443/tcp comment 'Nginx HTTPS & Stream'
sudo ufw allow 443/udp comment 'Hysteria 2 QUIC'
sudo ufw allow 8443/udp comment 'AmneziaWG v3.1'
sudo ufw allow 8444/udp comment 'AmneziaWG v2.0'
sudo ufw allow 8448/udp comment 'TUIC v5 QUIC'
sudo ufw allow 8388/tcp comment 'Shadowsocks 2022 TCP'
sudo ufw allow 8388/udp comment 'Shadowsocks 2022 UDP'
sudo ufw allow 8444/tcp comment 'Telegram MTProxy FakeTLS'
sudo ufw allow 8450/tcp comment 'Mieru Proxy TCP'
sudo ufw allow 8450/udp comment 'Mieru Proxy UDP'
# Опционально: только если в мастере был явно включен Port Hopping для Hysteria 2:
# sudo ufw allow 20000:50000/udp comment 'Hysteria 2 Port Hopping'
# Опционально: если Mieru настроен на пул портов:
# sudo ufw allow 8450:8455/tcp comment 'Mieru Range TCP'
# sudo ufw allow 8450:8455/udp comment 'Mieru Range UDP'

# 2. Блокируем технические внутренние порты от внешнего сканирования:
# Прямой доступ к панели и Xray снаружи закрывается, трафик идёт только через Nginx на 443 порту
sudo ufw deny 10443/tcp comment 'Block Direct 3X-UI Web'
sudo ufw deny 55443/tcp comment 'Block Direct 3X-UI Sub'
sudo ufw deny 45443/tcp comment 'Block Direct REALITY Steal'
sudo ufw deny 46443/tcp comment 'Block Direct REALITY Classic'
sudo ufw deny 50443/tcp comment 'Block Direct VLESS xHTTP'
sudo ufw deny 9443/tcp comment 'Block Direct Anti-Loop Port'
# Внимание:
# - Порт 8443/TCP ЗАКРЫТ (Nginx Stream слушает исключительно на 443/TCP).
# - Порт 53 (DNS) НЕ открывается наружу: AdGuard Home слушает строго локально на 127.0.0.1:10053 (PORT_AGH_DNS),
#   не конфликтуя с системным systemd-resolved, а внешние клиенты подключаются через DoH на порт 443.
```

---

## 6. Пошаговая ручная настройка 3X-UI в веб-интерфейсе

Если вы настраиваете подключения вручную через веб-интерфейс панели (а не скриптом `configure-panel.sh`), следуйте этим инструкциям:

### 6.1. Синхронизация путей панели, подписок и общих параметров
1. Перейдите в **«Настройки панели» -> «Панель»**:
   * **URI-путь корневой папки панели:** укажите ваш секретный путь (например: `/my-3x-panel/`).
   * **IP прослушивания веб-интерфейса (Listen IP):** `127.0.0.1` (панель закрыта от прямого доступа снаружи и открывается через Nginx).
   * **Часовой пояс (Time Location):** выберите таймзон вашего сервера (например: `Europe/Moscow`).
   * **День сброса трафика:** `1` (ежемесячный сброс счетчиков 1-го числа).
   * Нажмите **Сохранить**.
2. Перейдите в **«Настройки панели» -> «Подписка»**:
   * Вкладка **Сертификаты**: Поля *Публичный ключ* и *Приватный ключ* оставьте **ПУСТЫМИ** (SSL терминирует Nginx).
   * **IP прослушивания подписки (Listen IP):** `127.0.0.1`.
   * **Порт подписки:** `55443`.
   * **URI-путь подписки:** укажите путь (например: `/my-post-key/`).
   * **URI обратного прокси:** `https://yourdomain.online/my-post-key/`.
   * **Канал подписок JSON (Native JSON Subscription):** `https://yourdomain.online/my-post-key/json/` (параметр `subJsonURI` в таблице `settings` 3X-UI, поддерживается современными клиентами v2rayN, Sing-box).
   * **Канал подписок Clash / Mihomo:** `https://yourdomain.online/my-post-key/clash/` (параметр `subClashURI` в таблице `settings` 3X-UI, автогенерация конфигураций под Clash Meta / Mihomo).
   * **Интервал обновления подписки:** `1` (раз в 1 час).
   * **Показывать инфо о пользователе (Sub Show Info):** `Включено` (отображает плашку с остатком трафика и датой окончания в клиентах).
   * **Шифрование подписки (Sub Encrypt):** `Включено` (Base64).
   * Нажмите **Сохранить** и выберите **Перезапустить панель**.

---

### 6.2. Конфигурирование инбаундов

В разделе **«Подключения» (Inbounds)** создайте профили:

#### A. Инбаунд `<Префикс> (VLESS Steal)` (Steal-Oneself REALITY с защитой Anti-Loop)
* **Основное:** Порт: `45443` | Listen IP: `127.0.0.1` | Протокол: `vless`
* **Поток:** Транспорт: `tcp` | Accept Proxy Protocol: `1` (Включить) ⚠️
* **Безопасность:** `reality` | uTLS: `chrome`
* **Flow:** `xtls-rprx-vision`
* **Цель (Dest):** `127.0.0.1:9443` ⚠️ *(Изолированный порт Anti-Loop Fallback)*
* **Proxy Protocol для Dest (xver):** `1` (Включить) ⚠️
* **Server Names (SNI):** `cdn.yourdomain.online`

#### B. Инбаунд `<Префикс> (VLESS Classic)` (Classic External REALITY)
* **Основное:** Порт: `46443` | Listen IP: `127.0.0.1` | Протокол: `vless`
* **Поток:** Транспорт: `tcp` | Accept Proxy Protocol: `1` (Включить) ⚠️
* **Безопасность:** `reality` | uTLS: `chrome`
* **Flow:** `xtls-rprx-vision`
* **Цель (Target):** `gateway.icloud.com:443`
* **Proxy Protocol для Dest (xver):** `0` (Выключить) ⚠️
* **Server Names (SNI):** `gateway.icloud.com`

#### C. Инбаунд `<Префикс> (VLESS xHTTP)` (Stream-One/Up + VLESSENC + XMUX)
* **Основное:** Порт: `50443` | Listen IP: `127.0.0.1` | Протокол: `vless`
* **Протокол (Decryption):** Выберите **ML-KEM-768 (native)** и нажмите **Сгенерировать** *(активирует `vlessenc`)*.
* **Поток (Stream Settings):**
  * **Транспорт:** `xhttp` | **Режим:** `stream-one` (или `stream-up`)
  * **Путь:** `/Stream-One-Path/` | **Хост:** `yourdomain.online`
  * **Паддинг:** `100-500` | **xPaddingObfsMode:** `true` | **Ключ:** `X-Amz-Meta-Trace`
  * **Стабилизация:** `noSSEHeader: true`
  * **Архитектурный блок XMUX:**
    * `maxConcurrency: 0`
    * `maxConnections: 1-3`
    * `cMaxReuseTimes: 300-600`
    * `hKeepAlivePeriod: 600`
    * `hMaxRequestTimes: 1000-2000`
    * `hMaxReusableSecs: 1200-2400`
  * **QUIC / UDP:** `0` (Строго выключено, трафик идёт через Nginx H2C)
* **Безопасность:** `none` (TLS терминирует Nginx) | Accept Proxy Protocol: `0`
* **Flow:** **`none`** ⚠️ *(Важно: на xHTTP с клиентами Sing-box/Happ значение Vision не используется, защита обеспечивается vlessenc)*.

#### D. Инбаунд `<Префикс> (Hysteria 2)` (UDP 443)
* **Основное:** Порт: `443` | Listen IP: `0.0.0.0` | Протокол: `hysteria` (v2)
* **Поток:** Masquerade: тип `proxy` -> URL: `http://127.0.0.1:8088` *(выделенная локальная HTTP-заглушка без ACME-обработчика)*
* **Безопасность:** `TLS` | SNI: `yourdomain.online` | ALPN: `h3`
* **Пути к сертификатам:**
  * Публичный ключ: `/etc/letsencrypt/live/yourdomain.online/fullchain.pem`
  * Приватный ключ: `/etc/letsencrypt/live/yourdomain.online/privkey.pem`

#### E. Инбаунд `<Префикс> (AmneziaWG v3)` (UDP 8443)
* **Основное:** Порт: `8443` | Listen IP: `0.0.0.0` | Протокол: `amneziawg`
* **Протокол:**
  * Подсеть: `10.8.0.0` | Маска (CIDR): `22` (до 1022 клиентов) | MTU: `1280`
  * DNS: `9.9.9.9, 76.76.2.0` (Quad9 & Control D Anycast)
* **Параметры обфускации:**
  * `Jc = 2`, `Jmin = 20`, `Jmax = 50`
  * `S1 = 16`, `S2 = 20`, `S3 = 24`, `S4 = 16` (все $\ge 12$)
  * `HeaderProtectionKey`: 32 байта base64 (защита Handshake от DPI)
  * `RandomTrailers`: `Выключено (false)` (критично для скорости)
  * `KeepaliveTimeout`: `15-20` | `RekeyAfterTime`: `120-180` | `RekeyTimeout`: `3-4` | `RejectAfterTime`: `180-210` | `MaxHandshakeAttempts`: `20-25`
  * `DisableCookies`: `Включено (true)`

#### F. Инбаунд `<Префикс> (AmneziaWG v2)` (UDP 8444)
* **Основное:** Порт: `8444` | Listen IP: `0.0.0.0` | Протокол: `amneziawg`
* **Параметры:**
  * H1–H4: `"149419586", "878791997", "1251051976", "1657628296"`
  * `HeaderProtectionKey`: ПУСТО | `MTU`: `1280`
  * `Jc = 2, Jmin = 20, Jmax = 50`, `S1 = 16, S2 = 20, S3 = 24, S4 = 16`

#### G. Инбаунд `<Префикс> (Shadowsocks 2022)` (TCP/UDP 8388)
* **Основное:** Порт: `8388` | Listen IP: `0.0.0.0` | Протокол: `shadowsocks`
* **Настройки (Settings):**
  * Метод шифрования: `2022-blake3-aes-128-gcm`
  * Пароль: 16-байтный Base64-ключ, сгенерированный через Blake3
  * Поддерживаемые сети: `tcp,udp`
* **Поток (Stream Settings):**
  * Безопасность: `none` | Сеть: `tcp`

#### H. Инбаунд `<Префикс> (TUIC v5)` (UDP 8448)
* **Основное:** Порт: `8448` | Listen IP: `0.0.0.0` | Протокол: `tuic`
* **Настройки (Settings):**
  * Учетные данные: UUID клиента и токен-пароль
  * Версия протокола: `5`
  * Контроль перегрузок: `bbr` (или `cubic`)
  * Режим релея UDP: `native`
  * Нулевая задержка старта: 0-RTT рукопожатие
* **Поток (Stream Settings):**
  * Сеть: `tuic` | Безопасность: `tls`
  * ALPN: `spdy/3.1, h3` | SNI: `yourdomain.online`
  * Пути к сертификатам:
    * Публичный ключ: `/etc/letsencrypt/live/yourdomain.online/fullchain.pem`
    * Приватный ключ: `/etc/letsencrypt/live/yourdomain.online/privkey.pem`

#### I. Инбаунд `<Префикс> (Telegram MTProxy)` (TCP 8444 FakeTLS)
* **Основное:** Порт: `8444` | Listen IP: `0.0.0.0` | Протокол: `mtproto`
* **Настройки (Settings):**
  * Секрет: 16-байтный hex-секрет с префиксом `ee` (FakeTLS) и доменом маскировки (`gateway.icloud.com`)
  * Спонсорский тег (Ad Tag): опционально (32 hex-символа от `@MTProxybot`)
* **Поток (Stream Settings):**
  * Безопасность: `none` | Сеть: `tcp`

---

### 6.3. Синхронизация реестра клиентов между таблицами базы данных

В панели 3X-UI архитектура хранения клиентов разделена между JSON-манифестом инбаунда (`inbounds.settings`) и реляционными таблицами SQLite (`/etc/x-ui/x-ui.db`). Для корректного отображения пользователей на веб-вкладке **«Клиенты»** требуется одновременная синхронизация 3 таблиц:

1. **`client_traffics`:** Учет объема переданного трафика (`up`, `down`, `total`), срока действия подписки (`expiry_time`) и флага активности (`enable: 1`). Обязательно требует уникальный email для каждого инбаунда (формируется по схеме `default_<inbound_id>@client.local`).
2. **`clients` (если таблица присутствует в структуре базы):** Реестр пользователей панели с полями `id`, `inbound_id`, `email`, `uuid`, `created_at`.
3. **`client_inbounds` (если таблица присутствует в структуре базы):** Таблица M:N связи между клиентом и инбаундами (`client_id`, `inbound_id`).

> [!TIP]
> Скрипт `configure-panel.sh` выполняет эту синхронизацию полностью автоматически с сохранением всех существующих UUID, приватных ключей WireGuard/AWG и паролей Hysteria 2. Если вы настраиваете базу вручную или переносите пользователей, создание записей в `client_traffics` обязательно, иначе клиент будет присутствовать внутри JSON ядра Xray, но не отобразится в веб-интерфейсе 3X-UI.

---

### 6.4. Движок именования подключений и префикс сервера (`SERVER_PREFIX`)

Для удобства навигации пользователей в клиентских приложениях (v2rayN, Happ, FoXray, Streisand) внедрен стандарт читаемого именования профилей:

```text
<SERVER_PREFIX> (<Method>)
```

* Если задан префикс `NL` (Нидерланды): `NL (VLESS Steal)`, `NL (VLESS Classic)`, `NL (VLESS xHTTP)`, `NL (Hysteria 2)`, `NL (AmneziaWG v3)`.
* Если префикс оставлен по умолчанию: `Server (VLESS Steal)`, `Server (VLESS Classic)`, `Server (VLESS xHTTP)`, `Server (Hysteria 2)`, `Server (AmneziaWG v3)`.
* Если префикс отключен пользователем (`-`, `none`, `off`): имя метода без скобок — `VLESS Steal`, `VLESS Classic`, `VLESS xHTTP`, `Hysteria 2`, `AmneziaWG v3`.

Имя профиля синхронизируется одновременно в поле `inbounds.remark` и в массиве `externalProxy[0].remark`, поэтому ссылки подписок и ручной экспорт профилей всегда имеют понятный пользователю вид.

---

## 7. Ссылки для подписок клиентов (External Proxy и раздел «Хосты»)

В нашей архитектуре Nginx принимает соединения на внешнем порту **443**, а инбаунды 3X-UI слушают локальные порты (`45443`, `46443`, `50443`). Чтобы клиентские ссылки `vless://` и сервер подписок формировали валидные адреса с портом `443` и правильным TLS, поддерживается два взаимодополняющих механизма:

### 7.1. Автоматический режим: встроенный `externalProxy` (Рекомендуется)
Скрипт `configure-panel.sh` автоматически внедряет блок `externalProxy` непосредственно в конфигурацию каждого инбаунда (`streamSettings`).
Благодаря этому панель 3X-UI генерирует ссылки на порт 443 **полностью автономно**, и никаких ручных действий в веб-интерфейсе не требуется:
* **VLESS Steal / Classic:** подставляется порт `443` и режим безопасности `same` (REALITY сохраняется).
* **VLESS xHTTP:** локальный незашифрованный транспорт преобразуется в `https://` со ссылкой на порт `443`, параметром `security: tls`, ALPN `h2` и фингерпринтом `chrome`.
* **Hysteria 2:** фиксируется внешний порт UDP `443` с протоколом TLS.

### 7.2. Альтернативный ручной режим: Раздел «Хосты» (Hosts / 🌐)
Если вы конфигурируете подключения полностью вручную через веб-панель (без скрипта `configure-panel.sh`), эквивалентный результат достигается созданием двух правил в разделе **«Хосты»**:

#### Правило 1: Для REALITY и Hysteria 2 (`MAIN_SAME_443`)
* **Примечание:** `MAIN_SAME_443`
* **Входящие:** Отметьте ваши инбаунды Steal, Classic и Hysteria 2 (например: `Server (VLESS Steal)`, `Server (VLESS Classic)`, `Server (Hysteria 2)`).
* **Адрес (Target Address):** `yourdomain.online` | **Порт:** `443`
* **Безопасность:** `same` *(Сохраняет тип: REALITY остаётся reality, Hysteria — tls)*

#### Правило 2: Для VLESS xHTTP (`XHTTP_TLS_443`)
* **Примечание:** `XHTTP_TLS_443`
* **Входящие:** Отметьте только инбаунд xHTTP (например: `Server (VLESS xHTTP)`).
* **Адрес (Target Address):** `yourdomain.online` | **Порт:** `443`
* **Безопасность:** `tls` ⚠️ *(Принудительно подставляет TLS для внешнего порта 443 Nginx)*
* **SNI:** `yourdomain.online` | **ALPN:** `h2` | **Fingerprint:** `chrome`

### 7.3. Подключение сервера как узла к центральной панели (узел 3X-UI)

Архитектура позволяет объединять несколько географически распределённых серверов под управлением единой Master-панели 3X-UI:
* **Защита трафика управления:** Соединение между Master и ведомым сервером (Node) осуществляется по защищённому протоколу HTTPS через стандартный порт `443` Nginx с доверенным TLS-сертификатом Let's Encrypt / acme.sh.
* **Маскировка эндпоинта API:** Запросы API узла адресуются по секретному URI-пути `${PANEL_PATH}` (например: `/my-3x-panel/panel/api/`). Любые попытки зондирования корня или сторонних путей направляются на декой-сайт маскировки.
* **Авторизация по Bearer API Token:** В установщике предусмотрена опция создания API-токена ноды (`ENABLE_NODE_TOKEN=y`). Токен регистрируется в таблице `api_tokens` базы SQLite `/etc/x-ui/x-ui.db` и хешируется SHA-256. По умолчанию токен создаётся с областью доступа **«Синхронизация узла»** (`NODE_TOKEN_SCOPE=node-sync`), с автоматическим откатом к `admin`, если установленная версия 3X-UI не поддерживает `node-sync`.
* **Область доступа токена (Scope):** Доступны `node-sync` («Синхронизация узла» — рекомендуется для подключения ведомого узла к Master-панели) и `admin` («Администратор» — полный доступ). Настраивается через `NODE_TOKEN_SCOPE` или параметр `--node-token-scope <SCOPE>`.
* **Правило именования токена:**
  * При указанном префиксе сервера (`SERVER_PREFIX`): `${SERVER_PREFIX}-Node` (например, `NL-Node`, `Frankfurt-Node`).
  * Если имя сервера не указано: `Master-Node-Cluster`.
* **Параметры для добавления узла в Master-панели:**
  * **Имя узла (Node Name):** `${SERVER_PREFIX}-Node` (или `Master-Node-Cluster`)
  * **Адрес хоста (Address):** `yourdomain.online`
  * **Порт (Port):** `443` (через Nginx HTTPS L4/L7)
  * **Базовый путь (Base Path):** `/my-3x-panel/`
  * **API Token:** сгенерированный Bearer токен (сохраняется в `/root/vpn_credentials.txt` и `server-setup.env`)
  * **Проверка сертификата (TLS):** Включена (сертификат валидный, пропуск проверки не требуется)

---

## 8. Эксплуатация AdGuard Home DoH и подключение роутера

### 8.1. Доступ к панели управления
* **Режим 1 (Основной домен / по умолчанию):** Веб-панель слушает локально на `127.0.0.1:3000` и не открывается из внешней сети для защиты от сканирования. Доступ администратора осуществляется через безопасный SSH-туннель:
  ```bash
  ssh -L 3000:127.0.0.1:3000 user@IP_ВАШЕГО_VPS
  ```
  После подключения откройте в браузере: **`http://127.0.0.1:3000/`**.
* **Режим 2 (Отдельный поддомен):** Панель доступна напрямую по защищённому адресу: **`https://dns.yourdomain.online/`**.

### 8.2. Подключение домашнего роутера (на примере Keenetic)
1. В веб-интерфейсе Keenetic перейдите в **«Сетевые правила» -> «Интернет-фильтр»** (или свойства подключения -> **«Серверы DNS»**).
2. Нажмите **«Добавить сервер DNS»**:
   * **Адрес сервера DNS (Bootstrap):** `IP_ВАШЕГО_VPS`
   * **Протокол:** `DNS-over-HTTPS (DoH)`
   * **URL-адрес DoH:**
     * *Для Режима 1:* `https://yourdomain.online/dns-query/home-router` *(где `home-router` — секретный ClientID)*
     * *Для Режима 2:* `https://dns.yourdomain.online/dns-query/home-router`
   * **Доменное имя (SNI):** `yourdomain.online` (Режим 1) или `dns.yourdomain.online` (Режим 2)
3. Установите флаг **«Игнорировать DNS провайдера»** и сохраните.

> [!TIP]
> **Как работает защита ClientID:**  
> Любые запросы от посторонних сканеров без токена (например, на `https://yourdomain.online/dns-query`) сбрасываются со статусом `404` или `REFUSED`. Запросы обслуживаются исключительно при наличии секретного ClientID (`home-router`).

### 8.3. Фильтрация рекламы внутри VPN (3X-UI)
* **Автоматическая настройка (скрипт `configure-panel.sh`):**
  При установке с `ENABLE_AGH=y` и `AGH_XRAY_DNS=y` скрипт автоматически прописывает `"dns": {"servers": [{"address": "127.0.0.1", "port": 10053}], "queryStrategy": "UseIPv4"}` в шаблон конфигурации Xray в базе данных SQLite (где порт 10053 — `PORT_AGH_DNS`). Весь трафик туннелей VLESS, Hysteria 2 и AmneziaWG фильтруется локальным AdGuard Home автоматически без ручных действий.
* **Ручная настройка через веб-интерфейс:**
  1. В панели 3X-UI перейдите в **«Настройки панели» -> «Настройки Xray»**.
  2. В блоке **DNS** укажите локальный адрес и порт: `127.0.0.1:10053`.
  3. Перезапустите Xray.

---

## 9. Экспресс-диагностика и проверка состояния узлов

### 9.1. Встроенный автоматический аудит (`--check` / `--doctor`)
Скрипт `setup.sh` содержит встроенную систему экспресс-проверки, выполняющую полный аудит сервера за 2 секунды:

```bash
sudo ./setup.sh --check
# или
sudo ./setup.sh --doctor
```

Команда автоматически проверяет:
* Статус демонов `nginx`, `x-ui`, `xray`, `AdGuardHome` (активны/остановлены).
* Доступность внутренних слушающих сокетов (`127.0.0.1:443`, `:80`, `:9443`, портов инбаундов 3X-UI).
* Активность Unix-сокета в RAM (`/dev/shm/nginx-http.sock`).
* Срок действия всех SSL-сертификатов Let's Encrypt / acme.sh.
* Аудит защиты Censys: подтверждение сброса TLS Handshake (`ssl_reject_handshake`) при прямом обращении по IP.

### 9.2. Безопасный аудит базы SQLite и Nginx без записи (`--dry-run`)
Утилиты `maintain.sh` и `configure-panel.sh` поддерживают режим безопасного холостого аудита (`--dry-run`):
```bash
# Холостой аудит целостности конфигураций (доступен даже без прав root):
./maintain.sh --dry-run

# Выгрузка отчета аудита в файл без управляющих ANSI-символов:
./maintain.sh --dry-run | sed 's/\x1b\[[0-9;]*m//g' > audit-report.txt
```
В ходе сухого прогона проверяются:
* Корректность SQLite-схемы `x-ui.db`, инбаундов и селекторов;
* Валидность JSON-шаблонов подписок Clash/Mihomo;
* Доступность конфигурационных файлов Nginx, сокетов и портов;
* Никаких записей в базу данных и файловую систему не производится, службы не перезапускаются.

### 9.3. Режим расширенной отладки (`--debug` / `DEBUG_MODE=1`)
В режиме `--debug` скрипт `setup.sh`:
* Отключают спиннеры и направляют полный поток stdout/stderr в терминал в реальном времени с таймстемпами `=== START TASK ===` и `=== END TASK ===`;
* Активируют глобальный обработчик `[ERROR-TRACE]` с трассировкой имени функции, сбойной команды и номера строки;
* При возникновении ошибки опрашивают журнал systemd сбойных служб (`journalctl -u <unit> -n 30 --no-pager`);
* Ведут сквозную запись логов в `/var/log/server-setup.log`.

При запуске через сетевой однострочник флаг передается с разделителем:
```bash
curl -sSL https://.../setup.sh | sudo bash -s -- --debug
```

### 9.4. Встроенная веб-диагностика сетевого канала (LibreSpeed + MTR)
Для удобного удаленного тестирования сетевой связности клиентами и администратором:
* **Веб-интерфейс:** `https://${PRIMARY_DOMAIN}${PANEL_PATH}diag?token=${DIAG_TOKEN}`
* **Безопасность:** Вход защищен сессионной кукой `diag_key` (SameSite=Strict, HttpOnly, Secure). Nginx отсекает любые неавторизованные запросы;
* **Тесты:** HTML5 замер скорости (Download/Upload), пинг/джиттер, и трассировка сетевого пути к серверу через backend `mtr-tiny` (`vpn-diagnostics.service` через Unix-сокет `/dev/shm/mtr-backend.sock`).

### 9.5. Защищенный мультиканальный экспорт отладочных логов (`src/system/log-export.sh`)
При возникновении сбоев или по завершении установки установщик предлагает интерактивный экспорт системного журнала `/var/log/server-setup.log`:
* **Команды SCP / SFTP:** Автоматическая генерация команд скачивания для PowerShell, macOS/Linux терминала с автоопределением IP и реального порта SSH.
* **Временная веб-ссылка Nginx:** Создание криптостойкого одноразового пути в веб-корне с автоматическим самоуничтожением через 15 минут.
* **Защищенная загрузка на Pastebin:** Загрузка лога на `0x0.st` или `bashupload.com`.
* **Безопасность (Fail-Closed и Zero-Leaks):** Файл журнала гарантированно санитизируется перед публикацией. Устранены любые опасные fallback-копирования. Маскируются пароли, токены, ключи WireGuard/AmneziaWG (`PrivateKey = ...`), JSON-поля учетных данных и блоки PEM приватных ключей.

### 9.6. Ручные команды поэлементной диагностики:

```bash
# 1. Проверка синтаксиса конфигурации и статуса Nginx
nginx -t && systemctl status nginx --no-pager

# 2. Проверка активности Unix-сокета в оперативной памяти
ls -la /dev/shm/nginx-http.sock

# 3. Тест защиты от сканеров Censys (Anti-SNI Handshake Reject — соединение должно сбрасываться)
curl -Iv -k --connect-timeout 3 https://IP_ВАШЕГО_VPS/ 2>&1 | grep -E "(handshake failure|unrecognized name|Connection reset)"

# 4. Тест доступности сайта-маскировки по HTTP/2 на основном домене
curl -Iv --http2 https://yourdomain.online

# 5. Тест маск-сайта на Steal-Oneself домене (должен возвращать страницу маски)
curl -Iv --http2 https://cdn.yourdomain.online

# 6. Тест шлюза xHTTP (должен возвращать 404 Not Found — это норма для закрытого пути)
curl -Iv --http2 https://yourdomain.online/Stream-One-Path/

# 7. Тест приватного DoH (должен вернуть HTTP 200 и бинарный DNS-ответ)
curl -Iv "https://yourdomain.online/dns-query/home-router?dns=AAABAAABAAAAAAAAA3d3dwdleGFtcGxlA2NvbQAAAQAB"

# 8. Проверка доступности портов UDP (Hysteria 2 / AmneziaWG)
nc -zvu 127.0.0.1 443
nc -zvu 127.0.0.1 8443
nc -zvu 127.0.0.1 8444

# 9. Мониторинг логов Nginx в реальном времени
tail -f /var/log/nginx/access.log
tail -f /var/log/nginx/error.log
```

---

## 10. Автоматическое продление SSL-сертификатов

* **Certbot (HTTP-01):** Таймер `snap.certbot.renew.timer` запускается дважды в сутки. При успешном обновлении срабатывает скрипт `/etc/letsencrypt/renewal-hooks/deploy/nginx-reload.sh`:
  * Выставляет права `chmod 755 / 644` для доступа процессам Nginx и Xray (`nobody`).
  * Выполняет мягкую перезагрузку `systemctl reload nginx`.
* **acme.sh (DNS-01 Cloudflare):** Обновление управляется заданием Cron, которое копирует новые сертификаты в `/etc/ssl/acme/` и перезагружает веб-сервер.

Команды ручной проверки:
```bash
# Тест Certbot
certbot renew --dry-run

# Тест acme.sh
~/.acme.sh/acme.sh --cron --home ~/.acme.sh
```

---

## 11. Транзакционное резервное копирование и безопасное восстановление

Начиная с релиза v9.0+, проект оснащён встроенным транзакционным движком бэкапа и восстановления (`src/common/backup.sh`), интегрированным в утилиту `maintain.sh` и автоматически защищающим сервер перед любым обновлением.

### 11.1. Архитектурные гарантии надёжности

1. **Горячий снимок SQLite WAL без остановки служб (Live WAL-Safe Snapshot):**
   * В отличие от небезопасного прямого копирования файла `x-ui.db`, движок выполняет моментальный снимок через Python SQLite Online Backup API (`sqlite3.connect().backup()`) с фоллбэком на `VACUUM INTO`.
   * Это принудительно фиксирует все незавершённые транзакции из памяти и журнала Write-Ahead Log (`x-ui.db-wal`) в консистентный временный файл. Пользователи VPN не испытывают разрывов соединений, а база данных гарантированно защищена от повреждения структуры (`database disk image is malformed`).
2. **Селективная архивация SSL-сертификатов (Selective SSL Archive):**
   * Вместо полного слепого копирования каталогов `/etc/letsencrypt`, содержащих сотни мегабайт логов, бэкап сохраняет только действующие ключи и цепочки сертификатов (`fullchain.pem`, `privkey.pem`) с сохранением структуры каталогов.
3. **Универсальная валидация сертификатов RSA и ECDSA:**
   * Перед заменой рабочих сертификатов в процессе восстановления движок выполняет криптографическую валидацию соответствия публичного ключа сертификата приватному ключу:
     * Для RSA: сопоставление модулей через `openssl x509 -modulus` и `openssl rsa -modulus`;
     * Для ECDSA: проверка публичных точек через `openssl pkey` / `openssl ec` (поддержка кривых `prime256v1`, `secp384r1`).
   * Повреждённый или несовпадающий ключ не может быть применён в системе.
4. **Безопасный откат с контролем остановки процессов (Verified Rollback Guard):**
   * При сбое процесса восстановления активируется функция `do_restore_rollback`.
   * Перед удалением журналов WAL/SHM и восстановлением оригинальной базы данных скрипт инициирует остановку службы `x-ui` и верифицирует её неактивное состояние (`systemctl is-active`).
   * Если остановка не удалась и процесс `x-ui` продолжает удерживать дескрипторы базы данных, откат **немедленно прерывается** с сохранением исходных файлов, исключая разрушительную замену базы данных у работающего процесса.
5. **Включение состояния Mieru Proxy:**
   * Конфигурация `/etc/mita/config.json` и клиентские учетные записи из `/etc/mita/users/` автоматически включаются в контур резервного копирования и восстанавливаются с выставлением безопасных прав владельца `mita:mita`.
6. **Защита от атак выхода из каталога (PEP 706 Safe Extraction):**
   * Распаковщик фильтрует абсолютные пути и ссылки `../`, предотвращая уязвимости Path Traversal при работе со сторонними архивами.

### 11.2. Создание резервной копии (`maintain.sh backup`)
```bash
# Создание полного архива стека:
sudo ./maintain.sh backup

# Архив сохраняется в /var/backups/vpn-stack/vpn-backup-YYYYMMDD_HHMMSS.tar.gz
# В архив включаются:
# - Горячий снимок базы SQLite 3X-UI (x-ui.db);
# - Конфигурационные файлы Nginx (/etc/nginx/);
# - Действующие SSL-сертификаты и ключи (Let's Encrypt / acme.sh);
# - Конфигурация AdGuard Home (/opt/AdGuardHome/AdGuardHome.yaml);
# - Настройки Mieru Proxy (/etc/mita/);
# - Статика сайта-маскировки (/var/www/);
# - Файлы окружения server-setup.env и контрольные точки .state.
```

### 11.3. Восстановление из резервной копии (`maintain.sh restore`)
```bash
# Восстановление конфигурации из архива:
sudo ./maintain.sh restore /var/backups/vpn-stack/vpn-backup-20261021_120000.tar.gz
```
Процесс восстановления атомарен:
1. Валидируются контрольная сумма SHA-256 и структура архива;
2. Создается временный аварийный снимок текущего состояния;
3. Проверяются сертификаты и соответствие ключей RSA/ECDSA;
4. Службы мягко останавливаются;
5. Заменяются конфигурационные файлы и база SQLite;
6. Проверяется конфигурация Nginx (`nginx -t`);
7. Службы запускаются и проходят проверку статуса;
8. В случае любой ошибки автоматически выполняется откат к пред-восстановительному состоянию.

### 11.4. Аварийная распаковка без прав root (`maintain.sh extract`)
Если необходимо исследовать или извлечь файлы бэкапа на рабочей станции или без повышенных привилегий:
```bash
./maintain.sh extract /var/backups/vpn-stack/vpn-backup-20261021_120000.tar.gz ./backup_extracted
```

### 11.5. Мгновенный откат (`maintain.sh --rollback`)
```bash
# Возврат базы 3X-UI и Nginx к состоянию перед последней операцией:
sudo ./maintain.sh --rollback
```

### 11.6. Безопасная деинсталляция и гарантированный откат системы (`uninstall.sh` / `src/system/uninstall.sh`)
Утилита `uninstall.sh` обеспечивает бережный возврат сервера к исходному состоянию:
* **Восстановление файлов из снимка состояния (`snapshot.tar.gz`):** Корректное извлечение как относительных `./`, так и абсолютных путей из резервных снимков.
* **Сохранение пользовательских данных:** Пользовательские веб-сайты и файлы в `/var/www/html` сохраняются и не удаляются при откате.
* **Селективная очистка правил UFW:** Все правила брандмауэра, созданные скриптами, помечаются маркером `[vpn-stack]`. При деинсталляции удаляются только они, сохраняя пользовательские правила и SSH.
* **Защита от случайного purge стороннего ПО:** Удаление пакетов (`apt purge`) ограничено строгим белым списком компонентов VPN-стека.

---

## 12. Эталонные JSON-шаблоны инбаундов Xray

<details>
<summary><b>1. JSON: VLESS REALITY Steal-Oneself (Порт 45443, Dest 9443)</b></summary>

```json
{
  "listen": "127.0.0.1",
  "port": 45443,
  "protocol": "vless",
  "settings": {
    "clients": [],
    "decryption": "none"
  },
  "streamSettings": {
    "network": "tcp",
    "security": "reality",
    "realitySettings": {
      "show": false,
      "dest": "127.0.0.1:9443",
      "xver": 1,
      "serverNames": [
        "cdn.yourdomain.online"
      ],
      "privateKey": "YOUR_PRIVATE_KEY",
      "shortIds": [
        "0123456789abcdef"
      ]
    },
    "externalProxy": [
      {
        "dest": "yourdomain.online",
        "port": 443,
        "forceTls": "same",
        "remark": "Server (VLESS Steal)"
      }
    ],
    "sockopt": {
      "acceptProxyProtocol": true
    }
  },
  "sniffing": {
    "enabled": true,
    "destOverride": ["http", "tls", "quic"]
  }
}
```
</details>

<details>
<summary><b>2. JSON: VLESS REALITY Classic (Порт 46443, SNI gateway.icloud.com)</b></summary>

```json
{
  "listen": "127.0.0.1",
  "port": 46443,
  "protocol": "vless",
  "settings": {
    "clients": [],
    "decryption": "none"
  },
  "streamSettings": {
    "network": "tcp",
    "security": "reality",
    "realitySettings": {
      "show": false,
      "dest": "gateway.icloud.com:443",
      "xver": 0,
      "serverNames": [
        "gateway.icloud.com"
      ],
      "privateKey": "YOUR_PRIVATE_KEY",
      "shortIds": [
        "0123456789abcdef"
      ]
    },
    "externalProxy": [
      {
        "dest": "yourdomain.online",
        "port": 443,
        "forceTls": "same",
        "remark": "Server (VLESS Classic)"
      }
    ],
    "sockopt": {
      "acceptProxyProtocol": true
    }
  },
  "sniffing": {
    "enabled": true,
    "destOverride": ["http", "tls", "quic"]
  }
}
```
</details>

<details>
<summary><b>3. JSON: VLESS xHTTP (Порт 50443, VLESSENC + XMUX, flow: none)</b></summary>

```json
{
  "listen": "127.0.0.1",
  "port": 50443,
  "protocol": "vless",
  "settings": {
    "clients": [],
    "decryption": "YOUR_VLESSENC_KEY"
  },
  "streamSettings": {
    "network": "xhttp",
    "security": "none",
    "xhttpSettings": {
      "path": "/Stream-One-Path/",
      "host": "yourdomain.online",
      "mode": "stream-one",
      "noSSEHeader": true,
      "xPaddingBytes": "100-500",
      "xmux": {
        "maxConcurrency": 0,
        "maxConnections": "1-3",
        "cMaxReuseTimes": "300-600",
        "hKeepAlivePeriod": 600,
        "hMaxRequestTimes": "1000-2000",
        "hMaxReusableSecs": "1200-2400"
      }
    },
    "externalProxy": [
      {
        "dest": "yourdomain.online",
        "port": 443,
        "forceTls": "tls",
        "sni": "yourdomain.online",
        "fingerprint": "chrome",
        "remark": "Server (VLESS xHTTP)"
      }
    ]
  },
  "sniffing": {
    "enabled": true,
    "destOverride": ["http", "tls", "quic"]
  }
}
```
</details>

<details>
<summary><b>4. JSON: Hysteria 2 (Порт 443 UDP, Masquerade)</b></summary>

```json
{
  "listen": "0.0.0.0",
  "port": 443,
  "protocol": "hysteria",
  "settings": {
    "version": 2,
    "ignoreClientBandwidth": false,
    "masquerade": {
      "type": "proxy",
      "url": "http://127.0.0.1:8088"
    }
  },
  "streamSettings": {
    "network": "udp",
    "security": "tls",
    "tlsSettings": {
      "serverName": "yourdomain.online",
      "alpn": ["h3"],
      "certificates": [
        {
          "certificateFile": "/etc/letsencrypt/live/yourdomain.online/fullchain.pem",
          "keyFile": "/etc/letsencrypt/live/yourdomain.online/privkey.pem"
        }
      ]
    },
    "externalProxy": [
      {
        "dest": "yourdomain.online",
        "port": 443,
        "forceTls": "tls",
        "remark": "Server (Hysteria 2)"
      }
    ]
  }
}
```
</details>

<details>
<summary><b>5. JSON: AmneziaWG v3.1 (Порт 8443 UDP, CIDR /22, DNS Control D)</b></summary>

```json
{
  "listen": "0.0.0.0",
  "port": 8443,
  "protocol": "amneziawg",
  "settings": {
    "secretKey": "YOUR_SERVER_PRIVATE_KEY",
    "ip": "10.8.0.1",
    "subnet": "10.8.0.0/22",
    "mtu": 1280,
    "dns": ["9.9.9.9", "76.76.2.0"],
    "jc": 2,
    "jmin": 20,
    "jmax": 50,
    "s1": 16,
    "s2": 20,
    "s3": 24,
    "s4": 16,
    "h1": "",
    "h2": "",
    "h3": "",
    "h4": "",
    "i1": "",
    "i2": "",
    "i3": "",
    "i4": "",
    "i5": "",
    "headerProtectionKey": "YWJjZGVmZ2hpamtsbW5vcHFyc3R1dnd4eXoxMjM0NTY=",
    "randomTrailers": false,
    "keepaliveTimeout": "15-20",
    "rekeyAfterTime": "120-180",
    "rekeyTimeout": "3-4",
    "rejectAfterTime": "180-210",
    "maxHandshakeAttempts": "20-25",
    "disableCookies": true,
    "peers": []
  }
}
```
</details>

<details>
<summary><b>6. JSON: Shadowsocks 2022 (Порт 8388 TCP/UDP, Blake3-AES-128-GCM)</b></summary>

```json
{
  "listen": "0.0.0.0",
  "port": 8388,
  "protocol": "shadowsocks",
  "settings": {
    "method": "2022-blake3-aes-128-gcm",
    "password": "YOUR_SERVER_BASE64_KEY_16_BYTES",
    "network": "tcp,udp",
    "clients": [
      {
        "password": "YOUR_CLIENT_BASE64_KEY_16_BYTES",
        "email": "default_user@client.local"
      }
    ]
  },
  "streamSettings": {
    "network": "tcp",
    "security": "none"
  }
}
```
</details>

<details>
<summary><b>7. JSON: TUIC v5 (Порт 8448 UDP, QUIC 0-RTT, BBR)</b></summary>

```json
{
  "listen": "0.0.0.0",
  "port": 8448,
  "protocol": "tuic",
  "settings": {
    "certificate": "/etc/letsencrypt/live/yourdomain.online/fullchain.pem",
    "private_key": "/etc/letsencrypt/live/yourdomain.online/privkey.pem",
    "congestion_control": "bbr",
    "alpn": ["h3", "spdy/3.1"],
    "udp_relay_mode": "native",
    "zero_rtt_handshake": true,
    "clients": [
      {
        "uuid": "00000000-0000-0000-0000-000000000000",
        "password": "YOUR_TOKEN_PASSWORD",
        "email": "default_user@client.local"
      }
    ]
  },
  "streamSettings": {
    "network": "quic",
    "security": "tls"
  }
}
```
</details>

<details>
<summary><b>8. JSON: Telegram MTProxy (Порт 8444 TCP, FakeTLS)</b></summary>

```json
{
  "listen": "0.0.0.0",
  "port": 8444,
  "protocol": "mtproto",
  "settings": {
    "preferIp": "prefer-ipv4",
    "clients": [
      {
        "secret": "ee0123456789abcdef0123456789abcdef676174657761792e69636c6f75642e636f6d",
        "adTag": "",
        "email": "default_user@client.local"
      }
    ]
  },
  "streamSettings": {
    "network": "tcp",
    "security": "none"
  }
}
```
</details>

---

## 13. Исходящая маршрутизация: Cloudflare WARP и выборочный роутинг

Стек развертывания поддерживает опциональную исходящую маршрутизацию через **Cloudflare WARP (WireGuard, MTU: 1280)** для защиты от капч и доступа к зарубежным нейросетям без ущерба для скорости и доступности отечественных сервисов.

### 13.1. Разделение входящего и исходящего трафика
* **Входящий контур (Ingress):** Nginx Stream Router принимает замаскированные клиентские соединения на внешнем порту `443/TCP` (VLESS REALITY / xHTTP) и перенаправляет их на локальные инбаунды Xray (`127.0.0.1:45443`, `:46443`, `:50443`). UDP-протоколы (Hysteria 2 `:443/udp`, AmneziaWG `:8443/udp`) принимаются ядром Xray напрямую.
* **Исходящий контур (Egress):** Ядро Xray расшифровывает запрос клиента и на основе правил маршрутизации (`routing.rules`) принимает решение о точке выхода:
  * **Тяжелое видео YouTube (`domain:youtube.com`, `domain:googlevideo.com`, `domain:ytimg.com`):** Направляется напрямую (**`direct`**) СТРОГО ВЫШЕ правил WARP через сетевой интерфейс VPS без промежуточных звеньев и буферизации 4K-видео.
  * **Ресурсы РФ (раздельные независимые правила):** Домены (`domain:ru`, `domain:su`, `domain:рф`, `domain:yandex.ru` и др.) и подсети IP (`geoip:ru`) разделены на два независимых правила. Это устраняет критический дефект ядра Xray, требующий совпадения обоих критериев (логическое AND) при их объединении в одном правиле. Запросы направляются напрямую (**`direct`**), исключая блокировки российскими банками и порталами.
  * **Капчи, поиск и AI (`warp`):** Google Поиск, Google Gemini, Google AI Studio, ChatGPT (OpenAI), Claude (Anthropic) и сайты под защитой Cloudflare Turnstile направляются в исходящий узел **`warp`** (WireGuard).

### 13.2. Параметр MTU 1280 (Защита от фрагментации)
При двойной инкапсуляции (клиентский туннель VLESS/REALITY -> серверный туннель WireGuard WARP) стандартный MTU 1420/1500 приводит к превышению размера кадра и фрагментации пакетов, вызывая подвисания TLS Handshake. Значение **`mtu: 1280`** в конфигурации аутбаунда предотвращает фрагментацию пакетов и устраняет задержки при установлении соединений.

### 13.3. Эталонный JSON аутбаунда Cloudflare WARP
```json
{
  "tag": "warp",
  "protocol": "wireguard",
  "settings": {
    "secretKey": "YOUR_WARP_PRIVATE_KEY",
    "address": [
      "172.16.0.2/32",
      "2606:4700:110:8780:4178:f4a4:a997:2167/128"
    ],
    "peers": [
      {
        "publicKey": "bmXOC+F1FxEMF9dyiK2H5/1SUtzH0JuVo51h2wPfgyo=",
        "endpoint": "162.159.192.1:2408"
      }
    ],
    "reserved": [0, 0, 0],
    "mtu": 1280
  }
}
```

---

## 14. Глобальный профиль роутинга и безопасности Xray (`xrayTemplateConfig`)

Скрипты развертывания (`configure-panel.sh`) и обновления (`maintain.sh`) автоматически внедряют в поле `xrayTemplateConfig` таблицы `settings` базы данных SQLite эталонные правила маршрутизации и безопасности ядра Xray.

### 14.1. Архитектурные требования безопасности
1. **Защита от SMTP-спама (TCP-порт 25):**
   * Исходящий трафик на порт `25` перехватывается правилом роутинга и сбрасывается в аутбаунд `blocked` (`protocol: blackhole`).
   * Порты безопасной отправки почты (`465` SMTPS и `587` STARTTLS) **не блокируются**, что сохраняет полную работоспособность почтовых приложений на клиентских смартфонах и ПК.
   * Это предотвращает попадание IP-адреса VPS в спам-базы (Spamhaus и др.) и блокировку сервера хостинг-провайдером.
2. **Изоляция локальных сетей (SSRF-защита):**
   * Клиентский VPN-трафик изолируется от внутренних сетей хоста (`geoip:private`, `127.0.0.0/8`, `10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`).
   * Исключает атаки типа Server-Side Request Forgery, когда скомпрометированный клиент пытается получить доступ к SSH, Docker socket, веб-интерфейсам панелей управления, сторонних сервисов, контейнеров или локальным базам данных (Redis, PostgreSQL, MySQL).
3. **Стабилизация DNS (`queryStrategy: "UseIPv4"`):**
   * Принудительный опрос IPv4 исключает сетевые задержки и зависания клиентов при обращении к внешним ресурсам через VPS с неполной или нестабильной связностью IPv6.
4. **Оптимизация логирования (`loglevel: "warning"`):**
   * Подавляет лавинообразную запись логов соединений при сохранении информативных сообщений об ошибках, предотвращая разрастание файлов логов и износ диска.

### 14.2. Эталонный фрагмент правил маршрутизации (`routing.rules`)
```json
{
  "log": {
    "loglevel": "warning"
  },
  "dns": {
    "queryStrategy": "UseIPv4",
    "servers": [
      "127.0.0.1"
    ]
  },
  "outbounds": [
    { "tag": "direct", "protocol": "freedom" },
    { "tag": "blocked", "protocol": "blackhole" },
    { "tag": "warp", "protocol": "wireguard" }
  ],
  "routing": {
    "domainStrategy": "IPIfNonMatch",
    "rules": [
      {
        "type": "field",
        "outboundTag": "blocked",
        "port": "25",
        "network": "tcp"
      },
      {
        "type": "field",
        "outboundTag": "blocked",
        "ip": [
          "geoip:private",
          "127.0.0.0/8",
          "10.0.0.0/8",
          "172.16.0.0/12",
          "192.168.0.0/16"
        ]
      },
      {
        "type": "field",
        "outboundTag": "direct",
        "domain": [
          "domain:youtube.com",
          "domain:googlevideo.com",
          "domain:ytimg.com",
          "domain:youtu.be",
          "domain:youtubei.googleapis.com",
          "domain:yt.be"
        ]
      },
      {
        "type": "field",
        "outboundTag": "direct",
        "domain": [
          "domain:ru",
          "domain:su",
          "domain:рф",
          "domain:yandex.ru",
          "domain:vk.com",
          "domain:gosuslugi.ru"
        ]
      },
      {
        "type": "field",
        "outboundTag": "direct",
        "ip": [
          "geoip:ru"
        ]
      },
      {
        "type": "field",
        "outboundTag": "warp",
        "domain": [
          "domain:openai.com",
          "domain:chatgpt.com",
          "domain:anthropic.com",
          "domain:claude.ai",
          "domain:gemini.google.com",
          "domain:cloudflare.com"
        ]
      }
    ]
  }
}
```
*(Примечание: массив `"servers": ["127.0.0.1"]` внедряется автоматически при включении AdGuard Home со Split-DNS для фильтрации трафика всех туннелей).*

### 14.3. Автообновление баз маршрутизации по расписанию
Для поддержания списков обхода блокировок и точной геолокации трафика в актуальном состоянии развёртывается подсистема еженедельного обновления баз `geoip.dat` и `geosite.dat`:
* **Исполняемый скрипт:** `/usr/local/bin/update-xray-geo.sh` загружает свежие релизы баз из репозитория `Loyalsoldier/v2ray-rules-dat`, проверяет контрольные суммы и размер файлов, после чего атомарно обновляет их в каталогах `/usr/local/share/xray/` и `/usr/local/x-ui/bin/`.
* **Таймер Systemd:** `xray-geo-update.timer` запускает процесс обновления каждое воскресенье в 03:30 ночи.
* **Перезагрузка ядра:** перезапуск службы `x-ui` выполняется только при успешной загрузке и проверке целостности обеих баз.

---

## 15. Модульная кодовая база и система сборки (`src/` и `scripts/build.py`)

Начиная с версии **v7.5.0**, исходный код проекта организован по принципам модульной архитектуры для удобства поддержки, аудита и совместной разработки:

```
src/
├── common/             # Базовые библиотеки: цвета, логирование, live WAL backup, чекпоинты, префлайт
│   ├── backup.sh
│   ├── checkpoint.sh
│   ├── colors.sh
│   ├── logger.sh
│   ├── preflight.sh
│   └── spinner.sh
├── tui/                # Консольный интерфейс: стили, спиннеры, баннеры, интерактивный мастер, саммари
│   ├── banner.sh
│   ├── base.sh
│   ├── prompts.sh
│   ├── summary.sh
│   └── wizard.sh
├── system/             # Системное администрирование: переменные окружения, sysctl, пакеты, firewall, снимок и откат
│   ├── env.sh
│   ├── firewall.sh
│   ├── packages.sh
│   ├── preinstall.sh
│   ├── snapshot.sh
│   ├── sysctl.sh
│   └── uninstall.sh
├── panel/              # Настройка панели 3X-UI: автономный запуск, токены нод, реконсиляция SQLite
│   ├── configure.sh
│   ├── node-token.sh
│   ├── node_token.py
│   └── reconcile.py
├── nginx/              # Конфигурация Nginx: установка, генератор стрим/HTTP-роутера, сайты-приманки
│   ├── config.sh
│   ├── decoys.sh
│   └── install.sh
├── ssl/                # Управление сертификатами: Let's Encrypt Certbot, acme.sh Cloudflare DNS-01
│   └── certs.sh
├── adguard/            # Интеграция AdGuard Home: установка, DoH, Split-DNS, арбитраж портов
│   └── setup.sh
├── xray/               # Ядро и криптография: Curve25519 RFC 7748, клиенты, смарт-реконсиляция, роутинг
│   ├── clients.py
│   ├── inbounds.py
│   ├── keys.py
│   └── routing.py
├── installer/          # Подсистемы мастера установки setup.sh: экспресс-опросник, шаги, дашборд
│   ├── engine.sh
│   ├── express.sh
│   ├── plan.sh
│   ├── steps.sh
│   └── summary.sh
└── entrypoints/        # Точки входа, собирающие монолитные дистрибутивы
    ├── configure-panel.main.sh
    ├── install.main.sh
    ├── maintain.main.sh
    ├── manage-services.main.sh
    ├── prepare-server.main.sh
    ├── setup.main.sh
    └── uninstall.main.sh
```

### 15.1. Подсистема снимков и полного отката (`src/system/snapshot.sh` и `uninstall.sh`)
* **Автоматический снимок:** Перед внесением системных изменений модуль `snapshot.sh` сохраняет состояние ОС в `/var/backups/server_setup/snapshot_initial/`:
  - Правила файрвола UFW (`/etc/ufw/` и статус);
  - Параметры ядра (`/etc/sysctl.conf`, `/etc/sysctl.d/`);
  - Конфигурацию SSH (`/etc/ssh/sshd_config`, `/etc/ssh/sshd_config.d/`);
  - Сетевые настройки и DNS (`/etc/resolv.conf`, `systemd-resolved`);
  - Список активных systemd-юнитов и пользовательские задачи `crontab`.
* **Безопасная деинсталляция (`uninstall.sh`):**
  - Восстановление оригинальных файлов конфигурации из снимка;
  - Защита Anti-Lockout: проверка доступности SSH-порта и правил файрвола перед отключением служб;
  - Интерактивный диалог сохранения или удаления выданных сертификатов (`--keep-certs` / `--remove-certs`);
  - Остановка и удаление сервисов стека (3X-UI, Nginx, AdGuard Home, AmneziaWG DKMS, Sing-box, Caddy).

### 15.2. Умная диагностика при сбоях (Smart Silent Debug)
* Модуль `src/common/spinner.sh` выполняет системные команды через перехват вывода во временный буфер.
* В штатном режиме в консоль выводятся только аккуратные спиннеры этапов.
* При сбое команды (ненулевой код завершения) скрипт мгновенно выводит контекст ошибки, хвост логов упавшего процесса и состояние системного сервиса без необходимости ручного перезапуска с флагом `--debug`.

### Принцип сборки дистрибутивов
Для сохранения полной совместимости с вызовом через `curl -sSL ... | sudo bash` сборочный скрипт `scripts/build.py` генерирует самодостаточные монолитные файлы в корень репозитория:
* **Директива включения:** `# @include "path/to/module"` рекурсивно заменяется содержимым подключаемого файла с сохранением отступов.
* **Защита от циклов:** строгий контроль стека вызовов предотвращает рекурсивное зацикливание.
* **Синтаксический контроль:** автоматическая валидация `bash -n` и Python AST для всех встроенных heredoc-блоков (`python3 - << 'EOF'`).
* **Контроль дрифта (Drift Detection):** в GitHub Actions CI выполняется `python scripts/build.py --check --lint`. Любые несогласованности между `src/` и корневыми скриптами автоматически блокируют PR.

### Автоматизация версионирования (Single Source of Truth / SSOT)
Начиная с версии v8.0.0, номер версии проекта фиксируется в единственном источнике истины — файле `VERSION` в корне репозитория:
* **Синхронизация во всех файлах:** команда `python scripts/build.py --bump <новая_версия>` или `python scripts/build.py --sync-version` автоматически обновляет версию в файле `VERSION`, документации ([`README.md`](../README.md), [`docs/ARCHITECTURE.md`](ARCHITECTURE.md), бейджах), тестах и баннерах консольного интерфейса.
* **Макроподстановка сборщика:** в исходных файлах точек входа `src/entrypoints/` используются макросы `__VERSION__` (подставляет `vX.Y.Z`) и `__RAW_VERSION__` (подставляет `X.Y.Z`), которые сборщик заменяет актуальным значением из `VERSION` на этапе генерации дистрибутивов.

---

## 16. Стандарты документации и редакционная политика

Все тексты в репозитории (документация, CLI/TUI интерфейсы, сообщения об ошибках, комментарии) подчиняются единому стандарту:
* ✍️ **[Редакционная политика и стандарт коммуникации проекта](EDITORIAL_POLICY.md)**: Tone of Voice, запрет псевдомаркетинговых терминов, правила формулирования ошибок и формула «3 ступеней» для объяснения технологий новичкам.
