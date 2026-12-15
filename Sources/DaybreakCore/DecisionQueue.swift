import Foundation
import Observation

/// Use one CLI process at a time or up to four API requests. Replacing one thread
/// invalidates its old callback, even if the transport completes after cancellation.
@Observable @MainActor package final class DecisionQueue {
    private struct Job {
        let input: DecisionInput
        let current: @MainActor () -> Bool
        let deliver: @MainActor (InboxDecision) -> Void
    }
    private struct Active {
        let input: DecisionInput
        let token: UUID
        let task: Task<Void, Never>
    }

    private let client: Decisions
    private let key: @Sendable () async throws -> String
    @ObservationIgnored private var pending: [Job] = []
    @ObservationIgnored private var active: [String: Active] = [:]
    @ObservationIgnored private var retryAfter = Date.distantPast
    private var skipped: [String: DecisionInput] = [:]
    package var skippedCount: Int { skipped.count }
    private func remember(_ input: DecisionInput) {
        if skipped.count < 50 || skipped[input.id] != nil { skipped[input.id] = input }
    }
    package func takeSkipped() -> [DecisionInput] {
        defer {
            skipped = [:]
            retryAfter = .distantPast
        }
        return Array(skipped.values)
    }
    package private(set) var count = 0
    package private(set) var issue: String?
    package private(set) var lastMilliseconds: Int?

    package init(client: Decisions = Decisions(), key: @escaping @Sendable () async throws -> String) {
        self.client = client
        self.key = key
    }

    package func submit(
        _ input: DecisionInput, current: @escaping @MainActor () -> Bool,
        deliver: @escaping @MainActor (InboxDecision) -> Void
    ) {
        guard Date.now >= retryAfter else {
            remember(input)
            return
        }
        guard active[input.id]?.input != input,
            !pending.contains(where: { $0.input == input })
        else { return }
        cancel(id: input.id)
        let job = Job(input: input, current: current, deliver: deliver)
        // Keep a live local alert from waiting behind an account's initial sync.
        if input.source.agent, let i = pending.firstIndex(where: { !$0.input.source.agent }) {
            pending.insert(job, at: i)
        } else {
            pending.append(job)
        }
        startAvailable()
    }

    package func cancel(id: String) {
        skipped[id] = nil
        pending.removeAll { $0.input.id == id }
        active.removeValue(forKey: id)?.task.cancel()
        startAvailable()
    }

    package func cancel(source: Source? = nil) {
        func matches(_ input: DecisionInput) -> Bool {
            source == nil || source == (input.source.agent ? .local : input.source)
        }
        skipped = skipped.filter { !matches($0.value) }
        pending.removeAll { matches($0.input) }
        for (id, job) in active where matches(job.input) {
            active.removeValue(forKey: id)?.task.cancel()
        }
        startAvailable()
    }

    package func reset() {
        cancel()
        retryAfter = .distantPast
        lastMilliseconds = nil
        issue = nil
    }

    private func startAvailable() {
        while let next = pending.first, active.count < (next.input.engine.agent == nil ? 4 : 1) {
            let job = pending.removeFirst()
            guard job.current() else { continue }
            let token = UUID()
            let id = job.input.id
            let task = Task { [weak self, client, key] in
                defer {
                    if let self, self.active[id]?.token == token {
                        self.active.removeValue(forKey: id)
                        self.startAvailable()
                    }
                }
                do {
                    try Task.checkCancellation()
                    guard job.current() else { return }
                    let start = ContinuousClock.now
                    let result: InboxDecision
                    if let agent = job.input.engine.agent {
                        result = try await CLITriage(agent: agent, path: job.input.path).classify(job.input.evidence)
                    } else {
                        guard job.input.engine == .api else { return }
                        let credential = try await key()
                        guard !Task.isCancelled, job.current() else { return }
                        result = try await client.classify(job.input, key: credential)
                    }
                    guard !Task.isCancelled, let self, self.active[id]?.token == token, job.current() else { return }
                    self.issue = nil
                    self.lastMilliseconds = Int(start.duration(to: .now) / .milliseconds(1))
                    job.deliver(result)
                } catch {
                    guard !Task.isCancelled, let self, self.active[id]?.token == token else { return }
                    if job.input.engine.agent != nil {
                        self.issue = error.localizedDescription
                    } else {
                        self.issue = (error as? DecisionError ?? .noKey).localizedDescription
                    }
                    // Do not submit an entire new account's backlog to a failing endpoint.
                    self.retryAfter = Date.now.addingTimeInterval(60)
                    for job in self.active.values {
                        self.remember(job.input)
                        job.task.cancel()
                    }
                    for job in self.pending { self.remember(job.input) }
                    self.pending = []
                    self.active = [:]
                    self.count = 0
                }
            }
            active[id] = Active(input: job.input, token: token, task: task)
        }
        count = active.count + pending.count
    }
}
