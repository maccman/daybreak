import DaybreakCore
import Foundation

enum Page: String, Hashable {
    case inbox = "Inbox"
    case workspace = "Drafts & Documents"
    case people = "People"
    case later = "Later"
    case hidden = "Hidden"
    case seeing = "Following"
    case followUps = "Follow-ups"
    case newsletters = "Newsletters"
    case updates = "Updates"
    case promotions = "Promotions"
    case archive = "Archive"
    case search = "Search"
    var supportsAccountFilter: Bool { self != .people }
    var isMailSection: Bool { self == .newsletters || self == .updates || self == .promotions }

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

enum InboxScope: String, CaseIterable {
    case priority = "Priority"
    case all = "All"
}

struct Route: Equatable {
    var page: Page = .inbox
    var scope: InboxScope?
    var expandedPriority = false
    var expandedNotices = Set<String>()
    var history = false
    var followUpQuery = ""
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

/// The selected thread and keyboard focus do not change the list behind a conversation.
struct ListRequest: Equatable {
    let page: Page
    let scope: InboxScope
    let now: Date
    let filters: InboxFilters
    let newest: Bool

    init(_ route: Route, newest: Bool, scope: InboxScope, now: Date) {
        page = route.page
        self.scope = scope
        self.now = scope == .all ? .distantPast : now
        filters = route.filters
        self.newest = newest || route.page != .inbox || scope == .all
    }

