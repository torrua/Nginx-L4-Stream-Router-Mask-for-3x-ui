"""Docker E2E verification suite for manual (interactive PTY) and automatic deployment modes.

Run via Docker runner (recommended):
    docker compose -f tests/e2e/docker-compose.yml up -d target-ubuntu target-debian
    docker compose -f tests/e2e/docker-compose.yml --profile run run --rm runner

Or directly with pytest on a Linux host with Docker access:
    pytest -o addopts= -v tests/e2e/verify_modes.py

Environment variables:
    E2E_TARGETS       Comma-separated Docker container names (default: e2e-target-ubuntu,e2e-target-debian)
    E2E_REAL_INSTALL  Set to "1" to run real setup.sh installation + systemd/port/nginx smoke checks
    E2E_DOMAIN        Domain used for tests (default: example.com)
    E2E_EMAIL         Email used for tests (default: admin@example.com)
"""

from __future__ import annotations

import os
import subprocess
import sys
from pathlib import Path

import pexpect
import pytest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))
from scripts.build import SRC_DIR, bundle_file
from tests.e2e.verify_state import (
    assert_saved_settings,
    evaluate_ports,
    parse_env_text,
    parse_ss_listeners,
)

TARGETS = [
    t.strip()
    for t in os.environ.get("E2E_TARGETS", "e2e-target-ubuntu,e2e-target-debian").split(",")
    if t.strip()
]
REAL_INSTALL = os.environ.get("E2E_REAL_INSTALL", "0") == "1"
E2E_DOMAIN = os.environ.get("E2E_DOMAIN", "example.com")
E2E_EMAIL = os.environ.get("E2E_EMAIL", "admin@example.com")


def docker_exec(
    container: str, cmd: list[str], timeout: int = 60, workdir: str | None = None
) -> subprocess.CompletedProcess[str]:
    exec_cmd = ["docker", "exec"]
    if workdir:
        exec_cmd += ["-w", workdir]
    exec_cmd += [container, *cmd]
    return subprocess.run(
        exec_cmd,
        text=True,
        encoding="utf-8",
        capture_output=True,
        timeout=timeout,
    )


def prepare_fixture_in_container(container: str, work_dir: str) -> str:
    """Build a standalone fixture script inside the container with system mutations stubbed."""
    packages = bundle_file(SRC_DIR / "system/packages.sh", SRC_DIR)
    system_checks = packages[: packages.index("install_prerequisites()")]
    wizard = bundle_file(SRC_DIR / "tui/wizard.sh", SRC_DIR)
    raw_source = bundle_file(SRC_DIR / "entrypoints/setup.main.sh", SRC_DIR)

    stubs = r"""
get_wan_ip() { printf ''; }
detect_active_ssh_port() { echo 22; }
inspect_port_conflicts() { printf '\nINSPECT\n'; }
eval "$(declare -f save_session_state | sed '1s/save_session_state/persist_fixture_config/')"
save_session_state() { persist_fixture_config "$@" >/dev/null; echo SAVE; }
"""
    operations = r"""
build_installation_plan
for fixture_id in "${INSTALLATION_PLAN[@]}"; do
    eval "install_step_$fixture_id() { echo APPLY:$fixture_id; }"
done
report_installation() { echo REPORT; }
"""
    source = raw_source.replace(system_checks, "")
    source = source.replace("/etc/server-setup.env", f"{work_dir}/system.env")
    source = source.replace(wizard, stubs + "\n" + wizard)
    source = source.rsplit("\nrun_installation\n", 1)[0] + "\n" + operations + "\nrun_installation\n"

    docker_exec(container, ["rm", "-rf", work_dir])
    res = docker_exec(container, ["mkdir", "-p", work_dir])
    assert res.returncode == 0, res.stderr

    script_path = f"{work_dir}/fixture.sh"
    write_proc = subprocess.run(
        ["docker", "exec", "-i", container, "bash", "-c", f"cat > {script_path} && chmod +x {script_path}"],
        input=source.encode("utf-8"),
        capture_output=True,
        timeout=30,
    )
    assert write_proc.returncode == 0, write_proc.stderr.decode("utf-8", errors="replace")
    return script_path


@pytest.fixture(params=TARGETS)
def container(request: pytest.FixtureRequest) -> str:
    name = request.param
    check = subprocess.run(
        ["docker", "inspect", "-f", "{{.State.Running}}", name],
        text=True,
        capture_output=True,
    )
    if check.returncode != 0 or check.stdout.strip() != "true":
        pytest.skip(f"Target container '{name}' is not running")
    return name


