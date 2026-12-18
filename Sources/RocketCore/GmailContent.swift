import Foundation
import UniformTypeIdentifiers

/// Decode MIME parts without letting attachment contents enter the message text.
struct GmailContent {
    let body: String
    let files: [MailPart]
    let unquoted: String?
    let unsubscribe: Bool

    init(payload: JSON, snippet: String) {
        var parts = Parts()
        parts.read(payload)
        // A Gmail snippet can echo text from an attachment-only message.
        let plain = parts.plain.joined(separator: "\n")
        let text = plain.isEmpty ? MailBody.htmlText(parts.html.first ?? "") : plain
        body = text.fallback(parts.files.isEmpty ? snippet : "")
        unquoted = parts.removeQuotesAndSignatures(from: body)
        files = parts.files
        unsubscribe = MailRoute.unsubscribe.matches(body) || parts.html.contains(where: MailRoute.unsubscribe.matches)
    }

    private struct Parts {
        var files = [MailPart]()
        var inlineIDs = [Int: String]()
        var plain = [String]()
        var html = [String]()

        mutating func read(_ part: JSON) {
            let type = part["mimeType"].text.lowercased()
            let body = part["body"]
            let remote = body["attachmentId"].text
            let headers = part["headers"].items
            let attachment = headers.contains {
                $0["name"].text.lowercased() == "content-disposition"
                    && $0["value"].text.components(separatedBy: ";").first?.trimmed.lowercased() == "attachment"
            }
            let name = part["filename"].text
            let media =
                type == "application/pdf" || type.hasPrefix("image/") || type.hasPrefix("audio/")
                || type.hasPrefix("video/")
            if attachment || !name.isEmpty || (media && (!remote.isEmpty || !body["data"].text.isEmpty)) {
                appendFile(name: name, type: type, body: body, headers: headers, attachment: attachment)
                return
            }
            if type == "text/plain" || type == "text/html", let data = Data(urlEncoded: body["data"].text),
                !data.isEmpty
            {
                let text = String(decoding: data, as: UTF8.self).trimmed
                if type == "text/plain" { plain.append(text) } else { html.append(text) }
            }
            for child in part["parts"].items { read(child) }
        }

        private mutating func appendFile(name: String, type: String, body: JSON, headers: [JSON], attachment: Bool) {
            let image = type.hasPrefix("image/")
            var filename = (name as NSString).lastPathComponent
            if filename.isEmpty {
                filename = image ? "Image" : "Attachment"
                if let ext = UTType(mimeType: type)?.preferredFilenameExtension { filename += "." + ext }
            }
            let remote = body["attachmentId"].text
            // Missing data is not an empty attachment. Preserve Gmail's expected size
            // so an incomplete copy cannot be forwarded as a successful download.
            let bytes = remote.isEmpty ? (body["data"].value as? String).flatMap { Data(urlEncoded: $0) } : nil
            let size = body["size"].value as? Int ?? bytes?.count ?? 0
            let contentID = headers.first { $0["name"].text.lowercased() == "content-id" }
            if image, let contentID {
                let cid = contentID["value"].text.trimmed.trimmingCharacters(in: .init(charactersIn: "<>"))
                if !cid.isEmpty { inlineIDs[files.count] = "cid:" + cid }
            }
            let inline =
                contentID != nil
                || headers.contains {
                    $0["name"].text.lowercased() == "content-disposition"
                        && $0["value"].text.lowercased().hasPrefix("inline")
                }
            let decoration =
                !attachment && image && inline
                && (filename.lowercased().matches(#"(^|[-_. ])(?:logo|pixel|spacer|tracking|signature|beacon)[\d._ -]"#)
                    || (size > 0 && size <= 160))
            files.append(
                MailPart(
                    id: remote.fallback("part-\(files.count)"), name: filename, size: size,
                    bytes: bytes,
                    contentType: type, decoration: decoration))
        }

        mutating func removeQuotesAndSignatures(from body: String) -> String? {
            guard let markup = html.first,
                plain.isEmpty || !inlineIDs.isEmpty || markup.localizedCaseInsensitiveContains("signature"),
                let parts = MailBody.htmlParts(markup)
            else { return nil }
            for (index, reference) in inlineIDs where markup.contains(reference) && !parts.unquoted.contains(reference)
            {
                files[index].decoration = true
            }
            if plain.isEmpty {
                let cleaned = MailBody.htmlText(parts.unquoted)
                return cleaned.isEmpty || cleaned == body ? nil : cleaned
            }
            guard plain.count == 1, html.count == 1, let signature = parts.signature else { return nil }
            return MailBody.removingHTMLSignature(signature, from: body)
        }
    }
}
