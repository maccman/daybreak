---
name: rocket-notify
description: Post a one-off result, reminder, blocker or decision request to the user's local Rocket inbox when requested. Use the local notification CLI for one-way alerts. For recurring delivery use rocket-scheduled-report.
---

# Notify the Mac owner

Use `rocket notify` to post a new report, even when Rocket is closed. To review customer email, add a private note to an existing email thread or suggest a reply, use `rocket-inbox` with the Rocket CLI or MCP. A notification cannot update an email conversation.

Use the link installed by Rocket → Settings → Agents → Manage Skills. Check `"$HOME/.local/bin/rocket" notify --help` for `--attention` before first use. If missing or outdated, report the setup problem and ask the user to install or relink the CLI in the intended app. Never guess between Rocket and Preview.

Pick the attention level from what the person needs to do.

- Use `--attention fyi` for a result with no next step. It appears in All.
- Use `--attention action` for a review, blocker, reminder requiring action or decision. It goes to Needs you. Lead with the question and say **where to respond**. Include the recommendation, what is waiting and any known deadline.
- Omit the flag if genuinely unsure. Optional cloud triage may receive the title and a message excerpt. Keep secrets, private correspondence and raw logs out of all reports.

Choose **one** example and substitute the actual task. Use `--source codex`, `claude` or `local` for the tool posting. Name the agent or job. Use the same `--id` only when retrying the same event. Omit it if no stable event ID exists.

```sh
"$HOME/.local/bin/rocket" notify --source codex --agent "Build monitor" --attention fyi --id build-874 --title "Release checks passed" <<'ROCKET_TEXT'
All 24 checks passed. The release notes are ready.
ROCKET_TEXT
```

For a decision, reuse the same source, agent and thread for updates. Give each update a fresh event ID.

```sh
"$HOME/.local/bin/rocket" notify --source codex --agent "Release review" --attention action --thread release-43 --id qa-request-43 --title "Ship today or wait for QA?" <<'ROCKET_DECISION'
I recommend waiting for the remaining checkout test. Shipping now would skip that check. Reply in the Codex task “Release 43” to choose. The release is paused.
ROCKET_DECISION
```

Reports are one-way. Posting never grants approval or resumes work. Keep approval-dependent work paused until authorized in the original workflow. If a teammate needs to answer by email, use an addressed email request with appropriate authorization.

Pass dynamic text on stdin, using a quoted delimiter absent from the body. Shell-quote each argument. A zero exit means queued, even while Rocket is closed. Report delivery failures to the caller. Never duplicate a successful post or edit the inbox database.
