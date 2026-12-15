import DaybreakCore
import Security
import SwiftUI

struct TriageSettings: View {
    let m: Model
    @State private var key = ""
    @State private var saved = false
    @State private var replacing = false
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
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("OpenAI Decisions").font(.title2.weight(.semibold))
                    Spacer()
                    if m.decisions.count > 0 { ProgressView().controlSize(.small) }
                    Text(status).foregroundStyle(Color.dim).font(.callout).monospacedDigit()
                }
                Text(
                    "Sort incoming messages by priority and category. Daybreak shows new messages immediately and keeps local sorting if OpenAI is unavailable."
                )
                .foregroundStyle(Color.dim).lineSpacing(2)
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Label("OpenAI API key", systemImage: "key").font(.headline)
                        Spacer()
                        Link("Get an API key ↗", destination: URL(string: "https://platform.openai.com/api-keys")!)
                    }
                    if !saved || replacing {
                        if replacing && !enabled.isEmpty {
                            Text("After saving a new key, choose the sources to enable for that project.")
                                .font(.callout).foregroundStyle(Color.dim)
                        }
                        HStack {
                            SecureField("API key", text: $key)
                                .textFieldStyle(.roundedBorder).onSubmit { check(save: true) }
                                .disabled(test != nil)
                            if replacing {
                                Button("Cancel") {
                                    key = ""
                                    replacing = false
                                    failure = nil
                                }.disabled(test != nil)
                            }
                            Button("Test and Save") { check(save: true) }
                                .buttonStyle(.borderedProminent).disabled(test != nil || key.trimmed.isEmpty)
                        }
                    } else {
                        HStack {
                            Label("Saved in Keychain", systemImage: "checkmark.circle").foregroundStyle(Color.dim)
                            Spacer()
                            Button("Test") { check(save: false) }
                            Button("Replace…") { replacing = true }
                            Button("Remove", role: .destructive) { remove() }
                        }.disabled(test != nil)
                    }
                    Text(
                        "Testing sends one example message to GPT-6 Luna. OpenAI bills API usage separately from ChatGPT."
                    )
                    .font(.callout).foregroundStyle(Color.dim)
                    if test != nil {
                        HStack {
                            ProgressView().controlSize(.small)
                            Text("Testing a sample decision…")
                        }
                    } else if let problem = failure ?? m.decisions.issue {
                        Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(Color.sun)
                            .textSelection(.enabled)
                    } else if let testResult {
                        Label(testResult, systemImage: "checkmark.circle").foregroundStyle(Color.dim)
                    }
                }.padding(16).overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Color.edge) }

                Text("Messages to classify").font(.headline).padding(.top, 4)
                Text(
                    "For each source you enable, Daybreak sends the source type, subject and an excerpt of the latest incoming message to OpenAI. This includes new imports during sync. Drafts, private chats and earlier messages stay out of the request."
                )
                .lineSpacing(2).foregroundStyle(Color.dim)
                VStack(spacing: 0) {
                    ForEach([Source.local] + Source.services) { source in
                        HStack(spacing: 12) {
                            if source == .local {
                                Image(systemName: "bell").frame(width: 20)
                            } else {
                                Mark(source: source, size: 17).frame(width: 20)
                            }
                            let title = source == .local ? "Agent notifications" : source.rawValue
                            Text(title)
                            Spacer()
                            Toggle(title, isOn: toggle(source)).toggleStyle(.switch).labelsHidden()
                                .disabled(!saved || test != nil || replacing)
                        }.padding(.horizontal, 16).frame(height: 44)
                        if source != .linear { Divider().padding(.leading, 48) }
                    }
                }.overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Color.edge) }
                Text(
                    "Gmail triage also flags possible requests and answers. Agent notifications keep their unread badge. Informational messages from accounts can move to Following. Your rules and snoozes take precedence."
                )
                .font(.callout).foregroundStyle(Color.dim).lineSpacing(2)
                Link(
                    "How triage works ↗",
                    destination: URL(string: "https://github.com/maccman/daybreak/blob/main/docs/TRIAGE.md")!)
            }.frame(maxWidth: 680, alignment: .leading).padding(.horizontal, 34).padding(.vertical, 24)
                .frame(maxWidth: .infinity)
        }.onAppear {
            saved = SecItemCopyMatching(Vault.query(Vault.decisions) as CFDictionary, nil) == errSecSuccess
        }.onDisappear {
            test?.cancel()
            key = ""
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
