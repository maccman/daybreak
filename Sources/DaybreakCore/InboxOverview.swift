import Foundation

/// The sidebar and Follow-ups share one traversal and the same visibility rules.
package struct InboxOverview {
    package private(set) var unread = 0
    package private(set) var priorityUnread = 0
    package private(set) var awaitingMe = 0
    package private(set) var newslettersUnread = 0
    package private(set) var updatesUnread = 0
    package private(set) var promotionsUnread = 0
    package private(set) var followUps: [FollowUp] = []

    package init(inbox: Inbox, index: ConversationIndex, now: Date = .now) {
        let focus = InboxFocus(inbox)
        for item in inbox.items where inbox.isVisible(item, index: index) {
            if item.historyOnly == true { continue }
            if item.unread {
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
            let entries = item.followUps
            awaitingMe += entries.count { $0.section == .yourTurn }
            followUps.append(contentsOf: entries)
        }
        followUps.sort {
            if $0.date == $1.date { return $0.id < $1.id }
            return $0.date > $1.date
        }
    }
}
