<p align="center"><img alt="" src="docs/icon.png" width="96"></p>

# Daybreak

[![Build and test](https://github.com/maccman/daybreak/actions/workflows/ci.yml/badge.svg)](https://github.com/maccman/daybreak/actions/workflows/ci.yml) [![GitHub release](https://img.shields.io/github/v/release/maccman/daybreak)](https://github.com/maccman/daybreak/releases/latest) [![MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

A native Mac inbox for people and agents. Read customer email and discuss it with your team in a single timeline. Reply to the latest email or switch to a private team discussion in the same composer. Daybreak also collects notifications from GitHub and local agents.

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

1. Open **November invoice** in the sample inbox. If you have older examples, **Help → Sample Inbox → Reset Samples** replaces your sample conversations and any edits to them. Write a message in **Team** and click **Simulate send**. Your message appears in the thread immediately. Click **Undo** beneath it within five seconds to keep editing.
2. Choose **Reply All** in the composer. Review the suggested reply, then edit or dismiss it. Click Anna’s name to inspect the recipients or switch to **Sender Only**. Write a reply and choose **Simulate send**. Both sample actions stay on this Mac.
3. Open **Marketing budget** and expand the requests at the top of the conversation. Choose **Resolve** beside **Estimate the impact on runway** and enter a sample outcome. Marketing’s question remains open.
4. In **Inbox**, choose **Priority** for a shortlist of up to 12 conversations, or **All** for every active conversation, newest first. For Gmail, choose **Not Priority** or **Mark as Priority** (⇧P) to [teach Daybreak](docs/TRIAGE.md#priority-learning) what belongs there. **Pin to Priority** keeps a conversation at the top across replies. Priority includes recent direct mail from teammates and agent decisions and alerts.
5. Press **E** to archive a conversation in Daybreak and **⌘Z** to undo. Archived conversations leave both inbox views and stay searchable. Click the **Inbox** heading to open **Archive**, **Later**, **Hidden** and other mailboxes.
6. Press **⌘K** and search for Anna. Press **Tab** for actions such as **Discuss with Team**, or **Return** to open the conversation. **⌘F** opens a search field above the reading pane for the full local history. Use **View options** in the sidebar toolbar to filter by account, source, category, unread status or agent reports. Use **View → Layout** to change the row layout or hide previews.
7. Click the sidebar button or press **⌃⌘S** to switch between the full list and avatars. **View → Sidebar → Automatic** switches to avatars below 1,000 points. Choose **Daybreak → Settings** or press **⌘,** to open Settings. Press **⌘4** for Connections. Connecting an account hides the samples. Show or reset them in **Help → Sample Inbox**. The **Go** menu includes Promotions, Later and Hidden.

[How team discussions and customer replies travel over Gmail](docs/CONVERSATIONS.md)

## How it works

- **Newsletters, Updates and Promotions.** Press **⌘7** for newsletters and digests, **⌘8** for receipts and account notices, or **⌘9** for cold pitches and marketing campaigns. These lists use [AI triage and local delivery hints](docs/TRIAGE.md#how-daybreak-sorts-gmail) and show the newest mail first. Choose **Move to Inbox** to take a conversation out of a list.
- **Triage.** Gmail starts in the inbox unless a rule, an assigned request or your own activity takes precedence. AI can flag work and important updates. Gmail labels, list headers and unsubscribe links help sort the initial view. Open a thread to see the reason. Create a phrase rule under the ••• menu, or use a sender rule for a connected account. The most recent matching rule wins. Manage rules in **Settings → Triage**.
- **Previews and summaries.** The sidebar shows a snippet of the latest message. Apple Intelligence can prepare summaries on this Mac for visible conversations in Priority. Other conversations are summarized when you open them. Turn off **Summarize messages automatically** in **Settings → General**.
- **Snooze.** Click the clock on a conversation or in the reader. Choose a preset or **Pick Date & Time…**. In **Go → Later**, the conversations due back soonest appear first. Use the clock again to change the time or choose **Unsnooze**. When the snooze ends, the conversation returns to your inbox unread.
- **Clean up a draft.** Click the sparkles in the composer to edit your text with Codex CLI. Click the undo arrow to restore the original. Edit the prompt in **Settings → Agents → Clean Up**.
- **Draft.** Choose Claude Code or Codex for manual drafts in **Settings → Agents → Writing preferences**. Use **Suggest Reply** in a Gmail conversation or [run an agent on new mail](docs/MCP.md#run-an-agent-on-new-mail) for automatic suggestions. Both use your writing preferences and optional style matching. Only you can send.
- **Prepare work.** Choose **Prepare work** in the writing menu for a brief or other written deliverable. Open the resulting document to edit, export or share it. The reply and the document are stored separately.
- **Hand off a thread.** Use the ••• menu to share or export the imported conversation and current reply as Markdown. Workspace documents and private notes stay out of this export.
- **Talk to an agent.** Press **⇧⌘N** to start a conversation with Claude Code or Codex in Inbox. The CLI may use a cloud service.
- **Sync.** By default, Daybreak checks Gmail every 10 seconds while active, every minute in the background and as soon as you return or wake your Mac. GitHub refreshes every 10 minutes. Use **⌘R** to refresh immediately. Temporary failures retry with increasing delays. Open **Settings → Connections → Manage** to reconnect or pause a provider without losing local work. New provider revisions can reopen a closed thread. Local edits and snoozes survive refreshes.

### Mail and people

Connect Gmail in **Settings → Connections**. Choose **Add Account → Gmail** for each additional address. Daybreak starts with the 20 newest Inbox conversations and all starred Inbox conversations. It then downloads the last 30 days of Inbox and Sent in the background, checking for new mail and changes before each batch. The inbox shows mail from all connected accounts. Use **View → Filter → Gmail account** to see one address. Choose the sender at the top of a new message. Replies use the account that owns the thread.

To search by meaning, choose **Settings → General → Semantic search → Download & Enable**. Daybreak downloads and verifies MiniLM (25 MB). Keyword search works throughout. Turning semantic search off keeps the model and index. To delete both, click the info button and choose **Remove Model**.

Try **shipping status** in the sample inbox with **⌘F** or **⌘K**. Daybreak can find Parcel Post’s delivery message even though those words don’t appear in it. Word matches come first. **Related** results use an English model that runs offline on this Mac. Open one to jump to the relevant message. Related results fill in as Daybreak indexes your conversations in the background.

To find older mail, press **⌘K** with **All** selected or **⌘F** and type a sender’s address or a phrase. Typing searches this Mac. In **⌘F**, select an excerpt to jump to that message. Use **⌘G** and **⇧⌘G** to move between matching messages in the conversation. **J** and **K** move between conversations. Choose **Search Gmail** (⇧⌘F) to send the query to the indicated Gmail accounts. Open a result to keep that conversation in local search. To import another 30 days, use **Load Earlier Mail** in ⌘F. [How Gmail search works](docs/CONNECTIONS.md#gmail-search)

In **To** and **Cc**, Daybreak ranks people you’ve emailed from the selected account by how often and how recently you wrote to them. Type a name or address to find people who’ve emailed you, too. **New Message** also searches mail synced from your other Gmail accounts and shows which account each match came from. Choosing a recipient leaves **From** unchanged. Google Contacts supplies additional names, photos and address suggestions. Allow read-only **Other contacts** access for photos of people you’ve emailed but haven’t saved. If you’re already connected, choose **Gmail → Manage → Reconnect** to grant the new permission.

Set a custom photo in **People**. Official releases ask macOS for permission to match Apple Contacts photos once you have a connected account. Daybreak respects earlier opt-outs. Local and Preview builds skip Apple Contacts. Daybreak automatically checks for [BIMI brand logos](docs/CONNECTIONS.md#conversation-photos) when a Gmail sender has no photo. The [Google setup guide](docs/GOOGLE.md) covers desktop clients for developers.

Press **⌘N** or click the rightmost sidebar button to start a fresh message. Earlier drafts stay in **Drafts & Documents** (⌘5). Choose a recent contact, type an email address or search by @handle. With multiple Gmail accounts, check the sending address at the top. Click a recipient to edit the address or add someone else. Start typing at the bottom. Daybreak previews a subject from your first line. Click it to change it, or use **+** to add a subject, Cc or attachments. Check the recipients and files, then click the up arrow or press **⌘Return**.

Daybreak holds the message on this Mac for five seconds. Click **Undo** to resume editing. Closing the main window or quitting during the countdown leaves an unsent draft. Daybreak keeps local drafts and uncertain deliveries in **Drafts & Documents**. Choose **Check Sent** before attempting to send again. [Gmail setup and directory format](docs/CONNECTIONS.md)

Select text and choose **More → Add request** to give each recipient a separate question and due date. Expand the requests in the conversation to review replies. Choose **Resolve** to share the outcome with the original recipients. Anyone can answer with ordinary email. [Try a two-owner request](docs/REQUESTS.md)

Use **More → Suggest requests** to extract questions from a draft with Claude Code or Codex. Check the owners and dates before adding them.

For a teammate agent, sync `daybreak-mail` under **Settings → Agents → Manage Skills**. Its runner needs a separate mailbox. [Agent mailbox setup and pilot checklist](docs/AGENT-MAIL.md)

### Reading email

Conversations open at the bottom unless you open a search match. In threads with six or more messages, Daybreak shows the latest three and any earlier unread messages. Select **earlier messages** to read back from the beginning. Search results and conversations with an inline draft include the full history. Click the recipients beside a sender to check addresses. The composer starts on the most recent incoming email unless the last message was a team post. External replies default to **Reply All**. Click the reply arrow on an earlier email to answer that message instead.

Daybreak folds recognized signatures and quoted replies. Click the recipients next to the sender’s name and choose **Show Original** to read the full email without losing your place. **Copy Full Message** and search include the original. Replies between quoted lines stay visible.

When someone adds a note above a forwarded email, Daybreak keeps the note visible. Click **Show forwarded message** to read the rest in place. A forward with no note stays open unless it repeats a visible email. Only then can Daybreak group likely copies of attachments by filename, type and size without downloading them.

**AI Summary** at the top of a conversation leads with the latest email. Longer exchanges can include up to four points covering decisions, deadlines and open questions. Click the heading to hide or show the summary, or right-click to copy it. Daybreak includes email marked **Direct to you**. Team discussions, drafts and attachments stay out of the summary. When automatic summaries are off, you can still choose **Summarize** in long email conversations on Macs with Apple Intelligence.

Click an attachment or focus it and press **Space** for Quick Look. Drag it to Finder or choose **Save As…**. Photos and PDF pages load as you scroll. [How attachments are downloaded](docs/CONNECTIONS.md#reading-attachments)

### Automatic triage

Daybreak keeps new Gmail in **All** during AI review. Open **Go → Promotions** for pitches and offers. **Go → Hidden** keeps conversations you hide, messages hidden by rules and other filtered updates. Search includes both mailboxes. Choose **Move to Inbox** to bring one back. Sorting leaves your Gmail mailbox unchanged.

Gmail AI triage moves clear sales, recruiting, partnership and fundraising pitches from unfamiliar senders to **Promotions**, even when they ask for a reply. Daybreak checks contacts and sent mail available on this Mac. An unfamiliar sender alone is never enough.

New installs offer **Gemini Decision 2** under **Settings → Triage**. Daybreak keeps sorting locally until you connect a provider and enable individual sources. With [Google sign-in](docs/GOOGLE.md#gemini-decision-2), your Google Cloud project pays for decisions. You can also select **API key** and enter a [Google AI Studio key](https://aistudio.google.com/apikey). Use a paid project for private messages. Switching from d3 unloads the model and turns off all sources.

Other cloud options include **Jev · API Key** ([TypeSafe AI](https://docs.typesafe.ai/introduction/quickstart)), **OpenAI Decisions · API Key**, **Codex CLI · ChatGPT** and **Claude Code**. For enabled sources, cloud providers receive the source type, subject and an excerpt of the latest message. They can hide high-confidence, low-risk automated mail.

To sort with the system model, choose **Settings → Triage → Sort with → Apple Intelligence**. Click **Test** to try a fictional message, then enable the sources you want. Classification runs on this Mac without an API key. With Gmail enabled, Daybreak catches up on eligible mail from the last 30 days at launch and as each batch syncs. Imported requests from the past seven days can appear in Priority if they still need a reply or action. If the model is unavailable, Daybreak keeps local sorting.

For private sorting with d3 on Apple silicon, choose **Settings → Triage → Sort with → On-device AI · d3**. Click **Download Model** (3.7 GB), try **Test**, then enable **Gmail** or another source. The model runs on this Mac and reviews eligible incoming Gmail messages from the last 30 days at launch and as they sync for Inbox, Newsletters, Updates and Promotions when Gmail is enabled. No API key or separate app is needed.

Daybreak shows incoming items immediately. With cloud triage enabled for Gmail, Daybreak sends excerpts of new mail from all syncing accounts, including accounts you add later. It skips recognized passcodes and excludes attachment contents. If Gmail triage is paused after an upgrade, turn **Gmail** back on in **Settings → Triage** to allow the wider scope. To have a cloud provider sort older mail, choose [Settings → Triage → Triage Existing Mail](docs/TRIAGE.md#sort-mail-already-in-daybreak) and confirm the newest 25 or all eligible conversations. If the provider fails, Daybreak keeps local sorting. [Setup, privacy and timing](docs/TRIAGE.md)

### Local inbox agents

Open **Settings → Agents**, choose Codex or Claude Code and click **Install CLI & Skill**. Daybreak links its command at `~/.local/bin/daybreak` and installs [daybreak-inbox](Resources/Skills/daybreak-inbox/SKILL.md) for that agent. Start a new session. For another agent, use **Manage Skills** to install the CLI and choose a custom skills folder.

Try **Mailbox access → Try with Samples** and ask about Anna’s November invoice. You can also check it directly in Terminal.

```sh
"$HOME/.local/bin/daybreak" accounts
"$HOME/.local/bin/daybreak" inbox --account samples
"$HOME/.local/bin/daybreak" read sample-support --account samples
```

Installation leaves mailbox access unchanged. For apps that require MCP, open **Settings → Agents → Advanced → Local MCP server**. The CLI works without registering an MCP server.

Every mailbox starts off. Select **Read only** or **Read and update** for each mailbox you want to share. All processes running as your Mac user share this access while the inbox window is open. Updates allow searchable tags, private notes, local archive and editable reply suggestions. Only you can send.

To [manage local contacts](docs/MCP.md#manage-local-contacts), set **Settings → Agents → Contact access → People** separately. The same permission covers MCP and `daybreak contacts`. Try `daybreak contacts search "Lee"` or `daybreak contacts --help`. Team contacts stay read-only. Google and Apple address books stay unchanged.

To [run an agent on new mail](docs/MCP.md#run-an-agent-on-new-mail), choose **Read and update** for a Gmail mailbox, then select Codex, Claude Code or Antigravity in the same settings. Add instructions for that mailbox, such as “Use my billing skill and leave a private note if an invoice needs review.” Each sync groups new mail by mailbox and starts one agent run per batch of up to 10 conversations. Each run uses a temporary MCP connection, even if you skip CLI and MCP setup. It stays off until you choose an agent. To let your agent check a knowledge base before suggesting replies, [choose additional MCP servers for that mailbox](docs/MCP.md#give-a-mailbox-access-to-other-mcp-servers). Each selection starts with read-only tools.

[Connect a client and try the sample inbox](docs/MCP.md)

### Notifications from local agents

Open **Settings → Agents → Manage Skills** in the app that should receive reports. If the CLI is missing, choose **Install CLI**. Then select Claude Code, Codex or a custom folder and click **Sync Reports**. Check the link with **Agents → Advanced → Test Delivery**. Use `daybreak-notify` for results and decisions or `daybreak-scheduled-report` for recurring jobs. Install `daybreak-inbox` and `daybreak-mail` separately if needed.

```sh
"$HOME/.local/bin/daybreak" notify --attention fyi "Release checks passed" "All 24 tests passed."
"$HOME/.local/bin/daybreak" notify --attention action "Wait for QA?" "I recommend waiting. Reply in the Release 43 task in Codex."
```

By default, FYIs appear in **All** and action requests also appear in **Priority**. Omit `--attention` to allow optional AI triage. Local reports are one-way. Use an addressed email request for a conversation that needs a reply in Daybreak.

Open **All** and use **View options → Agent reports only** to see every active report. The Dock badge counts all unread agent reports in Inbox, including FYIs. Messages queue while Daybreak is closed. Existing `daybreak-report` jobs still work.

[Set up a scheduled task, prevent duplicate posts and resync stale skills](docs/AGENT-NOTIFICATIONS.md)

### Keyboard shortcuts

Press **?** or **⌘/** for the shortcut guide. Use **J** or **K** to select a conversation, or open one. Press **Esc** to leave a text field before using single keys. These actions work in search results too.

| Keys | Action |
| --- | --- |
| E | Archive and advance to the next conversation, or reopen an archived one |
| ⌘Z or Z | Cancel a pending send or undo the last local action |
| U / ⇧I / ⇧U | Toggle read status / mark read / mark unread in Daybreak |
| L / ⇧L | Snooze until tomorrow at 9 AM and advance to the next conversation / pick a date and time |
| H / I | Hide / move back to Inbox |
| P | Pin or unpin in Priority |
| ⇧P | Mark a Gmail conversation as Priority or remove it from Priority |
| C or ⌘N | New message |
| R / A / T | Reply / review Reply All or Sender Only for the latest incoming email / focus team chat |
| F | Forward the latest external email as text in a new, unaddressed draft. Attach files separately. |
| V | Open the full Gmail reply editor or continue a saved reply |
| Esc | Leave the text field and keep your draft open. Press again to close the editor or go back. |
| ⇧⌘A / ⇧⌘C | Attach files / focus Cc in New Message or the full reply editor |
| Return | Start a new line in the message body, or accept a highlighted @mention |
| ⌘Return | Send email or simulate a sample reply |
| ⇧⌘Return | Send & Archive in Daybreak. Undo during the countdown cancels both actions. |
| ↑ ↓ or K J | Move through the current list |
| Hold ⌥ Option | Show Gmail accounts in place of dates in a combined inbox or search |
| O or Return / Esc | Open / leave a thread or field, or clear list filters |
| ⌘[ / ⌘] | Back / forward |
| ⌘K / Tab | Open Quick Lookup / show actions for a conversation |
| / or ⌘F | Search local conversations |
| ⌘G / ⇧⌘G | Next / previous matching message in the open search result |
| ⇧⌘F | Send the current search to Gmail from Search or Quick Lookup → All |
| ⌃⌘S / ⌘R | Toggle the avatar sidebar / sync |
| ⌘1 / ⌘2 / ⌘3 | Priority / All / Archive |
| ⌘4 / ⌘5 | Connections / Drafts & Documents |
| ⌘7 / ⌘8 / ⌘9 | Newsletters / Updates / Promotions |
| ⇧⌘N / ⌘, | New agent conversation / Settings |

Press **⌘Z** repeatedly to undo up to 30 recent actions in this session. This includes moves, snoozes, read status, pins, Priority corrections, discarded drafts, workspace documents and contact changes.

For five seconds after Send, **⌘Z** cancels the send from the empty message field. Once you start typing the next message, **⌘Z** undoes text edits. You can still click **Undo** on the pending message during the countdown.

Archive and read shortcuts only affect Daybreak. To change read status in Gmail, use **More actions → Gmail Read Status**.

## Scope of this release

Daybreak supports multiple Gmail accounts and one GitHub account. Sync imports bounded recent results and keeps a local history. It does not mirror every change in a remote mailbox. See [the exact import and reply behavior](docs/CONNECTIONS.md). There is no shared team server or hosted co-editing. Shared requests use Gmail for delivery. Each Mac rebuilds its own view from the messages that reached its mailbox. It does not train a personal model.

## Development

```sh
swift test --disable-keychain -Xswiftc -warnings-as-errors
./scripts/build-app.sh debug
```

`Sources/DaybreakCore` contains the model, rules, storage, connectors, report import and CLI runner. `Sources/DaybreakMetal` contains the local search encoder, optional d3 downloader and Metal runtime. `Sources/Daybreak` contains SwiftUI views, AppKit integration, Sparkle updates, Keychain and Google sign-in. The Swift Testing suite uses local API fixtures and temporary CLI executables. It needs no service credentials.

Daybreak is an independent implementation inspired by [Dream Inbox](https://getdreaminbox.com/) and the native stack and release process of [Cue](https://github.com/maccman/cue). See [third-party credits](THIRD_PARTY.md) and [contributing](CONTRIBUTING.md).
