#!/usr/bin/env bash
# Builds Grammar.app, and signs everything.
# Usage: Scripts/make-app.sh [--debug] [--install]
#
# Signing identity: SIGN_IDENTITY if set; else a "Developer ID Application" identity from the keychain if there
# is one (hardened runtime + secure timestamp, as notarization needs; the timestamp needs the network); else the
# self-signed "Local Code Signing" certificate (README › Signing certificate). Keep using the same identity:
# another one resets the Accessibility permission.
#   --install  copies the app to ~/Applications and opens it
#   --debug    DEBUG configuration: debug menus, demo flags and design gallery
#
# Updates: a build has an updater only when both are set (a release, or Scripts/test-update.sh):
#   GRAMMAR_FEED_URL     the appcast address (https; http only on 127.0.0.1 / localhost, for a local test)
#   GRAMMAR_UPDATE_KEY   the public EdDSA key the updates are signed with (base64)
# Without them the app has no update check and no update rows. Optional, for a release or a test:
#   GRAMMAR_VERSION, GRAMMAR_BUILD   CFBundleShortVersionString and CFBundleVersion (default: App/Info.plist)
#                       Without GRAMMAR_VERSION (a local build) the bundle gets GrammarCommit, the 7-character
#                       git commit.
#   GRAMMAR_APP_DIR      where the bundle is built (default: build/Grammar.app)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
if [ -n "${SIGN_IDENTITY:-}" ]; then
  IDENTITY="$SIGN_IDENTITY"
else
  IDENTITY="$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application: .*\)"$/\1/p' | head -1)"
  IDENTITY="${IDENTITY:-Local Code Signing}"
fi
BUNDLE_ID="com.arthuryin.grammar"
SIGN=(codesign --force --sign "$IDENTITY")
case "$IDENTITY" in
  "Developer ID Application:"*) SIGN+=(--options runtime --timestamp) ;;
esac
APP="${GRAMMAR_APP_DIR:-$ROOT/build/Grammar.app}"

# The What's new text (App/WhatsNew): a broken file stops the build; with GRAMMAR_VERSION, a missing or unchanged
# entry for that version is a warning here (Scripts/release.sh makes it an error).
/usr/bin/python3 "$ROOT/Scripts/check-whats-new.py"
[ -z "${GRAMMAR_VERSION:-}" ] || /usr/bin/python3 "$ROOT/Scripts/check-whats-new.py" "$GRAMMAR_VERSION" --warn

CONFIG=release
INSTALL=0
for arg in "$@"; do
  case "$arg" in
    --debug) CONFIG=debug ;;
    --install) INSTALL=1 ;;
    *) echo "Unknown option $arg"; exit 2 ;;
  esac
done

