import DaybreakCore
import SwiftUI

/// These controls only edit the local item. They cannot create an outgoing email.
struct PrivateTracking: View {
    let m: Model
    let item: Item
    let post: Post
    @State private var ask = Ask(owner: "", title: "")
    @State private var presenting = false
    @State private var problem: String?
    private var owners: [String] { item.localOwners(for: post) }
    private var latest: Bool { post.id == item.posts.last?.id }
    private var likelyRequest: Bool { latest && item.mailSignals?.possibleRequest == true && !post.mine }
    private var likelyResponse: Bool {
        latest && item.mailSignals?.possibleAnswer == true
            && item.requests.contains {
                $0.open && $0.outgoing && ($0.response?.id == post.id || $0.candidates.contains(post))
            }
    }
    var body: some View {
        HStack(spacing: 12) {
            if likelyResponse {
                Label("Possible answer", systemImage: "arrowshape.turn.up.left")
                    .help("Automatic triage suggests checking this answer against the open requests above.")
            }
            if !owners.isEmpty {
                if likelyRequest {
                    Label("Possible request", systemImage: "sparkles")
                        .help("Automatic triage flagged this message for your review.")
                }
                Button {
                    ask = Ask(owner: owners.first ?? "", title: String(item.title.prefix(120)))
                    problem = nil
                    presenting = true
                } label: {
                    Label("Track privately…", systemImage: "lock")
                }
                .popover(isPresented: $presenting) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Track on this Mac").font(.headline)
                        Text(
                            post.mine
                                ? "See who you’re waiting for in Go → Tracked Requests. No email will be sent."
                                : "Find this in Go → Tracked Requests. Only you can see it.")
                        AskField(ask: $ask, addresses: owners) { presenting = false }
                        if let problem { Text(problem).foregroundStyle(Color.sun) }
                        HStack {
                            Spacer()
                            Button("Cancel") { presenting = false }.keyboardShortcut(.cancelAction)
                            Button("Track") {
                                m.edit(item.id) { current in
                                    do {
                                        ask.title = ask.title.trimmed
                                        try current.track(ask, postID: post.id)
                                        presenting = false
                                    } catch { problem = error.localizedDescription }
                                }
                            }.buttonStyle(.borderedProminent).disabled(ask.title.trimmed.isEmpty)
                        }
                    }.padding(18).frame(width: 580)
                }
            }
        }.font(.callout).foregroundStyle(Color.dim)
    }
}
