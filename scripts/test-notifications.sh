#!/bin/bash
# Exercise the installed form of the command without touching a real inbox.
set -euo pipefail
cd "$(dirname "$0")/.."
resources="$PWD/build/Daybreak.app/Contents/Resources"
cmp Resources/Sidebar.png "$resources/Sidebar.png"
test -f "$resources/../Frameworks/llama.framework/llama"
for notice in llama-LICENSE d3-LICENSE d3-NOTICE; do
  cmp "Resources/$notice" "$resources/$notice"
done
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
daybreak notify "Backup" "Complete" --thread daily --status success
if daybreak notify "Status" "Complete" --status failure 2>/dev/null; then exit 1; fi
if daybreak notify "Blank" "" 2>/dev/null; then exit 1; fi
name=Daybreak
if [[ "$(plutil -extract CFBundleIdentifier raw "$resources/../Info.plist")" = org.daybreak.preview ]]; then
  name="Daybreak Preview"
fi
reports="$HOME/Library/Application Support/$name/Reports"
printf '%s\n' 'Legacy report' | "$resources/daybreak-report" codex "Build report"
legacy=("$reports"/codex-*.txt)
test -f "$legacy"
files=("$reports"/notice-*.json)
test "${#files[@]}" -eq 3
for file in "${files[@]}"; do
  test "$(stat -f%OLp "$file")" = 600
  /usr/bin/python3 -I -m json.tool "$file" >/dev/null
done
test ! -e "$HOME/Library/Application Support/$name/inbox.json"
test ! -e "$HOME/Library/Application Support/$name/inbox.sqlite"
