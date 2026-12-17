#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
(cd hub && for f in test_*.py verify.py integration.py; do /usr/bin/python3 -IB "$f"; done)
./scripts/swiftc.sh Sources/TodoStore.swift Tests/TodoTests.swift -o .build/TodoTests
.build/TodoTests
(cd monitor && /usr/bin/python3 -B -m unittest -v)
./scripts/swiftc.sh Sources/Inbox.swift Tests/InboxTests.swift -o .build/InboxTests
.build/InboxTests
./scripts/build.sh
echo "测试与演示渲染通过"
