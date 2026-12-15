#!/bin/bash
# Exercise the installed form of the command without touching a real inbox.
set -euo pipefail
cd "$(dirname "$0")/.."
resources="$PWD/build/Daybreak.app/Contents/Resources"
for skill in daybreak-notify daybreak-scheduled-report daybreak-decision daybreak-mail; do
  cmp "Resources/Skills/$skill/SKILL.md" "$resources/Skills/$skill/SKILL.md"
done
sandbox=$(mktemp -d)
trap 'rm -rf "$sandbox"' EXIT
export HOME="$sandbox"
mkdir -p "$HOME/.local/bin"
ln -s "$resources/daybreak" "$HOME/.local/bin/daybreak"
export PATH="$HOME/.local/bin:$PATH"
daybreak notify "Ready" "Please review." --agent "Build monitor"
printf '%s\n' 'One test failed.' | daybreak notify --source claude --agent CI --title "CI result" --thread main --id test-1
if daybreak notify "Blank" "" 2>/dev/null; then exit 1; fi
reports="$HOME/Library/Application Support/Daybreak/Reports"
files=("$reports"/notice-*.json)
test "${#files[@]}" -eq 2
for file in "${files[@]}"; do
  test "$(stat -f%OLp "$file")" = 600
  /usr/bin/python3 -I -m json.tool "$file" >/dev/null
done
test ! -e "$HOME/Library/Application Support/Daybreak/inbox.json"
test ! -e "$HOME/Library/Application Support/Daybreak/inbox.sqlite"
