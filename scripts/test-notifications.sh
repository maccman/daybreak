#!/bin/bash
# Exercise the installed form of the command without touching a real inbox.
set -euo pipefail
cd "$(dirname "$0")/.."
resources="$PWD/build/Daybreak.app/Contents/Resources"
cmp Resources/Sidebar.png "$resources/Sidebar.png"
test ! -e "$resources/all-MiniLM-L6-v2-Q8_0.gguf"
test -f "$resources/../Frameworks/llama.framework/llama"
for notice in llama-LICENSE d3-LICENSE d3-NOTICE; do
  cmp "Resources/$notice" "$resources/$notice"
done
for skill in daybreak-notify daybreak-scheduled-report daybreak-inbox daybreak-mail; do
  cmp "Resources/Skills/$skill/SKILL.md" "$resources/Skills/$skill/SKILL.md"
done
cmp Resources/Skills/daybreak-decision.md "$resources/Skills/daybreak-decision.md"
test ! -e "$resources/Skills/daybreak-decision/SKILL.md"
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
if daybreak notify "Ambiguous" "Review" --thread daily --attention fyi --status failure 2>/dev/null; then exit 1; fi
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
test ! -e "$HOME/Library/Application Support/$name/inbox-v2.sqlite"

# Exercise the examples with the installed link, without evaluating Markdown as shell code.
/usr/bin/python3 -I - "$resources/Skills" "$reports" <<'PYTEST'
import json, os, pathlib, re, shlex, subprocess, sys
skills, reports = map(pathlib.Path, sys.argv[1:])
cli = pathlib.Path(os.environ["HOME"]) / ".local/bin/daybreak"
# Exercise the installed inbox entry point without contacting any open app or live mailbox.
usage = subprocess.run([str(cli), "--help"], text=True, capture_output=True, timeout=10, check=True).stdout
for cmd in ("accounts", "inbox", "read", "update", "note", "suggest", "archive", "notify", "mcp"):
    assert f"daybreak {cmd}" in usage
invalid = subprocess.run([str(cli), "update", "example", "--account", "samples", "--note", "-", "--json"],
                         input="private", text=True, capture_output=True, timeout=10)
assert invalid.returncode == 1 and not invalid.stdout and "--version" in invalid.stderr
assert "private" not in invalid.stderr
# Initialization and discovery are offline, even in a release build.
requests = [
    {"id": 0, "method": "initialize", "params": {"protocolVersion": "2025-11-25",
     "capabilities": {}, "clientInfo": {"name": "fixture", "version": "1"}}},
    {"method": "notifications/initialized"},
    {"id": "list", "method": "tools/list"},
]
wire = "".join(json.dumps(dict(jsonrpc="2.0", **message)) + "\n" for message in requests)
process = subprocess.run([str(cli), "mcp"], input=wire, capture_output=True, text=True, timeout=10, check=True)
hello, listing = map(json.loads, process.stdout.splitlines())
assert hello["id"] == 0 and hello["result"]["protocolVersion"] == "2025-11-25"
assert listing["id"] == "list" and {tool["name"] for tool in listing["result"]["tools"]} == {
    "list_accounts", "list_conversations", "read_conversation", "update_conversation",
    "list_contacts", "search_contacts", "upsert_contact", "delete_contact"
}
help_text = subprocess.check_output([cli, "contacts", "--help"], text=True)
for verb in ("list", "search", "upsert", "delete"):
    assert "daybreak contacts " + verb in help_text
bad = subprocess.run([cli, "contacts", "delete", "fixture"], capture_output=True, text=True, timeout=10)
assert bad.returncode != 0 and not bad.stdout and "--version" in bad.stderr
blocks = re.compile(r"^\x60{3}sh\n(.+?) <<'(\w+)'\n(.+?)\n\2\n\x60{3}$", re.M | re.S)
checks = []
for name, flag, expected in [
    ("daybreak-notify", "attention", ["fyi", "action"]),
    ("daybreak-scheduled-report", "status", ["failure", "success"]),
]:
    examples = blocks.findall((skills / name / "SKILL.md").read_text())
    assert len(examples) == len(expected)
    for (line, _, body), value in zip(examples, expected):
        cmd, *args = shlex.split(line)
        assert cmd == "$HOME/.local/bin/daybreak" and args[0] == "notify"
        before = set(reports.iterdir())
        subprocess.run([str(cli), *args], input=body + "\n", text=True, check=True)
        (queued,) = set(reports.iterdir()) - before
        item = json.loads(queued.read_text())
        assert item[flag] == value and item["body"].strip() == body
        if flag == "status":
            checks.append(item)
assert all(checks[0][key] == checks[1][key] for key in ("source", "agent", "thread"))
assert checks[0]["event"] != checks[1]["event"]
PYTEST
