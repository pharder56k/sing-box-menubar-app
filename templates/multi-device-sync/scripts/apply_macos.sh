#!/usr/bin/env bash
set -euo pipefail

# Safely compile macOS sing-box config using this Mac's own Keychain API secret,
# back up current /Library/Application Support/sing-box-menubar/core/config.json,
# validate with `sing-box check`, install atomically (root:wheel 0600), and restart via SingBoxHelper.

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CORE_DIR="/Library/Application Support/sing-box-menubar/core"
CORE_BIN="${CORE_DIR}/bin/sing-box"
TARGET_CFG="${CORE_DIR}/config.json"
BACKUP_DIR="${CORE_DIR}/backups"
SOCKET_PATH="/var/run/com.harder.sing-box-helper.sock"

if [[ "${EUID}" -eq 0 ]]; then
  echo "Run this script as your regular macOS user (it reads your login Keychain and prompts sudo only for the atomic root install)." >&2
  exit 1
fi

if [[ ! -x "${CORE_BIN}" ]]; then
  echo "ERROR: managed sing-box core not found at ${CORE_BIN}" >&2
  exit 1
fi

echo "==> Reading this Mac's API secret from macOS Keychain (never printed)..."
API_SECRET="$(security find-generic-password -s com.harder.sing-box-menubar -a api-bearer-secret -w 2>/dev/null || true)"
if [[ -z "${API_SECRET}" ]]; then
  echo "ERROR: Keychain secret com.harder.sing-box-menubar/api-bearer-secret not found." >&2
  exit 1
fi

echo "==> Building & checking macos config..."
SINGBOX_API_SECRET="${API_SECRET}" python3 "${ROOT_DIR}/scripts/build_all.py" \
  --targets macos \
  --sing-box "${CORE_BIN}" \
  --api-secret-env SINGBOX_API_SECRET
unset API_SECRET

BUILT_CFG="${ROOT_DIR}/out/sing-box-macos.json"
TS="$(date '+%Y%m%d-%H%M%S')"

echo "==> Backing up current config and installing atomically (root:wheel 0600)..."
sudo bash -c "
  set -euo pipefail
  mkdir -p '${BACKUP_DIR}'
  chmod 700 '${BACKUP_DIR}'
  if [[ -f '${TARGET_CFG}' ]]; then
    cp '${TARGET_CFG}' '${BACKUP_DIR}/config.json-${TS}'
    chmod 600 '${BACKUP_DIR}/config.json-${TS}'
  fi
  install -o root -g wheel -m 600 '${BUILT_CFG}' '${TARGET_CFG}.tmp'
  mv -f '${TARGET_CFG}.tmp' '${TARGET_CFG}'
"

if [[ -S "${SOCKET_PATH}" ]]; then
  echo "==> Restarting managed sing-box core via SingBoxHelper..."
  python3 -c '
import socket, json
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.settimeout(25)
s.connect("/var/run/com.harder.sing-box-helper.sock")
s.sendall(b"{\"command\":\"restart\"}\n")
resp = json.loads(s.recv(65536).decode())
s.close()
print("Helper restart:", resp.get("ok"), resp.get("message"))
if not resp.get("ok"):
    raise SystemExit(1)
'
else
  echo "INFO: SingBoxHelper socket not found; config installed to ${TARGET_CFG}."
fi
