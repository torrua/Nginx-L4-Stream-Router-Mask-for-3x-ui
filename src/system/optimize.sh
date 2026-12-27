#!/usr/bin/env bash
# ==============================================================================
# src/system/optimize.sh — Модуль оптимизации ресурсов VPS и очистки балласта
# ==============================================================================
# Подходит для: Ubuntu (20.04 - 26.04) и Debian (11 - 13)
#
# Предоставляет функции:
#   - unlock_cloud_init_root: снятие cloud-init блокировок с сохранением ключей
#   - optimize_vps_storage: DPKG no-doc, APT no-cache, удаление snapd/cloud-балласта
#   - optimize_vps_memory: адаптивная настройка zRAM (сжатый swap) и sysctl
#   - optimize_vps_logs: лимиты journald (50M) и ротация логов Docker (10M)
#   - setup_clean_motd: установка информативного MOTD-баннера RAM/zRAM/Диск
#   - run_full_vps_optimization: пакетный вызов всех процедур оптимизации
# ==============================================================================

unlock_cloud_init_root() {
    echo "Проверка и разблокировка прямого SSH-доступа для root..."
    mkdir -p /root/.ssh
    chmod 700 /root/.ssh
    touch /root/.ssh/authorized_keys
    chmod 600 /root/.ssh/authorized_keys

    # Снятие блокирующего префикса cloud-init (command="echo Please login as...")
    # Аккуратно удаляем только опции до самой строки ключа, не затрагивая ключи без cloud-init префикса.
    if grep -qE 'command="[^"]*Please login as' /root/.ssh/authorized_keys 2>/dev/null; then
        sed -i -E '/command="[^"]*Please login as/s/^.*command="[^"]*Please login as[^"]*"[[:space:],]*((no-port-forwarding|no-agent-forwarding|no-X11-forwarding|no-pty|from="[^"]*")[,[:space:]]*)*//' /root/.ssh/authorized_keys 2>/dev/null || true
        echo "  ✔ Снята cloud-init блокировка прямого входа root в authorized_keys."
    fi

    # Копирование ключей из профиля sudo-пользователя, если root пуст
    if [ ! -s /root/.ssh/authorized_keys ] && [ -n "${SUDO_USER:-}" ] && [ -f "/home/${SUDO_USER}/.ssh/authorized_keys" ]; then
        cp "/home/${SUDO_USER}/.ssh/authorized_keys" /root/.ssh/authorized_keys
        chmod 600 /root/.ssh/authorized_keys
        echo "  ✔ SSH-ключи перенесены из профиля /home/${SUDO_USER} в /root."
    fi

    # Опциональное добавление ключа из переменной окружения
    if [ -n "${SSH_PUBLIC_KEY:-}" ]; then
        if command -v add_authorized_key >/dev/null 2>&1; then
            add_authorized_key "${SSH_PUBLIC_KEY}" "root"
        elif [[ "${SSH_PUBLIC_KEY}" =~ ^(ssh-rsa|ssh-ed25519|ecdsa-sha2-[a-z0-9-]+|sk-ssh-ed25519@openssh\.com|sk-ecdsa-sha2-[a-z0-9-]+@openssh\.com)[[:space:]]+[A-Za-z0-9+/=]+ ]]; then
            grep -qxF "${SSH_PUBLIC_KEY}" /root/.ssh/authorized_keys 2>/dev/null || printf '%s\n' "${SSH_PUBLIC_KEY}" >> /root/.ssh/authorized_keys
        fi
    fi

    # Отключение повторной блокировки в cloud-init
    if [ -d /etc/cloud ]; then
        mkdir -p /etc/cloud/cloud.cfg.d
        echo 'disable_root: false' > /etc/cloud/cloud.cfg.d/99-disable-root.cfg
        if [ -f /etc/cloud/cloud.cfg ]; then
            sed -i 's/disable_root: true/disable_root: false/' /etc/cloud/cloud.cfg 2>/dev/null || true
        fi
        touch /etc/cloud/cloud-init.disabled 2>/dev/null || true
    fi
}

