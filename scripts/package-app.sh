#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="SingBoxMenuBar"
HELPER_NAME="SingBoxHelper"
BUNDLE_ID="com.harder.sing-box-menubar"
VERSION="0.2.0"
BUILD_NUMBER="2"
DIST_DIR="${ROOT_DIR}/dist"
APP_BUNDLE="${DIST_DIR}/${APP_NAME}.app"

cd "${ROOT_DIR}"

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
mkdir -p "${APP_BUNDLE}/Contents/MacOS" "${APP_BUNDLE}/Contents/Resources"

cp "${EXECUTABLE}" "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"
chmod +x "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"

cp "${HELPER_EXECUTABLE}" "${APP_BUNDLE}/Contents/MacOS/${HELPER_NAME}"
chmod +x "${APP_BUNDLE}/Contents/MacOS/${HELPER_NAME}"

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
    <string>zh_CN</string>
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
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${BUILD_NUMBER}</string>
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

echo "==> Done: ${APP_BUNDLE} (includes ${APP_NAME} + ${HELPER_NAME})"
