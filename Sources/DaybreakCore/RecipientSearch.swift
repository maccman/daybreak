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

    package init(_ field: String, people: [Identity], contacts: [PhotoContact]) {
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
        var seen = Set((try? Address.resolve(prefix, people: people)) ?? [])
        var results: [Match] = []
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
                results.append(Match(name: person.name, email: person.email, handle: handle, kind: person.kind))
            }
        }
        if !needle.hasPrefix("@") {
            for person in contacts where matches(person.name, person.email) && seen.insert(person.email).inserted {
                results.append(Match(name: person.name, email: person.email))
            }
        }
        self.matches = results
    }

    /// Sender headers and Other Contacts are never themselves sources of suggestions.
    package func recent(_ addresses: [String]) -> [Match] {
        let byEmail = Dictionary(uniqueKeysWithValues: matches.map { ($0.email, $0) })
        var seen = Set<String>()
        return Array(addresses.compactMap { byEmail[$0] }.filter { seen.insert($0.email).inserted }.prefix(4))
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
