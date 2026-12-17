# Give an agent its own mailbox

An agent can take the same part in an email thread as a colleague. Each has an address and can be named as the owner of a request. Daybreak does not host the mailbox, run a worker or give a language model access to your Gmail account.

For an agent reviewing your own Daybreak inbox, use [daybreak-inbox with local MCP](MCP.md) instead. It can suggest a reply for you to review and send. The provider reply instructions below apply only to the dedicated agent address.

## Set up the agent

1. Give the agent a dedicated mailbox such as `finance@example.org`. Configure its existing runner to check that mailbox through an authorized mail integration. Start with a small allowlist of teammates and draft-only replies. Keep access to financial systems and other tools separate.
2. In Daybreak, go to **Settings → Agents → Manage Skills**. Choose the agent’s local skills folder and sync **daybreak-mail**. For a runner on another machine, install [the same skill](../Resources/Skills/daybreak-mail/SKILL.md) there. Resync after an update. Installing a skill does not grant credentials or start a schedule.
3. Add the address to **People** as an Agent, for example `@cfo`. Add a teammate as `@cmo`. Both use the same To field. A role or group address can deliver a copy. Use a stable individual mailbox for each owner so their replies match.
4. Start a test conversation with **⌘N**. Try the [two-owner example](REQUESTS.md). Use fictional numbers and mailboxes you control.

## Example instruction for the runner

> Use daybreak-mail for the Finance mailbox. Check new mail from the pilot team. Identify questions addressed to Finance. Draft a reply to the requester in the original thread using only the supplied example numbers. Explain assumptions. Ask me to review the draft. Do not approve spending, change records, or send mail.

The runner can read the plain-text list without understanding a special header. Use the provider’s Reply action, keep the subject and preserve references to the original Message-ID. The requester sees a reply ready for review. When one mailbox has several open requests, the requester can link an ambiguous answer. Only the requester publishes the final outcome. A private answer stays between its actual sender and recipients.

For scheduled jobs that only need to leave a note on your own Mac, use [daybreak notify](AGENT-NOTIFICATIONS.md). Those messages stay in the local inbox unless you explicitly enable an external service such as triage.

## Pilot checklist

- Open one conversation from the sender’s mailbox, an owner’s mailbox and an observer’s mailbox. Confirm that someone copied for information can see the eventual decision without receiving a private reply.
- Reply once from a regular mail client and once from the agent mailbox. Check that only the corresponding owner moves into review. Try a follow-up and cancellation.
- Archive or snooze the thread on one Mac. Verify that no email is generated. Look up the final outcome in **Go → Follow-ups → History** from a second account that received it.
- Test a mail route that removes custom headers. The visible message should remain useful. Use **••• → Follow-up** to keep the conversation on your list.
- Count missed requests, follow-up pings and incorrect suggestions for two weeks. Review with participants before expanding access. Keep urgent incident escalation separate.
