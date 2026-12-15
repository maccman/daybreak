# Requests over email

Send one message to a colleague and an agent. Each gets a clear question and can answer from any email client. There is no Daybreak workspace to join.

## Try a two-person decision

1. In **People**, add Finance as @cfo and Marketing as @cmo. Use separate mailboxes that you control for a trial. A handle is a shortcut on this Mac.
2. Press **⌘N**. Put both handles in **To**. Put observers in **Cc**. Give the conversation a subject such as “January budget”.
3. Write the message. Select “Model the impact on runway” and click **Add request**. Assign Finance and optionally set a due date. Add “Propose a budget allocation” for Marketing. One email can have up to twelve requests. Each has one owner in To.
4. **Review** the actual addresses, text, request list and any attachments. Everyone on the email can read the entire list. Use separate threads for confidential requests. **Send with Gmail** delivers the message.
5. In **Waiting on**, search by owner, subject or request. Open a row to see its original conversation. A matching response moves just that request to **Ready for review**. An ordinary reply may be an acknowledgement. Read it before deciding. When several requests could match, use **Link reply** on the appropriate one. That link stays on this Mac.
6. **Resolve** opens a draft for the original To and Cc recipients, excluding yourself. Write the decision in your own words. Private answers and attachments are never copied into that draft. Review and send. Each published resolution appears with its thread in **Decisions**. Other open requests remain in Waiting on.

**Follow up** asks the owner privately for more information. **Cancel request** sends the original group an explanation. Only the requester can publish those updates. Use **Answer** on an incoming request to respond to the requester. A recipient using another client can use Reply and keep the subject. Conversations that split in Gmail may require manual follow-up.

Done, snooze, rules, notes, the workspace document and saved drafts are personal. Done moves a conversation to Archive. It leaves shared requests open. Following collects informational threads. A new request for your primary address takes priority over automated sorting. No delivery receipts, presence or chat service are required.

## What travels with a message

Ordinary plain-text mail carries the request list or update as a visible footer. A folded `X-Daybreak-Requests-V1` header contains unpadded base64url JSON. An initial message contains `asks`, each with a UUID `id`, `owner` email address, single-line `title` and optional calendar date `due` (YYYY-MM-DD). Updates carry an empty list and an `update` with the original `ask` and one `action` of `answer`, `followUp`, `resolve` or `cancel`. Updates reply to the original Message-ID. Changing a directory entry does not reassign existing requests.

Daybreak reconstructs each mailbox's view from the messages it can see. The sender's private discussions may be absent from another person's mailbox. The header must agree with the visible text. Missing, changed or unrecognized metadata leaves readable mail. A provider may remove headers, rewrite IDs or signatures, split threads or withhold messages. An ordinary answer from the owner can move an item into review, never close it. Incoming shared resolutions require the original sender address, request, reference and a matching Gmail authentication result. These checks do not establish an individual’s identity. Confirm sensitive decisions independently.
