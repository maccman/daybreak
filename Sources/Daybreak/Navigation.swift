import DaybreakCore
import Foundation

enum Page: String, Hashable {
    case inbox = "Inbox"
    case workspace = "Drafts & saved"
    case people = "People"
    case later = "Later"
    case hidden = "Hidden"
    case seeing = "Following"
    case followUps = "Follow-ups"
    case newsletters = "Newsletters"
    case updates = "Updates"
    case requests = "Tracked Requests"
    case archive = "Archive"
    case search = "Search"
    var isMailSection: Bool { self == .newsletters || self == .updates }

    var bucket: Bucket? {
        switch self {
        case .later: .later
        case .hidden: .hidden
        case .seeing: .seeing
        case .archive: .closed
        default: nil
        }
    }
}
enum SettingsSection: Hashable { case general, connections, agents, triage, skills }

enum InboxScope: String, Hashable {
    case priority = "Priority"
    case all = "All"
}

struct Route: Equatable {
    var page: Page = .inbox
    var scope: InboxScope?
    var expandedPriority = false
    var history = false
    var thread: String?
    var query = ""
    var filters = InboxFilters()
}

extension InboxFilters {
    var labels: [String] {
        [
            reportsOnly ? "Agent reports" : nil, unreadOnly ? "Unread" : nil, source?.rawValue, mailAccount,
            category?.rawValue,
        ]
        .compactMap { $0 }
    }
}

struct Reversal {
    var item: Item
    var route: Route
    var rule: UUID?
    var readFlagOnly = false
    var pinOnly = false
}

/// The selected thread and keyboard focus do not change the list behind a conversation.
struct ListRequest: Equatable {
    let page: Page
    let scope: InboxScope
    let now: Date
    let history: Bool
    let filters: InboxFilters
    let newest: Bool

    init(_ route: Route, newest: Bool, scope: InboxScope, now: Date) {
        page = route.page
        self.scope = scope
        self.now = scope == .all ? .distantPast : now
        history = route.history
        filters = route.filters
        self.newest = newest || route.page != .inbox || scope == .all
    }

    func includes(_ item: Item, focus: InboxFocus) -> Bool {
        if item.historyOnly == true && page != .search && page != .workspace { return false }
        return switch page {
        case .inbox: scope == .priority ? focus.includes(item, at: now) : item.inInbox
        case .workspace: item.hasConversationDraft || item.saved || !item.draft.isEmpty || item.document != nil
        case .followUps: item.awaitingMe
        case .newsletters: item.mailKind == .newsletter
        case .updates: item.mailKind == .update
        case .requests: item.trackedEntries.contains { ($0.section == .history) == history }
        case .people: false
        default: true
        }
    }
}

extension Model {
    var inboxScope: InboxScope {
        guard route.page == .inbox else { return .all }
        if let scope = route.scope { return scope }
        guard !db.mailboxes.isEmpty else { return .all }
        return db.preferences.preferAll ? .all : .priority
    }

    func chooseScope(_ scope: InboxScope) {
        route.scope = scope
        route.expandedPriority = false
        selection = nil
        if !db.mailboxes.isEmpty { db.preferences.preferAll = scope == .all }
    }

    func closeSearch() {
        guard route.page == .search else { return }
        while backStack.last?.page == .search { backStack.removeLast() }
        leaveNewMessage()
        back()
    }

    func startSearch() {
        navigate(Route(page: .search))
        focusSearch += 1
    }
    // The main window can still be showing a sample when Settings hides or resets it.
    func clearSampleNavigation() {
        if pendingSend?.sample == true { cancelPendingSend() }
        let ids = Set(db.items.lazy.filter(\.sample).map(\.id))
        if let thread = route.thread, ids.contains(thread) { route.thread = nil }
        if let selection, ids.contains(selection) { self.selection = nil }
        backStack.removeAll { $0.thread.map(ids.contains) == true }
        forwardStack.removeAll { $0.thread.map(ids.contains) == true }
        if backStack.last == route { backStack.removeLast() }
        if reversal?.item.sample == true {
            reversal = nil
            message = nil
        }
    }

