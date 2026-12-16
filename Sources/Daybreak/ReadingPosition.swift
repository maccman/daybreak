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
    }

    private var line: some View { Rectangle().frame(height: 1).opacity(0.35) }
}

/// Respect a reader who has scrolled back. The button sits just above the pinned composer.
struct ReadingPosition: ViewModifier {
    let reader: ScrollViewProxy
    let posts: [Post]
    let latestUnread: String?
    let startAtEnd: Bool
    var outgoingID: String?
    @State private var openingTarget: String?
    @State private var following = true
    @State private var additions = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Viewport: Equatable {
        let size: CGSize
        let atBottom: Bool
        let nearBottom: Bool

        init(_ geometry: ScrollGeometry) {
            size = geometry.containerSize
            // visibleRect includes the area behind the pinned composer.
            let gap = geometry.contentSize.height + geometry.contentInsets.bottom - geometry.visibleRect.maxY
            atBottom = gap <= 1
            nearBottom = gap < 54
        }
    }

    func body(content: Content) -> some View {
        content
            .onAppear {
                if outgoingID != nil {
                    reader.scrollTo("end", anchor: .bottom)
                } else if let latestUnread, posts.contains(where: { $0.id == latestUnread }) {
                    openingTarget = latestUnread
                    reader.scrollTo(latestUnread, anchor: .top)
                } else if startAtEnd {
                    reader.scrollTo("end", anchor: .bottom)
                }
            }
            .onScrollPhaseChange { _, phase in
                if phase == .interacting { openingTarget = nil }
            }
            .onChange(of: outgoingID) { _, id in
                openingTarget = nil
                if id != nil { reader.scrollTo("end", anchor: .bottom) }
            }
            .onScrollGeometryChange(for: Viewport.self, of: { Viewport($0) }) { old, new in
                if old.size != new.size {
                    // A summary loading above a short reply can push it behind the composer.
                    if let openingTarget, old.atBottom, !new.atBottom {
                        reader.scrollTo(openingTarget, anchor: .top)
                    } else if outgoingID != nil, old.nearBottom, !new.nearBottom {
                        reader.scrollTo("end", anchor: .bottom)
                    }
                }
                following = new.nearBottom
                if new.nearBottom { additions = 0 }
            }
            .onChange(of: posts.map(\.id)) { old, new in
                openingTarget = nil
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
    func unreadRange(for item: Item) -> UnreadRange? {
        guard ![.requests, .followUps].contains(route.page), openingUnread?.thread == item.id else { return nil }
        return openingUnread
    }
}
