import Foundation
import Observation

/// Use one native classification or CLI process at a time or up to four API requests. Replacing one thread
/// invalidates its old callback, even if the transport completes after cancellation.
@Observable @MainActor package final class DecisionQueue {
    private struct Job {
        let input: DecisionInput
        var group: UUID?
        let current: @MainActor () -> Bool
        let deliver: @MainActor (InboxDecision) -> Void
    }
    private struct Active {
        let input: DecisionInput
        let token: UUID
        let task: Task<Void, Never>
    }

    private let client: Decisions
    private let onDevice: @Sendable (DecisionInput.Evidence) async throws -> InboxDecision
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

    package init(
        client: Decisions = Decisions(),
        onDevice: @escaping @Sendable (DecisionInput.Evidence) async throws -> InboxDecision = { _ in
            throw Problem("On-device triage is unavailable.")
        },
        key: @escaping @Sendable () async throws -> String
    ) {
        self.onDevice = onDevice
        self.client = client
        self.key = key
    }

    package func submit(
        _ input: DecisionInput, current: @escaping @MainActor () -> Bool,
        deliver: @escaping @MainActor (InboxDecision) -> Void
    ) {
        enqueue(Job(input: input, current: current, deliver: deliver))
        startAvailable()
    }

    /// Submit one import transaction without holding a lone arrival for a timer.
    package func submit(
        _ inputs: [DecisionInput], current: @escaping @MainActor (DecisionInput) -> Bool,
        deliver: @escaping @MainActor (DecisionInput, InboxDecision) -> Void
    ) {
        let group = UUID()
        for input in inputs {
            let grouped = input.engine == .api && input.source == .gmail
            enqueue(
                Job(
                    input: input, group: grouped ? group : nil, current: { current(input) },
                    deliver: { deliver(input, $0) }))
        }
        startAvailable()
    }

    private func enqueue(_ job: Job) {
        let input = job.input
        guard Date.now >= retryAfter else {
            remember(input)
            return
        }
        guard active[input.id]?.input != input,
            !pending.contains(where: { $0.input == input })
        else { return }
        remove(id: input.id)
        // Keep a live local alert from waiting behind an account's initial sync.
        if input.source.agent, let i = pending.firstIndex(where: { !$0.input.source.agent }) {
            pending.insert(job, at: i)
        } else {
            pending.append(job)
        }
    }

    private func remove(id: String) {
        skipped[id] = nil
        pending.removeAll { $0.input.id == id }
        if let job = active.removeValue(forKey: id),
            !active.values.contains(where: { $0.token == job.token })
        {
            job.task.cancel()
        }
    }

    package func cancel(id: String) {
        remove(id: id)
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
        while let next = pending.first,
            Set(active.values.map(\.token)).count < (next.input.engine == .api ? 4 : 1)
        {
            var jobs = [pending.removeFirst()]
            if let group = next.group {
                while jobs.count < Decisions.groupSize, pending.first?.group == group {
                    jobs.append(pending.removeFirst())
                }
            }
            jobs.removeAll { !$0.current() }
            guard !jobs.isEmpty else { continue }
            let token = UUID()
            let task = Task<Void, Never> { [weak self, jobs] in
                await self?.run(jobs, token: token)
            }
            for job in jobs {
                active[job.input.id] = Active(input: job.input, token: token, task: task)
            }
        }
        count = active.count + pending.count
    }

    private func run(_ jobs: [Job], token: UUID) async {
        func live(_ job: Job) -> Bool {
            !Task.isCancelled && active[job.input.id]?.token == token && job.current()
        }
        defer {
            for job in jobs where active[job.input.id]?.token == token { active[job.input.id] = nil }
            startAvailable()
        }
        guard let first = jobs.first(where: live) else { return }
        let start = ContinuousClock.now
        do {
            let work: [Job]
            let results: [Decisions.Outcome]
            if first.input.engine == .onDevice {
                work = [first]
                results = [.decision(try await onDevice(first.input.evidence))]
            } else if let agent = first.input.engine.agent {
                work = [first]
                let cli = CLITriage(agent: agent, path: first.input.path)
                results = [.decision(try await cli.classify(first.input.evidence))]
            } else {
                guard first.input.engine == .api else { return }
                let credential = try await key()
                work = jobs.filter(live)
                guard !work.isEmpty else { return }
                if work.count == 1 {
                    results = [.decision(try await client.classify(work[0].input, key: credential))]
                } else {
                    do {
                        results = try await client.classifyMail(work.map(\.input), key: credential)
                    } catch let error as DecisionError {
                        switch error {
                        case .invalid, .http(400), .http(413), .http(422):
                            results = Array(repeating: .retry, count: work.count)
                        default: throw error
                        }
                    }
                }
            }
            for (job, result) in zip(work, results) where live(job) {
                switch result {
                case .decision(let decision):
                    issue = nil
                    lastMilliseconds = Int(start.duration(to: .now) / .milliseconds(1))
                    job.deliver(decision)
                case .retry:
                    var single = job
                    single.group = nil
                    pending.append(single)
                case .refused:
                    // Keep the local result. Never automatically resubmit a refusal.
                    break
                }
            }
        } catch {
            guard jobs.contains(where: live) else { return }
            issue =
                first.input.engine != .api
                ? error.localizedDescription : (error as? DecisionError ?? .noKey).localizedDescription
            // Do not fan out transport, authentication or quota failures.
            retryAfter = Date.now.addingTimeInterval(60)
            for job in active.values {
                remember(job.input)
                job.task.cancel()
            }
            for job in pending { remember(job.input) }
            pending = []
            active = [:]
        }
    }
}
