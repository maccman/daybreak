---
name: daybreak-scheduled-report
description: Deliver checks, digests or monitoring results from an existing recurring local job to one Daybreak notification thread using the CLI. Use daybreak-notify for a one-off post.
---

# Report a scheduled result

If the job also reviews Daybreak email, use `daybreak-inbox` for that step. The inbox window must be open. Store a separate mail cursor per account in the job’s private state. Keep the report thread and run ID independent of the mail cursor. If the mailbox check fails, report the incomplete check under the job’s delivery rules. Never describe it as “no new mail”.

Preserve the user's schedule and delivery conditions. For “only on failure”, skip successes unless recovery was requested. Never change a schedule or add another channel without permission.

Run locally. Check `"$HOME/.local/bin/daybreak" notify --help` for `--status` and `--attention` before first use. If unavailable, report the need for a local runner or an updated CLI link from the intended Daybreak app’s Settings → Agents → Manage Skills. Never guess between Daybreak and Preview.

Keep the same source (`claude`, `codex` or `local`), agent label and thread key for this job. Use the actual run ID for `--id`, stable across retries and different for each new run. Omit it if unavailable. Never reuse the example IDs.

## Pass/fail checks

When recording each check, send exactly one result per run with `--status failure` or `--status success`. By default, repeats stay in history without reopening read or archived work. A failure goes to Needs you. A recovery appears in All with lower priority. Use the actual outcome, never infer success from missing data.

Example of a failed run

```sh
"$HOME/.local/bin/daybreak" notify --source claude --agent "Morning checks" --thread main-ci --id run-874 --status failure --title "Checkout tests failed on main" <<'DAYBREAK_FAILURE'
Two tests timed out. Review the checkout log in CI run 874 before merging.
DAYBREAK_FAILURE
```

Example of a later recovery

```sh
"$HOME/.local/bin/daybreak" notify --source claude --agent "Morning checks" --thread main-ci --id run-875 --status success --title "Checkout tests recovered" <<'DAYBREAK_RECOVERY'
All 24 tests passed on main in CI run 875.
DAYBREAK_RECOVERY
```

## Digests and other updates

Omit `--status`. Use `--attention fyi` for information or `--attention action` for a next step. For a blocker, say where the user can respond and what remains paused. A report cannot authorize work. Omit both flags when unsure. Optional cloud triage may then receive the title and an excerpt.

Summarize what changed and where to act. Exclude secrets, private correspondence and raw logs. Quote arguments and pass dynamic text on stdin with a quoted delimiter absent from the body. A zero exit means queued. Surface delivery failures in the job result.
