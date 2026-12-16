<p align="center"><img alt="" src="docs/icon.png" width="96"></p>

# Daybreak

[![Build and test](https://github.com/maccman/daybreak/actions/workflows/ci.yml/badge.svg)](https://github.com/maccman/daybreak/actions/workflows/ci.yml) [![GitHub release](https://img.shields.io/github/v/release/maccman/daybreak)](https://github.com/maccman/daybreak/releases/latest) [![MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

A native Mac inbox for people and agents. Read customer email and discuss it with your team in a single timeline. Reply to the latest email or switch to a private team discussion in the same composer. Follow-ups shows email that AI thinks is still waiting on you. Daybreak also collects Google Drive comments, local agent notifications, Slack, GitHub and Linear.

[Download the latest release](https://github.com/maccman/daybreak/releases/latest) · [Agent notifications](docs/AGENT-NOTIFICATIONS.md) · [Connect accounts](docs/CONNECTIONS.md) · [Privacy](SECURITY.md) · [Build a release](docs/RELEASING.md) · [MIT license](LICENSE)

## Install

Daybreak targets **macOS 26 or later on Apple Silicon**. Open the [latest release](https://github.com/maccman/daybreak/releases/latest), download the DMG, drag Daybreak into Applications and launch it from there. Official downloads starting with 0.2.1 are signed with Apple Developer ID and notarized by Apple. You can also build from source.

Official releases include **Sparkle**. They check for updates every 12 hours while running and can install verified updates on quit. Use **Daybreak → Check for Updates…** to check immediately. Use **Settings → General** to control checks and automatic installation. The first local prototype (0.1.0) requires a one-time manual upgrade.

### Build from source

Use Xcode 26 with Swift 6.2 or newer. In the repository directory, run

```sh
./scripts/build-app.sh release
open build/Daybreak.app
```

This produces an ad hoc signed app. Swift Package Manager resolves pinned versions of Sparkle and llama.cpp. Local builds leave automatic updates off. Daybreak requires no hosted backend or Daybreak subscription. You can also open `Package.swift` in Xcode. The build script packages the icon, service marks, helper and release metadata.

For repeated local builds, use `./scripts/build-app.sh debug --preview` or `./scripts/build-app.sh release --preview`. Both produce **Daybreak Preview** at the same build path with a separate inbox and Keychain service. The first build creates a local signing identity in your login keychain. Subsequent builds reuse it so Keychain can remember your approvals. See [local development](CONTRIBUTING.md#local-preview).

## Take a two-minute tour

1. Open **November invoice** in the sample inbox. If you have older examples, **Settings → General → Reset Samples** replaces your sample conversations and any edits to them. Write a message in **Team** and click **Simulate send**. Your message appears in the thread immediately. Click **Undo** beneath it within five seconds to keep editing.
2. Choose **Reply All** in the composer. Review the suggested reply, then edit or dismiss it. Click Anna’s name to inspect the recipients or switch to **Sender Only**. Write a reply and choose **Simulate send**. Both sample actions stay on this Mac.
3. Open **Go → Tracked Requests** and select **Estimate the impact on runway**. Choose **Resolve**, enter a sample outcome and open **History** in Tracked Requests. Marketing’s question remains open.
4. In **Inbox**, choose **Priority** for a shortlist of up to 12 conversations by default, or **All** for every active conversation, newest first. Right-click a conversation and choose **Pin to Priority** to keep it at the top of the shortlist. **Settings → General** controls the list size, recent team mail and which agent reports reach Priority.
5. Press **E** to archive a conversation in Daybreak and **Z** to undo. Archived conversations leave both inbox views and stay searchable. Click the **Inbox** heading to open **Archive**, **Later**, **Hidden** and other mailboxes.
6. Press **⌘K** and search for Anna. Press **Tab** for actions such as **Discuss with Team**, or **Return** to open the conversation. **⌘F** searches the full local history in the sidebar. The magnifying glass opens filters for account, source, category, unread status and agent reports. Use **View → Layout** to change the row layout or hide previews.
7. Click the sidebar button or press **⌃⌘S** to switch between the full list and avatars. **View → Sidebar → Automatic** switches to avatars below 1,000 points. Choose **Daybreak → Settings** or press **⌘,** to open Settings. Press **⌘4** for Connections. Connecting an account hides the samples. Show or reset them in **Settings → General**. The **Go** menu includes Follow-ups, Later, Hidden and Tracked Requests.

[How team discussions and customer replies travel over Gmail](docs/CONVERSATIONS.md)

## How it works

- **Newsletters and Updates.** Press **⌘7** for newsletters, digests and promotions or **⌘8** for receipts, deliveries and account notices. Both lists show the newest mail first. They use [AI triage and local delivery hints](docs/TRIAGE.md#how-daybreak-sorts-gmail) and include routine mail Daybreak hid automatically. Choose **Move to Inbox** to take a conversation out of either list.
- **Triage.** Gmail starts in Following unless a rule, a tracked request or your own activity takes precedence. AI can flag work and important updates. Gmail labels, list headers and unsubscribe links help sort the initial view. Open a thread to see the reason. Create a phrase rule under the ••• menu, or use a sender rule for a connected account. The most recent matching rule wins. Manage rules in **Settings → Triage**.
- **Summaries.** When Apple Intelligence is available, Daybreak automatically summarizes longer messages and conversations on this Mac. Generated previews appear in italics. Hover over one to see the original preview or open the conversation to check the messages. Turn off **Summarize messages automatically** in **Settings → General**.
- **Draft.** Select a signed-in Claude Code or Codex CLI in **Settings → Agents**. Use the writing menu to draft, shorten or revise. Automatic drafting and style matching are separate opt-ins. Review live replies before sending.
- **Prepare work.** Choose **Prepare work** in the writing menu for a brief or other written deliverable. Open the resulting document to edit, export or share it. The reply and the document are stored separately.
- **Hand off a thread.** Use the ••• menu to share or export the imported conversation and current reply as Markdown. Workspace documents and private notes stay out of this export.
- **Talk to an agent.** Press **⇧⌘N** to start a conversation with Claude Code or Codex in Inbox. The CLI may use a cloud service.
- **Sync.** By default, the running app checks connected accounts every ten minutes. Use **⌘R** to refresh immediately. Temporary failures retry with increasing delays. Open **Settings → Connections → Manage** to reconnect or pause a provider without losing local work. New provider revisions can reopen a closed thread. Local edits and snoozes survive refreshes.

### Mail and people

Connect Gmail in **Settings → Connections**. Choose **Add Gmail Account** for each additional address. Daybreak starts with up to 20 of your newest Inbox conversations per account, then syncs new mail. To import older mail, press ⌘F and choose **Load Earlier Mail**. The inbox shows mail from all connected accounts. Use **View → Filter → Gmail account** to see one address. Choose the sender at the top of a new message. Replies use the account that owns the thread.

Google Contacts supplies names, photos and address suggestions. Allow read-only **Other contacts** access for photos of people you’ve emailed but haven’t saved. If you’re already connected, choose **Gmail → Manage → Reconnect** to grant the new permission.

Set a custom photo in **People**. Apple Contacts photos and [BIMI brand logos](docs/CONNECTIONS.md#conversation-photos) are optional under **Settings → Connections**. The [Google setup guide](docs/GOOGLE.md) covers desktop clients for developers.

Press **⌘N** or click the rightmost sidebar button to start a fresh message. Earlier drafts stay in **Drafts & Saved** (⌘5). Choose a recent contact, type an email address or search by @handle. With multiple Gmail accounts, check the sending address at the top. Click a recipient to edit the address or add someone else. Start typing at the bottom. Daybreak previews a subject from your first line. Click it to change it, or use **+** to add a subject, Cc or attachments. Check the recipients and files, then click the up arrow or press **⌘Return**.

Daybreak holds the message on this Mac for five seconds. Click **Undo** to resume editing. Closing the main window or quitting during the countdown leaves an unsent draft. Daybreak keeps local drafts and uncertain deliveries in **Drafts & saved**. Choose **Check Sent** before attempting to send again. [Gmail setup and directory format](docs/CONNECTIONS.md)

Select text and choose **More → Add request** to give each recipient a separate question and due date. Track replies in **Go → Tracked Requests**, then **Resolve** to share the outcome with the original recipients. Search published outcomes in **Go → Tracked Requests → History**. Anyone can answer with ordinary email. [Try a two-owner request](docs/REQUESTS.md)

Use **More → Suggest requests** to extract questions from a draft with Claude Code or Codex. Check the owners and dates before adding them. On ordinary mail, **Track privately** keeps a reminder on this Mac.

For a teammate agent, sync `daybreak-mail` under **Settings → Skills**. Its runner needs a separate mailbox. [Agent mailbox setup and pilot checklist](docs/AGENT-MAIL.md)

### Google Drive, Docs and Sheets

Connect **Google Drive** separately in **Settings → Connections**. Press **⌘9** to browse recent, starred and shared files or search by name. Choose **Preview** to read a Google Doc or switch between tabs in a Google Sheet. Use **New** to create either file type. The **+** menu in a new message and the link button in an inline reply insert a Drive link without changing who can open it.

Recent Drive comments appear as conversations. Open the original comment, preview the file, or review and send a reply when authorized. A workspace document can become a new Google Doc. In **Go → Tracked Requests**, export the filtered list to a new Sheet after reviewing the rows. [Screenshot walkthrough](docs/google-drive/README.md) · [Permissions and import limits](docs/CONNECTIONS.md#google-drive-docs-and-sheets)

### Reading email

Conversations with six or more messages open on the latest three and any earlier unread messages. Select **earlier messages** to read back from the beginning. Search results, follow-ups and conversations with an inline draft open with the full history. Click the recipients beside a sender to check addresses. The composer starts on the most recent incoming email unless the last message was a team post. External replies default to **Reply All**. Click the reply arrow on an earlier email to answer that message instead.

Daybreak folds recognized signatures and quoted replies. Click **•••** below a message or right-click and choose **Show Original** to read the full text without losing your place. Search and **Copy Full Message** include the original. Replies between quoted lines stay visible.

A Gmail forward that repeats a visible email can fold into one row. Added comments stay visible. Click the row to see the full forward and its files. Daybreak compares filenames, types and sizes for remote files so it can group likely copies without downloading them.

An **External email summary** at the top of a conversation covers recent external mail only. Click the heading to hide or show it. Team discussions, drafts and attachments stay out of the summary. When automatic summaries are off, you can still choose **Summarize** in long email conversations on Macs with Apple Intelligence.

Click an attachment or focus it and press **Space** for Quick Look. Drag it to Finder or choose **Save As…**. Photos and PDF pages load as you scroll. [How attachments are downloaded](docs/CONNECTIONS.md#reading-attachments)

### Automatic triage

Daybreak keeps new Gmail in **All** during AI review. You can find mail hidden by your rules or by AI in **Go → Hidden**. Search includes hidden messages. Choose **Move to Inbox** to bring one back. Sorting leaves your Gmail mailbox unchanged.

**Hide cold outreach** is on by default with Gmail AI triage. Clear sales, recruiting and fundraising pitches from unfamiliar senders go to Hidden, even when they ask for a reply. Daybreak checks contacts and sent mail available on this Mac. An unfamiliar sender alone is never enough. Turn it off in **Settings → Triage**.

New installs offer **Gemini Decision 2** under **Settings → Triage**. Daybreak keeps sorting locally until you connect a provider and enable individual sources. With [Google sign-in](docs/GOOGLE.md#gemini-decision-2), your Google Cloud project pays for decisions. You can also select **API key** and enter a [Google AI Studio key](https://aistudio.google.com/apikey). Use a paid project for private messages. Switching from d3 unloads the model and turns off all sources.

Other cloud options include **Jev · API Key** ([TypeSafe AI](https://docs.typesafe.ai/introduction/quickstart)), **OpenAI Decisions · API Key**, **Codex CLI · ChatGPT** and **Claude Code**. For enabled sources, cloud providers receive the source type, subject and an excerpt of the latest message. They can hide high-confidence, low-risk automated mail.

To sort with the system model, choose **Settings → Triage → Sort with → Apple Intelligence**. Click **Test** to try a fictional message, then enable the sources you want. Classification runs on this Mac without an API key. Enabling Gmail includes eligible messages from the last 30 days already on this Mac. If the model is unavailable, Daybreak keeps local sorting.

For private sorting with d3 on Apple silicon, choose **Settings → Triage → Sort with → On-device AI · d3**. Click **Download Model** (3.7 GB), try **Test**, then enable **Gmail** or another source. The model runs on this Mac and reviews eligible Gmail conversations from the last 30 days already on this Mac for Inbox, Follow-ups, Newsletters and Updates when Gmail is enabled. No API key or separate app is needed.

Daybreak shows incoming items immediately. With cloud triage enabled for Gmail, Daybreak sends excerpts of new mail, including replies, mail from contacts and starred messages. It skips recognized passcodes and excludes attachment contents. If you used cloud Gmail triage before the keyword filters were removed, turn Gmail on again in Settings → Triage to allow the wider scope. To have a cloud provider sort older mail, click **Triage Mail** in the Inbox introduction or choose [Triage Existing Mail](docs/TRIAGE.md#sort-mail-already-in-daybreak) and confirm the newest 25 or all eligible conversations. If the provider fails, Daybreak keeps local sorting. [Setup, privacy and timing](docs/TRIAGE.md)

### Local agents over MCP

In **Settings → Agents**, give a local agent read-only or update access to selected mailboxes. The bundled `daybreak mcp` command lets it check changed customer conversations, add searchable tags and private notes, archive locally and suggest an editable reply. You control Send and Undo. Access starts off. The agent supplies its own schedule and follow-up list.

[Connect a client and try the sample inbox](docs/MCP.md)

### Notifications from local agents

Open **Settings → Skills** in the app that should receive reports. Choose **Install CLI** and **Test Delivery**, then select Claude Code, Codex or a custom folder and click **Sync Reports**. Use `daybreak-notify` for results and decisions or `daybreak-scheduled-report` for recurring jobs. The mailbox skill is a separate install.

```sh
"$HOME/.local/bin/daybreak" notify --attention fyi "Release checks passed" "All 24 tests passed."
"$HOME/.local/bin/daybreak" notify --attention action "Wait for QA?" "I recommend waiting. Reply in the Release 43 task in Codex."
```

By default, FYIs appear in **All** and action requests also appear in **Priority**. Omit `--attention` to allow optional AI triage. Local reports are one-way. Use an addressed email request for a conversation that needs a reply in Daybreak.

Open **All** and use **View options → Agent reports only** to see every active report. The Dock badge counts all unread agent reports in Inbox, including FYIs. Messages queue while Daybreak is closed. Existing `daybreak-report` jobs still work.

[Set up a scheduled task, prevent duplicate posts and resync stale skills](docs/AGENT-NOTIFICATIONS.md)

### Keyboard shortcuts

| Keys | Action |
| --- | --- |
| ⌘K / Tab | Open Quick Lookup / show actions for a conversation |
| ⌘F / ⌘R | Search local conversations / sync |
| ⌃⌘S | Toggle the avatar sidebar |
| ↑ ↓ or K J | Move through the current list |
| Return / Esc | Open / leave a thread or field, or clear list filters |
| R / T | Reply to the latest incoming email / focus team chat when available |
| ⌘Return | Send email or simulate a sample reply |
| E / L / Z | Close or reopen / snooze / undo pending send or last move |
| S | Toggle saved status |
| ⌘1 / ⌘2 / ⌘3 | Priority / All / Archive |
| ⌘4 / ⌘5 / ⌘6 | Connections / Drafts & saved / Follow-ups |
| ⌘7 / ⌘8 | Newsletters / Updates |
| ⌘9 | Browse Google Drive |
| ⌘N / ⇧⌘N | New message / New agent conversation |
| ⌘, / ⌘/ | Settings / Keyboard shortcuts |

## Scope of this release

Daybreak supports multiple Gmail accounts and one account each for Google Drive, Slack, GitHub and Linear. Sync imports bounded recent results and keeps a local history. It does not mirror every change in a remote mailbox. See [the exact import and reply behavior](docs/CONNECTIONS.md). There is no shared team server or hosted co-editing. Shared requests use Gmail for delivery. Each Mac rebuilds its own view from the messages that reached its mailbox. It does not train a personal model.

## Development

```sh
swift test --disable-keychain -Xswiftc -warnings-as-errors
./scripts/build-app.sh debug
```

`Sources/DaybreakCore` contains the model, rules, storage, connectors, report import and CLI runner. `Sources/DaybreakMetal` contains the optional model downloader and Metal runtime. `Sources/Daybreak` contains SwiftUI views, AppKit integration, Sparkle updates, Keychain and Google sign-in. The Swift Testing suite uses local API fixtures and temporary CLI executables. It needs no service credentials.

Daybreak is an independent implementation inspired by [Dream Inbox](https://getdreaminbox.com/) and the native stack and release process of [Cue](https://github.com/maccman/cue). See [third-party credits](THIRD_PARTY.md) and [contributing](CONTRIBUTING.md).
