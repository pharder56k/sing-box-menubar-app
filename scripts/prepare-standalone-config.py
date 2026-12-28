#!/usr/bin/env python3
"""Prepare a standalone bare-metal sing-box config.json from an existing config.

Safety guarantees:
- NEVER modifies the --source file in place.
- Enforces loopback-only API binding (default 127.0.0.1:20124).
- Generates a cryptographically strong random Bearer secret via `secrets.token_urlsafe(32)`.
- Writes target config.json atomically with mode 0600 (and root:wheel when run as root),
  backing up any existing target first.
- Stores secrets into macOS Keychain via `/usr/bin/security -i` over stdin (NEVER `-w secret`
  in CLI argv), automatically targeting the desktop user's session via `launchctl asuser` when
  invoked under `sudo`.
- NEVER prints the generated secret to stdout unless `--print-secret` is explicitly passed.
"""

from __future__ import annotations

import argparse
import copy
import datetime
import json
import os
import secrets
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path
from typing import Any, Tuple

DEFAULT_OUTPUT_DIR = "/Library/Application Support/sing-box-menubar/core"
DEFAULT_LISTEN = "127.0.0.1:20124"
KEYCHAIN_SERVICE = "com.harder.sing-box-menubar"
KEYCHAIN_ACCOUNT = "api-bearer-secret"
ALLOWED_LOOPBACK_HOSTS = {"127.0.0.1", "localhost", "::1"}


def parse_loopback_listen(raw: str) -> Tuple[str, int]:
    cleaned = raw.strip()
    if cleaned.startswith("["):
        end_bracket = cleaned.find("]")
        if end_bracket == -1 or end_bracket + 1 >= len(cleaned) or cleaned[end_bracket + 1] != ":":
            raise ValueError(f"Invalid IPv6 listen address: {raw}")
        host = cleaned[1:end_bracket].lower()
        port_str = cleaned[end_bracket + 2 :]
    else:
        if ":" not in cleaned:
            raise ValueError(f"Listen address must include host:port, got: {raw}")
        host, port_str = cleaned.rsplit(":", 1)
        host = host.lower()

    if host not in ALLOWED_LOOPBACK_HOSTS:
        raise ValueError(
            f"Security refusal: API listen host '{host}' is not loopback "
            f"(allowed: 127.0.0.1, localhost, ::1)."
        )

    try:
        port = int(port_str)
    except ValueError as exc:
        raise ValueError(f"Invalid listen port '{port_str}'") from exc

    if not (1 <= port <= 65535):
        raise ValueError(f"Listen port out of range (1-65535): {port}")

    return host, port


def transform_config(
    source_config: dict[str, Any],
    listen_host: str,
    listen_port: int,
    secret: str,
    drop_clash_api: bool = True,
) -> dict[str, Any]:
    cfg = copy.deepcopy(source_config)

    experimental = cfg.get("experimental")
    if not isinstance(experimental, dict):
        experimental = {}
        cfg["experimental"] = experimental

    if "clash_api" in experimental:
        # Legacy external_controller is not allowed even when the caller chose
        # to keep loopback Clash compatibility; all local APIs remain local-only.
        experimental.pop("clash_api", None)

    cache_file = experimental.get("cache_file")
    if not isinstance(cache_file, dict):
        cache_file = {}
    cache_file["enabled"] = True
    cache_file["path"] = "cache.db"
    experimental["cache_file"] = cache_file
    if not experimental:
        cfg.pop("experimental", None)

    services = cfg.get("services")
    if not isinstance(services, list):
        services = []
        cfg["services"] = services

    # Discard every source API service before adding exactly one normalized
    # local API. This avoids leaving a secondary public listener or secret.
    services = [entry for entry in services if not (isinstance(entry, dict) and entry.get("type") == "api")]
    api_service: dict[str, Any] = {"type": "api", "tag": "local-api"}
    services.append(api_service)
    cfg["services"] = services
    api_service["listen"] = listen_host
    api_service["listen_port"] = listen_port
    api_service["secret"] = secret

    dashboard = api_service.get("dashboard")
    if not isinstance(dashboard, dict):
        dashboard = {}
    dashboard["enabled"] = True
    dashboard.setdefault("update_interval", "1d")
    api_service["dashboard"] = dashboard

    # A legacy external controller is another API listener; strip it if
    # non-loopback, and fail closed when explicitly preserving Clash API.
    experimental = cfg.get("experimental")
    if isinstance(experimental, dict):
        clash = experimental.get("clash_api")
        if isinstance(clash, dict):
            controller = clash.get("external_controller")
            if controller and not is_loopback_controller(str(controller)):
                experimental.pop("clash_api", None)
            if not experimental:
                cfg.pop("experimental", None)
    assert_loopback_config(cfg)
    return cfg