    func navigate(_ next: Route) {
        leaveNewMessage()
        quickLookup = nil
        guard route != next else { return }
        backStack.append(route)
        if backStack.count > 60 { backStack.removeFirst() }
        forwardStack = []
        route = next
        selection = nil
    }
    func back() {
        if newMessage != nil || firstMessage != nil {
            leaveNewMessage()
            return
        }
        if let last = backStack.popLast() {
            forwardStack.append(route)
            selection = route.thread
            route = last
            if let selection, !rows.contains(where: { $0.id == selection }) { self.selection = nil }
        } else {
            route = Route()
            selection = nil
        }
    }
    func forward() {
        leaveNewMessage()
        if let next = forwardStack.popLast() {
            backStack.append(route)
            route = next
            selection = nil
        }
    }
    func open(_ id: String) {
        guard let root = lookup(id) else { return }
        leaveNewMessage()
        recentIDs.removeAll { $0 == id }
        recentIDs.insert(id, at: 0)
        recentIDs = Array(recentIDs.prefix(8))
        let timeline =
            root.usesTimeline
            ? Conversation(item: root, linked: conversations.discussions[id] ?? [], team: db.team).posts : root.posts
        readBoundary = root.firstUnread(in: timeline).map { (id, $0) }
        edit(id) {
            $0.unread = false
            $0.lastReadPostID = timeline.last?.id
        }
        if route.thread != nil {
            route.thread = id
        } else {
            var next = route
            next.thread = id
            navigate(next)
        }
    }
    func step(_ delta: Int) {
        var list = rows
        guard !list.isEmpty else { return }
        let index = list.firstIndex { $0.id == (route.thread ?? selection) } ?? (delta > 0 ? -1 : list.count)
        if index + delta >= list.count, delta > 0, priorityRemainder > 0 {
            route.expandedPriority = true
            list = rows
        }
        let id = list[min(max(index + delta, 0), list.count - 1)].id
        if route.thread != nil { open(id) } else { selection = id }
    }
    func toggleRead(_ item: Item) {
        guard let current = lookup(item.id), current.revision == item.revision else { return }
        let undo = Reversal(item: current, route: route, readFlagOnly: true)
        edit(current.id) { $0.unread.toggle() }
        if selection == current.id && route.filters.unreadOnly && current.unread { selection = nil }
        notify(current.unread ? "Marked as read" : "Marked as unread", undo: undo)
    }

    func togglePin(_ item: Item) {
        guard let current = visibleItem(item.id), current.inInbox else { return }
        let undo = Reversal(item: current, route: route, pinOnly: true)
        edit(current.id) { $0.pinned = current.pinned == true ? nil : true }
        notify(current.pinned == true ? "Unpinned" : "Pinned to Inbox", undo: undo)
    }

    func dismissFollowUp(_ item: Item) {
        guard let current = lookup(item.id), current.awaitingMe, current.revision == item.revision else { return }
        let undo = Reversal(item: current, route: route)
        edit(item.id) { $0.ignoredSuggestion = item.revision }
        if route.thread == item.id { back() }
        if selection == item.id { selection = nil }
        notify("Removed from Follow-ups", undo: undo)
    }

    func move(_ item: Item, to bucket: Bucket, until: Date? = nil, rule: Rule? = nil) {
        decisions.cancel(id: item.id)
        let undo = Reversal(item: item, route: route, rule: rule?.id)
        let list = rows
        let pos = list.firstIndex { $0.id == item.id } ?? 0
        if let rule { db.rules.append(rule) }
        edit(item.id) {
            $0.historyOnly = nil
            $0.bucket = bucket
            if bucket == .closed || bucket == .hidden { $0.pinned = nil }
            $0.wake = until
            if bucket != .needs && bucket != .seeing { $0.unread = false }
            if bucket == .needs { $0.priority = 3 }
            if bucket == .seeing { $0.priority = 1 }
            $0.reason = until.map { "Snoozed until " + $0.formatted() } ?? Triage.moved
        }
        if route.thread == item.id { back() }
        let remaining = rows
        selection = remaining.isEmpty ? nil : remaining[min(pos, remaining.count - 1)].id
        let inbox = bucket == .seeing && (item.bucket == .hidden || undo.route.page.isMailSection) && rule == nil
        let destination = inbox ? "Inbox" : bucket.label
        notify(until.map { "Snoozed until " + $0.formatted() } ?? "Moved to \(destination)", undo: undo)
    }
    func undo() {
        guard let previous = reversal else { return }
        guard lookup(previous.item.id)?.revision == previous.item.revision else {
            notify("This conversation changed. Review the latest message.")
            return
        }
        if let id = previous.rule { db.rules.removeAll { $0.id == id } }
        edit(previous.item.id) {
            if previous.pinOnly {
                $0.pinned = previous.item.pinned
                return
            }
            $0.unread = previous.item.unread
            // Background triage can reclassify the same revision after a read toggle.
            guard !previous.readFlagOnly else { return }
            $0.pinned = previous.item.pinned
            $0.ignoredSuggestion = previous.item.ignoredSuggestion
            $0.historyOnly = previous.item.historyOnly
            $0.priority = previous.item.priority
            $0.bucket = previous.item.bucket
            $0.reason = previous.item.reason
            $0.wake = previous.item.wake
        }
        route = previous.route
        selection = previous.item.id
        reversal = nil
        message = nil
    }
    func tomorrow() -> Date {
        let date = Calendar.current.date(byAdding: .day, value: 1, to: .now)!
        return Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: date)!
    }
}
