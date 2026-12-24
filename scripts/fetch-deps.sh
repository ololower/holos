#!/bin/bash
# Завантажує залежності збірки: whisper.cpp і Sparkle (xcframework), детектор мовлення Silero VAD і TinyASR.
# TinyASR — типова модель; збирається з коду, тому потребує Rust. Без нього Holos збереться без цього рушія.
# Версії зафіксовано, кожен файл перевіряється за SHA-256 з офіційних джерел.
set -euo pipefail
cd "$(dirname "$0")/.."

WHISPER_BUILD="b5130" # whisper.cpp v1.9.4
WHISPER_SHA256="033a43b0174e8cf9b366f72e4a428cdcf126f93ad1c87d3fa119a96bed6f231a"
SPARKLE_VERSION="2.11.1"
SPARKLE_SHA256="a2117a9371eae8058cee212525e16c0613b553ab068e66e70642e3b0a3ef9628"
TINYASR_COMMIT="b96f6cd1c8d98f86b74098f58cad70a89b64b7c6"
VAD_FILE="ggml-silero-v6.2.0.bin"
VAD_SHA256="2aa269b785eeb53a82983a20501ddf7c1d9c48e33ab63a41391ac6c9f7fb6987"

verify() {
    local actual
    actual=$(shasum -a 256 "$1" | awk '{print $1}')
    if [[ "$actual" != "$2" ]]; then
        echo "Контрольна сума не збігається: $1" >&2
        echo "  очікувалося: $2" >&2
        echo "  отримано:    $actual" >&2
        return 1
    fi
}

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

if [[ -d Vendor/whisper.xcframework && "$(cat Vendor/whisper.version 2>/dev/null)" == "$WHISPER_BUILD" ]]; then
    echo "✓ whisper.cpp ${WHISPER_BUILD} уже є"
else
    echo "Завантажую whisper.cpp ${WHISPER_BUILD} (57 МБ)…"
    curl -fL --progress-bar -o "$TMP/whisper.zip" \
        "https://github.com/ggml-org/whisper.cpp/releases/download/${WHISPER_BUILD}/whisper-${WHISPER_BUILD}-xcframework.zip"
    verify "$TMP/whisper.zip" "$WHISPER_SHA256"
    unzip -q "$TMP/whisper.zip" -d "$TMP/unpacked"
    rm -rf Vendor/whisper.xcframework
    mkdir -p Vendor
    mv "$TMP/unpacked/build-apple/whisper.xcframework" Vendor/
    echo "$WHISPER_BUILD" > Vendor/whisper.version
    echo "✓ whisper.cpp ${WHISPER_BUILD} → Vendor/whisper.xcframework"
fi

if [[ -f "Resources/$VAD_FILE" ]] && verify "Resources/$VAD_FILE" "$VAD_SHA256" 2>/dev/null; then
    echo "✓ Silero VAD уже є"
else
    echo "Завантажую Silero VAD (0,9 МБ)…"
    curl -fL --progress-bar -o "$TMP/$VAD_FILE" "https://huggingface.co/ggml-org/whisper-vad/resolve/main/$VAD_FILE"
    verify "$TMP/$VAD_FILE" "$VAD_SHA256"
    mv "$TMP/$VAD_FILE" "Resources/$VAD_FILE"
    echo "✓ Silero VAD → Resources/$VAD_FILE"
fi

# Оновлення готових збірок; у Vendor/sparkle-bin — sign_update і generate_keys для scripts/release.sh
if [[ -d Vendor/Sparkle.xcframework && "$(cat Vendor/sparkle.version 2>/dev/null)" == "$SPARKLE_VERSION" ]]; then
    echo "✓ Sparkle ${SPARKLE_VERSION} уже є"
else
    echo "Завантажую Sparkle ${SPARKLE_VERSION}…"
    curl -fL --progress-bar -o "$TMP/sparkle.zip" \
        "https://github.com/sparkle-project/Sparkle/releases/download/${SPARKLE_VERSION}/Sparkle-for-Swift-Package-Manager.zip"
    verify "$TMP/sparkle.zip" "$SPARKLE_SHA256"
    unzip -q "$TMP/sparkle.zip" -d "$TMP/sparkle"
    mkdir -p Vendor
    rm -rf Vendor/Sparkle.xcframework Vendor/sparkle-bin
    mv "$TMP/sparkle/Sparkle.xcframework" Vendor/
    mv "$TMP/sparkle/bin" Vendor/sparkle-bin
    cp "$TMP/sparkle/LICENSE" Vendor/Sparkle.xcframework/LICENSE
    echo "$SPARKLE_VERSION" > Vendor/sparkle.version
    echo "✓ Sparkle ${SPARKLE_VERSION} → Vendor/Sparkle.xcframework"
fi

# TinyASR (GPL-3.0-or-later): лише код, без моделей — вони в репозиторії важать понад гігабайт, а мовні
# пакети Holos завантажує сам. Цілість коду гарантує хеш коміту. Не потрібен — HOLOS_WITHOUT_TINYASR=1
if [[ -n "${HOLOS_WITHOUT_TINYASR:-}" ]]; then
    rm -rf Vendor/tinyasr.xcframework Vendor/tinyasr.version
    echo "– TinyASR пропущено (HOLOS_WITHOUT_TINYASR)"
elif [[ -d Vendor/tinyasr.xcframework && "$(cat Vendor/tinyasr.version 2>/dev/null)" == "$TINYASR_COMMIT" ]]; then
    echo "✓ TinyASR ${TINYASR_COMMIT:0:7} уже є"
elif ! command -v cargo >/dev/null; then
    echo "– Типову модель TinyASR пропущено: немає Rust. Встановіть його (https://rustup.rs) і запустіть скрипт знову — або завантажте іншу модель: scripts/download-model.sh parakeet-ultra"
else
    echo "Збираю TinyASR ${TINYASR_COMMIT:0:7}…"
    SRC="$TMP/tinyasr"
    git init --quiet "$SRC"
    git -C "$SRC" remote add origin https://github.com/dkaraush/tinyasr.git
    git -C "$SRC" sparse-checkout set --no-cone '/Cargo.toml' '/LICENSE' '/README.md' '/src/' '/include/'
    git -C "$SRC" fetch --quiet --depth 1 --filter=blob:none origin "$TINYASR_COMMIT"
    git -C "$SRC" -c advice.detachedHead=false checkout --quiet "$TINYASR_COMMIT"
    (cd "$SRC" && MACOSX_DEPLOYMENT_TARGET=14.0 cargo build --quiet --release --features c-api --target aarch64-apple-darwin)
    mkdir -p "$TMP/tinyasr-headers"
    cp "$SRC/include/tinyasr.h" "$TMP/tinyasr-headers/"
    printf 'module CTinyASR {\n    header "tinyasr.h"\n    export *\n}\n' > "$TMP/tinyasr-headers/module.modulemap"
    mkdir -p Vendor
    rm -rf Vendor/tinyasr.xcframework
    xcodebuild -create-xcframework -library "$SRC/target/aarch64-apple-darwin/release/libtinyasr.a" \
        -headers "$TMP/tinyasr-headers" -output Vendor/tinyasr.xcframework >/dev/null
    cp "$SRC/LICENSE" Vendor/tinyasr.xcframework/LICENSE
    echo "$TINYASR_COMMIT" > Vendor/tinyasr.version
    echo "✓ TinyASR ${TINYASR_COMMIT:0:7} → Vendor/tinyasr.xcframework"
fi
