"""Unit and integration tests for prepare-server.sh and src/system/optimize.sh."""

from __future__ import annotations

import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT_DIR = Path(__file__).resolve().parent.parent
PREPARE_SCRIPT = ROOT_DIR / "prepare-server.sh"
OPTIMIZE_SRC = ROOT_DIR / "src" / "system" / "optimize.sh"


def _find_bash() -> str | None:
    if os.name == "nt":
        for candidate in (
            r"C:\Program Files\Git\bin\bash.exe",
            r"C:\Program Files (x86)\Git\bin\bash.exe",
        ):
            if Path(candidate).is_file():
                return candidate
    return shutil.which("bash")


BASH_BIN = _find_bash()


def _to_bash_path(path: Path | str) -> str:
    s = str(path).replace("\\", "/")
    if os.name == "nt" and len(s) >= 2 and s[1] == ":":
        drive = s[0].lower()
        return f"/{drive}{s[2:]}"
    return s


def _run_bash(cmd: str, env: dict[str, str] | None = None) -> subprocess.CompletedProcess[str]:
    assert BASH_BIN is not None, "bash not available"
    merged_env = os.environ.copy()
    if env:
        merged_env.update(env)
    return subprocess.run(
        [BASH_BIN, "-c", cmd],
        cwd=ROOT_DIR,
        env=merged_env,
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        timeout=30,
    )


def _run_sourced(snippet: str, env: dict[str, str] | None = None) -> subprocess.CompletedProcess[str]:
    script_p = _to_bash_path(PREPARE_SCRIPT)
    full = f'export PREPARE_SERVER_SOURCE_ONLY=1\nsource "{script_p}"\n{snippet}'
    return _run_bash(full, env=env)


