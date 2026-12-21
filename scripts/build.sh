#!/bin/zsh
# Builds "Cool Tools.app" into build/. Pass --install to copy it to /Applications and (re)launch it.
# Env: VERSION=1.2.0 sets the bundle version, UNIVERSAL=1 builds arm64 + x86_64,
#      CODESIGN_IDENTITY picks the signing certificate (default: Apple Development).
set -euo pipefail
cd "${0:A:h}/.."

APP="build/Cool Tools.app"
ARCHS=(--arch arm64)
[[ "${UNIVERSAL:-}" == 1 ]] && ARCHS+=(--arch x86_64)
swift build -c release "${ARCHS[@]}"
BINDIR="$(swift build -c release "${ARCHS[@]}" --show-bin-path)"
BIN="$BINDIR/CoolTools"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/CoolTools"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns Resources/emoji.json "$APP/Contents/Resources/"
# The Finder right-click extension.
APPEX="$APP/Contents/PlugIns/CoolToolsFinder.appex"
mkdir -p "$APPEX/Contents/MacOS"
cp "$BINDIR/CoolToolsFinder" "$APPEX/Contents/MacOS/CoolToolsFinder"
cp Resources/FinderExtension/Info.plist "$APPEX/Contents/Info.plist"
if [[ -n "${VERSION:-}" ]]; then
  for plist in "$APP/Contents/Info.plist" "$APPEX/Contents/Info.plist"; do
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" -c "Set :CFBundleVersion $VERSION" "$plist"
  done
fi

# A stable signing identity keeps the Accessibility permission across rebuilds (ad-hoc signatures lose it).
IDENTITY="${CODESIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development/ {print $2; exit}')}"
KEYCHAIN_ARGS=()
[[ -n "${CODESIGN_KEYCHAIN:-}" ]] && KEYCHAIN_ARGS=(--keychain "$CODESIGN_KEYCHAIN")
# The app and its Finder extension share settings through the app group "<team ID>.com.celianf.cooltools",
# taken from the signing certificate (ad-hoc builds have no team, so no group: the extension then
# shows every built-in New File type).
APP_ENT=Resources/CoolTools.entitlements
EXT_ENT=Resources/FinderExtension/FinderExtension.entitlements
TEAM=""
if [[ -n "${IDENTITY:-}" ]]; then
  # The identity may be a SHA-1 fingerprint (release.sh): look its name up for find-certificate.
  CERT_NAME="$IDENTITY"
  if [[ "$IDENTITY" =~ ^[0-9A-F]{40}$ ]]; then
    CERT_NAME="$(security find-identity -v -p codesigning ${CODESIGN_KEYCHAIN:+"$CODESIGN_KEYCHAIN"} \
      | awk -v h="$IDENTITY" -F'"' '$0 ~ h {print $2; exit}')"
  fi
  TEAM="$(security find-certificate -c "$CERT_NAME" -p ${CODESIGN_KEYCHAIN:+"$CODESIGN_KEYCHAIN"} 2>/dev/null \
    | openssl x509 -noout -subject -nameopt multiline 2>/dev/null | awk -F' = ' '/organizationalUnitName/ {print $2; exit}')"
fi
if [[ -n "$TEAM" ]]; then
  GROUP="$TEAM.com.celianf.cooltools"
  mkdir -p build/entitlements
  for ent in "$APP_ENT" "$EXT_ENT"; do
    out="build/entitlements/${ent:t}"
    cp "$ent" "$out"
    /usr/libexec/PlistBuddy -c "Add :com.apple.security.application-groups array" -c "Add :com.apple.security.application-groups:0 string $GROUP" "$out"
  done
  APP_ENT="build/entitlements/${APP_ENT:t}"
  EXT_ENT="build/entitlements/${EXT_ENT:t}"
  for plist in "$APP/Contents/Info.plist" "$APPEX/Contents/Info.plist"; do
    /usr/libexec/PlistBuddy -c "Add :CoolToolsAppGroup string $GROUP" "$plist"
  done
fi
codesign --force --options runtime --timestamp --entitlements "$EXT_ENT" \
  "${KEYCHAIN_ARGS[@]}" --sign "${IDENTITY:--}" "$APPEX"
codesign --force --options runtime --timestamp --entitlements "$APP_ENT" \
  "${KEYCHAIN_ARGS[@]}" --sign "${IDENTITY:--}" "$APP"
echo "Built $APP (signed with ${IDENTITY:-ad-hoc})"

if [[ "${1:-}" == "--install" ]]; then
  pkill -x CoolTools || true
  rm -rf "/Applications/Cool Tools.app"
  cp -R "$APP" "/Applications/Cool Tools.app"
  open "/Applications/Cool Tools.app"
  echo "Installed to /Applications"
fi
