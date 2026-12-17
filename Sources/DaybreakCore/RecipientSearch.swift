import Foundation

/// Complete the last name, email or @handle without changing earlier recipients.
package struct RecipientSearch {
    package struct Match: Identifiable {
        package let name: String
        package let email: String
        package var handle: String?
        package var kind: Identity.Kind?
        package var id: String { email }
    }

    private let field: String
    private let prefix: String
    package let query: String
    package let typedAddress: String?
    package let matches: [Match]
    private let rankedCount: Int

    package init(
        _ field: String, people: [Identity], contacts: [PhotoContact], history: RecipientHistory = .init(),
        otherField: String = ""
    ) {
        self.field = field
        var remainder = field[...]
        if let separator = field.lastIndex(where: { $0 == "," || $0 == ";" }) {
            remainder = field[field.index(after: separator)...]
        }
        // Whitespace can separate addresses, but can also be part of a name search.
        while let space = remainder.firstIndex(where: \.isWhitespace) {
            let word = String(remainder[..<space])
            guard word.isEmpty || (try? Address.resolve(word, people: people)) != nil else { break }
            remainder = remainder[remainder.index(after: space)...]
        }
        prefix = String(field[..<remainder.startIndex])
        let needle = String(remainder).trimmed
        query = needle
        typedAddress = (try? Address.resolve(needle, people: people))?.first
        // The user may switch fields halfway through a name. Keep completed addresses
        // excluded independently, while submission still validates the entire field.
        func completed(_ value: String) -> [String] {
            value.split(whereSeparator: { $0 == "," || $0 == ";" || $0.isWhitespace }).compactMap {
                try? Address.resolve(String($0), people: people).first
            }
        }
        var seen = Set(completed(prefix))
        seen.formUnion(completed(otherField))
        var saved: [Match] = []
        func matches(_ name: String, _ email: String) -> Bool {
            needle.isEmpty || name.localizedStandardContains(needle) || email.localizedStandardContains(needle)
        }
        for person in people {
            let handle = "@" + person.handle
            let include =
                needle.hasPrefix("@")
                ? handle.hasPrefix(needle.lowercased())
                : matches(person.name, person.email) || person.handle.localizedStandardContains(needle)
            if include && seen.insert(person.email).inserted {
                saved.append(Match(name: person.name, email: person.email, handle: handle, kind: person.kind))
            }
        }
        guard !needle.hasPrefix("@") else {
            self.matches = saved
            rankedCount = 0
            return
        }
        for person in contacts where matches(person.name, person.email) && seen.insert(person.email).inserted {
            saved.append(Match(name: person.name, email: person.email))
        }
        guard !history.ranked.isEmpty else {
            self.matches = saved
            rankedCount = 0
            return
        }
        // Keep the saved identity at its history rank. Never let a message rename a saved contact.
        let savedByEmail = Dictionary(uniqueKeysWithValues: saved.map { ($0.email, $0) })
        seen.formUnion(people.map(\.email))
        seen.formUnion(contacts.map(\.email))
        let ranked = history.ranked.compactMap { email -> Match? in
            if let match = savedByEmail[email] { return match }
            guard !seen.contains(email) else { return nil }
            let name = history.names[email] ?? email
            return matches(name, email) ? Match(name: name, email: email) : nil
        }
        rankedCount = ranked.count
        let promoted = Set(ranked.map(\.email))
        self.matches = ranked + saved.filter { !promoted.contains($0.email) }
    }

    /// Fill any remaining spots with recent activity among existing matches.
    package func recent(_ addresses: [String]) -> [Match] {
        var result = Array(matches.prefix(min(rankedCount, 4)))
        guard result.count < 4 else { return result }
        let byEmail = Dictionary(uniqueKeysWithValues: matches.map { ($0.email, $0) })
        var seen = Set(result.map(\.email))
        for email in addresses where seen.insert(email).inserted {
            if let match = byEmail[email] { result.append(match) }
            if result.count == 4 { break }
        }
        return result
    }

    package func completing(_ match: Match) -> String { prefix + match.email }

    /// An invalid earlier token must never turn a complete address into a partial search.
    package func submitting(highlighted: String?) -> String? {
        if let highlighted { return matches.first { $0.id == highlighted }.map(completing) }
        if typedAddress != nil || query.isEmpty { return field }
        guard matches.count == 1 else { return nil }
        return completing(matches[0])
    }
}
