#!/bin/bash
# Перевіряє оновлення наживо: копія Holos з власним ідентифікатором знаходить нову версію на локальному сервері,
# завантажує, замінює себе й перезапускається. Справжнього Holos, його даних і ключів не чіпає.
# Потрібна готова збірка: scripts/build.sh. На кілька секунд у рядку меню з'являться іконки тестових копій.
set -uo pipefail
cd "$(dirname "$0")/.."
source scripts/release-common.sh

SOURCE=build/Holos.app
[[ -d "$SOURCE" && -x Vendor/sparkle-bin/sign_update ]] || { echo "Спершу scripts/fetch-deps.sh і scripts/build.sh" >&2; exit 1; }
# pwd -P: система показує процеси за /private/var, а не /var
WORK=$(cd "$(mktemp -d)" && pwd -P); PORT=$((20000 + RANDOM % 20000)); FAILED=0
# Одна копія — у ~/Applications: лише там працює агент перезапуску, а він не має завадити заміні
mkdir -p "$HOME/Applications"
CASES=(good forged resigned)
id_of() { echo "io.github.ololower.holos.updatetest-$1-$PORT"; }
app_of() { [[ $1 == good ]] && echo "$HOME/Applications/Holos-updatetest-$PORT.app" || echo "$WORK/$1/Holos.app"; }
pid_of() { pgrep -f "^$(app_of "$1")/Contents/MacOS/Holos\$" | head -1; }
crashes() { ls "$HOME/Library/Logs/DiagnosticReports" 2>/dev/null | grep -c '^Holos-'; }

cleanup() {
    kill "$SERVER" 2>/dev/null
    for name in "${CASES[@]}"; do
        local id pid; id=$(id_of "$name"); pid=$(pid_of "$name")
        [[ -z "$pid" ]] || { kill "$pid"; sleep 1; }
        launchctl bootout "gui/$(id -u)/$id.watchdog" 2>/dev/null
        rm -rf "$HOME/Library/LaunchAgents/$id.watchdog.plist" "$HOME/Library/Application Support/$id" "$HOME/Library/Caches/$id" \
            "$HOME/Library/HTTPStorages/$id"
        # Порожній файл defaults лишає
        defaults delete "$id" 2>/dev/null; rm -f "$HOME/Library/Preferences/$id.plist"
    done
    rm -rf "$(app_of good)" "$WORK"
}
trap cleanup EXIT

# Одноразові ключі: справжній і чужий
cat > "$WORK/key.swift" <<'SWIFT'
import CryptoKit
import Foundation
let key = Curve25519.Signing.PrivateKey()
print(key.rawRepresentation.base64EncodedString(), key.publicKey.rawRepresentation.base64EncodedString())
SWIFT
read -r SECRET PUBLIC <<< "$(swift "$WORK/key.swift")"
read -r OTHER _ <<< "$(swift "$WORK/key.swift")"
printf %s "$SECRET" > "$WORK/key"; printf %s "$OTHER" > "$WORK/other"

# make_app <куди> <випадок> <версія> <номер збірки> <підпис>
make_app() {
    mkdir -p "$(dirname "$1")"; cp -R "$SOURCE" "$1"
    local plist="$1/Contents/Info.plist" set=/usr/libexec/PlistBuddy
    $set -c "Set :CFBundleIdentifier $(id_of "$2")" -c "Set :CFBundleShortVersionString $3" -c "Set :CFBundleVersion $4" "$plist"
    $set -c "Delete :SUFeedURL" -c "Delete :SUPublicEDKey" "$plist" >/dev/null 2>&1
    $set -c "Add :SUFeedURL string http://localhost:$PORT/$2/appcast.xml" -c "Add :SUPublicEDKey string $PUBLIC" \
        -c "Add :SUAutomaticallyUpdate bool true" -c "Add :HolosUpdateTest bool true" \
        -c "Add :NSAppTransportSecurity dict" -c "Add :NSAppTransportSecurity:NSAllowsLocalNetworking bool true" "$plist"
    codesign --force --sign "$5" "$1" 2>/dev/null
}

