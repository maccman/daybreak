import DaybreakCore
import Security
import SwiftUI

struct TriageSettings: View {
    let m: Model
    @State private var key = ""
    @State private var saved = false
    @State private var replacing = false
    @State private var removing = false
    @State private var test: Task<Void, Never>?
    @State private var testResult: String?
    @State private var failure: String?

    private var enabled: Set<Source> { m.db.preferences.decisionSources ?? [] }
    private var status: String {
        if enabled.isEmpty { return "Local sorting" }
        if m.decisions.issue != nil { return "Using local sorting" }
        if m.decisions.count > 0 { return "Sorting \(m.decisions.count)" }
        if let elapsed = m.decisions.lastMilliseconds { return "Last decision · \(elapsed) ms" }
        return "Ready for new messages"
    }

    var body: some View {
        Form {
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

            Section {
                HStack(spacing: 10) {
                    Mark(source: .codex, size: 20)
                    Text("OpenAI Decisions").fontWeight(.medium)
                    Spacer()
                    if m.decisions.count > 0 { ProgressView().controlSize(.small) }
                    Text(status).foregroundStyle(.secondary).monospacedDigit()
                }
                apiKey
                if test != nil {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("Testing a sample decision…")
                    }
                } else if let problem = failure ?? m.decisions.issue {
                    Label(problem, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange).textSelection(.enabled)
                } else if let testResult {
                    Label(testResult, systemImage: "checkmark.circle").foregroundStyle(.secondary)
                }
            } header: {
                Text("Automatic triage")
            } footer: {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Testing sends one example to GPT-6 Luna. OpenAI bills API usage separately from ChatGPT.")
                    if !saved || replacing {
                        Link("Get an API Key", destination: URL(string: "https://platform.openai.com/api-keys")!)
                    }
                }
            }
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
                    .disabled(!saved || test != nil || replacing)
                }
            } header: {
                Text("Messages to classify")
                Text(
                    "For each selected source, Daybreak sends OpenAI the source type, subject and an excerpt of the latest incoming message, including new imports during sync. Drafts, private chats and earlier messages stay out of the request."
                )
            } footer: {
                VStack(alignment: .leading, spacing: 5) {
                    Text(
                        "OpenAI sorts by priority and category. Rules and snoozes take precedence. If OpenAI is unavailable, Daybreak keeps sorting locally."
                    )
                    Link(
                        "How Triage Works",
                        destination: URL(string: "https://github.com/maccman/daybreak/blob/main/docs/TRIAGE.md")!)
                }
            }
        }
        .onAppear {
            saved = SecItemCopyMatching(Vault.query(Vault.decisions) as CFDictionary, nil) == errSecSuccess
        }
        .onDisappear {
            test?.cancel()
            key = ""
            replacing = false
        }
        .alert("Remove the OpenAI API key?", isPresented: $removing) {
            Button("Remove", role: .destructive) { remove() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Daybreak will remove the key from Keychain and switch all sources to local sorting.")
        }
    }

    @ViewBuilder private var apiKey: some View {
        if !saved || replacing {
            if replacing && !enabled.isEmpty {
                Text("After saving a new key, choose the sources to enable for that project.")
                    .foregroundStyle(.secondary)
            }
            HStack {
                SecureField("OpenAI API key", text: $key, prompt: Text("OpenAI API key"))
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
                if updated.isEmpty { m.decisions.reset() }
                m.db.preferences.decisionSources = updated
                m.save()
            })
    }

    private func check(save: Bool) {
        guard test == nil, !save || !key.trimmed.isEmpty else { return }
        testResult = nil
        failure = nil
        test = Task {
            defer { test = nil }
            do {
                let token = save ? key.trimmed : try Vault.get(Vault.decisions).token
                let start = ContinuousClock.now
                let decision = try await Decisions().test(key: token)
                let elapsed = Int(start.duration(to: .now) / .milliseconds(1))
                try Task.checkCancellation()
                if save {
                    try Vault.set(Vault.decisions, Credential(token: token))
                    // A replacement key can belong to a different API project.
                    m.db.preferences.decisionSources = nil
                    m.save()
                    saved = true
                    replacing = false
                    key = ""
                }
                if save || m.decisions.issue != nil { m.decisions.reset() }
                testResult = "Sample · \(decision.category.rawValue) · \(decision.label) · \(elapsed) ms"
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
    }

    private func remove() {
        do {
            try Vault.remove(Vault.decisions)
            m.decisions.reset()
            m.db.preferences.decisionSources = nil
            m.save()
            saved = false
            failure = nil
            testResult = nil
            key = ""
        } catch { failure = error.localizedDescription }
    }
}
