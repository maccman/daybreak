import DaybreakCore
import DaybreakMetal
import Security
import SwiftUI

extension DecisionAPI {
    var displayName: String {
        switch self {
        case .openAI: "OpenAI Decisions"
        case .jev: "Jev by TypeSafe AI"
        case .gemini: "Gemini Decision 2"
        }
    }

    fileprivate var keyPage: URL {
        switch self {
        case .openAI: URL(string: "https://platform.openai.com/api-keys")!
        case .jev: URL(string: "https://console.typesafe.ai/keys")!
        case .gemini: URL(string: "https://aistudio.google.com/apikey")!
        }
    }

    fileprivate var testNotice: String {
        switch self {
        case .openAI: "Testing sends one example to GPT-6 Luna. OpenAI bills API usage separately from ChatGPT."
        case .jev: "Testing sends one fictional message to Jev. TypeSafe AI charges for API usage."
        case .gemini:
            "Testing sends one fictional message to Google. API charges may apply. Use a paid project for private messages. Google may review free-tier inputs to improve its products."
        }
    }
}

struct TriageSettings: View {
    let m: Model
    @State private var key = ""
    @State private var saved = false
    @State private var replacing = false
    @State private var removing = false
    @State private var removingModel = false
    @State private var test: Task<Void, Never>?
    @State private var testResult: String?
    @State private var failure: String?

    private var device: DeviceModel { m.deviceModel }
    private var ready: Bool {
        switch engine {
        case .local: false
        case .onDevice: device.installed && !device.busy && DeviceClassifier.supported
        case .api, .jev, .gemini: saved
        case .codex, .claude: installed
        }
    }

    private var enabled: Set<Source> { m.db.preferences.triageSources ?? [] }
    private var status: String {
        if enabled.isEmpty { return engine.agent == nil ? "Local sorting" : "CLI detected" }
        if m.decisions.issue != nil { return "Using local sorting" }
        if m.decisions.count > 0 { return "Sorting \(m.decisions.count)" }
        if let elapsed = m.decisions.lastMilliseconds { return "Last decision · \(elapsed) ms" }
        return "Ready"
    }

    private var engine: TriageEngine { m.db.preferences.triage }
    private var recipient: String {
        engine.decisionAPI?.displayName ?? (engine == .claude ? "Claude" : "OpenAI")
    }
    private var cliPath: String { engine.agent.flatMap { m.db.preferences.paths[$0.rawValue] } ?? "" }
    private var installed: Bool {
        guard let agent = engine.agent else { return false }
        return Agent.executable(agent, path: cliPath) != nil
    }

