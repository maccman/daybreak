import DaybreakCore
import SwiftUI

struct UnreadDivider: View {
    var body: some View {
        HStack(spacing: 10) {
            line
            Text("New messages").font(.caption.weight(.medium)).fixedSize()
            line
        }
        .foregroundStyle(.tint)
        .padding(.top, 12)
        .id(ReadingPosition.boundary)
    }

    private var line: some View { Rectangle().frame(height: 1).opacity(0.35) }
}

/// Respect a reader who has scrolled back. The button sits just above the pinned composer.
struct ReadingPosition: ViewModifier {
    static let boundary = "daybreak-unread-boundary"
    let reader: ScrollViewProxy
    let posts: [Post]
    let firstUnread: String?
    let startAtEnd: Bool
    var outgoingID: String?
    @State private var following = true
    @State private var additions = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .onAppear {
                if outgoingID != nil {
                    reader.scrollTo("end", anchor: .bottom)
                } else if let firstUnread, posts.contains(where: { $0.id == firstUnread }) {
                    reader.scrollTo(Self.boundary, anchor: .top)
                } else if startAtEnd {
                    reader.scrollTo("end", anchor: .bottom)
                }
            }
            .onChange(of: outgoingID) { _, id in
                if id != nil { reader.scrollTo("end", anchor: .bottom) }
            }
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentSize.height - geometry.visibleRect.maxY < 54
            } action: { _, nearBottom in
                following = nearBottom
                if nearBottom { additions = 0 }
            }
            .onChange(of: posts.map(\.id)) { old, new in
                guard let last = posts.last, old.last != last.id, new.count > old.count else { return }
                if following || last.mine {
                    reader.scrollTo("end", anchor: .bottom)
                } else {
                    additions += new.count - old.count
                }
            }
            .overlay(alignment: .bottom) {
                if additions > 0 {
                    Button {
                        withAnimation(reduceMotion ? nil : .smooth(duration: 0.2)) {
                            reader.scrollTo("end", anchor: .bottom)
                        }
                    } label: {
                        Label(additions == 1 ? "1 new message" : "\(additions) new messages", systemImage: "arrow.down")
                    }
                    .buttonStyle(.glass).padding(.bottom, 10)
                }
            }
    }
}

extension Model {
    func boundary(for item: Item) -> String? {
        guard ![.requests, .followUps].contains(route.page), readBoundary?.thread == item.id else { return nil }
        return readBoundary?.post
    }
}
