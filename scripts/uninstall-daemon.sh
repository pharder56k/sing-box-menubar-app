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

# Anti-blackhole guarantee: unconditionally disable macOS HTTP/HTTPS/SOCKS system proxies
# across all active network services so uninstalling can never leave a dead 127.0.0.1 proxy.
echo "==> Disabling macOS system HTTP/HTTPS/SOCKS proxies across active network services..."
if [[ -x "/usr/sbin/networksetup" ]]; then
    while IFS= read -r svc; do
        [[ -z "${svc}" ]] && continue
        [[ "${svc}" == "An asterisk (*)"* ]] && continue
        [[ "${svc}" == \** ]] && continue
        /usr/sbin/networksetup -setwebproxystate "${svc}" off >/dev/null 2>&1 || true
        /usr/sbin/networksetup -setsecurewebproxystate "${svc}" off >/dev/null 2>&1 || true
        /usr/sbin/networksetup -setsocksfirewallproxystate "${svc}" off >/dev/null 2>&1 || true
    done < <(/usr/sbin/networksetup -listallnetworkservices 2>/dev/null || true)
fi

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