    var body: some View {
        Form {
            Section {
                Picker("Sort with", selection: Binding(get: { engine }, set: { select($0) })) {
                    Text("Local Rules Only").tag(TriageEngine.local)
                    Text("On-device AI · d3").tag(TriageEngine.onDevice)
                    Text("OpenAI Decisions · API Key").tag(TriageEngine.api)
                    Text("Gemini Decision 2 · API Key").tag(TriageEngine.gemini)
                    Text("Jev · API Key").tag(TriageEngine.jev)
                    Divider()
                    Text("Codex CLI · ChatGPT").tag(TriageEngine.codex)
                    Text("Claude Code").tag(TriageEngine.claude)
                }.disabled(test != nil)
                if let agent = engine.agent {
                    HStack(spacing: 10) {
                        Mark(source: agent, size: 20)
                        Text(installed ? status : "CLI not found").foregroundStyle(.secondary)
                        Spacer()
                        if m.decisions.count > 0 { ProgressView().controlSize(.small) }
                        if installed {
                            Button("Test") { check(save: false) }.disabled(test != nil)
                        } else {
                            Button("Set Up in Agents…") { m.settingsSection = .agents }
                        }
                    }
                } else if engine == .onDevice {
                    deviceControls
                } else if let api = engine.decisionAPI {
                    LabeledContent("Status", value: status)
                    apiKey(api)
                }
                if test != nil {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("Testing with a sample message…")
                    }
                } else if let problem = failure ?? (engine == .onDevice ? device.issue : nil) ?? m.decisions.issue {
                    Label(problem, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange).textSelection(.enabled)
                } else if let testResult {
                    Label(testResult, systemImage: "checkmark.circle").foregroundStyle(.secondary)
                }
            } header: {
                Text("Automatic triage")
            } footer: {
                if let agent = engine.agent {
                    let command = agent == .codex ? "codex login" : "claude auth login"
                    Text(
                        "Sign in from Terminal with \(command). Test sends a fictional message using your plan. Usage limits and any extra usage charges apply."
                    )
                    .textSelection(.enabled)
                } else if engine == .onDevice {
                    Text(
                        "Classification runs on this Mac. The one-time model download connects to Hugging Face. If the model is unavailable, Daybreak uses local rules only."
                    )
                } else if let api = engine.decisionAPI {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(api.testNotice)
                        HStack {
                            if !saved || replacing {
                                Link("Get an API Key", destination: api.keyPage)
                            }
                            if api == .gemini {
                                Link(
                                    "Gemini API Terms",
                                    destination: URL(string: "https://aistudio.google.com/docs/terms")!)
                            }
                        }
                    }
                } else {
                    Text(
                        "Choose On-device AI to classify messages privately on an Apple silicon Mac. You can also use a cloud provider."
                    )
                }
                if engine != .onDevice && m.db.accounts.contains(.gmail) {
                    Text(
                        "Daybreak sorts Gmail locally first. Find routine updates and promotions in View options → Hidden. Your Gmail inbox stays unchanged."
                    )
                }
            }
            if engine != .local { sources }
            if m.decisions.skippedCount > 0 {
                Section {
                    Button("Retry skipped classifications (\(m.decisions.skippedCount))") {
                        let current = m.decisions.takeSkipped().filter { m.db.isCurrent($0) }
                        m.classify(Set(current.map(\.id)))
                    }
                } footer: {
                    Text("Only unchanged messages with the same provider and permission will be retried.")
                    if engine != .onDevice { Text("This uses your plan or API quota.") }
                }
            }

