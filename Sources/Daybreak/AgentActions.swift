import DaybreakCore
import Foundation

extension Model {
    func classify(_ ids: Set<String>) {
        guard !ids.isEmpty, db.preferences.triageSources?.isEmpty == false else { return }
        for item in db.items where ids.contains(item.id) {
            guard let input = db.candidate(item) else { continue }
            decisions.submit(
                input, current: { [weak self] in self?.db.isCurrent(input) == true },
                deliver: { [weak self] result in self?.db.apply(result, for: input) })
        }
    }

    func chat(_ source: Source, text: String) {
        var item = Item(
            id: UUID().uuidString, source: source, sender: source.rawValue, title: String(text.prefix(65)),
            posts: [], destination: .agent)
        item.unread = false
        db.items.append(item)
        navigate(Route(thread: item.id))
        ask(item, instruction: text, purpose: .chat)
    }
    func ask(_ item: Item, instruction: String, purpose: Agent.Purpose) {
        guard jobs[item.id] == nil, !instruction.trimmed.isEmpty else { return }
        let prefs = db.preferences
        let source = purpose == .chat && Source.agents.contains(item.source) ? item.source : prefs.agent
        let path = prefs.paths[source.rawValue] ?? ""
        var examples: [String] = []
        if purpose == .draft && prefs.learnVoice && !item.sample && !item.source.agent {
            examples = db.items.filter {
                $0.source == item.source && !$0.sample && $0.correspondent == item.correspondent
            }
            .flatMap(\.posts).filter(\.mine).sorted { $0.date > $1.date }.prefix(3).map { String($0.text.prefix(500)) }
        }
        let prompt = Agent.prompt(
            item: item, instruction: instruction, purpose: purpose, voice: prefs.voice, examples: examples)
        if purpose == .chat {
            edit(item.id) {
                $0.recordAgentTurn(Post("You", instruction, mine: true), purpose: purpose, reading: true)
            }
        }
        jobs[item.id] = Task {
            defer { jobs[item.id] = nil }
            do {
                let result = try await Agent.run(source, path: path, prompt: prompt)
                try Task.checkCancellation()
                let reading = route.thread == item.id
                edit(item.id) {
                    let response = Post(source.rawValue, result)
                    if purpose == .document && $0.document == nil && $0.revision == item.revision {
                        $0.document = result
                    } else if purpose == .draft && $0.draft == item.draft && $0.revision == item.revision {
                        $0.draft = result
                        $0.draftedBy = source.rawValue
                    } else {
                        $0.recordAgentTurn(response, purpose: purpose, reading: reading)
                    }
                }
                if !reading { notify("\(source.rawValue) finished · \(item.title)") }
            } catch {
                if purpose == .chat {
                    edit(item.id) {
                        $0.bucket = .needs
                        $0.reason = "No answer yet"
                    }
                }
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
}
