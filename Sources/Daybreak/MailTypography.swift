import DaybreakCore
import Foundation
import SwiftUI

/// Only the reading copy is styled. Never interpret arbitrary Markdown, link
/// labels or HTML from the sender as a trusted link destination.
enum MailTypography {
    private static let emphasis = try! NSRegularExpression(
        pattern:
            #"(?<![\p{L}\p{N}*])(\*{1,2})(?![\s*])([^*\n]{1,400}?)(?:(?<!\s)\1(?![\p{L}\p{N}*])|(?<= )\1(?=[\p{L}\p{N}]))"#
    )
    private static let links = try! NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
    private static let numbered = try! NSRegularExpression(pattern: #"^\d{1,3}[.)]\s"#)

    static func driveLinks(_ text: String) -> [URL] {
        guard text.utf8.count <= 120_000, text.localizedCaseInsensitiveContains(".google.com/") else { return [] }
        var seen = Set<String>()
        var results: [URL] = []
        for match in links.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let url = match.url, let id = DriveFile.linkedID(url), seen.insert(id).inserted else { continue }
            results.append(url)
            if results.count == 5 { break }
        }
        return results
    }

    /// Match against the final display string because mail reflow and emphasis
    /// can move a handle. Chat bubbles keep the original text and line breaks.
    static func message(_ body: String, mentions: Set<String>, bubble: Bool = false) -> AttributedString {
        var result = bubble ? AttributedString(body) : styled(body)
        guard !mentions.isEmpty else { return result }
        let text = String(result.characters)
        for range in Mention.ranges(in: text, handles: mentions) {
            guard let span = Range(range, in: text),
                let start = AttributedString.Index(span.lowerBound, within: result),
                let end = AttributedString.Index(span.upperBound, within: result)
            else { continue }
            if bubble {
                // Outgoing bubbles already have a saturated blue background.
                result[start..<end].foregroundColor = Color(red: 0.02, green: 0.23, blue: 0.58)
                result[start..<end].backgroundColor = Color(red: 0.87, green: 0.94, blue: 1)
            } else {
                result[start..<end].foregroundColor = Color.letterBlue
            }
        }
        return result
    }

    static func styled(_ body: String) -> AttributedString {
        let text = reflow(body)
        guard text.utf8.count <= 120_000 else { return AttributedString(text) }
        let range = NSRange(text.startIndex..., in: text)
        var result = AttributedString()
        var start = text.startIndex
        for match in emphasis.matches(in: text, range: range) {
            guard let span = Range(match.range, in: text), let inner = Range(match.range(at: 2), in: text) else {
                continue
            }
            result += AttributedString(String(text[start..<span.lowerBound]))
            var strong = AttributedString(String(text[inner]))
            strong.inlinePresentationIntent = .stronglyEmphasized
            result += strong
            start = span.upperBound
        }
        result += AttributedString(String(text[start...]))
        let plain = String(result.characters)
        // Keep paragraphs selectable as one text run. Give the empty line
        // between paragraphs less height than a full line of body copy.
        for gap in plain.ranges(of: "\n\n") {
            if let last = AttributedString.Index(plain.index(before: gap.upperBound), within: result) {
                let end = result.characters.index(after: last)
                result[last..<end].font = Font.system(size: 6)
            }
        }
        guard plain.localizedCaseInsensitiveContains("http") else { return result }
        for match in links.matches(in: plain, range: NSRange(plain.startIndex..., in: plain)) {
            guard let span = Range(match.range, in: plain), let url = match.url,
                let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
                plain[span].lowercased().hasPrefix(scheme + "://"),
                let lower = AttributedString.Index(span.lowerBound, within: result),
                let upper = AttributedString.Index(span.upperBound, within: result)
            else { continue }
            result[lower..<upper].link = url
        }
        return result
    }

    static func reflow(_ text: String) -> String {
        guard text.utf8.count <= 120_000 else { return text }
        var output = ""
        var blank = false
        var wrapped = false
        var inList = false
        var verbatim = false
        for raw in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else {
                blank = true
                wrapped = false
                continue
            }
            let fence = line.hasPrefix("~~~") || line.hasPrefix("```")
            let pre = verbatim || fence || raw.hasPrefix("    ") || raw.hasPrefix("\t") || line.hasPrefix(">")
            if fence { verbatim.toggle() }
            let bullet = !pre && isBullet(line)
            let list =
                bullet || line.hasPrefix("•")
                || numbered.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil
            let join = wrapped && !list && !pre && !line.hasPrefix("--")
            if !output.isEmpty {
                if join { output += " " } else { output += blank && !(inList && list) ? "\n\n" : "\n" }
            }
            if bullet {
                output += "•  " + line.dropFirst().trimmingCharacters(in: .whitespaces)
            } else {
                output += pre ? String(raw) : line
            }
            blank = false
            if !join { inList = list }
            wrapped =
                !pre && (55...84).contains(line.count) && !line.hasSuffix(":")
                && !line.contains("\t") && !line.contains("://") && !line.hasPrefix("--")
        }
        return output
    }

    private static func isBullet(_ line: String) -> Bool {
        guard let marker = line.first, let next = line.dropFirst().first else { return false }
        return (marker == "-" && (next.isWhitespace || next.isUppercase)) || (marker == "*" && next.isWhitespace)
    }
}