def is_loopback_controller(raw: str) -> bool:
    value = raw.strip().lower()
    if value.startswith("[") and "]" in value:
        host = value[1:value.index("]")]
    else:
        host = value.rsplit(":", 1)[0] if ":" in value else value
    return host in ALLOWED_LOOPBACK_HOSTS


def assert_loopback_config(cfg: dict[str, Any]) -> None:
    services = cfg.get("services", [])
    if not isinstance(services, list):
        raise ValueError("Security refusal: services must be an array.")
    for service in services:
        if isinstance(service, dict) and service.get("type") == "api":
            host = str(service.get("listen_host", service.get("listen", ""))).strip().lower()
            if host not in ALLOWED_LOOPBACK_HOSTS:
                raise ValueError(f"Security refusal: non-loopback API listen host '{host}'.")
    experimental = cfg.get("experimental")
    clash = experimental.get("clash_api") if isinstance(experimental, dict) else None
    if isinstance(clash, dict) and clash.get("external_controller") and not is_loopback_controller(str(clash["external_controller"])):
        raise ValueError("Security refusal: non-loopback experimental.clash_api.external_controller.")


def write_secure_json(target_path: Path, data: dict[str, Any], sing_box_bin: str | None = None) -> None:
    target_path.parent.mkdir(parents=True, exist_ok=True)
    serialized = json.dumps(data, ensure_ascii=False, indent=2) + "\n"

    fd, tmp_name = tempfile.mkstemp(prefix=".config.json.tmp.", dir=str(target_path.parent))
    tmp_path = Path(tmp_name)
    try:
        os.chmod(tmp_path, 0o600)
        if os.geteuid() == 0:
            os.chown(tmp_path, 0, 0)
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            handle.write(serialized)
            handle.flush()
            os.fsync(handle.fileno())
        os.chmod(tmp_path, 0o600)
        if os.geteuid() == 0:
            os.chown(tmp_path, 0, 0)
        if sing_box_bin:
            if not os.path.isfile(sing_box_bin) or not os.access(sing_box_bin, os.X_OK):
                raise RuntimeError(f"sing-box executable is not executable: {sing_box_bin}")
            check = subprocess.run(
                [sing_box_bin, "check", "-c", str(tmp_path)],
                capture_output=True,
                text=True,
                check=False,
            )
            if check.returncode != 0:
                detail = (check.stderr or check.stdout).strip()
                raise RuntimeError(f"sing-box check rejected generated config: {detail}")
        os.replace(tmp_path, target_path)
        os.chmod(target_path, 0o600)
        if os.geteuid() == 0:
            os.chown(target_path, 0, 0)
    except Exception:
        if tmp_path.exists():
            tmp_path.unlink(missing_ok=True)
        raise


