#!/bin/zsh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
APP_PATH="$PROJECT_ROOT/AppBundle/TaskDock.app"
ICON_SOURCE="$PROJECT_ROOT/Resources/TaskDockIcon.png"
DETECTED_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | awk -F '"' '/Apple Development/ { print $2; exit }')"
SIGNING_IDENTITY="${TASKDOCK_SIGNING_IDENTITY:-${DETECTED_IDENTITY:--}}"

cd "$PROJECT_ROOT"
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app/Contents/Developer ]]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
BUILD_SDK="${TASKDOCK_BUILD_SDK:-$(xcrun --sdk macosx --show-sdk-path)}"
BUILD_SDK_VERSION="$(xcrun --sdk "$BUILD_SDK" --show-sdk-version)"
BUILD_SDK_ARGS=(--sdk "$BUILD_SDK" -Xlinker -platform_version -Xlinker macos -Xlinker 12.0 -Xlinker "$BUILD_SDK_VERSION")
BUILD_CONFIGURATION="${TASKDOCK_BUILD_CONFIGURATION:-debug}"
if [[ "$BUILD_CONFIGURATION" != "debug" && "$BUILD_CONFIGURATION" != "release" ]]; then
  echo "不支持的构建配置：$BUILD_CONFIGURATION" >&2
  exit 1
fi
swift build -c "$BUILD_CONFIGURATION" "${BUILD_SDK_ARGS[@]}"
EXECUTABLE_PATH="$(swift build -c "$BUILD_CONFIGURATION" "${BUILD_SDK_ARGS[@]}" --show-bin-path)/TaskDock"
[[ -f "$EXECUTABLE_PATH" ]] || { echo "找不到构建产物：$EXECUTABLE_PATH" >&2; exit 1; }
mkdir -p "$APP_PATH/Contents/MacOS"
cp "$EXECUTABLE_PATH" "$APP_PATH/Contents/MacOS/TaskDock"
source "$PROJECT_ROOT/scripts/browser-bridge-resources.sh"
taskdock_copy_browser_bridge "$PROJECT_ROOT" "$APP_PATH" "$(dirname "$EXECUTABLE_PATH")"
[[ -f "$PROJECT_ROOT/Resources/TaskDockBetaPublicKey.pem" ]] || {
  echo "缺少内测激活码公钥" >&2
  exit 1
}
[[ -f "$PROJECT_ROOT/Resources/TaskDockBetaCodeHashes.txt" ]] || {
  echo "缺少内测短码摘要池" >&2
  exit 1
}
mkdir -p "$APP_PATH/Contents/Resources"
cp "$PROJECT_ROOT/Resources/TaskDockBetaPublicKey.pem" \
  "$APP_PATH/Contents/Resources/TaskDockBetaPublicKey.pem"
cp "$PROJECT_ROOT/Resources/TaskDockBetaCodeHashes.txt" \
  "$APP_PATH/Contents/Resources/TaskDockBetaCodeHashes.txt"
source "$PROJECT_ROOT/scripts/license-resources.sh"
taskdock_copy_license_resources "$PROJECT_ROOT" "$APP_PATH"
if [[ -f "$ICON_SOURCE" ]]; then
  ICON_WORK_DIR="$(mktemp -d)"
  ICONSET_PATH="$ICON_WORK_DIR/TaskDock.iconset"
  mkdir -p "$ICONSET_PATH" "$APP_PATH/Contents/Resources"
  sips -z 16 16 "$ICON_SOURCE" --out "$ICONSET_PATH/icon_16x16.png" >/dev/null
  sips -z 32 32 "$ICON_SOURCE" --out "$ICONSET_PATH/icon_16x16@2x.png" >/dev/null
  sips -z 32 32 "$ICON_SOURCE" --out "$ICONSET_PATH/icon_32x32.png" >/dev/null
  sips -z 64 64 "$ICON_SOURCE" --out "$ICONSET_PATH/icon_32x32@2x.png" >/dev/null
  sips -z 128 128 "$ICON_SOURCE" --out "$ICONSET_PATH/icon_128x128.png" >/dev/null
  sips -z 256 256 "$ICON_SOURCE" --out "$ICONSET_PATH/icon_128x128@2x.png" >/dev/null
  sips -z 256 256 "$ICON_SOURCE" --out "$ICONSET_PATH/icon_256x256.png" >/dev/null
  sips -z 512 512 "$ICON_SOURCE" --out "$ICONSET_PATH/icon_256x256@2x.png" >/dev/null
  sips -z 512 512 "$ICON_SOURCE" --out "$ICONSET_PATH/icon_512x512.png" >/dev/null
  cp "$ICON_SOURCE" "$ICONSET_PATH/icon_512x512@2x.png"
  iconutil -c icns "$ICONSET_PATH" -o "$APP_PATH/Contents/Resources/TaskDock.icns"
  rm -rf "$ICON_WORK_DIR"
fi
taskdock_sign_browser_bridge "$APP_PATH" "$SIGNING_IDENTITY"
codesign --force --sign "$SIGNING_IDENTITY" --timestamp=none "$APP_PATH"
xattr -dr com.apple.quarantine "$APP_PATH" 2>/dev/null || true
swift -e 'import AppKit; for app in NSWorkspace.shared.runningApplications where app.bundleIdentifier == "com.taskdock.app" { app.terminate() }'
for attempt in {1..30}; do
  if ! pgrep -x TaskDock >/dev/null; then break; fi
  sleep 0.2
done
if pgrep -x TaskDock >/dev/null; then
  echo "TaskDock 未正常退出；请先退出旧实例，以便恢复系统 Dock 状态。" >&2
  exit 1
fi
open -n "$APP_PATH"

echo "TaskDock 已更新并启动：$APP_PATH"
