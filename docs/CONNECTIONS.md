# Connecting your accounts

Open **Settings → Connections** with ⌘4. The Settings window opens alongside the inbox. Daybreak verifies Gmail against the mailbox profile and other services by importing recent results. It saves credentials in Keychain after validation. A successful import does not establish write access. If a send fails, check the original conversation before retrying.

The multi-account version starts with a fresh local inbox. Reconnect your accounts in **Settings → Connections**. Earlier inbox files remain on disk. Local drafts, notes and settings from those files are not imported.

## Gmail

1. Choose **Add Account → Gmail**. Google sign-in requests read-only Google Contacts access for names, photos and address suggestions. If you previously declined it, choose **Manage → Reconnect** to grant access.
2. Choose **Sign In with Google** and complete the browser prompt. A build without a configured client asks for a [desktop client](GOOGLE.md). Use **Import Desktop Client** to load its JSON. For temporary connections you can use an access token that cannot refresh itself.
3. Daybreak requests offline Gmail read/write access and your profile. You can decline Contacts and still use Gmail. Connecting does not enable Gmail triage. The browser redirects to an ephemeral loopback port. Daybreak checks the state value and uses PKCE.

Choose **Add Account → Gmail** to sign in with another address. Mail from both accounts appears together. Use **View → Filter → Gmail account** to narrow the list or search results. Press ⌘R to refresh all active accounts. Each account’s **Manage** menu lets you sync, pause, reconnect or disconnect that address independently. Reconnect requires the same Google account and preserves import progress.

With **Settings → General → Check for messages → Automatically**, Daybreak checks Gmail every 10 seconds while active and every minute while running in the background. It also checks when you open Daybreak, return to it or wake your Mac. Other services refresh every 10 minutes. A paused account, a retry delay or a scheduled import batch keeps its own timing.

Choose **Manually** to check only on request. On upgrade, manual sync stays manual and fixed intervals become **Automatically**.

