#!/bin/bash
set -euo pipefail

if (( $# > 1 )); then
    echo "Usage: $0 [install-directory]" >&2
    exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_DIR="${SCRIPT_DIR}/TrimBar.app"
CONTENTS_DIR="${APP_DIR}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"
CACHE_DIR="/tmp/trimbar-module-cache"
ICON_PATH="${SCRIPT_DIR}/Resources/AppIcon.icns"

if [[ ! -f "${ICON_PATH}" ]]; then
    echo "Error: missing app icon at ${ICON_PATH}. Add Resources/AppIcon.icns before building." >&2
    exit 1
fi

INSTALL_APP=""
if (( $# == 1 )); then
    mkdir -p "$1"
    INSTALL_DIR="$(cd "$1" && pwd -P)"
    if [[ "${INSTALL_DIR}" == "$(cd "${SCRIPT_DIR}" && pwd -P)" ]]; then
        echo "Error: install directory must differ from the build directory (${SCRIPT_DIR})." >&2
        exit 1
    fi
    INSTALL_APP="${INSTALL_DIR}/TrimBar.app"
fi

mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}" "${CACHE_DIR}"
BUILD_DIR="$(mktemp -d /tmp/trimbar-build.XXXXXX)"
INSTALL_STAGE=""
trap 'rm -rf "${BUILD_DIR}"; if [[ -n "${INSTALL_STAGE}" ]]; then rm -rf "${INSTALL_STAGE}"; fi' EXIT

for ARCH in arm64 x86_64; do
    echo "Compiling TrimBar for ${ARCH} with swiftc..."
    swiftc \
        -parse-as-library \
        -O \
        -module-cache-path "${CACHE_DIR}" \
        -target "${ARCH}-apple-macos13.0" \
        "${SCRIPT_DIR}/Sources/TrimBar/TrimBarApp.swift" \
        -o "${BUILD_DIR}/TrimBar-${ARCH}"
done

lipo -create \
    "${BUILD_DIR}/TrimBar-arm64" \
    "${BUILD_DIR}/TrimBar-x86_64" \
    -output "${MACOS_DIR}/TrimBar"

echo "Copying Info.plist and app icon..."
cp "${SCRIPT_DIR}/Info.plist" "${CONTENTS_DIR}/Info.plist"
cp "${ICON_PATH}" "${RESOURCES_DIR}/AppIcon.icns"

# Ad-hoc signatures change on every build, which makes macOS drop the
# Accessibility permission. Set CODESIGN_IDENTITY to a certificate (for example
# "Apple Development: …") to keep the permission across rebuilds.
SIGN_IDENTITY="${CODESIGN_IDENTITY:--}"
echo "Signing TrimBar.app (${SIGN_IDENTITY})..."
codesign --force --deep --sign "${SIGN_IDENTITY}" "${APP_DIR}"

echo "TrimBar.app successfully built and signed at: ${APP_DIR}"

if [[ -n "${INSTALL_APP}" ]]; then
    INSTALL_STAGE="$(mktemp -d "${INSTALL_DIR}/.trimbar-install.XXXXXX")"
    ditto "${APP_DIR}" "${INSTALL_STAGE}/TrimBar.app"
    rm -rf "${INSTALL_APP}"
    mv "${INSTALL_STAGE}/TrimBar.app" "${INSTALL_APP}"
    echo "Installed TrimBar.app at: ${INSTALL_APP}"
fi
