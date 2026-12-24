# Спільне для release.sh і test-update.sh: пакування й список версій. Підключається через source.

SIGNING_NAME="Holos Local Signing"

# plist_get <Holos.app> <ключ>
plist_get() { /usr/libexec/PlistBuddy -c "Print :$2" "$1/Contents/Info.plist"; }

# make_dmg <Holos.app> <файл.dmg> — образ із посиланням на «Програми» і порадою для першого запуску
make_dmg() {
    local stage; stage=$(mktemp -d)
    cp -R "$1" "$stage/"
    ln -s /Applications "$stage/Applications"
    cp Resources/first-launch.txt "$stage/Якщо Holos не відкривається.txt"
    rm -f "$2"
    hdiutil create -quiet -volname Holos -srcfolder "$stage" -fs HFS+ -format UDZO "$2"
    rm -rf "$stage"
}

# write_appcast <вихід> <версія> <номер збірки> <адреса образу> <підпис: рядок від sign_update> <файл із новинами, HTML>
write_appcast() {
    cat > "$1" <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Holos</title>
    <item>
      <title>$2</title>
      <pubDate>$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')</pubDate>
      <sparkle:version>$3</sparkle:version>
      <sparkle:shortVersionString>$2</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion>
      <description><![CDATA[$(cat "$6")]]></description>
      <enclosure url="$4" type="application/octet-stream" $5 />
    </item>
  </channel>
</rss>
XML
    xmllint --noout "$1"
}
