import Foundation

extension Post {
    /// Display and classification only. Search, copying, and request parsing use the original.
    package var readableText: String {
        readableText(includingForward: false)
    }

    package func readableText(includingForward: Bool) -> String {
        guard mail != nil else { return text }
        let source = mail?.record == nil ? mail?.unquotedHTMLText ?? messageText : messageText
        return MailBody.visible(source, includingForward: includingForward)
    }
}

enum MailBody {
    private static let attribution = regex(
        #"^(?:On .{1,550} wrote\s*:|Le .{1,550} a écrit\s*:|Am .{1,550} schrieb .{1,150}:|El .{1,550} escribió\s*:)$"#)
    private static let original = regex(#"^-{2,}\s*Original Message\s*-{2,}$"#)
    private static let device = regex(
        #"^(?:sent from my (?:iPhone|iPad|Android|Galaxy|mobile|phone|Mac)\b.*|sent from (?:Mail|Outlook) for .+|get outlook for (?:ios|android)|sent (?:with|via) (?:superhuman|spark|shortwave).*)$"#
    )
    private static let legal = regex(
        #"^(?:confidentiality (?:notice|disclaimer)|this (?:e-?mail|message)(?: and (?:any|its) attachments)? (?:is intended (?:only |solely )?for|may contain confidential|is confidential))\b"#
    )
    private static let signOff = regex(
        #"^(?:best(?: regards| wishes)?|kind regards|warm regards|regards|sincerely|cheers|thanks(?: again| so much)?|thank you|all the best)[,!.\s]*$"#
    )
    private static let name = try! NSRegularExpression(
        pattern: #"^(?:[-–—]\s*)?[\p{Lu}\p{Lo}][\p{L}.'’\-]*(?: [\p{Lu}\p{Lo}][\p{L}.'’\-]*){0,3}$"#)
    private static let contact = regex(#"@|https?://|www\.|\+?\d[\d() .-]{6,}\d|[|•]|^(?:tel|mobile|phone|email):"#)
    private static let footerMarker = regex(#"^(?:--|__{4,}|–|—)$"#)
    private static let postscript = regex(#"^p\.?s(?:\.|:|\s|$)"#)
    private static let promotion = regex(
        #"^[^?]{1,48}\?\s+(?:check out|learn more|sign up|subscribe|visit|explore|join)\b[^?]*$"#)
    private static let webLink = regex(#"\b(?:https?://|www\.)"#)

    private static func regex(_ pattern: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern, options: .caseInsensitive)
    }

    private static func matches(_ pattern: NSRegularExpression, _ line: String) -> Bool {
        pattern.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil
    }

    private static let tags = regex(#"(?s)<(/?)(div|span|blockquote)\b[^>]*>"#)
    private static let container = regex(
        #"\b(?:gmail_quote|gmail_signature|yahoo_quoted|moz-signature|protonmail_signature|protonmail_quote)\b"#)

    /// Remove only balanced quote and signature containers from a display copy.
    /// Nested divs must not swallow a new reply after a quote.
    static func withoutContainers(_ html: String) -> String? {
        let source = html as NSString
        var tag = ""
        var depth = 0
        var start = 0
        var cursor = 0
        var result = ""
        for match in tags.matches(in: html, range: NSRange(location: 0, length: source.length)) {
            let name = source.substring(with: match.range(at: 2)).lowercased()
            let closing = match.range(at: 1).length != 0
            if depth == 0 {
                guard !closing, name == "blockquote" || matches(container, source.substring(with: match.range)) else {
                    continue
                }
                start = match.range.location
                tag = name
                depth = 1
            } else if name == tag {
                depth += closing ? -1 : 1
                if depth == 0 {
                    result += source.substring(with: NSRange(location: cursor, length: start - cursor)) + "\n"
                    cursor = NSMaxRange(match.range)
                }
            }
        }
        guard depth == 0, cursor > 0 else { return nil }
        return result + source.substring(from: cursor)
    }

    static func visible(_ text: String, includingForward: Bool = false) -> String {
        if let forward = ForwardedEmail(text) {
            if includingForward || forward.introduction.isEmpty { return text }
            return removingQuotesAndSignature(forward.introduction)
        }
        return removingQuotesAndSignature(text)
    }

    private static func removingQuotesAndSignature(_ originalText: String) -> String {
        guard originalText.contains(where: \.isNewline) else { return originalText }
        let lines = originalText.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        let trimmed = lines.map(\.trimmed)
        var kept = [String]()
        var i = 0
        var changed = false
        while i < lines.count {
            let line = trimmed[i]
            if line.hasPrefix(">") {
                i += 1
                changed = true
                continue
            }
            if let end = attributionEnd(trimmed, start: i) {
                let next = trimmed[end...].first { !$0.isEmpty }
                if next?.hasPrefix(">") == true {
                    // Skip only the attribution. Keep interleaved answers, including bottom posts.
                    i = end
                    changed = true
                    continue
                }
                if !kept.isEmpty && !trimmed[end...].contains(where: { $0.hasPrefix(">") }) {
                    changed = true
                    break
                }
            }
            if !kept.isEmpty && (matches(original, line) || outlookHeaders(trimmed, at: i)) {
                changed = true
                break
            }
            if !line.isEmpty || kept.last?.trimmed.isEmpty == false { kept.append(lines[i]) }
            i += 1
        }
        if let boundary = signature(in: kept) {
            kept.removeSubrange(boundary...)
            // Gmail often separates the sign-off from the signature with "-- ".
            if let last = kept.lastIndex(where: { !$0.trimmed.isEmpty }), last > 0,
                matches(signOff, kept[last].trimmed), kept[..<last].contains(where: { !$0.trimmed.isEmpty })
            {
                kept.removeSubrange(last...)
            }
            changed = true
        }
        guard changed else { return originalText }
        let body = kept.joined(separator: "\n").trimmed
        return body.isEmpty ? originalText : body
    }

    private static func attributionEnd(_ lines: [String], start: Int) -> Int? {
        let first = lines[start].prefix(3).lowercased()
        guard ["on ", "le ", "am ", "el "].contains(first) else { return nil }
        var text = ""
        for i in start..<min(lines.count, start + 4) {
            guard !lines[i].isEmpty, lines[i].count <= 600 else { break }
            text += (i == start ? "" : " ") + lines[i]
            if matches(attribution, text) { return i + 1 }
        }
        return nil
    }

    private static func outlookHeaders(_ lines: [String], at i: Int) -> Bool {
        guard lines[i].lowercased().hasPrefix("from:") else { return false }
        let headers = lines[i..<min(lines.count, i + 8)].map { $0.lowercased() }
        return ["sent:", "to:", "subject:"].allSatisfy { prefix in headers.contains { $0.hasPrefix(prefix) } }
    }

    private static func signature(in lines: [String]) -> Int? {
        guard lines.count > 1 else { return nil }
        let start = max(1, lines.count - 24)
        for i in start..<lines.count {
            let line = lines[i].trimmed
            guard !line.isEmpty else { continue }
            if matches(legal, line) { return i }
            if matches(device, line), lines[(i + 1)...].allSatisfy({ $0.trimmed.isEmpty }) { return i }
            let divider = matches(footerMarker, line)
            guard divider || matches(signOff, line) else { continue }
            let tail = lines[(i + 1)...].map(\.trimmed).filter { !$0.isEmpty }
            let footer = tail.prefix { !matches(legal, $0) && !matches(device, $0) }
            guard let first = footer.first, footer.count <= 9, matches(name, first),
                !containsReply(footer, divider: divider)
            else { continue }
            if footer.count == 1 || footer.contains(where: { matches(contact, $0) })
                || (divider && footer.allSatisfy({ matches(name, $0) }))
            {
                if divider, let signed = signOffIndex(in: lines[..<i], matching: first) { return signed }
                return i
            }
        }
        return nil
    }

    // Fold "- Sam" above a signature for Sam Jones. Keep names in a list,
    // even when the sender left blank lines between items.
    private static func signOffIndex(in lines: ArraySlice<String>, matching name: String) -> Int? {
        let markers = "-–—•*"
        guard let last = lines.lastIndex(where: { !$0.trimmed.isEmpty }) else { return nil }
        let line = lines[last].trimmed
        guard let marker = line.first, markers.contains(marker) else { return nil }
        let signed = String(line.dropFirst()).trimmed
        guard signed == name || name.hasPrefix(signed + " "),
            let prior = lines[..<last].last(where: { !$0.trimmed.isEmpty })?.trimmed,
            !prior.hasSuffix(":"), let first = prior.first, !markers.contains(first)
        else { return nil }
        return last
    }

    private static func containsReply(_ footer: ArraySlice<String>, divider: Bool) -> Bool {
        for i in footer.indices {
            let line = footer[i]
            if matches(postscript, line) || line.hasSuffix("?") { return true }
            guard line.contains("?") else { continue }
            let prose = MailRoute.cleaned(line)
            guard prose.contains("?") else { continue }  // URL query string
            // Only allow a promotional question below a divider with a link on
            // the same line or wrapped onto the next one by the mail client.
            guard divider, matches(promotion, prose),
                footer[i...].prefix(2).contains(where: { matches(webLink, $0) })
            else { return true }
        }
        return false
    }
}
