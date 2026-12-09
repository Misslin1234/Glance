#!/usr/bin/env bash
set -euo pipefail

# Glance Release 签名、公证、dSYM 归档与 DMG 打包脚本
# 用法：
#   DEVELOPER_ID_APPLICATION="Developer ID Application: Your Name (TEAMID)" \
#   DEVELOPMENT_TEAM="TEAMID" \
#   NOTARY_KEYCHAIN_PROFILE="glance-notary" \
#   ./scripts/release.sh
#
# 本地无公证预演（仅构建并打包 DMG）：
#   ./scripts/release.sh --skip-notarize
#
# 公开开源无个人证书打包（ad-hoc 签名，仅打包不公证）：
#   ./scripts/release.sh --ad-hoc

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DIST_DIR="${DIST_DIR:-$ROOT_DIR/dist}"
ARCHIVE_PATH="$DIST_DIR/Glance.xcarchive"
EXPORT_DIR="$DIST_DIR/export"
STAGE_DIR="$DIST_DIR/dmg-stage"
SKIP_NOTARIZE=false
AD_HOC=false

for arg in "$@"; do
  case "$arg" in
    --skip-notarize) SKIP_NOTARIZE=true ;;
    --ad-hoc)
      AD_HOC=true
      SKIP_NOTARIZE=true
      ;;
    *)
      echo "未知参数: $arg" >&2
      exit 1
      ;;
  esac
done

cd "$ROOT_DIR"
"$ROOT_DIR/scripts/check-glossary.sh"

rm -rf "$DIST_DIR"
mkdir -p "$DIST_DIR" "$EXPORT_DIR" "$STAGE_DIR"

BUILD_ARGS=(
  -project Glance.xcodeproj
  -scheme Glance
  -configuration Release
  -destination 'generic/platform=macOS'
  -archivePath "$ARCHIVE_PATH"
  SWIFT_STRICT_CONCURRENCY=complete
  DEBUG_INFORMATION_FORMAT=dwarf-with-dsym
)

if [[ "$AD_HOC" == true ]]; then
  BUILD_ARGS+=(
    "CODE_SIGN_STYLE=Manual"
    "CODE_SIGN_IDENTITY=-"
    "DEVELOPMENT_TEAM="
    "ENABLE_HARDENED_RUNTIME=NO"
  )
else
  BUILD_ARGS+=("ENABLE_HARDENED_RUNTIME=YES")
  if [[ -n "${DEVELOPMENT_TEAM:-}" ]]; then
    BUILD_ARGS+=("DEVELOPMENT_TEAM=${DEVELOPMENT_TEAM}")
  fi
  if [[ -n "${DEVELOPER_ID_APPLICATION:-}" ]]; then
    BUILD_ARGS+=("CODE_SIGN_STYLE=Manual" "CODE_SIGN_IDENTITY=${DEVELOPER_ID_APPLICATION}")
  fi
fi

echo "==> Archiving Glance (Release, arm64)..."
xcodebuild archive "${BUILD_ARGS[@]}"

APP_PATH="$ARCHIVE_PATH/Products/Applications/Glance.app"
DSYM_PATH="$ARCHIVE_PATH/dSYMs/Glance.app.dSYM"

if [[ ! -d "$APP_PATH" ]]; then
  echo "归档产物缺失: $APP_PATH" >&2
  exit 1
fi

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP_PATH/Contents/Info.plist")"
BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP_PATH/Contents/Info.plist")"
ARTIFACT_BASENAME="Glance-${VERSION}-b${BUILD}-arm64"

ditto "$APP_PATH" "$EXPORT_DIR/Glance.app"
APP_EXPORT="$EXPORT_DIR/Glance.app"

if [[ "$AD_HOC" == true ]]; then
  echo "==> Signing with ad-hoc identity (no personal certificate)..."
  codesign --force --deep --sign - "$APP_EXPORT"
elif [[ -n "${DEVELOPER_ID_APPLICATION:-}" ]]; then
  echo "==> Re-signing with Developer ID + Hardened Runtime + Timestamp..."
  codesign --force --deep --options runtime --timestamp \
    --entitlements "$ROOT_DIR/Config/Glance.entitlements" \
    --sign "$DEVELOPER_ID_APPLICATION" \
    "$APP_EXPORT"
fi

echo "==> Verifying code signature..."
codesign --verify --deep --strict --verbose=2 "$APP_EXPORT"
SIGN_INFO="$(codesign -dvv "$APP_EXPORT" 2>&1)"
echo "$SIGN_INFO" | grep -E "Authority=|Flags=|Signature=|TeamIdentifier=" || true
if [[ "$AD_HOC" == true ]] && echo "$SIGN_INFO" | grep -q "^Authority="; then
  echo "ad-hoc 打包不得携带个人签名证书 Authority" >&2
  exit 1
fi

if [[ -d "$DSYM_PATH" ]]; then
  echo "==> Archiving dSYM..."
  ditto -c -k --sequesterRsrc --keepParent "$DSYM_PATH" "$DIST_DIR/${ARTIFACT_BASENAME}.dSYM.zip"
fi

echo "==> Creating DMG..."
ditto "$APP_EXPORT" "$STAGE_DIR/Glance.app"
ln -s /Applications "$STAGE_DIR/Applications"
DMG_PATH="$DIST_DIR/${ARTIFACT_BASENAME}.dmg"
hdiutil create -volname "Glance ${VERSION}" \
  -srcfolder "$STAGE_DIR" \
  -ov -format UDZO \
  "$DMG_PATH"

if [[ "$SKIP_NOTARIZE" == false ]]; then
  if [[ -z "${NOTARY_KEYCHAIN_PROFILE:-}" ]]; then
    echo "未设置 NOTARY_KEYCHAIN_PROFILE，跳过 Apple 公证（如需公证请先执行 xcrun notarytool store-credentials）。" >&2
  else
    echo "==> Submitting DMG to Apple Notary Service..."
    xcrun notarytool submit "$DMG_PATH" \
      --keychain-profile "$NOTARY_KEYCHAIN_PROFILE" \
      --wait
    echo "==> Stapling notarization ticket..."
    xcrun stapler staple "$DMG_PATH"
    spctl --assess --type open --context context:primary-signature -vv "$DMG_PATH"
  fi
fi

(
  cd "$DIST_DIR"
  shasum -a 256 "${ARTIFACT_BASENAME}.dmg" > "${ARTIFACT_BASENAME}.sha256"
  if [[ -f "${ARTIFACT_BASENAME}.dSYM.zip" ]]; then
    shasum -a 256 "${ARTIFACT_BASENAME}.dSYM.zip" >> "${ARTIFACT_BASENAME}.sha256"
  fi
)

echo "==> Done! Artifacts written to $DIST_DIR:"
ls -lh "$DIST_DIR"
