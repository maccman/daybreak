#!/bin/bash
# Pin the exact MiniLM conversion. This fixture is only for the offline retrieval test.
set -euo pipefail
cd "$(dirname "$0")/.."
revision=544f204f2eaa2d71361ffc74d6df7170285b286a
sha=263215c3cadd6e16740741a7624ab4cbb6c8e777688bd5331ecfbf5681c2f8ed
file=all-MiniLM-L6-v2-Q8_0.gguf
target=".build/$file"
mkdir -p .build
verify() {
  echo "$sha  $1" | shasum -a 256 -c - >/dev/null
}
if [[ -f "$target" ]] && verify "$target"; then exit 0; fi
temp=$(mktemp "$target.XXXXXX")
trap 'rm -f "$temp"' EXIT
curl --fail --silent --show-error --location --proto '=https' --retry 3 \
  "https://huggingface.co/second-state/All-MiniLM-L6-v2-Embedding-GGUF/resolve/$revision/$file" -o "$temp"
verify "$temp"
mv "$temp" "$target"
