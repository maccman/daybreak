import Foundation

/// Gemini Decisions and TypeSafe System One share question and answer formats.
/// Each request evaluates one message, including during existing-mail triage.
enum NamedDecisions {
    struct Gemini: Encodable, Sendable {
        private let model = "gemini-decision-2"
        private let input: String
        private let questions: [String: Question]

        init(_ evidence: DecisionInput.Evidence) throws {
            // Gemini accepts structured data as JSON text, not an arbitrary input object.
            input = String(decoding: try JSONEncoder().encode(evidence), as: UTF8.self)
            questions = try NamedDecisions.questions(for: evidence)
        }
    }

    struct Jev: Encodable, Sendable {
        private let model = "jev-latest"
        private let state: DecisionInput.Evidence
        private let questions: [String: Question]

        init(_ evidence: DecisionInput.Evidence) throws {
            state = evidence
            questions = try NamedDecisions.questions(for: evidence)
        }
    }

    private struct Question: Encodable {
        let type: String
        let instructions: String
        let criteria: [String: String]?

        init(_ question: Decisions.Question) throws {
            instructions = question.instructions
            if let choices = question.choices {
                type = "choice"
                var options = [String: String]()
                for choice in choices {
                    guard let value = choice["value"], let description = choice["description"] else {
                        throw DecisionError.invalid
                    }
                    options[value] = description
                }
                criteria = options
            } else {
                type = "noul"
                criteria = nil
            }
        }
    }

    private static func questions(for evidence: DecisionInput.Evidence) throws -> [String: Question] {
        try Dictionary(
            uniqueKeysWithValues: Decisions.questions(for: evidence).map {
                ($0.name, try Question($0))
            })
    }

    private struct Response: Decodable {
        struct Answer: Decodable {
            let type: String
            let choice: String?
            let confidence: Double?
            let noul: Double?
        }
        let answers: [String: Answer]
    }

    static func decode(_ data: Data, mail: Bool) throws -> InboxDecision {
        guard let response = try? JSONDecoder().decode(Response.self, from: data) else { throw DecisionError.invalid }
        // For yes/no answers, noul is P(yes) even when confidence is high for "no".
        let answers = try response.answers.map { name, answer -> Decisions.Answer in
            guard answer.type == "choice" || answer.type == "noul" else { throw DecisionError.invalid }
            return Decisions.Answer(
                type: answer.type == "noul" ? "predicate" : "choice", name: name, choice: answer.choice,
                confidence: answer.confidence, probability: answer.noul)
        }
        return try Decisions.decode(answers, mail: mail)
    }
}
