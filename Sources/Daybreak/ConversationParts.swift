import DaybreakCore
import SwiftUI

struct EmailMessage: View {
    let m: Model
    let item: Item
    let post: Post
    let canReply: Bool
    let changedAudience: Bool
    let forward: RepeatedForward?
    let reply: () -> Void
    @State private var details = false
    @State private var expanded = false

    private var name: String {
        if post.mine { return "You" }
        return m.photos.name(post.mail?.from) ?? post.author
    }

    private func recipient(_ address: String) -> String {
        if address == item.mailAccount { return "you" }
        if let contact = m.photos.name(address) ?? m.db.team.first(where: { $0.email == address })?.name {
            return contact
        }
        if let sender = item.posts.first(where: { $0.mail?.from == address && !$0.mine && !$0.author.contains("@") }) {
            return sender.author
        }
        return address
    }

    private func recipients(_ mail: Envelope) -> String {
        let addresses = mail.to + mail.cc
        guard !addresses.isEmpty else { return "Recipients" }
        let names = addresses.prefix(2).map(recipient)
        let extra = addresses.count > 2 ? " +\(addresses.count - 2)" : ""
        return "to " + names.joined(separator: ", ") + extra
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ContactAvatar(
                name: post.mine ? m.photos.profile?.name ?? item.mailAccount ?? name : name,
                email: post.mine ? item.mailAccount : post.mail?.from, size: 32)
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 8) {
                    Text(name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                        .help(post.mail?.from ?? name).layoutPriority(1)
                    if let mail = post.mail { audience(mail) }
                    Spacer(minLength: 0)
                    Text(post.date, style: .time).font(.callout).foregroundStyle(.secondary).fixedSize()
                        .help(post.date.formatted(date: .long, time: .shortened))
                    if canReply { replyButton }
                }.frame(minHeight: 26)
                if let mail = post.mail, details {
                    MailAttachments(m: m, mail: mail, post: post.id, details: true)
                }
                if let forward {
                    if !expanded && !forward.introduction.isEmpty {
                        Text(MailTypography.styled(forward.introduction)).font(.system(size: 15))
                            .lineSpacing(3).textSelection(.enabled)
                    }
                    Button {
                        expanded.toggle()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "arrowshape.turn.up.right")
                            Text(expanded ? "Hide forwarded message" : "Forwarded an earlier message")
                            if !forward.repeatedParts.isEmpty {
                                Image(systemName: "paperclip")
                                Text("\(forward.repeatedParts.count)")
                            }
                            Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption2)
                        }.font(.callout).foregroundStyle(.secondary).contentShape(.rect)
                    }.buttonStyle(.plain).help("Show or hide the forwarded email and its attachments")
                }
                if forward == nil || expanded {
                    MessageBody(post: post).equatable().frame(maxWidth: .infinity, alignment: .leading)
                }
                if let mail = post.mail, !item.sample {
                    if !details && !mail.attachments.isEmpty {
                        MailAttachments(
                            m: m, mail: mail, post: post.id,
                            repeatedParts: expanded ? [] : forward?.repeatedParts ?? [])
                    }
                    if mail.record == nil
                        && (details
                            || (item.posts.last?.id == post.id
                                && (item.mailSignals?.possibleRequest == true
                                    || item.mailSignals?.possibleAnswer == true)))
                    {
                        PrivateTracking(m: m, item: item, post: post)
                    }
                }
            }
        }
    }

    private func audience(_ mail: Envelope) -> some View {
        let label = recipients(mail)
        return Button {
            details.toggle()
        } label: {
            HStack(spacing: 4) {
                if changedAudience { Image(systemName: "person.2") }
                Text(label).lineLimit(1).truncationMode(.tail)
                Image(systemName: details ? "chevron.up" : "chevron.down")
                    .font(.system(size: 9, weight: .medium))
            }
            .font(.callout.weight(changedAudience ? .medium : .regular))
            .foregroundStyle(changedAudience ? Color.letterBlue : Color.secondary)
            .frame(minHeight: 24).contentShape(.rect)
        }.buttonStyle(.plain)
            .help("Email details and private tracking\n" + (mail.to + mail.cc).joined(separator: ", "))
            .accessibilityLabel((changedAudience ? "Recipients changed, " : "") + label)
            .accessibilityValue(details ? "Expanded" : "Collapsed")
    }

    private var replyButton: some View {
        let draft = !item.text(for: .customer(postID: post.id)).trimmed.isEmpty
        let title = draft ? "Edit reply to \(name)" : "Reply to \(name)"
        return Button(action: reply) {
            Image(systemName: draft ? "pencil" : "arrowshape.turn.up.left")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(draft ? Color.letterBlue : Color.secondary)
                .frame(width: 26, height: 26)
        }
        .buttonStyle(Hover()).help(title).accessibilityLabel(title).accessibilityValue(post.mail?.from ?? name)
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
