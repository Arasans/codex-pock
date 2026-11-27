#!/bin/bash
set -euo pipefail

SOURCE_DIR="$(cd "$(dirname "$0")" && pwd)"
OUT_DIR="${OUT_DIR:-$SOURCE_DIR/build}"
BUNDLE="$OUT_DIR/CodexAgentWidget.pock"
if [[ ! -f "$SOURCE_DIR/CAStatusSource.m" || ! -f "$SOURCE_DIR/CAStatusSource.h" || ! -f "$SOURCE_DIR/CAActivityStore.m" ]]; then
  echo "Expected CAStatusSource.{h,m} and CAActivityStore.m beside this script." >&2
  exit 1
fi

mkdir -p "$BUNDLE/Contents/MacOS"
mkdir -p "$OUT_DIR/ModuleCache"
cp "$SOURCE_DIR/Info.plist" "$BUNDLE/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleExecutable CodexAgentWidget" "$BUNDLE/Contents/Info.plist"

xcrun clang \
  -arch arm64 -arch x86_64 \
  -isysroot "$(xcrun --sdk macosx --show-sdk-path)" \
  -mmacosx-version-min=10.15 \
  -fobjc-arc -fmodules \
  -fmodules-cache-path="$OUT_DIR/ModuleCache" \
  -I"$SOURCE_DIR" \
  -bundle \
  "$SOURCE_DIR/CodexAgentWidget.m" "$SOURCE_DIR/CAPreferences.m" "$SOURCE_DIR/CACodexPreferencesController.m" "$SOURCE_DIR/CAStatusSource.m" "$SOURCE_DIR/CAActivityStore.m" \
  -framework AppKit -framework QuartzCore \
  -lsqlite3 \
  -Wl,-undefined,dynamic_lookup \
  -Wl,-rpath,@executable_path/../Frameworks \
  -o "$BUNDLE/Contents/MacOS/CodexAgentWidget"

codesign --force --sign - --timestamp=none "$BUNDLE"

HOOK="$OUT_DIR/CodexPockHook"
xcrun clang \
  -arch arm64 -arch x86_64 \
  -isysroot "$(xcrun --sdk macosx --show-sdk-path)" \
  -mmacosx-version-min=10.15 \
  -fobjc-arc -fmodules \
  -fmodules-cache-path="$OUT_DIR/ModuleCache" \
  "$SOURCE_DIR/CodexPockHook.m" \
  -framework Foundation \
  -lsqlite3 \
  -o "$HOOK"
codesign --force --sign - --timestamp=none "$HOOK"

WORK="$(mktemp -d "$OUT_DIR/.CodexPock.XXXXXX")"
STAGING="$WORK/CodexPock"
mkdir "$STAGING"
trap 'rm -rf "$WORK"' EXIT
cp "$SOURCE_DIR/Install.command" "$SOURCE_DIR/install_hooks.py" "$SOURCE_DIR/install_widget.py" "$SOURCE_DIR/README.md" "$STAGING/"
cp -R "$BUNDLE" "$STAGING/"
cp "$HOOK" "$STAGING/"
if [[ -f "$SOURCE_DIR/LICENSE" ]]; then cp "$SOURCE_DIR/LICENSE" "$STAGING/"; fi
mkdir -p "$STAGING/docs"
cp "$SOURCE_DIR/docs/status-preview.png" "$SOURCE_DIR/docs/sessions-preview.png" "$STAGING/docs/"
ditto -c -k --norsrc --keepParent "$STAGING" "$OUT_DIR/CodexPock.zip"
echo "Created release package: $OUT_DIR/CodexPock.zip"
