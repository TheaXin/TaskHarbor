#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
(cd monitor && /usr/bin/python3 -B -m unittest -v)
./scripts/swiftc.sh Sources/Inbox.swift Tests/InboxTests.swift -o .build/InboxTests
.build/InboxTests
./scripts/build.sh
echo "测试与演示渲染通过"
