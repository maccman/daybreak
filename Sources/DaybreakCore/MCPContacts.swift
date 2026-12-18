import Foundation

extension Inbox {
    package var contactAccess: MCPAccess { preferences.mcpContacts ?? .off }
    package var mcpEnabled: Bool { contactAccess != .off || !mcpAccounts.isEmpty }

    /// This is the shared People directory only. Mailbox grants and provider suggestions never enter it.
    func contactCall(_ call: MCPCall) throws -> MCPResult {
        guard contactAccess != .off else {
            throw Problem("Enable People access in Settings → Agents → Contact access.")
        }
        if call.tool == .listContacts || call.tool == .searchContacts {
            let query = call["query"].trimmed
            let after = call.has("cursor") ? try Identity.normalizedHandle(call["cursor"]) : ""
            let matches = people.filter { $0.handle > after && $0.matches(query) }.sorted { $0.handle < $1.handle }
            let page = matches.prefix(50)
            var result: [String: Any] = ["contacts": try page.map(contactRow), "has_more": matches.count > page.count]
            if matches.count > page.count { result["cursor"] = page.last?.handle }
            return try MCPResult(result)
        }
        guard contactAccess == .update else { throw Problem("People access is read-only.") }
        let handle = try Identity.normalizedHandle(call["handle"])
        let existing = people.first { $0.handle == handle }
        let protected = Problem("Use People in Daybreak to manage team contacts.")
        if let existing {
            guard teammates?.contains(existing.email) != true else { throw protected }
            guard call.has("version") else {
                throw Problem("That handle is already in use. Search contacts for its version before editing.")
            }
            guard try existing.contactVersion() == call["version"] else {
                throw Problem("Contact changed. Search contacts again before editing.")
            }
        } else if call.has("version") {
            throw Problem("Contact no longer exists. Search contacts again.")
        }

        let remaining = people.filter { $0.handle != handle }
        if call.tool == .deleteContact {
            return try MCPResult(["status": "deleted", "handle": handle], change: .people(remaining))
        }
        guard call.tool == .upsertContact else { throw Problem("Unknown contact operation.") }
        var contact = existing ?? Identity(handle: handle)
        if call.has("name") { contact.name = call["name"] }
        if call.has("email") { contact.email = call["email"] }
        if call.has("new_handle") { contact.handle = call["new_handle"] }
        if let kind = Identity.Kind(rawValue: call["kind"]) { contact.kind = kind }
        let updated = try Identity.validated(remaining + [contact])
        let newHandle = try Identity.normalizedHandle(contact.handle)
        guard let saved = updated.first(where: { $0.handle == newHandle }), teammates?.contains(saved.email) != true
        else { throw protected }
        return try MCPResult(
            ["status": existing == nil ? "created" : "updated", "contact": try contactRow(saved)],
            change: existing == saved ? nil : .people(updated))
    }

    private func contactRow(_ contact: Identity) throws -> [String: Any] {
        [
            "handle": contact.handle, "name": contact.name, "email": contact.email, "kind": contact.kind.rawValue,
            "version": try contact.contactVersion(), "on_team": teammates?.contains(contact.email) == true,
        ]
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
                guard before == after else { throw Problem("This handle is in use. Review drafts in Daybreak.") }
            }
        }
    }
}

extension Identity {
    fileprivate func contactVersion() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self).sha256Hex
    }
}
