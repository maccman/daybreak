import DaybreakCore
import SwiftUI

extension Mailbox {
    var importDescription: String {
        if loadingOlder { return "Loading earlier mail · \(remaining) left" }
        if !preparing { return "Updating Gmail · \(remaining) left" }
        if remaining > 0 {
            if let processed {
                return "Importing Gmail · \(processed.formatted()) of \((processed + remaining).formatted())"
            }
            return "Importing Gmail · \(remaining.formatted()) left"
        }
        return cursor.isEmpty ? "Finding recent conversations…" : "Checking Inbox and Sent…"
    }
}

/// The inbox stays usable while the first import continues in the background.
struct GmailWelcome: View {
    let m: Model
    let mailbox: Mailbox

    var body: some View {
        HStack(spacing: 12) {
            if mailbox.preparing, let processed = mailbox.processed, mailbox.remaining > 0 {
                ProgressView(value: Double(processed), total: Double(processed + mailbox.remaining))
                    .progressViewStyle(.circular).controlSize(.small).frame(width: 24)
            } else if mailbox.preparing && m.syncing.contains(.gmail) {
                ProgressView().controlSize(.small).frame(width: 24)
            } else {
                Image(systemName: "tray.full").font(.title2).foregroundStyle(.secondary).frame(width: 24)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(mailbox.preparing ? mailbox.importDescription : "Your priority inbox")
                    .fontWeight(.medium).monospacedDigit()
                Text(
                    mailbox.preparing
                        ? (m.db.preferences.refreshMinutes == 0
                            ? "Automatic sync is off. Continue to import the next batch."
                            : "You can use your inbox while the last 30 days download in the background.")
                        : "Recent conversations, requests and alerts. Choose All for the full inbox."
                )
                .font(.callout).foregroundStyle(.secondary).lineLimit(3)
            }
            Spacer(minLength: 0)
            if mailbox.preparing && m.db.preferences.refreshMinutes == 0 {
                Button("Continue Import") { m.refresh(manual: true, only: .gmail) }
                    .disabled(m.syncing.contains(.gmail))
            } else if m.db.preferences.triage != .local && m.db.preferences.triageSources?.contains(.gmail) == true {
                if !mailbox.preparing && m.decisions.existingMail?.running != true {
                    ExistingMailTriage(m: m, compact: true)
                }
            } else {
                Button("Set Up AI Triage…") { m.showSettings(.triage) }
            }
            Button("Dismiss", systemImage: "xmark.circle.fill") { m.db.mailbox?.welcomeDismissed = true }
                .buttonStyle(.plain).labelStyle(.iconOnly).foregroundStyle(.tertiary).help("Dismiss introduction")
        }
        .padding(.horizontal, 22).padding(.vertical, 13)
        .overlay(alignment: .bottom) { Divider() }
    }
}

struct MailHistoryBar: View {
    let m: Model
    let mailbox: Mailbox
    @State private var review: DateInterval?

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "clock.arrow.circlepath").foregroundStyle(.secondary)
            if m.paused(.gmail) || m.issues[.gmail] != nil {
                Text(m.syncStatus(.gmail)).lineLimit(1)
                Spacer()
                Button("Connections") { m.showSettings(.connections) }
            } else if mailbox.importing {
                Text(mailbox.importDescription).monospacedDigit()
                Spacer()
                if m.db.preferences.refreshMinutes == 0 {
                    Button("Continue Import") { m.refresh(manual: true, only: .gmail) }
                        .disabled(m.syncing.contains(.gmail))
                } else {
                    ProgressView().controlSize(.small)
                }
            } else {
                Text("Gmail since \(mailbox.earliest.formatted(date: .abbreviated, time: .omitted))")
                Spacer()
                Button("Load Earlier Mail…") { review = mailbox.earlierWindow }
                    .disabled(!m.writable || m.syncing.contains(.gmail))
            }
        }
        .font(.callout).foregroundStyle(.secondary)
        .padding(.horizontal, 20).frame(height: 40).background(.bar)
        .alert(
            "Load the previous 30 days?",
            isPresented: Binding(
                get: { review != nil }, set: { if !$0 { review = nil } }),
            presenting: review
        ) { window in
            Button("Load Earlier Mail") { m.loadEarlierMail(window) }
            Button("Cancel", role: .cancel) {}
        } message: { window in
            Text(
                "Daybreak will search Inbox and Sent from \(window.start.formatted(date: .abbreviated, time: .omitted)) to \(window.end.formatted(date: .abbreviated, time: .omitted)). Older conversations stay in local search. Your search terms stay on this Mac."
            )
        }
    }
}
