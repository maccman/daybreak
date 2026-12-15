# Local agent notifications

A scheduled check can leave a message in Daybreak even if the app is closed. Any process running as your Mac user with access to the helper and queue can post. A cloud-only runner cannot reach this local folder.

## Set up a local agent

1. Drag Daybreak into Applications. Press **⌘,** in Daybreak and choose **Skills**.
2. Select **Claude Code**, **Codex**, or **Other folder**. Click **Sync All**, or install just one skill. Repeat for each agent you want to use. The default folders are [`~/.claude/skills`](https://code.claude.com/docs/en/skills) and [`~/.agents/skills`](https://developers.openai.com/codex/skills/). For a custom location choose the parent directory that should contain each named skill folder.
3. Click **Install CLI** for a link in `~/.local/bin/daybreak`. The short command works when that directory is on your PATH. **Copy Example** copies an absolute path that also works in a scheduler with a limited PATH. The app bundle includes `/Applications/Daybreak.app/Contents/Resources/daybreak`.
4. Choose **Send Test Notification** to check the inbox. Open **Inbox** with **⌘1**. The test report appears alongside other conversations. Press **E** to archive it.

### Choose the appropriate skill

| Skill | Use it for |
| --- | --- |
| [daybreak-notify](../Resources/Skills/daybreak-notify/SKILL.md) | One result, reminder or handoff |
| [daybreak-scheduled-report](../Resources/Skills/daybreak-scheduled-report/SKILL.md) | Recurring checks and digests in a stable thread |
| [daybreak-decision](../Resources/Skills/daybreak-decision/SKILL.md) | A blocker, options and a request for a decision |
| [daybreak-mail](../Resources/Skills/daybreak-mail/SKILL.md) | Receive and answer [email requests](AGENT-MAIL.md) in an agent’s own mailbox |

Example instruction for an existing [Claude Code Desktop scheduled task](https://code.claude.com/docs/en/desktop-scheduled-tasks)

> Use the daybreak-scheduled-report skill at the end of each run. Post one summary to Daybreak only if a check failed or recovered. Use source claude, agent “Morning CI” and thread “main-ci”. Include the failing check and a link to the run. Use the workflow run ID for deduplication. If nothing changed, stay quiet. Report delivery failures in the task result.

Run the task once while present to review any permissions. Start a new session if the agent has cached its skill list. Installing a skill never creates a schedule or changes system notification settings. A decision request waits for the user's actual approval in the original workflow.

## Post from the shell

```sh
daybreak notify "Report complete" "Your March summary is ready." --agent "Finance"

printf '%s\n' 'The checkout test timed out. Please review the log.' | \
  "$HOME/.local/bin/daybreak" notify --source claude --agent "Morning CI" \
  --thread main-ci --id run-813 --title "Checkout test failed"
```

- Use positional title and message, or `--title` and `--body`. Omitting the message reads UTF-8 text on stdin. Use stdin for output from other tools and avoid putting sensitive data in command arguments. The encoded entry must fit in 1 MB.
- `--agent` names the sender. `--source` accepts `claude`, `codex` or `local`. A custom name defaults to local. Source and name are labels supplied by the caller.
- With `--thread`, keep the source, agent and key stable to append to one thread. A new event reopens a closed thread. Hidden and snoozed threads keep their state. Without a thread, each new event is a separate message.
- For recurring checks, supply `--thread daily --status success` or `--thread daily --status failure`. This bypasses model classification. Each run is saved. With **Only alert on changes** enabled, repeats keep the current read and archive state. A failure moves to Needs you and recovery returns to Following. You can turn this behavior off in the row menu.
- Use a different `--id` per event and reuse it only on retries. Its scope is the source, agent and optional thread. Omitting it creates a fresh ID.
- A successful exit means the message is queued. Daybreak saves the thread before removing the queue file. It checks on launch, on activation, on ⌘R and every 30 seconds while open. The CLI also signals an open app immediately. Existing `daybreak-report` jobs continue to work.

Use **View options → Agent reports only** in Inbox to focus on local reports. You can combine this with **Unread only**, source and category filters. The sidebar counts all unread conversations in Inbox. The Dock badge counts all unread agent reports in Inbox, including routine updates. **Needs you** tracks actions independently of unread status. Reading clears the unread indicator. A thread stays in the inbox until you take action. Use **Archive** to close it or **Later** to snooze it. Daybreak stores messages locally and never executes them. A new run adds to the original report history.

If a report is malformed or oversized, Daybreak moves the original to **Rejected Reports** in Application Support. Choose **Show Files**, correct the file in place, then choose **Retry**. Symbolic links are ignored.

## Optional priority and categories

Enable **Agent notifications** in **Settings → Triage** to send new notification subjects and excerpts to your selected triage provider for classification. The app can rank and categorize messages without changing your agents or their schedules. Read [automatic triage](TRIAGE.md) for the data sent, setup and fallback behavior.

## Keep skills current

Settings compares each bundled file to the selected local copy when you open Skills, return to the app or click **Check Again**. **Update available** means the last installed file is intact and the bundled content changed. **Locally edited** means the installed file changed. **Different copy** indicates an existing file with no matching installation record.

Choose **Resync…** for one file or **Resync All…** to update changed files and install missing ones. Review the listed files, then choose **Back Up and Overwrite**. Daybreak backs up replaced files under `~/Library/Application Support/Daybreak/Skill Backups`. Click **Show Backups** to recover the original. A file changed during review requires a fresh check. Daybreak skips linked skill folders and files and leaves unrelated files alone.

If you move the app, use **Relink CLI** to point its existing command at the new location. The CLI stays inside the app so it updates with Daybreak.
