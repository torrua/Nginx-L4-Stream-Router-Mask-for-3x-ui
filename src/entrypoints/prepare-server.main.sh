#!/bin/bash
set -euo pipefail

#####################################
# PROD VPS HARDENING
# Совместимость: Ubuntu 20.04/22.04/24.04 & Debian 11/12
# + State persistence & --resume after failure
# + CLI flags, non-interactive mode, --dry-run & plan confirmation
# + Strict SSH key validation & current SSH port preservation
# + Atomic SSH hardening with full rollback before UFW enable
# + Verified 3x-ui download & safe Zapret systemd unit creation
# + Honest final summary based on actual applied results
#####################################

# @include "common/lock.sh"
# @include "common/download.sh"
# @include "system/service.sh"
# @include "system/optimize.sh"

DEFAULT_SSH_PORT=22
MIN_SSH_PORT=22
MAX_SSH_PORT=65535
DEFAULT_UFW_PORTS="80/tcp,443/tcp,443/udp,8443/udp,8444/udp"
DEFAULT_STATE_FILE="/var/lib/vpn-stack/prepare-server.state"

export DEBIAN_FRONTEND=noninteractive

# Runtime options (CLI / env / state)
STATE_FILE="${STATE_FILE:-$DEFAULT_STATE_FILE}"
NON_INTERACTIVE=0
ASSUME_YES=0
DRY_RUN=0
RESUME_MODE=0
RESET_STATE=0
CURRENT_STEP_ID=""
PREPARE_TEMP_FILES=()

# Desired configuration state (persisted, NO passwords stored!)
DO_UNLOCK_CLOUD_INIT="${DO_UNLOCK_CLOUD_INIT:-0}"
DO_UPGRADE="${DO_UPGRADE:-}"
DO_OPTIMIZE="${DO_OPTIMIZE:-}"
DO_PROXY_TUNING="${DO_PROXY_TUNING:-1}"
DO_UTILS="${DO_UTILS:-}"
DO_BBR_IPV6="${DO_BBR_IPV6:-}"
DO_ROOT_PW="${DO_ROOT_PW:-}"
DO_CREATE_USER="${DO_CREATE_USER:-}"
USER_NAME="${USER_NAME:-}"
USER_NOPASSWD="${USER_NOPASSWD:-}"
SSH_KEY_ACTION="${SSH_KEY_ACTION:-}"
SSH_KEY_INPUT="${SSH_KEY_INPUT:-}"
CHANGE_SSH_PORT="${CHANGE_SSH_PORT:-}"
SSH_PORT="${SSH_PORT:-}"
DISABLE_PASSWORD_AUTH="${DISABLE_PASSWORD_AUTH:-}"
DO_UFW="${DO_UFW:-1}"
UFW_PORTS="${UFW_PORTS:-$DEFAULT_UFW_PORTS}"
BLOCK_PING="${BLOCK_PING:-}"
DO_FAIL2BAN="${DO_FAIL2BAN:-1}"
DO_ZAPRET="${DO_ZAPRET:-}"
DO_3XUI="${DO_3XUI:-}"
XUI_VERSION="${XUI_VERSION:-}"

# State tracking
COMPLETED_STEPS=""
FAILED_STEP=""
CREATED_USER=""
KEYS_INSTALLED="false"
EFFECTIVE_SSH_PORT="$DEFAULT_SSH_PORT"
SSH_SERVICE="ssh"
OS_ID=""
OS_LIKE=""
HAS_FAILED_STEPS=0

# Honest outcome tracking
RES_CLOUD_INIT="не запрашивалось"
RES_UPGRADE="пропущено"
RES_OPTIMIZE="пропущено"
RES_PROXY_TUNING="пропущено"
RES_UTILS="пропущено"
RES_BBR="не изменялось"
RES_IPV6="не изменялось"
RES_ROOT_PW="пропущено"
RES_USER="пропущено"
RES_SSH_KEYS="не установлены"
RES_SSH_PORT="не изменён"
RES_PASS_AUTH="без изменений"
RES_UFW="пропущено"
RES_PING="без изменений"
RES_FAIL2BAN="пропущено"
RES_ZAPRET="пропущено"
RES_3XUI="пропущено"

#####################################
# СПРАВКА И РАЗБОР АРГУМЕНТОВ
#####################################

print_usage() {
    cat <<'EOF'
Использование: prepare-server.sh [ОПЦИИ]

Опции режима работы:
  -h, --help                   Показать эту справку и выйти
  -y, --yes                    Подтверждать итоговый план без дополнительного вопроса
      --non-interactive        Работать без интерактивных запросов (используя флаги/env/значения по умолчанию)
      --dry-run                Показать план действий и выйти без изменений в системе
      --resume                 Продолжить выполнение с незавершённого шага из state-файла
      --reset-state            Удалить сохранённый state-файл и начать заново
      --state-file PATH        Путь к state-файлу (по умолчанию: /var/lib/vpn-stack/prepare-server.state)

Опции конфигурации:
      --unlock-cloud-init      Снять ограничения прямого входа root в cloud-init
      --skip-upgrade           Пропустить apt upgrade
      --do-upgrade             Выполнить apt upgrade
      --skip-optimize          Пропустить глубокую оптимизацию VPS
      --do-optimize            Выполнить глубокую оптимизацию VPS
      --skip-utils             Пропустить установку утилит мониторинга
      --do-utils               Установить утилиты мониторинга
      --skip-proxy-tuning      Пропустить сетевой sysctl-тюнинг (conntrack/buffers)
      --enable-bbr-disable-ipv6 Включить TCP BBR и отключить IPv6
      --skip-bbr-ipv6          Не менять BBR и IPv6
      --user NAME              Создать (или использовать) обычного пользователя с sudo
      --user-nopasswd          Разрешить sudo без пароля для указанного пользователя
      --ssh-key KEY_OR_FILE    Публичный SSH-ключ или путь к .pub файлу
      --ssh-port PORT          Установить порт SSH (22-65535)
      --disable-password-auth  Отключить вход по паролю (только при наличии валидного SSH-ключа)
      --no-ufw                 Не устанавливать и не включать UFW
      --ufw-ports LIST         Список доп. портов UFW через запятую (по умолчанию: 80/tcp,443/tcp,443/udp,8443/udp,8444/udp)
      --block-ping             Блокировать входящие ICMP ping в UFW
      --no-fail2ban            Не устанавливать и не настраивать Fail2ban
      --enable-zapret          Установить Server-Side Zapret nfqws
      --skip-zapret            Не устанавливать Zapret
      --install-3xui           Установить 3x-ui
      --3xui-version TAG       Установить конкретную версию 3x-ui (например, v2.9.4)
      --no-3xui                Не устанавливать 3x-ui
EOF
}

parse_cli_args() {
    while [ "$#" -gt 0 ]; do
        case "$1" in
            -h|--help)
                print_usage
                exit 0
                ;;
            -y|--yes)
                ASSUME_YES=1
                ;;
            --non-interactive)
                NON_INTERACTIVE=1
                ASSUME_YES=1
                ;;
            --dry-run)
                DRY_RUN=1
                ;;
            --resume)
                RESUME_MODE=1
                ;;
            --reset-state)
                RESET_STATE=1
                ;;
            --state-file)
                [ "$#" -ge 2 ] || { echo "Ошибка: --state-file требует путь." >&2; exit 2; }
                STATE_FILE="$2"
                shift
                ;;
            --unlock-cloud-init) DO_UNLOCK_CLOUD_INIT=1 ;;
            --do-upgrade) DO_UPGRADE=1 ;;
            --skip-upgrade) DO_UPGRADE=0 ;;
            --do-optimize) DO_OPTIMIZE=1 ;;
            --skip-optimize) DO_OPTIMIZE=0 ;;
            --do-utils) DO_UTILS=1 ;;
            --skip-utils) DO_UTILS=0 ;;
            --skip-proxy-tuning) DO_PROXY_TUNING=0 ;;
            --enable-bbr-disable-ipv6) DO_BBR_IPV6=1 ;;
            --skip-bbr-ipv6) DO_BBR_IPV6=0 ;;
            --user)
                [ "$#" -ge 2 ] || { echo "Ошибка: --user требует имя пользователя." >&2; exit 2; }
                DO_CREATE_USER=1
                USER_NAME="$2"
                shift
                ;;
            --user-nopasswd) USER_NOPASSWD=1 ;;
            --ssh-key)
                [ "$#" -ge 2 ] || { echo "Ошибка: --ssh-key требует ключ или путь к файлу." >&2; exit 2; }
                SSH_KEY_ACTION="paste"
                SSH_KEY_INPUT="$2"
                shift
                ;;
            --ssh-port)
                [ "$#" -ge 2 ] || { echo "Ошибка: --ssh-port требует номер порта." >&2; exit 2; }
                CHANGE_SSH_PORT=1
                SSH_PORT="$2"
                shift
                ;;
            --disable-password-auth) DISABLE_PASSWORD_AUTH=1 ;;
            --no-ufw) DO_UFW=0 ;;
            --ufw-ports)
                [ "$#" -ge 2 ] || { echo "Ошибка: --ufw-ports требует список портов." >&2; exit 2; }
                UFW_PORTS="$2"
                shift
                ;;
            --block-ping) BLOCK_PING=1 ;;
            --no-fail2ban) DO_FAIL2BAN=0 ;;
            --enable-zapret) DO_ZAPRET=1 ;;
            --skip-zapret) DO_ZAPRET=0 ;;
            --install-3xui) DO_3XUI=1 ;;
            --3xui-version)
                [ "$#" -ge 2 ] || { echo "Ошибка: --3xui-version требует тег версии (например v2.9.4)." >&2; exit 2; }
                DO_3XUI=1
                XUI_VERSION="$2"
                shift
                ;;
            --no-3xui) DO_3XUI=0 ;;
            *)
                echo "Ошибка: неизвестный параметр '$1'. Используйте --help." >&2
                exit 2
                ;;
        esac
        shift
    done

    if [[ "${ENABLE_ZAPRET:-}" == "y" || "${ENABLE_ZAPRET:-}" == "1" ]] && [ -z "$DO_ZAPRET" ]; then
        DO_ZAPRET=1
    fi
}

