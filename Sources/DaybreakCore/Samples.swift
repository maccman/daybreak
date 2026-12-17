import Foundation

package enum Samples {
    package static func make(now: Date = .now) -> [Item] {
        var items = [Item]()
        func add(
            _ source: Source, _ from: String, _ title: String, _ message: String,
            _ minutes: Int, _ score: Int, _ context: String = "", _ draft: String = "",
            bucket: Bucket = .needs, read: Bool = false, previous: String? = nil,
            email: String? = nil, hints: MailHints? = nil
        ) {
            let date = now.addingTimeInterval(-60 * Double(minutes))
            var posts = [Post(from, message, at: date)]
            if let previous { posts.insert(Post(from, previous, at: date.addingTimeInterval(-3600)), at: 0) }
            var item = Item(
                id: "sample-\(items.count)", source: source, sender: from, title: title,
                context: context, posts: posts, destination: .sample)
            item.bucket = bucket
            item.priority = score
            item.reason =
                switch bucket {
                case .needs: source.agent ? "Needs your approval" : (source == .linear ? "Assigned to you" : "Asks you")
                case .active: "Waiting for a response"
                case .closed: "Completed"
                case .hidden: "Automated update"
                default: "For your information"
                }
            item.draft = draft
            item.draftedBy = draft.isEmpty ? nil : "Daybreak"
            item.unread = !read
            if source == .gmail, let last = posts.last {
                let sender = email ?? (from == "Dana Ruiz" ? "dana@larkspur.example" : "billing@figma.example")
                let account = "support@studio.example"
                item.mailAccount = account
                item.teamTo = ["maya@studio.example", "finance@studio.example"]
                item.revision = last.id
                item.posts = posts.map { message in
                    var post = message
                    post.mail = Envelope(
                        from: sender, to: [account], cc: from == "Dana Ruiz" ? ["maya@studio.example"] : [],
                        replyTo: [sender],
                        messageID: "<\(post.id)@sample.example>", references: [], attachments: [], authenticated: true)
                    post.mail?.hints = hints
                    return post
                }
                item.write(draft, for: .customer(postID: last.id))
                item.draft = ""
                item.draftedBy = nil
            }
            items.append(item)
        }
        items.append(support(now: now))
        add(
            .claude, "Claude", "Crash on launch", "Fixed the crash and added a regression test. Ready for a review?", 6,
            4,
            previous:
                "Opening two windows at startup triggered the crash. The patch makes startup wait for the first window before restoring the second. All 48 tests passed."
        )
        items[items.count - 1].decision = InboxDecision(
            attention: .action, category: .review, confidence: 0.96, categoryConfidence: 0.95)
        add(
            .slack, "Sam Ortiz", "Launch email for Thursday",
            "Can you read it before 3? It goes out to 4,000 people tomorrow.", 14, 4, "#launch",
            "Yes, I’ll take a look and leave notes in the doc before 3.")
        add(
            .gmail, "Dana Ruiz", "Larkspur’s annual plan",
            "We can sign this week if you can do 20% off. Is there room on price?", 25, 3, "",
            "Hi Dana, happy to talk through the annual plan. How many seats are you planning for this year?")
        add(
            .codex, "Codex", "Pricing page, two layouts", "I put together both options. Which one should we ship?", 40,
            3, "", read: true,
            previous:
                "Option A puts the free trial first. Option B opens with a comparison table and keeps the trial link beside each plan."
        )
        add(
            .github, "maya-chen", "Review the onboarding copy", "Two versions are in the PR. Which one reads better?",
            61, 3, "Web #318",
            "I’d go with the shorter version. It’ll be easier to scan on mobile.", read: true)
        add(
            .linear, "Leo Park", "Search is slow on big inboxes",
            "It takes four seconds to get results. Can you investigate?", 125, 2, "APP-322",
            "I’ll start by profiling the search on a large mailbox and post the timings here.", read: true)
        add(
            .github, "jo-wilson", "Update the dependencies", "All nine packages are up to date. Ready to merge?", 182,
            2, "Web #326", read: true)
        add(
            .slack, "Maya Chen", "Offsite dates", "Does the week of the 14th work for you?", 302, 2, "#team",
            "The week of the 14th works for me. Let’s hold those dates.", read: true)
        add(
            .linear, "Maya Chen", "Write the launch brief", "We’re collecting a few more customer quotes.", 18, 2,
            "MKT-42", bucket: .active, read: true)
        add(
            .claude, "Claude", "Compare customer interviews",
            "Here are the recurring themes so far. Speed, setup time, and control over notifications came up in all three interviews.",
            42, 2, bucket: .active, read: true)
        items.append(teamExample(now: now))
        add(
            .slack, "Ben Liu", "Office moves next week", "Our new address is in the team handbook.", 68, 2, "#general",
            bucket: .seeing)
        add(
            .github, "ci-bot", "Deploy finished", "Successfully deployed the web app.", 100, 1, "Web #312",
            bucket: .hidden, read: true)
        add(
            .gmail, "Figma", "Receipt for your subscription", "Your monthly invoice is ready.", 200, 1, bucket: .hidden,
            read: true)
        add(
            .slack, "Alex Lee", "Design review", "Thanks for the detailed notes. We shipped the change!", 1440, 1,
            "#design", bucket: .closed, read: true)
        add(
            .gmail, "The Type Foundry", "Studio notes · A new family of book faces",
            "This week we visit the print shop that tested our first proofs.", 96, 1,
            bucket: .seeing, email: "notes@foundry.example",
            hints: MailHints(promoted: false, list: true, automated: false, important: false, unsubscribe: true))
        add(
            .gmail, "Parcel Post", "Your paper samples are out for delivery",
            "Your package should arrive at the studio by 4 PM today.", 38, 1,
            bucket: .seeing, email: "tracking@parcel.example",
            hints: MailHints(promoted: false, list: false, automated: true, important: false))
        add(
            .gmail, "Paper House", "Save 25% on custom stationery",
            "Order by Friday for a discount on your next print run.", 120, 1,
            bucket: .promotions, email: "offers@paperhouse.example")
        if let i = items.firstIndex(where: { $0.context == "MKT-42" }) {
            items[i].document = """
                # Launch brief

                ## Audience
                People who manage support, product work and code reviews across several apps.

                ## Email subject
                Meet the inbox that brings your team and agents together

                ## Opening
                Tomorrow morning, open one list. Find the customer who needs help with a charge, the teammate waiting for feedback and the fix that’s ready for review. Your draft replies are there too.

                ## Before Thursday
                - Confirm permission to quote two customers.
                - Check the download link on a clean Mac.
                - Ask Sam to approve the send time.
                """
        }
        return items
    }

    private static func teamExample(now: Date) -> Item {
        let me = "alex@example.org"
        let finance = "cfo@example.org"
        let marketing = "cmo@example.org"
        let origin = "<sample-budget@example.org>"
        var record = RequestRecord()
        record.asks = [
            Ask(owner: finance, title: "Estimate the impact on runway"),
            Ask(owner: marketing, title: "Propose a channel mix"),
        ]
        var first = Post(
            "You", "Can we increase next month’s marketing budget?\n\n" + record.footer,
            at: now.addingTimeInterval(-7200), mine: true)
        first.mail = Envelope(
            from: me, to: [finance, marketing], cc: [], replyTo: [me], messageID: origin, references: [],
            attachments: [], record: record)
        var answer = Post(
            "Finance · Agent", "An extra $10,000 would shorten runway by about a week. This assumes sales stay flat.",
            at: now.addingTimeInterval(-5100))
        answer.mail = Envelope(
            from: finance, to: [me], cc: [], replyTo: [finance], messageID: "<sample-reply@example.org>",
            references: [origin], attachments: [], authenticated: true)
        var item = Item(
            id: "sample-budget", source: .gmail, sender: answer.author, title: "Marketing budget",
            context: "Finance and Marketing", posts: [first, answer], destination: .sample)
        item.bucket = .active
        item.reason = "Reply ready for review"
        item.priority = 2
        item.mailAccount = me
        item.unread = false
        item.revision = answer.id
        return item
    }
}

