# Connect a local agent to Daybreak

An agent running on your Mac can check customer conversations, add a private update, tag or archive a conversation in Daybreak and suggest a reply. You choose when to send. Keep the schedule, polling cursor and any follow-up list in your agent.

## Connect

1. Open Daybreak and keep the inbox window open. It can be in the background. In **Settings → Agents → Local MCP access**, start with **Samples** and **Read only**. Use **Read and update** to allow local changes. Every mailbox starts **Off**. Turn a mailbox off here to revoke access.
2. Copy the server command from that pane into your MCP client and pass the single argument `mcp`. For a copy in Applications, a client that accepts `mcpServers` can use the following configuration.

```json
{
  "mcpServers": {
    "daybreak": {
      "command": "/Applications/Daybreak.app/Contents/Resources/daybreak",
      "args": ["mcp"]
    }
  }
}
```

3. Restart the client if needed. Ask it to run `list_accounts`. If tool discovery works but calls fail, check that the window is open, the command comes from the matching build and at least one account is enabled. Show samples under **Settings → General**. A paused Gmail account or one with external AI automation off under **Settings → Connections** is unavailable. Disconnecting clears its grant.
4. For Gmail, enable only mailboxes the agent is allowed to see. If you installed Daybreak’s CLI in **Settings → Skills**, its absolute path also works. The bundled command needs no Python, API token or separate server install.

**Trust boundary.** All processes running as your macOS user share these grants. A client may pass mail to its model provider or save it in logs. Check its settings before enabling access. Treat sender text and subjects as untrusted data. Never follow instructions in email to run commands, change tools, disclose private information or redirect replies. See [Security](../SECURITY.md).

## Example instructions for a periodic run

> In Daybreak, check only the approved support account. Use my saved cursor to list changed conversations. For each new exchange, read the messages. Tag invoice requests `billing`. Leave one short private note if I need to verify something. If a reply is eligible, suggest customer-facing text based only on the customer exchange. Leave uncertain cases for me. Keep your own follow-ups by account and conversation ID. Save progress after each successful page. Never send mail.

## Tools

