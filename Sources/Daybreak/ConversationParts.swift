import DaybreakCore
import SwiftUI

struct LetterCard: View {
    let m: Model
    let item: Item
    let post: Post
    let canReply: Bool
    let reply: () -> Void
    @State private var details = false
    private var name: String { post.mine ? "You" : post.author }
    private var addresses: String {
        guard let mail = post.mail else { return "" }
        return mail.from + " → " + (mail.to + mail.cc).joined(separator: ", ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                ContactAvatar(
                    name: post.mine ? m.photos.profile?.name ?? item.mailAccount ?? name : name,
                    email: post.mine ? item.mailAccount : post.mail?.from, size: 36
                )
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: "envelope.fill")
                        .font(.system(size: 9, weight: .medium)).foregroundStyle(.white)
                        .frame(width: 17, height: 17).background(.blue, in: .circle)
                        .overlay { Circle().stroke(Color.paper, lineWidth: 1.5) }
                        .offset(x: 3, y: 2).accessibilityLabel("Email")
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    Text(addresses).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                        .truncationMode(.middle).help(addresses).textSelection(.enabled)
                }.padding(.leading, 2)
                Spacer(minLength: 5)
                HStack(spacing: 2) {
                    Text(post.date, style: .time).font(.callout).foregroundStyle(.secondary).fixedSize()
                        .padding(.trailing, 4)
                    if canReply {
                        let draft = !item.text(for: .customer(postID: post.id)).trimmed.isEmpty
                        let first = name.split(separator: " ").first.map(String.init) ?? ""
                        let recipient = first.contains("@") || first.isEmpty ? name : first
                        let title = draft ? "Edit reply to \(recipient)" : "Reply to \(recipient)"
                        Button(action: reply) {
                            Image(systemName: draft ? "pencil" : "arrowshape.turn.up.left")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(draft ? Color.letterBlue : Color.secondary)
                                .frame(width: 26, height: 26)
                        }
                        .buttonStyle(Hover())
                        .help(title)
                        .accessibilityLabel(title)
                        .accessibilityValue(post.mail?.from ?? name)
                    }
                    if !item.sample {
                        Button {
                            details.toggle()
                        } label: {
                            Image(systemName: "ellipsis").foregroundStyle(.secondary).frame(width: 26, height: 26)
                        }.buttonStyle(Hover()).help("Email details and private tracking")
                            .accessibilityLabel("Email details and private tracking")
                    }
                }
            }
            Text(post.messageText).font(.system(size: 15)).lineSpacing(2).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
            if let mail = post.mail, !item.sample {
                if details || !mail.attachments.isEmpty {
                    MailDetails(m: m, mail: mail, post: post.id)
                }
                if mail.record == nil
                    && (details
                        || (item.posts.last?.id == post.id
                            && (item.mailSignals?.possibleRequest == true || item.mailSignals?.possibleAnswer == true)))
                {
                    PrivateTracking(m: m, item: item, post: post)
                }
            }
        }.padding(.vertical, 15).padding(.horizontal, 17)
            .background(Color.paper, in: .rect(cornerRadius: 16))
            .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(Color.edge, lineWidth: 0.65) }
            .shadow(color: .black.opacity(0.05), radius: 3, y: 1)
    }
}

struct TeamPicker: View {
    let m: Model
    let c: Conversation
    let audience: Audience
    let done: () -> Void
    @State private var selected = Set<String>()
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Conversation team", systemImage: "person.2").font(.headline)
            Text(
                "These teammates receive internal posts and copies of customer replies. Addresses already visible to the customer go on Cc. The rest go on Bcc."
            )
            .foregroundStyle(Color.dim).fixedSize(horizontal: false, vertical: true)
            if c.item.sample {
                Text("Sample messages stay on this Mac.").foregroundStyle(Color.dim)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(c.members.filter { !c.item.sample || c.teamRecipients.contains($0.email) }) { person in
                        HStack {
                            if !c.item.sample {
                                Toggle(
                                    "Include " + person.name,
                                    isOn: Binding(
                                        get: { selected.contains(person.email) },
                                        set: { value in
                                            if value {
                                                selected.insert(person.email)
                                            } else {
                                                selected.remove(person.email)
                                            }
                                        })
                                ).labelsHidden()
                            }
                            VStack(alignment: .leading) {
                                Text(person.name + (person.kind == .agent ? " · Agent" : "")).fontWeight(.medium)
                                Text(person.email).foregroundStyle(Color.dim).font(.caption)
                            }
                            Spacer()
                        }
                    }
                }
            }.frame(height: min(210, CGFloat(c.item.sample ? c.teamRecipients.count : c.members.count) * 49))
            if c.members.isEmpty {
                Text("In People, add a contact and select “On my team”.")
            }
            HStack {
                if !c.item.sample {
                    Button("People…") {
                        done()
                        m.navigate(Route(page: .people))
                    }
                }
                Spacer()
                Button("Done") {
                    if !c.item.sample { m.edit(c.item.id) { $0.teamTo = selected.sorted() } }
                    done()
                }.buttonStyle(.borderedProminent)
            }
        }.padding(18).frame(width: 330)
            .onAppear {
                let copies = c.copies(for: audience)
                let recipients = copies.map { $0.cc + $0.bcc } ?? c.teamRecipients
                selected = Set(recipients).intersection(c.members.map(\.email))
            }
    }
}

struct AudienceReview: View {
    let draft: MailDraft
    let sample: Bool
    let sending: Bool
    let action: () throws -> Void
    @State private var issue: String?
    @Environment(\.dismiss) private var dismiss
    private var team: Bool { draft.intent?.audience == .team }
    private func address(_ field: String, _ value: String) -> some View {
        GridRow(alignment: .firstTextBaseline) {
            Text(field).foregroundStyle(Color.dim).fixedSize()
            Text(value).fontWeight(field == "To" ? .medium : .regular)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(team ? "Review team email" : "Review customer email", systemImage: team ? "lock" : "envelope")
                .font(.title3.weight(.semibold))
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                        address("From", draft.from)
                        address("To", draft.to)
                        if !draft.cc.isEmpty { address("Cc", draft.cc) }
                        if !draft.bcc.isEmpty { address("Bcc", draft.bcc.joined(separator: ", ")) }
                    }
                    Divider()
                    Text(draft.subject).font(.headline)
                    Text(draft.text).lineSpacing(4)
                }.textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }.frame(height: 240)
            if !draft.bcc.isEmpty {
                Label("Bcc addresses are hidden from the customer.", systemImage: "eye.slash")
                    .font(.callout).foregroundStyle(Color.dim)
            }
            if let issue { Text(issue).foregroundStyle(Color.discussionInk) }
            Text(
                sample
                    ? "Sample only. No email will be sent."
                    : team
                        ? "This email goes only to the team members listed above."
                        : "Only the email shown above will be sent. Team chat stays private."
            )
            .foregroundStyle(Color.dim).font(.callout)
            HStack {
                Spacer()
                Button("Edit") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(sample ? "Simulate send" : "Send with Gmail") {
                    do { try action() } catch { issue = error.localizedDescription }
                }.buttonStyle(.borderedProminent).disabled(sending)
            }
        }.padding(23).frame(width: 520)
    }
}
