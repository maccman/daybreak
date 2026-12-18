import Foundation

/// The draft holds the entire field, including the unfinished search. Only a
/// contiguous, valid prefix can become chips. Leave mistakes inline for editing.
package struct RecipientEntry: Equatable {
    package var addresses: [String] = []
    package var input = ""

    package init(_ field: String, people: [Identity], editingLast: Bool = false) {
        guard !field.contains(where: \.isNewline) else {
            input = field
            return
        }
        var seen = Set<String>()
        for token in Address.tokens(field) {
            guard !editingLast || token.endIndex != field.endIndex,
                let email = try? Address.resolve(String(token), people: people).first
            else {
                input = String(field[token.startIndex...])
                break
            }
            if seen.insert(email).inserted { addresses.append(email) }
        }
    }

    package var text: String {
        input.isEmpty ? addresses.joined(separator: ", ") : searchText
    }

    // Even with an empty query, exclude all the chips from suggestions.
    package var searchText: String { (addresses + [input]).joined(separator: ", ") }

    package func replacingInput(with value: String, people: [Identity]) -> Self {
        // Normalize pasted lines here only. Raw mail headers still reject newlines.
        let singleLine = value.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .joined(separator: ", ")
        // A domain can look complete before the user has finished typing it.
        // A list pasted in one edit can include its last address immediately.
        let pastedList = Address.tokens(singleLine).count > 1
        return Self((addresses + [singleLine]).joined(separator: ", "), people: people, editingLast: !pastedList)
    }
}
