#!/bin/zsh
set -euo pipefail

[[ -n "${GITEE_TOKEN:-}" ]] || { echo "请先设置 GITEE_TOKEN（Gitee 私人令牌，勾选 projects 权限）" >&2; exit 1; }

PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OWNER="${GITEE_OWNER:-evayspace}"
REPO="${GITEE_REPO:-TaskDock}"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PROJECT_ROOT/AppBundle/TaskDock.app/Contents/Info.plist")"
BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$PROJECT_ROOT/AppBundle/TaskDock.app/Contents/Info.plist")"
TAG="v$VERSION"
ASSET="$PROJECT_ROOT/dist/TaskDock-$VERSION-macOS-arm64.zip"
NOTES_FILE="$PROJECT_ROOT/docs/releases/$VERSION.md"

[[ -f "$ASSET" ]] || { echo "缺少安装包: $ASSET" >&2; exit 1; }
[[ -f "$NOTES_FILE" ]] || { echo "缺少发行说明: $NOTES_FILE" >&2; exit 1; }

SHA256="$(shasum -a 256 "$ASSET" | awk '{print $1}')"
BYTES="$(stat -f%z "$ASSET")"

# 1. Push commit & tag to Gitee (using HTTPS token auth without persisting token in git config)
GITEE_PUSH_URL="https://${OWNER}:${GITEE_TOKEN}@gitee.com/${OWNER}/${REPO}.git"
git -C "$PROJECT_ROOT" push "$GITEE_PUSH_URL" "HEAD:refs/heads/master" "refs/tags/${TAG}:refs/tags/${TAG}" --force

# 2. Build full Gitee Release Markdown body (including SHA-256 required by UpdateChecker)
BODY="$(grep -v '^SHA-256' "$NOTES_FILE")

## 下载与安装

下载附件 \`TaskDock-$VERSION-macOS-arm64.zip\`，解压后将 \`TaskDock.app\` 拖入「应用程序」。

版本：$VERSION（Build $BUILD）
架构：macOS Apple Silicon（arm64）
文件大小：$BYTES 字节

SHA-256：\`$SHA256\`"

# 3. Create Gitee Release via OpenAPI v5
CREATE_JSON="$(python3 - "$GITEE_TOKEN" "$TAG" "TaskDock $TAG" "$BODY" <<'PY'
import json, sys
token, tag, name, body = sys.argv[1:5]
print(json.dumps({
    "access_token": token,
    "tag_name": tag,
    "target_commitish": tag,
    "name": name,
    "body": body,
    "prerelease": False
}))
PY
)"

RELEASE_RESP="$(curl -fsSL -X POST "https://gitee.com/api/v5/repos/${OWNER}/${REPO}/releases" \
  -H "Content-Type: application/json;charset=UTF-8" \
  -d "$CREATE_JSON")"

RELEASE_ID="$(printf '%s' "$RELEASE_RESP" | python3 -c 'import sys,json; print(json.load(sys.stdin)["id"])')"
echo "Created Gitee Release id=$RELEASE_ID ($TAG)"

# 4. Upload zip attachment
UPLOAD_RESP="$(curl -fsSL -X POST "https://gitee.com/api/v5/repos/${OWNER}/${REPO}/releases/${RELEASE_ID}/attach_files" \
  -F "access_token=${GITEE_TOKEN}" \
  -F "file=@${ASSET}")"

DOWNLOAD_URL="$(printf '%s' "$UPLOAD_RESP" | python3 -c 'import sys,json; print(json.load(sys.stdin)["browser_download_url"])')"
echo "Uploaded asset: $DOWNLOAD_URL"

# 5. Verify public latest release API matches UpdateChecker expectations
LATEST_JSON="$(curl -fsSL "https://gitee.com/api/v5/repos/${OWNER}/${REPO}/releases/latest")"
python3 - "$LATEST_JSON" "$TAG" "TaskDock-$VERSION-macOS-arm64.zip" "$SHA256" <<'PY'
import json, sys
raw, tag, asset_name, sha = sys.argv[1:5]
data = json.loads(raw)
assert data["tag_name"] == tag, f"Expected {tag}, got {data.get('tag_name')}"
assets = [a for a in data.get("assets", []) if a.get("name") == asset_name]
assert assets, f"Missing asset {asset_name} in Gitee latest release"
assert sha in (data.get("body") or "").lower(), "Missing SHA-256 in release body"
print(f"GITEE_RELEASE_VERIFIED {tag} {assets[0]['browser_download_url']} {sha}")
PY
