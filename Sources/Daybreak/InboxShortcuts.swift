import AppKit
import DaybreakCore

@MainActor extension NSEvent {
    var shortcutModifiers: ModifierFlags {
        modifierFlags.intersection([.command, .control, .option, .shift])
    }

    var sendsAndArchives: Bool {
        (keyCode == 36 || keyCode == 76) && shortcutModifiers == [.command, .shift] && !isARepeat
            && (window?.firstResponder as? NSTextView)?.hasMarkedText() != true
    }

    // Consume Escape before a sheet's Cancel or Save & Close key equivalent.
    func leaveEditor(_ editor: NSText? = nil) -> Bool {
        guard keyCode == 53, shortcutModifiers.isEmpty, let editor = editor ?? window?.firstResponder as? NSText,
            editor.isEditable, (editor as? NSTextView)?.hasMarkedText() != true
        else { return false }
        window?.makeFirstResponder(nil)
        return true
    }
}

extension Model {
    // Keep single keys local to the inbox. A menu key equivalent would also fire while typing.
    func handleInboxKey(_ event: NSEvent, editor: NSText?) -> Bool {
        // Only send the query in the focused search field. In particular, a
        // command in Quick Lookup must never submit a conversation search behind it.
        let modifiers = event.shortcutModifiers
        if modifiers == [.command, .shift],
            event.charactersIgnoringModifiers?.lowercased() == "f"
        {
            guard !event.isARepeat, let editor = editor as? NSTextView, editor.isFieldEditor,
                !editor.hasMarkedText(), quickLookup != nil || gmailSearch == nil,
                let query = gmailQuery(from: quickLookup), query.text == editor.string.trimmed
            else { return false }
            searchGmail(query, from: quickLookup)
            return true
        }
        guard quickLookup == nil, composing == nil, recipientReview == nil, customSnooze == nil, newAgent == nil,
            !showKeys, error == nil
        else { return false }

        let key = event.charactersIgnoringModifiers?.lowercased()
        if key == "z", modifiers == .command || modifiers.subtracting(.shift).isEmpty {
            guard !event.isARepeat else { return false }
            if let editor, editor.isEditable {
                // Send keeps the next-message field focused. Once typing starts, leave undo to AppKit.
                guard modifiers == .command, let pendingSend,
                    firstMessage != nil || pendingSend.outgoing.belongs(to: item),
                    editor.string.isEmpty, (editor as? NSTextView)?.hasMarkedText() != true
                else { return false }
            }
            guard pendingSend != nil || (firstMessage == nil && !undoHistory.isEmpty) else { return false }
            undo()
            return true
        }
        if key == "g", modifiers == .command || modifiers == [.command, .shift],
            editor?.isEditable != true, firstMessage == nil, gmailSearch?.openingID == nil,
            let search = readerSearch, search.matches.count > 1
        {
            selectedMatch = search.adjacent(modifiers.contains(.shift) ? -1 : 1)
            return true
        }
        guard modifiers.subtracting(.shift).isEmpty else { return false }

        let enter = event.keyCode == 36 || event.keyCode == 76
        let escape = event.keyCode == 53
        if let editor, editor.isEditable {
            guard (editor as? NSTextView)?.hasMarkedText() != true else { return false }
            if route.page == .search, item == nil, enter, let first = active {
                event.window?.makeFirstResponder(nil)
                open(first.id)
                return true
            }
            return route.page != .people && event.leaveEditor(editor)
        }

        // Holding a key may scroll the list, but must never archive the next row too.
        if event.isARepeat, ![125, 126].contains(event.keyCode), key != "j", key != "k" { return false }
        if firstMessage != nil {
            guard escape else { return false }
            leaveNewMessage()
            return true
        }
        if event.characters == "?" {
            showKeys = true
            return true
        }
        if key == "c" {
            compose()
            return true
        }
        if key == "/" {
            startSearch()
            return true
        }
        guard route.page != .people else { return false }
        if escape {
            if route.thread == nil && route.filters != .init() {
                route.filters = .init()
            } else if route.thread != nil || route.page != .inbox {
                back()
            }
            return true
        }
        guard let target = active else { return false }
        if event.keyCode == 125 || key == "j" {
            step(1)
        } else if event.keyCode == 126 || key == "k" {
            step(-1)
        } else if (enter || key == "o") && item == nil {
            open(target.id)
        } else {
            // active falls back to the first row for navigation, even after a selection disappears.
            guard (route.thread ?? selection) == target.id, gmailSearch?.openingID == nil,
                lookup(target.id) != nil, let key
            else { return false }
            return performThreadKey(key, shift: event.modifierFlags.contains(.shift), on: target)
        }
        return true
    }

    private func performThreadKey(_ key: String, shift: Bool, on item: Item) -> Bool {
        switch key {
        case "e" where item.bucket == .closed: move(item, to: .needs)
        case "e": move(item, to: .closed, advance: true)
        case "l" where shift: customSnooze = item
        case "l": snooze(item, until: Snooze.tomorrow(), advance: true)
        case "h" where item.bucket != .hidden: move(item, to: .hidden)
        case "i" where shift:
            if item.unread { toggleRead(item) }
        case "i" where !item.inInbox || route.page.isMailSection:
            move(item, to: item.bucket.isFiltered || route.page.isMailSection ? .seeing : .needs)
        case "u":
            if !shift || !item.unread { toggleRead(item) }
        case "s": toggleBookmark(item)
        case "p" where shift:
            guard let action = priorityAction(item) else { return false }
            correctPriority(item, to: action == .priority)
        case "p" where item.inInbox: togglePin(item)
        case "y" where item.canSetFollowUp: setFollowUp(item, to: .yourTurn)
        case "w" where item.canSetFollowUp: setFollowUp(item, to: .waiting)
        case "d" where item.conversationFollowUp != nil: dismissFollowUp(item)
        case "r", "t":
            guard !item.isNotification else { return false }
            focusComposer(for: item, team: key == "t")
        case "a" where item.usesTimeline:
            focusComposer(for: item, team: false, reviewRecipients: true)
        case "v" where item.source == .gmail && !item.sample:
            compose(reply: item)
        case "f" where item.usesTimeline && !item.sample:
            forwardEmail(item)
        default: return false
        }
        return true
    }
}