def test_systemd_is_pid1(container: str) -> None:
    res = docker_exec(container, ["ps", "-p", "1", "-o", "comm="])
    assert res.returncode == 0, res.stderr
    assert res.stdout.strip() in {"systemd", "init"}, f"Unexpected PID 1: {res.stdout!r}"


def test_cli_flags_and_gen_config(container: str) -> None:
    for flag in ("--help", "--version"):
        res = docker_exec(container, ["bash", "/workspace/setup.sh", flag])
        assert res.returncode == 0, f"{flag} failed: {res.stderr}"

    env_path = "/tmp/e2e_generated.env"
    res = docker_exec(
        container,
        ["bash", "-c", f"rm -f {env_path} && bash /workspace/setup.sh --gen-config {env_path} && bash -n {env_path}"],
    )
    assert res.returncode == 0, res.stderr + res.stdout


@pytest.mark.parametrize("with_web", [False, True], ids=["awg-only", "web-stack"])
def test_auto_mode_fixture(container: str, with_web: bool) -> None:
    work_dir = f"/tmp/e2e_auto_{'web' if with_web else 'awg'}"
    script_path = prepare_fixture_in_container(container, work_dir)
    args = [
        "env",
        f"VPN_STACK_LOCK_FILE={work_dir}/vpn-stack.lock",
        "bash",
        script_path,
        "--auto",
        "--force",
        "--no-www",
        "--no-hy2",
        "--awg-standalone",
        "--awg-host",
        f"vpn.{E2E_DOMAIN}",
        "--non-interactive",
    ]
    if with_web:
        args += ["--domain", E2E_DOMAIN, "--email", E2E_EMAIL]
    else:
        args.append("--no-web-stack")

    res = docker_exec(container, args, timeout=60, workdir=work_dir)
    assert res.returncode == 0, f"STDOUT:\n{res.stdout[-1500:]}\nSTDERR:\n{res.stderr}"
    lines = res.stdout.splitlines()
    assert lines.count("APPLY:awg") == 1
    assert lines.count("APPLY:panel") == int(with_web)
    assert lines[-2:] == ["SAVE", "REPORT"]
    assert lines.index("INSPECT") < lines.index("SAVE")
    assert lines.index("APPLY:awg") < lines.index("APPLY:verify")

    # Verify applied settings persisted by save_session_state
    env_res = docker_exec(container, ["cat", f"{work_dir}/server-setup.env"])
    assert env_res.returncode == 0, env_res.stderr
    assert docker_exec(container, ["bash", "-n", f"{work_dir}/server-setup.env"]).returncode == 0
    saved = parse_env_text(env_res.stdout)
    setting_errors = assert_saved_settings(
        saved,
        expect_web=with_web,
        expect_awg_standalone=True,
        expected_domain=E2E_DOMAIN if with_web else None,
        expected_email=E2E_EMAIL if with_web else None,
        expected_awg_host=f"vpn.{E2E_DOMAIN}",
        expected_awg_port="8445",
    )
    assert not setting_errors, f"Saved setting mismatch: {setting_errors}"


def test_manual_mode_standalone_awg_pty(container: str) -> None:
    """Drive the interactive wizard in a real PTY for mode [3] (Standalone AmneziaWG)."""
    work_dir = "/tmp/e2e_manual_awg"
    script_path = prepare_fixture_in_container(container, work_dir)

    cmd = (
        f"docker exec -it -w {work_dir} {container} env "
        f"TERM=xterm VPN_STACK_LOCK_FILE={work_dir}/vpn-stack.lock "
        f"bash {script_path}"
    )
    child = pexpect.spawn(cmd, encoding="utf-8", timeout=30)
    try:
        # Step 1: mode menu [1/2/3] -> test invalid input first, then select 3
        child.expect(r"Ваш выбор \[1/2/3\]", timeout=20)
        child.sendline("9")
        child.expect(r"введите 1, 2 или 3", timeout=10)
        child.sendline("3")

        # Step 2: standalone AWG prompts
        child.expect(r"Endpoint", timeout=15)
        child.sendline(f"vpn.{E2E_DOMAIN}")

        child.expect(r"UDP-порт", timeout=15)
        child.sendline("8445")

        child.expect(r"Основной DNS", timeout=15)
        child.sendline("9.9.9.9")

        child.expect(r"Резервный DNS", timeout=15)
        child.sendline("76.76.2.0")

        # Step 3: confirmation prompts
        child.expect(r"Перейти к проверке плана", timeout=15)
        child.sendline("")

        child.expect(r"Применить этот план\?", timeout=15)
        child.sendline("y")

        child.expect(pexpect.EOF, timeout=30)
        output = child.before or ""
    finally:
        if child.isalive():
            child.terminate(force=True)

    assert "APPLY:awg" in output, f"Expected APPLY:awg in output:\n{output[-1500:]}"
    assert "APPLY:verify" in output, f"Expected APPLY:verify in output:\n{output[-1500:]}"
    assert "SAVE" in output and "REPORT" in output, f"Expected SAVE/REPORT in output:\n{output[-1500:]}"

    env_res = docker_exec(container, ["cat", f"{work_dir}/server-setup.env"])
    assert env_res.returncode == 0, env_res.stderr
    setting_errors = assert_saved_settings(
        parse_env_text(env_res.stdout),
        expect_web=False,
        expect_awg_standalone=True,
        expected_awg_host=f"vpn.{E2E_DOMAIN}",
        expected_awg_port="8445",
    )
    assert not setting_errors, f"Saved setting mismatch: {setting_errors}"


