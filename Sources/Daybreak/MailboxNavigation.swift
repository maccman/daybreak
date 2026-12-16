import DaybreakCore
import Foundation

extension Model {
    // People and Tracked Requests are global. Keep the mailbox selection when leaving either.
    private var selectedAccount: String? {
        if route.page.supportsAccountFilter { return route.filters.mailAccount }
        return backStack.last(where: { $0.page.supportsAccountFilter })?.filters.mailAccount
    }

    func chooseScope(_ scope: InboxScope) {
        var next = Route(scope: scope)
        if route.page == .inbox {
            // Keep the previous history entry independent of the new default.
            if route.scope == nil { route.scope = inboxScope }
            next.filters = route.filters
        } else {
            next.filters.mailAccount = selectedAccount
        }
        if !db.mailboxes.isEmpty { db.preferences.preferAll = scope == .all }
        showListKeepingReader(next)
    }

    func showMailboxPage(_ page: Page, query: String = "") {
        var next = Route(page: page, query: query)
        if page.supportsAccountFilter { next.filters.mailAccount = selectedAccount }
        switch page {
        case .inbox:
            guard route.page != .inbox else { return }
            if let inbox = backStack.last(where: { $0.page == .inbox }) {
                next.scope = inbox.scope
                if inbox.filters.mailAccount == next.filters.mailAccount {
                    next.filters = inbox.filters
                    next.expandedPriority = inbox.expandedPriority
                }
            }
            navigate(next)
        case .archive:
            showListKeepingReader(next)
        default:
            navigate(next)
        }
    }

    private func showListKeepingReader(_ next: Route) {
        let current = route.thread
        navigate(next)
        // Archive and Escape pop the reader. Leave its new list directly underneath it.
        if let current, rows.contains(where: { $0.id == current }) {
            var reader = next
            reader.thread = current
            navigate(reader)
        }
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
