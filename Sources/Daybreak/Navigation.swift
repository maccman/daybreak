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

struct Reversal {
    var item: Item
    var route: Route
    var rule: UUID?
    var readFlagOnly = false
    var pinOnly = false
    var followUpOnly = false
    var priorityHistory: [PriorityCorrection]?
    var prioritySelection: String?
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
        case .workspace: item.hasConversationDraft || item.saved || !item.draft.isEmpty || item.document != nil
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
        if reversal?.item.sample == true {
            reversal = nil
            message = nil
        }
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
        let undo = Reversal(item: current, route: route, readFlagOnly: true)
        edit(current.id) { $0.unread.toggle() }
        if selection == current.id && route.filters.unreadOnly && current.unread { selection = nil }
        notify(current.unread ? "Marked as read" : "Marked as unread", undo: undo)
    }

    func correctPriority(_ item: Item, to priority: Bool) {
        guard let current = visibleItem(item.id), current.revision == item.revision else { return }
        let undo = Reversal(
            item: current, route: route, priorityHistory: db.priorityCorrections ?? [],
            prioritySelection: selection)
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
        let undo = Reversal(item: current, route: route, pinOnly: true)
        edit(current.id) { $0.pinned = current.pinned == true ? nil : true }
        notify(current.pinned == true ? "Unpinned" : "Pinned to Priority", undo: undo)
    }

    func setFollowUp(_ item: Item, to section: FollowUp.Section?) {
        guard let current = lookup(item.id), current.revision == item.revision, current.canSetFollowUp,
            section != .history, section != current.conversationFollowUp
        else { return }
        let undo = Reversal(item: current, route: route, followUpOnly: true)
        edit(item.id) {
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
        decisions.cancel(id: item.id)
        let undo = Reversal(item: item, route: route, rule: rule?.id)
        let list = rows
        let pos = list.firstIndex { $0.id == item.id } ?? 0
        if let rule { db.rules.append(rule) }
        edit(item.id) { $0.move(to: bucket, until: until) }
        if advance {
            // Search refreshes asynchronously. Search and Saved can still include the moved thread.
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
    func undo() {
        guard let previous = reversal else { return }
        let current = lookup(previous.item.id)
        if let history = previous.priorityHistory {
            db.priorityCorrections = history.isEmpty ? nil : history
            // A linked team reply clears the override without changing the parent Gmail ID.
            guard current?.revision == previous.item.revision, current?.priorityOverride != nil else {
                notify("Feedback undone. New mail kept in place.")
                return
            }
        } else if current?.revision != previous.item.revision {
            notify("This conversation changed. Review the latest message.")
            return
        }
        if let id = previous.rule { db.rules.removeAll { $0.id == id } }
        edit(previous.item.id) {
            if previous.priorityHistory != nil {
                $0.priorityOverride = previous.item.priorityOverride
                return
            }
            if previous.followUpOnly {
                $0.manualFollowUp = previous.item.manualFollowUp
                $0.ignoredSuggestion = previous.item.ignoredSuggestion
                return
            }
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
            $0.priorityOverride = previous.item.priorityOverride
            $0.priority = previous.item.priority
            $0.bucket = previous.item.bucket
            $0.reason = previous.item.reason
            $0.wake = previous.item.wake
        }
        route = previous.route
        selection = previous.priorityHistory == nil ? previous.item.id : previous.prioritySelection
        reversal = nil
        message = nil
    }
}
