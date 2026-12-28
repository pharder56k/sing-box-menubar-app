#!/usr/bin/env bash
set -euo pipefail

# Installs the privileged SingBoxHelper LaunchDaemon for Phase 2 bare-metal sing-box control.
# Security model:
#   - No passwordless sudoers.
#   - Root LaunchDaemon listens on /var/run/com.harder.sing-box-helper.sock (umask 0177, chmod 0600,
#     owned by allowed UID) and enforces LOCAL_PEERCRED UID check on every connection.
#   - Explicit WorkingDirectory set to /Library/Application Support/sing-box-menubar/core.
#   - backups/ directory restricted to 0700 (root:wheel), config.json remains root:wheel 0600.
#   - Never kills GUI.for.SingBox or running sing-box silently; warns clearly during preflight.

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LABEL="com.harder.sing-box-daemon"
PLIST_PATH="/Library/LaunchDaemons/${LABEL}.plist"
BASE_DIR="/Library/Application Support/sing-box-menubar"
HELPER_INSTALL_DIR="${BASE_DIR}/bin"
HELPER_DEST="${HELPER_INSTALL_DIR}/SingBoxHelper"
CORE_DIR="${BASE_DIR}/core"
SOCKET_PATH="/var/run/com.harder.sing-box-helper.sock"
LOG_DIR="/var/log/sing-box-menubar"

HELPER_BIN=""
CORE_BIN=""
ALLOWED_UID="${SUDO_UID:-}"

usage() {
    cat <<EOF
Usage: sudo $0 [options]

Options:
  --helper-bin <path>    Path to built SingBoxHelper binary (auto-detected if omitted)
  --core-bin <path>      Optional path to sing-box binary to copy into ${CORE_DIR}/bin/sing-box
  --allowed-uid <uid>    macOS UID permitted to access the helper socket (defaults to \$SUDO_UID)
  -h, --help             Show this help
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --helper-bin)
            HELPER_BIN="$2"
            shift 2
            ;;
        --core-bin)
            CORE_BIN="$2"
            shift 2
            ;;
        --allowed-uid)
            ALLOWED_UID="$2"
            shift 2
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "ERROR: Unknown option: $1" >&2
            usage >&2
            exit 1
            ;;
    esac
done

if [[ "$(id -u)" -ne 0 ]]; then
    echo "ERROR: This script must be run with sudo/root privileges." >&2
    exit 1
fi

if [[ -z "${ALLOWED_UID}" || ! "${ALLOWED_UID}" =~ ^[0-9]+$ ]]; then
    echo "ERROR: Could not determine non-root --allowed-uid (run via sudo or pass --allowed-uid <uid>)." >&2
    exit 1
fi

# Auto-detect SingBoxHelper binary if not explicitly provided.
if [[ -z "${HELPER_BIN}" ]]; then
    for candidate in \
        "${ROOT_DIR}/dist/SingBoxMenuBar.app/Contents/MacOS/SingBoxHelper" \
        "${ROOT_DIR}/.build/release/SingBoxHelper" \
        "${ROOT_DIR}/.build/debug/SingBoxHelper"
    do
        if [[ -x "${candidate}" ]]; then
            HELPER_BIN="${candidate}"
            break
        fi
    done
fi

if [[ -z "${HELPER_BIN}" || ! -x "${HELPER_BIN}" ]]; then
    echo "ERROR: SingBoxHelper executable not found. Run ./scripts/package-app.sh or swift build -c release first." >&2
    exit 1
fi

echo "==> Preflight conflict check (read-only, nothing will be killed)..."
CONFLICT_PIDS="$(ps -Ao pid=,comm= | awk '{ n=$2; sub(/^.*\//, "", n); if (n == "sing-box" || n ~ /^sing-box-/) print $1 }' | tr '\n' ' ' | sed 's/[[:space:]]*$//')"
if [[ -n "${CONFLICT_PIDS}" ]]; then
    echo "WARNING: An existing sing-box process is currently running (PID: ${CONFLICT_PIDS})."
    echo "         SingBoxHelper will NOT kill it and will refuse to start a second TUN core until you exit GUI.for.SingBox."
