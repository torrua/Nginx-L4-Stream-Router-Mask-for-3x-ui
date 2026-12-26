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