def test_manual_mode_express_pty(container: str) -> None:
    """Drive the interactive wizard in a real PTY for mode [1] (Express web stack)."""
    work_dir = "/tmp/e2e_manual_express"
    script_path = prepare_fixture_in_container(container, work_dir)

    cmd = (
        f"docker exec -it -w {work_dir} {container} env "
        f"TERM=xterm VPN_STACK_LOCK_FILE={work_dir}/vpn-stack.lock "
        f"bash {script_path}"
    )
    child = pexpect.spawn(cmd, encoding="utf-8", timeout=30)
    try:
        child.expect(r"Ваш выбор \[1/2/3\]", timeout=20)
        child.sendline("1")

        # Express mode validates domain format
        child.expect(r"Введите ваш основной домен", timeout=15)
        child.sendline("not_a_domain")
        child.expect(r"Некорректный формат домена", timeout=10)
        child.sendline(E2E_DOMAIN)

        child.expect(r"Введите Email для сертификатов Let's Encrypt", timeout=15)
        child.sendline(E2E_EMAIL)

        child.expect(r"Применить этот план\?", timeout=15)
        child.sendline("y")

        child.expect(pexpect.EOF, timeout=30)
        output = child.before or ""
    finally:
        if child.isalive():
            child.terminate(force=True)

    assert "APPLY:nginx" in output, f"Expected APPLY:nginx in output:\n{output[-1500:]}"
    assert "APPLY:panel" in output, f"Expected APPLY:panel in output:\n{output[-1500:]}"
    assert "APPLY:verify" in output, f"Expected APPLY:verify in output:\n{output[-1500:]}"
    assert "SAVE" in output and "REPORT" in output, f"Expected SAVE/REPORT in output:\n{output[-1500:]}"

    env_res = docker_exec(container, ["cat", f"{work_dir}/server-setup.env"])
    assert env_res.returncode == 0, env_res.stderr
    setting_errors = assert_saved_settings(
        parse_env_text(env_res.stdout),
        expect_web=True,
        expect_awg_standalone=False,
        expected_domain=E2E_DOMAIN,
        expected_email=E2E_EMAIL,
    )
    assert not setting_errors, f"Saved setting mismatch: {setting_errors}"


