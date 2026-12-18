<h1 align="center">
  <img src="docs/icon.png" width="88" alt=""><br>
  Rocket
</h1>

<p align="center">
  <strong>Email that feels like chat.</strong> All your Gmail accounts in one native Mac app.
</p>

<p align="center">
  <a href="https://rocket.app/download"><img src="docs/download-mac.svg" width="200" alt="Download Rocket for Mac"></a><br>
  macOS 26+ · Apple silicon · Free · <a href="LICENSE">MIT&nbsp;license</a>
</p>

[![Rocket inbox illustration. Maya asks which print to hang at the show, and you reply just below her photos.](docs/rocket-inbox.png)](https://rocket.app/#demo)

<p align="center">
  <a href="https://rocket.app/#demo">Try the demo</a> ·
  <a href="docs/GUIDE.md">User guide</a> ·
  <a href="https://github.com/maccman/rocket/releases/latest">Release notes</a>
</p>

Rocket opens a conversation at the latest message. Signatures and quoted replies fold away. Type your answer underneath and press **⌘Return**. Your reply appears in the thread. Spot a typo? Click **Undo** within five seconds.

**Priority** gives you a shortlist of conversations that need your attention. Press **⇧P** to add a thread to the list or take it off. [Rocket learns from your choices](docs/TRIAGE.md#priority-learning). **All** shows every active conversation, newest first.

## Try it without an account

[Download Rocket](https://rocket.app/download), drag it into Applications and open **November invoice** in the sample inbox. Anna needs the invoice reissued under Pine Studio LLC. Can she keep the original invoice number?

Choose **Team** to check with Finance, then switch to **Reply All** to answer Anna. Try **Simulate send** to see your reply in the thread without emailing anyone.

When you use Gmail, Rocket sends the [team discussion](docs/CONVERSATIONS.md) as a separate email and keeps it out of your reply to the customer.

## Connect Gmail

1. Open **Settings → Connections → Add Gmail Account**.
2. If you see **Import Desktop Client**, [create a Google desktop client](docs/GOOGLE.md#create-a-gmail-test-client) and import its JSON file.
3. Click **Sign In with Google** and choose your Gmail account.

You can add more accounts in Connections. Hold **Option** in the inbox to see which account each conversation belongs to. Replies go out from that account.

Rocket brings in starred Inbox conversations and the last 30 days of Inbox and Sent. Press **⌘F** to search the mail on your Mac. For older messages, enter your search and choose [Search Gmail](docs/CONNECTIONS.md#gmail-search).

## Where your mail goes

Rocket connects directly to Gmail without a separate Rocket account. Your Mac stores synced messages and drafts in plain text, and Keychain holds your credentials. Archiving and snoozing in Rocket leave your Gmail inbox unchanged.

AI is optional. Apple Intelligence can summarize threads on your Mac. If you ask [Claude Code or Codex](docs/CONNECTIONS.md#claude-code-and-codex) for a draft, the tool may share messages with its provider. You decide what to send.

[Privacy and security](SECURITY.md) · [Keyboard shortcuts](docs/GUIDE.md#keyboard-shortcuts) · [Agent integrations](docs/GUIDE.md#connect-an-agent)

## Build from source

Run these commands from the repository root with Xcode 26 and Swift 6.2 or later.

```sh
./scripts/build-app.sh release
open build/Rocket.app
```

Local builds have automatic updates turned off. For a separate development inbox, use [Rocket Preview](CONTRIBUTING.md#local-preview).

[Contributing](CONTRIBUTING.md) · [Report a bug](https://github.com/maccman/rocket/issues) · [Credits](THIRD_PARTY.md) · [MIT license](LICENSE)