def build_keychain_command_and_stdin(
    secret: str,
    service: str,
    account: str,
    euid: int | None = None,
    sudo_uid: str | None = None,
    sudo_user: str | None = None,
) -> Tuple[list[str], str]:
    """Builds the `/usr/bin/security -i` invocation and stdin script.

    - Never passes the secret in CLI argv (prevents leakage via `ps`).
    - When run as root via `sudo`, targets the desktop user's Aqua session via `launchctl asuser`.
    """
    if euid is None:
        euid = os.geteuid()
    if sudo_uid is None:
        sudo_uid = os.environ.get("SUDO_UID")
    if sudo_user is None:
        sudo_user = os.environ.get("SUDO_USER")

    if any(ch in secret for ch in ('"', "\n", "\r", "\\", "\0")):
        raise ValueError("Secret contains disallowed characters for interactive security stdin.")
    if any(ch in service + account for ch in ('"', "\n", "\r", "\\", "\0")):
        raise ValueError("Keychain service/account contains disallowed characters.")

    if euid == 0:
        if not sudo_uid or not sudo_user or not sudo_uid.isdigit():
            raise RuntimeError(
                "Running --store-keychain as root requires SUDO_UID and SUDO_USER so the secret is stored "
                "in the desktop user's login Keychain instead of root's System Keychain."
            )
        cmd = [
            "/bin/launchctl",
            "asuser",
            sudo_uid,
            "/usr/bin/sudo",
            "-u",
            sudo_user,
            "/usr/bin/security",
            "-i",
        ]
    else:
        cmd = ["/usr/bin/security", "-i"]

    stdin_script = f'add-generic-password -U -s "{service}" -a "{account}" -w "{secret}"\n'
    return cmd, stdin_script


