#!/usr/bin/env bash
set -euo pipefail

# Cleanly uninstalls the SingBoxHelper LaunchDaemon while keeping user config & backups intact.

LABEL="com.harder.sing-box-daemon"
PLIST_PATH="/Library/LaunchDaemons/${LABEL}.plist"
BASE_DIR="/Library/Application Support/sing-box-menubar"
HELPER_DEST="${BASE_DIR}/bin/SingBoxHelper"
CORE_DIR="${BASE_DIR}/core"
SOCKET_PATH="/var/run/com.harder.sing-box-helper.sock"

if [[ "$(id -u)" -ne 0 ]]; then
    echo "ERROR: This script must be run with sudo/root privileges." >&2
    exit 1
fi

echo "==> Booting out LaunchDaemon ${LABEL}..."
launchctl bootout "system/${LABEL}" >/dev/null 2>&1 || true

if [[ -f "${PLIST_PATH}" ]]; then
    echo "==> Removing ${PLIST_PATH}..."
    rm -f "${PLIST_PATH}"
fi

if [[ -f "${HELPER_DEST}" ]]; then
    echo "==> Removing ${HELPER_DEST}..."
    rm -f "${HELPER_DEST}"
fi

if [[ -S "${SOCKET_PATH}" || -e "${SOCKET_PATH}" ]]; then
    echo "==> Removing socket ${SOCKET_PATH}..."
    rm -f "${SOCKET_PATH}"
fi

echo "==> Done! LaunchDaemon uninstalled."
echo "    Preserved user config, binaries, and backups under: ${CORE_DIR}"