def test_manual_mode_resume_checkpoint_pty(container: str) -> None:
    """Verify interactive resume prompt when an interrupted checkpoint exists in state file."""
    work_dir = "/tmp/e2e_manual_resume"
    script_path = prepare_fixture_in_container(container, work_dir)

    state_content = "\n".join([
        'ENABLE_WEB_STACK="n"',
        'ENABLE_AWG_STANDALONE="y"',
        f'AWG_SERVER_HOST="vpn.{E2E_DOMAIN}"',
        'AWG_STANDALONE_PORT="8445"',
        'LAST_COMPLETED_STEP=2',
        '',
    ])
    checkpoint_content = "\n".join([
        'last=kernel',
        'failed=awg',
        '',
    ])
    for fname, body in (("system.env", state_content), ("system.env.state", checkpoint_content)):
        write_proc = subprocess.run(
            ["docker", "exec", "-i", container, "bash", "-c", f"cat > {work_dir}/{fname}"],
            input=body.encode("utf-8"),
            capture_output=True,
            timeout=15,
        )
        assert write_proc.returncode == 0, write_proc.stderr.decode("utf-8", errors="replace")

    cmd = (
        f"docker exec -it -w {work_dir} {container} env "
        f"TERM=xterm VPN_STACK_LOCK_FILE={work_dir}/vpn-stack.lock "
        f"bash {script_path} --config {work_dir}/system.env"
    )
    child = pexpect.spawn(cmd, encoding="utf-8", timeout=30)
    try:
        child.expect(r"Обнаружена незавершенная установка!", timeout=20)
        child.expect(r"Ваш выбор \[1/2\]", timeout=10)
        child.sendline("1")

        child.expect(r"Возобновление установки с шага 3", timeout=15)
        child.expect(r"Применить этот план\?", timeout=15)
        child.sendline("y")

        child.expect(pexpect.EOF, timeout=30)
        output = child.before or ""
    finally:
        if child.isalive():
            child.terminate(force=True)

    assert "APPLY:awg" in output, f"Expected APPLY:awg in output:\n{output[-1500:]}"
    assert "APPLY:verify" in output, f"Expected APPLY:verify in output:\n{output[-1500:]}"
    assert "SAVE" in output and "REPORT" in output, f"Expected SAVE/REPORT in output:\n{output[-1500:]}"

    env_res = docker_exec(container, ["cat", f"{work_dir}/system.env"])
    assert env_res.returncode == 0, env_res.stderr
    setting_errors = assert_saved_settings(
        parse_env_text(env_res.stdout),
        expect_web=False,
        expect_awg_standalone=True,
        expected_awg_host=f"vpn.{E2E_DOMAIN}",
        expected_awg_port="8445",
    )
    assert not setting_errors, f"Saved setting mismatch: {setting_errors}"


def test_state_verifier_port_rules() -> None:
    """Ensure the post-deploy port verifier catches missing public ports and exposed internal ports."""
    sample_ss = "\n".join([
        "tcp LISTEN 0 511 0.0.0.0:443 0.0.0.0:* users:((\"nginx\",pid=100,fd=6))",
        "tcp LISTEN 0 511 127.0.0.1:10443 0.0.0.0:* users:((\"x-ui\",pid=200,fd=7))",
        "tcp LISTEN 0 511 0.0.0.0:55443 0.0.0.0:* users:((\"x-ui\",pid=200,fd=8))",
        "udp UNCONN 0 0 0.0.0.0:8445 0.0.0.0:*",
    ])
    listeners = parse_ss_listeners(sample_ss)

    ok_errors = evaluate_ports(
        listeners,
        must_listen_public=[("tcp", 443), ("udp", 8445)],
        must_not_listen_public=[("tcp", 10443)],
    )
    assert ok_errors == []

    bad_errors = evaluate_ports(
        listeners,
        must_listen_public=[("tcp", 80)],
        must_not_listen_public=[("tcp", 55443)],
    )
    assert any("80" in e for e in bad_errors)
    assert any("55443" in e for e in bad_errors)


def test_real_install_smoke(container: str) -> None:
    """Optional real installation smoke test (enable with E2E_REAL_INSTALL=1 on test VPS / nightly CI)."""
    if not REAL_INSTALL:
        pytest.skip("Set E2E_REAL_INSTALL=1 to execute full real package/service installation")

    res = docker_exec(
        container,
        [
            "bash",
            "/workspace/setup.sh",
            "--auto",
            "--force",
            "--no-www",
            "--no-hy2",
            "--no-awg-v3",
            "--no-awg-v2",
            "--domain",
            E2E_DOMAIN,
            "--email",
            E2E_EMAIL,
            "--non-interactive",
        ],
        timeout=600,
    )
    assert res.returncode == 0, f"STDOUT:\n{res.stdout[-2500:]}\nSTDERR:\n{res.stderr[-2500:]}"

    nginx_check = docker_exec(container, ["nginx", "-t"])
    assert nginx_check.returncode == 0, nginx_check.stderr

    svc_check = docker_exec(container, ["systemctl", "is-active", "nginx"])
    assert svc_check.stdout.strip() == "active", svc_check.stdout + svc_check.stderr

    # Full post-deploy verification: permissions, settings, open/closed ports, HTTP responses, failed units
    state_check = docker_exec(
        container,
        ["python3", "/workspace/tests/e2e/verify_state.py", "--config", "/etc/server-setup.env", "--profile", "web"],
        timeout=60,
    )
    assert state_check.returncode == 0, f"Post-deploy state check failed:\n{state_check.stdout}\n{state_check.stderr}"

    # Verify idempotent uninstall cleans up nginx config/service state
    uninstall = docker_exec(container, ["bash", "/workspace/uninstall.sh", "--yes"], timeout=180)
    assert uninstall.returncode == 0, uninstall.stderr + uninstall.stdout