    func includes(_ item: Item) -> Bool {
        if item.historyOnly == true && page != .search && page != .workspace { return false }
        return switch page {
        case .inbox: item.inInbox  // Inbox.filtered applies Priority membership and ranking together.
        case .workspace: item.hasConversationDraft || !item.draft.isEmpty || item.document != nil
        case .newsletters: item.mailKind == .newsletter
        case .updates: item.mailKind == .update
        case .promotions: item.mailKind == .promotion
        case .people, .followUps: false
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

    func closeSearch() {
        guard route.page == .search else { return }
        while backStack.last?.page == .search { backStack.removeLast() }
        leaveNewMessage()
        back()
    }

    func startSearch() {
        showMailboxPage(.search)
        focusSearch += 1
    }
    // The main window can still be showing a sample when Settings hides or resets it.
    func clearSampleNavigation() {
        if pendingSend?.sample == true { cancelPendingSend() }
        if customSnooze?.sample == true { customSnooze = nil }
        let ids = Set(db.items.lazy.filter(\.sample).map(\.id))
        if let thread = route.thread, ids.contains(thread) { route.thread = nil }
        if let selection, ids.contains(selection) { self.selection = nil }
        backStack.removeAll { $0.thread.map(ids.contains) == true }
        forwardStack.removeAll { $0.thread.map(ids.contains) == true }
        if backStack.last == route { backStack.removeLast() }
        forgetUndo { $0.sample || $0.route.thread.map(ids.contains) == true }
    }

    // An implicit inbox scope follows the current preference. History should keep the view we left.
    private var historyRoute: Route {
        var entry = route
        if entry.page == .inbox { entry.scope = inboxScope }
        return entry
    }

    func navigate(_ next: Route) {
        leaveNewMessage()
        quickLookup = nil
        guard route != next else { return }
        backStack.append(historyRoute)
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
            forwardStack.append(historyRoute)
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
            backStack.append(historyRoute)
            route = next
            selection = nil
        }
    }
    func open(_ id: String, match: MessageMatch.ID? = nil) {
        gmailSearch?.cancelOpening()
        guard let root = lookup(id) else {
            gmailSearch?.open(id, in: self)
            return
        }
        leaveNewMessage()
        if let group = priorityNotices.first(where: { $0.value.contains { $0.id == id } }) {
            route.expandedNotices.insert(group.key)
        }
        if route.thread == id, let match {
            selectedMatch = match
            return
        }
        recentIDs.removeAll { $0 == id }
        recentIDs.insert(id, at: 0)
        recentIDs = Array(recentIDs.prefix(8))
        let timeline =
            root.usesTimeline
            ? Conversation(item: root, linked: conversations.discussions[id] ?? [], team: db.team).posts : root.posts
        openingUnread = UnreadRange(item: root, posts: timeline)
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
        selectedMatch = match ?? matches(in: root).first?.id
    }
    func step(_ delta: Int) {
        var list = rows
        guard !list.isEmpty else { return }
        let current = gmailSearch?.openingID ?? route.thread ?? selection
        let index = list.firstIndex { $0.id == current } ?? (delta > 0 ? -1 : list.count)
        gmailSearch?.cancelOpening()
        if index + delta >= list.count, delta > 0, priorityRemainder > 0 {
            route.expandedPriority = true
            list = rows
        }
        let id = list[min(max(index + delta, 0), list.count - 1)].id
        if route.thread != nil { open(id) } else { selection = id }
    }
    func toggleRead(_ item: Item) {
        guard let current = lookup(item.id), current.revision == item.revision else { return }
        change(current, \.unread, to: !current.unread, notice: current.unread ? "Marked as read" : "Marked as unread")
        if selection == current.id && route.filters.unreadOnly && current.unread { selection = nil }
    }

    func correctPriority(_ item: Item, to priority: Bool) {
        guard let current = visibleItem(item.id), current.revision == item.revision else { return }
        let history = db.priorityCorrections
        let id = current.id
        let revision = current.revision
        let previous = current.priorityOverride
        let undo = Reversal(route: route, selection: selection, priorityID: id) { model in
            model.db.priorityCorrections = history
            // A linked team reply clears the override without changing the parent Gmail ID.
            guard let latest = model.visibleItem(id), latest.revision == revision, latest.priorityOverride == priority
            else {
                model.notify("Feedback undone. New mail kept in place.")
                return false
            }
            model.edit(id) { $0.priorityOverride = previous }
            return true
        }
        let advance = !priority && inboxScope == .priority && (route.thread ?? selection) == current.id
        let position = advance ? rows.firstIndex { $0.id == current.id } : nil
        guard db.correctPriority(current, to: priority, at: clock) else { return }
        if advance {
            if route.thread == current.id { back() }
            if let position, route.thread == nil {
                let remaining = rows
                selection = remaining.isEmpty ? nil : remaining[min(position, remaining.count - 1)].id
            }
        }
        notify(priority ? "Marked as Priority" : "Removed from Priority", undo: undo)
    }

    func togglePin(_ item: Item) {
        guard let current = visibleItem(item.id), current.inInbox else { return }
        change(
            current, \.pinned, to: current.pinned == true ? nil : true,
            notice: current.pinned == true ? "Unpinned" : "Pinned to Priority")
    }

    func setFollowUp(_ item: Item, to section: FollowUp.Section?) {
        guard let current = lookup(item.id), current.revision == item.revision, current.canSetFollowUp,
            section != .history, section != current.conversationFollowUp
        else { return }
        let undo = undoableEdit(current, fields: \.manualFollowUp, \.ignoredSuggestion) {
            $0.manualFollowUp = section
            $0.ignoredSuggestion = section == nil ? current.revision : nil
        }
        if section == nil, route.page == .followUps {
            if route.thread == item.id { back() }
            if selection == item.id { selection = nil }
        }
        notify(section.map { "Follow-ups · " + $0.rawValue } ?? "Removed from Follow-ups", undo: undo)
    }

    func dismissFollowUp(_ item: Item) {
        setFollowUp(item, to: nil)
    }

    func snooze(_ item: Item, until date: Date?, advance: Bool = false) {
        guard let date, date > .now else {
            notify("Choose a future time to snooze.")
            return
        }
        // The picker can stay open across a refresh or the end of a previous snooze.
        guard let current = visibleItem(item.id), current.revision == item.revision, current.wake == item.wake else {
            notify("This conversation changed. Review it before snoozing.")
            return
        }
        move(current, to: .later, until: date, advance: advance && current.bucket != .later)
    }

    func move(_ item: Item, to bucket: Bucket, until: Date? = nil, rule: Rule? = nil, advance: Bool = false) {
        guard let current = visibleItem(item.id), current.revision == item.revision else { return }
        decisions.cancel(id: item.id)
        let list = rows
        let pos = list.firstIndex { $0.id == item.id } ?? 0
        if let rule { db.rules.append(rule) }
        let undo = undoableEdit(
            current, removingRule: rule?.id, fields: \.bucket, \.wake, \.priority, \.reason,
            \.historyOnly, \.priorityOverride, \.pinned, \.unread
        ) { $0.move(to: bucket, until: until) }
        if advance {
            // Search refreshes asynchronously. Search and the workspace can still include the moved thread.
            let candidates = searchRequest == nil ? rows : list
            let next = candidates.dropFirst(pos).first { $0.id != item.id } ?? candidates.prefix(pos).last
            if route.thread == item.id, let next {
                open(next.id)
            } else {
                if route.thread == item.id { back() }
                selection = next?.id
            }
        } else if bucket != .later || item.bucket != .later {
            if route.thread == item.id { back() }
            let remaining = rows
            selection = remaining.isEmpty ? nil : remaining[min(pos, remaining.count - 1)].id
        }
        let restored = bucket == .seeing && (item.bucket.isFiltered || undo.route.page.isMailSection) && rule == nil
        let unsnoozed = item.bucket == .later && bucket == .needs
        let destination = restored || unsnoozed ? "Inbox" : bucket.label
        notify(until.map { "Snoozed until " + $0.formatted() } ?? "Moved to \(destination)", undo: undo)
    }
}
