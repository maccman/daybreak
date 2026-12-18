import AppKit
import RocketCore
import SwiftUI
import Testing

@testable import Rocket

@Test @MainActor func longConversationRowsKeepTheirHeightAtTheMinimumSidebarWidth() async {
    _ = NSApplication.shared
    await withInbox { model in
        let item = Item(
            id: "prints", source: .gmail, sender: "Maya Chen", title: "Prints for the show",
            posts: [Post("Maya Chen", "Ready on Friday.")], destination: .sample)
        var long = item
        long.sender = "Eleanor Montgomery-Sinclair"
        long.title = String(repeating: "Final proofs for the exhibition catalogue ", count: 4)
        long.posts = [Post(long.sender, String(repeating: "Can you check the cover before we print? ", count: 6))]
        long.pinned = true
        long.tags = ["Prints"]
        long.draft = "Checking now."

        @MainActor func height(_ mail: Item, width: CGFloat, layout: ConversationLayout, previews: Bool = true)
            -> CGFloat
        {
            let row = ConversationRow(
                avatarsOnly: false, m: model, item: mail, last: mail.posts.last, layout: layout,
                showPreviews: previews)
            return NSHostingView(rootView: row.environment(model.photos).frame(width: width - 20)).fittingSize.height
        }

        for layout in [ConversationLayout.sender, .subject] {
            let regular = height(item, width: 337, layout: layout)
            #expect(height(long, width: 310, layout: layout) == regular)
            #expect(height(long, width: 310, layout: layout, previews: false) < regular)
        }
        #expect(height(long, width: 310, layout: .compact) < height(item, width: 337, layout: .sender))
    }
}