Additional mailboxes start with external AI automation disabled. Allow it for each address under **Connections → External AI** before enabling cloud or CLI triage or setting up a [new mail agent](MCP.md#run-an-agent-on-new-mail). On-device sorting follows your Gmail triage preferences and continues when you turn off external automation.

Daybreak opens the local inbox before reading credentials. If macOS requires Keychain approval, choose **Allow Access** in the inbox or press ⌘R for **Sync Now**. You can continue reading local conversations while sync waits.

The first import uses Gmail’s unread labels. Opening, archiving and snoozing in Daybreak are local actions. To explicitly change read status for an entire Gmail thread, open **More actions → Gmail Read Status**. Reconnect older read/send-only accounts for that capability.

When you connect a Gmail account, Daybreak downloads the 20 newest Inbox conversations across all categories and every starred Inbox conversation, regardless of age. Each conversation includes the full thread. A star on any message puts the conversation in **Priority**. Gmail’s Important label alone doesn’t qualify. Choose **All** to see every active conversation.

Daybreak then downloads missing conversations from the last 30 days of Inbox and Sent, newest first. Existing accounts start this one-time import on their next sync. Inbox mail appears in **All** and Sent-only conversations appear in Search. With Gmail triage enabled for Apple Intelligence or d3, each batch joins the local review queue. Outstanding requests from the last seven days can appear in Priority. You can also pin a conversation in **All** to put it in Priority. Importing older mail won’t trigger cloud triage or automatic drafting.

Each batch checks for new mail, sent messages and changes before downloading older conversations. Starring an older Inbox conversation in Gmail brings it into Priority, even if it was only available in Search. Daybreak saves progress on this Mac and continues in batches of up to eight conversations. If Google limits the import, Daybreak retries after a delay. Reconnecting keeps your place. In manual mode, use **Continue Import** or **Sync Now** for each batch. The sidebar shows import progress separately from AI review.

### Gmail search

Press **⌘K** and choose **All**, or press **⌘F**. Type an address like `anna@example.org` to search conversations on this Mac. To look beyond synced mail, check the address or account count beside **Search Gmail** and click it or press **⇧⌘F**. This sends the current query to Gmail. You can also use Gmail operators such as `from:anna@example.org before:2025/01/01`. Gmail can match a sender [anywhere in the conversation](https://developers.google.com/workspace/gmail/api/guides/threads).

Use **View → Filter → Gmail account** to limit the search to one address. Otherwise Daybreak searches the active Gmail accounts with available access. Paused accounts and accounts awaiting Keychain permission are skipped. Clear incompatible filters such as a local category to see **Search Gmail**. The account picker at the bottom controls bulk imports only.

The sidebar shows up to eight Gmail matches per account at a time, followed by any additional local matches. Use **More** beside Gmail to keep looking. A cloud marks a conversation you haven’t downloaded. Opening it saves the full thread in local search and leaves Gmail’s read status alone. Search never starts triage or automatic drafting. Local results remain available offline. Choose **Retry** for failed accounts or **Local only** to drop the Gmail results. Editing the query starts a fresh local search.

### Import earlier mail

To go further back, press ⌘F, select the account at the bottom of Search and choose **Load Earlier Mail**. Review the dates and confirm. Each confirmation goes back another 30 days from the earliest window already covered. Daybreak searches Inbox and Sent and normally skips conversations already on this Mac. This import keeps your search terms on this Mac. These additional imports stay in Search and out of unread counts and AI triage until you move a conversation to Inbox, star it in the Gmail Inbox or receive a reply.

If [Gmail’s sync history](https://developers.google.com/workspace/gmail/api/guides/sync) expires, Daybreak warns you that it may have missed mail and resumes from the current point. Use **Load Earlier Mail** to search backwards from that point. While covering the gap, Daybreak also refreshes matching conversations on this Mac to recover missed replies. Upgrading keeps downloaded mail and any earlier mail import you requested.

### Sending mail

Compose with ⌘N. The sender defaults to the first connected Gmail account or the one selected in the current account filter. Use the address at the top of the composer to change it. Replies and saved reply drafts stay with the account that received the conversation. Use simple email addresses or @handles separated by commas. Daybreak sends from the connected primary address. It uses the name set for that address in Gmail’s **Send mail as** settings, then your Google profile name if the setting is blank. If neither name is available, the sender is just your email address. Check the recipients and attachment names in the editor. **Send** starts a five-second countdown. Click **Undo** to edit the draft before Daybreak submits it to Gmail. Reply All includes visible To and Cc recipients and excludes your primary address. Check aliases manually. View plain text or a text rendering of HTML. New drafts and attachment copies stay on this Mac. The outgoing file limit is 18 MB combined. Encrypted content, complex address formats and remote Gmail drafts should be handled in Gmail.

**To** and **Cc** suggest people you’ve emailed from the selected account, even if you haven’t saved them in Google Contacts. Daybreak checks the visible recipients of sent messages on this Mac, including archived conversations and earlier mail you imported. Each send counts once per address and carries half as much weight every 30 days. Type a name or address to narrow the list. If a message has no usable name, search by email address.

If a delivery is uncertain, use **Drafts & Documents → Check Sent**. Daybreak checks for matching sent messages. Inspect Sent in Gmail before retrying if a match is missing. Gmail can accept a message before it becomes searchable. A negative check keeps the delivery locked. **Review Again** warns of a possible duplicate and reopens the draft for review. It never resends automatically. Disconnecting Gmail also removes its local drafts and delivery records.

**People** stores local handles. The directory menu imports or exports a JSON array like the one below. Choose Human, Agent, Role or Group for each entry. Duplicate handles are rejected. Review address changes before sending and only import directories you trust.

```json
[
  {"name":"Finance","handle":"cfo","email":"finance@example.org","kind":"Agent"},
  {"name":"Marketing","handle":"cmo","email":"marketing@example.org","kind":"Human"}
]
```

See Google’s [desktop flow](https://developers.google.com/identity/protocols/oauth2/native-app) and [thread guide](https://developers.google.com/workspace/gmail/api/guides/threads).

## Slack

Install a [Slack app](https://api.slack.com/apps) in your workspace with **user token** scopes `search:read` and, to reply, `chat:write`. Reinstall after changing scopes. Paste the user token in Connections. A bot token won’t work for user search.

The default query is `to:me`. Edit it when connecting or under **Settings → Connections → Slack search** after connecting. Use a Slack search such as `in:launch` to change the imported messages. The app groups up to 40 recent matching messages by channel and parent timestamp. Results may show only part of a conversation. Replies use `chat.postMessage` with the original channel and thread timestamp. See [Slack search](https://docs.slack.dev/reference/methods/search.messages/) and [threaded replies](https://docs.slack.dev/reference/methods/chat.postMessage/).

## GitHub

Create a [classic personal access token](https://github.com/settings/tokens) with `notifications`. Grant only the repository access you need for content and commenting. Use `public_repo` for public repositories or `repo` where access to private repositories is required. Your organization may require separate SSO authorization.

Daybreak checks up to 25 unread notifications and imports issue and pull request subjects. It fetches the issue body and up to eight comments from the final page when accessible. Otherwise it shows the notification summary. A reply adds an issue conversation comment, including on pull requests. It never approves or merges the PR. See [notifications](https://docs.github.com/en/rest/activity/notifications) and [comments](https://docs.github.com/en/rest/issues/comments).

## Linear

Create a personal API key in [Linear’s security settings](https://linear.app/settings/account/security). Allow read access to the relevant teams and comment access if needed. Paste the key without a Bearer prefix.

Daybreak queries the 40 most recently updated assignments, skips completed or canceled issues, and imports up to eight recent comments per issue. Reply adds a comment. Closing a local thread leaves the Linear issue unchanged. See the [Linear GraphQL guide](https://linear.app/developers/graphql).

## Claude Code and Codex

Install [Claude Code](https://code.claude.com/docs/en/quickstart) or [Codex CLI](https://developers.openai.com/codex/cli/) and sign in from Terminal. Check that `claude --help` or `codex exec --help` runs. Recent versions with the options used by [Agent.swift](../Sources/DaybreakCore/Agent.swift) are required. Choose **Writing assistant** in **Settings → Agents → Suggested replies**. Under **Agents → Advanced**, expand a tool to choose its executable in Finder or enter an absolute path. Choose **Use Automatic Detection** to clear an override. Automatic detection prefers the copy of Codex inside ChatGPT when installed. Detection checks for a binary only. To use a signed-in CLI for priority and categories, choose it separately in [Settings → Triage](TRIAGE.md).

Manual requests include up to 20 recent messages and your writing preferences. The writing menu can include your current draft when revising it. Gmail’s **Suggest Reply** excludes drafts, team discussions and private notes.

For automatic suggestions, [run an agent on new mail](MCP.md#run-an-agent-on-new-mail) for each Gmail mailbox you choose. Existing hooks keep their settings. The retired priority drafting switch grants no access and starts no agent.

Both kinds of Gmail suggestions use **Writing preferences**. Turn on **Match my writing style** to include excerpts of up to three recent direct replies you sent to that person from the same mailbox. The agent can use them as examples of tone. Style matching and new mail agents start off. Your CLI may contact its model provider and use your plan or API quota.

## Disconnecting

Choose **Manage → Pause Sync** to keep data and stop automatic imports. **Resume Sync** checks for updates. Temporary failures retry with backoff when polling is enabled. Reconnect if access expires.

Choose **Manage → Disconnect and Remove Data** to remove a credential, local imports, pending drafts, workspace documents, private notes and sorting rules associated with that account. Other Gmail accounts keep their own messages and settings. Export any work to keep first. Revoke the app or token in the provider’s own settings to terminate authorization there.

## Conversation photos

Daybreak checks for a custom photo set in **People → … → Choose Photo**, then a unique Apple Contacts match if authorized, then your own Google profile or a saved Google contact. It can also match photos by email address in Google’s **Other contacts**. Daybreak uses **Other contacts** only for photos. A person listed there can appear in suggestions independently if you’ve emailed them. Google may have no photo for a sender.

For an existing connection, choose **Settings → Connections → Gmail → Manage → Reconnect** and allow Other contacts. Daybreak refreshes Google contacts when you connect or open the app. Use **Manage → Refresh Contacts** to refresh manually.

Official releases ask for Apple Contacts access when you connect your first account. If you already have an account, the request can appear when you first open the upgraded app. Daybreak only asks if macOS has no previous decision. Change access in **System Settings → Privacy & Security → Contacts**. If you previously turned off Apple Contacts photos in Daybreak, that choice still applies even when macOS allows access. Local builds, Preview and sample-only inboxes skip Apple Contacts. Google Contacts permissions are separate.

Daybreak automatically looks up BIMI logos for incoming Gmail messages that pass DMARC and have no contact photo. Messages imported before this feature need their headers refreshed by Gmail sync before they qualify. This lookup can reveal the sender domain and request time to outside services. See [privacy and limitations](../SECURITY.md#brand-logos). Daybreak shows initials when a logo is unavailable.

## Reading attachments

Gmail sync reads message text and attachment information. It makes no separate attachment download calls. [Gmail message parts](https://developers.google.com/workspace/gmail/api/reference/rest/v1/users.messages.attachments) can contain the file itself. Daybreak keeps those bytes with the message when present.

Opening a conversation lets Daybreak fetch visible photos and PDFs up to 8 MB each from Gmail to generate thumbnails. It waits briefly as you scroll and limits concurrent automatic downloads to three. Other files wait for a preview, drag or save. Daybreak never loads web images embedded in HTML mail. Detected signature logos and tracking pixels are omitted from the gallery. Use **Email details** to inspect them on an external message.

- Click a file or press **Space** when it has keyboard focus to open Quick Look.
- Drag to Finder or hover and use the download arrow. Right-click also offers **Save As…**.
- Downloaded preview files share a 100 MB session cache. Files larger than the cache require **Save As…**. A saved copy remains in the location you chose after the cache is cleared.
