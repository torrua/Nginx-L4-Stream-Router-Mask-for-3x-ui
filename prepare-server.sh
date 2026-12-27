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

#!/usr/bin/env bash
# ==============================================================================
# src/common/lock.sh - Inter-Process Mutex for Mutating Operations (T07)
# ==============================================================================
# Ensures single-writer mutual exclusion across install, setup, maintain,
# configure-panel, prepare-server, manage-services, and uninstall.
# Supports re-entrancy for nested invocations (e.g., install calling setup).
# ==============================================================================

VPN_STACK_LOCK_FILE="${VPN_STACK_LOCK_FILE:-/run/lock/vpn-stack.lock}"
VPN_STACK_LOCK_TIMEOUT="${VPN_STACK_LOCK_TIMEOUT:-10}"
VPN_STACK_LOCK_FD=200

_get_vpn_lock_path() {
    if [ -n "${VPN_STACK_LOCK_FILE:-}" ] && [ "${VPN_STACK_LOCK_FILE}" != "/run/lock/vpn-stack.lock" ]; then
        echo "$VPN_STACK_LOCK_FILE"
        return 0
    fi
    if [ "${EUID:-$(id -u)}" -eq 0 ] && [ -d /run/lock ]; then
        echo "/run/lock/vpn-stack.lock"
    elif [ -d "${XDG_RUNTIME_DIR:-}" ]; then
        echo "${XDG_RUNTIME_DIR}/vpn-stack.lock"
    elif [ -d /var/run ]; then
        echo "/var/run/vpn-stack.lock"
    else
        echo "/tmp/.vpn-stack-${EUID:-0}.lock"
    fi
}

_is_lock_ancestor() {
    local target="$1"
    [ -n "$target" ] || return 1
    [ "$target" = "$$" ] && return 0
    [ "$target" = "${PPID:-}" ] && return 0
    local cur_p="${PPID:-}"
    local count=0
    while [ -n "$cur_p" ] && [ "$cur_p" -gt 1 ] && [ "$count" -lt 10 ]; do
        [ "$cur_p" = "$target" ] && return 0
        if [ -f "/proc/$cur_p/stat" ]; then
            cur_p=$(awk '{print $4}' "/proc/$cur_p/stat" 2>/dev/null || echo "")
        elif command -v ps >/dev/null 2>&1; then
            cur_p=$(ps -o ppid= -p "$cur_p" 2>/dev/null | tr -d ' ' || echo "")
        else
            break
        fi
        count=$((count + 1))
    done
    return 1
}

_on_stack_lock_exit() {
    local exit_code=$?
    release_stack_lock
    if [ -n "${_PREV_LOCK_EXIT_TRAP:-}" ] && [ "${_PREV_LOCK_EXIT_TRAP}" != "release_stack_lock" ] && [ "${_PREV_LOCK_EXIT_TRAP}" != "_on_stack_lock_exit" ]; then
        eval "$_PREV_LOCK_EXIT_TRAP"
    fi
    exit "$exit_code"
}

_setup_lock_traps() {
    _PREV_LOCK_EXIT_TRAP=$(trap -p EXIT 2>/dev/null | sed -E "s/^trap -- ['\"]?(.*)['\"]? EXIT\$/\\1/" || true)
    trap '_on_stack_lock_exit' EXIT INT TERM
}

