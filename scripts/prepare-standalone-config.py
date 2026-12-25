#!/usr/bin/env python3
"""Prepare a standalone bare-metal sing-box config.json from an existing config.

Safety guarantees:
- NEVER modifies the --source file in place.
- Enforces loopback-only API binding (default 127.0.0.1:20124).
- Generates a cryptographically strong random Bearer secret via `secrets.token_urlsafe(32)`.
- Writes target config.json atomically with mode 0600 (backing up any existing target first).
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
        # IPv6 bracket form: [::1]:20124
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

    # 1. Experimental section: drop legacy clash_api (default) and enforce cache_file.
    experimental = cfg.get("experimental")
    if not isinstance(experimental, dict):
        experimental = {}
        cfg["experimental"] = experimental

    if drop_clash_api and "clash_api" in experimental:
        del experimental["clash_api"]

    cache_file = experimental.get("cache_file")
    if not isinstance(cache_file, dict):
        cache_file = {}
    cache_file["enabled"] = True
    cache_file["path"] = "cache.db"
    experimental["cache_file"] = cache_file

    # 2. Services section: enforce sing-box 1.14 native `type: "api"` on loopback.
    services = cfg.get("services")
    if not isinstance(services, list):
        services = []
        cfg["services"] = services

    api_service: dict[str, Any] | None = None
    for entry in services:
        if isinstance(entry, dict) and entry.get("type") == "api":
            api_service = entry
            break

    if api_service is None:
        api_service = {"type": "api", "tag": "local-api"}
        services.append(api_service)

    api_service["type"] = "api"
    api_service.setdefault("tag", "local-api")
    api_service["listen"] = listen_host
    api_service["listen_port"] = listen_port
    api_service["secret"] = secret

    dashboard = api_service.get("dashboard")
    if not isinstance(dashboard, dict):
        dashboard = {}
    dashboard["enabled"] = True
    dashboard.setdefault("update_interval", "1d")
    api_service["dashboard"] = dashboard

    return cfg


def write_secure_json(target_path: Path, data: dict[str, Any]) -> None:
    target_path.parent.mkdir(parents=True, exist_ok=True)
    serialized = json.dumps(data, ensure_ascii=False, indent=2) + "\n"

    fd, tmp_name = tempfile.mkstemp(prefix=".config.json.tmp.", dir=str(target_path.parent))
    tmp_path = Path(tmp_name)
    try:
        os.chmod(tmp_path, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            handle.write(serialized)
        os.chmod(tmp_path, 0o600)
        os.replace(tmp_path, target_path)
        os.chmod(target_path, 0o600)
    except Exception:
        if tmp_path.exists():
            tmp_path.unlink(missing_ok=True)
        raise


def store_secret_in_keychain(secret: str, service: str, account: str) -> None:
    cmd = [
        "/usr/bin/security",
        "add-generic-password",
        "-U",
        "-s",
        service,
        "-a",
        account,
        "-w",
        secret,
    ]
    proc = subprocess.run(cmd, capture_output=True, text=True, check=False)
    if proc.returncode != 0:
        raise RuntimeError(f"Failed to store secret in macOS Keychain: {proc.stderr.strip()}")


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
        "--store-keychain",
        action="store_true",
        help=f"Store the generated API secret directly into macOS Keychain ({KEYCHAIN_SERVICE}/{KEYCHAIN_ACCOUNT}).",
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

    if target_path.exists():
        ts = datetime.datetime.now().strftime("%Y%m%d-%H%M%S")
        backup_path = backups_dir / f"config.json-{ts}"
        shutil.copy2(target_path, backup_path)
        os.chmod(backup_path, 0o600)
        print(f"Backed up existing target config to: {backup_path}")

    write_secure_json(target_path, transformed)
    print(f"Wrote standalone config (0600): {target_path}")
    print(f"API endpoint configured:        http://{listen_host}:{listen_port} (dashboard enabled)")
    print("Source config untouched:        " + str(source_path))

    if args.store_keychain:
        store_secret_in_keychain(generated_secret, KEYCHAIN_SERVICE, KEYCHAIN_ACCOUNT)
        print(f"Stored API Bearer secret in macOS Keychain ({KEYCHAIN_SERVICE}/{KEYCHAIN_ACCOUNT}).")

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
