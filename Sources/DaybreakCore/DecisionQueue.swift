import Foundation
import Observation

/// Use one native classification or CLI process at a time or up to four API requests. Replacing one thread
/// invalidates its old callback, even if the transport completes after cancellation.
@Observable @MainActor package final class DecisionQueue {
    private struct Job {
        let input: DecisionInput
        var group: UUID?
        var existing = false
        var isHidden: (@MainActor (DecisionInput) -> Bool)?
        let current: @MainActor () -> Bool
        let deliver: @MainActor (InboxDecision) -> Void
    }
    private struct Active {
        let input: DecisionInput
        let token: UUID
        let existing: Bool
        let task: Task<Void, Never>
    }

    package struct MailProgress {
        package fileprivate(set) var total: Int
        package fileprivate(set) var stopped = false
        package fileprivate(set) var remaining: Int
        package fileprivate(set) var processing = 0
        package var waiting: Int { remaining - processing }
        package fileprivate(set) var sorted = 0
        package fileprivate(set) var hidden = 0
        package fileprivate(set) var refused = 0
        package var running: Bool { remaining > 0 }
    }
    package private(set) var existingMail: MailProgress?

    private let client: Decisions
    private let onDevice: @Sendable (DecisionInput.Evidence) async throws -> InboxDecision
    private let appleIntelligence: @Sendable (DecisionInput.Evidence) async throws -> InboxDecision?
    private let credential: @Sendable (DecisionAPI) async throws -> DecisionCredential
    @ObservationIgnored private var pending: [Job] = []
    @ObservationIgnored private var active: [String: Active] = [:]
    package private(set) var retryAfter = Date.distantPast
    // A rescan after a pause or transient error must not keep submitting
    // the same refused message. A manual pass can still retry it.
    private var appleRefusals: [String: String] = [:]
    package func wasRefused(_ input: DecisionInput) -> Bool {
        input.engine == .appleIntelligence && appleRefusals[input.id] == input.revision
    }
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
    package private(set) var processingCount = 0
    package private(set) var liveGmailIDs = Set<String>()
    package private(set) var issue: String?
    package private(set) var lastMilliseconds: Int?

    package init(
        client: Decisions = Decisions(),
        onDevice: @escaping @Sendable (DecisionInput.Evidence) async throws -> InboxDecision = { _ in
            throw Problem("On-device triage is unavailable.")
        },
        appleIntelligence: @escaping @Sendable (DecisionInput.Evidence) async throws -> InboxDecision? = AppleTriage
            .classify,
        credential: @escaping @Sendable (DecisionAPI) async throws -> DecisionCredential
    ) {
        self.onDevice = onDevice
        self.appleIntelligence = appleIntelligence
        self.client = client
        self.credential = credential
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
            // Gemini and Jev share one input across all questions. Group messages only for OpenAI.
            let grouped = input.engine == .api && input.source == .gmail
            enqueue(
                Job(
                    input: input, group: grouped ? group : nil, current: { current(input) },
                    deliver: { deliver(input, $0) }))
        }
        startAvailable()
    }

    /// Live jobs stay ahead of history. Only on-device engines can append
    /// automatic batches. Cloud passes stay limited to the confirmed snapshot.
    package func submitExistingMail(
        _ inputs: [DecisionInput], automatic: Bool = false, isHidden: (@MainActor (DecisionInput) -> Bool)? = nil,
        current: @escaping @MainActor (DecisionInput) -> Bool,
        deliver: @escaping @MainActor (DecisionInput, InboxDecision) -> Void
    ) throws {
        if automatic {
            guard existingMail?.stopped != true, inputs.allSatisfy({ $0.engine.runsOnMac }) else { return }
        } else if existingMail?.running == true {
            return
        }
        guard Date.now >= retryAfter else { throw Problem("Wait a minute before trying triage again.") }
        let group = UUID()
        var occupied = Set(active.keys)
        occupied.formUnion(pending.map(\.input.id))
        let start = pending.count
        for input in inputs where input.source == .gmail && occupied.insert(input.id).inserted {
            if automatic && wasRefused(input) { continue }
            skipped[input.id] = nil
            pending.append(
                Job(
                    input: input, group: input.engine == .api ? group : nil, existing: true, isHidden: isHidden,
                    current: { current(input) }, deliver: { deliver(input, $0) }))
        }
        let total = pending.count - start
        guard total > 0 else {
            if automatic { return }
            throw Problem("These conversations are already queued for triage.")
        }
        if automatic && existingMail?.running == true {
            existingMail?.total += total
        } else {
            existingMail = MailProgress(total: total, remaining: total)
        }
        startAvailable()
    }

    package func stopExistingMail() {
        existingMail?.stopped = true
        pending.removeAll { $0.existing }
        for (id, job) in active where job.existing {
            active.removeValue(forKey: id)?.task.cancel()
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
        insert(job)
    }

    private func insert(_ job: Job) {
        // Keep new alerts first, then other live arrivals, then existing mail.
        if job.input.source.agent, let i = pending.firstIndex(where: { !$0.input.source.agent }) {
            pending.insert(job, at: i)
        } else if !job.existing, let i = pending.firstIndex(where: { $0.existing }) {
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

    package func cancelSentMail() {
        cancelMatching { $0.sent }
    }

    package func cancel(source: Source? = nil, account: String? = nil, externalOnly: Bool = false) {
        func matches(_ input: DecisionInput) -> Bool {
            (source == nil || source == (input.source.agent ? .local : input.source))
                && (account == nil || account == input.account)
                && (!externalOnly || !input.engine.runsOnMac)
        }
        if !externalOnly && account == nil && (source == nil || source == .gmail) { existingMail = nil }
        cancelMatching(matches)
    }

    private func cancelMatching(_ matches: (DecisionInput) -> Bool) {
        skipped = skipped.filter { !matches($0.value) }
        pending.removeAll { matches($0.input) }
        for (id, job) in active where matches(job.input) {
            remove(id: id)
        }
        startAvailable()
    }

    package func reset() {
        cancel()
        appleRefusals = [:]
        retryAfter = .distantPast
        lastMilliseconds = nil
        issue = nil
    }

    private func startAvailable() {
        while let next = pending.first,
            Set(active.values.map(\.token)).count < (next.input.engine.decisionAPI != nil ? 4 : 1)
        {
            var jobs = [pending.removeFirst()]
            if let group = next.group {
                while jobs.count < Decisions.groupSize, pending.first?.group == group,
                    pending.first?.input.account == next.input.account
                {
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
                active[job.input.id] = Active(input: job.input, token: token, existing: job.existing, task: task)
            }
        }
        count = active.count + pending.count
        processingCount = active.count
        // Live work precedes history. Keep it out of the separate manual review count.
        let arrivals =
            pending.prefix { !$0.existing }.map(\.input)
            + active.values.filter { !$0.existing }.map(\.input)
        liveGmailIDs = Set(arrivals.filter { $0.source == .gmail }.map(\.id))
        if existingMail?.running == true {
            let processing = active.values.count(where: \.existing)
            existingMail?.processing = processing
            existingMail?.remaining = pending.count(where: \.existing) + processing
        }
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
            } else if first.input.engine == .appleIntelligence {
                work = [first]
                let decision = try await appleIntelligence(first.input.evidence)
                results = [decision.map(Decisions.Outcome.decision) ?? .refused]
            } else if let agent = first.input.engine.agent {
                work = [first]
                let cli = CLITriage(agent: agent, path: first.input.path)
                results = [.decision(try await cli.classify(first.input.evidence) { live(first) })]
            } else {
                guard let api = first.input.engine.decisionAPI else { return }
                let credential = try await self.credential(api)
                work = jobs.filter(live)
                guard !work.isEmpty else { return }
                if work.count == 1 {
                    results = [.decision(try await client.classify(work[0].input, credential: credential))]
                } else {
                    do {
                        results = try await client.classifyMail(work.map(\.input), credential: credential)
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
                    appleRefusals[job.input.id] = nil
                    issue = nil
                    lastMilliseconds = Int(start.duration(to: .now) / .milliseconds(1))
                    job.deliver(decision)
                    if job.existing {
                        existingMail?.sorted += 1
                        if job.isHidden?(job.input) ?? decision.canHide { existingMail?.hidden += 1 }
                    }
                case .retry:
                    var single = job
                    single.group = nil
                    insert(single)
                case .refused:
                    if job.input.engine == .appleIntelligence && job.input.source == .gmail {
                        appleRefusals[job.input.id] = job.input.revision
                    }
                    if job.existing { existingMail?.refused += 1 }
                }
            }
        } catch {
            guard jobs.contains(where: live) else { return }
            if let api = first.input.engine.decisionAPI {
                issue = (error as? DecisionError ?? .noKey).message(for: api)
            } else {
                issue = error.localizedDescription
            }
            // Do not fan out transport, authentication or quota failures.
            retryAfter = Date.now.addingTimeInterval(60)
            for job in active.values {
                if !job.existing { remember(job.input) }
                job.task.cancel()
            }
            for job in pending where !job.existing { remember(job.input) }
            pending = []
            active = [:]
        }
    }
}
