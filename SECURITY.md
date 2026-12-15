# Privacy and security

Daybreak is a native, unsandboxed app that can run local command-line programs. There is no Daybreak cloud service or telemetry. The services you connect and the models used by your CLI have their own data policies.

## Local data

- Daybreak stores service credentials in macOS Keychain. It keeps the inbox, search index, contacts, local drafts and outgoing attachment copies in `~/Library/Application Support/Daybreak/inbox.sqlite` with mode 0600. Migration keeps the old JSON as `inbox.pre-sqlite.json`. A disconnect or deletion does not change this backup. Message text, drafts, agent history, documents, rules and settings are **plain text on disk**. Account for backups and other software running as the same user.
- Daybreak retains previously imported conversations, even if archived or removed upstream. Disconnecting removes the provider’s local items and credential. Exports, clipboard copies, backups and separate chats remain. Revoke the original token with its provider when appropriate.
- To remove all local data, disconnect accounts, quit Daybreak, then remove the Daybreak folder from Application Support. The location is available in Settings → General → Local data → Show in Finder. If you want to retain documents or unsent replies, export them first.
- `daybreak notify` writes a text envelope under `~/Library/Application Support/Daybreak/Reports`. A local signal with no message content wakes the importer. Keep secrets out of message bodies. The CLI accepts text on stdin so it need not appear in process arguments. The CLI never reads your inbox or credentials.
- Skills sync is opt-in. Daybreak compares SHA-256 digests and manages only the four named `SKILL.md` files. It asks before replacing existing content and stores backups under `~/Library/Application Support/Daybreak/Skill Backups`. A custom folder may be shared by your file sync provider. The optional CLI link lives at `~/.local/bin/daybreak`.
- The local report directory is a text inbox. Other processes running as your user can add reports. An agent label is descriptive and does not authenticate the writer. The importer skips symbolic links, never executes requests and removes a valid report only after saving it.

- Malformed reports remain in `Rejected Reports` until corrected or manually removed.
- Google sign-in requests read-only Contacts access. When granted, Google profile and contact names and addresses are loaded into memory. Daybreak downloads selected photo thumbnails from allowed Google hosts without the mailbox token or redirects. Disconnecting clears the local Google image cache. User-selected photos under `Photos/Custom` are independent of Google. Apple Contacts photo matching is off by default. It requires both the Daybreak setting and macOS permission. Turning it off clears cached matches from memory. It does not upload Apple Contacts to Google or add them to your team.

## Network and model boundaries

Mail sync can include inline attachment bytes in the database. When viewing mail, Daybreak downloads visible image and PDF previews up to 8 MB each from Gmail. Other attachments require an explicit action. Preview files use a private temporary folder with a 100 MB limit. Daybreak marks downloaded files for macOS quarantine and clears its temporary folder on normal quit or Gmail disconnect. A crash can leave temporary files behind. Quick Look and Finder may maintain their own caches. Saved or exported files are independent copies.

Optional [automatic triage](docs/TRIAGE.md) is off by default.

**On-device AI** uses the bundled llama.cpp framework and Metal. Only **Download Model** requests model data. It uses an ephemeral session, fixed Hugging Face revision and HTTPS redirects restricted to Hugging Face hosts. Daybreak checks the model size and SHA-256 before installation and on first use in each process. The model lives under Models in the app’s support directory. The classifier reads bounded excerpts locally. It never sends them over a socket, invokes tools, falls back to a cloud provider or hides mail. On-device source permissions are stored separately from cloud permissions. Disabling triage does not disable other features such as automatic drafting.

CLI triage checks the installed CLI's reported login method, passes the prompt through standard input and omits API keys and custom endpoints from the child environment. The provider still receives the text and may charge for extra usage. Daybreak never reads the CLI's stored credentials. Changing providers or the active executable path disables the selected sources. Keep the CLI installation and its account secure. Changing the signed-in account within that CLI can change which account receives future messages.

The separate Decisions API option keeps its key in macOS Keychain and authenticates requests to `https://api.openai.com/v1/decisions`. Testing uses synthetic data. For enabled sources the app sends the source type and bounded excerpts of the subject and latest incoming message for eligible changes. Only unresolved new Gmail messages qualify. Daybreak checks message IDs against Gmail history for arrivals during initial import. The upgrade cleanup runs locally. Inferred low-risk Gmail messages may move to Hidden in Daybreak. This changes no Gmail labels. Excerpts can contain sensitive text. When multiple Gmail messages arrive together, Decisions can receive up to ten in a request. Each question repeats its own message excerpt. Shared instructions contain no mail. Attachment contents are excluded from classification. Other local programs can post notifications, which can consume subscription quota or trigger API charges when that source is enabled. Classifications are stored with the local inbox. Remove the key in Settings → Triage before deleting local data.

Provider calls use a fixed set of HTTPS origins and refuse redirects. Reply destinations are structured connector data. Live sends require an explicit review of the recipient or destination and body. If a send times out, inspect the provider before retrying. Daybreak does not automatically retry an uncertain delivery.

The [conversation composer](docs/CONVERSATIONS.md) defaults to Reply All for external email. It copies other visible recipients from the selected email and any selected teammates. Daybreak uses Bcc for teammates whose addresses have not been visible to every external recipient. Sender Only removes all copies. Review the copy list before sending, especially for agents and shared mailboxes. A Bcc recipient receives the full outgoing email and can forward it or reveal their address by replying. The customer reply omits team chat and private notes.

When you request a draft, document or agent response, the configured executable receives thread context through stdin. It may send that context to its model service. No provider credential is added to the prompt. Automatic drafting and style matching are off by default. Check [Connections](docs/CONNECTIONS.md) for details. Private notes from earlier versions remain in the local database and search index. They stay out of thread exports and prompts for agent conversations, drafting and documents.

Use trusted, up-to-date CLIs. Daybreak uses a private temporary working directory and removes the request and response files after normal completion. It requests restricted execution, disables Claude tools, and starts Codex in read-only mode with shell and web search disabled. CLI behavior and local account settings matter. This is not an OS isolation boundary. Treat all generated output and links as untrusted. Review suggested facts, recipients and commitments.

Official builds fetch the signed feed and updates from GitHub Releases using Sparkle. Both automatic checks and automatic installation can be turned off in Settings. The update signing key is separate from Apple Developer ID signing. See [release verification](docs/RELEASING.md).

## Reporting a vulnerability

Use [private vulnerability reporting](https://github.com/maccman/daybreak/security/advisories/new) to notify the maintainer. Include the version, macOS build and reproduction steps using synthetic messages. Remove actual messages, keys, OAuth links and tokens from logs and screenshots.

## Requests and shared outcomes

The request header and sender address are untrusted email data. Daybreak requires the visible request text, original reference and requester for a matching resolution. It checks Gmail Sent status for your own updates and a matching Gmail DMARC result for received updates. Domain authentication cannot verify an individual sender. A matching reply may flag an item for review. It cannot authorize work, payments or a resolution. Confirm sensitive instructions separately. Resolutions go to the original To and Cc recipients and start with an empty message. [Read about visibility and limitations](docs/REQUESTS.md).

**Suggest requests** is separate from automatic triage. After confirmation, Daybreak passes the To field, resolved addresses, subject and message text to the configured CLI. Its output is constrained to the draft’s recipients and must be reviewed. It cannot send the message. The [mailbox skill](docs/AGENT-MAIL.md) is guidance for an external runner. Enforce sender, data access and delivery restrictions in that runner and its mail provider.
