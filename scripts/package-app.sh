#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="SingBoxMenuBar"
HELPER_NAME="SingBoxHelper"
BUNDLE_ID="com.harder.sing-box-menubar"

# Marketing version: override with $VERSION, otherwise read the canonical VERSION file.
APP_VERSION="${VERSION:-}"
if [[ -z "${APP_VERSION}" ]]; then
    if [[ -f "${ROOT_DIR}/VERSION" ]]; then
        APP_VERSION="$(tr -d '[:space:]' < "${ROOT_DIR}/VERSION")"
    else
        echo "ERROR: VERSION file missing at ${ROOT_DIR}/VERSION (set \$VERSION to override)." >&2
        exit 1
    fi
fi
if [[ ! "${APP_VERSION}" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$ ]]; then
    echo "ERROR: Invalid version '${APP_VERSION}' (expected semver like 0.4.0)." >&2
    exit 1
fi

# Build number: override with $BUILD_NUMBER, otherwise derive from git commit count.
APP_BUILD_NUMBER="${BUILD_NUMBER:-}"
if [[ -z "${APP_BUILD_NUMBER}" ]]; then
    APP_BUILD_NUMBER="$(git -C "${ROOT_DIR}" rev-list --count HEAD 2>/dev/null || echo 0)"
fi

DIST_DIR="${ROOT_DIR}/dist"
APP_BUNDLE="${DIST_DIR}/${APP_NAME}.app"
DMG_PATH="${DIST_DIR}/${APP_NAME}.dmg"

BUNDLE_CORE_PATH=""
CREATE_DMG="0"

