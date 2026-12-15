import Foundation

/// The sidebar and Follow-ups share one traversal and the same visibility rules.
package struct InboxOverview {
    package private(set) var unread = 0
    package private(set) var yourTurn = 0
    package private(set) var followUps: [FollowUp] = []

    package init(inbox: Inbox, index: ConversationIndex) {
        for item in inbox.items where inbox.isVisible(item, index: index) {
            if item.inInbox && item.unread { unread += 1 }
            for entry in item.followUps {
                if entry.section == .yourTurn { yourTurn += 1 }
                followUps.append(entry)
            }
        }
        followUps.sort { $0.date > $1.date }
    }
}
