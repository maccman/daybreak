import DaybreakCore
import Foundation

extension Model {
    func classify(_ ids: Set<String>) {
        guard !ids.isEmpty, db.preferences.triageSources?.isEmpty == false else { return }
        let inputs = db.items.filter { ids.contains($0.id) }.sorted { $0.date > $1.date }.compactMap {
            db.candidate($0)
        }
        decisions.submit(
            inputs, current: { [weak self] input in self?.db.isCurrent(input) == true },
            deliver: { [weak self] input, result in self?.applyDecision(result, for: input) })
    }

    private func applyDecision(_ result: InboxDecision, for input: DecisionInput) {
        let photos = self.photos
        db.apply(result, for: input, contacts: photos.loading ? nil : Set(photos.contacts.map(\.email)))
    }

    func triageExistingMail(_ inputs: [DecisionInput], automatic: Bool = false) throws {
        guard writable else { throw Problem("The inbox must be writable to start triage.") }
        // Reuse the same protection index for all checks against one inbox snapshot.
        var generation = -1
        var photosRevision = -1
        var protection: MailProtection?
        try decisions.submitExistingMail(
            inputs, automatic: automatic,
            isHidden: { [weak self] in self?.lookup($0.id)?.bucket == .hidden },
            current: { [weak self] input in
                guard let self, self.writable else { return false }
                if self.db.preferences.triage.runsOnMac {
                    return self.db.isCurrent(input) && self.conversations.discussions[input.id] == nil
                        && self.conversations.parent[input.id] == nil
                }
                guard !self.photos.loading else { return false }
                if generation != self.dbGeneration || photosRevision != self.photos.revision {
                    protection = MailProtection(self.db, contacts: Set(self.photos.contacts.map(\.email)))
                    generation = self.dbGeneration
                    photosRevision = self.photos.revision
                }
                guard let protection else { return false }
                return self.db.canStillTriage(input, protectedBy: protection)
            },
            deliver: { [weak self] input, result in self?.applyDecision(result, for: input) })
    }

    func suggestReply(in conversation: Conversation) {
        let id = conversation.item.id
        guard let context = conversation.replyContext, jobs[id] == nil, db.replyDraft(for: context) == nil else {
            return
        }
        let prefs = db.preferences
        let source = prefs.agent
        let prompt = Agent.prompt(
            item: context, instruction: "Draft a reply.", purpose: .draft, voice: prefs.voice, examples: [])
        jobs[id] = Task {
            defer { jobs[id] = nil }
            do {
                let text = try await Agent.run(source, path: prefs.paths[source.rawValue] ?? "", prompt: prompt)
                try Task.checkCancellation()
                guard let current = visibleItem(id), db.replyDraft(for: current) == nil,
                    let proposal = ReplyProposal(in: conversation, author: source.rawValue, text: text),
                    proposal.matches(db.conversation(for: current))
                else {
                    notify("The conversation changed. Review the latest message.")
                    return
                }
                edit(id) { $0.replyProposal = proposal }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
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
                $0.source == item.source && $0.mailAccount == item.mailAccount && !$0.sample
                    && $0.correspondent == item.correspondent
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