#####################################
# ВСПОМОГАТЕЛЬНЫЕ ФУНКЦИИ И CLEANUP
#####################################

register_temp_file() {
    PREPARE_TEMP_FILES+=("$1")
}

_prepare_cleanup_trap() {
    local rc=$?
    local f
    for f in "${PREPARE_TEMP_FILES[@]:-}"; do
        [ -n "$f" ] && rm -rf -- "$f" 2>/dev/null || true
    done
    if [ "$rc" -ne 0 ] && [ -n "${CURRENT_STEP_ID:-}" ] && [ "${DRY_RUN:-0}" -eq 0 ]; then
        FAILED_STEP="$CURRENT_STEP_ID"
        save_state 2>/dev/null || true
        echo "" >&2
        echo "[!] Выполнение прервано на шаге '$CURRENT_STEP_ID' (код выхода: $rc)." >&2
        echo "[!] Введённые настройки сохранены в: $STATE_FILE" >&2
        echo "[!] Для продолжения запустите скрипт повторно с флагом --resume" >&2
    fi
    if declare -F release_stack_lock >/dev/null 2>&1; then
        release_stack_lock
    fi
    exit "$rc"
}

save_state() {
    [ "${DRY_RUN:-0}" -eq 0 ] || return 0
    local state_dir
    state_dir="$(dirname "$STATE_FILE")"
    if [ -L "$STATE_FILE" ]; then
        echo "Ошибка безопасности: state-файл $STATE_FILE является символической ссылкой!" >&2
        return 1
    fi
    mkdir -p "$state_dir" 2>/dev/null || return 1
    chmod 700 "$state_dir" 2>/dev/null || true

    local tmp
    tmp=$(umask 077; mktemp "${STATE_FILE}.tmp.XXXXXX") || return 1

    _emit_kv() {
        local k="$1" v="${2:-}"
        printf '%s=%q\n' "$k" "$v"
    }

    if ! {
        echo "# prepare-server.sh state file (no passwords stored)"
        _emit_kv "UPDATED_AT" "$(date -u '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null || echo unknown)"
        _emit_kv "COMPLETED_STEPS" "$COMPLETED_STEPS"
        _emit_kv "FAILED_STEP" "$FAILED_STEP"
        _emit_kv "DO_UNLOCK_CLOUD_INIT" "$DO_UNLOCK_CLOUD_INIT"
        _emit_kv "DO_UPGRADE" "$DO_UPGRADE"
        _emit_kv "DO_OPTIMIZE" "$DO_OPTIMIZE"
        _emit_kv "DO_PROXY_TUNING" "$DO_PROXY_TUNING"
        _emit_kv "DO_UTILS" "$DO_UTILS"
        _emit_kv "DO_BBR_IPV6" "$DO_BBR_IPV6"
        _emit_kv "DO_ROOT_PW" "$DO_ROOT_PW"
        _emit_kv "DO_CREATE_USER" "$DO_CREATE_USER"
        _emit_kv "USER_NAME" "$USER_NAME"
        _emit_kv "USER_NOPASSWD" "$USER_NOPASSWD"
        _emit_kv "SSH_KEY_ACTION" "$SSH_KEY_ACTION"
        _emit_kv "CHANGE_SSH_PORT" "$CHANGE_SSH_PORT"
        _emit_kv "SSH_PORT" "$SSH_PORT"
        _emit_kv "DISABLE_PASSWORD_AUTH" "$DISABLE_PASSWORD_AUTH"
        _emit_kv "DO_UFW" "$DO_UFW"
        _emit_kv "UFW_PORTS" "$UFW_PORTS"
        _emit_kv "BLOCK_PING" "$BLOCK_PING"
        _emit_kv "DO_FAIL2BAN" "$DO_FAIL2BAN"
        _emit_kv "DO_ZAPRET" "$DO_ZAPRET"
        _emit_kv "DO_3XUI" "$DO_3XUI"
        _emit_kv "XUI_VERSION" "$XUI_VERSION"
    } > "$tmp"; then
        rm -f -- "$tmp"
        return 1
    fi

    chmod 600 "$tmp" 2>/dev/null || true
    mv -f -- "$tmp" "$STATE_FILE"
}

load_state() {
    [ -f "$STATE_FILE" ] && [ ! -L "$STATE_FILE" ] || return 1
    if [ "${EUID:-$(id -u)}" -eq 0 ] && command -v stat >/dev/null 2>&1; then
        local owner perms
        owner=$(stat -c "%u" "$STATE_FILE" 2>/dev/null || echo "")
        perms=$(stat -c "%a" "$STATE_FILE" 2>/dev/null || echo "")
        if [ -n "$owner" ] && [ "$owner" != "0" ]; then
            echo "Предупреждение: state-файл $STATE_FILE принадлежит не root (uid $owner), игнорируется." >&2
            return 1
        fi
        if [[ "$perms" =~ [2367]$ ]] || [[ "$perms" =~ [2367][0-7]$ ]]; then
            echo "Предупреждение: state-файл $STATE_FILE доступен на запись группе/всем (mode $perms), игнорируется." >&2
            return 1
        fi
    fi

    # Безопасный разбор key=value без произвольного source
    local line key val
    while IFS= read -r line || [ -n "$line" ]; do
        [[ -z "$line" || "$line" == \#* ]] && continue
        key="${line%%=*}"
        val="${line#*=}"
        # Снимаем простое %q-экранирование
        case "$val" in
            "''") val="" ;;
            \'*\') val="${val#\'}" ; val="${val%\'}" ;;
        esac
        # Деэкранируем обратные слеши из printf %q
        val="${val//\\ / }"
        case "$key" in
            COMPLETED_STEPS) COMPLETED_STEPS="$val" ;;
            FAILED_STEP) FAILED_STEP="$val" ;;
            DO_UNLOCK_CLOUD_INIT) [ -n "${DO_UNLOCK_CLOUD_INIT:-}" ] && [ "$DO_UNLOCK_CLOUD_INIT" != "0" ] || DO_UNLOCK_CLOUD_INIT="$val" ;;
            DO_UPGRADE) [ -n "$DO_UPGRADE" ] || DO_UPGRADE="$val" ;;
            DO_OPTIMIZE) [ -n "$DO_OPTIMIZE" ] || DO_OPTIMIZE="$val" ;;
            DO_PROXY_TUNING) [ -n "$DO_PROXY_TUNING" ] || DO_PROXY_TUNING="$val" ;;
            DO_UTILS) [ -n "$DO_UTILS" ] || DO_UTILS="$val" ;;
            DO_BBR_IPV6) [ -n "$DO_BBR_IPV6" ] || DO_BBR_IPV6="$val" ;;
            DO_ROOT_PW) [ -n "$DO_ROOT_PW" ] || DO_ROOT_PW="$val" ;;
            DO_CREATE_USER) [ -n "$DO_CREATE_USER" ] || DO_CREATE_USER="$val" ;;
            USER_NAME) [ -n "$USER_NAME" ] || USER_NAME="$val" ;;
            USER_NOPASSWD) [ -n "$USER_NOPASSWD" ] || USER_NOPASSWD="$val" ;;
            SSH_KEY_ACTION) [ -n "$SSH_KEY_ACTION" ] || SSH_KEY_ACTION="$val" ;;
            CHANGE_SSH_PORT) [ -n "$CHANGE_SSH_PORT" ] || CHANGE_SSH_PORT="$val" ;;
            SSH_PORT) [ -n "$SSH_PORT" ] || SSH_PORT="$val" ;;
            DISABLE_PASSWORD_AUTH) [ -n "$DISABLE_PASSWORD_AUTH" ] || DISABLE_PASSWORD_AUTH="$val" ;;
            DO_UFW) [ -n "$DO_UFW" ] || DO_UFW="$val" ;;
            UFW_PORTS) [ "$UFW_PORTS" != "$DEFAULT_UFW_PORTS" ] || UFW_PORTS="$val" ;;
            BLOCK_PING) [ -n "$BLOCK_PING" ] || BLOCK_PING="$val" ;;
            DO_FAIL2BAN) [ -n "$DO_FAIL2BAN" ] || DO_FAIL2BAN="$val" ;;
            DO_ZAPRET) [ -n "$DO_ZAPRET" ] || DO_ZAPRET="$val" ;;
            DO_3XUI) [ -n "$DO_3XUI" ] || DO_3XUI="$val" ;;
            XUI_VERSION) [ -n "$XUI_VERSION" ] || XUI_VERSION="$val" ;;
        esac
    done < "$STATE_FILE"
    return 0
}

is_step_done() {
    local step_id="$1"
    [[ " ${COMPLETED_STEPS} " == *" ${step_id} "* ]]
}

mark_step_done() {
    local step_id="$1"
    if ! is_step_done "$step_id"; then
        COMPLETED_STEPS="${COMPLETED_STEPS:+$COMPLETED_STEPS }${step_id}"
    fi
    if [ "$FAILED_STEP" = "$step_id" ]; then
        FAILED_STEP=""
    fi
    CURRENT_STEP_ID=""
    save_state || true
}

mark_step_failed() {
    local step_id="$1"
    FAILED_STEP="$step_id"
    HAS_FAILED_STEPS=1
    CURRENT_STEP_ID=""
    save_state || true
}

