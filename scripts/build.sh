#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/Harbor.iconset
./scripts/swiftc.sh -whole-module-optimization Sources/*.swift -o .build/TaskHarbor
.build/TaskHarbor --render
for dim in 16 32 128 256 512; do
    sips -z "$dim" "$dim" .build/icon.png --out ".build/Harbor.iconset/icon_${dim}x${dim}.png" >/dev/null
    n=$((dim * 2))
    sips -z "$n" "$n" .build/icon.png --out ".build/Harbor.iconset/icon_${dim}x${dim}@2x.png" >/dev/null
done
./scripts/package.sh
