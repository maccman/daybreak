import DaybreakCore
import SwiftUI

/// Turning on automatic triage never retroactively shares the user's inbox.
struct ExistingMailTriage: View {
    let m: Model
    var compact = false
    @State private var checking = false
    @State private var candidates: [DecisionInput]?
    @State private var review: [DecisionInput]?
    @State private var problem: String?

    private var running: Bool { m.decisions.existingMail?.running == true }
    private var provider: String {
        let engine = m.db.preferences.triage
        return engine.decisionAPI?.displayName ?? engine.agent?.rawValue ?? "this Mac"
    }

    var body: some View {
        Group {
            if compact {
                Button(checking ? "Checking…" : "Triage Mail…") { checking = true }
                    .disabled(checking || running || !m.writable || m.db.activeMailboxes.isEmpty)
            } else {
                settingsRow
            }
        }
        .task(id: checking) {
            guard checking else { return }
            defer { checking = false }
            let inputs = await m.db.existingMail(contacts: [])
            guard !Task.isCancelled else { return }
            if inputs.isEmpty { m.notify("No existing mail needs triage.") } else { review = inputs }
        }
        .alert(
            "Triage existing Gmail?",
            isPresented: Binding(
                get: { review != nil }, set: { if !$0 { review = nil } }),
            presenting: review
        ) { inputs in
            if inputs.count > 25 {
                Button("Newest 25") { start(Array(inputs.prefix(25))) }
            }
            Button(inputs.count > 25 ? "Triage All \(inputs.count)" : "Triage \(inputs.count)") { start(inputs) }
            Button("Cancel", role: .cancel) {}
        } message: { inputs in
            if m.db.preferences.triage.runsOnMac {
                Text(
                    "\(m.db.preferences.triage.localModelName) will sort these conversations on this Mac, newest first. You can stop at any time. Your Gmail inbox stays unchanged."
                )
            } else {
                let sent = inputs.count(where: \.sent)
                let notice = sent == 0 ? "" : " This selection includes sent mail."
                Text(
                    "Daybreak will send subject and message excerpts to \(provider), newest first.\(notice) This uses your plan or API quota. You can stop at any time. Your Gmail inbox stays unchanged."
                )
            }
        }
    }

    private var settingsRow: some View {
        HStack(spacing: 12) {
            if let pass = m.decisions.existingMail, pass.running {
                ProgressView(value: Double(pass.total - pass.remaining), total: Double(pass.total))
                    .progressViewStyle(.circular).controlSize(.small)
                Text("AI triage · \(pass.remaining) of \(pass.total) left")
                Spacer()
                Button("Stop") { m.decisions.stopExistingMail() }
                    .help("Keep completed results and stop sorting existing mail")
            } else if m.db.activeMailboxes.isEmpty {
                Text("Resume Gmail sync to sort existing mail.").foregroundStyle(.secondary)
            } else if let candidates {
                VStack(alignment: .leading, spacing: 3) {
                    if let pass = m.decisions.existingMail {
                        Text("\(pass.sorted) sorted · \(pass.hidden) hidden")
                    }
                    if candidates.isEmpty {
                        Text("No existing mail needs triage.").foregroundStyle(.secondary)
                    } else {
                        Text(
                            candidates.count == 1
                                ? "1 existing conversation to sort"
                                : "\(candidates.count) existing conversations to sort"
                        )
                        .foregroundStyle(.secondary)
                    }
                    if let problem { Text(problem).foregroundStyle(.orange) }
                }
                Spacer()
                if !candidates.isEmpty {
                    Button("Triage Existing Mail…") { review = candidates }
                }
            } else {
                ProgressView().controlSize(.small)
                Text("Checking existing Gmail…").foregroundStyle(.secondary)
            }
        }
        .task(id: running ? nil : m.dbGeneration) {
            candidates = nil
            guard !running, !m.db.activeMailboxes.isEmpty else { return }
            let inputs = await m.db.existingMail(contacts: [])
            guard !Task.isCancelled else { return }
            candidates = inputs
        }
    }

    private func start(_ inputs: [DecisionInput]) {
        problem = nil
        do {
            try m.triageExistingMail(inputs)
        } catch {
            if compact { m.error = error.localizedDescription } else { problem = error.localizedDescription }
        }
    }
}