usage() {
    cat <<EOF
Usage: $0 [options]

Options:
  --bundle-core <path>   Embed a verified arm64 sing-box binary into Contents/Resources/bundled-sing-box (0755, strips SUID/SGID) for 100% offline Air setup
  --dmg                  Package dist/${APP_NAME}.dmg containing ${APP_NAME}.app + /Applications symlink via native hdiutil
  -h, --help             Show this help
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --bundle-core)
            if [[ $# -lt 2 ]]; then
                echo "ERROR: --bundle-core requires a path argument." >&2
                exit 1
            fi
            BUNDLE_CORE_PATH="$2"
            shift 2
            ;;
        --dmg)
            CREATE_DMG="1"
            shift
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

cd "${ROOT_DIR}"

if [[ -n "${BUNDLE_CORE_PATH}" ]]; then
    if [[ ! -f "${BUNDLE_CORE_PATH}" || ! -x "${BUNDLE_CORE_PATH}" ]]; then
        echo "ERROR: --bundle-core must point to an executable regular file: ${BUNDLE_CORE_PATH}" >&2
        exit 1
    fi
fi

echo "==> Building ${APP_NAME} and ${HELPER_NAME} (release) via SwiftPM..."
swift build -c release

BIN_DIR="$(swift build -c release --show-bin-path)"
EXECUTABLE="${BIN_DIR}/${APP_NAME}"
HELPER_EXECUTABLE="${BIN_DIR}/${HELPER_NAME}"

if [[ ! -f "${EXECUTABLE}" ]]; then
    echo "ERROR: Built executable not found at ${EXECUTABLE}" >&2
    exit 1
fi
if [[ ! -f "${HELPER_EXECUTABLE}" ]]; then
    echo "ERROR: Built helper executable not found at ${HELPER_EXECUTABLE}" >&2
    exit 1
fi

echo "==> Assembling ${APP_BUNDLE}..."
rm -rf "${APP_BUNDLE}"
mkdir -p "${APP_BUNDLE}/Contents/MacOS" \
         "${APP_BUNDLE}/Contents/Resources" \
         "${APP_BUNDLE}/Contents/Resources/scripts"

cp "${EXECUTABLE}" "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"
chmod 0755 "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"

cp "${HELPER_EXECUTABLE}" "${APP_BUNDLE}/Contents/MacOS/${HELPER_NAME}"
chmod 0755 "${APP_BUNDLE}/Contents/MacOS/${HELPER_NAME}"

echo "==> Bundling setup & daemon scripts..."
for script_name in install-daemon.sh prepare-standalone-config.py uninstall-daemon.sh; do
    SRC_SCRIPT="${ROOT_DIR}/scripts/${script_name}"
    if [[ ! -f "${SRC_SCRIPT}" ]]; then
        echo "ERROR: Required script missing: ${SRC_SCRIPT}" >&2
        exit 1
    fi
    cp "${SRC_SCRIPT}" "${APP_BUNDLE}/Contents/Resources/scripts/${script_name}"
    chmod 0755 "${APP_BUNDLE}/Contents/Resources/scripts/${script_name}"
done

echo "==> Bundling localization resources (zh-Hans, en)..."
for lang in zh-Hans en; do
    SRC_LPROJ="${ROOT_DIR}/Sources/SingBoxCore/Resources/${lang}.lproj"
    if [[ ! -f "${SRC_LPROJ}/Localizable.strings" ]]; then
        echo "ERROR: Missing localization resource: ${SRC_LPROJ}/Localizable.strings" >&2
        exit 1
    fi
    rm -rf "${APP_BUNDLE}/Contents/Resources/${lang}.lproj"
    cp -R "${SRC_LPROJ}" "${APP_BUNDLE}/Contents/Resources/${lang}.lproj"
done

SWIFT_CORE_BUNDLE="${BIN_DIR}/${APP_NAME}_SingBoxCore.bundle"
if [[ -d "${SWIFT_CORE_BUNDLE}" ]]; then
    echo "==> Bundling SwiftPM resource bundle -> Contents/Resources/$(basename "${SWIFT_CORE_BUNDLE}")..."
    rm -rf "${APP_BUNDLE}/Contents/Resources/$(basename "${SWIFT_CORE_BUNDLE}")"
    cp -R "${SWIFT_CORE_BUNDLE}" "${APP_BUNDLE}/Contents/Resources/"
fi

if [[ -n "${BUNDLE_CORE_PATH}" ]]; then
    echo "==> Embedding offline sing-box core -> Contents/Resources/bundled-sing-box..."
    BUNDLED_CORE_DEST="${APP_BUNDLE}/Contents/Resources/bundled-sing-box"
    cp "${BUNDLE_CORE_PATH}" "${BUNDLED_CORE_DEST}"
    # Explicitly strip any SUID/SGID bits and enforce clean 0755 permissions.
    chmod u-s,g-s "${BUNDLED_CORE_DEST}"
    chmod 0755 "${BUNDLED_CORE_DEST}"
    # Pre-sign embedded Mach-O binary so deep strict verification passes cleanly.
    codesign --force --sign - "${BUNDLED_CORE_DEST}"
fi

echo "==> Generating AppIcon.icns..."
ICON_PATH="${APP_BUNDLE}/Contents/Resources/AppIcon.icns"
swift "${ROOT_DIR}/scripts/generate-app-icon.swift" "${ICON_PATH}"
if [[ ! -s "${ICON_PATH}" ]]; then
    echo "ERROR: Failed to generate ${ICON_PATH}" >&2
    exit 1
fi

cat > "${APP_BUNDLE}/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh-Hans</string>
    <key>CFBundleLocalizations</key>
    <array>
        <string>zh-Hans</string>
        <string>en</string>
    </array>
    <key>CFBundleExecutable</key>
    <string>${APP_NAME}</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>${APP_NAME}</string>
    <key>CFBundleDisplayName</key>
    <string>SingBoxMenuBar</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${APP_VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${APP_BUILD_NUMBER}</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSAppTransportSecurity</key>
    <dict>
        <key>NSAllowsLocalNetworking</key>
        <true/>
    </dict>
</dict>
</plist>
EOF

echo "==> Ad-hoc signing ${APP_BUNDLE}..."
codesign --force --deep --sign - "${APP_BUNDLE}"

echo "==> Verifying code signature..."
codesign --verify --deep --strict --verbose=2 "${APP_BUNDLE}"

if [[ "${CREATE_DMG}" == "1" ]]; then
    echo "==> Building DMG image at ${DMG_PATH}..."
    DMG_STAGE="$(mktemp -d "${DIST_DIR}/.dmg-stage.XXXXXX")"
    trap 'rm -rf "${DMG_STAGE}"' EXIT
    cp -R "${APP_BUNDLE}" "${DMG_STAGE}/${APP_NAME}.app"
    ln -s /Applications "${DMG_STAGE}/Applications"
    rm -f "${DMG_PATH}"
    hdiutil create \
        -volname "${APP_NAME}" \
        -srcfolder "${DMG_STAGE}" \
        -ov \
        -format UDZO \
        "${DMG_PATH}"
    rm -rf "${DMG_STAGE}"
    trap - EXIT
    echo "==> Done DMG: ${DMG_PATH}"
fi

echo "==> Done: ${APP_BUNDLE} (includes ${APP_NAME} + ${HELPER_NAME} + bundled scripts)"
