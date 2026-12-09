#!/bin/sh
# Builds Rewind Machine in release, wraps it in a signed .app and installs it in /Applications.
#
#   scripts/install.sh              build, install, quit any running copy, open the new one
#   scripts/install.sh --no-launch  build and install only (the in-app updater uses this)
#
# Signing: the first "Apple Development" identity in your keychain, so macOS keeps the
# Camera, Microphone and Screen Recording permissions across rebuilds. Set
# REWIND_SIGN_IDENTITY to pick another. With no identity it signs ad hoc with a designated
# requirement of the bundle id alone, which also keeps permissions across rebuilds.
set -eu

BUNDLE_ID="com.nirtaube.RewindMachine"
APP_NAME="Rewind Machine"
DEST="${REWIND_INSTALL_DIR:-/Applications}/RewindMachine.app"
LAUNCH=1
[ "${1:-}" = "--no-launch" ] && LAUNCH=0

cd "$(dirname "$0")/.."
ROOT="$(pwd)"
PB=/usr/libexec/PlistBuddy

echo "==> Building (release)"
swift build -c release --product RewindMachine
BIN="$(swift build -c release --show-bin-path)/RewindMachine"

STAGE="$ROOT/.build/bundle/RewindMachine.app"
echo "==> Bundling $STAGE"
rm -rf "$STAGE"
mkdir -p "$STAGE/Contents/MacOS" "$STAGE/Contents/Resources"
cp "$BIN" "$STAGE/Contents/MacOS/RewindMachine"
# Resource bundles SwiftPM made for the targets, if any.
for b in "$(dirname "$BIN")"/*.bundle; do [ -e "$b" ] && cp -R "$b" "$STAGE/Contents/Resources/"; done

# App Intents metadata (Contents/Resources/Metadata.appintents). Shortcuts, Siri and
# Spotlight only see the app's intents if the bundle has it. Xcode makes it in an
# "Extract App Intents Metadata" step; swift build doesn't, so this runs the same tool
# from Xcode's toolchain on what swift build left behind: the const-values files swiftc
# already writes for the RewindMachine module, and its source file list. Nothing extra
# is installed. If anything is missing the app still installs, just without Shortcuts.
echo "==> Extracting App Intents metadata"
OBJ="$(find "$ROOT/.build" -path '*Release*/RewindMachine-p.build/Objects-normal/*' \
    -name RewindMachine.SwiftFileList 2>/dev/null | head -1)"
AIMP="$(xcrun --find appintentsmetadataprocessor 2>/dev/null || true)"
if [ -n "$OBJ" ] && [ -n "$AIMP" ] && ls "$(dirname "$OBJ")"/*.swiftconstvalues >/dev/null 2>&1; then
    OBJ_DIR="$(dirname "$OBJ")"
    CONST_LIST="$ROOT/.build/bundle/RewindMachine.SwiftConstValuesFileList"
    ls "$OBJ_DIR"/*.swiftconstvalues > "$CONST_LIST"
    "$AIMP" --force --quiet-warnings \
        --output "$STAGE/Contents/Resources" \
        --toolchain-dir "$(dirname "$(dirname "$(dirname "$(xcrun --find swiftc)")")")" \
        --module-name RewindMachine \
        --sdk-root "$(xcrun --show-sdk-path)" \
        --xcode-version "$(xcodebuild -version | awk '/Build version/ { print $3 }')" \
        --platform-family macOS \
        --deployment-target 26.0 \
        --target-triple "$(uname -m)-apple-macos26.0" \
        --bundle-identifier "$BUNDLE_ID" \
        --binary-file "$BIN" \
        --source-file-list "$OBJ" \
        --swift-const-vals-list "$CONST_LIST" 2>&1 | grep -v 'appintentsmetadataprocessor\[' || true
fi
if [ -f "$STAGE/Contents/Resources/Metadata.appintents/extract.actionsdata" ]; then
    echo "    Metadata.appintents written"
else
    echo "    warning: no App Intents metadata; Shortcuts and Siri won't list Rewind Machine's actions"
fi

PLIST="$STAGE/Contents/Info.plist"
cp Support/Info.plist "$PLIST"
COMMIT="$(git rev-parse HEAD 2>/dev/null || echo unknown)"
BUILD="$(git rev-list --count HEAD 2>/dev/null || echo 1)"
set_key() { $PB -c "Delete :$1" "$PLIST" >/dev/null 2>&1 || true; $PB -c "Add :$1 $2 $3" "$PLIST"; }
set_key CFBundleIdentifier string "$BUNDLE_ID"
set_key CFBundleName string "$APP_NAME"
set_key CFBundleDisplayName string "$APP_NAME"
set_key CFBundleExecutable string RewindMachine
set_key CFBundlePackageType string APPL
set_key CFBundleShortVersionString string "0.1.$BUILD"
set_key CFBundleVersion string "$BUILD"
set_key LSMinimumSystemVersion string 26.0
set_key LSApplicationCategoryType string public.app-category.video
set_key NSHighResolutionCapable bool true
set_key NSPrincipalClass string NSApplication
# The commit this build came from, so the updater compares against what's really running.
set_key RMGitCommit string "$COMMIT"
if [ -f Support/AppIcon.icns ]; then
    cp Support/AppIcon.icns "$STAGE/Contents/Resources/AppIcon.icns"
    set_key CFBundleIconFile string AppIcon
fi

IDENTITY="${REWIND_SIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null \
    | awk '/Apple Development/ { print $2; exit }')}"
if [ -n "$IDENTITY" ]; then
    echo "==> Signing with $IDENTITY"
    codesign --force --timestamp=none --sign "$IDENTITY" "$STAGE"
else
    echo "==> Signing ad hoc (no Apple Development identity found)"
    codesign --force --sign - -r="designated => identifier \"$BUNDLE_ID\"" "$STAGE"
fi
codesign --verify --strict "$STAGE"

# Settings saved by `swift run` builds live under the process name; carry them over once.
if ! defaults read "$BUNDLE_ID" >/dev/null 2>&1 && defaults read RewindMachine >/dev/null 2>&1; then
    echo "==> Copying settings from the swift run build"
    defaults export RewindMachine - | defaults import "$BUNDLE_ID" -
fi

if [ "$LAUNCH" = 1 ]; then
    # Quit running copies (the installed app and any `swift run` build) so the new one opens.
    osascript -e "tell application id \"$BUNDLE_ID\" to quit" >/dev/null 2>&1 || true
    pkill -x RewindMachine 2>/dev/null || true
    sleep 1
fi

echo "==> Installing $DEST"
# Remove, then copy: a running copy keeps its old files open, so updating from inside the
# app is safe.
rm -rf "$DEST"
ditto "$STAGE" "$DEST"

if [ "$LAUNCH" = 1 ]; then
    echo "==> Opening"
    open "$DEST"
fi
echo "Installed $DEST ($COMMIT)"
