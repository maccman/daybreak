# One conversation, two audiences

Open **November invoice** in the sample inbox to try switching between chat and email in one composer. Use **Settings → General → Reset Samples** if your samples predate this layout. Resetting replaces your sample edits.

## Connect a mailbox

Use the account button at the bottom of the sidebar or press **⌘4** to connect Gmail. Daybreak sends from the connected primary address. For a support inbox use the Gmail account that owns that address. This version does not send as an alias.

In **People**, add a colleague or agent, verify the exact email address and select **On my team**. Imported contacts require an explicit selection. A shared domain alone never adds a person. Group contacts cannot be chosen for team posts. Check who can read any role address or mailbox before adding it.

## Reading a conversation

Each email starts with the sender, recipients and time. Daybreak highlights changes to the audience. Click the recipient names to check the full addresses and access private tracking. Teammates’ chat messages appear on the left and yours appear on the right. Consecutive messages from the same person can share a name and avatar when the audience stays the same. Hover over the reply arrow beside the timestamp to see the recipient’s name.

Use **earlier messages** to expand long threads. A forward that repeats an email above it has its own disclosure, so you can check the forwarded text and attachments. To see a signature or quoted reply, click the **•••** beneath a message. Close the original to return to the same spot.

When Apple Intelligence is available, **Summarize** gives you a brief update on demand. Daybreak uses the on-device model with excerpts from up to ten recent external emails. The summary is local to the reader and never becomes part of a reply.

## Write to the right audience

- **Team only** is the default in the composer pinned below the conversation. Select the people who should receive the post and check their addresses at review. On a connected account a post sends a separate email to those people. It does not attach the original customer mail. A teammate can respond from an ordinary email client.
- Click the **reply arrow** on an incoming message to address that email in the composer. Use **Back to team** to return to chat. A blue pencil replaces the arrow while a draft is saved. Click it to resume the draft. Check From, To, Cc, Bcc and the message body before sending. A different Reply-To or unclear recipients require checking the original.
- **⌘Return** acts on the focused draft. All live sends require review. For attachments or additional recipients, choose **Open Full Email Editor** in the conversation menu. That editor has its own draft and addressing rules.

Daybreak saves the team draft and each customer reply separately on this Mac. Daybreak checks the account, message, recipients and reviewed text again before sending. If Gmail delivery is uncertain, open **Drafts & saved → Check Sent** before retrying.

### Who gets a copy

Daybreak copies the teammates selected for this conversation. If you haven’t chosen anyone yet, it uses the latest linked team discussion and approved teammates on the email you’re answering. Click the copy list in the composer to check who will receive the message.

A teammate goes on **Cc** when their address already appears in From, To or Cc on a message with this customer in the thread. Everyone else on the selected team goes on **Bcc**. Team chat, mail with a different customer and ambiguous headers do not count as evidence that an address was visible. The rest of the directory is excluded.

[Gmail delivers to To, Cc and Bcc](https://developers.google.com/workspace/gmail/api/reference/rest/v1/users.messages/send). A blind recipient can [reveal their own address by replying to all](https://www.rfc-editor.org/rfc/rfc5322.html#section-5).

## How the timeline is assembled

The first team post starts a separate email with a distinct subject. Its `X-Daybreak-Team-V1` header carries the SHA-256 digest of a customer email’s Message-ID. The link header identifies the conversation and grants no permissions. Team replies use only team mail as their parent. A customer reply references only the chosen customer message. The composer never copies a thread transcript, files, private notes or another draft into a reply.

Daybreak joins the threads locally when it finds a unique matching conversation in that mailbox. It checks the visible addresses of each team email against the account and approved team list. Incoming team mail must also pass the app’s Gmail domain authentication check. This check cannot prove who controls a mailbox. Ambiguous links, missing headers, unknown participants and mismatched accounts can leave a discussion as a separate thread.

Each teammate sees only the emails their own account received or sent. A teammate with only the team email can participate without receiving the customer’s conversation. Daybreak has no central copy, organization-wide roster or shared read status.

## Coordinating replies

With teammates selected and a blank team composer, **I’ll reply** fills in a short team note. Send it through the usual team flow. Daybreak displays the latest volunteer until the next customer exchange. Only recognized team messages count. This indication is advisory and can arrive late. A new team message invalidates an open customer review even if the recipients stayed the same.

The unread divider marks where to resume. New arrivals leave your reading position alone when you are scrolling through earlier messages. Use the new-message button to catch up.

## Follow-ups

**Your turn** collects requests for you and responses ready for your review. **Waiting on others** collects questions still with another person or agent. Open any entry to see the original conversation. **History** keeps resolved and cancelled requests. Archiving a conversation leaves its requests intact.

If you enable [automatic triage](TRIAGE.md), **Suggested by AI** can surface likely decisions, reviews and requests using the existing classification. Dismissing a suggestion hides it for the current revision on this Mac. Suggestions do not create obligations or send email. The sample inbox uses a built-in example and needs no API key.

See [Requests over email](REQUESTS.md) for private tracking, recipient-specific questions and shared resolutions.
