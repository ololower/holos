#!/bin/bash
# Випуск нової версії: збирає, пакує, підписує й створює на GitHub чернетку релізу.
# Користувачі побачать оновлення, коли ви натиснете в чернетці «Publish release».
#
#   scripts/release.sh             чернетка релізу з гілки main
#   scripts/release.sh --dry-run   лише файли в build/release, без GitHub, з будь-якої гілки
#
# Потрібні два ключі, обидва у зв'язці ключів login. Без них оновити вже встановлені копії не вийде:
#   «Holos Local Signing» — підпис застосунку. За ним macOS пам'ятає дозволи
#   ключ Sparkle, запис «holos» — підпис оновлень. Відкрита частина — SUPublicEDKey в Info.plist
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/release-common.sh

REPO="ololower/holos"
# Відбиток сертифіката, яким підписано всі випуски. З іншим у людей злетять дозволи
SIGNING_SHA1="03A58836D32EDB03B4A217AA7EE83C11CA445949"
KEY_ACCOUNT="holos"
OUT=build/release

fail() { echo "✗ $*" >&2; exit 1; }
DRY_RUN=""; [[ "${1:-}" == "--dry-run" ]] && DRY_RUN=1

VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Resources/Info.plist)
TAG="v$VERSION"

[[ "$(security find-certificate -c "$SIGNING_NAME" -Z | awk '/SHA-1/{print $3}')" == "$SIGNING_SHA1" ]] \
    || fail "Сертифікат «${SIGNING_NAME}» не той, яким підписано попередні випуски"
[[ "$(Vendor/sparkle-bin/generate_keys --account "$KEY_ACCOUNT" -p 2>/dev/null)" == "$(/usr/libexec/PlistBuddy -c "Print :SUPublicEDKey" Resources/Info.plist)" ]] \
    || fail "Ключ Sparkle «${KEY_ACCOUNT}» не збігається з SUPublicEDKey в Info.plist"
if [[ -z "$DRY_RUN" ]]; then
    # Акаунт власника репозиторію, навіть якщо в gh зараз активний інший. Активний не змінюється
    OWNER="${REPO%%/*}"
    GH_TOKEN=$(gh auth token -h github.com --user "$OWNER" 2>/dev/null) && [[ -n "$GH_TOKEN" ]] \
        || fail "gh не знає акаунта «${OWNER}»: увійдіть через gh auth login -h github.com -p ssh --skip-ssh-key -w"
    export GH_TOKEN
    [[ "$(gh api "repos/$REPO" --jq .permissions.push)" == true ]] || fail "Акаунт «${OWNER}» не може створювати релізи в $REPO"
    git fetch --quiet --tags origin
    [[ -z "$(git status --porcelain)" ]] || fail "Є незакомічені зміни"
    [[ "$(git rev-parse HEAD)" == "$(git rev-parse origin/main)" ]] || fail "Випускаємо лише те, що вже в origin/main"
    ! gh release view "$TAG" -R "$REPO" >/dev/null 2>&1 || fail "Реліз $TAG уже є: підніміть версію в Resources/Info.plist"
fi

scripts/fetch-deps.sh
[[ -d Vendor/tinyasr.xcframework && -d Vendor/Sparkle.xcframework ]] || fail "Для випуску потрібні TinyASR і Sparkle"
HOLOS_FEED_URL="https://github.com/$REPO/releases/latest/download/appcast.xml" scripts/build.sh

APP=build/Holos.app
codesign --verify --deep --strict "$APP"
rm -rf "$OUT"; mkdir -p "$OUT"
DMG="$OUT/Holos-$VERSION.dmg"
make_dmg "$APP" "$DMG"

# Що нового: коміти «Версія X: …» від попереднього випуску
PREVIOUS=$(git describe --tags --abbrev=0 --match 'v*' HEAD 2>/dev/null || true)
if [[ -n "$PREVIOUS" ]]; then
    git log --format=%s "$PREVIOUS..HEAD" | sed -nE 's/^Версія [0-9.]+: /- /p' > "$OUT/notes.md"
fi
[[ -s "$OUT/notes.md" ]] || echo "- Перший випуск" > "$OUT/notes.md"
{ echo "<ul>"; sed -E 's/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g; s/^- (.*)/<li>\1<\/li>/' "$OUT/notes.md"; echo "</ul>"; } > "$OUT/notes.html"

SIGNATURE=$(Vendor/sparkle-bin/sign_update --account "$KEY_ACCOUNT" "$DMG")
write_appcast "$OUT/appcast.xml" "$VERSION" "$(plist_get "$APP" CFBundleVersion)" \
    "https://github.com/$REPO/releases/download/$TAG/Holos-$VERSION.dmg" "$SIGNATURE" "$OUT/notes.html"

# TinyASR має ліцензію GPL: разом із застосунком викладаємо й код, з якого його зібрано
TINYASR_COMMIT=$(cat Vendor/tinyasr.version)
TINYASR_SOURCE="$OUT/tinyasr-${TINYASR_COMMIT:0:7}-source.tar.gz"
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
git init --quiet "$TMP/tinyasr"
git -C "$TMP/tinyasr" remote add origin https://github.com/dkaraush/tinyasr.git
git -C "$TMP/tinyasr" sparse-checkout set --no-cone '/Cargo.toml' '/Cargo.lock' '/LICENSE' '/README.md' '/src/' '/include/'
git -C "$TMP/tinyasr" fetch --quiet --depth 1 --filter=blob:none origin "$TINYASR_COMMIT"
git -C "$TMP/tinyasr" -c advice.detachedHead=false checkout --quiet "$TINYASR_COMMIT"
tar -czf "$TINYASR_SOURCE" --exclude .git -C "$TMP" tinyasr

cat > "$OUT/release.md" <<MD
## Що нового

$(cat "$OUT/notes.md")

## Встановлення

Потрібен Mac на Apple Silicon з macOS 14 або новішою.

1. Завантажте \`Holos-$VERSION.dmg\` і перетягніть Holos у «Програми».
2. Відкрийте Holos. macOS скаже, що не може його перевірити: у Holos немає платного підпису Apple. Натисніть «Готово».
3. Системні параметри → «Приватність і безпека» → «Все одно відкрити». Це потрібно лише раз.

Наступні версії Holos запропонує сам.

## Ліцензія

Код Holos має ліцензію MIT. Готовий застосунок містить TinyASR, тому поширюється на умовах GPL-3.0-or-later. Код Holos для цієї версії — у тезі \`$TAG\`, код TinyASR — у файлі \`$(basename "$TINYASR_SOURCE")\`.
MD

echo "✓ Holos $VERSION, збірка $(plist_get "$APP" CFBundleVersion):"
ls -lh "$OUT" | awk 'NR>1{print "  "$5"\t"$9}'
[[ -z "$DRY_RUN" ]] || { echo "Пробний випуск: на GitHub нічого не надіслано"; exit 0; }

gh release create "$TAG" -R "$REPO" --draft --target "$(git rev-parse HEAD)" --title "Holos $VERSION" \
    --notes-file "$OUT/release.md" "$DMG" "$OUT/appcast.xml" "$TINYASR_SOURCE"
echo "Чернетку створено. Перегляньте її й натисніть «Publish release» — тоді оновлення побачать усі."
