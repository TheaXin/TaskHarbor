#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
# Assemble outside iCloud Drive. File-provider metadata on .app directories can break signing.
stage="$(mktemp -d "${TMPDIR:-/tmp}/TaskHarbor.XXXXXXXX")"
app="$stage/TaskHarbor.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp -X .build/TaskHarbor "$app/Contents/MacOS/TaskHarbor"
cp -X monitor/requests_local.py "$app/Contents/Resources/requests_local.py"
mkdir "$app/Contents/Resources/hub"
cp -X hub/{hub.py,understand.py,capture.py,使用说明.txt} "$app/Contents/Resources/hub/"
cp -X Info.plist "$app/Contents/Info.plist"
iconutil -c icns .build/Harbor.iconset -o "$app/Contents/Resources/Harbor.icns"
/usr/bin/codesign --force --sign - "$app"
/usr/bin/codesign --verify --strict "$app"
/usr/bin/plutil -lint "$app/Contents/Info.plist"
if [[ -e .build/TaskHarbor.app ]]; then
    backup="$(mktemp -d .build/previous.XXXXXXXX)"
    mv .build/TaskHarbor.app "$backup/TaskHarbor.app"
fi
mv "$app" .build/TaskHarbor.app
rmdir "$stage"
echo "已构建 .build/TaskHarbor.app"
