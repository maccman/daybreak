---
name: daybreak-notify
description: Post a one-off result, reminder or status message to the user's local Daybreak inbox when they request a Daybreak notification.
---

# Post a notification

Write one short title and a message that explains the result and any next step. Use the name of the local agent or job as the sender. Choose `--source claude` for Claude Code, `--source codex` for Codex, or `--source local` for another tool.

Use the Daybreak CLI installed from Settings → Skills. If the link is absent, use the bundled executable. For example,

```sh
db="$HOME/.local/bin/daybreak"
[ -x "$db" ] || db="/Applications/Daybreak.app/Contents/Resources/daybreak"
"$db" notify --source codex --agent "Build monitor" --title "Release checks passed" <<'DAYBREAK_TEXT'
All 24 tests passed. The release notes are ready for review.
DAYBREAK_TEXT
```

Substitute the actual result. Keep dynamic text on stdin, use a quoted delimiter absent from the message, and shell-quote the subject and agent. A zero exit means queued, even when Daybreak is closed. Report failures to the caller. Do not duplicate a successful post or edit the inbox database.
