# Connecting your accounts

Open **Settings → Connections** with ⌘4. The Settings window opens alongside the inbox. Daybreak verifies Gmail against the mailbox profile and other services by importing recent results. It saves credentials in Keychain after validation. A successful import does not establish write access. If a send fails, check the original conversation before retrying.

The multi-account version starts with a fresh local inbox. Reconnect your accounts in **Settings → Connections**. Earlier inbox files remain on disk. Local drafts, notes and settings from those files are not imported.

## Gmail

1. Choose **Gmail → Connect**. Google sign-in requests read-only Google Contacts access for names, photos and address suggestions. If you previously declined it, choose **Manage → Reconnect** to grant access.
2. Choose **Sign In with Google** and complete the browser prompt. A build without a configured client asks for a [desktop client](GOOGLE.md). Use **Import Desktop Client** to load its JSON. For temporary connections you can use an access token that cannot refresh itself.
3. Daybreak requests offline Gmail read/write access and your profile. You can decline Contacts and still use Gmail. Connecting does not enable Gmail triage. The browser redirects to an ephemeral loopback port. Daybreak checks the state value and uses PKCE.

Choose **Add Gmail Account** to sign in with another address. Mail from both accounts appears together. Use **View → Filter → Gmail account** to narrow the list or search results. Press ⌘R to refresh all active accounts. Each account’s **Manage** menu lets you sync, pause, reconnect or disconnect that address independently. Reconnect requires the same Google account and preserves import progress.

Additional mailboxes start with cloud and CLI triage and automatic drafting disabled. Turn these features on or off for each address under **Connections → External AI automation for Gmail**, even if only one mailbox remains. On-device sorting follows your Gmail triage preferences and continues when you turn off external automation.

Daybreak opens the local inbox before reading credentials. If macOS requires Keychain approval, choose **Allow Access** in the inbox or press ⌘R for **Sync Now**. You can continue reading local conversations while sync waits.

The first import uses Gmail’s unread labels. Opening, archiving and snoozing in Daybreak are local actions. To explicitly change read status for an entire Gmail thread, open **More actions → Gmail Read Status**. Reconnect older read/send-only accounts for that capability.

Daybreak opens **Inbox** as soon as you connect Gmail. It checks for up to 16 recent Primary conversations first, then imports the last 30 days of Inbox and Sent in the background. You can read and reply while the import continues.

To search further back, press ⌘F, select the account at the bottom of Search and choose **Load Earlier Mail**. Each confirmation adds the previous 30 days of Inbox and Sent to local search. Only the date range and folders go into the Gmail query. Older conversations stay out of the inbox, unread counts and AI triage until you move one into the inbox or receive a new reply.

