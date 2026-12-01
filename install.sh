#!/usr/bin/env bash
set -e

# Automatically find Xcode if xcode-select points to CommandLineTools
if ! xcodebuild -version &>/dev/null; then
    if [ -d "/Applications/Xcode.app/Contents/Developer" ]; then
        export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
    else
        echo "❌ Ошибка: Xcode.app не найден в /Applications/Xcode.app."
        echo "Установите Xcode или настройте xcode-select:"
        echo "sudo xcode-select -s /Applications/Xcode.app/Contents/Developer"
        exit 1
    fi
fi

# Default stays Debug (the historical behavior); pass CONFIGURATION=Release for a
# hardened, non-debuggable install:
#   CONFIGURATION=Release ./install.sh
CONFIGURATION="${CONFIGURATION:-Debug}"

echo "🔨 Сборка Dynamic Notch ($CONFIGURATION)..."
xcodebuild -scheme boringNotch -configuration "$CONFIGURATION" -derivedDataPath .build build -quiet

APP_SRC=$(find .build/Build/Products -name "Boring Notch.app" -type d | head -n 1)

if [ -z "$APP_SRC" ]; then
    echo "❌ Ошибка: не удалось найти скомпилированное приложение."
    exit 1
fi

echo "📦 Установка в /Applications/Boring Notch.app..."
osascript -e 'tell application "Boring Notch" to quit' 2>/dev/null || true
sleep 1

# Replace the bundle instead of merging into it: `ditto` keeps files that only exist in the
# destination, so switching between Debug and Release used to leave a stale debug dylib behind.
STAGED_APP="/Applications/.Boring Notch.app.new"
rm -rf "$STAGED_APP"
ditto "$APP_SRC" "$STAGED_APP"
rm -rf "/Applications/Boring Notch.app"
mv "$STAGED_APP" "/Applications/Boring Notch.app"

# Stable designated requirement signing so TCC Accessibility permissions persist.
# Debug builds intentionally keep get-task-allow and the debug dylib, so Hardened
# Runtime (--options runtime) must ONLY be forced on Release builds. Sign nested code
# first, then the outer bundle without --deep so XPC/framework entitlements survive.
APP_PATH="/Applications/Boring Notch.app"
SIGN_OPTS=()
if [ "$CONFIGURATION" = "Release" ]; then
    SIGN_OPTS+=(--options runtime)
fi

if [ -d "$APP_PATH/Contents/Frameworks/MediaRemoteAdapter.framework" ]; then
    codesign --force --sign - "${SIGN_OPTS[@]}" --preserve-metadata=entitlements \
        "$APP_PATH/Contents/Frameworks/MediaRemoteAdapter.framework" 2>/dev/null || true
fi
if [ -d "$APP_PATH/Contents/XPCServices/BoringNotchXPCHelper.xpc" ]; then
    codesign --force --sign - "${SIGN_OPTS[@]}" --preserve-metadata=entitlements \
        "$APP_PATH/Contents/XPCServices/BoringNotchXPCHelper.xpc" 2>/dev/null || true
fi
codesign --force --sign - "${SIGN_OPTS[@]}" --preserve-metadata=entitlements \
    --requirements '=designated => identifier "theboringteam.boringnotch"' \
    "$APP_PATH" 2>/dev/null || true

# Clean build artifacts to avoid Spotlight duplicates
/System/Library/Frameworks/CoreServices.framework/Versions/Current/Frameworks/LaunchServices.framework/Versions/Current/Support/lsregister -u "$APP_SRC" 2>/dev/null || true
rm -rf .build

echo "🚀 Запуск Dynamic Notch..."
open "/Applications/Boring Notch.app"

echo "✅ Готово! Dynamic Notch успешно собран и запущен."