fi
if pgrep -f "GUI.for.SingBox" >/dev/null 2>&1; then
    echo "WARNING: GUI.for.SingBox is currently running. Remember NOT to uninstall it until bare-metal mode is verified stable."
fi

echo "==> Preparing directories under ${BASE_DIR}..."
mkdir -p "${HELPER_INSTALL_DIR}" "${CORE_DIR}/bin" "${CORE_DIR}/backups" "${LOG_DIR}"
chown root:wheel "${BASE_DIR}" "${HELPER_INSTALL_DIR}" "${CORE_DIR}" "${CORE_DIR}/bin" "${CORE_DIR}/backups" "${LOG_DIR}"
chmod 0755 "${BASE_DIR}" "${HELPER_INSTALL_DIR}" "${CORE_DIR}" "${CORE_DIR}/bin" "${LOG_DIR}"
chmod 0700 "${CORE_DIR}/backups"

echo "==> Installing SingBoxHelper -> ${HELPER_DEST}..."
install -o root -g wheel -m 0755 "${HELPER_BIN}" "${HELPER_DEST}"

if [[ -n "${CORE_BIN}" ]]; then
    if [[ ! -x "${CORE_BIN}" ]]; then
        echo "ERROR: --core-bin is not executable: ${CORE_BIN}" >&2
        exit 1
    fi
    if ! "${CORE_BIN}" version >/dev/null 2>&1; then
        echo "ERROR: --core-bin failed 'version'; refusing to install invalid sing-box binary." >&2
        exit 1
    fi
    DEST_CORE="${CORE_DIR}/bin/sing-box"
    CONFIG_PATH="${CORE_DIR}/config.json"
    if [[ -f "${CONFIG_PATH}" ]] && ! "${CORE_BIN}" check -D "${CORE_DIR}" -c "${CONFIG_PATH}"; then
        echo "ERROR: candidate sing-box rejected ${CONFIG_PATH}; refusing to replace installed core." >&2
        exit 1
    fi

    TS="$(date +%Y%m%d-%H%M%S)"
    TMP_CORE="${CORE_DIR}/bin/.sing-box.new.${TS}.$$"
    BACKUP_CORE=""
    if [[ -f "${DEST_CORE}" ]]; then
        BACKUP_CORE="${CORE_DIR}/backups/sing-box-preinstall-${TS}"
        cp "${DEST_CORE}" "${BACKUP_CORE}"
        chown root:wheel "${BACKUP_CORE}"
        chmod 0755 "${BACKUP_CORE}"
        echo "    Backed up existing sing-box binary to ${BACKUP_CORE}"
    fi

    rollback_core() {
        if [[ -n "${BACKUP_CORE}" && -f "${BACKUP_CORE}" ]]; then
            cp "${BACKUP_CORE}" "${DEST_CORE}.rollback.$$"
            chown root:wheel "${DEST_CORE}.rollback.$$"
            chmod 0755 "${DEST_CORE}.rollback.$$"
            mv -f "${DEST_CORE}.rollback.$$" "${DEST_CORE}"
        else
            rm -f "${DEST_CORE}"
        fi
    }
    if ! install -o root -g wheel -m 0755 "${CORE_BIN}" "${TMP_CORE}"; then
        rm -f "${TMP_CORE}"
        echo "ERROR: failed to stage candidate core." >&2
        exit 1
    fi
    if ! mv -f "${TMP_CORE}" "${DEST_CORE}"; then
        rm -f "${TMP_CORE}"
        echo "ERROR: failed to atomically replace core." >&2
        exit 1
    fi
    if ! "${DEST_CORE}" version >/dev/null 2>&1; then
        echo "ERROR: installed core failed verification; rolling back." >&2
        rollback_core
        exit 1
    fi
    echo "    Installed sing-box core -> ${DEST_CORE}"
fi

