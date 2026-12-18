#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
exec swift test --disable-keychain -j 2 -c release --enable-testable-imports \
  -Xswiftc -warnings-as-errors -Xswiftc -DINBOX_BENCHMARK --filter benchmarkInbox "$@"
