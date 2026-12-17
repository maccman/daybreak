import AppKit
import DaybreakCore
import SwiftUI

struct AgentSettings: View {
    @Bindable var m: Model

    var body: some View {
        Form {
            MCPSettings(m: m)

            Section {
                Picker("Writing assistant", selection: $m.db.preferences.agent) {
                    ForEach(Source.agents) { src in Text(src.rawValue).tag(src) }
                }
                ForEach(Source.agents) { source in
                    AgentExecutable(
                        source: source,
                        path: Binding(
                            get: { m.db.preferences.paths[source.rawValue] ?? "" },
                            set: {
                                if m.db.preferences.triage.agent == source { m.decisions.reset() }
                                m.db.preferences.setPath($0, for: source)
                            }
                        ))
                }
            } header: {
                Text("Command-line tools")
            } footer: {
                Text("Install and sign in from Terminal. Changing the triage tool’s path turns off its sources.")
            }

            Section {
                VStack(alignment: .leading, spacing: 7) {
                    Text("Writing preferences")
                    TextField(
                        "Writing preferences", text: $m.db.preferences.voice,
                        prompt: Text("Keep replies brief and skip the sign-off"), axis: .vertical
                    )
                    .labelsHidden().lineLimit(2...5).textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.leading)
                }.padding(.vertical, 3)
                Toggle("Match my writing style", isOn: $m.db.preferences.learnVoice)
                    .help("Use up to three recent replies to the same person as examples.")
                Toggle("Draft priority replies automatically", isOn: $m.db.preferences.autoDraft)
            } header: {
                Text("Drafting")
            } footer: {
                Text(
                    "Your assistant receives conversation context and writing preferences and may use a cloud service. Style matching adds recent replies to the same person. Automatic drafting covers up to three priority threads per service per sync. For Gmail, only tracked requests and your rules can trigger drafts. Daybreak never sends them automatically."
                )
            }
        }
    }
}

private struct AgentExecutable: View {
    let source: Source
    @Binding var path: String
    @State private var expanded = false

    var body: some View {
        let detected = Agent.executable(source, path: path)
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    TextField("Executable path", text: $path, prompt: Text(Agent.executable(source) ?? "Absolute path"))
                        .textFieldStyle(.roundedBorder).labelsHidden().font(.system(.callout, design: .monospaced))
                    Button("Choose…") { choose() }
                }
                HStack {
                    Link("Setup Guide", destination: URL(string: source.setup)!)
                    Spacer()
                    if !path.isEmpty {
                        Button("Use Automatic Detection") { path = "" }
                    }
                }
            }.padding(.vertical, 5)
        } label: {
            HStack(spacing: 10) {
                Mark(source: source, size: 18)
                Text(source.rawValue)
                Spacer()
                if detected != nil {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    Text("Detected").foregroundStyle(.secondary)
                } else {
                    Text(path.isEmpty ? "Not found" : "Check path").foregroundStyle(.secondary)
                }
            }.help(detected ?? "Check installation or specify an executable path")
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "Choose the \(source.rawValue) executable."
        if panel.runModal() == .OK, let url = panel.url { path = url.path }
    }
}
