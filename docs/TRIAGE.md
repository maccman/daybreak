# OpenAI triage

Daybreak can classify incoming agent notifications and messages from Gmail, Slack, GitHub and Linear. Every source starts with local sorting. You can enable just **Agent notifications** and keep all connected accounts on local sorting.

## Set it up

1. In **Settings → Triage**, enter a project [OpenAI API key](https://platform.openai.com/api-keys). OpenAI bills [API usage separately from ChatGPT](https://developers.openai.com/api/docs/quickstart).
2. Click **Test and Save**. This sends a [fictional release approval request](decisions-example.json) to OpenAI. Daybreak displays its category, priority and elapsed request time in milliseconds. A successful test saves the key in macOS Keychain.
3. Turn on the sources you want. For a local test, enable **Agent notifications**, then click **Send Test Notification** in **Settings → Skills**. You can also send a realistic test from Terminal with Daybreak in Applications.

```sh
/Applications/Daybreak.app/Contents/Resources/daybreak notify \
  "Deploy blocked" "The checkout tests failed. Please review the build log now." \
  --source claude --agent "Morning CI" --thread main-ci
```

Select **Notifications** (⌘5). Use the category menu to focus on a single type of message. It appears when the list has categorized messages. You can also search by category with ⌘K. The categories are Decision, Blocker, Review, Task, Scheduling, Finance, Update and Other.

## Timing and routing

The app imports new items immediately using its local rules. A running Daybreak receives a signal from the local command. If the app is closed, processing starts on its next launch. Connected accounts use their own sync interval. Set **Settings → General → Check for messages** to **Every minute** for faster polling, or press ⌘R. The default is ten minutes.

For each eligible new or changed thread, Daybreak asks two independent multiple-choice questions in a single [OpenAI Decisions API](https://developers.openai.com/api/docs/guides/decisions) request using `gpt-6-luna`. Gmail adds two probability questions to the same request, one for a direct request and one for a substantive response. At 85% or higher the thread can flag a possible request or an answer to an open request. These hints never assign an owner, link a reply or resolve a request. Explicit [email requests](REQUESTS.md), matching replies and authenticated observer updates keep their local routing. The native Swift client shares its HTTP session across requests. Up to four requests can run concurrently. Local notifications go ahead of waiting account imports.

| Attention | Priority | Account messages | Agent notifications |
| --- | --- | --- | --- |
| Time-sensitive | 4 | Needs you | Needs you |
| Action needed | 3 | Needs you | Needs you |
| For information | 2 | Following | Needs you |
| Routine update | 1 | Following | Needs you |

Daybreak uses a category at 70% confidence or higher and applies priority and routing at 80% or higher. These are starting thresholds. Lower-confidence results keep the local priority or leave the category blank. A classification never closes a thread, hides it, clears unread status, grants approval, starts another agent or sends a reply. Automatic drafting is a separate setting that uses the initial local sorting.

Matching rules, snoozes, sample threads, private agent conversations and your own replies skip classification. A new message can reopen a previously closed thread. Daybreak discards stale results when the thread changes or you move it. A burst of queued reports for the same task yields one decision for the latest report at import.

## Data and failures

- Each request includes the source type, up to the first 320 UTF-8 bytes of the subject and 1,600 bytes of the latest incoming message. Agent names and account identifiers are omitted as separate fields. The excerpt itself can contain private information, including quoted text. Review [OpenAI’s API data controls](https://developers.openai.com/api/docs/guides/your-data) before enabling sensitive sources.
- Turning on a source does not scan previously stored items. Initial Gmail backfill skips automation. Subsequent new imports, including pending agent reports, are eligible. Existing classifications stay visible after switching off a source.
- Turn a source off to cancel pending work. **Remove** deletes the saved key from this Mac and disables all sources. Replacing the key resets the source selection. Revoke a key at OpenAI if you need to invalidate it.
- Requests have a five-second network timeout. If a request fails, Daybreak keeps local sorting, cancels queued requests and pauses new requests for a minute. It does not replay that backlog. Open **Settings → Triage** to inspect the issue or test the connection again.

## Try the same request in Terminal

The [official OpenAI CLI](https://developers.openai.com/api/reference/cli) is optional. With `OPENAI_API_KEY` configured for your shell, run this from the repository root. It makes one billable request with the sample data. The key saved by Daybreak stays in Keychain.

```sh
brew install openai/tools/openai
openai decisions create < docs/decisions-example.json
```

The app and the example use the same input and questions. A test checks they stay in sync.
