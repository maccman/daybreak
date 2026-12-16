import DaybreakCore
import Foundation

/// The inbox and chronological stream share the same conversations and read state.
enum MailboxTab: String, CaseIterable {
    case inbox = "Inbox"
    case stream = "Stream"
    case archive = "Archive"

    var symbol: String {
        switch self {
        case .inbox: "tray"
        case .stream: "waveform"
        case .archive: "archivebox"
        }
    }

    var route: Route {
        switch self {
        case .inbox: Route(scope: .priority)
        case .stream: Route(scope: .all)
        case .archive: Route(page: .archive)
        }
    }
}

extension Model {
    var tab: MailboxTab? {
        switch route.page {
        case .inbox: inboxScope == .priority ? .inbox : .stream
        case .archive: .archive
        default: nil
        }
    }

    func switchTab(_ destination: MailboxTab) {
        let next = destination.route
        if let scope = next.scope, !db.mailboxes.isEmpty { db.preferences.preferAll = scope == .all }
        navigate(next)
    }

    func visibleItem(_ id: String) -> Item? {
        guard let item = lookup(id), !item.sample || db.preferences.showSample,
            conversations.parent[id] == nil
        else { return nil }
        return item
    }

    func openFromLookup(_ item: Item) {
        let page: Route
        switch item.bucket {
        case .closed: page = Route(page: .archive)
        case .later: page = Route(page: .later)
        case .hidden: page = Route(page: .hidden)
        default:
            page =
                InboxFocus(db).includes(item, at: clock)
                ? Route(scope: .priority, expandedPriority: true) : Route(scope: .all)
        }
        if item.historyOnly == true {
            startSearch()
            route.query = item.title
        } else {
            navigate(page)
        }
        open(item.id)
    }
}