acquire_stack_lock() {
    local timeout="${1:-$VPN_STACK_LOCK_TIMEOUT}"
    local op_name="${2:-${0##*/}}"

    # 1. Re-entrancy check: if lock is already held by current process or ancestor in this session
    if [ -n "${VPN_STACK_LOCK_HELD_BY:-}" ]; then
        if [ "$VPN_STACK_LOCK_HELD_BY" = "$$" ] || _is_lock_ancestor "$VPN_STACK_LOCK_HELD_BY"; then
            # Nested call within same operation hierarchy
            return 0
        fi
    fi

    local lock_path
    lock_path="$(_get_vpn_lock_path)"
    local lock_dir="${lock_path%/*}"
    [ -d "$lock_dir" ] || mkdir -p "$lock_dir" 2>/dev/null || true

    # Security check: lock file must NOT be a symlink or owned by another user (T07.C07)
    if [ -L "$lock_path" ]; then
        echo "[ERROR] Lock file $lock_path is a symbolic link! Aborting to prevent symlink attacks." >&2
        return 75
    fi
    if [ -e "$lock_path" ] && [ ! -f "$lock_path" ]; then
        echo "[ERROR] Lock file $lock_path is not a regular file! Aborting." >&2
        return 75
    fi
    if [ "${EUID:-$(id -u)}" -eq 0 ] && [ -f "$lock_path" ] && command -v stat >/dev/null 2>&1; then
        local _lk_owner _lk_perms
        _lk_owner=$(stat -c "%u" "$lock_path" 2>/dev/null || echo "")
        _lk_perms=$(stat -c "%a" "$lock_path" 2>/dev/null || echo "")
        if [ -n "$_lk_owner" ] && [ "$_lk_owner" != "0" ]; then
            echo "[ERROR] Lock file $lock_path is not owned by root (uid $_lk_owner)! Aborting." >&2
            return 75
        fi
        if [[ "$_lk_perms" =~ [2367]$ ]] || [[ "$_lk_perms" =~ [2367][0-7]$ ]]; then
            echo "[ERROR] Lock file $lock_path is group/world-writable (mode $_lk_perms)! Aborting." >&2
            return 75
        fi
    fi

    local start_time
    start_time=$(date +%s 2>/dev/null || echo 0)

    while true; do
        if command -v flock >/dev/null 2>&1; then
            # flock-based locking
            eval "exec ${VPN_STACK_LOCK_FD}>\"\$lock_path\"" 2>/dev/null || {
                echo "[ERROR] Unable to open lock file $lock_path" >&2
                return 75
            }
            if flock -n "$VPN_STACK_LOCK_FD" 2>/dev/null; then
                echo "$$" > "$lock_path" 2>/dev/null || true
                export VPN_STACK_LOCK_HELD_BY="$$"
                export VPN_STACK_LOCK_ACTIVE_PATH="$lock_path"
                _setup_lock_traps
                return 0
            fi
        else
            # Directory-based atomic mutex fallback for platforms without flock
            local lock_d="${lock_path}.d"
            if mkdir "$lock_d" 2>/dev/null; then
                echo "$$" > "$lock_path" 2>/dev/null || true
                export VPN_STACK_LOCK_HELD_BY="$$"
                export VPN_STACK_LOCK_ACTIVE_PATH="$lock_path"
                _setup_lock_traps
                return 0
            fi
        fi

        # Check existing holder PID
        local holder_pid=""
        if [ -s "$lock_path" ]; then
            holder_pid=$(head -n 1 "$lock_path" 2>/dev/null | tr -cd '0-9')
        fi

        # Check if holder PID is dead (stale lock recovery)
        if [ -n "$holder_pid" ] && ! kill -0 "$holder_pid" 2>/dev/null; then
            if command -v flock >/dev/null 2>&1; then
                if flock -n "$VPN_STACK_LOCK_FD" 2>/dev/null; then
                    echo "$$" > "$lock_path" 2>/dev/null || true
                    export VPN_STACK_LOCK_HELD_BY="$$"
                    export VPN_STACK_LOCK_ACTIVE_PATH="$lock_path"
                    _setup_lock_traps
                    return 0
                fi
            else
                rm -rf "${lock_path}.d" 2>/dev/null || true
                if mkdir "${lock_path}.d" 2>/dev/null; then
                    echo "$$" > "$lock_path" 2>/dev/null || true
                    export VPN_STACK_LOCK_HELD_BY="$$"
                    export VPN_STACK_LOCK_ACTIVE_PATH="$lock_path"
                    _setup_lock_traps
                    return 0
                fi
            fi
        fi

        local now
        now=$(date +%s 2>/dev/null || echo 0)
        local elapsed=$((now - start_time))
        if [ "$elapsed" -ge "$timeout" ]; then
            echo "[ERROR] Operation '$op_name' blocked by active operation (PID: ${holder_pid:-unknown})." >&2
            echo "[ERROR] Timed out after ${timeout}s waiting for lock: $lock_path" >&2
            return 75
        fi

        sleep 0.5 2>/dev/null || sleep 1
    done
}

release_stack_lock() {
    if [ -n "${VPN_STACK_LOCK_HELD_BY:-}" ] && [ "$VPN_STACK_LOCK_HELD_BY" = "$$" ]; then
        local lock_path="${VPN_STACK_LOCK_ACTIVE_PATH:-$(_get_vpn_lock_path)}"
        if [ -f "$lock_path" ]; then
            rm -f "$lock_path" 2>/dev/null || true
        fi
        if [ -d "${lock_path}.d" ]; then
            rmdir "${lock_path}.d" 2>/dev/null || rm -rf "${lock_path}.d" 2>/dev/null || true
        fi
        if command -v flock >/dev/null 2>&1; then
            eval "exec ${VPN_STACK_LOCK_FD}>&-" 2>/dev/null || true
        fi
        unset VPN_STACK_LOCK_HELD_BY
        unset VPN_STACK_LOCK_ACTIVE_PATH
    fi
}
#!/usr/bin/env bash
# ==============================================================================
# src/common/download.sh - Verifiable Component Downloader (T04, T05)
# ==============================================================================
# Enforces timeouts, retry limits, temporary staging, and cryptographic SHA256
# verification against components-manifest.json before any binary is installed.
# ==============================================================================

