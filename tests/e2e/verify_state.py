"""Post-deployment state verifier (settings, permissions, services, open/closed ports, HTTP responses).

Can be used in two ways:
1. Imported by pytest/E2E suites (`tests/e2e/verify_modes.py`).
2. Run directly on a target VPS or inside a container after manual or auto deployment:
       python3 tests/e2e/verify_state.py --config /etc/server-setup.env --profile web
       python3 tests/e2e/verify_state.py --config /etc/server-setup.env --profile awg
"""

from __future__ import annotations

import argparse
import json
import re
import shlex
import socket
import ssl
import subprocess
import sys
import urllib.error
import urllib.request
from pathlib import Path


def parse_env_text(text: str) -> dict[str, str]:
    """Parse KEY=VALUE shell config lines safely without executing shell code."""
    data: dict[str, str] = {}
    for raw_line in text.splitlines():
        line = raw_line.strip()
        if not line or line.startswith("#"):
            continue
        if line.startswith("export "):
            line = line[7:].strip()
        if "=" not in line:
            continue
        key, val = line.split("=", 1)
        key = key.strip()
        if not re.match(r"^[A-Za-z_][A-Za-z0-9_]*$", key):
            continue
        val = val.strip()
        if len(val) >= 2 and val[0] == val[-1] and val[0] in ("'", '"'):
            val = val[1:-1]
        data[key] = val
    return data


def is_truthy(value: str | None) -> bool:
    return (value or "").strip().lower() in {"1", "y", "yes", "true", "on"}


def assert_saved_settings(
    env: dict[str, str],
    *,
    expect_web: bool,
    expect_awg_standalone: bool,
    expected_domain: str | None = None,
    expected_email: str | None = None,
    expected_awg_host: str | None = None,
    expected_awg_port: str | None = None,
) -> list[str]:
    """Validate applied settings persisted to server-setup.env."""
    errors: list[str] = []

    actual_web = is_truthy(env.get("ENABLE_WEB_STACK"))
    actual_awg = is_truthy(env.get("ENABLE_AWG_STANDALONE"))
    if actual_web != expect_web:
        errors.append(f"ENABLE_WEB_STACK expected {expect_web}, got {env.get('ENABLE_WEB_STACK')!r}")
    if actual_awg != expect_awg_standalone:
        errors.append(
            f"ENABLE_AWG_STANDALONE expected {expect_awg_standalone}, got {env.get('ENABLE_AWG_STANDALONE')!r}"
        )

    if expect_web:
        if expected_domain and env.get("PRIMARY_DOMAIN") != expected_domain:
            errors.append(f"PRIMARY_DOMAIN expected {expected_domain!r}, got {env.get('PRIMARY_DOMAIN')!r}")
        if expected_email and env.get("LE_EMAIL") != expected_email:
            errors.append(f"LE_EMAIL expected {expected_email!r}, got {env.get('LE_EMAIL')!r}")
        if not env.get("PANEL_PORT", "10443").isdigit():
            errors.append(f"Invalid PANEL_PORT: {env.get('PANEL_PORT')!r}")

    if expect_awg_standalone:
        if expected_awg_host and env.get("AWG_SERVER_HOST") != expected_awg_host:
            errors.append(f"AWG_SERVER_HOST expected {expected_awg_host!r}, got {env.get('AWG_SERVER_HOST')!r}")
        if expected_awg_port and env.get("AWG_STANDALONE_PORT") != expected_awg_port:
            errors.append(
                f"AWG_STANDALONE_PORT expected {expected_awg_port!r}, got {env.get('AWG_STANDALONE_PORT')!r}"
            )
    return errors


def parse_ss_listeners(ss_output: str) -> list[tuple[str, str, int]]:
    """Return list of (proto, bind_addr, port) from `ss -tulpnH` output."""
    listeners: list[tuple[str, str, int]] = []
    for line in ss_output.splitlines():
        parts = line.split()
        if len(parts) < 5:
            continue
        proto = parts[0].lower()
        local = parts[4]
        if ":" not in local:
            continue
        addr, port_str = local.rsplit(":", 1)
        addr = addr.strip("[]")
        if port_str.isdigit():
            listeners.append((proto, addr, int(port_str)))
    return listeners


def is_public_bind(addr: str) -> bool:
    return addr in {"0.0.0.0", "::", "*"} or (
        not addr.startswith("127.") and addr != "::1"
    )


def evaluate_ports(
    listeners: list[tuple[str, str, int]],
    *,
    must_listen_public: list[tuple[str, int]],
    must_not_listen_public: list[tuple[str, int]],
) -> list[str]:
    """Check that required public ports are open and internal ports are NOT publicly exposed."""
    errors: list[str] = []

    for proto, port in must_listen_public:
        found = any(p.startswith(proto) and prt == port for p, _, prt in listeners)
        if not found:
            errors.append(f"Expected {proto.upper()}/{port} to be listening, but it is closed")

    for proto, port in must_not_listen_public:
        exposed = [addr for p, addr, prt in listeners if p.startswith(proto) and prt == port and is_public_bind(addr)]
        if exposed:
            errors.append(f"Internal port {proto.upper()}/{port} is publicly exposed on {exposed}")

    return errors