@unittest.skipIf(BASH_BIN is None, "bash is required")
class TestPrepareServerProductionReadiness(unittest.TestCase):
    def setUp(self) -> None:
        self._tmpdir = tempfile.TemporaryDirectory(prefix="prep_srv_test_")
        self.tmp = Path(self._tmpdir.name)

    def tearDown(self) -> None:
        self._tmpdir.cleanup()

    def test_syntax_check(self) -> None:
        res = _run_bash(f'bash -n "{_to_bash_path(PREPARE_SCRIPT)}"')
        self.assertEqual(res.returncode, 0, res.stderr)

    def test_help_flag(self) -> None:
        res = _run_bash(f'bash "{_to_bash_path(PREPARE_SCRIPT)}" --help')
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertIn("--dry-run", res.stdout)
        self.assertIn("--resume", res.stdout)
        self.assertIn("--non-interactive", res.stdout)
        self.assertIn("--state-file", res.stdout)

    def test_dry_run_non_interactive(self) -> None:
        state_file = self.tmp / "state.env"
        res = _run_bash(
            f'bash "{_to_bash_path(PREPARE_SCRIPT)}" '
            f'--dry-run --non-interactive --ssh-port 2222 --user ops_user '
            f'--skip-upgrade --skip-optimize --no-ufw --no-fail2ban --no-3xui '
            f'--enable-bbr-disable-ipv6 --state-file "{_to_bash_path(state_file)}"'
        )
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertIn("[dry-run]", res.stdout)
        self.assertIn("2222", res.stdout)
        self.assertIn("ops_user", res.stdout)
        self.assertFalse(state_file.exists(), "dry-run must not write state file")

    def test_invalid_cli_arguments_fail_fast(self) -> None:
        res_port = _run_bash(f'bash "{_to_bash_path(PREPARE_SCRIPT)}" --dry-run --non-interactive --ssh-port 21')
        self.assertNotEqual(res_port.returncode, 0)

        res_user = _run_bash(f'bash "{_to_bash_path(PREPARE_SCRIPT)}" --dry-run --non-interactive --user "BadUser!"')
        self.assertNotEqual(res_user.returncode, 0)

        res_unknown = _run_bash(f'bash "{_to_bash_path(PREPARE_SCRIPT)}" --totally-unknown-flag')
        self.assertEqual(res_unknown.returncode, 2)

    def test_validators(self) -> None:
        self.assertEqual(_run_sourced('validate_password "Str0ng!Password12"').returncode, 0)
        self.assertNotEqual(_run_sourced('validate_password "weak"').returncode, 0)
        self.assertNotEqual(_run_sourced('validate_password "alllowercase123!"').returncode, 0)

        self.assertEqual(_run_sourced('validate_username "ops_user-1"').returncode, 0)
        self.assertNotEqual(_run_sourced('validate_username "BadUser"').returncode, 0)
        self.assertNotEqual(_run_sourced('validate_username "1starts_digit"').returncode, 0)

        self.assertEqual(_run_sourced('validate_port "22"').returncode, 0)
        self.assertEqual(_run_sourced('validate_port "65535"').returncode, 0)
        self.assertNotEqual(_run_sourced('validate_port "21"').returncode, 0)
        self.assertNotEqual(_run_sourced('validate_port "70000"').returncode, 0)

    def test_ssh_pubkey_validation_rejects_garbage_and_missing_file(self) -> None:
        res_garbage = _run_sourced('resolve_ssh_pubkey_input "hello world not a key"')
        self.assertNotEqual(res_garbage.returncode, 0)

        res_missing = _run_sourced('resolve_ssh_pubkey_input "/nonexistent/path/id_ed25519.pub"')
        self.assertNotEqual(res_missing.returncode, 0)

        res_inject = _run_sourced(
            'validate_ssh_pubkey "$(printf "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMockKeyData1234567890\\ncommand=evil")"'
        )
        self.assertNotEqual(res_inject.returncode, 0)

    def test_ssh_pubkey_validation_accepts_real_ed25519_key(self) -> None:
        if not shutil.which("ssh-keygen") and not (
            os.name == "nt" and Path(r"C:\Program Files\Git\usr\bin\ssh-keygen.exe").is_file()
        ):
            self.skipTest("ssh-keygen not available")
        key_path = self.tmp / "id_ed25519"
        kp = _to_bash_path(key_path)
        res = _run_sourced(
            f'ssh-keygen -t ed25519 -f "{kp}" -N "" -q\n'
            f'resolve_ssh_pubkey_input "{kp}.pub"'
        )
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertIn("ssh-ed25519 ", res.stdout)

    def test_state_persistence_and_resume_helpers(self) -> None:
        state_file = _to_bash_path(self.tmp / "prepare.state")
        res_save = _run_sourced(
            f'STATE_FILE="{state_file}"\n'
            'DO_UPGRADE=1\n'
            'DO_OPTIMIZE=0\n'
            'USER_NAME="alice"\n'
            'SSH_PORT="2222"\n'
            'DO_UFW=0\n'
            'mark_step_done "packages"\n'
            'mark_step_done "upgrade"\n'
        )
        self.assertEqual(res_save.returncode, 0, res_save.stderr)

        content = (self.tmp / "prepare.state").read_text(encoding="utf-8")
        self.assertIn("COMPLETED_STEPS=", content)
        self.assertIn("packages", content)
        self.assertIn("upgrade", content)
        self.assertIn("alice", content)
        self.assertIn("2222", content)
        self.assertNotIn("password=", content.lower())

        res_load = _run_sourced(
            f'STATE_FILE="{state_file}"\n'
            'UFW_PORTS="80/tcp,443/tcp,443/udp,8443/udp,8444/udp"\n'
            'load_state\n'
            'is_step_done "packages" && echo "PKG_DONE"\n'
            'is_step_done "ssh_hardening" && echo "SSH_DONE" || echo "SSH_PENDING"\n'
            'echo "USER=$USER_NAME"\n'
            'echo "PORT=$SSH_PORT"\n'
        )
        self.assertEqual(res_load.returncode, 0, res_load.stderr)
        self.assertIn("PKG_DONE", res_load.stdout)
        self.assertIn("SSH_PENDING", res_load.stdout)
        self.assertIn("USER=alice", res_load.stdout)
        self.assertIn("PORT=2222", res_load.stdout)

    def test_static_safety_regressions(self) -> None:
        script_text = PREPARE_SCRIPT.read_text(encoding="utf-8")
        opt_text = OPTIMIZE_SRC.read_text(encoding="utf-8")

        # 1. optimize.sh must not mask getty@tty1 or purge g++/linux-headers unconditionally
        useless_block = opt_text.split("useless_services=(")[1].split(")")[0]
        self.assertNotIn("getty@tty1", useless_block)
        self.assertIn("OPTIMIZE_AGGRESSIVE", opt_text)

        # 2. prepare-server.sh must not hardcode misleading final summary statuses
        self.assertNotIn('echo "IPv6: отключён (System + UFW)"', script_text)
        self.assertNotIn('echo "BBR: активирован"', script_text)
        self.assertNotIn('echo "Fail2ban: активен"', script_text)

        # 3. 3x-ui download must use curl -fsSL with timeouts, retry, shebang and optional SHA256 check
        self.assertIn("curl -fsSL --connect-timeout 15 --max-time 120 --retry 3", script_text)
        self.assertIn("XUI_INSTALL_SHA256", script_text)

        # 4. Zapret must refuse to create unit when /usr/local/bin/nfqws is missing
        self.assertIn("Создание systemd unit пропущено", script_text)

        # 5. Current SSH port detection & atomic rollback must be present
        self.assertIn("detect_current_ssh_port", script_text)
        self.assertIn("rollback_ssh", script_text)


if __name__ == "__main__":
    unittest.main()