Daybreak saves progress on this Mac. After the first batch it downloads up to eight threads at a time and saves the remaining IDs with the history cursor. The sidebar shows Gmail import progress separately from AI review. Settings shows how many threads remain. New arrivals take priority. If Google limits the import, Daybreak keeps the connection and retries after a delay. In manual mode, use **Continue Import** in the sidebar or **Sync Now** for each subsequent batch. It stores full returned conversations including sent-only messages. Later syncs use Gmail history. If the cursor expires, the app reloads the window, extending it back to the previous sync, and checks known conversations. Local history survives upstream archival. With Gmail enabled for on-device AI, Daybreak also reviews eligible inbox mail from the last 30 days locally. To apply a cloud provider to unresolved historical inbox messages, choose [Triage Existing Mail](TRIAGE.md#sort-mail-already-in-daybreak). Confirmed new arrivals during the import can use an enabled triage provider. [Gmail synchronization](https://developers.google.com/workspace/gmail/api/guides/sync)

Compose with ⌘N. The sender defaults to the first connected Gmail account or the one selected in the current account filter. Use the address at the top of the composer to change it. Replies and saved reply drafts stay with the account that received the conversation. Use simple email addresses or @handles separated by commas. Daybreak sends from the connected primary address. It uses the name set for that address in Gmail’s **Send mail as** settings, then your Google profile name if the setting is blank. If neither name is available, the sender is just your email address. Check the recipients and attachment names in the editor. **Send** starts a five-second countdown. Click **Undo** to edit the draft before Daybreak submits it to Gmail. Reply All includes visible To and Cc recipients and excludes your primary address. Check aliases manually. View plain text or a text rendering of HTML. New drafts and attachment copies stay on this Mac. The outgoing file limit is 18 MB combined. Encrypted content, complex address formats and remote Gmail drafts should be handled in Gmail.

If a delivery is uncertain, use **Drafts & saved → Check Sent**. Daybreak checks for matching sent messages. Inspect Sent in Gmail before retrying if a match is missing. Gmail can accept a message before it becomes searchable. A negative check keeps the delivery locked. **Review Again** warns of a possible duplicate and reopens the draft for review. It never resends automatically. Disconnecting Gmail also removes its local drafts and delivery records.

**People** stores local handles. The directory menu imports or exports a JSON array like the one below. Choose Human, Agent, Role or Group for each entry. Duplicate handles are rejected. Review address changes before sending and only import directories you trust.

```json
[
  {"name":"Finance","handle":"cfo","email":"finance@example.org","kind":"Agent"},
  {"name":"Marketing","handle":"cmo","email":"marketing@example.org","kind":"Human"}
]
```

See Google’s [desktop flow](https://developers.google.com/identity/protocols/oauth2/native-app) and [thread guide](https://developers.google.com/workspace/gmail/api/guides/threads).

## Google Drive, Docs and Sheets

[See the screenshot walkthrough](google-drive/README.md)

Connect one account under **Google Drive**. It can differ from your Gmail address. Reconnect checks the Drive account identity before replacing the credential. To switch accounts, disconnect the old one first. [Set up Google sign-in and choose permissions](GOOGLE.md#google-drive-docs-and-sheets).

- Press **⌘9** or choose **Go → Google Drive**. Search sends the file name query to Google. Filter by type, browse folders, or switch to **Starred** or **Shared with me**. Choose **Load More** for the next page. The ordinary sidebar search and Quick Lookup search imported conversations locally.
- Double-click a Doc or Sheet to preview it. Docs shows text and table values across tabs. Sheets shows formatted values in up to A1–Z100 of a visible grid tab. Open the original in your browser for editing, other file types or the complete layout. A preview button under a recognized file link fetches the file only when clicked.
- Choose **New** to create a Doc from plain text or a Sheet from tab-separated rows. Choose **Preview table** to check the rows or **Edit table** to change them. Sheets treats every value as text. You can also choose **Google Docs…** in a workspace document or **Export to Google Sheets…** in Tracked Requests. Review the destination account and contents before choosing **Create**. These actions create separate files in My Drive. Future edits in Daybreak stay local. If creation is interrupted, check Drive before trying again.
- Use **Insert Google Drive Link…** in the new message or full reply menu, or the link button in an inline reply. This appends a URL to the draft. Check sharing in Google before sending.

Each sync checks up to 20 recently modified files and one page of up to 50 [comment threads](https://developers.google.com/workspace/drive/api/reference/rest/v3/comments/list) per file modified in the last 30 days. Each open comment becomes a conversation with its replies and up to 500 characters of quoted context. A resolved comment moves to Archive when seen again. Archiving in Daybreak leaves the original open. Older, inaccessible and deleted threads can remain in local history. **Refresh Comment** checks a specific thread even outside the recent window.

By default, Daybreak can reply only on files authorized for this app, and only if your account can comment. To reply elsewhere, reconnect and enable **Allow replies on existing Drive files**. Google requires full Drive access in that mode. Daybreak shows the file, comment, account and reply for confirmation, then checks the current comment revision before posting. Other people with access to the file may see the reply. Check Google before retrying any uncertain delivery.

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

Install [Claude Code](https://code.claude.com/docs/en/quickstart) or [Codex CLI](https://developers.openai.com/codex/cli/) and sign in from Terminal. Check that `claude --help` or `codex exec --help` runs. Recent versions with the options used by [Agent.swift](../Sources/DaybreakCore/Agent.swift) are required. Choose the writing assistant in **Settings → Agents**. Expand a tool to choose its executable in Finder or enter an absolute path. Choose **Use Automatic Detection** to clear an override. Automatic detection prefers the copy of Codex inside ChatGPT when installed. Detection checks for a binary only. To use a signed-in CLI for priority and categories, choose it separately in [Settings → Triage](TRIAGE.md).

A request includes up to 20 recent messages and your writing preferences. Private notes from earlier versions stay out of the prompt. Drafting can include the current reply draft. Style matching may add up to three previous replies to the same correspondent in that account. Automatic drafting submits up to three changed priority threads per service per sync, excluding Drive comments and the initial Gmail sync. Gmail drafts require a tracked request or a user rule that assigns the incoming thread to Needs you. Both options default off. Your CLI may contact its model provider and use your plan or API quota.

## Disconnecting

Choose **Manage → Pause Sync** to keep data and stop automatic imports. **Resume Sync** checks for updates. Temporary failures retry with backoff when polling is enabled. Reconnect if access expires.

Choose **Manage → Disconnect and Remove Data** to remove a credential, local imports, pending drafts, workspace documents, private notes and sorting rules associated with that account. Other Gmail accounts keep their own messages and settings. Export any work to keep first. Revoke the app or token in the provider’s own settings to terminate authorization there.

## Conversation photos

Daybreak checks for a custom photo set in **People → … → Choose Photo**, then a unique Apple Contacts match if enabled, then your own Google profile or a saved Google contact. It can also match photos by email address in Google’s **Other contacts**. Those addresses stay out of recipient suggestions, team membership and inbox sorting. Google may have no photo for a sender.

For an existing connection, choose **Settings → Connections → Gmail → Manage → Reconnect** and allow Other contacts. Daybreak refreshes Google contacts when you connect or open the app. Use **Manage → Refresh Contacts** to refresh manually.

Apple Contacts photos are off by default, even if macOS already allows access. Turn on **Settings → Connections → Use photos from Apple Contacts** to match photos locally. If macOS blocks access, check **System Settings → Privacy & Security → Contacts**. Turning the switch off clears local photo matches and leaves Google Contacts and macOS permissions unchanged.

Enable **Show BIMI brand logos** in Connections to look up logos for incoming Gmail messages that pass DMARC and have no contact photo. Messages imported before this feature need their headers refreshed by Gmail sync before they qualify. This optional lookup can reveal the sender domain and request time to outside services. See [privacy and limitations](../SECURITY.md#brand-logos). Daybreak shows initials when a logo is unavailable.

## Reading attachments

Gmail sync reads message text and attachment information. It makes no separate attachment download calls. [Gmail message parts](https://developers.google.com/workspace/gmail/api/reference/rest/v1/users.messages.attachments) can contain the file itself. Daybreak keeps those bytes with the message when present.

Opening a conversation lets Daybreak fetch visible photos and PDFs up to 8 MB each from Gmail to generate thumbnails. It waits briefly as you scroll and limits concurrent automatic downloads to three. Other files wait for a preview, drag or save. Daybreak never loads web images embedded in HTML mail. Detected signature logos and tracking pixels are omitted from the gallery. Use **Email details** to inspect them on an external message.

- Click a file or press **Space** when it has keyboard focus to open Quick Look.
- Drag to Finder or hover and use the download arrow. Right-click also offers **Save As…**.
- Downloaded preview files share a 100 MB session cache. Files larger than the cache require **Save As…**. A saved copy remains in the location you chose after the cache is cleared.
