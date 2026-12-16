// Synthetic Gmail only. Default transport has a fixed 50 ms delay and deterministic answers.
// --live explicitly opts into billed API requests with OPENAI_API_KEY. See docs/TRIAGE.md.
import Foundation

private actor Meter {
    var requests = 0
    var bytes = 0
    var active = 0
    var peak = 0

    func send(_ request: URLRequest, live: Bool) async throws -> Data {
        requests += 1
        bytes += request.httpBody?.count ?? 0
        active += 1
        peak = max(peak, active)
        defer { active -= 1 }
        if live { return try await Transport.decisions.fetch(request) }
        try await Task.sleep(for: .milliseconds(50))
        let json = try JSON(data: request.httpBody ?? Data())
        var answers = [[String: Any]]()
        for question in json["questions"].items {
            let name = question["name"].text
            let field = name.split(separator: "_").last
            let evidence: JSON
            if let part = question["instructions"].items.last {
                evidence = try JSON(data: Data(part["text"].text.utf8))
            } else {
                evidence = json["input"].items[0]["content"].items[0]["data"]
            }
            let routine = evidence["subject"].text.contains("Summary")
            if question["type"].text == "choice" {
                let value =
                    switch field {
                    case "attention": routine ? "routine" : "action"
                    case "kind": routine ? "update" : "other"
                    default: routine ? "Update" : "Task"
                    }
                answers.append(["type": "choice", "name": name, "choice": value, "confidence": 0.99])
            } else {
                let yes = field == "automated" ? routine : (field != "response" && !routine)
                answers.append(["type": "predicate", "name": name, "probability": yes ? 0.99 : 0.01])
            }
        }
        return try JSONSerialization.data(withJSONObject: ["answers": answers])
    }
}

@main @MainActor struct TriageBenchmark {
    static func main() async throws {
        let live = CommandLine.arguments.dropFirst() == ["--live"]
        let key = live ? ProcessInfo.processInfo.environment["OPENAI_API_KEY"] ?? "" : "fixture"
        guard !key.isEmpty else { throw DecisionError.noKey }
        print(live ? "Live Decisions, synthetic input" : "Simulated transport, fixed 50 ms. No API calls.")
        var db = Inbox()
        db.preferences.selectTriage(.api)
        db.preferences.triageSources = [.gmail]
        for i in 0..<40 {
            let routine = i.isMultiple(of: 2)
            let subject = (routine ? "Summary " : "Project ") + String(i)
            let message =
                routine
                ? "Your weekly activity report is ready. All files synced successfully. This is an automated message."
                : "I left a few different versions of the draft. I'd love your input on the pricing before our call."
            db.merge([
                Item(
                    id: "\(i)", source: .gmail, sender: "Example", title: subject,
                    posts: [Post("Example", message)],
                    destination: .gmail(thread: "\(i)", to: "test@example.org", messageID: "", subject: subject))
            ])
        }
        let inputs = db.items.compactMap { db.candidate($0) }
        guard inputs.count == 40 else { throw Problem("The fixture should contain 40 ambiguous messages.") }
        var baseline = [String: Bucket]()
        for grouped in [false, true] {
            let meter = Meter()
            let client = Decisions(transport: Transport { try await meter.send($0, live: live) })
            let queue = DecisionQueue(client: client) { provider in
                guard provider == .openAI else { throw DecisionError.noKey }
                return .key(key)
            }
            var result = db
            let start = ContinuousClock.now
            if grouped {
                queue.submit(
                    inputs, current: { _ in true }, deliver: { input, decision in result.apply(decision, for: input) })
            } else {
                for input in inputs {
                    queue.submit(input, current: { true }, deliver: { result.apply($0, for: input) })
                }
            }
            while queue.count > 0 { try await Task.sleep(for: .milliseconds(1)) }
            let elapsed = Int(start.duration(to: .now) / .milliseconds(1))
            if let error = queue.issue { throw Problem(error) }
            let correct = result.items.filter { $0.bucket == ($0.title.contains("Summary") ? .hidden : .needs) }.count
            print(
                grouped ? "Grouped" : "Single", await meter.requests, "requests,", await meter.bytes, "bytes,", elapsed,
                "ms, peak", await meter.peak, "expected routes", correct, "/ 40")
            if grouped {
                let changed = result.items.filter { baseline[$0.id] != $0.bucket }.count
                print("Changed routes", changed, "/ 40")
                if !live && (changed != 0 || correct != 40) { throw Problem("Synthetic routing mismatch.") }
            } else {
                baseline = Dictionary(uniqueKeysWithValues: result.items.map { ($0.id, $0.bucket) })
            }
        }
    }
}
