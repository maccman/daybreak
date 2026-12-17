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
        case .geminiOAuth: "Gemini Decision 2 on Google Cloud"
        }
    }

    fileprivate var setupPage: URL {
        switch self {
        case .openAI: URL(string: "https://platform.openai.com/api-keys")!
        case .jev: URL(string: "https://console.typesafe.ai/keys")!
        case .gemini: URL(string: "https://aistudio.google.com/apikey")!
        case .geminiOAuth:
            URL(string: "https://github.com/maccman/daybreak/blob/main/docs/GOOGLE.md#gemini-decision-2")!
        }
    }

    fileprivate var testNotice: String {
        switch self {
        case .openAI: "Testing sends one example to GPT-6 Luna. OpenAI bills API usage separately from ChatGPT."
        case .jev: "Testing sends one fictional message to Jev. TypeSafe AI charges for API usage."
        case .gemini:
            "Testing sends one fictional message to Google. API charges may apply. Use a paid project for private messages. Google may review free-tier inputs to improve its products."
        case .geminiOAuth:
            "Sign-in requests broad Google Cloud access. Daybreak uses it only for Gemini decisions. Testing sends one fictional message. Google bills the selected Cloud project."
        }
    }
}

struct TriageSettings: View {
    let m: Model
    @State private var key = ""
    @State private var project = ""
    @State private var desktop = Credential.desktopClient
    @State private var login: GoogleLogin?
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
        case .appleIntelligence: AppleTriage.unavailableReason == nil
        case .onDevice: device.installed && !device.busy && DeviceClassifier.supported
        case .api, .jev, .gemini, .geminiOAuth: saved
        case .codex, .claude: installed
        }
    }

    private var enabled: Set<Source> { m.db.preferences.triageSources ?? [] }
    private var status: String {
        if enabled.isEmpty { return engine.agent == nil ? "Local sorting" : "CLI detected" }
        if m.decisions.issue != nil { return "Using local sorting" }
        if m.decisions.count > 0 {
            let active = m.decisions.processingCount
            return "\(active) in progress · \(m.decisions.count - active) waiting"
        }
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
                Picker(
                    "Sort with",
                    selection: Binding(get: { engine == .gemini ? .geminiOAuth : engine }, set: { select($0) })
                ) {
                    Text("Local Rules Only").tag(TriageEngine.local)
                    Text("Gemini Decision 2").tag(TriageEngine.geminiOAuth)
                    Text("Apple Intelligence").tag(TriageEngine.appleIntelligence)
                    Text("On-device AI · d3").tag(TriageEngine.onDevice)
                    Text("OpenAI Decisions · API Key").tag(TriageEngine.api)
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
                } else if engine == .appleIntelligence {
                    HStack(spacing: 10) {
                        Label("Apple Intelligence", systemImage: "apple.intelligence")
                        Spacer()
                        if let reason = AppleTriage.unavailableReason {
                            Text(reason).foregroundStyle(.secondary)
                        } else {
                            if m.decisions.count > 0 { ProgressView().controlSize(.small) }
                            Text(enabled.isEmpty ? "Ready on this Mac" : status).foregroundStyle(.secondary)
                            Button("Test") { check(save: false) }.disabled(test != nil)
                        }
                    }
                } else if engine == .onDevice {
                    deviceControls
                } else if let api = engine.decisionAPI {
                    if api == .geminiOAuth || api == .gemini {
                        Picker("Connect with", selection: Binding(get: { engine }, set: { select($0) })) {
                            Text("Google sign-in").tag(TriageEngine.geminiOAuth)
                            Text("API key").tag(TriageEngine.gemini)
                        }.pickerStyle(.segmented).disabled(test != nil)
                    }
                    LabeledContent("Status", value: status)
                    if api == .geminiOAuth { googleAccount } else { apiKey(api) }
                }
                if test != nil {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text(login == nil ? "Testing with a sample message…" : "Waiting for Google sign-in…")
                        if login != nil {
                            Spacer()
                            Button("Cancel") {
                                test?.cancel()
                                login?.cancel()
                            }
                        }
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
                } else if engine == .appleIntelligence {
                    Text(
                        "Sorting runs on this Mac without an API key. Test uses a fictional message. If Apple Intelligence can’t classify a message, Daybreak keeps the local result."
                    )
                } else if engine == .onDevice {
                    Text(
                        "Classification runs on this Mac. The one-time model download connects to Hugging Face. If the model is unavailable, Daybreak uses local rules only."
                    )
                } else if let api = engine.decisionAPI {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(api.testNotice)
                        HStack {
                            if api == .geminiOAuth {
                                Link("Google Cloud Setup", destination: api.setupPage)
                            } else if !saved || replacing {
                                Link("Get an API Key", destination: api.setupPage)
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
                        "Choose Gemini Decision 2 to sort messages with Google, or On-device AI to classify privately on this Mac."
                    )
                }
                if engine != .onDevice && !m.db.mailboxes.isEmpty {
                    Text(
                        "Find pitches and offers in Go → Promotions. Other filtered mail stays in Go → Hidden. Sorting leaves Gmail unchanged."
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
                    if !engine.runsOnMac { Text("This uses your plan or API quota.") }
                }
            }

            PriorityLearningSettings(m: m)
            Section("Sorting rules") {
                if m.db.rules.isEmpty {
                    Text("Use the ••• menu in a conversation to create a rule for a sender or phrase.")
                        .foregroundStyle(.secondary)
                }
                ForEach(m.db.rules) { rule in
                    HStack {
                        Mark(source: rule.source)
                        VStack(alignment: .leading) {
                            Text(rule.subject).lineLimit(2).help(rule.subject)
                            if m.db.mailboxes.count > 1, let account = rule.mailAccount {
                                Text(account).font(.caption).foregroundStyle(.secondary)
                            }
                        }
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
            login?.cancel()
            key = ""
            replacing = false
        }
        .alert(
            engine == .geminiOAuth ? "Disconnect Gemini?" : "Remove the \(engine.decisionAPI?.rawValue ?? "") API key?",
            isPresented: $removing
        ) {
            Button("Remove", role: .destructive) { remove() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Daybreak will remove this credential from Keychain and switch all sources to local sorting.")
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
                if source == .gmail, enabled.contains(.gmail), !m.db.mailboxes.isEmpty {
                    if !engine.runsOnMac {
                        Toggle(
                            isOn: Binding(
                                get: { m.db.preferences.reviewSentMail },
                                set: { enabled in
                                    m.db.preferences.reviewSentMail = enabled
                                    if !enabled { m.decisions.cancelSentMail() }
                                    m.save()
                                }
                            )
                        ) {
                            Text("Find follow-ups in sent mail")
                            Text(
                                "Share the subject and a short excerpt of new emails you send with \(recipient) to find replies you’re waiting for. Older mail requires confirmation."
                            )
                        }
                        .disabled(test != nil || replacing || (!m.db.preferences.reviewSentMail && !ready))
                    }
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
            if engine.runsOnMac {
                Text(
                    "For each enabled source, \(engine.localModelName) reads the subject and an excerpt of the latest message on this Mac. Changing providers turns these sources off."
                )
            } else {
                Text(
                    "For selected sources, \(recipient) receives the source type, up to 320 bytes of the subject and up to 1,600 bytes of the latest incoming message. Changing providers turns these sources off."
                )
            }
        } footer: {
            VStack(alignment: .leading, spacing: 5) {
                if engine.runsOnMac {
                    Text(
                        "For Gmail, \(engine.localModelName) reviews incoming and sent mail and catches up on the last 30 days as mail syncs to this Mac. Look in All for imported inbox mail. Recent requests that still need your attention can appear in Priority. Clear pitches can move to Promotions."
                    )
                } else {
                    if m.db.preferences.needsGmailConsent {
                        Text("Gmail triage is paused because more mail now qualifies. Turn Gmail on again to resume.")
                    }
                    Text(
                        "When Gmail is on, Daybreak sends excerpts of new mail automatically, including replies and mail from contacts. It skips recognized passcodes and never sends attachment contents for triage. Sending older mail requires confirmation."
                    )
                }
                if engine != .appleIntelligence {
                    Text(
                        "Apple Intelligence can check earlier Gmail classifications for unsolicited pitches on this Mac."
                    )
                }
                Link(
                    "How Triage Works",
                    destination: URL(string: "https://github.com/maccman/daybreak/blob/main/docs/TRIAGE.md")!)
            }
        }
    }

    private func loadKeyStatus(_ api: DecisionAPI) {
        if api == .geminiOAuth {
            project = m.db.preferences.geminiProject ?? ""
            desktop = Credential.desktopClient
        }
        saved = SecItemCopyMatching(Vault.query(Vault.account(for: api)) as CFDictionary, nil) == errSecSuccess
        if api == .geminiOAuth && !GoogleAccess.validProject(project) { saved = false }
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

    @ViewBuilder private var googleAccount: some View {
        if saved && !replacing {
            HStack {
                Label(m.db.preferences.geminiProject ?? "", systemImage: "checkmark.circle")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Test") { check(save: false) }
                Button("Change…") { replacing = true }
                Button("Disconnect…", role: .destructive) { removing = true }
            }.disabled(test != nil)
        } else {
            TextField("Cloud project ID", text: $project, prompt: Text("my-cloud-project"))
                .disabled(test != nil)
            if !project.trimmed.isEmpty && !GoogleAccess.validProject(project.trimmed) {
                Text("Enter a 6–30 character project ID with lowercase letters, numbers or hyphens.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if desktop == nil {
                Text("Import a Google OAuth desktop client to sign in with this build.").foregroundStyle(.secondary)
            }
            HStack {
                Button(desktop == nil ? "Import Desktop Client…" : "Change Client…") {
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = [.json]
                    guard panel.runModal() == .OK, let file = panel.url else { return }
                    do {
                        let client = try DesktopClient.read(Data(contentsOf: file))
                        desktop = client
                        if project.trimmed.isEmpty { project = client.projectID ?? "" }
                        failure = nil
                    } catch { failure = error.localizedDescription }
                }
                Spacer()
                if replacing {
                    Button("Cancel") {
                        replacing = false
                        failure = nil
                        loadKeyStatus(.geminiOAuth)
                    }
                }
                Button("Sign In with Google") { check(save: true) }
                    .disabled(desktop == nil || !GoogleAccess.validProject(project.trimmed))
            }.disabled(test != nil)
            if replacing && !enabled.isEmpty {
                Text("After signing in, choose which sources to enable for the new account.").foregroundStyle(
                    .secondary)
            }
        }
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
        guard test == nil, !save || engine == .geminiOAuth || !key.trimmed.isEmpty else { return }
        testResult = nil
        failure = nil
        let selected = engine
        let enteredKey = key.trimmed
        let projectID = project.trimmed
        test = Task {
            defer {
                login = nil
                test = nil
            }
            guard !Task.isCancelled, selected == engine else { return }
            do {
                var replacement: Credential?
                if save && selected == .geminiOAuth {
                    guard let desktop, GoogleAccess.validProject(projectID) else { return }
                    let auth = GoogleLogin()
                    login = auth
                    var grant = try await auth.signIn(id: desktop.id, secret: desktop.secret, purpose: .gemini)
                    login = nil
                    try Task.checkCancellation()
                    grant.projectID = projectID
                    replacement = grant
                } else if save {
                    replacement = Credential(token: enteredKey)
                }
                let start = ContinuousClock.now
                let decision: InboxDecision
                if selected == .appleIntelligence {
                    decision = try await AppleTriage.test()
                } else if selected == .onDevice {
                    decision = try await device.classifier.test()
                } else if let agent = engine.agent {
                    decision = try await CLITriage(agent: agent, path: cliPath).test()
                } else {
                    guard let api = selected.decisionAPI else { return }
                    let entry = try replacement ?? Vault.get(Vault.account(for: api))
                    let credential: DecisionCredential
                    if api == .geminiOAuth {
                        guard entry.projectID == projectID else { throw DecisionError.noKey }
                        // Testing another account must leave an active grant's token refresh alone.
                        let session = save ? GeminiSession() : .shared
                        credential = try await session.access(entry)
                    } else {
                        credential = .key(entry.token)
                    }
                    decision = try await Decisions().test(api: api, credential: credential)
                }
                let elapsed = Int(start.duration(to: .now) / .milliseconds(1))
                try Task.checkCancellation()
                guard engine == selected else { return }
                if let replacement, let api = selected.decisionAPI {
                    try Vault.set(Vault.account(for: api), replacement)
                    if api == .geminiOAuth { m.db.preferences.geminiProject = projectID }
                    // A new credential can belong to a different project or account.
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
                        save && api != .geminiOAuth && issue == .noKey
                        ? "Enter an API key without spaces or line breaks."
                        : issue.message(for: api)
                } else if selected == .geminiOAuth && error is SyncFailure {
                    failure = "Google couldn’t complete sign-in. Check your desktop client and try again."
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
            if api == .geminiOAuth {
                m.db.preferences.geminiProject = nil
                project = ""
                desktop = Credential.desktopClient
                Task { await GeminiSession.shared.reset() }
            }
            m.db.preferences.triageSources = nil
            m.save()
            saved = false
            failure = nil
            testResult = nil
            key = ""
        } catch { failure = error.localizedDescription }
    }
}

private struct PriorityLearningSettings: View {
    let m: Model
    @State private var resetting = false

    var body: some View {
        Section {
            Text(
                "Use Mark as Priority or Not Priority on Gmail conversations. Daybreak learns separately for each account on this Mac."
            )
            if m.db.priorityCorrections?.isEmpty == false {
                let impact = m.inboxFocus.impact(in: m.db, index: m.conversations, at: m.clock)
                let end = Date.now
                let week: TimeInterval = 7 * 86400
                let current = PriorityMetrics(m.db, from: end - week, until: end)
                let previous = PriorityMetrics(m.db, from: end - 2 * week, until: end - week)
                Grid(alignment: .trailing, horizontalSpacing: 18, verticalSpacing: 6) {
                    GridRow {
                        Color.clear.frame(height: 0)
                        Text("Last 7 days")
                        Text("Prior 7 days")
                    }.foregroundStyle(.secondary)
                    metric("Removed from Priority", current.removed, previous.removed)
                    metric("Marked as Priority", current.promoted, previous.promoted)
                    metric("Repeat corrections", current.repeated, previous.repeated)
                    metric("Learned removals you reversed", current.missedByLearning, previous.missedByLearning)
                    metric("Learned additions you reversed", current.unwantedByLearning, previous.unwantedByLearning)
                }.monospacedDigit()
                Text(
                    "Learning currently adds \(impact.added) to Priority and leaves \(impact.removed) in All. Weekly counts cover only messages you corrected."
                )
                .font(.callout).foregroundStyle(.secondary)
                Button("Reset Priority Learning…", role: .destructive) { resetting = true }
                    .alert("Reset Priority learning for all accounts?", isPresented: $resetting) {
                        Button("Reset Learning", role: .destructive) {
                            m.db.priorityCorrections = nil
                            if m.reversal?.priorityHistory != nil {
                                m.reversal = nil
                                m.message = nil
                            }
                        }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text(
                            "This clears learned preferences and correction history. Individual messages keep the priority you chose."
                        )
                    }
            }
        } header: {
            Text("Priority learning")
        } footer: {
            Text(
                "Reading, archiving, pinning and completing follow-ups don’t teach Daybreak. Older feedback gradually loses influence."
            )
        }
    }

    private func metric(_ title: String, _ current: Int, _ previous: Int) -> some View {
        GridRow {
            Text(title).frame(maxWidth: .infinity, alignment: .leading)
            Text("\(current)")
            Text("\(previous)")
        }
    }
}
