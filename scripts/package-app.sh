#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"

APP_NAME="${APP_NAME:-MacGuard}"
BUNDLE_ID="${BUNDLE_ID:-io.github.macguard.app}"
APP_VERSION="${APP_VERSION:-1.0.0}"
BUILD_NUMBER="${BUILD_NUMBER:-1}"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
UNIVERSAL="${UNIVERSAL:-0}"

BUILD_DIR="${ROOT_DIR}/build"
APP_BUNDLE="${BUILD_DIR}/${APP_NAME}.app"
CONTENTS_DIR="${APP_BUNDLE}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"
CORE_RESOURCES_SRC="${ROOT_DIR}/Sources/MacGuardCore/Resources"

cd "${ROOT_DIR}"

SWIFT_BUILD_ARGS=(-c release)
if [ "${UNIVERSAL}" = "1" ]; then
  SWIFT_BUILD_ARGS+=(--arch arm64 --arch x86_64)
  echo "==> Building ${APP_NAME} v${APP_VERSION} (${BUNDLE_ID}) [release universal: arm64 + x86_64]..."
else
  echo "==> Building ${APP_NAME} v${APP_VERSION} (${BUNDLE_ID}) [release]..."
fi

swift build "${SWIFT_BUILD_ARGS[@]}"

BIN_DIR="$(swift build "${SWIFT_BUILD_ARGS[@]}" --show-bin-path)"
EXECUTABLE_SRC="${BIN_DIR}/${APP_NAME}"
RESOURCE_BUNDLE_SRC="${BIN_DIR}/${APP_NAME}_MacGuardCore.bundle"

if [ ! -f "${EXECUTABLE_SRC}" ]; then
  echo "ERROR: Built executable not found at ${EXECUTABLE_SRC}" >&2
  exit 1
fi

if [ "${UNIVERSAL}" = "1" ]; then
  ARCHS="$(lipo -archs "${EXECUTABLE_SRC}")"
  echo "==> Universal binary architectures: ${ARCHS}"
  case " ${ARCHS} " in
    *" arm64 "* ) ;;
    * ) echo "ERROR: Missing arm64 slice in universal binary (${ARCHS})" >&2; exit 1 ;;
  esac
  case " ${ARCHS} " in
    *" x86_64 "* ) ;;
    * ) echo "ERROR: Missing x86_64 slice in universal binary (${ARCHS})" >&2; exit 1 ;;
  esac
fi

echo "==> Assembling ${APP_BUNDLE}..."
rm -rf "${APP_BUNDLE}"
mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}"

cp "${EXECUTABLE_SRC}" "${MACOS_DIR}/${APP_NAME}"
chmod +x "${MACOS_DIR}/${APP_NAME}"

cat > "${CONTENTS_DIR}/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleDisplayName</key>
  <string>${APP_NAME}</string>
  <key>CFBundleExecutable</key>
  <string>${APP_NAME}</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundleIdentifier</key>
  <string>${BUNDLE_ID}</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleLocalizations</key>
  <array>
    <string>en</string>
    <string>zh_CN</string>
  </array>
  <key>CFBundleName</key>
  <string>${APP_NAME}</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>${APP_VERSION}</string>
  <key>CFBundleVersion</key>
  <string>${BUILD_NUMBER}</string>
  <key>LSMinimumSystemVersion</key>
  <string>13.0</string>
  <key>LSUIElement</key>
  <true/>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>NSSupportsAutomaticTermination</key>
  <false/>
</dict>
</plist>
EOF

if [ -d "${RESOURCE_BUNDLE_SRC}" ]; then
  cp -R "${RESOURCE_BUNDLE_SRC}" "${RESOURCES_DIR}/"
else
  echo "WARN: SwiftPM resource bundle not found at ${RESOURCE_BUNDLE_SRC}" >&2
fi

echo "==> Generating AppIcon.icns..."
ICON_SOURCE="${ROOT_DIR}/assets/AppIconSource.png"
if [ ! -f "${ICON_SOURCE}" ]; then
  echo "ERROR: Missing icon source artwork: ${ICON_SOURCE}" >&2
  exit 1
fi
swift "${SCRIPT_DIR}/generate-icon.swift" "${ICON_SOURCE}" "${RESOURCES_DIR}/AppIcon.icns"

for res in \
  "macguard-watchdog.sh" \
  "macguard-watchdog.conf" \
  "io.github.macguard.watchdog.plist"
do
  if [ ! -f "${CORE_RESOURCES_SRC}/${res}" ]; then
    echo "ERROR: Missing daemon resource file: ${CORE_RESOURCES_SRC}/${res}" >&2
    exit 1
  fi
  cp "${CORE_RESOURCES_SRC}/${res}" "${RESOURCES_DIR}/${res}"
done

chmod +x "${RESOURCES_DIR}/macguard-watchdog.sh"

# Remove extended attributes before signing so codesign stays clean
/usr/bin/xattr -cr "${APP_BUNDLE}" 2>/dev/null || true

if [ "${SIGN_IDENTITY}" = "-" ]; then
  echo "==> Ad-hoc code signing ${APP_BUNDLE}..."
  codesign --force --deep --sign - "${APP_BUNDLE}"
else
  echo "==> Code signing ${APP_BUNDLE} with identity '${SIGN_IDENTITY}' (Hardened Runtime + Timestamp)..."
  codesign --force --deep --options runtime --timestamp --sign "${SIGN_IDENTITY}" "${APP_BUNDLE}"
fi

echo "==> Verifying signature..."
codesign --verify --deep --strict --verbose=2 "${APP_BUNDLE}"

echo ""
echo "Packaged successfully: ${APP_BUNDLE}"
echo "Run locally:  open \"${APP_BUNDLE}\""
echo "Install app:  make install"