optimize_vps_storage() {
    echo "Оптимизация дискового пространства и удаление фонового балласта..."
    export DEBIAN_FRONTEND=noninteractive

    # 1. Отключение неиспользуемых фоновых служб
    local useless_services=(
        ModemManager
        multipathd
        udisks2
        rsyslog
        fwupd
        fwupd-refresh.timer
        open-vm-tools
        networkd-dispatcher
        ssh-transition-watcher
        sysstat
        sysstat-collect.timer
        sysstat-rotate.timer
        sysstat-summary.timer
    )
    # getty@tty1 намеренно НЕ маскируется: требуется для аварийного входа через VNC/IPMI/KVM консоль.
    for svc in "${useless_services[@]}"; do
        if systemctl is-active --quiet "$svc" 2>/dev/null; then
            systemctl stop "$svc" 2>/dev/null || true
        fi
        systemctl disable "$svc" 2>/dev/null || true
        systemctl mask "$svc" 2>/dev/null || true
    done
    rm -f /etc/systemd/system/ssh-transition-watcher.service /usr/local/bin/ssh-transition-watcher.sh 2>/dev/null || true
    rm -rf /var/log/sysstat/* 2>/dev/null || true

    # 2. Удаление snapd
    if dpkg -l | grep -qE '^ii\s+snapd\s' 2>/dev/null; then
        echo "  - Удаление snapd..."
        apt-get purge -y snapd 2>/dev/null || true
        rm -rf /root/snap /var/snap /var/lib/snapd /usr/lib/snapd /home/*/snap /var/cache/snapd /snap 2>/dev/null || true
    fi

    # Замена раздутой GTK/X11-версии mtr на легковесный headless mtr-tiny
    if dpkg -l | grep -qE '^ii\s+mtr\s' 2>/dev/null && ! dpkg -l | grep -qE '^ii\s+mtr-tiny\s' 2>/dev/null; then
        echo "  - Замена mtr на mtr-tiny (без GUI/X11 зависимостей)..."
        apt-get install -y --no-install-recommends mtr-tiny 2>/dev/null || true
        apt-get purge -y mtr 2>/dev/null || true
    fi

    # 3. Удаление облачных SDK и неиспользуемых библиотек
    local packages_to_purge=(
        landscape-common
        python3-boto3
        python3-botocore
        python3-s3transfer
        python3-twisted
        sosreport
        sos
        bpftrace
        ubuntu-kernel-accessories
        fwupd
        linux-perf
        adwaita-icon-theme
        glycin-loaders
        python-babel-localedata
        python3-babel
    )
    if [ "${OPTIMIZE_AGGRESSIVE:-0}" = "1" ]; then
        packages_to_purge+=(g++)
    fi
    local installed_purge=()
    for pkg in "${packages_to_purge[@]}"; do
        if dpkg -l | grep -qE "^ii\s+${pkg}\b" 2>/dev/null; then
            installed_purge+=("$pkg")
        fi
    done
    if [ ${#installed_purge[@]} -gt 0 ]; then
        echo "  - Удаление пакетов: ${installed_purge[*]}..."
        apt-get purge -y "${installed_purge[@]}" 2>/dev/null || true
    fi

    # 4. Удаление неиспользуемых заголовочных файлов ядра (только в агрессивном режиме, чтобы не сломать DKMS/AmneziaWG)
    if [ "${OPTIMIZE_AGGRESSIVE:-0}" = "1" ] && dpkg -l | grep -qE 'linux-headers' 2>/dev/null; then
        echo "  - Очистка неиспользуемых linux-headers (OPTIMIZE_AGGRESSIVE=1)..."
        dpkg --list | grep -E 'linux-headers' | awk '{print $2}' | xargs -r apt-get purge -y 2>/dev/null || true
    fi

    # 5. Политика DPKG no-doc
    mkdir -p /etc/dpkg/dpkg.cfg.d
    cat << 'EOF' > /etc/dpkg/dpkg.cfg.d/01_nodoc
path-exclude /usr/share/doc/*
path-exclude /usr/share/man/*
path-exclude /usr/share/groff/*
path-exclude /usr/share/info/*
path-exclude /usr/share/lintian/*
path-exclude /usr/share/linda/*
EOF
    rm -rf /usr/share/doc/* /usr/share/man/* /usr/share/groff/* /usr/share/info/* 2>/dev/null || true
    find /usr/share/locale -mindepth 1 -maxdepth 1 ! -name 'en*' ! -name 'ru*' ! -name 'locale.alias' -exec rm -rf {} + 2>/dev/null || true

    # 6. Политика APT no-cache и очистка архивов
    mkdir -p /etc/apt/apt.conf.d
    cat << 'EOF' > /etc/apt/apt.conf.d/02nocache
Dir::Cache::pkgcache "";
Dir::Cache::srcpkgcache "";
Acquire::GzipIndexes "true";
Acquire::CompressionTypes::Order:: "gz";
EOF

    apt-get autoremove --purge -y 2>/dev/null || true
    apt-get clean 2>/dev/null || true
    rm -rf /var/cache/apt/archives/*.deb /var/cache/apt/*.bin /var/lib/apt/lists/* /var/cache/swcatalog/* /var/lib/ubuntu-advantage/apt-esm/* 2>/dev/null || true
    rm -f /usr/local/x-ui/bin/geoip_IR.dat /usr/local/x-ui/bin/geosite_IR.dat 2>/dev/null || true
    echo "  ✔ Дисковая очистка и политики экономии памяти успешно применены."
}

optimize_vps_logs() {
    echo "Настройка лимитов системных логов (Journald и Docker)..."
    
    # 1. Лимиты systemd-journald (максимум 50 МБ)
    mkdir -p /etc/systemd/journald.conf.d
    cat << 'EOF' > /etc/systemd/journald.conf.d/00-limits.conf
[Journal]
SystemMaxUse=50M
SystemMaxFileSize=10M
MaxRetentionSec=1month
EOF
    systemctl restart systemd-journald 2>/dev/null || true
    journalctl --vacuum-size=50M 2>/dev/null || true

    # 2. Ротация логов Docker (максимум 10 МБ на контейнер)
    mkdir -p /etc/docker
    local docker_daemon_json="/etc/docker/daemon.json"
    if [ ! -f "$docker_daemon_json" ]; then
        cat << 'EOF' > "$docker_daemon_json"
{
  "log-driver": "json-file",
  "log-opts": {
    "max-size": "10m",
    "max-file": "2"
  }
}
EOF
    fi
    if systemctl is-active --quiet docker 2>/dev/null; then
        systemctl restart docker 2>/dev/null || true
    fi
    echo "  ✔ Лимиты логов успешно настроены (защита диска от переполнения активна)."
}

optimize_vps_memory() {
    local total_ram_mb
    total_ram_mb=$(free -m 2>/dev/null | awk '/^Mem:/ {print $2}' || echo "1024")
    echo "Настройка адаптивного zRAM для ${total_ram_mb}M RAM..."

    # Установка systemd-zram-generator
    if ! dpkg -l | grep -qE '^ii\s+systemd-zram-generator\s' 2>/dev/null; then
        apt-get update -qq 2>/dev/null || true
        apt-get install -y --no-install-recommends systemd-zram-generator 2>/dev/null || true
    fi

    mkdir -p /etc/systemd
    mkdir -p /etc/sysctl.d

    if [ "$total_ram_mb" -le 2048 ]; then
        echo "  -> Профиль малого объема RAM (<= 2GB): zRAM 50% + агрессивный возврат кэша."
        cat << 'EOF' > /etc/systemd/zram-generator.conf
[zram0]
zram-size = min(ram / 2, 1024)
compression-algorithm = zstd
swap-priority = 100
EOF

        cat << 'EOF' > /etc/sysctl.d/99-vps-memory.conf
vm.swappiness = 100
vm.vfs_cache_pressure = 150
vm.dirty_background_ratio = 5
vm.dirty_ratio = 10
EOF
    else
        echo "  -> Профиль стандартного объема RAM (> 2GB): zRAM 2GB + сохранение дискового кэша."
        cat << 'EOF' > /etc/systemd/zram-generator.conf
[zram0]
zram-size = 2048
compression-algorithm = zstd
swap-priority = 100
EOF

        cat << 'EOF' > /etc/sysctl.d/99-vps-memory.conf
vm.swappiness = 10
vm.vfs_cache_pressure = 100
vm.dirty_background_ratio = 5
vm.dirty_ratio = 10
EOF
    fi

    # Hardening: disable MPTCP and blacklist unused SCTP kernel module (Itman75 v4.4.0)
    cat << 'EOF' > /etc/sysctl.d/99-vps-net-hardening.conf
net.mptcp.enabled = 0
EOF
    mkdir -p /etc/modprobe.d 2>/dev/null || true
    if [ ! -f /etc/modprobe.d/disable-sctp.conf ]; then
        cat << 'EOF' > /etc/modprobe.d/disable-sctp.conf
install sctp /bin/true
blacklist sctp
EOF
    fi

    sysctl --system > /dev/null 2>&1 || true
    systemctl daemon-reload 2>/dev/null || true
    systemctl start /dev/zram0 2>/dev/null || systemctl restart systemd-zram-setup@zram0.service 2>/dev/null || true
    echo "  ✔ zRAM и параметры ядра успешно настроены."
}

setup_clean_motd() {
    echo "Настройка чистого системного MOTD-баннера..."
    local motd_spam=(
        10-help-text
        50-motd-news
        90-updates-available
        91-contract-ua-esm-status
        91-release-upgrade
        95-hwe-eol
    )

    for script in "${motd_spam[@]}"; do
        if [ -f "/etc/update-motd.d/$script" ]; then
            chmod -x "/etc/update-motd.d/$script" 2>/dev/null || true
        fi
    done

    if [ -L "/etc/update-motd.d/50-landscape-sysinfo" ] || [ -f "/etc/update-motd.d/50-landscape-sysinfo" ]; then
        rm -f "/etc/update-motd.d/50-landscape-sysinfo" 2>/dev/null || true
    fi

    cat << 'EOF' > /etc/update-motd.d/50-sysinfo
#!/bin/bash
mem_total=$(free -m | awk '/^Mem:/ {print $2}')
mem_used=$(free -m | awk '/^Mem:/ {print $3}')
mem_pct=$(awk "BEGIN {printf \"%.1f\", ($mem_used/($mem_total ? $mem_total : 1))*100}")

zram_total=$(free -m | awk '/^Swap:/ {print $2}')
zram_used=$(free -m | awk '/^Swap:/ {print $3}')

disk_total=$(df -h / | awk 'NR==2 {print $2}')
disk_used=$(df -h / | awk 'NR==2 {print $3}')
disk_pct=$(df -h / | awk 'NR==2 {print $5}')

echo -e "\033[1;36m========================================================\033[0m"
echo -e "\033[1;32m  RAM:\033[0m  ${mem_used}M / ${mem_total}M (${mem_pct}%)"
echo -e "\033[1;32m  zRAM:\033[0m ${zram_used}M / ${zram_total}M (compressed swap)"
echo -e "\033[1;32m  Disk:\033[0m ${disk_used} / ${disk_total} (${disk_pct})"
echo -e "\033[1;36m========================================================\033[0m"
EOF
    chmod +x /etc/update-motd.d/50-sysinfo 2>/dev/null || true
    echo "  ✔ MOTD-баннер обновлен."
}

setup_network_rps() {
    # Guard: контейнеры имеют виртуальные интерфейсы veth и read-only /sys
    if [ -f /.dockerenv ] || [ -f /run/.containerenv ]; then
        return 0
    fi

    local iface="${1:-${DEFAULT_IF:-}}"
    if [ -z "$iface" ]; then
        iface=$(ip route show default 2>/dev/null | awk '/default/ {print $5}' | head -n1 || echo "")
    fi
    [ -n "$iface" ] || return 0

    # Проверка доступности записи в очереди сетевой карты
    local test_rx="/sys/class/net/${iface}/queues/rx-0/rps_cpus"
    [ -w "$test_rx" ] 2>/dev/null || return 0

    local cpu_cores
    cpu_cores=$(nproc 2>/dev/null || echo "1")
    [ "$cpu_cores" -ge 2 ] 2>/dev/null || return 0

    local cpu_mask
    if [ "$cpu_cores" -le 64 ]; then
        cpu_mask=$(printf '%x' "$(( (1 << cpu_cores) - 1 ))")
    else
        cpu_mask="ffffffff"
    fi

    echo "  Настройка балансировки сетевых прерываний RPS/XPS ($iface, маска: 0x$cpu_mask)..."
    for f in /sys/class/net/"$iface"/queues/rx-*/rps_cpus /sys/class/net/"$iface"/queues/tx-*/xps_cpus; do
        if [ -w "$f" ]; then
            echo "$cpu_mask" > "$f" 2>/dev/null || true
        fi
    done

    if command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; then
        mkdir -p /etc/systemd/system 2>/dev/null || true
        cat << EOF > /etc/systemd/system/network-rps.service
[Unit]
Description=Network RPS/XPS Multi-Core Scaling on $iface
After=network.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/bin/bash -c 'for f in /sys/class/net/$iface/queues/rx-*/rps_cpus /sys/class/net/$iface/queues/tx-*/xps_cpus; do [ -w "\$f" ] && echo "$cpu_mask" > "\$f" || true; done'

[Install]
WantedBy=multi-user.target
EOF
        chmod 0644 /etc/systemd/system/network-rps.service 2>/dev/null || true
        systemctl daemon-reload >/dev/null 2>&1 || true
        systemctl enable --now network-rps.service >/dev/null 2>&1 || true
        echo "  ✔ Служба network-rps.service активирована (systemd)."
    elif [ -d /etc/local.d ]; then
        cat << EOF > /etc/local.d/network-rps.start
#!/bin/sh
for f in /sys/class/net/$iface/queues/rx-*/rps_cpus /sys/class/net/$iface/queues/tx-*/xps_cpus; do
    [ -w "\$f" ] && echo "$cpu_mask" > "\$f" || true
done
EOF
        chmod 0755 /etc/local.d/network-rps.start 2>/dev/null || true
        echo "  ✔ Скрипт network-rps.start активирован (/etc/local.d)."
    fi
}

run_full_vps_optimization() {
    echo "==========================================================="
    echo "Запуск комплексной оптимизации VPS (Диск, Память, Службы)..."
    echo "==========================================================="
    unlock_cloud_init_root
    optimize_vps_storage
    optimize_vps_logs
    optimize_vps_memory
    setup_network_rps
    setup_clean_motd
    echo "==========================================================="
    echo "✔ Оптимизация VPS успешно завершена!"
    echo "==========================================================="
    if [ -x /etc/update-motd.d/50-sysinfo ]; then
        /etc/update-motd.d/50-sysinfo || true
    fi
}