clear_state() {
    rm -f -- "$STATE_FILE" 2>/dev/null || true
    COMPLETED_STEPS=""
    FAILED_STEP=""
}

step_start() {
    CURRENT_STEP_ID="$1"
    FAILED_STEP="$1"
    save_state || true
}

#####################################
# ФУНКЦИИ ВАЛИДАЦИИ И ПОДДЕРЖКИ
#####################################

prompt_yes_no() {
    local prompt_text="$1"
    local default_ans="${2:-}"
    if [ "$NON_INTERACTIVE" -eq 1 ]; then
        [ "$default_ans" = "yes" ] && return 0 || return 1
    fi
    while true; do
        local ans=""
        local hint="(yes/no)"
        [ "$default_ans" = "yes" ] && hint="(Y/n)"
        [ "$default_ans" = "no" ] && hint="(y/N)"
        if ! read -rp "$prompt_text $hint: " ans; then
            echo "" # Перенос строки при EOF
            return 1
        fi
        if [ -z "$ans" ] && [ -n "$default_ans" ]; then
            [ "$default_ans" = "yes" ] && return 0 || return 1
        fi
        case "$ans" in
            yes|y|Y|YES) return 0 ;;
            no|n|N|NO) return 1 ;;
            *) echo "Введите yes или no" ;;
        esac
    done
}

