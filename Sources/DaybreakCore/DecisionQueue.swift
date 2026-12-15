import Foundation
import Observation

/// Hold at most four network requests across all sources. Replacing one thread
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
        guard Date.now >= retryAfter, active[input.id]?.input != input,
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
        pending.removeAll { $0.input.id == id }
        active.removeValue(forKey: id)?.task.cancel()
        startAvailable()
    }

    package func cancel(source: Source? = nil) {
        func matches(_ input: DecisionInput) -> Bool {
            source == nil || source == (input.source.agent ? .local : input.source)
        }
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
        while active.count < 4, !pending.isEmpty {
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
                    let credential = try await key()
                    guard !Task.isCancelled, job.current() else { return }
                    let start = ContinuousClock.now
                    let result = try await client.classify(job.input, key: credential)
                    guard !Task.isCancelled, let self, self.active[id]?.token == token, job.current() else { return }
                    self.issue = nil
                    self.lastMilliseconds = Int(start.duration(to: .now) / .milliseconds(1))
                    job.deliver(result)
                } catch {
                    guard !Task.isCancelled, let self, self.active[id]?.token == token else { return }
                    let problem = error as? DecisionError ?? .noKey
                    self.issue = problem.localizedDescription
                    // Do not submit an entire new account's backlog to a failing endpoint.
                    self.retryAfter = Date.now.addingTimeInterval(60)
                    self.cancel()
                }
            }
            active[id] = Active(input: job.input, token: token, task: task)
        }
        count = active.count + pending.count
    }
}
