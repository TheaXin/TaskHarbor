#!/bin/bash
set -euo pipefail
# Work around an old duplicate bridging map left by some Command Line Tools upgrades.
# Scope the overlay to this compiler invocation. No changes to the installed toolchain.
mkdir -p .build
tool="$(dirname "$(xcrun --find swiftc)")/../include/swift"
args=(-sdk "$(xcrun --show-sdk-path)")
if [[ -f "$tool/bridging.modulemap" && -f "$tool/module.modulemap" ]] && \
    grep -q 'module SwiftBridging' "$tool/bridging.modulemap" && \
    diff -q <(grep -v '^//' "$tool/bridging.modulemap") <(grep -v '^//' "$tool/module.modulemap") >/dev/null; then
    [[ -f .build/blank ]] || : > .build/blank
    /usr/bin/python3 - "$tool" <<'PY'
from pathlib import Path
import json, sys
root = {"type":"file", "name":str(Path(sys.argv[1]).resolve() / "module.modulemap"),
        "external-contents":str(Path(".build/blank").absolute())}
path = Path(".build/overlay.json")
spec = json.dumps({"version":0,"roots":[root]},ensure_ascii=False)
if not path.exists() or path.read_text() != spec:
    path.write_text(spec)
PY
    args=(-vfsoverlay "$PWD/.build/overlay.json" -Xcc -ivfsoverlay -Xcc "$PWD/.build/overlay.json")
fi
exec xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macosx13.0" "${args[@]}" "$@"