validate_password() {
    local p="$1"
    [[ ${#p} -ge 12 ]] &&
    [[ "$p" =~ [a-z] ]] &&
    [[ "$p" =~ [A-Z] ]] &&
    [[ "$p" =~ [0-9] ]] &&
    [[ "$p" =~ [^a-zA-Z0-9] ]]
}

validate_username() {
    [[ "$1" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]]
}

validate_port() {
    [[ "$1" =~ ^[0-9]+$ ]] &&
    (( "$1" >= MIN_SSH_PORT && "$1" <= MAX_SSH_PORT ))
}

validate_ssh_pubkey() {
    local key="$1"
    [ -n "$key" ] || return 1

    # Запрет многострочного ввода (инъекция лишних строк в authorized_keys)
    case "$key" in
        *$'\n'*|*$'\r'*) return 1 ;;
    esac

    # Базовая проверка префикса формата OpenSSH
    if ! [[ "$key" =~ ^(ssh-rsa|ssh-ed25519|ecdsa-sha2-nistp256|ecdsa-sha2-nistp384|ecdsa-sha2-nistp521|sk-ssh-ed25519@openssh\.com|sk-ecdsa-sha2-nistp256@openssh\.com|[a-z0-9._-]+-cert-v01@openssh\.com)[[:space:]]+[A-Za-z0-9+/=]{16,}([[:space:]].*)?$ ]]; then
        return 1
    fi

    # Криптографическая/структурная проверка через ssh-keygen (если доступен)
    if command -v ssh-keygen >/dev/null 2>&1; then
        local tmp_k
        tmp_k=$(mktemp "${TMPDIR:-/tmp}/sshkey_check.XXXXXX") || return 1
        printf '%s\n' "$key" > "$tmp_k"
        if ! ssh-keygen -l -f "$tmp_k" >/dev/null 2>&1; then
            rm -f -- "$tmp_k"
            return 1
        fi
        rm -f -- "$tmp_k"
    fi
    return 0
}

resolve_ssh_pubkey_input() {
    local raw="$1"
    local cleaned
    cleaned=$(printf '%s' "$raw" | tr -d '\r\n' | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' -e 's/^["'"'"']\(.*\)["'"'"']$/\1/')
    [ -n "$cleaned" ] || return 1

    if [[ "$cleaned" == ~* ]]; then
        cleaned="${cleaned/#\~/$HOME}"
    fi

    # Если похоже на путь к файлу, но файл не существует — явная ошибка, а не запись пути в authorized_keys!
    if [[ "$cleaned" == /* || "$cleaned" == ./* || "$cleaned" == ../* || "$cleaned" == *.pub ]]; then
        if [ ! -f "$cleaned" ] || [ ! -r "$cleaned" ]; then
            echo "Ошибка: файл публичного ключа '$cleaned' не найден или недоступен для чтения." >&2
            return 1
        fi
        local file_key
        file_key=$(grep -m 1 -E '^(ssh-rsa|ssh-ed25519|ecdsa-sha2-nistp[0-9]+|sk-ssh-ed25519@openssh\.com|sk-ecdsa-sha2-nistp256@openssh\.com|[a-z0-9._-]+-cert-v01@openssh\.com)[[:space:]]+' "$cleaned" 2>/dev/null || head -n 1 "$cleaned" 2>/dev/null || true)
        cleaned=$(printf '%s' "$file_key" | tr -d '\r\n')
    fi

    if ! validate_ssh_pubkey "$cleaned"; then
        echo "Ошибка: строка не является валидным публичным SSH-ключом OpenSSH." >&2
        return 1
    fi
    printf '%s\n' "$cleaned"
    return 0
}

detect_current_ssh_port() {
    local port=""
    if command -v sshd >/dev/null 2>&1; then
        port=$(sshd -T 2>/dev/null | awk '/^port /{print $2; exit}' || true)
    elif [ -x /usr/sbin/sshd ]; then
        port=$(/usr/sbin/sshd -T 2>/dev/null | awk '/^port /{print $2; exit}' || true)
    fi

    if ! validate_port "${port:-}" 2>/dev/null; then
        local cfg
        for cfg in /etc/ssh/sshd_config.d/*.conf /etc/ssh/sshd_config; do
            [ -f "$cfg" ] || continue
            port=$(awk '/^[[:space:]]*Port[[:space:]]+[0-9]+/{print $2; exit}' "$cfg" 2>/dev/null || true)
            if validate_port "${port:-}" 2>/dev/null; then
                break
            fi
            port=""
        done
    fi

    if validate_port "${port:-}" 2>/dev/null; then
        echo "$port"
    else
        echo "$DEFAULT_SSH_PORT"
    fi
}

get_ssh_service_name() {
    if [ "${ID:-}" = "alpine" ] || [ -f /etc/alpine-release ] || [ -f /etc/init.d/sshd ] || { [ -f /etc/os-release ] && grep -qi "alpine" /etc/os-release; }; then
        echo "sshd"
    elif command -v systemctl >/dev/null 2>&1 && systemctl list-unit-files 2>/dev/null | grep -q "^sshd\.service"; then
        echo "sshd"
    else
        echo "ssh"
    fi
}

apt_retry() {
    local max_attempts=3
    local attempt=1
    local wait_sec=0

    while command -v fuser >/dev/null 2>&1 && fuser /var/lib/dpkg/lock-frontend /var/lib/apt/lists/lock >/dev/null 2>&1; do
        if [ "$wait_sec" -ge 120 ]; then
            echo "Ошибка: APT/DPKG заблокирован более 120 секунд." >&2
            return 1
        fi
        echo "Ожидание освобождения блокировки APT..."
        sleep 3
        wait_sec=$((wait_sec + 3))
    done

    while [ "$attempt" -le "$max_attempts" ]; do
        if apt-get "$@"; then
            return 0
        fi
        if [ "$attempt" -lt "$max_attempts" ]; then
            echo "Предупреждение: apt-get ($*) завершился с ошибкой (попытка $attempt/$max_attempts). Повтор через 5 сек..." >&2
            sleep 5
        fi
        attempt=$((attempt + 1))
    done
    return 1
}

safe_sudoers() {
    local target_user="$1"
    local file="/etc/sudoers.d/$target_user"

    chown root:root "$file" 2>/dev/null || true
    chmod 440 "$file" || return 1
    if ! visudo -cf "$file"; then
        echo "Критическая ошибка: Создан невалидный файл sudoers! Удаление файла во избежание поломки sudo." >&2
        rm -f "$file"
        return 1
    fi
    return 0
}

has_valid_authorized_key() {
    local auth_file="$1"
    [ -f "$auth_file" ] && [ -s "$auth_file" ] || return 1
    grep -qE '(^|[[:space:]])(ssh-rsa|ssh-ed25519|ecdsa-sha2-nistp[0-9]+|sk-ssh-ed25519@openssh\.com|sk-ecdsa-sha2-nistp256@openssh\.com|[a-z0-9._-]+-cert-v01@openssh\.com)[[:space:]]+[A-Za-z0-9+/=]{16,}' "$auth_file" 2>/dev/null
}

append_authorized_key_safe() {
    local target_user="$1"
    local user_home="$2"
    local pub_key="$3"

    mkdir -p "$user_home/.ssh"
    chmod 700 "$user_home/.ssh" || true

    local auth_file="$user_home/.ssh/authorized_keys"
    touch "$auth_file"
    if [ -s "$auth_file" ]; then
        local last_c
        last_c=$(tail -c 1 "$auth_file" 2>/dev/null || true)
        [ -n "$last_c" ] && echo "" >> "$auth_file"
    fi

    if ! grep -qxF "$pub_key" "$auth_file" 2>/dev/null; then
        printf '%s\n' "$pub_key" >> "$auth_file"
    fi

    chmod 600 "$auth_file" || true
    chown -R "$target_user":"$target_user" "$user_home/.ssh" 2>/dev/null || chown -R "$target_user" "$user_home/.ssh" || true
}

setup_ssh_keys() {
    local target_user="$1"
    local user_home

    user_home=$(getent passwd "$target_user" | cut -d: -f6) || user_home=""
    if [[ -z "$user_home" ]]; then
        echo "Ошибка: Не удалось определить домашний каталог для пользователя $target_user" >&2
        return 1
    fi

    local choice=""
    if [ "$SSH_KEY_ACTION" = "generate" ]; then
        choice=1
    elif [ "$SSH_KEY_ACTION" = "paste" ]; then
        choice=2
    elif [ "$SSH_KEY_ACTION" = "skip" ] || [ "$NON_INTERACTIVE" -eq 1 ]; then
        choice=3
    else
        echo "-------------------------------------"
        echo "НАСТРОЙКА SSH КЛЮЧЕЙ ДЛЯ: $target_user"
        echo "1) Сгенерировать новую пару ключей на сервере (НЕ РЕКОМЕНДУЕТСЯ)"
        echo "2) Ввести (вставить) уже существующий Public Key (РЕКОМЕНДУЕТСЯ)"
        echo "3) Пропустить"
        if ! read -rp "Ваш выбор (1-3): " choice; then
            choice=3
        fi
    fi

    case "$choice" in
        1)
            echo "ВНИМАНИЕ: Генерация ключей на сервере менее безопасна, так как приватный ключ отображается в консоли."
            if [ "$NON_INTERACTIVE" -eq 0 ] && ! prompt_yes_no "Вы действительно хотите сгенерировать ключ на сервере?" "no"; then
                return 1
            fi

            mkdir -p "$user_home/.ssh"
            chmod 700 "$user_home/.ssh" || true

            # Не перезаписываем существующие ключи без резервной копии
            if [ -f "$user_home/.ssh/id_ed25519" ] || [ -f "$user_home/.ssh/id_ed25519.pub" ]; then
                local ts
                ts=$(date '+%Y%m%d%H%M%S')
                [ -f "$user_home/.ssh/id_ed25519" ] && cp -p "$user_home/.ssh/id_ed25519" "$user_home/.ssh/id_ed25519.bak.$ts"
                [ -f "$user_home/.ssh/id_ed25519.pub" ] && cp -p "$user_home/.ssh/id_ed25519.pub" "$user_home/.ssh/id_ed25519.pub.bak.$ts"
                rm -f "$user_home/.ssh/id_ed25519" "$user_home/.ssh/id_ed25519.pub"
                echo "Предыдущая пара ключей сохранена в *.bak.$ts"
            fi

            echo "Генерируем ключи Ed25519..."
            if ! ssh-keygen -t ed25519 -f "$user_home/.ssh/id_ed25519" -C "vps-$target_user" -N "" -q; then
                echo "Ошибка при генерации ключа." >&2
                return 1
            fi

            local generated_pub
            generated_pub=$(cat "$user_home/.ssh/id_ed25519.pub")
            append_authorized_key_safe "$target_user" "$user_home" "$generated_pub"

            echo ""
            echo "==========================================================="
            echo "!!! СОХРАНИТЕ ЭТОТ ПРИВАТНЫЙ КЛЮЧ ПРЯМО СЕЙЧАС !!!"
            echo "==========================================================="
            cat "$user_home/.ssh/id_ed25519"
            echo "==========================================================="
            echo ""
            if [ "$NON_INTERACTIVE" -eq 0 ]; then
                read -rp "Нажмите Enter, когда сохраните ключ..." || true
            fi
            return 0
            ;;
        2)
            local raw_key="${SSH_KEY_INPUT:-}"
            local valid_key=""
            local attempt=1
            while true; do
                if [ -z "$raw_key" ]; then
                    if [ "$NON_INTERACTIVE" -eq 1 ]; then
                        echo "Ошибка: ключ не передан через --ssh-key." >&2
                        return 1
                    fi
                    echo "Вставьте публичный ключ (ssh-ed25519/ssh-rsa/ecdsa-...) или путь к .pub файлу (пустая строка — отмена):"
                    if ! read -r raw_key; then
                        return 1
                    fi
                    if [ -z "$raw_key" ]; then
                        echo "Отмена добавления ключа."
                        return 1
                    fi
                fi

                if valid_key=$(resolve_ssh_pubkey_input "$raw_key"); then
                    append_authorized_key_safe "$target_user" "$user_home" "$valid_key"
                    echo "Валидный публичный ключ успешно добавлен."
                    return 0
                fi

                if [ "$NON_INTERACTIVE" -eq 1 ] || [ "$attempt" -ge 3 ]; then
                    echo "Ошибка: не удалось получить валидный SSH-ключ." >&2
                    return 1
                fi
                raw_key=""
                attempt=$((attempt + 1))
            done
            ;;
        *)
            echo "Пропуск настройки ключей."
            return 1
            ;;
    esac
}

download_3xui_installer() {
    local dest="$1"
    local url="https://raw.githubusercontent.com/mhsanaei/3x-ui/master/install.sh"
    if ! curl -fsSL --connect-timeout 15 --max-time 120 --retry 3 "$url" -o "$dest"; then
        echo "Ошибка: не удалось скачать установщик 3x-ui ($url)." >&2
        return 1
    fi
    if [ ! -s "$dest" ]; then
        echo "Ошибка: скачанный установщик 3x-ui пуст." >&2
        return 1
    fi
    local first_line
    first_line=$(head -n 1 "$dest" 2>/dev/null || echo "")
    if [[ "$first_line" != '#!'* ]]; then
        echo "Ошибка: скачанный файл 3x-ui не является shell-скриптом (первая строка: '$first_line')." >&2
        return 1
    fi
    if [ -n "${XUI_INSTALL_SHA256:-}" ]; then
        if ! verify_file_sha256 "$dest" "$XUI_INSTALL_SHA256"; then
            echo "Ошибка: контрольная сумма SHA256 установщика 3x-ui не совпала!" >&2
            return 1
        fi
    fi
    return 0
}

#####################################
# СБОР КОНФИГУРАЦИИ И ПЛАН ВЫПОЛНЕНИЯ
#####################################

print_execution_plan() {
    echo ""
    echo "==========================================================="
    echo "  ПЛАН ПОДГОТОВКИ СЕРВЕРА"
    echo "==========================================================="
    echo "  ОС:                     ${NAME:-Linux} ${VERSION_ID:-}"
    echo "  State-файл:             $STATE_FILE"
    [ -n "$COMPLETED_STEPS" ] && echo "  Уже выполнено:          $COMPLETED_STEPS"
    [ -n "$FAILED_STEP" ]     && echo "  Сбой на прошлом запуске: $FAILED_STEP"
    echo "  Снятие cloud-init root: $( [ "$DO_UNLOCK_CLOUD_INIT" = "1" ] && echo "ДА" || echo "нет" )"
    echo "  apt upgrade + clean:    $( [ "$DO_UPGRADE" = "1" ] && echo "ДА" || echo "нет" )"
    echo "  Глубокая оптимизация:   $( [ "$DO_OPTIMIZE" = "1" ] && echo "ДА (без маскирования getty@tty1 и удаления g++/linux-headers)" || echo "нет" )"
    echo "  Proxy sysctl tuning:    $( [ "$DO_PROXY_TUNING" = "1" ] && echo "ДА" || echo "нет" )"
    echo "  Утилиты мониторинга:    $( [ "$DO_UTILS" = "1" ] && echo "ДА" || echo "нет" )"
    echo "  TCP BBR + Disable IPv6: $( [ "$DO_BBR_IPV6" = "1" ] && echo "ДА" || echo "нет" )"
    echo "  Смена пароля root:      $( [ "$DO_ROOT_PW" = "1" ] && echo "ДА (интерактивно)" || echo "нет" )"
    if [ "$DO_CREATE_USER" = "1" ] && [ -n "$USER_NAME" ]; then
        echo "  Пользователь:           $USER_NAME (NOPASSWD sudo: $( [ "$USER_NOPASSWD" = "1" ] && echo "ДА" || echo "нет" ))"
    else
        echo "  Пользователь:           нет"
    fi
    echo "  SSH порт:               ${SSH_PORT:-$EFFECTIVE_SSH_PORT} (текущий: $EFFECTIVE_SSH_PORT)"
    echo "  Действие с SSH-ключом:  ${SSH_KEY_ACTION:-skip}"
    echo "  Отключить пароли SSH:   $( [ "$DISABLE_PASSWORD_AUTH" = "1" ] && echo "ДА (если валидный ключ подтверждён)" || echo "нет" )"
    echo "  UFW фаервол:            $( [ "$DO_UFW" = "1" ] && echo "ДА (порты: $UFW_PORTS, ping block: $( [ "$BLOCK_PING" = "1" ] && echo "ДА" || echo "нет" ))" || echo "нет" )"
    echo "  Fail2ban:               $( [ "$DO_FAIL2BAN" = "1" ] && echo "ДА" || echo "нет" )"
    echo "  Server-Side Zapret:     $( [ "$DO_ZAPRET" = "1" ] && echo "ДА" || echo "нет" )"
    echo "  3x-ui:                  $( [ "$DO_3XUI" = "1" ] && echo "ДА (${XUI_VERSION:-latest})" || echo "нет" )"
    echo "==========================================================="
    echo ""
}

collect_configuration() {
    EFFECTIVE_SSH_PORT="$(detect_current_ssh_port)"
    SSH_SERVICE="$(get_ssh_service_name)"

    if [ -z "$SSH_PORT" ]; then
        SSH_PORT="$EFFECTIVE_SSH_PORT"
    fi
    if ! validate_port "$SSH_PORT"; then
        echo "Ошибка: недопустимый SSH-порт '$SSH_PORT' (допустимый диапазон $MIN_SSH_PORT-$MAX_SSH_PORT)." >&2
        exit 2
    fi

    if [ "$DO_UNLOCK_CLOUD_INIT" != "1" ] && [ "$NON_INTERACTIVE" -eq 0 ] && [ -d /etc/cloud ]; then
        if prompt_yes_no "Снять ограничения cloud-init на прямой вход root по SSH?" "no"; then
            DO_UNLOCK_CLOUD_INIT=1
        else
            DO_UNLOCK_CLOUD_INIT=0
        fi
    fi

    if [ -z "$DO_UPGRADE" ]; then
        if prompt_yes_no "Выполнить полное обновление системы (apt upgrade) и очистку?" "no"; then DO_UPGRADE=1; else DO_UPGRADE=0; fi
    fi
    if [ -z "$DO_OPTIMIZE" ]; then
        if prompt_yes_no "Выполнить оптимизацию VPS (очистка балласта, адаптивный zRAM, лимиты логов)?" "no"; then DO_OPTIMIZE=1; else DO_OPTIMIZE=0; fi
    fi
    if [ -z "$DO_UTILS" ]; then
        if prompt_yes_no "Установить системные утилиты и инструменты мониторинга?" "yes"; then DO_UTILS=1; else DO_UTILS=0; fi
    fi
    if [ -z "$DO_BBR_IPV6" ]; then
        if prompt_yes_no "Включить TCP BBR и отключить IPv6?" "yes"; then DO_BBR_IPV6=1; else DO_BBR_IPV6=0; fi
    fi
    if [ -z "$DO_ROOT_PW" ]; then
        if [ "$NON_INTERACTIVE" -eq 1 ]; then
            DO_ROOT_PW=0
        elif prompt_yes_no "Сменить пароль root?" "no"; then
            DO_ROOT_PW=1
        else
            DO_ROOT_PW=0
        fi
    fi

    if [ -z "$DO_CREATE_USER" ]; then
        if [ "$NON_INTERACTIVE" -eq 1 ]; then
            DO_CREATE_USER=0
        elif prompt_yes_no "Создать обычного пользователя с sudo?" "no"; then
            DO_CREATE_USER=1
        else
            DO_CREATE_USER=0
        fi
    fi

    if [ "$DO_CREATE_USER" = "1" ] && [ -z "$USER_NAME" ]; then
        while [ "$NON_INTERACTIVE" -eq 0 ]; do
            local candidate=""
            read -rp "Имя пользователя (пустая строка — отменить): " candidate || break
            if [ -z "$candidate" ]; then
                DO_CREATE_USER=0
                break
            fi
            if ! validate_username "$candidate"; then
                echo "Неверное имя. Используйте строчные латинские буквы, цифры, '_' или '-', начиная с буквы/'_'."
                continue
            fi
            if prompt_yes_no "Подтвердить имя пользователя '$candidate'?" "yes"; then
                USER_NAME="$candidate"
                break
            fi
        done
    elif [ "$DO_CREATE_USER" = "1" ] && ! validate_username "$USER_NAME"; then
        echo "Ошибка: недопустимое имя пользователя '$USER_NAME'." >&2
        exit 2
    fi

    if [ "$DO_CREATE_USER" = "1" ] && [ -n "$USER_NAME" ] && [ -z "$USER_NOPASSWD" ]; then
        if prompt_yes_no "Разрешить sudo без пароля для $USER_NAME?" "no"; then USER_NOPASSWD=1; else USER_NOPASSWD=0; fi
    fi

    if [ -z "$SSH_KEY_ACTION" ]; then
        if [ "$NON_INTERACTIVE" -eq 1 ]; then
            SSH_KEY_ACTION="skip"
        else
            local target_hint="${USER_NAME:-root}"
            if prompt_yes_no "Настроить/добавить SSH-ключ для $target_hint?" "yes"; then
                SSH_KEY_ACTION="prompt"
            else
                SSH_KEY_ACTION="skip"
            fi
        fi
    fi

    if [ -z "$CHANGE_SSH_PORT" ]; then
        if [ "$NON_INTERACTIVE" -eq 1 ]; then
            CHANGE_SSH_PORT=0
        elif prompt_yes_no "Изменить порт SSH (текущий: $EFFECTIVE_SSH_PORT)?" "no"; then
            CHANGE_SSH_PORT=1
            while true; do
                local p=""
                read -rp "Новый порт SSH ($MIN_SSH_PORT-$MAX_SSH_PORT, Enter — оставить $EFFECTIVE_SSH_PORT): " p || break
                if [ -z "$p" ]; then
                    SSH_PORT="$EFFECTIVE_SSH_PORT"
                    CHANGE_SSH_PORT=0
                    break
                fi
                if validate_port "$p"; then
                    SSH_PORT="$p"
                    break
                fi
                echo "Недопустимый порт (допустимо $MIN_SSH_PORT-$MAX_SSH_PORT)."
            done
        else
            CHANGE_SSH_PORT=0
            SSH_PORT="$EFFECTIVE_SSH_PORT"
        fi
    fi

    if [ -z "$DISABLE_PASSWORD_AUTH" ]; then
        if [ "$NON_INTERACTIVE" -eq 1 ]; then
            DISABLE_PASSWORD_AUTH=0
        elif prompt_yes_no "Отключить вход по паролю SSH (только если есть валидный ключ)?" "no"; then
            DISABLE_PASSWORD_AUTH=1
        else
            DISABLE_PASSWORD_AUTH=0
        fi
    fi

    if [ "$DO_UFW" = "1" ] && [ -z "$BLOCK_PING" ]; then
        if prompt_yes_no "Блокировать входящие ICMP (Ping) запросы в UFW?" "no"; then BLOCK_PING=1; else BLOCK_PING=0; fi
    fi

    if [ -z "$DO_ZAPRET" ]; then
        if prompt_yes_no "Установить Server-Side Zapret nfqws (DPI Desync)?" "no"; then DO_ZAPRET=1; else DO_ZAPRET=0; fi
    fi

    if [ -z "$DO_3XUI" ]; then
        if prompt_yes_no "Установить 3x-ui?" "no"; then
            DO_3XUI=1
        else
            DO_3XUI=0
        fi
    fi

    if [ "$DO_3XUI" = "1" ] && [ -z "$XUI_VERSION" ] && [ "$NON_INTERACTIVE" -eq 0 ]; then
        echo "-------------------------------------"
        echo "ВЫБОР ВЕРСИИ 3X-UI"
        echo "1) Последняя стабильная версия (Latest)"
        echo "2) Указать конкретную версию вручную (например, v2.9.4)"
        local v_choice=1
        read -rp "Ваш выбор (1-2): " v_choice || v_choice=1
        if [ "$v_choice" = "2" ]; then
            while true; do
                local tag=""
                read -rp "Введите тег версии (например, v2.9.4): " tag || break
                if [[ "$tag" =~ ^v[0-9]+\.[0-9]+ ]]; then
                    XUI_VERSION="$tag"
                    break
                fi
                echo "Неверный формат. Ожидается формат вида v2.9.4."
            done
        fi
    fi

    save_state || true
}

#####################################
# ИСПОЛНЕНИЕ ШАГОВ
#####################################

run_step_packages() {
    if is_step_done "packages"; then
        echo "[skip] Базовые пакеты уже установлены (checkpoint)."
        return 0
    fi
    step_start "packages"
    echo "Обновление локальной базы пакетов..."
    apt_retry update -y || echo "Предупреждение: не удалось обновить кэш пакетов, пробуем продолжить..."
    if ! apt_retry install -y sudo curl software-properties-common; then
        echo "Предупреждение: не все базовые пакеты установились." >&2
    fi
    if [[ "$OS_ID" == "ubuntu" ]] || [[ "$OS_LIKE" == *"ubuntu"* ]]; then
        add-apt-repository -y universe || true
    fi
    mark_step_done "packages"
}

run_step_upgrade() {
    [ "$DO_UPGRADE" = "1" ] || { RES_UPGRADE="пропущено"; return 0; }
    if is_step_done "upgrade"; then RES_UPGRADE="выполнено (checkpoint)"; return 0; fi
    step_start "upgrade"
    export APT_LISTCHANGES_FRONTEND=none
    apt_retry update -y || echo "Предупреждение: не удалось обновить индексы пакетов."
    if apt_retry upgrade -y -o Dpkg::Options::="--force-confdef" -o Dpkg::Options::="--force-confold"; then
        apt-get autoremove -y || true
        apt-get autoclean -y || true
        RES_UPGRADE="выполнено"
        mark_step_done "upgrade"
    else
        echo "Ошибка: apt-get upgrade завершился с ошибкой." >&2
        RES_UPGRADE="ОШИБКА"
        mark_step_failed "upgrade"
    fi
}

run_step_cloud_init() {
    [ "$DO_UNLOCK_CLOUD_INIT" = "1" ] || { RES_CLOUD_INIT="не запрашивалось"; return 0; }
    if is_step_done "cloud_init"; then RES_CLOUD_INIT="выполнено (checkpoint)"; return 0; fi
    step_start "cloud_init"
    unlock_cloud_init_root
    RES_CLOUD_INIT="выполнено"
    mark_step_done "cloud_init"
}

run_step_optimize() {
    [ "$DO_OPTIMIZE" = "1" ] || { RES_OPTIMIZE="пропущено"; return 0; }
    if is_step_done "optimize"; then RES_OPTIMIZE="выполнено (checkpoint)"; return 0; fi
    step_start "optimize"
    if run_full_vps_optimization; then
        RES_OPTIMIZE="выполнено"
        mark_step_done "optimize"
    else
        RES_OPTIMIZE="ОШИБКА"
        mark_step_failed "optimize"
    fi
}

run_step_proxy_tuning() {
    [ "$DO_PROXY_TUNING" = "1" ] || { RES_PROXY_TUNING="пропущено"; return 0; }
    if is_step_done "proxy_tuning"; then RES_PROXY_TUNING="применено (checkpoint)"; return 0; fi
    step_start "proxy_tuning"
    modprobe nf_conntrack 2>/dev/null || true
    if [ -d /etc/modules-load.d ]; then
        echo "nf_conntrack" > /etc/modules-load.d/99-proxy-conntrack.conf 2>/dev/null || true
    fi
    mkdir -p /etc/sysctl.d/
    cat << 'EOF' > /etc/sysctl.d/99-proxy-tuning.conf
net.core.somaxconn = 16384
net.ipv4.tcp_max_syn_backlog = 8192
net.core.netdev_max_backlog = 10000
net.ipv4.tcp_slow_start_after_idle = 0
net.core.rmem_default = 1048576
net.core.wmem_default = 1048576
net.core.rmem_max = 16777216
net.core.wmem_max = 16777216
net.netfilter.nf_conntrack_max = 262144
net.netfilter.nf_conntrack_tcp_timeout_established = 1800
net.netfilter.nf_conntrack_tcp_timeout_close_wait = 30
net.netfilter.nf_conntrack_tcp_timeout_fin_wait = 30
net.netfilter.nf_conntrack_tcp_timeout_time_wait = 30
EOF
    if sysctl --system >/dev/null 2>&1; then
        RES_PROXY_TUNING="применено"
    else
        RES_PROXY_TUNING="записано (частично применено — LXC/OpenVZ?)"
    fi
    mark_step_done "proxy_tuning"
}

run_step_utils() {
    [ "$DO_UTILS" = "1" ] || { RES_UTILS="пропущено"; return 0; }
    if is_step_done "utils"; then RES_UTILS="установлено (checkpoint)"; return 0; fi
    step_start "utils"
    if apt_retry install -y curl build-essential htop iperf3 iftop net-tools tcpdump dnsutils mtr-tiny jq tmux ncdu vnstat openssh-client; then
        apt-get install -y btop 2>/dev/null || echo "Примечание: btop недоступен в репозитории."
        RES_UTILS="установлено"
        mark_step_done "utils"
    else
        RES_UTILS="ОШИБКА"
        mark_step_failed "utils"
    fi
}

run_step_bbr_ipv6() {
    [ "$DO_BBR_IPV6" = "1" ] || { RES_BBR="не изменялось"; RES_IPV6="не изменялось"; return 0; }
    if is_step_done "bbr_ipv6"; then
        RES_BBR=$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null || echo "неизвестно")
        RES_IPV6=$( [ "$(sysctl -n net.ipv6.conf.all.disable_ipv6 2>/dev/null || echo 0)" = "1" ] && echo "отключён" || echo "включён/неизменён" )
        return 0
    fi
    step_start "bbr_ipv6"
    local sysctl_conf="/etc/sysctl.d/99-vps-hardening.conf"
    mkdir -p /etc/sysctl.d/
    cat > "$sysctl_conf" <<'EOF'
# TCP BBR Congestion Control
net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = bbr

# Disable IPv6
net.ipv6.conf.all.disable_ipv6 = 1
net.ipv6.conf.default.disable_ipv6 = 1
net.ipv6.conf.lo.disable_ipv6 = 1
EOF
    sysctl --system >/dev/null 2>&1 || echo "Предупреждение: не все параметры sysctl применились (нормально для LXC/OpenVZ)."

    local cur_cc cur_v6
    cur_cc=$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null || echo "unknown")
    cur_v6=$(sysctl -n net.ipv6.conf.all.disable_ipv6 2>/dev/null || echo "0")
    RES_BBR="$cur_cc"
    if [ "$cur_v6" = "1" ]; then
        RES_IPV6="отключён (sysctl)"
    else
        RES_IPV6="не применилось (остаётся активен)"
    fi

    if [ -f /etc/default/grub ] && ! grep -q "ipv6.disable=1" /etc/default/grub; then
        cp -p /etc/default/grub /etc/default/grub.bak
        sed -i 's/GRUB_CMDLINE_LINUX_DEFAULT="/GRUB_CMDLINE_LINUX_DEFAULT="ipv6.disable=1 /' /etc/default/grub
        sed -i "s/GRUB_CMDLINE_LINUX_DEFAULT='/GRUB_CMDLINE_LINUX_DEFAULT='ipv6.disable=1 /" /etc/default/grub
        sed -i 's/GRUB_CMDLINE_LINUX="/GRUB_CMDLINE_LINUX="ipv6.disable=1 /' /etc/default/grub
        sed -i "s/GRUB_CMDLINE_LINUX='/GRUB_CMDLINE_LINUX='ipv6.disable=1 /" /etc/default/grub

        local grub_ok=1
        if command -v update-grub >/dev/null 2>&1; then
            update-grub || grub_ok=0
        elif command -v grub-mkconfig >/dev/null 2>&1; then
            grub-mkconfig -o /boot/grub/grub.cfg || grub_ok=0
        fi
        if [ "$grub_ok" -eq 0 ]; then
            echo "Критическая ошибка: обновление GRUB не удалось! Откат /etc/default/grub." >&2
            mv -f /etc/default/grub.bak /etc/default/grub
        else
            RES_IPV6="${RES_IPV6} + GRUB"
        fi
    fi

    if command -v crontab >/dev/null 2>&1; then
        local cron_job="@reboot sleep 10 && sysctl --system"
        if ! crontab -l 2>/dev/null | grep -Fq "$cron_job"; then
            (crontab -l 2>/dev/null || true; echo "$cron_job") | crontab - || echo "Предупреждение: не удалось обновить crontab."
        fi
    fi
    mark_step_done "bbr_ipv6"
}

run_step_root_pw() {
    [ "$DO_ROOT_PW" = "1" ] || { RES_ROOT_PW="пропущено"; return 0; }
    if [ "$NON_INTERACTIVE" -eq 1 ]; then RES_ROOT_PW="пропущено (non-interactive)"; return 0; fi
    if is_step_done "root_pw"; then RES_ROOT_PW="изменён (checkpoint)"; return 0; fi
    step_start "root_pw"
    while true; do
        local rp="" rp2=""
        if ! read -rsp "Новый пароль root (Enter — пропустить): " rp; then
            echo ""; RES_ROOT_PW="пропущено"; break
        fi
        echo
        if [ -z "$rp" ]; then RES_ROOT_PW="пропущено"; break; fi
        if ! read -rsp "Повтор: " rp2; then
            echo ""; RES_ROOT_PW="пропущено"; break
        fi
        echo
        [[ "$rp" == "$rp2" ]] || { echo "Пароли не совпадают."; continue; }
        validate_password "$rp" || { echo "Слабый пароль (нужно >=12 символов, A-Z, a-z, 0-9, спецсимвол)."; continue; }
        if printf 'root:%s\n' "$rp" | chpasswd; then
            RES_ROOT_PW="изменён"
        else
            RES_ROOT_PW="ОШИБКА"
            mark_step_failed "root_pw"
            return 1
        fi
        break
    done
    mark_step_done "root_pw"
}

run_step_user() {
    [ "$DO_CREATE_USER" = "1" ] && [ -n "$USER_NAME" ] || { RES_USER="пропущено"; return 0; }
    if is_step_done "user"; then
        CREATED_USER="$USER_NAME"
        RES_USER="$USER_NAME (checkpoint)"
        return 0
    fi
    step_start "user"
    if id "$USER_NAME" &>/dev/null; then
        echo "Пользователь $USER_NAME уже существует."
        CREATED_USER="$USER_NAME"
        RES_USER="$USER_NAME (существовал)"
    else
        if ! adduser --disabled-password --gecos "" "$USER_NAME"; then
            echo "Ошибка: не удалось создать пользователя '$USER_NAME'." >&2
            RES_USER="ОШИБКА"
            mark_step_failed "user"
            return 1
        fi
        if [ "$NON_INTERACTIVE" -eq 0 ]; then
            while true; do
                local up="" up2=""
                if ! read -rsp "Пароль для $USER_NAME (Enter — оставить заблокированным для входа по ключу): " up; then
                    echo ""; break
                fi
                echo
                if [ -z "$up" ]; then break; fi
                if ! read -rsp "Повтор: " up2; then
                    echo ""; break
                fi
                echo
                [[ "$up" == "$up2" ]] || { echo "Пароли не совпадают."; continue; }
                validate_password "$up" || { echo "Слабый пароль (>=12 символов, A-Z, a-z, 0-9, спецсимвол)."; continue; }
                if ! printf '%s:%s\n' "$USER_NAME" "$up" | chpasswd; then
                    echo "Ошибка установки пароля для $USER_NAME." >&2
                    RES_USER="ОШИБКА"
                    mark_step_failed "user"
                    return 1
                fi
                break
            done
        fi
        usermod -aG sudo "$USER_NAME"
        CREATED_USER="$USER_NAME"
        RES_USER="$USER_NAME (создан, sudo)"
    fi

    if [ "$USER_NOPASSWD" = "1" ] && [ -n "$CREATED_USER" ]; then
        printf '%s ALL=(ALL) NOPASSWD:ALL\n' "$CREATED_USER" > "/etc/sudoers.d/$CREATED_USER"
        if ! safe_sudoers "$CREATED_USER"; then
            RES_USER="ОШИБКА (sudoers)"
            mark_step_failed "user"
            return 1
        fi
        RES_USER="$RES_USER [NOPASSWD]"
    fi
    mark_step_done "user"
}

run_step_ssh_keys() {
    step_start "ssh_keys"
    local target_user="${CREATED_USER:-root}"
    local target_home
    target_home=$( (getent passwd "$target_user" 2>/dev/null || true) | cut -d: -f6 )
    [ -z "$target_home" ] && target_home="/root"
    local auth_file="$target_home/.ssh/authorized_keys"

    if has_valid_authorized_key "$auth_file"; then
        KEYS_INSTALLED="true"
        RES_SSH_KEYS="установлены для $target_user (найден существующий)"
    fi

    if [ "$SSH_KEY_ACTION" != "skip" ] && ! is_step_done "ssh_keys"; then
        if setup_ssh_keys "$target_user"; then
            if has_valid_authorized_key "$auth_file"; then
                KEYS_INSTALLED="true"
                RES_SSH_KEYS="установлены и проверены для $target_user"
            else
                echo "Ошибка: после настройки в $auth_file не найден валидный ключ!" >&2
                RES_SSH_KEYS="ОШИБКА"
                mark_step_failed "ssh_keys"
                return 1
            fi
        elif [ "$SSH_KEY_ACTION" = "paste" ] && [ "$NON_INTERACTIVE" -eq 1 ]; then
            RES_SSH_KEYS="ОШИБКА (невалидный ключ)"
            mark_step_failed "ssh_keys"
            return 1
        fi
    fi
    mark_step_done "ssh_keys"
}

run_step_ssh_hardening() {
    if is_step_done "ssh_hardening"; then
        EFFECTIVE_SSH_PORT="$(detect_current_ssh_port)"
        RES_SSH_PORT="$EFFECTIVE_SSH_PORT (checkpoint)"
        return 0
    fi
    step_start "ssh_hardening"

    local old_port="$EFFECTIVE_SSH_PORT"
    local desired_port="${SSH_PORT:-$old_port}"
    SSH_SERVICE="$(get_ssh_service_name)"

    local socket_was_active=0 socket_was_enabled=0
    if command -v systemctl >/dev/null 2>&1; then
        systemctl is-active --quiet ssh.socket 2>/dev/null && socket_was_active=1
        systemctl is-enabled --quiet ssh.socket 2>/dev/null && socket_was_enabled=1
    fi

    local ssh_dropin="/etc/ssh/sshd_config.d/00-00-hardening.conf"
    local dropin_backup=""
    if [ -f "$ssh_dropin" ]; then
        dropin_backup=$(mktemp "${TMPDIR:-/tmp}/sshd_dropin.bak.XXXXXX")
        register_temp_file "$dropin_backup"
        cp -p "$ssh_dropin" "$dropin_backup"
    fi

    # Переключаем с socket activation только если необходимо
    if [ "$socket_was_active" -eq 1 ] || [ "$socket_was_enabled" -eq 1 ]; then
        systemctl stop ssh.socket 2>/dev/null || true
        systemctl disable ssh.socket 2>/dev/null || true
        svc_enable "$SSH_SERVICE"
    fi

    if [ -f /etc/ssh/sshd_config ] && ! grep -q "^Include /etc/ssh/sshd_config.d/\*\.conf" /etc/ssh/sshd_config; then
        sed -i '1i Include /etc/ssh/sshd_config.d/*.conf' /etc/ssh/sshd_config
    fi

    mkdir -p /etc/ssh/sshd_config.d /run/sshd
    rm -f /etc/ssh/sshd_config.d/99-hardening.conf

    local pass_auth_applied=0
    {
        echo "# Настройки, созданные prepare-server.sh"
        echo "Port $desired_port"
        echo "AddressFamily inet"
        echo "PubkeyAuthentication yes"
        if [ "$DISABLE_PASSWORD_AUTH" = "1" ]; then
            if [ "$KEYS_INSTALLED" = "true" ]; then
                echo "PasswordAuthentication no"
                echo "KbdInteractiveAuthentication no"
                echo "ChallengeResponseAuthentication no"
                echo "UsePAM yes"
                pass_auth_applied=1
            else
                echo "# PasswordAuthentication оставлен включённым: валидные SSH-ключи не найдены!"
            fi
        fi
    } > "$ssh_dropin"

    rollback_ssh() {
        echo "Критическая ошибка SSH! Выполняется полный откат конфигурации..." >&2
        if [ -n "$dropin_backup" ] && [ -f "$dropin_backup" ]; then
            mv -f "$dropin_backup" "$ssh_dropin"
        else
            rm -f "$ssh_dropin"
        fi
        if [ "$socket_was_enabled" -eq 1 ]; then
            systemctl enable ssh.socket 2>/dev/null || true
        fi
        if [ "$socket_was_active" -eq 1 ]; then
            systemctl start ssh.socket 2>/dev/null || true
        fi
        svc_restart "$SSH_SERVICE" || true
        EFFECTIVE_SSH_PORT="$(detect_current_ssh_port)"
        RES_SSH_PORT="$EFFECTIVE_SSH_PORT (ОТКАТ — ошибка применения $desired_port)"
        RES_PASS_AUTH="без изменений (откат)"
        mark_step_failed "ssh_hardening"
    }

    local sshd_bin="/usr/sbin/sshd"
    command -v sshd >/dev/null 2>&1 && sshd_bin="$(command -v sshd)"
    if ! "$sshd_bin" -t; then
        rollback_ssh
        return 1
    fi

    svc_daemon_reload
    if ! svc_restart "$SSH_SERVICE"; then
        rollback_ssh
        return 1
    fi

    EFFECTIVE_SSH_PORT="$(detect_current_ssh_port)"
    RES_SSH_PORT="$EFFECTIVE_SSH_PORT"
    if [ "$pass_auth_applied" -eq 1 ]; then
        RES_PASS_AUTH="отключён"
    elif [ "$DISABLE_PASSWORD_AUTH" = "1" ]; then
        RES_PASS_AUTH="ОСТАВЛЕН ВКЛЮЧЁННЫМ (нет валидного ключа)"
    else
        RES_PASS_AUTH="без изменений"
    fi
    mark_step_done "ssh_hardening"
}

run_step_ufw() {
    [ "$DO_UFW" = "1" ] || { RES_UFW="пропущено"; return 0; }
    if is_step_done "ufw"; then RES_UFW="активен (checkpoint)"; return 0; fi
    step_start "ufw"

    if ! apt_retry install -y ufw; then
        echo "Ошибка: не удалось установить UFW." >&2
        RES_UFW="ОШИБКА"
        mark_step_failed "ufw"
        return 1
    fi

    if grep -q "^IPV6=" /etc/default/ufw 2>/dev/null; then
        sed -i 's/^IPV6=.*/IPV6=no/' /etc/default/ufw
    else
        echo "IPV6=no" >> /etc/default/ufw
    fi

    ufw default deny incoming
    ufw default allow outgoing

    # Всегда разрешаем реально работающий SSH-порт (защита от lockout)
    local actual_ssh_port
    actual_ssh_port="$(detect_current_ssh_port)"
    ufw allow "${actual_ssh_port}/tcp" comment '[vpn-stack] SSH'

    if [ -n "$UFW_PORTS" ]; then
        local spec
        IFS=',' read -r -a _ports_arr <<< "$UFW_PORTS"
        for spec in "${_ports_arr[@]}"; do
            spec="${spec//[[:space:]]/}"
            [ -n "$spec" ] || continue
            if [[ "$spec" =~ ^[0-9]+/(tcp|udp)$ ]]; then
                ufw allow "$spec" comment '[vpn-stack] custom'
            else
                echo "Предупреждение: пропущен некорректный порт UFW '$spec'." >&2
            fi
        done
    fi

    if [ "$BLOCK_PING" = "1" ] && [ -f /etc/ufw/before.rules ]; then
        sed -i 's/-A ufw-before-input -p icmp --icmp-type echo-request -j ACCEPT/-A ufw-before-input -p icmp --icmp-type echo-request -j DROP/g' /etc/ufw/before.rules
        RES_PING="заблокирован"
    fi

    if ufw --force enable; then
        RES_UFW="активен (SSH: ${actual_ssh_port}/tcp)"
        mark_step_done "ufw"
    else
        RES_UFW="ОШИБКА"
        mark_step_failed "ufw"
        return 1
    fi
}

run_step_fail2ban() {
    [ "$DO_FAIL2BAN" = "1" ] || { RES_FAIL2BAN="пропущено"; return 0; }
    if is_step_done "fail2ban"; then RES_FAIL2BAN="активен (checkpoint)"; return 0; fi
    step_start "fail2ban"

    if ! (apt_retry install -y fail2ban python3-systemd 2>/dev/null || apt_retry install -y fail2ban); then
        RES_FAIL2BAN="ОШИБКА (установка)"
        mark_step_failed "fail2ban"
        return 1
    fi

    cat > /etc/fail2ban/jail.local <<EOF
[sshd]
enabled = true
port = $EFFECTIVE_SSH_PORT
maxretry = 5
findtime = 10m
bantime = 1h
backend = systemd
EOF

    svc_enable fail2ban
    if svc_restart fail2ban && svc_is_active fail2ban; then
        RES_FAIL2BAN="активен (порт: $EFFECTIVE_SSH_PORT)"
        mark_step_done "fail2ban"
    else
        RES_FAIL2BAN="ОШИБКА (не запущен)"
        mark_step_failed "fail2ban"
        return 1
    fi
}

run_step_zapret() {
    [ "$DO_ZAPRET" = "1" ] || { RES_ZAPRET="пропущено"; return 0; }
    if is_step_done "zapret"; then RES_ZAPRET="установлен (checkpoint)"; return 0; fi
    step_start "zapret"

    apt_retry install -y libnetfilter-queue1 iptables 2>/dev/null || true
    local cur_arch z_arch="x86_64"
    cur_arch=$(uname -m 2>/dev/null || echo "x86_64")
    case "$cur_arch" in
        x86_64|amd64) z_arch="x86_64" ;;
        aarch64|arm64) z_arch="aarch64" ;;
    esac

    if [ ! -x /usr/local/bin/nfqws ]; then
        local z_tmp
        z_tmp="$(mktemp -d "${TMPDIR:-/tmp}/zapret_staging.XXXXXX")" || { RES_ZAPRET="ОШИБКА (tmp)"; mark_step_failed "zapret"; return 1; }
        register_temp_file "$z_tmp"
        if download_manifest_component "zapret" "$z_tmp/zapret.tar.gz" "all"; then
            if tar -zxf "$z_tmp/zapret.tar.gz" -C "$z_tmp" --strip-components=1 2>/dev/null; then
                local found_bin=""
                if [ -f "$z_tmp/binaries/linux-${z_arch}/nfqws" ] && [ ! -L "$z_tmp/binaries/linux-${z_arch}/nfqws" ]; then
                    found_bin="$z_tmp/binaries/linux-${z_arch}/nfqws"
                elif [ -f "$z_tmp/binaries/${z_arch}/nfqws" ] && [ ! -L "$z_tmp/binaries/${z_arch}/nfqws" ]; then
                    found_bin="$z_tmp/binaries/${z_arch}/nfqws"
                else
                    found_bin="$(find "$z_tmp" -name nfqws -type f 2>/dev/null | grep "${z_arch}" | head -n1 || find "$z_tmp" -name nfqws -type f 2>/dev/null | head -n1 || true)"
                fi
                if [ -n "$found_bin" ] && [ -f "$found_bin" ]; then
                    cp -f -- "$found_bin" /usr/local/bin/nfqws
                    chmod +x /usr/local/bin/nfqws
                fi
            fi
        fi
        rm -rf -- "$z_tmp"
    fi

    if [ ! -x /usr/local/bin/nfqws ]; then
        echo "Ошибка: бинарник /usr/local/bin/nfqws не установлен. Создание systemd unit пропущено." >&2
        RES_ZAPRET="ОШИБКА (nfqws не скачан)"
        mark_step_failed "zapret"
        return 1
    fi

    local qnum="${ZAPRET_QNUM:-200}"
    local desync="${ZAPRET_DESYNC:-split2}"
    local fooling="${ZAPRET_FOOLING:-md5sig,badseq}"
    local iptables_bin
    iptables_bin="$(command -v iptables 2>/dev/null || echo "/usr/sbin/iptables")"

    mkdir -p /etc/systemd/system
    cat << EOF > /etc/systemd/system/zapret-server.service
[Unit]
Description=Server-Side Zapret nfqws DPI Desync Daemon
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
ExecStartPre=-${iptables_bin} -t mangle -D POSTROUTING -p tcp -m connbytes --connbytes 1:6 --connbytes-mode packets --connbytes-dir original -m mark ! --mark 0x40000000/0x40000000 -j NFQUEUE --queue-num ${qnum} --queue-bypass
ExecStartPre=${iptables_bin} -t mangle -I POSTROUTING -p tcp -m connbytes --connbytes 1:6 --connbytes-mode packets --connbytes-dir original -m mark ! --mark 0x40000000/0x40000000 -j NFQUEUE --queue-num ${qnum} --queue-bypass
ExecStart=/usr/local/bin/nfqws --qnum=${qnum} --dpi-desync=${desync} --dpi-desync-fooling=${fooling}
ExecStopPost=-${iptables_bin} -t mangle -D POSTROUTING -p tcp -m connbytes --connbytes 1:6 --connbytes-mode packets --connbytes-dir original -m mark ! --mark 0x40000000/0x40000000 -j NFQUEUE --queue-num ${qnum} --queue-bypass
Restart=always
RestartSec=3s
LimitNOFILE=65535

[Install]
WantedBy=multi-user.target
EOF
    svc_daemon_reload
    svc_enable zapret-server
    if svc_restart zapret-server; then
        RES_ZAPRET="активен (NFQUEUE $qnum, desync: $desync)"
        mark_step_done "zapret"
    else
        RES_ZAPRET="установлен, но служба не запустилась"
        mark_step_failed "zapret"
        return 1
    fi
}

run_step_3xui() {
    [ "$DO_3XUI" = "1" ] || { RES_3XUI="пропущено"; return 0; }
    if is_step_done "3xui"; then RES_3XUI="установлена (checkpoint)"; return 0; fi
    step_start "3xui"

    local installer
    installer=$(mktemp "${TMPDIR:-/tmp}/3x-ui-install.XXXXXX.sh") || { RES_3XUI="ОШИБКА (tmp)"; mark_step_failed "3xui"; return 1; }
    register_temp_file "$installer"

    if ! download_3xui_installer "$installer"; then
        rm -f -- "$installer"
        RES_3XUI="ОШИБКА (скачивание)"
        mark_step_failed "3xui"
        return 1
    fi

    local ok=1
    if [ -n "$XUI_VERSION" ]; then
        bash "$installer" "$XUI_VERSION" || ok=0
    else
        bash "$installer" || ok=0
    fi
    rm -f -- "$installer"

    if [ "$ok" -eq 1 ]; then
        RES_3XUI="установлена (${XUI_VERSION:-latest})"
        mark_step_done "3xui"
    else
        RES_3XUI="ОШИБКА (установка)"
        mark_step_failed "3xui"
        return 1
    fi
}

print_final_summary() {
    echo ""
    echo "==========================================================="
    if [ "$HAS_FAILED_STEPS" -eq 0 ]; then
        echo "✔ НАСТРОЙКА VPS ЗАВЕРШЕНА УСПЕШНО"
    else
        echo "⚠ НАСТРОЙКА VPS ЗАВЕРШЕНА С ОШИБКАМИ"
    fi
    echo "==========================================================="
    echo "  ОС:                   ${NAME:-Linux} ${VERSION_ID:-}"
    echo "  cloud-init root:      $RES_CLOUD_INIT"
    echo "  apt upgrade:          $RES_UPGRADE"
    echo "  Оптимизация VPS:      $RES_OPTIMIZE"
    echo "  Proxy sysctl tuning:  $RES_PROXY_TUNING"
    echo "  Утилиты мониторинга:  $RES_UTILS"
    echo "  TCP BBR:              $RES_BBR"
    echo "  IPv6:                 $RES_IPV6"
    echo "  Пароль root:          $RES_ROOT_PW"
    echo "  Пользователь:         $RES_USER"
    echo "  SSH ключи:            $RES_SSH_KEYS"
    echo "  SSH порт:             $RES_SSH_PORT (Служба: $SSH_SERVICE)"
    echo "  Вход по паролю SSH:   $RES_PASS_AUTH"
    echo "  UFW:                  $RES_UFW"
    echo "  Ping (ICMP):          $RES_PING"
    echo "  Fail2ban:             $RES_FAIL2BAN"
    echo "  Zapret:               $RES_ZAPRET"
    echo "  3x-ui:                $RES_3XUI"
    if [ "$HAS_FAILED_STEPS" -ne 0 ]; then
        echo "  State-файл для --resume: $STATE_FILE"
    fi
    echo "==========================================================="
}

#####################################
# ТОЧКА ВХОДА
#####################################

main() {
    parse_cli_args "$@"

    if [ -f /etc/os-release ]; then
        # shellcheck disable=SC1091
        . /etc/os-release
        OS_ID="${ID:-}"
        OS_LIKE="${ID_LIKE:-}"
    fi

    if [ "$RESET_STATE" -eq 1 ]; then
        clear_state
        echo "Сохранённое состояние сброшено: $STATE_FILE"
    fi

    if [ "$DRY_RUN" -eq 0 ] && [[ ${EUID:-$(id -u)} -ne 0 ]]; then
        echo "Ошибка: Запустите скрипт от пользователя root (sudo) или используйте --dry-run." >&2
        exit 1
    fi

    if [ "$DRY_RUN" -eq 0 ]; then
        acquire_stack_lock "${VPN_STACK_LOCK_TIMEOUT:-10}" "prepare-server" || exit $?
        trap '_prepare_cleanup_trap' EXIT INT TERM
    fi

    # Предложение продолжить с сохранённого state-файла
    if [ -f "$STATE_FILE" ] && [ ! -L "$STATE_FILE" ]; then
        if [ "$RESUME_MODE" -eq 1 ]; then
            load_state && echo "Загружено сохранённое состояние из $STATE_FILE (выполнено: ${COMPLETED_STEPS:-нет})."
        elif [ "$NON_INTERACTIVE" -eq 0 ]; then
            echo "Обнаружен сохранённый state-файл предыдущего запуска: $STATE_FILE"
            if prompt_yes_no "Загрузить сохранённые настройки и продолжить (--resume)?" "yes"; then
                RESUME_MODE=1
                load_state || true
            else
                clear_state
            fi
        fi
    fi

    collect_configuration
    print_execution_plan

    if [ "$DRY_RUN" -eq 1 ]; then
        echo "[dry-run] Изменения не применялись."
        exit 0
    fi

    if [ "$ASSUME_YES" -eq 0 ]; then
        if ! prompt_yes_no "Применить этот план сейчас?" "yes"; then
            echo "Отмена. Ответы сохранены в $STATE_FILE (можно продолжить позже с --resume)."
            exit 0
        fi
    fi

    run_step_cloud_init    || true
    run_step_packages      || true
    run_step_upgrade       || true
    run_step_optimize      || true
    run_step_proxy_tuning  || true
    run_step_utils         || true
    run_step_bbr_ipv6      || true
    run_step_root_pw       || true
    run_step_user          || true
    run_step_ssh_keys      || true
    run_step_ssh_hardening || true
    run_step_ufw           || true
    run_step_fail2ban      || true
    run_step_zapret        || true
    run_step_3xui          || true

    setup_clean_motd || true
    print_final_summary

    if [ "$HAS_FAILED_STEPS" -eq 0 ]; then
        clear_state
        exit 0
    else
        exit 1
    fi
}

if [ "${PREPARE_SERVER_SOURCE_ONLY:-0}" != "1" ]; then
    main "$@"
fi
