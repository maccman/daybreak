# Automatic triage

Daybreak can classify incoming agent notifications and messages from Gmail, Slack, GitHub and Linear. Every source starts with local sorting. You can enable just **Agent notifications** and keep all connected accounts on local sorting.

## Choose how to sort

Open **Settings → Triage → Sort with**. **Local Rules Only** is the default. No account is required for local sorting.

| Option | Setup | Usage |
| --- | --- | --- |
| Codex CLI · ChatGPT | Run `codex login` in Terminal and choose ChatGPT. Check `codex login status`. | [Codex uses your ChatGPT plan](https://learn.chatgpt.com/docs/auth). Triage requires access to GPT-6 Luna. |
| Claude Code | Run `claude auth login` in Terminal and sign in with your Claude account. Check `claude auth status`. | [Claude print mode uses plan limits](https://support.claude.com/en/articles/15036540-use-the-claude-agent-sdk-with-your-claude-plan). |
| OpenAI Decisions · API Key | Enter a project [OpenAI API key](https://platform.openai.com/api-keys) and click **Test and Save**. The key is saved in macOS Keychain after a successful test. | [API usage is billed separately](https://developers.openai.com/api/docs/quickstart). |

For either CLI, click **Test** to classify a fictional approval request. No API key is needed in Daybreak. Your installed CLI signs in directly with its provider and sends data to its cloud service. Plan limits, workspace policies and any enabled extra usage charges apply. Daybreak checks the login method before each classification. If the CLI is signed out, reports an API key, or fails, sorting stays local. Daybreak never falls back to a different provider.

Use an up-to-date CLI. Automatic detection prefers the Codex executable bundled with ChatGPT when available. You can override either path in **Settings → Agents**. The writing assistant is a separate choice.

## Turn on individual sources

Turn on the sources you want. To try it, enable **Agent notifications**, then click **Send Test Report to Inbox** in the same pane. You can also send a fictional test from Terminal with Daybreak in Applications.

```sh
/Applications/Daybreak.app/Contents/Resources/daybreak notify \
  "Deploy blocked" "The checkout tests failed. Please review the build log now." \
  --source claude --agent "Morning CI" --thread main-ci
```

Open **Inbox** (⌘1). In **View options**, choose **Agent reports only**. Use the category menu to focus on a single type of message. You can also search by category with ⌘K. The categories are Decision, Blocker, Review, Task, Scheduling, Finance, Update and Other.

## Timing and routing

The app imports new items immediately using its local rules. A running Daybreak receives a signal from the local command. If the app is closed, processing starts on its next launch. Connected accounts use their own sync interval. Set **Settings → General → Check for messages** to **Every minute** for faster polling, or press ⌘R. The default is ten minutes.

Each eligible new or changed thread gets a priority and category. With Gmail, the classifier also estimates whether a message asks for work or provides a substantive answer. Daybreak shows a hint at 85% or higher. These hints never assign an owner, link a reply or resolve a request. Explicit [email requests](REQUESTS.md), matching replies and authenticated observer updates keep their local routing.

- The CLI queue runs one classification at a time. [Codex exec](https://learn.chatgpt.com/docs/non-interactive-mode) and [Claude print mode](https://code.claude.com/docs/en/headless) return structured JSON. Confidence values are model estimates. Starting a fresh process per message can take several seconds.
- The optional [OpenAI Decisions API](https://developers.openai.com/api/docs/guides/decisions) uses `gpt-6-luna` with up to four concurrent requests. It asks the multiple-choice questions and Gmail predicates in one request.
- In either queue, new local notifications go ahead of waiting account imports.

| Attention | Priority | Account messages | Agent notifications |
| --- | --- | --- | --- |
| Time-sensitive | 4 | Needs you | Needs you |
| Action needed | 3 | Needs you | Needs you |
| For information | 2 | Following | Following |
| Routine update | 1 | Following | Following |

Daybreak uses a category at 70% confidence or higher and applies priority and routing at 80% or higher. These are starting thresholds. Lower-confidence results keep the local priority or leave the category blank. A classification never closes a thread, hides it, clears unread status, grants approval, starts another agent or sends a reply. Automatic drafting is a separate setting that uses the initial local sorting.

Matching rules, snoozes, sample threads, private agent conversations and your own replies skip classification. A new message can reopen a previously closed thread. Daybreak discards stale results when the thread changes or you move it. A burst of queued reports for the same task yields one decision for the latest report at import.

## Data and failures

- Each request includes the source type, up to the first 320 UTF-8 bytes of the subject and 1,600 bytes of the latest incoming message. Agent names and account identifiers are omitted as separate fields. The excerpt itself can contain private information, including quoted text. Review your chosen provider’s data policies before enabling sensitive sources.
- Turning on a source does not scan previously stored items. Initial Gmail backfill skips automation. Subsequent new imports, including pending agent reports, are eligible. Existing classifications stay visible after switching off a source.
- Turn a source off to cancel pending work. Changing providers or editing the active CLI path turns off all sources. Switching away from Decisions leaves its saved key in Keychain. Choose Decisions and click **Remove** to delete it. Replacing a key also resets the source selection. Revoke a key at OpenAI if you need to invalidate it.
- API requests time out after five seconds. CLI login checks allow ten seconds and classifications allow 45 seconds. If a request fails, Daybreak keeps local sorting, cancels queued requests and pauses new requests for a minute. Daybreak remembers up to 50 skipped inputs in memory. **Settings → Triage → Retry skipped classifications** submits only unchanged messages still allowed for the same provider and source. Quitting drops this retry list.

## Test the optional Decisions API in Terminal

The [official OpenAI CLI](https://developers.openai.com/api/reference/cli) is optional. With `OPENAI_API_KEY` configured for your shell, run this from the repository root. It makes one billable request with the sample data. The key saved by Daybreak stays in Keychain.

```sh
brew install openai/tools/openai
openai decisions create < docs/decisions-example.json
```

The app’s API test and the example use the same input and questions. A test checks they stay in sync.