extension Samples {
    package static let members = [
        Identity(name: "Maya Chen", handle: "maya", email: "maya@studio.example"),
        Identity(name: "Finance", handle: "finance", email: "finance@studio.example", kind: .agent),
        Identity(name: "Finance", handle: "cfo", email: "cfo@example.org", kind: .agent),
        Identity(name: "Marketing", handle: "cmo", email: "cmo@example.org"),
    ]
    package static func support(now: Date = .now) -> Item {
        let support = "support@studio.example"
        let customer = "anna@pine.example"
        let recipients = ["maya@studio.example", "finance@studio.example"]
        func message(_ sender: String, _ name: String, _ minutes: Double, _ body: String) -> Post {
            let id = "example-\(Int(minutes))"
            var post = Post(name, body, at: now.addingTimeInterval(-60 * minutes), mine: sender == support, id: id)
            let to = sender == customer ? [support] : ([support] + recipients).filter { $0 != sender }
            post.mail = Envelope(
                from: sender, to: to, cc: [], replyTo: [sender], messageID: "<\(id)@studio.example>", references: [],
                attachments: [], authenticated: true)
            return post
        }
        let posts = [
            message(
                customer, "Anna Park", 39,
                "Hi, could you reissue our November invoice under Pine Studio LLC? Our finance team needs the full legal name. Thanks!"
            ),
            message(
                recipients[0], "Maya Chen", 32,
                "The customer profile is updated. Does that also change the old invoice?"),
            message(
                recipients[1], "Finance", 27,
                "The PDF still says Pine Studio. I can prepare a corrected copy and keep the same invoice number."),
            message(
                customer, "Anna Park", 9, "One more thing — can you keep the original invoice number for our records?"),
            message(support, "You", 1, "Yes, let’s keep the number. Maya, can you check the new PDF before I reply?"),
        ]
        var item = Item(
            id: "sample-support", source: .gmail, sender: "Anna Park", title: "November invoice", context: support,
            posts: posts, destination: .sample, revision: posts.last!.id)
        item.mailAccount = support
        item.teamTo = recipients
        item.priority = 4
        item.reason = "Customer email"
        item.notes = [
            Post("Daybreak", "Finance can keep the original invoice number. Maya is checking the revised PDF.", at: now)
        ]
        item.replyProposal = ReplyProposal(
            in: Conversation(item: item, linked: [], team: []), author: "Daybreak",
            text:
                "Hi Anna, we’ll keep the original invoice number and reissue it under Pine Studio LLC. I’ll send the updated PDF once we’ve checked it."
        )
        return item
    }
}

extension Item {
    package mutating func simulate(_ draft: MailDraft) throws {
        guard sample, let intent = draft.intent, intent.root == id, intent.revision == revision,
            try Conversation(item: self, linked: [], team: []).draft(for: intent.audience, id: draft.id) == draft
        else {
            throw Problem("Review the current sample message.")
        }
        let post = try draft.outgoingPost()
        posts.append(post)
        revision = post.id
        write("", for: intent.audience)
    }
}
