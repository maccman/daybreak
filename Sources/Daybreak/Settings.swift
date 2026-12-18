import AppKit
import DaybreakCore
import SwiftUI

struct PreferencesView: View {
    @Bindable var m: Model

    var body: some View {
        TabView(selection: $m.settingsSection) {
            Tab("General", systemImage: "gearshape", value: SettingsSection.general) {
                GeneralSettings(m: m)
            }
            Tab("Connections", systemImage: "person.crop.circle", value: SettingsSection.connections) {
                Connections(m: m)
            }
            Tab("Agents", systemImage: "sparkles", value: SettingsSection.agents) {
                AgentSettings(m: m)
            }
            Tab("Triage", systemImage: "tray.2", value: SettingsSection.triage) {
                TriageSettings(m: m)
            }
        }
        .formStyle(.grouped)
        .frame(width: 620, height: m.settingsSection == .general ? 450 : 560)
    }
}

struct SettingsSheet<Content: View>: View {
    let title: String
    @ViewBuilder var content: () -> Content
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.title2.bold()).padding(.horizontal, 20).padding(.top, 18)
            content().formStyle(.grouped)
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }.padding(.horizontal, 20).padding(.bottom, 16)
        }.frame(width: 580, height: 470)
    }
}

private struct GeneralSettings: View {
    @Bindable var m: Model
    var body: some View {
        Form {
            Section { AppearancePicker(selection: $m.db.preferences.appearance) }
            Section("Inbox") {
                Picker("Check for messages", selection: $m.db.preferences.refreshSchedule) {
                    Text("Automatically").tag(RefreshSchedule.automatic)
                    Text("Manually").tag(RefreshSchedule.minutes(0))
                }
                if m.summaries.available() {
                    Toggle(isOn: $m.automaticSummaries) {
                        Text("Summarize messages automatically")
                        Text("Apple Intelligence runs on this Mac when you open a conversation.")
                    }
                }
                SemanticRow(model: m)
            }
            if m.updates.configured { UpdateSettings(updates: m.updates) }
        }
    }
}

struct SampleSettings: View {
    @Bindable var m: Model
    @Environment(\.dismiss) private var dismiss
    @State private var reset = false
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Sample Inbox").font(.title2.bold())
            Toggle("Show sample inbox", isOn: $m.db.preferences.showSample)
                .onChange(of: m.db.preferences.showSample) { _, shown in
                    if !shown { m.clearSampleNavigation() }
                }
            Text("Sample replies stay on this Mac. Asking an agent shares the conversation with its command-line tool.")
                .foregroundStyle(.secondary)
            HStack {
                Button("Reset Samples…") { reset = true }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width: 400)
            .alert("Reset sample threads?", isPresented: $reset) {
                Button("Reset", role: .destructive) {
                    m.clearSampleNavigation()
                    for item in m.db.items where item.sample {
                        m.jobs[item.id]?.cancel()
                        m.summaries.cancel(id: item.id)
                    }
                    m.db.items.removeAll { $0.sample }
                    m.db.items += Samples.make()
                    m.db.preferences.showSample = true
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Changes to sample threads will be lost. Connected accounts are unaffected.")
            }
    }
}

struct NewChat: View {
    var m: Model
    @Environment(\.dismiss) var dismiss
    @State private var text = ""
    @State var agent: Source
    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            HStack {
                Text("New agent conversation").font(.title2.weight(.medium))
                Spacer()
                Picker("", selection: $agent) { ForEach(Source.agents) { Text($0.rawValue).tag($0) } }.frame(width: 140)
            }
            TextField("What can \(agent.rawValue) help with?", text: $text, axis: .vertical)
                .lineLimit(5...12).textFieldStyle(.plain).padding(12).background(
                    Color.shell, in: .rect(cornerRadius: 10)
                )
                .background { InboxKeyMonitor { $0.leaveEditor() } }
            Text(
                "Your prompt goes to your local \(agent.rawValue) CLI and its configured model. Agents return text for review."
            ).foregroundStyle(Color.dim).font(.callout)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Send  ⌘↵") {
                    dismiss()
                    m.chat(agent, text: text.trimmed)
                }
                .keyboardShortcut(.return, modifiers: .command).buttonStyle(.borderedProminent).disabled(
                    text.trimmed.isEmpty)
            }
        }.padding(24).frame(width: 500)
    }
}

struct KeysView: View {
    @Environment(\.dismiss) var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Keyboard shortcuts").font(.title2.weight(.medium))
            Text("Select a conversation or open it. Press Esc to leave a text field before using single keys.")
                .foregroundStyle(.secondary)
            HStack(alignment: .top, spacing: 20) {
                VStack(spacing: 18) {
                    section(
                        "Organize in Daybreak",
                        [
                            ("Archive or reopen", "E"), ("Undo action or send", "⌘Z  or  Z"),
                            ("Toggle read status", "U"), ("Mark read / unread", "⇧I / ⇧U"),
                            ("Mark or remove Priority", "⇧P"), ("Pin or unpin in Priority", "P"),
                            ("Snooze until 9 AM tomorrow", "L"), ("Pick a snooze date and time", "⇧L"),
                            ("Hide", "H"), ("Move to Inbox", "I"),
                        ])
                }
                Divider()
                VStack(spacing: 18) {
                    section(
                        "Write",
                        [
                            ("New message", "C  or  ⌘N"), ("Reply", "R"),
                            ("Reply All or Sender Only…", "A"), ("Forward latest email as text", "F"),
                            ("Full email editor", "V"), ("Team chat", "T"),
                            ("Attach files in editor", "⇧⌘A"), ("Focus Cc in editor", "⇧⌘C"),
                            ("New line in message", "↵"), ("Leave the text field", "Esc"),
                            ("Send", "⌘↵"), ("Send & Archive", "⇧⌘↵"),
                        ])
                    section(
                        "Daybreak",
                        [
                            ("Sync now", "⌘R"), ("New agent conversation", "⇧⌘N"),
                            ("Settings", "⌘,"), ("Keyboard shortcuts", "?  or  ⌘/"),
                        ])
                }
                Divider()
                VStack(spacing: 18) {
                    section(
                        "Navigate",
                        [
                            ("Previous / next", "↑ ↓  or  K J"), ("Open", "O  or  ↵"),
                            ("Clear filters or go back", "Esc"), ("Back / forward", "⌘[ / ⌘]"),
                            ("Search", "/  or  ⌘F"), ("Quick Lookup / actions", "⌘K / Tab"),
                            ("Search Gmail", "⇧⌘F"), ("Next / previous match", "⌘G / ⇧⌘G"),
                            ("Toggle avatar sidebar", "⌃⌘S"),
                        ])
                    section(
                        "Mailboxes",
                        [
                            ("Priority / All", "⌘1 / ⌘2"), ("Archive", "⌘3"),
                            ("Connections", "⌘4"), (Page.workspace.rawValue, "⌘5"),
                            ("Newsletters / Updates", "⌘7 / ⌘8"), ("Promotions", "⌘9"),
                            ("Show Gmail accounts", "Hold ⌥"),
                        ])
                }
            }.fixedSize(horizontal: false, vertical: true).padding(.vertical, 6)
            HStack {
                Text("Archive and read changes stay in Daybreak.").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }.frame(width: 776).padding(24)
    }

    private func section(_ name: String, _ keys: [(String, String)]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(name).font(.headline).padding(.bottom, 2)
            ForEach(keys, id: \.0) { title, shortcut in
                HStack {
                    Text(title)
                    Spacer()
                    Key(shortcut)
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
