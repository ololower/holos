#!/bin/bash
# Збирає Holos.app у build/. З прапорцем --install ще й копіює в /Applications і запускає.
# HOLOS_FEED_URL — звідки збірка бере оновлення (ставить scripts/release.sh); без нього вона сама не оновлюється.
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ ! -d Vendor/whisper.xcframework || ! -f Resources/ggml-silero-v6.2.0.bin ]]; then
    echo "Немає залежностей — спершу запустіть scripts/fetch-deps.sh" >&2
    exit 1
fi

# Package.swift перевіряє, чи є Vendor/tinyasr.xcframework, — кеш маніфесту цього не помітив би
swift build -c release --arch arm64 --manifest-cache none
# Тека з результатом залежить від версії Swift (.build/arm64-apple-macosx/release, .build/out/Products/Release…)
BIN_PATH="$(swift build -c release --arch arm64 --manifest-cache none --show-bin-path)"

APP=build/Holos.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Frameworks" "$APP/Contents/Resources"
cp "$BIN_PATH/Holos" "$APP/Contents/MacOS/Holos"
cp Resources/Info.plist "$APP/Contents/Info.plist"
# swift build записує версією SDK найстарішу підтримувану macOS (14.0), і система малює вікна в старому
# вигляді, для сумісності. Записуємо справжню версію SDK — тоді елементи такі, як у самій macOS
MIN_OS="$(/usr/libexec/PlistBuddy -c "Print :LSMinimumSystemVersion" Resources/Info.plist)"
vtool -set-build-version macos "$MIN_OS" "$(xcrun --sdk macosx --show-sdk-version)" -replace \
    -output "$APP/Contents/MacOS/Holos" "$APP/Contents/MacOS/Holos" 2>/dev/null
# Коміт, з якого зібрано, — видно в меню Holos («Версія …»). Номер збірки — кількість комітів:
# завжди зростає. Версію (CFBundleShortVersionString) піднімають вручну в Resources/Info.plist
/usr/libexec/PlistBuddy -c "Add :HolosCommit string $(git describe --always --dirty 2>/dev/null || echo невідомо)" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $(git rev-list --count HEAD 2>/dev/null || echo 1)" "$APP/Contents/Info.plist"
cp Resources/ggml-silero-v6.2.0.bin Resources/AppIcon.icns "$APP/Contents/Resources/"
cp -R Vendor/whisper.xcframework/macos-arm64_x86_64/whisper.framework "$APP/Contents/Frameworks/"
mkdir "$APP/Contents/Resources/licenses"
cp Resources/licenses/*.txt "$APP/Contents/Resources/licenses/"
cp LICENSE "$APP/Contents/Resources/licenses/Holos.txt"
if [[ -d Vendor/Sparkle.xcframework ]]; then
    cp -R Vendor/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework "$APP/Contents/Frameworks/"
    # Служби XPC потрібні лише застосункам у пісочниці
    rm -rf "$APP/Contents/Frameworks/Sparkle.framework/XPCServices" "$APP/Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices"
    cp Vendor/Sparkle.xcframework/LICENSE "$APP/Contents/Resources/licenses/Sparkle.txt"
fi
if [[ -n "${HOLOS_FEED_URL:-}" ]]; then
    /usr/libexec/PlistBuddy -c "Add :SUFeedURL string $HOLOS_FEED_URL" "$APP/Contents/Info.plist"
fi
if [[ -d Vendor/tinyasr.xcframework ]]; then
    cp Vendor/tinyasr.xcframework/LICENSE "$APP/Contents/Resources/licenses/TinyASR.txt"
fi

# Локальний сертифікат (scripts/setup-signing.sh) — дозволи переживають перезбирання.
# Без нього ad-hoc: після кожного перезбирання дозволи доведеться надавати знову.
IDENTITY="Holos Local Signing"
if ! security find-certificate -c "$IDENTITY" >/dev/null 2>&1; then
    echo "Сертифіката «${IDENTITY}» немає — підписую ad-hoc (запустіть scripts/setup-signing.sh)"
    IDENTITY="-"
fi
codesign --force --sign "$IDENTITY" "$APP/Contents/Frameworks/whisper.framework"
if [[ -d Vendor/Sparkle.xcframework ]]; then
    for part in Versions/B/Autoupdate Versions/B/Updater.app ""; do
        codesign --force --sign "$IDENTITY" "$APP/Contents/Frameworks/Sparkle.framework/$part"
    done
fi
codesign --force --sign "$IDENTITY" "$APP"
echo "Зібрано: $(pwd)/$APP"

# Перше встановлення: жодної моделі ще немає — беремо типову (українська, англійська, російська), щоб диктувати
# можна було одразу. Для вже встановлених моделей нічого не змінюється
MODELS="$HOME/Library/Application Support/Holos/models"
if ! compgen -G "$MODELS/ggml-*.bin" >/dev/null && ! compgen -G "$MODELS/parakeet-*-coreml" >/dev/null \
    && ! compgen -G "$MODELS/tinyasr/*.tzf" >/dev/null; then
    if [[ "${1:-}" == "--install" && -d Vendor/tinyasr.xcframework ]]; then
        "$APP/Contents/MacOS/Holos" --download-tinyasr en-ru-uk \
            || echo "Модель не завантажилася — це можна зробити в Holos: Налаштування → «Розпізнавання»" >&2
    else
        echo "Моделі розпізнавання ще немає: виберіть її в налаштуваннях Holos або запустіть scripts/download-model.sh parakeet-ultra"
    fi
fi

if [[ "${1:-}" == "--install" ]]; then
    pkill -x Holos 2>/dev/null && sleep 1 || true
    rm -rf /Applications/Holos.app
    cp -R "$APP" /Applications/Holos.app
    open /Applications/Holos.app
    echo "Встановлено й запущено: /Applications/Holos.app"
fi
