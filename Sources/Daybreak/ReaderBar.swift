import DaybreakCore
import SwiftUI

struct ReaderBar: View {
    let m: Model
    let conversation: Conversation
    var earlier = 0
    @Binding var showingEarlier: Bool
    @State private var job: SummaryQueue.Job?
    @State private var expanded = true

    private struct Request: Equatable {
        let input: SummaryInput
        let automatic: Bool
    }

    private var request: Request? {
        guard m.summaries.available(), let input = SummaryInput(conversation) else { return nil }
        let automatic = m.automaticSummaries && input.automatic
        // Keep the existing manual control for long email threads, including when automatic summaries are off.
        guard automatic || (conversation.item.usesTimeline && conversation.posts.count >= ReaderHistory.threshold)
        else { return nil }
        return Request(input: input, automatic: automatic)
    }

    var body: some View {
        let request = request
        let state = job?.input == request?.input ? job?.state : nil
        if let tags = conversation.item.tags, !tags.isEmpty {
            HStack {
                Menu {
                    ForEach(tags, id: \.self) { tag in
                        Button("Remove “\(tag)”") {
                            let remaining = tags.filter { $0 != tag }
                            m.change(
                                conversation.item, \.tags, to: remaining.isEmpty ? nil : remaining,
                                notice: "Tag removed")
                        }
                    }
                } label: {
                    Label(tags.joined(separator: " · "), systemImage: "tag")
                        .lineLimit(1).truncationMode(.tail)
                }
                .fixedSize(horizontal: false, vertical: true)
                .menuStyle(.borderlessButton).font(.callout)
                Spacer()
            }.frame(maxWidth: 750).padding(.horizontal, 32).padding(.vertical, 4)
                .frame(maxWidth: .infinity).background(Color.paper)
        }
        if earlier > 0 || request != nil {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 12) {
                    if earlier > 0 {
                        Button {
                            showingEarlier.toggle()
                        } label: {
                            let count = earlier == 1 ? "1 earlier message" : "\(earlier) earlier messages"
                            Label(
                                showingEarlier ? "Hide earlier messages" : count,
                                systemImage: showingEarlier ? "chevron.up" : "chevron.down")
                        }
                        Spacer()
                    }
                    if let request { controls(request.input, state: state) }
                }.buttonStyle(.plain).font(.callout.weight(.medium)).foregroundStyle(.secondary)
                    .frame(height: 30)
                if expanded, case .ready(let summary) = state {
                    Text(verbatim: summary)
                        .lineLimit(4).lineSpacing(2).padding(.bottom, 9)
                        .accessibilityLabel("On-device summary. " + summary)
                        .contextMenu {
                            Button("Copy Summary") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(summary, forType: .string)
                            }
                        }
                }
            }
            .frame(maxWidth: 750, alignment: .leading).padding(.horizontal, 32).frame(maxWidth: .infinity)
            .background(Color.paper)
            .onChange(of: request, initial: true) { old, new in
                if old?.automatic == false, let job { m.summaries.cancel(job) }
                expanded = true
                job = new.flatMap { $0.automatic ? m.summaries.request($0.input) : nil }
            }
            .onDisappear {
                if request?.automatic == false, let job { m.summaries.cancel(job) }
            }
        }
    }

    private var summaryTitle: String {
        guard conversation.item.source == .gmail else { return "Summary" }
        return conversation.directWorkNoteIDs.isEmpty ? "External email summary" : "Email summary"
    }

    @ViewBuilder
    private func controls(_ input: SummaryInput, state: SummaryQueue.Job.State?) -> some View {
        switch state {
        case .waiting:
            ProgressView().controlSize(.mini)
            Button("Cancel summary") {
                if let job { m.summaries.cancel(job) }
            }
        case .ready:
            Button {
                expanded.toggle()
            } label: {
                HStack(spacing: 5) {
                    Label(summaryTitle, systemImage: "sparkles")
                    Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption)
                }
            }
            .accessibilityHint(expanded ? "Hide summary" : "Show summary")
            .help("Summarized on this Mac with Apple Intelligence. Check details against the originals.")
        default:
            let failed = state == .failed
            if failed { Text("Couldn’t summarize these messages.").font(.caption) }
            Button {
                expanded = true
                job = m.summaries.request(input, retry: true)
            } label: {
                Label(failed ? "Retry" : "Summarize", systemImage: "sparkles")
            }
        }
    }
}
