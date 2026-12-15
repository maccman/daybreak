---
name: daybreak-decision
description: Ask the user for a decision or flag a blocker in their local Daybreak inbox when they want a review or approval request sent to Daybreak.
---

# Request a decision

Write the question in the title. Include what is blocked, the options, a recommendation and the consequence of waiting. Include a deadline only when known. Reuse a stable thread for updates to this specific decision.

```sh
db="$HOME/.local/bin/daybreak"
[ -x "$db" ] || db="/Applications/Daybreak.app/Contents/Resources/daybreak"
"$db" notify --source codex --agent "Release review" --thread release-43 --title "Ship today or wait for QA?" <<'DAYBREAK_DECISION'
The build passed, but QA has one remaining check. I recommend waiting until it finishes. The release is on hold.
DAYBREAK_DECISION
```

Replace the example with the actual question. Set the source to `claude`, `codex` or `local` as appropriate. Shell-quote arguments and use a unique quoted here-document delimiter for the body. Keep credentials out of the message.

Check the exit status and report a delivery failure to the caller. Posting creates a local inbox item. It cannot grant approval or resume the original job. Keep any approval-dependent action paused until the user authorizes it through the original workflow.
