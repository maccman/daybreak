import Foundation

package struct InboxOverview {
    package private(set) var unread = 0
    package private(set) var priorityUnread = 0
    package private(set) var newslettersUnread = 0
    package private(set) var updatesUnread = 0
    package private(set) var promotionsUnread = 0

    package init(inbox: Inbox, index: ConversationIndex, now: Date = .now) {
        let focus = InboxFocus(inbox)
        for item in inbox.items where item.unread && item.historyOnly != true && inbox.isVisible(item, index: index) {
            if item.inInbox {
                unread += 1
                if focus.includes(item, at: now) { priorityUnread += 1 }
            }
            switch item.mailKind {
            case .newsletter: newslettersUnread += 1
            case .update: updatesUnread += 1
            case .promotion: promotionsUnread += 1
            case .other, .outreach: break
            }
        }
    }
}
