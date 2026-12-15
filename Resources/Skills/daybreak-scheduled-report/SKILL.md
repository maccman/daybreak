---
name: daybreak-scheduled-report
description: Route a recurring local task's results to one Daybreak thread. Use for scheduled checks, digests and monitoring jobs that should report to Daybreak.
---

# Deliver a recurring result

Use this as the reporting step of an existing local job. Preserve the requested reporting frequency and any conditions such as “only on failure.” Do not create or change schedules unless requested.

Pick a short agent label and a stable thread key for this task. Reuse both on future runs. Put the new information in the title. Send a concise summary, any action needed, and relevant paths or links in the body. Keep secrets and raw logs out.

```sh
db="$HOME/.local/bin/daybreak"
[ -x "$db" ] || db="/Applications/Daybreak.app/Contents/Resources/daybreak"
"$db" notify --source claude --agent "Morning checks" --thread main-ci --id "run-874" --title "Two checks failed on main" <<'DAYBREAK_REPORT'
The checkout tests failed. Review the test report before merging.
DAYBREAK_REPORT
```

Replace the example with the actual run. Use the current host as the source (`claude`, `codex` or `local`). For `--id`, use a unique run ID that stays the same on retry. Omit the option if none exists. Never reuse a fixed example ID.

When the user wants a record of every check with alerts only on changes, keep the same `--thread` and send `--status success` or `--status failure` with each run. Use the actual check result. Omit status for ordinary digests or uncertain outcomes.

Quote shell arguments and use a quoted, unique here-document delimiter for the body. A successful exit means queued, not read. Report delivery errors in the task result. If the task runs in the cloud, explain that it needs a local runner with access to Daybreak. Do not add a second notification channel unless requested.