echo "<ul><li>Перевірка</li></ul>" > "$WORK/notes.html"
security find-certificate -c "$SIGNING_NAME" >/dev/null 2>&1 || { echo "Потрібен scripts/setup-signing.sh" >&2; exit 1; }
for name in "${CASES[@]}"; do
    signer="$SIGNING_NAME"; key="$WORK/key"
    [[ $name == forged ]] && key="$WORK/other"   # оновлення підписав хтось інший
    [[ $name == resigned ]] && signer="-"        # ключ оновлень той самий, а підпис застосунку змінився
    mkdir -p "$WORK/site/$name"
    make_app "$WORK/new-$name/Holos.app" "$name" 2.0 2000000 "$signer"
    make_dmg "$WORK/new-$name/Holos.app" "$WORK/site/$name/Holos.dmg"
    write_appcast "$WORK/site/$name/appcast.xml" 2.0 2000000 "http://localhost:$PORT/$name/Holos.dmg" \
        "$(Vendor/sparkle-bin/sign_update --ed-key-file "$key" "$WORK/site/$name/Holos.dmg")" "$WORK/notes.html"
    make_app "$(app_of "$name")" "$name" 1.0 1000000 "$SIGNING_NAME"
done
python3 -m http.server "$PORT" --bind 127.0.0.1 --directory "$WORK/site" > "$WORK/server.log" 2>&1 &
SERVER=$!; disown
sleep 1

check() { if [[ "$2" == "$3" ]]; then echo "✓ $1"; else echo "✗ $1: «$2», а мало бути «$3»"; FAILED=1; fi; }
requirement() { codesign -d -r- "$1" 2>&1 | sed -n 's/^designated => //p'; }
CRASHES=$(crashes); START=$(date '+%Y-%m-%d %H:%M:%S')
BEFORE=$(requirement "$(app_of good)")
open -g -n "$(app_of good)"
# Оновлення триває близько двох секунд, тож старий процес запам'ятовуємо одразу
for _ in $(seq 50); do OLD=$(pid_of good); [[ -n "$OLD" ]] && break; sleep 0.05; done
open -g -n "$(app_of forged)"; open -g -n "$(app_of resigned)"
for _ in $(seq 40); do
    [[ "$(plist_get "$(app_of good)" CFBundleShortVersionString 2>/dev/null)" == 2.0 && -n "$(pid_of good)" && "$(pid_of good)" != "$OLD" \
        && "$(plist_get "$(app_of resigned)" CFBundleShortVersionString 2>/dev/null)" == 2.0 ]] && break
    sleep 1
done
sleep 13  # агент перезапуску спрацьовує раз на 10 с: він не має ні впасти, ні запустити другу копію

APP=$(app_of good)
check "оновилося" "$(plist_get "$APP" CFBundleShortVersionString)" 2.0
check "перезапустилося саме, одна копія" "$(pgrep -f "^$APP/Contents/MacOS/Holos\$" | wc -l | tr -d ' ')" 1
check "це новий процес" "$([[ -n "$OLD" && "$(pid_of good)" != "$OLD" ]] && echo так || echo ні)" так
check "підпис цілий" "$(codesign --verify --deep --strict "$APP" 2>&1)" ""
check "для macOS це той самий застосунок, дозволи лишаються" "$(requirement "$APP")" "$BEFORE"
check "macOS не перепитує про запуск" "$(xattr -p com.apple.quarantine "$APP" 2>/dev/null)" ""
check "агент перезапуску працює" "$(launchctl print "gui/$(id -u)/$(id_of good).watchdog" 2>/dev/null | sed -n 's/.*last exit code = //p')" 0
check "чуже оновлення відхилено" "$(plist_get "$(app_of forged)" CFBundleShortVersionString)" 1.0
check "чуже оновлення завантажувалося" "$(grep -c 'GET /forged/Holos.dmg' "$WORK/server.log")" 1
check "зі зміненим підписом застосунку оновлюється теж" "$(plist_get "$(app_of resigned)" CFBundleShortVersionString)" 2.0
check "звітів про збій не додалося" "$(crashes)" "$CRASHES"
if [[ $FAILED == 1 ]]; then
    /usr/bin/log show --start "$START" --info --predicate 'subsystem == "io.github.ololower.holos" OR (process == "Holos" AND subsystem CONTAINS "sparkle")' --style compact | cut -c1-220 | tail -40
fi
exit $FAILED