def check_local_http(
    url: str,
    *,
    host_header: str | None = None,
    allowed_statuses: tuple[int, ...] = (200, 301, 302, 401, 403),
    timeout: int = 10,
) -> tuple[bool, str]:
    headers = {}
    if host_header:
        headers["Host"] = host_header
    req = urllib.request.Request(url, headers=headers, method="GET")
    ctx = ssl.create_default_context()
    ctx.check_hostname = False
    ctx.verify_mode = ssl.CERT_NONE
    try:
        with urllib.request.urlopen(req, timeout=timeout, context=ctx) as resp:
            code = resp.status
    except urllib.error.HTTPError as exc:
        code = exc.code
    except Exception as exc:
        return False, f"{url} request failed: {exc}"

    if code not in allowed_statuses:
        return False, f"{url} returned unexpected HTTP {code} (allowed: {allowed_statuses})"
    return True, f"{url} -> HTTP {code}"


def run_cmd(cmd: list[str], timeout: int = 30) -> subprocess.CompletedProcess[str]:
    return subprocess.run(cmd, text=True, encoding="utf-8", capture_output=True, timeout=timeout)


def verify_live_host(config_path: Path, profile: str) -> dict[str, object]:
    """Run all live state checks directly on the current host/VPS."""
    results: dict[str, object] = {"checks": [], "errors": []}
    checks: list[str] = results["checks"]  # type: ignore[assignment]
    errors: list[str] = results["errors"]  # type: ignore[assignment]

    if not config_path.is_file():
        errors.append(f"Config file not found: {config_path}")
        return results

    mode = config_path.stat().st_mode & 0o777
    if mode & 0o007:
        errors.append(f"Config file {config_path} is world-accessible (mode {oct(mode)})")
    else:
        checks.append(f"config perms ok ({oct(mode)})")

    env = parse_env_text(config_path.read_text(encoding="utf-8", errors="replace"))
    expect_web = profile == "web"
    expect_awg = profile == "awg" or is_truthy(env.get("ENABLE_AWG_STANDALONE"))
    settings_errors = assert_saved_settings(env, expect_web=expect_web, expect_awg_standalone=expect_awg)
    errors.extend(settings_errors)
    if not settings_errors:
        checks.append("saved settings ok")

    ss_res = run_cmd(["ss", "-tulpnH"])
    if ss_res.returncode != 0:
        errors.append(f"ss failed: {ss_res.stderr.strip()}")
    else:
        listeners = parse_ss_listeners(ss_res.stdout)
        must_open: list[tuple[str, int]] = []
        must_close_public: list[tuple[str, int]] = []
        if expect_web:
            must_open.append(("tcp", 443))
            for key, default in (("PANEL_PORT", "10443"), ("SUB_PORT", "55443"), ("XHTTP_PORT", "50443")):
                val = env.get(key, default)
                if val.isdigit():
                    must_close_public.append(("tcp", int(val)))
        if expect_awg:
            awg_port = env.get("AWG_STANDALONE_PORT", "8445")
            if awg_port.isdigit():
                must_open.append(("udp", int(awg_port)))

        port_errors = evaluate_ports(
            listeners, must_listen_public=must_open, must_not_listen_public=must_close_public
        )
        errors.extend(port_errors)
        if not port_errors:
            checks.append(f"ports ok (open={must_open}, internal-only={must_close_public})")

    if expect_web:
        nginx_test = run_cmd(["nginx", "-t"])
        if nginx_test.returncode != 0:
            errors.append(f"nginx -t failed: {nginx_test.stderr.strip()}")
        else:
            checks.append("nginx -t ok")

        nginx_active = run_cmd(["systemctl", "is-active", "nginx"])
        if nginx_active.stdout.strip() != "active":
            errors.append(f"nginx service not active: {nginx_active.stdout.strip()}")
        else:
            checks.append("nginx service active")

        domain = env.get("PRIMARY_DOMAIN", "")
        ok, msg = check_local_http("https://127.0.0.1/", host_header=domain or None, allowed_statuses=(200, 301, 302))
        if ok:
            checks.append(msg)
        else:
            errors.append(msg)

    failed_units = run_cmd(["systemctl", "--failed", "--no-legend", "--plain"])
    if failed_units.returncode == 0 and failed_units.stdout.strip():
        errors.append(f"Failed systemd units:\n{failed_units.stdout.strip()}")
    else:
        checks.append("no failed systemd units")

    return results


def main() -> int:
    parser = argparse.ArgumentParser(description="Verify post-deployment system state.")
    parser.add_argument("--config", default="/etc/server-setup.env", help="Path to server-setup.env")
    parser.add_argument("--profile", choices=("web", "awg"), default="web", help="Expected deployment profile")
    parser.add_argument("--json", action="store_true", help="Output JSON report")
    args = parser.parse_args()

    report = verify_live_host(Path(args.config), args.profile)
    if args.json:
        print(json.dumps(report, ensure_ascii=False, indent=2))
    else:
        for item in report["checks"]:  # type: ignore[union-attr]
            print(f"[PASS] {item}")
        for err in report["errors"]:  # type: ignore[union-attr]
            print(f"[FAIL] {err}")

    return 1 if report["errors"] else 0


if __name__ == "__main__":
    raise SystemExit(main())
