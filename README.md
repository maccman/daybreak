<p align="center"><img alt="" src="docs/icon.png" width="96"></p>

# Daybreak

[![Build and test](https://github.com/maccman/daybreak/actions/workflows/ci.yml/badge.svg)](https://github.com/maccman/daybreak/actions/workflows/ci.yml) [![GitHub release](https://img.shields.io/github/v/release/maccman/daybreak)](https://github.com/maccman/daybreak/releases/latest) [![MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

A native Mac inbox for people and agents. Send a single email to your finance agent and marketing lead, track each answer separately, then publish the decision in the same thread. Teammates can reply from any email client. Daybreak also collects local agent notifications, Slack, GitHub and Linear.

[Download the latest release](https://github.com/maccman/daybreak/releases/latest) · [Agent notifications](docs/AGENT-NOTIFICATIONS.md) · [Connect accounts](docs/CONNECTIONS.md) · [Privacy](SECURITY.md) · [Build a release](docs/RELEASING.md) · [MIT license](LICENSE)

![Daybreak showing nine requests ranked by priority](docs/inbox.png)

## Install

Daybreak targets **macOS 26 or later on Apple Silicon**. Open the [latest release](https://github.com/maccman/daybreak/releases/latest), download the DMG, drag Daybreak into Applications and launch it from there. Official downloads starting with 0.2.1 are signed with Apple Developer ID and notarized by Apple. You can also build from source.

Official releases include **Sparkle**. They check for updates every 12 hours while running and can install verified updates on quit. Use **Daybreak → Check for Updates…** to check immediately. Open Settings to control checks and automatic installation. The first local prototype (0.1.0) requires a one-time manual upgrade.

### Build from source

Use Xcode 26 with Swift 6.2 or newer. In the repository directory, run

```sh
./scripts/build-app.sh release
open build/Daybreak.app
```

This produces an ad hoc signed app. Swift Package Manager resolves a pinned version of Sparkle. Local builds leave automatic updates off. Daybreak requires no hosted backend or Daybreak subscription. You can also open `Package.swift` in Xcode. The build script packages the icon, service marks, helper and release metadata.

## Take a two-minute tour

1. Open the first sample email, press **R**, change the suggested response and use **⌘Return**. A sample reply stays on this Mac. On a connected account the same shortcut opens a review sheet showing the destination and message.
2. Return to the list and press **L** to snooze a thread until 9 AM tomorrow. Press **Z** to undo. **E** closes or reopens a thread. These actions affect Daybreak’s local view.
3. In **In progress**, open **Write the launch brief**. Edit the Markdown document and share or export it independently of the reply.
4. Open **Waiting on** to see a sample marketing budget. Finance has replied and Marketing still has a question to answer.
5. Choose **Connections** to add your own accounts. The first successful connection hides the sample inbox. Restore it in Connections or reset it in Settings.

![A sample Gmail message with an editable draft and a separate agent composer](docs/thread.png)

## How it works

- **Triage.** Daybreak ranks direct questions, deadlines, assignments and review requests with local rules. Open a thread to see the reason. Automated updates go to Hidden. Create a phrase rule under the ••• menu, or use a sender rule for a connected account. The most recent matching rule wins. Manage rules in Settings.
- **Draft.** Select a signed-in Claude Code or Codex CLI in Settings. Use the writing menu to draft, shorten or revise. Automatic drafting and style matching are separate opt-ins. Review live replies before sending.
- **Prepare work.** Choose **Prepare work** in the writing menu for a brief or other written deliverable. Open the resulting document to edit, export or share it. The reply and the document are stored separately. A private chat response can also become a document.
- **Hand off a thread.** Use the ••• menu to share or export the imported conversation and current reply as Markdown. Private side conversations and separate workspace documents stay out of this export.
- **Chat.** Use **⇧⌘N** to start a conversation. Follow-ups use saved context. Agents return text for review. They can’t merge pull requests, issue refunds, edit a remote slide deck or send replies through Daybreak.
- **Sync.** By default, the running app checks connected accounts every ten minutes. Use **⌘R** to refresh immediately. A sync error pauses polling for that provider until a manual retry or restart. New provider revisions can reopen a closed thread. Local edits and snoozes survive refreshes.

### Mail and people

Press **⌘N** to compose a message. Enter email addresses or add contacts in **People** and type their @handles. An agent, colleague, group or role can receive ordinary email. Choose **Review** to check the resolved recipients, Cc, text and attachments before sending. Daybreak keeps local drafts and uncertain deliveries in **Drafts & saved**. Choose **Check Sent** before attempting to send again. [Gmail setup, directory format and migration](docs/CONNECTIONS.md)

Select text and choose **Add request** to give each recipient a separate question and due date. Track replies in **Waiting on**, then **Resolve** to share the outcome with the original recipients. Search published outcomes in **Decisions**. Anyone can answer with ordinary email. [Try a two-owner request](docs/REQUESTS.md)

Use **Suggest requests** to extract questions from a draft with Claude Code or Codex. Check the owners and dates before adding them. On ordinary mail, **Track privately** keeps a reminder on this Mac.

For a teammate agent, sync `daybreak-mail` under **Settings → Skills**. Its runner needs a separate mailbox. [Agent mailbox setup and pilot checklist](docs/AGENT-MAIL.md)

### OpenAI triage

In **Settings → Triage**, test a project API key and enable individual sources. Daybreak shows incoming items immediately, then asks OpenAI’s Decisions API for priority and category in one request. For Gmail it also checks for likely questions and answers. Filter for blockers, decisions, reviews and other categories. Local agent notifications retain their unread badge even when ranked as routine.

Cloud triage starts off. Enabling it sends the source type, subject and an excerpt of the newest message to OpenAI. The native client works without an additional CLI. [Setup, privacy, timing and a CLI example](docs/TRIAGE.md)

### Notifications from local agents

In **Settings → Skills**, select Claude Code, Codex or a custom directory. Use **Sync All** and **Install CLI**. Ask your agent to use `daybreak-notify`, `daybreak-scheduled-report` or `daybreak-decision`. You can also post directly from a shell.

```sh
daybreak notify "Review the failed checkout test" "The log is ready." --agent "Morning CI" --source claude --thread main-ci
```

Open **Notifications** with ⌘5. Each recurring task can keep one thread, including its history. The sidebar and Dock count unread threads. Messages queue while Daybreak is closed. Existing `daybreak-report` jobs still work.

[Set up a scheduled task, prevent duplicate posts and resync stale skills](docs/AGENT-NOTIFICATIONS.md)

### Keyboard shortcuts

| Keys | Action |
| --- | --- |
| ⌘K / ⌘R | Search all local threads / sync |
| ↑ ↓ or K J | Move through the current list |
| Return / Esc | Open / leave a thread or field |
| R / ⌘Return | Focus reply / review a live reply or save a sample |
| E / L / Z | Close or reopen / snooze / undo last move |
| S | Toggle saved status |
| ⌘1 – ⌘5 | Inbox, Drafts & saved, Chats, Connections, Notifications |
| ⌘N / ⇧⌘N | New message / New chat |
| ⌘, / ⌘/ | Settings / Keyboard shortcuts |

## Scope of this release

One account per service. Sync imports bounded recent results and keeps a local history. It does not mirror every change in a remote mailbox. See [the exact import and reply behavior](docs/CONNECTIONS.md). There is no shared team server or hosted co-editing. Shared requests use Gmail for delivery. Each Mac rebuilds its own view from the messages that reached its mailbox. It does not train a personal model.

## Development

```sh
swift test --disable-keychain -Xswiftc -warnings-as-errors
./scripts/build-app.sh debug
```

`Sources/DaybreakCore` contains the model, rules, storage, connectors, report import and CLI runner. `Sources/Daybreak` contains SwiftUI views, AppKit integration, Sparkle updates, Keychain and Google sign-in. The Swift Testing suite uses local API fixtures and temporary CLI executables. It needs no service credentials.

Daybreak is an independent implementation inspired by [Dream Inbox](https://getdreaminbox.com/) and the native stack and release process of [Cue](https://github.com/maccman/cue). See [third-party credits](THIRD_PARTY.md) and [contributing](CONTRIBUTING.md).