            Section("Sorting rules") {
                if m.db.rules.isEmpty {
                    Text("Use the ••• menu in a conversation to create a rule for a sender or phrase.")
                        .foregroundStyle(.secondary)
                }
                ForEach(m.db.rules) { rule in
                    HStack {
                        Mark(source: rule.source)
                        Text(rule.subject).lineLimit(2).help(rule.subject)
                        Spacer()
                        Text(rule.bucket.label).foregroundStyle(.secondary)
                        Button("Remove") { m.db.rules.removeAll { $0.id == rule.id } }
                            .accessibilityLabel("Remove rule for \(rule.subject)")
                    }
                }
            }

        }
        .onAppear {
            if let api = engine.decisionAPI { loadKeyStatus(api) }
            if engine == .onDevice { device.refresh() }
        }
        .alert("Remove d3 from this Mac?", isPresented: $removingModel) {
            Button("Remove Model", role: .destructive) {
                m.decisions.reset()
                m.db.preferences.triageSources = nil
                m.save()
                failure = nil
                testResult = nil
                device.remove()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                "This frees 3.7 GB and turns off on-device sorting for every source. Existing results stay in your inbox."
            )
        }
        .onDisappear {
            test?.cancel()
            key = ""
            replacing = false
        }
        .alert("Remove the \(engine.decisionAPI?.rawValue ?? "") API key?", isPresented: $removing) {
            Button("Remove", role: .destructive) { remove() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Daybreak will remove the key from Keychain and switch all sources to local sorting.")
        }
    }

    @ViewBuilder private var deviceControls: some View {
        if !DeviceClassifier.supported {
            Label("On-device triage requires an Apple silicon Mac with Metal.", systemImage: "cpu")
        } else if let progress = device.progress {
            HStack {
                VStack(alignment: .leading) {
                    Text(progress == 1 ? "Verifying d3…" : "Downloading d3 · \(progress, format: .percent)")
                    ProgressView(value: progress)
                }
                Button("Cancel") { device.cancel() }
            }
        } else {
            HStack(spacing: 10) {
                Image(systemName: "cpu").foregroundStyle(.secondary)
                VStack(alignment: .leading) {
                    Text("d3 mini · 4B")
                    Text(device.installed ? (enabled.isEmpty ? "Installed on this Mac" : status) : "3.7 GB download")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                if m.decisions.count > 0 { ProgressView().controlSize(.small) }
                if device.installed {
                    Button("Test") { check(save: false) }
                } else {
                    Button("Download Model") {
                        failure = nil
                        testResult = nil
                        device.install()
                    }
                }
                if device.hasFile {
                    Button("Remove…", role: .destructive) { removingModel = true }
                }
            }.disabled(test != nil || device.busy)
        }
    }

    private var sources: some View {
        Section {
            ForEach([Source.local] + Source.services) { source in
                Toggle(isOn: toggle(source)) {
                    HStack(spacing: 10) {
                        if source == .local {
                            Image(systemName: "bell").frame(width: 20)
                        } else {
                            Mark(source: source, size: 17).frame(width: 20)
                        }
                        Text(source == .local ? "Agent notifications" : source.rawValue)
                    }
                }
                .disabled(
                    test != nil || replacing || (!enabled.contains(source) && !ready))
                if source == .gmail, enabled.contains(.gmail), m.db.accounts.contains(.gmail) {
                    ExistingMailTriage(m: m)
                        .disabled(
                            m.decisions.existingMail?.running != true
                                && (test != nil || replacing || !m.writable || !ready))
                }
            }
            if enabled.contains(.local) {
                Button("Send Test Report to Inbox") {
                    do {
                        let report = try AgentNotice.parse([
                            "notify", "Backup completed", "Verification passed. No action needed.", "--agent",
                            "Daybreak Test",
                        ]) { Data() }
                        try report.enqueue(in: LocalPaths.support)
                        if m.importReports() {
                            testResult = "Test report added to Inbox."
                            m.navigate(Route(page: .inbox))
                        }
                    } catch { failure = error.localizedDescription }
                }.disabled(test != nil || !m.writable)
            }
        } header: {
            Text("Messages to classify")
            if engine == .onDevice {
                Text(
                    "For each enabled source, d3 reads the subject and an excerpt of the latest message on this Mac. Changing providers turns these sources off."
                )
            } else {
                Text(
                    "For selected sources, \(recipient) receives the source type, up to 320 bytes of the subject and up to 1,600 bytes of the latest incoming message. Changing providers turns these sources off."
                )
            }
        } footer: {
            VStack(alignment: .leading, spacing: 5) {
                if engine == .onDevice {
                    Text(
                        "For Gmail, d3 checks incoming mail and the last 30 days of your inbox on this Mac. It uses the previous email and Gmail delivery hints to find priority messages and outstanding follow-ups. Only local filters and your rules can hide mail."
                    )
                } else if m.db.accounts.contains(.gmail) {
                    Text(
                        "Gmail triage runs on new mail automatically. You can also sort existing inbox mail that local rules couldn’t classify. Only high-confidence, low-risk automated mail moves to Hidden."
                    )
                } else {
                    Text("Rules and snoozes take priority. If triage fails, Daybreak keeps sorting locally.")
                }
                Link(
                    "How Triage Works",
                    destination: URL(string: "https://github.com/maccman/daybreak/blob/main/docs/TRIAGE.md")!)
            }
        }
    }

    private func loadKeyStatus(_ api: DecisionAPI) {
        saved = SecItemCopyMatching(Vault.query(Vault.account(for: api)) as CFDictionary, nil) == errSecSuccess
    }

    private func select(_ new: TriageEngine) {
        guard engine != new else { return }
        m.decisions.reset()
        if engine == .onDevice {
            device.cancel()
            Task { await device.classifier.unload() }
        }
        if new == .onDevice { device.refresh() }
        m.db.preferences.selectTriage(new)
        m.save()
        key = ""
        replacing = false
        testResult = nil
        failure = nil
        saved = false
        if let api = new.decisionAPI { loadKeyStatus(api) }
    }

    @ViewBuilder private func apiKey(_ api: DecisionAPI) -> some View {
        if !saved || replacing {
            if replacing && !enabled.isEmpty {
                Text("After saving a new key, choose the sources to enable for that project.")
                    .foregroundStyle(.secondary)
            }
            HStack {
                let label = api == .jev ? "TypeSafe API key" : "\(api.rawValue) API key"
                SecureField(label, text: $key, prompt: Text(label))
                    .labelsHidden().textFieldStyle(.roundedBorder).onSubmit { check(save: true) }
                if replacing {
                    Button("Cancel") {
                        key = ""
                        replacing = false
                        failure = nil
                    }
                }
                Button("Test and Save") { check(save: true) }
                    .disabled(key.trimmed.isEmpty)
            }.disabled(test != nil)
        } else {
            HStack {
                Label("Saved in Keychain", systemImage: "key").foregroundStyle(.secondary)
                Spacer()
                Button("Test") { check(save: false) }
                Button("Replace…") { replacing = true }
                Button("Remove…", role: .destructive) { removing = true }
            }.disabled(test != nil)
        }
    }

    private func toggle(_ source: Source) -> Binding<Bool> {
        Binding(
            get: { enabled.contains(source) },
            set: { value in
                var updated = enabled
                if value {
                    updated.insert(source)
                } else {
                    updated.remove(source)
                    m.decisions.cancel(source: source)
                }
                if updated.isEmpty {
                    m.decisions.reset()
                    if engine == .onDevice { Task { await device.classifier.unload() } }
                }
                m.db.preferences.triageSources = updated
                m.save()
            })
    }

    private func check(save: Bool) {
        guard test == nil, !save || !key.trimmed.isEmpty else { return }
        testResult = nil
        failure = nil
        let selected = engine
        let enteredKey = key.trimmed
        test = Task {
            defer { test = nil }
            guard !Task.isCancelled, selected == engine else { return }
            do {
                let start = ContinuousClock.now
                let decision: InboxDecision
                if engine == .onDevice {
                    decision = try await device.classifier.test()
                } else if let agent = engine.agent {
                    decision = try await CLITriage(agent: agent, path: cliPath).test()
                } else {
                    guard let api = selected.decisionAPI else { return }
                    let token = save ? enteredKey : try Vault.get(Vault.account(for: api)).token
                    decision = try await Decisions().test(api: api, key: token)
                }
                let elapsed = Int(start.duration(to: .now) / .milliseconds(1))
                try Task.checkCancellation()
                guard engine == selected else { return }
                if save, let api = selected.decisionAPI {
                    try Vault.set(Vault.account(for: api), Credential(token: enteredKey))
                    // A replacement key can belong to a different API project.
                    m.db.preferences.triageSources = nil
                    m.save()
                    saved = true
                    replacing = false
                    key = ""
                }
                if save || m.decisions.issue != nil { m.decisions.reset() }
                testResult = "Sample · \(decision.category.rawValue) · \(decision.label) · \(elapsed) ms"
            } catch {
                guard !Task.isCancelled, engine == selected else { return }
                if let api = selected.decisionAPI, let issue = error as? DecisionError {
                    failure =
                        save && issue == .noKey
                        ? "Enter an API key without spaces or line breaks."
                        : issue.message(for: api)
                } else {
                    failure = error.localizedDescription
                }
            }
        }
    }

    private func remove() {
        guard let api = engine.decisionAPI else { return }
        do {
            try Vault.remove(Vault.account(for: api))
            m.decisions.reset()
            m.db.preferences.triageSources = nil
            m.save()
            saved = false
            failure = nil
            testResult = nil
            key = ""
        } catch { failure = error.localizedDescription }
    }
}
