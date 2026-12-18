import Foundation
import Testing

@testable import DaybreakCore
@testable import DaybreakMetal

// Opt in with DAYBREAK_D3_FOLDER pointing to the support folder of an installed model.
// Uses only these synthetic messages. Never reads the inbox or starts a download.
@Test(.enabled(if: ProcessInfo.processInfo.environment["DAYBREAK_D3_FOLDER"] != nil))
func nativeBenchmark() async throws {
    let folder = try #require(ProcessInfo.processInfo.environment["DAYBREAK_D3_FOLDER"])
    let classifier = DeviceClassifier(folder: URL(fileURLWithPath: folder))
    defer { classifier.shutdown() }
    let start = ContinuousClock.now
    let sample = try await classifier.test()
    print("First call including file verification and load", start.duration(to: .now))
    #expect(sample.attention == .action || sample.attention == .urgent)
    let requests = [
        ("Interview panel", "We have two finalists. I need your vote on which one advances to the panel."),
        ("Consent form", "Your child is on the roster. Return the signed consent form to the school office this week."),
        (
            "Artwork proofs",
            "The proofs are in the shared folder. I'd appreciate a second pair of eyes on the captions."
        ),
        ("Where to meet", "Is the cafe near the station convenient for you?"),
        ("Domain status", "Your domain will be deleted in 48 hours. Renew it in the console to keep your site online."),
        ("Your listing", "Your product is offline. Add a valid tax ID in the seller portal to resume sales."),
        ("Rates", "Quick one. What hourly rate should I put in this agreement?"),
        (
            "Join the discussion",
            "Alex, we need you to facilitate the session on the 22nd. Write back with your availability."
        ),
    ]
    let other = [
        ("Road map update", "FYI, the launch has slipped to next quarter. The rest of the plan stays the same."),
        (
            "Purchase limit",
            "Your monthly card limit is changing from $500 to $400. The new limit applies automatically."
        ),
        ("Agenda", "I moved the workshop to the first slot as you suggested. I'll handle the rest."),
        ("Intro", "Lovely meeting you in person. Hope you had a pleasant flight home."),
        ("Current balance", "The amount you asked about was $96. It cleared on the 11th."),
        ("Mailing address", "Here is the correct suite number for your records. It's 42B."),
        ("My verdict", "I've picked option two and placed the order. No further input needed."),
        ("Room change", "Your hotel room has been upgraded to a suite at no extra cost."),
        ("New titles", "Explore this month's new books, picked by our editors. Unsubscribe."),
        ("Your library", "Your scheduled library export completed normally. This is an automated notice."),
        ("Your reward awaits", "Click here to enter our weekly giveaway and win a trip for two. Unsubscribe."),
        ("Run results", "Nightly integration checks passed. This email is generated after each run."),
        ("Transit fare", "This automatic receipt confirms that your $3 fare was paid. No balance remains."),
        ("Out this week", "Listen now to the three most popular podcasts of the week. Unsubscribe."),
        ("New job matches", "These roles may be of interest based on your search history. This is an automatic email."),
        ("Ready for a change?", "Give your living room a makeover with our top ten picks. Unsubscribe."),
    ]
    var times = [Double]()
    var caught = 0
    var falseAlarms = 0
    var baseline = 0
    for (i, fixture) in (requests + other).enumerated() {
        let (title, body) = fixture
        var db = Inbox()
        db.preferences.selectTriage(.onDevice)
        db.preferences.triageSources = [.gmail]
        db.merge([
            Item(
                id: "\(i)", source: .gmail, sender: "Example", title: title, posts: [Post("Example", body)],
                destination: .gmail(thread: "\(i)", to: "test@example.org", messageID: "", subject: title))
        ])
        let input = try #require(db.candidate(db.items[0]), "Local filter handled \(title)")
        if db.items[0].bucket == .needs && i < requests.count { baseline += 1 }
        let before = ContinuousClock.now
        let result = try await classifier.classify(input.evidence)
        times.append(before.duration(to: .now) / .milliseconds(1))
        #expect(db.apply(result, for: input) == true)
        #expect(db.items[0].bucket != .hidden)
        let flagged = db.items[0].bucket == .needs
        if flagged && i < requests.count { caught += 1 }
        if flagged && i >= requests.count { falseAlarms += 1 }
        print(title, result.actionProbability ?? -1, db.items[0].bucket.label)
    }
    times.sort()
    print("Warm median (ms)", (times[11] + times[12]) / 2, "p95", times[22])
    print(
        "Requests found", caught, "/", requests.count, "rules alone", baseline, "false alarms", falseAlarms, "/",
        other.count)
    var long = [Double]()
    for i in 0..<5 {
        let text = String(String(repeating: "All systems are operating normally. ", count: 50).prefix(1600))
        let before = ContinuousClock.now
        _ = try await classifier.classify(.init(source: "Gmail", subject: "Weekly report \(i)", message: text))
        long.append(before.duration(to: .now) / .milliseconds(1))
    }
    print("1,600-byte median (ms)", long.sorted()[2])
}

// Exercise the complete inbox path, including the former pre-model bulk filter.
@Test(.enabled(if: ProcessInfo.processInfo.environment["DAYBREAK_D3_FOLDER"] != nil))
func nativeMailWording() async throws {
    let folder = try #require(ProcessInfo.processInfo.environment["DAYBREAK_D3_FOLDER"])
    let classifier = DeviceClassifier(folder: URL(fileURLWithPath: folder))
    defer { classifier.shutdown() }
    let fixtures = [
        ("Account update", "Your payment failed. Update your card to keep your subscription active.", true),
        (
            "Account update", "We couldn't process your payment. Update your card to keep your subscription active.",
            true
        ),
        ("Account update", "Your card was declined. Update your card to keep your subscription active.", true),
        ("Contract", "Your signature is required by Friday to finalize this contract.", true),
        (
            "Domain status",
            "Your domain will be deleted in 48 hours. Renew it in the console to keep your site online.", true
        ),
        ("No action required", "Your account was renewed successfully. You are all set.", false),
        ("What to do if your payment failed", "A guide to common billing issues. Read more on our blog.", false),
        ("Survey", "Please confirm whether you liked our latest update. Take our optional survey.", false),
    ]
    for (title, body, actionable) in fixtures {
        var post = Post("Service", body)
        post.mail = Envelope(
            from: "no-reply@example.org", to: ["me@example.org"], cc: [], replyTo: [], messageID: "", references: [],
            attachments: [])
        post.mail?.hints = MailHints(promoted: false, list: true, automated: true, important: false)
        var db = Inbox()
        db.preferences.selectTriage(.onDevice)
        db.preferences.triageSources = [.gmail]
        db.merge([
            Item(
                id: "test", source: .gmail, sender: "Service", title: title, posts: [post],
                destination: .gmail(thread: "test", to: "no-reply@example.org", messageID: "", subject: title))
        ])
        let input = try #require(db.candidate(db.items[0]))
        let result = try await classifier.classify(input.evidence)
        #expect(db.apply(result, for: input) == true)
        #expect(db.items[0].isPriority(at: .now) == actionable, "\(body)")
        #expect((db.items[0].bucket == .needs) == actionable, "\(body)")
        #expect(db.items[0].inInbox)
    }
}