if [[ -f "${PLIST_PATH}" ]]; then
    TS="$(date +%Y%m%d-%H%M%S)"
    cp "${PLIST_PATH}" "${CORE_DIR}/backups/${LABEL}.plist-${TS}"
    chown root:wheel "${CORE_DIR}/backups/${LABEL}.plist-${TS}"
    chmod 0600 "${CORE_DIR}/backups/${LABEL}.plist-${TS}"
    echo "==> Backed up existing LaunchDaemon plist to ${CORE_DIR}/backups/${LABEL}.plist-${TS}"
fi

echo "==> Writing ${PLIST_PATH} (allowed UID: ${ALLOWED_UID})..."
cat > "${PLIST_PATH}" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>${LABEL}</string>
    <key>ProgramArguments</key>
    <array>
        <string>${HELPER_DEST}</string>
        <string>--core-dir</string>
        <string>${CORE_DIR}</string>
        <string>--core-log-path</string>
        <string>${LOG_DIR}/sing-box.log</string>
        <string>--socket-path</string>
        <string>${SOCKET_PATH}</string>
        <string>--allowed-uid</string>
        <string>${ALLOWED_UID}</string>
    </array>
    <key>WorkingDirectory</key>
    <string>${CORE_DIR}</string>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <key>StandardOutPath</key>
    <string>${LOG_DIR}/helper.stdout.log</string>
    <key>StandardErrorPath</key>
    <string>${LOG_DIR}/helper.stderr.log</string>
</dict>
</plist>
EOF

chown root:wheel "${PLIST_PATH}"
chmod 0644 "${PLIST_PATH}"

echo "==> Bootstrapping LaunchDaemon ${LABEL}..."
launchctl bootout "system/${LABEL}" >/dev/null 2>&1 || true

# Wait up to ~5s (0.3s cadence) for launchd to finish tearing down any previous service
# so launchctl bootstrap does not race into "Bootstrap failed: 5: Input/output error".
for _ in $(seq 1 17); do
    if ! launchctl print "system/${LABEL}" >/dev/null 2>&1; then
        break
    fi
    sleep 0.3
done

# Remove any orphaned Unix socket only when no SingBoxHelper process is holding it.
if [[ -S "${SOCKET_PATH}" || -e "${SOCKET_PATH}" ]] && ! pgrep -f "${HELPER_DEST}" >/dev/null 2>&1; then
    rm -f "${SOCKET_PATH}"
fi

# Ensure service is enabled in the system domain before bootstrapping.
launchctl enable "system/${LABEL}" >/dev/null 2>&1 || true

BOOTSTRAP_OK=0
for attempt in 1 2 3 4 5; do
    if launchctl bootstrap system "${PLIST_PATH}"; then
        BOOTSTRAP_OK=1
        break
    fi
    if [[ "${attempt}" -lt 5 ]]; then
        echo "    launchctl bootstrap attempt ${attempt}/5 failed; cleaning up and retrying..." >&2
        launchctl bootout "system/${LABEL}" >/dev/null 2>&1 || true
        sleep 0.8
    fi
done

if [[ "${BOOTSTRAP_OK}" -ne 1 ]]; then
    echo "ERROR: Failed to bootstrap LaunchDaemon ${LABEL} after 5 attempts." >&2
    exit 1
fi

launchctl kickstart -k "system/${LABEL}" >/dev/null 2>&1 || true

SOCKET_READY=0
for _ in $(seq 1 20); do
    if [[ -S "${SOCKET_PATH}" ]]; then
        SOCKET_READY=1
        break
    fi
    sleep 0.25
done

if [[ "${SOCKET_READY}" -eq 1 ]]; then
    echo "==> Success! Helper socket is live at ${SOCKET_PATH}"
    ls -l "${SOCKET_PATH}"
else
    echo "WARNING: LaunchDaemon bootstrapped, but ${SOCKET_PATH} is not visible yet. Check ${LOG_DIR}/helper.stderr.log" >&2
fi

echo ""
echo "Next steps:"
echo "  1. Ensure ${CORE_DIR}/bin/sing-box and ${CORE_DIR}/config.json (root:wheel 0600) are staged."
echo "  2. Quit GUI.for.SingBox (verify no 'sing-box' or 'sing-box-*' PID remains)."
echo "  3. Start bare-metal sing-box from SingBoxMenuBar (power button or right-click menu)."
