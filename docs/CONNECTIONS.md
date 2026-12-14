# Connecting your accounts

Open **Connections** with ⌘4. Each connection first imports recent results to validate read access. Credentials are saved in Keychain on success. A successful import does not establish write access. If a send fails, check the original conversation before retrying.

## Gmail

1. In your own Google Cloud project, [enable the Gmail API](https://console.cloud.google.com/apis/library/gmail.googleapis.com). Configure the OAuth consent screen. If the app is in testing, add your Google account as a test user.
2. [Create an OAuth client](https://console.cloud.google.com/apis/credentials) of type **Desktop app**. Paste its client ID and client secret in **Connections → Gmail**.
3. Choose **Sign In with Google**. Complete Google’s browser flow and return to the app. The redirect uses an ephemeral loopback port, PKCE and a random state value. The app requests offline access to `gmail.readonly` and `gmail.send`. For a temporary connection you may paste an existing access token instead. It cannot refresh itself.

Daybreak fetches up to 25 inbox threads and keeps up to 15 messages from each. It reads the plain-text MIME part or falls back to the Gmail snippet. It skips remote drafts, attachments and threads without an incoming message. Replies go to a single Reply-To or From mailbox, using the Gmail thread ID and message reference headers. Review the address displayed before sending. For an unrecognized address, missing Message-ID, HTML, attachments or reply-all, open Gmail.

See Google’s [desktop flow](https://developers.google.com/identity/protocols/oauth2/native-app) and [thread guide](https://developers.google.com/workspace/gmail/api/guides/threads).

## Slack

Install a [Slack app](https://api.slack.com/apps) in your workspace with **user token** scopes `search:read` and, to reply, `chat:write`. Reinstall after changing scopes. Paste the user token in Connections. A bot token won’t work for user search.

The default query is `to:me`. Use a Slack search such as `in:launch` to change the imported messages. The app groups up to 40 recent matching messages by channel and parent timestamp. Results may show only part of a conversation. Replies use `chat.postMessage` with the original channel and thread timestamp. See [Slack search](https://docs.slack.dev/reference/methods/search.messages/) and [threaded replies](https://docs.slack.dev/reference/methods/chat.postMessage/).

## GitHub

Create a [classic personal access token](https://github.com/settings/tokens) with `notifications`. Grant only the repository access you need for content and commenting. Use `public_repo` for public repositories or `repo` where access to private repositories is required. Your organization may require separate SSO authorization.

Daybreak checks up to 25 unread notifications and imports issue and pull request subjects. It fetches the issue body and up to eight comments from the final page when accessible. Otherwise it shows the notification summary. A reply adds an issue conversation comment, including on pull requests. It never approves or merges the PR. See [notifications](https://docs.github.com/en/rest/activity/notifications) and [comments](https://docs.github.com/en/rest/issues/comments).

## Linear

Create a personal API key in [Linear’s security settings](https://linear.app/settings/account/security). Allow read access to the relevant teams and comment access if needed. Paste the key without a Bearer prefix.

Daybreak queries the 40 most recently updated assignments, skips completed or canceled issues, and imports up to eight recent comments per issue. Reply adds a comment. Closing a local thread leaves the Linear issue unchanged. See the [Linear GraphQL guide](https://linear.app/developers/graphql).

## Claude Code and Codex

Install [Claude Code](https://code.claude.com/docs/en/quickstart) or [Codex CLI](https://developers.openai.com/codex/cli/) and sign in from Terminal. Check that `claude --help` or `codex exec --help` runs. Recent versions with the options used by [Agent.swift](../Sources/DaybreakCore/Agent.swift) are required. In Settings, select the writing assistant and optionally enter an absolute executable path. Detection checks for a binary only. It doesn’t verify login or quota.

A request includes up to 20 recent messages and side-chat entries, the current reply draft and your writing preferences. Style matching may add up to three previous replies to the same correspondent in that service. Automatic drafting submits up to three changed priority threads per service per sync, including the initial sync if enabled. Both options default off. Your CLI may contact its model provider and use your plan or API quota.

## Disconnecting

Choose **Disconnect** to remove a credential, local imports, pending drafts, workspace documents, private notes and sorting rules associated with that provider. Export any work to keep first. Revoke the app or token in the provider’s own settings to terminate authorization there.
