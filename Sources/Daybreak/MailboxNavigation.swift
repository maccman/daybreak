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
        let current = route.thread
        var next = destination.route
        next.filters.mailAccount = route.filters.mailAccount
        if let scope = next.scope, !db.mailboxes.isEmpty { db.preferences.preferAll = scope == .all }
        navigate(next)
        if let current, rows.contains(where: { $0.id == current }) { route.thread = current }
    }

    func showMailboxPage(_ page: Page, query: String = "") {
        var next = Route(page: page, query: query)
        next.filters.mailAccount = route.filters.mailAccount
        navigate(next)
    }

    func filterMailbox(_ account: String?) {
        route.filters.mailAccount = account
        route.filters.source = nil
        guard let account else { return }
        route.filters.reportsOnly = false
        if item?.mailAccount != account { route.thread = nil }
        if newMessage?.from != account { leaveNewMessage() }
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
            navigate(Route(page: .search, query: item.title))
        } else {
            navigate(page)
        }
        open(item.id)
    }
}