DOWNLOAD_TIMEOUT="${DOWNLOAD_TIMEOUT:-15}"
DOWNLOAD_MAX_RETRIES="${DOWNLOAD_MAX_RETRIES:-3}"
if [ -z "${MANIFEST_FILE:-}" ]; then
    if [ -n "${ROOT_DIR:-}" ] && [[ "$ROOT_DIR" == /* ]]; then
        MANIFEST_FILE="${ROOT_DIR}/components-manifest.json"
    elif [ "${EUID:-$(id -u)}" -ne 0 ]; then
        MANIFEST_FILE="./components-manifest.json"
    else
        MANIFEST_FILE=""
    fi
fi

verify_file_sha256() {
    local file="$1"
    local expected_hash="$2"

    [ -f "$file" ] || return 1
    [ -n "$expected_hash" ] || return 1

    local actual_hash=""
    if command -v sha256sum >/dev/null 2>&1; then
        actual_hash=$(sha256sum "$file" | awk '{print $1}')
    elif command -v shasum >/dev/null 2>&1; then
        actual_hash=$(shasum -a 256 "$file" | awk '{print $1}')
    elif command -v openssl >/dev/null 2>&1; then
        actual_hash=$(openssl dgst -sha256 "$file" | awk '{print $NF}')
    else
        actual_hash=$(python3 -c "import hashlib, sys; print(hashlib.sha256(open(sys.argv[1], 'rb').read()).hexdigest())" "$file" 2>/dev/null || echo "")
    fi

    [ -n "$actual_hash" ] && [ "${actual_hash,,}" = "${expected_hash,,}" ]
}

download_verified_file() {
    local url="$1"
    local dest_file="$2"
    local expected_hash="${3:-}"
    local max_size_bytes="${4:-104857600}" # Default 100MB limit

    local staging_tmp
    staging_tmp=$(mktemp "/tmp/dl-staging.XXXXXX" 2>/dev/null || mktemp "${TMPDIR:-/tmp}/dl-staging.XXXXXX") || return 1

    local urls=("$url")
    if [[ "$url" =~ ^https://github\.com/ ]]; then
        urls+=("https://ghfast.top/$url")
    fi

    local success=0
    for candidate_url in "${urls[@]}"; do
        local attempt=1
        while [ "$attempt" -le "$DOWNLOAD_MAX_RETRIES" ]; do
            if curl -fsSL --connect-timeout "$DOWNLOAD_TIMEOUT" --max-time 120 "$candidate_url" -o "$staging_tmp" 2>/dev/null; then
                # Size limit validation (T05.C04)
                local file_size=0
                file_size=$(wc -c < "$staging_tmp" 2>/dev/null || stat -c%s "$staging_tmp" 2>/dev/null || echo 0)
                if [ "$file_size" -gt "$max_size_bytes" ] || [ "$file_size" -eq 0 ]; then
                    rm -f "$staging_tmp"
                    return 2
                fi

                # Checksum validation (T05.C02, T05.C03)
                if [ -n "$expected_hash" ]; then
                    if ! verify_file_sha256 "$staging_tmp" "$expected_hash"; then
                        rm -f "$staging_tmp"
                        return 3
                    fi
                fi

                success=1
                break 2
            fi
            attempt=$((attempt + 1))
            sleep 1
        done
    done

    if [ "$success" -eq 1 ]; then
        mkdir -p "$(dirname "$dest_file")" 2>/dev/null || true
        mv -f "$staging_tmp" "$dest_file"
        return 0
    else
        rm -f "$staging_tmp" 2>/dev/null || true
        return 1
    fi
}

get_manifest_python() {
    if [ -n "${PYTHON_CMD:-}" ] && "$PYTHON_CMD" -c "import json, sys" 2>/dev/null; then
        echo "$PYTHON_CMD"
        return 0
    fi
    if python3 -c "import json, sys" 2>/dev/null; then
        echo "python3"
        return 0
    fi
    if python -c "import json, sys" 2>/dev/null; then
        echo "python"
        return 0
    fi
    return 1
}

get_manifest_component_data() {
    local comp_name="$1"
    local arch="${2:-x86_64}"
    local py_cmd
    py_cmd=$(get_manifest_python || echo "")

    [ -n "$py_cmd" ] || return 1

    "$py_cmd" -c "
import json, sys, os

FALLBACK = {
    'shadow-tls': {
        'x86_64': ('https://github.com/ihciah/shadow-tls/releases/download/v0.2.25/shadow-tls-x86_64-unknown-linux-musl', 'a173f5f2d57f45211b68e10ceeddc15b1791077b914fa89747bc705fddc71532', 15728640, '0.2.25'),
        'aarch64': ('https://github.com/ihciah/shadow-tls/releases/download/v0.2.25/shadow-tls-aarch64-unknown-linux-musl', '3295476b37f549a68906519d3eaecb74bf3b6eaf9094cebb16ee84f0151373c6', 15728640, '0.2.25')
    },
    'wstunnel': {
        'x86_64': ('https://github.com/erebe/wstunnel/releases/download/v11.1.0/wstunnel_11.1.0_linux_amd64.tar.gz', '512edf4e7bb64fc133522220123514868fae75b5bae4124b53e396787276aa23', 26214400, '11.1.0'),
        'aarch64': ('https://github.com/erebe/wstunnel/releases/download/v11.1.0/wstunnel_11.1.0_linux_arm64.tar.gz', '148895f957a68be39e2b65d28c5f2065b9c58c4a0cfd48c560b2b3267f398464', 26214400, '11.1.0')
    },
    'sing-box': {
        'x86_64': ('https://github.com/SagerNet/sing-box/releases/download/v1.14.11/sing-box-1.14.11-linux-amd64.tar.gz', '4ee312005becc6cdb9315508f42238d2908eac62cde895d2000aa278ec7feeec', 52428800, '1.14.11'),
        'aarch64': ('https://github.com/SagerNet/sing-box/releases/download/v1.14.11/sing-box-1.14.11-linux-arm64.tar.gz', 'ec4d676f4f92b6f75065eb9b8e5ea9a3f4181d0624ba1517b5bebd4409bf4182', 52428800, '1.14.11')
    },
    'zapret': {
        'all': ('https://github.com/bol-van/zapret/releases/download/v72.13/zapret-v72.13.tar.gz', '25c74e6c5f48963fa244c2955e76694a07c39447245a0457e2efdc74b3317e68', 20971520, '72.13')
    },
    'AdGuardHome': {
        'x86_64': ('https://github.com/AdguardTeam/AdGuardHome/releases/download/v1.0.3/AdGuardHome_linux_amd64.tar.gz', 'a0c599480f511178abec1fe1c05a7a7656a9772611618f1968243bd62ccabd2e', 41943040, '1.0.3'),
        'aarch64': ('https://github.com/AdguardTeam/AdGuardHome/releases/download/v1.0.3/AdGuardHome_linux_arm64.tar.gz', '87ccc0d235f4d6b1746ca173d4df9e6badda0a03ff91c499c4bf6d2df78cee45', 41943040, '1.0.3')
    },
    'acme.sh': {
        'all': ('https://github.com/acmesh-official/acme.sh/archive/refs/tags/3.1.8.tar.gz', '86aaff8ad8b4fd1c93a3fd376d2f7a90640d904fd84ccb28fdb60bdd72a1a3a7', 2097152, '3.1.8')
    },
    'sing-box-masque': {
        'x86_64': ('https://github.com/SagerNet/sing-box/releases/download/v1.15.0-alpha.13/sing-box-1.15.0-alpha.13-linux-amd64.tar.gz', 'bfc39f643a5ecc1b702c5723ff662e61dde813f12b3af0d0cfce4f629ff74047', 52428800, '1.15.0-alpha.13'),
        'aarch64': ('https://github.com/SagerNet/sing-box/releases/download/v1.15.0-alpha.13/sing-box-1.15.0-alpha.13-linux-arm64.tar.gz', '6347b1405ec7e1b02fbed77f3b9ae12ba494cc3eb9f47c4adb6877c807a64bf5', 52428800, '1.15.0-alpha.13')
    },
    'sing-box-masque-musl': {
        'x86_64': ('https://github.com/SagerNet/sing-box/releases/download/v1.15.0-alpha.13/sing-box-1.15.0-alpha.13-linux-amd64-musl.tar.gz', '39c0409c4a727309a3d2c4116ca131baa75e1950ab9a095b2cdd0d2074c25219', 52428800, '1.15.0-alpha.13'),
        'aarch64': ('https://github.com/SagerNet/sing-box/releases/download/v1.15.0-alpha.13/sing-box-1.15.0-alpha.13-linux-arm64-musl.tar.gz', '38508bd270d78bbc1838e459d2f1b3b0cab5d3658592d8f1f4e383c40935d757', 52428800, '1.15.0-alpha.13')
    },
    'caddy-naive': {
        'x86_64': ('https://github.com/torrua/Nginx-L4-Stream-Router-Mask-for-3x-ui/releases/download/v9.7.4/caddy-naive-linux-amd64.tar.gz', '923e3a78c19f769cbeed2ee13bca99800766a9835ed86f06bf3b71be9d5c8f60', 52428800, '9.7.4'),
        'aarch64': ('https://github.com/torrua/Nginx-L4-Stream-Router-Mask-for-3x-ui/releases/download/v9.7.4/caddy-naive-linux-arm64.tar.gz', 'c1c403e3856290e715e55f1a1583ad083c38fa773b107cf8c605413896a031bd', 52428800, '9.7.4')
    },
    'dnstt-server': {
        'x86_64': ('https://github.com/torrua/Nginx-L4-Stream-Router-Mask-for-3x-ui/releases/download/v9.7.4/dnstt-server-linux-amd64.tar.gz', 'd1dc4c646b91a6cd319c9889153b3aca12fb18827c772953224dc4e48589a6c9', 26214400, '9.7.4'),
        'aarch64': ('https://github.com/torrua/Nginx-L4-Stream-Router-Mask-for-3x-ui/releases/download/v9.7.4/dnstt-server-linux-arm64.tar.gz', 'b09cb32361691fef2429a1e68722556a0f53aa1f7a55e94bf1e22baa262060e3', 26214400, '9.7.4')
    },
    'mita': {
        'x86_64': ('https://github.com/enfein/mieru/releases/download/v3.41.0/mita_3.41.0_linux_amd64.tar.gz', 'a6bc657c41135d576bb1d07cdfdcdf806c4185ee0256a0cff12c30adc384b2d5', 26214400, '3.41.0'),
        'aarch64': ('https://github.com/enfein/mieru/releases/download/v3.41.0/mita_3.41.0_linux_arm64.tar.gz', '3bf1de725a6375a39fe63295cbda96a82d34312deb057658012fab1fa2639300', 26214400, '3.41.0')
    }
}

comp_name = sys.argv[1]
arch = sys.argv[2]
arch_aliases = {'amd64': 'x86_64', 'arm64': 'aarch64'}
arch = arch_aliases.get(arch, arch)
manifest_p = os.environ.get('MANIFEST_FILE', '')

if not manifest_p or not os.path.isfile(manifest_p):
    for candidate in [
        'components-manifest.json',
        os.path.join(os.environ.get('ROOT_DIR', '.'), 'components-manifest.json'),
        '/usr/local/share/vpn-stack/components-manifest.json',
    ]:
        if os.path.isfile(candidate):
            manifest_p = candidate
            break

data = None
if manifest_p and os.path.isfile(manifest_p):
    try:
        with open(manifest_p, 'r', encoding='utf-8') as f:
            data = json.load(f)
    except Exception:
        data = None

if data and 'components' in data and comp_name in data['components']:
    comp = data['components'][comp_name]
    artifacts = comp.get('artifacts', {})
    art = artifacts.get(arch) or artifacts.get('all')
    if art:
        url = art.get('url', '')
        sha256 = art.get('sha256', '')
        max_sz = comp.get('max_size_bytes', 104857600)
        version = comp.get('version', '')
        print(f'{url}|{sha256}|{max_sz}|{version}')
        sys.exit(0)

# Fallback to embedded pinned metadata
if comp_name in FALLBACK:
    comp_map = FALLBACK[comp_name]
    art = comp_map.get(arch) or comp_map.get('all')
    if art:
        url, sha256, max_sz, version = art
        print(f'{url}|{sha256}|{max_sz}|{version}')
        sys.exit(0)

sys.exit(1)
" "$comp_name" "$arch" 2>/dev/null
}

download_manifest_component() {
    local comp_name="$1"
    local dest_file="$2"
    local cur_arch="${3:-}"

    if [ -z "$cur_arch" ]; then
        cur_arch=$(uname -m 2>/dev/null || echo "x86_64")
    fi
    case "$cur_arch" in
        x86_64|amd64) cur_arch="x86_64" ;;
        aarch64|arm64) cur_arch="aarch64" ;;
        all) cur_arch="all" ;;
        *) cur_arch="x86_64" ;;
    esac

    local comp_meta
    comp_meta=$(get_manifest_component_data "$comp_name" "$cur_arch")

    if [ -n "$comp_meta" ]; then
        local url sha256 max_size version
        IFS='|' read -r url sha256 max_size version <<< "$comp_meta"
        if [ -n "$url" ] && [ -n "$sha256" ]; then
            download_verified_file "$url" "$dest_file" "$sha256" "$max_size"
            return $?
        fi
    fi
    return 1
}

#!/usr/bin/env bash
# ==============================================================================
# src/system/service.sh — Unified Service Manager & OS Abstraction Layer
# ==============================================================================
# Transparently abstracts service management between systemd and OpenRC.
# Ensures 100% native execution on Alpine Linux while preserving full
# backward compatibility with Ubuntu / Debian.
# ==============================================================================

is_openrc() {
    if [ -f /sbin/openrc-run ] || [ -f /etc/init.d/rc ] || [ -f /etc/alpine-release ]; then
        return 0
    fi
    if ! command -v systemctl >/dev/null 2>&1 && command -v rc-service >/dev/null 2>&1; then
        return 0
    fi
    if [ -f /etc/os-release ]; then
        local os_id=""
        os_id=$(. /etc/os-release 2>/dev/null; echo "${ID:-}")
        if [ "$os_id" = "alpine" ] && ! command -v systemctl >/dev/null 2>&1; then
            return 0
        fi
    fi
    return 1
}

is_systemd() {
    command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]
}

svc_daemon_reload() {
    if command -v systemctl >/dev/null 2>&1; then
        systemctl daemon-reload >/dev/null 2>&1 || true
    fi
}

svc_start() {
    local name="$1"
    if is_openrc; then
        rc-service "$name" start
    elif command -v systemctl >/dev/null 2>&1; then
        systemctl start "$name"
    elif [ -x "/etc/init.d/$name" ]; then
        "/etc/init.d/$name" start
    else
        return 1
    fi
}

svc_stop() {
    local name="$1"
    if is_openrc; then
        rc-service "$name" stop
    elif command -v systemctl >/dev/null 2>&1; then
        systemctl stop "$name"
    elif [ -x "/etc/init.d/$name" ]; then
        "/etc/init.d/$name" stop
    else
        return 1
    fi
}

svc_restart() {
    local name="$1"
    if is_openrc; then
        rc-service "$name" restart
    elif command -v systemctl >/dev/null 2>&1; then
        systemctl restart "$name"
    elif [ -x "/etc/init.d/$name" ]; then
        "/etc/init.d/$name" restart
    else
        return 1
    fi
}

svc_reload() {
    local name="$1"
    if is_openrc; then
        rc-service "$name" reload 2>/dev/null || rc-service "$name" restart
    elif command -v systemctl >/dev/null 2>&1; then
        systemctl reload "$name" 2>/dev/null || systemctl restart "$name"
    elif [ -x "/etc/init.d/$name" ]; then
        "/etc/init.d/$name" reload 2>/dev/null || "/etc/init.d/$name" restart
    else
        return 1
    fi
}

svc_enable() {
    local name="$1"
    if is_openrc; then
        rc-update add "$name" default >/dev/null 2>&1 || true
    elif command -v systemctl >/dev/null 2>&1; then
        systemctl enable "$name" >/dev/null 2>&1 || true
    fi
}

svc_disable() {
    local name="$1"
    if is_openrc; then
        rc-update del "$name" default >/dev/null 2>&1 || rc-update del "$name" >/dev/null 2>&1 || true
    elif command -v systemctl >/dev/null 2>&1; then
        systemctl disable "$name" >/dev/null 2>&1 || true
    fi
}

svc_is_active() {
    local name="$1"
    if is_openrc; then
        rc-service "$name" status >/dev/null 2>&1
    elif command -v systemctl >/dev/null 2>&1; then
        systemctl is-active --quiet "$name" 2>/dev/null
    elif [ -x "/etc/init.d/$name" ]; then
        "/etc/init.d/$name" status >/dev/null 2>&1
    else
        return 1
    fi
}

svc_create_daemon() {
    local name="$1"
    local desc="$2"
    local cmd="$3"
    local args="${4:-}"
    local respawn_delay="${5:-3}"
    local pre_start="${6:-}"
    local post_stop="${7:-}"
    local user="${8:-}"
    local group="${9:-}"

    if is_openrc; then
        mkdir -p /etc/init.d /run/openrc 2>/dev/null || true
        touch /run/openrc/softlevel 2>/dev/null || true
        local init_file="/etc/init.d/${name}"

        {
            echo "#!/sbin/openrc-run"
            echo "description=\"${desc}\""
            echo "supervisor=\"supervise-daemon\""
            echo "command=\"${cmd}\""
            [ -n "${args}" ] && echo "command_args=\"${args}\""
            echo "pidfile=\"/run/\${RC_SVCNAME}.pid\""
            echo "respawn_delay=${respawn_delay}"
            echo "respawn_max=5"
            [ -n "${user}" ] && echo "command_user=\"${user}${group:+:$group}\""
            echo ""
            if [ -n "${pre_start}" ]; then
                echo "start_pre() {"
                echo "    ${pre_start}"
                echo "}"
                echo ""
            fi
            if [ -n "${post_stop}" ]; then
                echo "stop_post() {"
                echo "    ${post_stop}"
                echo "}"
                echo ""
            fi
            echo "depend() {"
            echo "    need net"
            echo "    after firewall"
            echo "}"
        } > "$init_file"

        chmod 755 "$init_file"
    else
        mkdir -p /etc/systemd/system 2>/dev/null || true
        local unit_file="/etc/systemd/system/${name}.service"

        {
            echo "[Unit]"
            echo "Description=${desc}"
            echo "After=network.target network-online.target"
            echo "Wants=network-online.target"
            echo ""
            echo "[Service]"
            echo "Type=simple"
            [ -n "${user}" ] && echo "User=${user}"
            [ -n "${group}" ] && echo "Group=${group}"
            if [ -n "${pre_start}" ]; then
                # Split multiple commands if delimited by semicolon or emit as is
                echo "ExecStartPre=${pre_start}"
            fi
            echo "ExecStart=${cmd}${args:+ $args}"
            if [ -n "${post_stop}" ]; then
                echo "ExecStopPost=${post_stop}"
            fi
            echo "Restart=always"
            echo "RestartSec=${respawn_delay}s"
            echo "LimitNOFILE=65535"
            echo ""
            echo "[Install]"
            echo "WantedBy=multi-user.target"
        } > "$unit_file"

        if command -v systemctl >/dev/null 2>&1; then
            systemctl daemon-reload >/dev/null 2>&1 || true
        fi
    fi
}


get_hardware_memory_limits() {
    local total_ram_mb
    total_ram_mb=$(free -m 2>/dev/null | awk '/Mem:/ {print $2}' || echo "1024")
    [ -n "$total_ram_mb" ] && [ "$total_ram_mb" -gt 0 ] 2>/dev/null || total_ram_mb=1024

    if [ "$total_ram_mb" -lt 1500 ]; then
        XUI_GOMEMLIMIT="90MiB"
        XUI_GOGC="50"
        XUI_MEM_HIGH="110M"
        XUI_MEM_MAX="140M"
        AGH_GOMEMLIMIT="40MiB"
        AGH_MEM_HIGH="55M"
        AGH_MEM_MAX="70M"
    elif [ "$total_ram_mb" -lt 3500 ]; then
        XUI_GOMEMLIMIT="350MiB"
        XUI_GOGC="80"
        XUI_MEM_HIGH="450M"
        XUI_MEM_MAX="600M"
        AGH_GOMEMLIMIT="100MiB"
        AGH_MEM_HIGH="150M"
        AGH_MEM_MAX="200M"
    elif [ "$total_ram_mb" -lt 7500 ]; then
        XUI_GOMEMLIMIT="1024MiB"
        XUI_GOGC="100"
        XUI_MEM_HIGH="1400M"
        XUI_MEM_MAX="1800M"
        AGH_GOMEMLIMIT="250MiB"
        AGH_MEM_HIGH="350M"
        AGH_MEM_MAX="450M"
    else
        XUI_GOMEMLIMIT="2048MiB"
        XUI_GOGC="100"
        XUI_MEM_HIGH="2800M"
        XUI_MEM_MAX="3500M"
        AGH_GOMEMLIMIT="500MiB"
        AGH_MEM_HIGH="700M"
        AGH_MEM_MAX="900M"
    fi
}

apply_xui_memory_limits() {
    # Guard: skip if running in container without host systemd
    if [ -f /.dockerenv ] || [ -f /run/.containerenv ]; then
        return 0
    fi

    get_hardware_memory_limits

    if is_systemd; then
        mkdir -p /etc/systemd/system/x-ui.service.d 2>/dev/null || true
        cat << EOF > /etc/systemd/system/x-ui.service.d/10-memory-limit.conf
[Service]
Environment="GOMEMLIMIT=${XUI_GOMEMLIMIT:-350MiB}"
Environment="GOGC=${XUI_GOGC:-80}"
Environment="GODEBUG=madvdontneed=1"
MemoryHigh=${XUI_MEM_HIGH:-450M}
MemoryMax=${XUI_MEM_MAX:-600M}
EOF
        chmod 0644 /etc/systemd/system/x-ui.service.d/10-memory-limit.conf 2>/dev/null || true
        svc_daemon_reload
    elif is_openrc; then
        mkdir -p /etc/conf.d 2>/dev/null || true
        if [ -f /etc/conf.d/x-ui ]; then
            sed -i '/GOMEMLIMIT/d;/GODEBUG/d;/GOGC/d' /etc/conf.d/x-ui 2>/dev/null || true
        fi
        cat << EOF >> /etc/conf.d/x-ui
export GOMEMLIMIT="${XUI_GOMEMLIMIT:-350MiB}"
export GOGC="${XUI_GOGC:-80}"
export GODEBUG="madvdontneed=1"
EOF
    fi
}

setup_system_autoupdate() {
    # Guard: strictly only for bare-metal systemd Linux (Ubuntu/Debian host)
    if is_openrc || [ -f /.dockerenv ] || [ -f /run/.containerenv ] || [ "${DOKPLOY_COEXISTENCE:-n}" = "y" ]; then
        return 0
    fi
    command -v systemctl >/dev/null 2>&1 || return 0

    mkdir -p /usr/local/bin /var/backups/vpn-autoupdate 2>/dev/null || true

    cat << 'EOF_AUTO_MAINT' > /usr/local/bin/system-autoupdate.sh
#!/usr/bin/env bash
set -Eeuo pipefail
IFS=$'
	'
umask 077

export DEBIAN_FRONTEND=noninteractive
export NEEDRESTART_MODE=a

LOCK_FILE="/var/run/system-autoupdate.lock"
exec 201>"$LOCK_FILE"
if ! flock -n 201; then
    echo "[!] Процесс регламентного автообновления уже выполняется."
    exit 0
fi

log()  { echo -e "[$(date '+%Y-%m-%d %H:%M:%S')] [+] $*"; }
warn() { echo -e "[$(date '+%Y-%m-%d %H:%M:%S')] [!] $*" >&2; }

umask 077
BACKUP_DIR="/var/backups/vpn-autoupdate"
mkdir -p "$BACKUP_DIR"
chmod 700 "$BACKUP_DIR" 2>/dev/null || true
TS=$(date +%F_%H%M%S)

if [ -d /etc/amnezia/amneziawg ]; then
    tar -czf "$BACKUP_DIR/awg_backup_${TS}.tar.gz" -C /etc/amnezia amneziawg 2>/dev/null || true
fi
if [ -f /etc/x-ui/x-ui.db ]; then
    _db_bkp="$BACKUP_DIR/x-ui_backup_${TS}.db"
    if command -v python3 >/dev/null 2>&1; then
        python3 -I - /etc/x-ui/x-ui.db "$_db_bkp" << 'EOF_SQLITE_BKP' 2>/dev/null || warn "Не удалось выполнить online-backup x-ui.db через Python."
import sqlite3, sys
src_p, dst_p = sys.argv[1], sys.argv[2]
with sqlite3.connect(f"file:{src_p}?mode=ro", uri=True, timeout=10.0) as src, sqlite3.connect(dst_p, timeout=10.0) as dst:
    src.backup(dst)
EOF_SQLITE_BKP
    elif command -v sqlite3 >/dev/null 2>&1; then
        sqlite3 /etc/x-ui/x-ui.db ".backup '${_db_bkp}'" 2>/dev/null || warn "Не удалось выполнить online-backup x-ui.db через sqlite3."
    else
        warn "Нет python3/sqlite3 для безопасного online-backup x-ui.db; резервная копия БД пропущена."
    fi
fi
find "$BACKUP_DIR" -type f -mtime +28 -delete 2>/dev/null || true

# Безопасное ожидание блокировки APT
count=0
while command -v fuser >/dev/null 2>&1 && fuser /var/lib/dpkg/lock-frontend /var/lib/apt/lists/lock >/dev/null 2>&1; do
    sleep 2
    count=$((count + 2))
    [ "$count" -ge 120 ] && { warn "APT заблокирован более 120 с. Отмена итерации."; exit 1; }
done

apt-get update -q || true
if dpkg -l linux-image-generic >/dev/null 2>&1; then
    apt-get install -y -q linux-headers-generic 2>/dev/null || true
elif dpkg -l linux-image-amd64 >/dev/null 2>&1; then
    apt-get install -y -q linux-headers-amd64 2>/dev/null || true
fi

apt-get upgrade -y -q -o Dpkg::Options::="--force-confdef" -o Dpkg::Options::="--force-confold" || true
apt-get autoremove -y -q || true

REBOOT_NEEDED=0
[ -f /var/run/reboot-required ] && REBOOT_NEEDED=1

NEW_KERNEL=$(ls -1 /lib/modules 2>/dev/null | sort -V | tail -n1 || echo "")
RUNNING_KERNEL=$(uname -r)

if [ -n "$NEW_KERNEL" ] && { [ "$REBOOT_NEEDED" -eq 1 ] || [ "$NEW_KERNEL" != "$RUNNING_KERNEL" ]; }; then
    if command -v dkms >/dev/null 2>&1 && dkms status 2>/dev/null | grep -q "amneziawg"; then
        log "Проверка компиляции модуля AmneziaWG для нового ядра $NEW_KERNEL..."
        if ! dkms status -m amneziawg -k "$NEW_KERNEL" 2>/dev/null | grep -q "installed"; then
            dkms build -m amneziawg -k "$NEW_KERNEL" 2>/dev/null || true
            dkms install -m amneziawg -k "$NEW_KERNEL" 2>/dev/null || true
        fi

        if dkms status -m amneziawg -k "$NEW_KERNEL" 2>/dev/null | grep -q "installed"; then
            log "Модуль amneziawg успешно верифицирован для ядра $NEW_KERNEL. Перезагрузка сервера..."
            systemctl reboot
        else
            warn "ВНИМАНИЕ (CIRCUIT BREAKER): amneziawg НЕ скомпилировался под ядро $NEW_KERNEL!"
            warn "Перезагрузка заблокирована для защиты работы туннелей. Сервер остаётся на стабильном ядре $RUNNING_KERNEL."
            exit 0
        fi
    else
        systemctl reboot
    fi
fi
EOF_AUTO_MAINT
    chmod 0700 /usr/local/bin/system-autoupdate.sh 2>/dev/null || true

    cat << 'EOF_SERVICE' > /etc/systemd/system/system-autoupdate.service
[Unit]
Description=Weekly System and AmneziaWG Kernel Maintenance
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=/usr/local/bin/system-autoupdate.sh
TimeoutStartSec=1800
EOF_SERVICE
    chmod 0644 /etc/systemd/system/system-autoupdate.service 2>/dev/null || true

    cat << 'EOF_TIMER' > /etc/systemd/system/system-autoupdate.timer
[Unit]
Description=Weekly System and AmneziaWG Kernel Maintenance Timer

[Timer]
OnCalendar=Sun *-*-* 04:00:00 UTC
Persistent=true
RandomizedDelaySec=1800

[Install]
WantedBy=timers.target
EOF_TIMER
    chmod 0644 /etc/systemd/system/system-autoupdate.timer 2>/dev/null || true

    systemctl daemon-reload 2>/dev/null || true
    systemctl enable --now system-autoupdate.timer >/dev/null 2>&1 || true
}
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
