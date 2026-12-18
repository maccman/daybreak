import Foundation

extension Inbox {
    func contactCall(_ call: MCPCall, access: MCPAccess) throws -> MCPResult {
        guard access != .off else {
            throw Problem("Enable a connected mailbox in Settings → Agents → Mailbox access.")
        }
        if call.tool == .listContacts || call.tool == .searchContacts {
            let query = call["query"].trimmed
            let after = call.has("cursor") ? try Identity.normalizedHandle(call["cursor"]) : ""
            let matches = people.filter { $0.handle > after && $0.matches(query) }.sorted { $0.handle < $1.handle }
            let page = matches.prefix(50)
            var result: [String: Any] = [
                "contacts": try page.map { try $0.contactRow(teammates) }, "has_more": matches.count > page.count,
            ]
            if matches.count > page.count { result["cursor"] = page.last?.handle }
            return try MCPResult(result)
        }
        guard access == .update else { throw Problem("People access is read-only.") }
        let handle = try Identity.normalizedHandle(call["handle"])
        let existing = people.first { $0.handle == handle }
        if let existing {
            guard call.has("version") else {
                throw Problem("That handle is already in use. Search contacts for its version before editing.")
            }
            guard try existing.contactVersion(teammates) == call["version"] else {
                throw Problem("Contact changed. Search contacts again before editing.")
            }
        } else if call.has("version") {
            throw Problem("Contact no longer exists. Search contacts again.")
        }

        if call.tool == .deleteContact, let existing {
            let change = removingContact(existing)
            return try MCPResult(
                ["status": "deleted", "handle": handle], change: .people(change.people, teammates: change.teammates))
        }
        guard call.tool == .upsertContact else { throw Problem("Unknown contact operation.") }
        var contact = existing ?? Identity(handle: handle)
        if call.has("name") { contact.name = call["name"] }
        if call.has("email") { contact.email = call["email"] }
        if call.has("new_handle") { contact.handle = call["new_handle"] }
        if let kind = Identity.Kind(rawValue: call["kind"]) { contact.kind = kind }
        let change = try savingContact(contact, replacing: existing, onTeam: call.onTeam)
        return try MCPResult(
            [
                "status": existing == nil ? "created" : "updated",
                "contact": try change.contact.contactRow(change.teammates),
            ],
            change: .people(change.people, teammates: change.teammates))
    }
}

extension MailDraft {
    // A typed @handle can survive until Send. A background edit must not redirect it.
    package func checkContactChange(from current: [Identity], to updated: [Identity]) throws {
        for field in [to, cc] + record.asks.map(\.owner) {
            for token in Address.tokens(field) where token.first == "@" {
                let handle = token.dropFirst().lowercased()
                let before = current.first { $0.handle == handle }?.email
                let after = updated.first { $0.handle == handle }?.email
                guard before == after else { throw Problem("This handle is in use. Review drafts in Rocket.") }
            }
        }
    }
}

extension Identity {
    fileprivate func contactRow(_ teammates: Set<String>?) throws -> [String: Any] {
        [
            "handle": handle, "name": name, "email": email, "kind": kind.rawValue,
            "version": try contactVersion(teammates), "on_team": isOnTeam(teammates),
        ]
    }

    fileprivate func contactVersion(_ teammates: Set<String>?) throws -> String {
        struct Snapshot: Encodable {
            let contact: Identity
            let onTeam: Bool
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(Snapshot(contact: self, onTeam: isOnTeam(teammates))).sha256Hex
    }
}
