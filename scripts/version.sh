#!/bin/bash
# A strictly increasing CFBundleVersion for ordered stable x.y.z releases.
set -euo pipefail
if ! [[ "${1:-}" =~ ^v(0|[1-9][0-9]{0,2})\.(0|[1-9][0-9]{0,2})\.(0|[1-9][0-9]{0,2})$ ]]; then
  echo 'Expected vX.Y.Z, each component between 0 and 999.' >&2
  exit 2
fi
build=$((BASH_REMATCH[1]*1000000 + BASH_REMATCH[2]*1000 + BASH_REMATCH[3] + 1))
echo "VERSION=${1#v}"
echo "BUILD_NUMBER=$build"