def store_secret_in_keychain(
    secret: str,
    service: str,
    account: str,
    sudo_uid: str | None = None,
    sudo_user: str | None = None,
) -> None:
    cmd, stdin_script = build_keychain_command_and_stdin(
        secret=secret,
        service=service,
        account=account,
        sudo_uid=sudo_uid,
        sudo_user=sudo_user,
    )
    proc = subprocess.run(cmd, input=stdin_script, capture_output=True, text=True, check=False)
    if proc.returncode != 0:
        stderr_clean = proc.stderr.strip() or f"exit code {proc.returncode}"
        raise RuntimeError(f"Failed to store secret in macOS Keychain via security -i: {stderr_clean}")


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Safely migrate an existing sing-box config.json into a standalone Phase 2 core directory."
    )
    parser.add_argument(
        "--source",
        required=True,
        help="Path to existing sing-box config.json (read-only; NEVER modified in place).",
    )
    parser.add_argument(
        "--output-dir",
        default=DEFAULT_OUTPUT_DIR,
        help=f"Target standalone core directory (default: {DEFAULT_OUTPUT_DIR}).",
    )
    parser.add_argument(
        "--listen",
        default=DEFAULT_LISTEN,
        help=f"Loopback API listen host:port (default: {DEFAULT_LISTEN}).",
    )
    parser.add_argument(
        "--drop-clash-api",
        action=argparse.BooleanOptionalAction,
        default=True,
        help="Remove legacy experimental.clash_api (default: true).",
    )
    parser.add_argument(
        "--sing-box-bin",
        default=None,
        help="Optional sing-box executable to validate the generated config before replacement.",
    )
    parser.add_argument(
        "--store-keychain",
        action="store_true",
        help=f"Store the generated API secret into the desktop user's macOS Keychain ({KEYCHAIN_SERVICE}/{KEYCHAIN_ACCOUNT}) via security -i stdin.",
    )
    parser.add_argument(
        "--target-uid",
        default=None,
        help="Optional macOS UID for --store-keychain when invoked as root (defaults to $SUDO_UID).",
    )
    parser.add_argument(
        "--target-user",
        default=None,
        help="Optional macOS username for --store-keychain when invoked as root (defaults to $SUDO_USER).",
    )
    parser.add_argument(
        "--print-secret",
        action="store_true",
        help="Explicitly print the generated API secret to stdout (disabled by default for safety).",
    )
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="Validate and report planned changes without writing files.",
    )
    args = parser.parse_args(argv)

    source_path = Path(args.source).expanduser().resolve()
    output_dir = Path(args.output_dir).expanduser().resolve()
    target_path = output_dir / "config.json"

    if not source_path.is_file():
        print(f"ERROR: Source config file not found: {source_path}", file=sys.stderr)
        return 1

    if source_path == target_path:
        print("ERROR: --output-dir/config.json must not point to the same file as --source.", file=sys.stderr)
        return 1

    try:
        listen_host, listen_port = parse_loopback_listen(args.listen)
    except ValueError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1

    try:
        raw_text = source_path.read_text(encoding="utf-8")
        source_json = json.loads(raw_text)
        if not isinstance(source_json, dict):
            raise ValueError("Root JSON value must be an object.")
    except Exception as exc:
        print(f"ERROR: Failed to parse source JSON ({source_path}): {exc}", file=sys.stderr)
        return 1

    generated_secret = secrets.token_urlsafe(32)
    transformed = transform_config(
        source_config=source_json,
        listen_host=listen_host,
        listen_port=listen_port,
        secret=generated_secret,
        drop_clash_api=args.drop_clash_api,
    )
    assert_loopback_config(transformed)

    if args.dry_run:
        print(f"[dry-run] Source (untouched): {source_path}")
        print(f"[dry-run] Target config:      {target_path} (mode 0600)")
        print(f"[dry-run] API service:        {listen_host}:{listen_port} (dashboard enabled)")
        print(f"[dry-run] cache_file:         enabled=true, path=cache.db")
        print(f"[dry-run] drop_clash_api:     {args.drop_clash_api}")
        return 0

    output_dir.mkdir(parents=True, exist_ok=True)
    (output_dir / "bin").mkdir(parents=True, exist_ok=True)
    backups_dir = output_dir / "backups"
    backups_dir.mkdir(parents=True, exist_ok=True)
    os.chmod(backups_dir, 0o700)
    if os.geteuid() == 0:
        os.chown(output_dir, 0, 0)
        os.chown(output_dir / "bin", 0, 0)
        os.chown(backups_dir, 0, 0)

    if target_path.exists():
        ts = datetime.datetime.now().strftime("%Y%m%d-%H%M%S")
        backup_path = backups_dir / f"config.json-{ts}"
        shutil.copy(target_path, backup_path)
        os.chmod(backup_path, 0o600)
        if os.geteuid() == 0:
            os.chown(backup_path, 0, 0)
        print(f"Backed up existing target config to: {backup_path}")

    sing_box_bin = args.sing_box_bin or shutil.which("sing-box")
    write_secure_json(target_path, transformed, sing_box_bin=sing_box_bin)
    owner_label = "root:wheel 0600" if os.geteuid() == 0 else "0600"
    print(f"Wrote standalone config ({owner_label}): {target_path}")
    print(f"API endpoint configured:        http://{listen_host}:{listen_port} (dashboard enabled)")
    print("Source config untouched:        " + str(source_path))

    if args.store_keychain:
        store_secret_in_keychain(
            generated_secret,
            KEYCHAIN_SERVICE,
            KEYCHAIN_ACCOUNT,
            sudo_uid=args.target_uid,
            sudo_user=args.target_user,
        )
        print(f"Stored API Bearer secret in macOS Keychain ({KEYCHAIN_SERVICE}/{KEYCHAIN_ACCOUNT}) via security -i stdin.")
        print(
            "Note: Because SingBoxMenuBar.app is ad-hoc signed, macOS Keychain may prompt once when the app first reads "
            "the CLI-created item (choose 'Always Allow', or save/update the secret anytime inside Settings -> 连接与密钥)."
        )

    if args.print_secret:
        print(f"GENERATED_API_SECRET={generated_secret}")
    elif not args.store_keychain:
        print(
            "Note: API Bearer secret was written only to the 0600 config.json and not printed. "
            "Re-run with --store-keychain or import it into SingBoxMenuBar Settings -> 连接与密钥."
        )

    return 0


if __name__ == "__main__":
    sys.exit(main())