cd "$ROOT"
swift build -c "$CONFIG" --product Grammar
BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"
BIN="$BIN_DIR/Grammar"
SPARKLE="$BIN_DIR/Sparkle.framework"
[ -d "$SPARKLE" ] || { echo "Missing $SPARKLE (the Sparkle package didn't build)."; exit 1; }

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
cp "$BIN" "$APP/Contents/MacOS/Grammar"
cp "$ROOT/App/Info.plist" "$APP/Contents/Info.plist"
cp "$ROOT/App/Art/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"   # from App/Art/AppIcon.svg (Scripts/make-art.sh)
ditto "$ROOT/App/WhatsNew" "$APP/Contents/Resources/WhatsNew"             # the What's new window's text and images
SKILL_BUNDLE="$BIN_DIR/Grammar_GrammarChecks.bundle"
[ -d "$SKILL_BUNDLE" ] || { echo "Missing $SKILL_BUNDLE (the bundled Skills resources didn't build)."; exit 1; }
ditto "$SKILL_BUNDLE/Contents/Resources/Skills" "$APP/Contents/Resources/Skills"
ditto "$SKILL_BUNDLE/Contents/Resources/WordLists" "$APP/Contents/Resources/WordLists"
ditto "$SKILL_BUNDLE/Contents/Resources/AIStyle" "$APP/Contents/Resources/AIStyle"
# Licence texts (Settings › About › Licences), copied from their originals. A missing one stops the build.
LICENSES="$APP/Contents/Resources/Licenses"
mkdir -p "$LICENSES"
license() { [ -s "$1" ] || { echo "Missing licence text: $1"; exit 1; }; cp "$1" "$LICENSES/$2"; }
license "$ROOT/App/Licenses/NOTICE.txt" NOTICE.txt
license "$ROOT/LICENSE" GPL-3.0.txt
license "$ROOT/.build/checkouts/Sparkle/LICENSE" Sparkle.txt
license "$ROOT/Packages/Checks/Sources/GrammarChecks/Resources/WordLists/README.md" WordLists.md
for lproj in "$ROOT"/App/Localization/*.lproj; do                          # interface translations (Scripts/check-strings.py)
  ditto "$lproj" "$APP/Contents/Resources/$(basename "$lproj")"
done
# The updater framework (symlinks kept). The binary looks for it next to itself in .build; in the bundle
# it is in Contents/Frameworks.
ditto "$SPARKLE" "$APP/Contents/Frameworks/Sparkle.framework"
install_name_tool -add_rpath @executable_path/../Frameworks "$APP/Contents/MacOS/Grammar"

PLIST="$APP/Contents/Info.plist"
plist() { /usr/libexec/PlistBuddy -c "$1" "$PLIST"; }
[ -z "${GRAMMAR_VERSION:-}" ] || plist "Set :CFBundleShortVersionString $GRAMMAR_VERSION"
[ -z "${GRAMMAR_BUILD:-}" ] || plist "Set :CFBundleVersion $GRAMMAR_BUILD"
if [ -z "${GRAMMAR_VERSION:-}" ]; then
  COMMIT="$(git -C "$ROOT" rev-parse --short=7 HEAD 2>/dev/null || true)"
  [ -z "$COMMIT" ] || plist "Add :GrammarCommit string $COMMIT"
fi
if [ -n "${GRAMMAR_FEED_URL:-}" ] || [ -n "${GRAMMAR_UPDATE_KEY:-}" ]; then
  [ -n "${GRAMMAR_FEED_URL:-}" ] && [ -n "${GRAMMAR_UPDATE_KEY:-}" ] || { echo "Set both GRAMMAR_FEED_URL and GRAMMAR_UPDATE_KEY."; exit 2; }
  case "$GRAMMAR_FEED_URL" in
    https://*) ;;
    http://127.0.0.1[:/]*|http://localhost[:/]*)
      # A local test feed: plain HTTP to this Mac only.
      plist "Print :NSAppTransportSecurity" >/dev/null 2>&1 || plist "Add :NSAppTransportSecurity dict"
      plist "Set :NSAppTransportSecurity:NSAllowsLocalNetworking true" 2>/dev/null \
        || plist "Add :NSAppTransportSecurity:NSAllowsLocalNetworking bool true" ;;
    *) echo "GRAMMAR_FEED_URL must be https (or http on 127.0.0.1 / localhost)."; exit 2 ;;
  esac
  plist "Add :SUFeedURL string $GRAMMAR_FEED_URL"
  plist "Add :SUPublicEDKey string $GRAMMAR_UPDATE_KEY"
  plist "Add :SUEnableAutomaticChecks bool true"      # on from the first launch; the app says so (onboarding, Settings)
  plist "Add :SUScheduledCheckInterval integer 86400" # once a day
  plist "Add :SUEnableSystemProfiling bool false"     # nothing about the Mac is sent
  echo "Updater on: $GRAMMAR_FEED_URL"
fi

# Sign from the inside out: the updater's helpers, the framework, then the app. Same identity
# every build keeps the Accessibility grant.
FW="$APP/Contents/Frameworks/Sparkle.framework/Versions/B"
"${SIGN[@]}" "$FW/XPCServices/Installer.xpc"
"${SIGN[@]}" --preserve-metadata=entitlements "$FW/XPCServices/Downloader.xpc"
"${SIGN[@]}" "$FW/Autoupdate"
"${SIGN[@]}" "$FW/Updater.app"
"${SIGN[@]}" "$APP/Contents/Frameworks/Sparkle.framework"
"${SIGN[@]}" --identifier "$BUNDLE_ID" "$APP"
codesign --verify --deep --strict --verbose=1 "$APP"
echo "Built $APP ($CONFIG), signed by $IDENTITY"

if [ "$INSTALL" = 1 ]; then
  DEST="$HOME/Applications/Grammar.app"
  mkdir -p "$HOME/Applications"
  pkill -x Grammar 2>/dev/null && sleep 1 || true
  rm -rf "$DEST"
  cp -R "$APP" "$DEST"
  echo "Installed $DEST"
  open "$DEST"
fi