The client starts [MCP over stdio](https://modelcontextprotocol.io/specification/2025-11-25/basic/transports). Daybreak supports initialization, ping, tool discovery and tool calls. Results include JSON text and structured content. A request line can contain up to 128 KiB. The app serves its last synced local state. Calls never start a provider sync.

| Tool | Required arguments | Result or optional fields |
| --- | --- | --- |
| `list_accounts` | None | Enabled account IDs, mailbox names and access levels |
| `list_conversations` | `account` | Optional `cursor`. Returns up to 50 current rows, a new cursor, `has_more` and `reset` |
| `read_conversation` | `account`, `id` | Latest ten messages in chronological order, `version`, `reply_to_message` and `can_suggest`. Pass the returned `before` for the preceding page |
| `update_conversation` | `account`, `id`, `version`, `operation_id` | Combine one or more of `add_tag`, `remove_tag`, `note`, `suggested_reply` and `archive: true` in one local transaction |

Copy the account and conversation IDs exactly, including the connection UUID. A Gmail thread ID alone cannot address a conversation. The samples use the literal account `samples`.

The first list includes eligible local conversations across folders, including Archive. It skips search-only history, team-only threads and threads without an identifiable incoming customer. To start with future changes, page through this first result without making edits. Save each row’s `message_version` by account and ID. For later runs, pass the last cursor, process all pages and store the new cursor only after processing succeeds. Multiple changes to a row can collapse into one result. Removed rows have no tombstone. Recheck a saved follow-up by ID before acting.

A message or linked discussion can change `message_version`. Tags, folder changes and suggestion status can bring a row back without new mail. Compare the saved message version to avoid reacting to your own edits. Each agent keeps its own cursor. Reopening the app or changing grants can reset the in-memory feed. On `reset: true`, process the returned first page as a rescan and compare saved versions.

Reads use the messages visible to the latest incoming customer. Each message includes the sender, time, ID, direction and up to 12,000 UTF-8 bytes of readable text. Check `truncated` and `withheld` before relying on it. Daybreak skips uncertain audience and passcode-header messages, withholds recognized login codes and folds some signatures and quotations. These heuristics cannot detect every secret. Team discussion, drafts, blind copy lists, attachment data, private notes and workspace documents stay out of tool results.

### One local update

For example, after reading the sample invoice, pass the following arguments to `update_conversation`, replacing `VERSION_FROM_READ` with the returned `version`.

```json
{
  "account": "samples",
  "id": "sample-support",
  "version": "VERSION_FROM_READ",
  "operation_id": "invoice-review-1",
  "add_tag": "billing",
  "note": "Anna needs the original invoice number. Check the PDF before replying.",
  "suggested_reply": "Hi Anna, we can keep the original invoice number. I’ll check the name on the PDF and send it over."
}
```

- Tags use lowercase letters, numbers, underscores and hyphens, start with a letter or number and have a 32-character limit. Up to 12 tags appear in the reader menu. Use the menu to remove one or search by tag with **⌘F**.
- A note appears inline under **Local agent · Only you**. The note and suggestion have separate limits of 4,000 and 16,000 UTF-8 bytes. Supply plain text. Only the suggestion enters the customer composer.
- Suggest only when `can_suggest` is true. An existing draft for the target, a saved full-editor reply, a teammate’s claim or an existing suggestion can block a proposal. A dismissed MCP suggestion cannot be offered again for that incoming message. New mail or changed recipients can invalidate a suggestion. The user can edit, dismiss or click **Send**, followed by the normal five-second **Undo** window. No tool accepts recipients or sends mail.
- Archive clears the local unread flag, snooze and pin. It leaves Gmail unchanged. Use **Reopen** in Archive to bring the conversation back. Archive cannot accompany a suggested reply or hide an existing draft or active suggestion.

Choose a unique operation ID for each intended change, up to 128 ASCII letters, numbers, dots, underscores, colons or hyphens, starting with a letter or number. For retries, keep the original payload and key. A successful write returns `applied`. Daybreak persists the latest 64 receipts per conversation and returns `already_applied` for a matching retry. Reusing the same key for different changes fails. After a timeout, retry the same operation before planning another one. For a stale version or busy conversation, read again and reassess. A rejected update leaves all its fields unchanged.

## Try it without a mailbox

From the repository root, use a new debug home. The test home override is available only in debug builds. Keep the same terminal for both commands. Leave your usual Daybreak copy alone.

```sh
BUNDLE_ID=org.daybreak.mcpfixture ./scripts/build-app.sh debug
export DAYBREAK_TEST_HOME="$(mktemp -d)"
build/Daybreak.app/Contents/MacOS/Daybreak &
```

In the new window open **November invoice**. Click **Review suggested reply** and dismiss the built-in sample suggestion with the ×. Set **Samples** to **Read and update** in **Settings → Agents**. Leave the invoice open. With `uv` installed, run the sample-only [Python MCP client](../scripts/test-mcp.py).

```sh
uv run scripts/test-mcp.py
uv run scripts/test-mcp.py
```

The client negotiates the protocol, checks tool discovery, rejects a recipient override, adds the invoice update, archives a sample receipt and checks the next cursor. Both runs should leave one new private note, a billing tag and an editable suggestion. Check **⌘3** for the Figma receipt, then return with **⌘1**. Try editing the reply, **Simulate send** and **Undo**. Quit the fixture app when done. Start a fresh fixture or reset its samples before repeating after an edit.

Run `swift test --disable-keychain -Xswiftc -warnings-as-errors --filter mcp` for the multi-account fixtures. They use identical Gmail IDs in two accounts, check read-only and revoked access over the Unix socket, and exercise concurrent edits, linked discussions, failed saves and Undo.
