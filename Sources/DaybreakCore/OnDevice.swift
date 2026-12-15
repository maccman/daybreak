import Foundation

extension Decisions {
    /// Indexes correspond to the published order of each question's choices.
    /// The d3 model returns a pair in false, true order for each predicate.
    package static func onDevice(
        _ evidence: DecisionInput.Evidence, score: (Question) throws -> [Double]
    ) throws -> InboxDecision {
        let invalid = Problem("The on-device model returned invalid scores.")
        var attention: InboxDecision.Attention?
        var category: InboxCategory?
        var confidence = 0.0
        var categoryConfidence = 0.0
        var actionProbability = 0.0
        var signals = [String: Double]()
        for question in questions(for: evidence) {
            // These two scores only feed auto-hide. Skip both GPU passes while
            // local inference is promotion-only. Missing scores also veto hiding.
            if question.name == "automated" || question.name == "important" { continue }
            let probabilities = try score(question)
            guard probabilities.count == (question.choices?.count ?? 2),
                probabilities.allSatisfy({ (0...1).contains($0) }),
                abs(probabilities.reduce(0, +) - 1) < 0.00001
            else { throw invalid }
            guard let choices = question.choices else {
                signals[question.name] = probabilities[1]
                continue
            }
            // d3 defines confidence as one minus normalized entropy.
            let entropy = probabilities.reduce(0.0) { $1 > 0 ? $0 - $1 * log($1) : $0 }
            let certainty = max(0, 1 - entropy / log(Double(choices.count)))
            guard let best = probabilities.indices.max(by: { probabilities[$0] < probabilities[$1] }),
                let value = choices[best]["value"]
            else { throw invalid }
            switch question.name {
            case "attention":
                guard let urgent = choices.firstIndex(where: { $0["value"] == "urgent" }),
                    let action = choices.firstIndex(where: { $0["value"] == "action" })
                else { throw invalid }
                actionProbability = min(1, probabilities[urgent] + probabilities[action])
                confidence = certainty
                attention = InboxDecision.Attention(rawValue: value)
            case "category":
                categoryConfidence = certainty
                category = InboxCategory(rawValue: value)
            default: throw invalid
            }
        }
        guard let attention, let category else { throw invalid }
        var result = InboxDecision(
            attention: attention, category: category, confidence: confidence,
            categoryConfidence: categoryConfidence, actionProbability: actionProbability)
        if evidence.source == Source.gmail.rawValue {
            guard let request = signals["request"], let response = signals["response"] else { throw invalid }
            result.signals = MailSignals(request: request, response: response)
        }
        return result
    }
}
