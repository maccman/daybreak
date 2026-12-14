import Foundation

extension Data {
    package var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

extension Service {
    static let google = "https://gmail.googleapis.com/gmail/v1/users/me"

    func gmail() async throws -> [Item] {
        let response = try await request(
            Self.google + "/threads", parameters: ["labelIds": "INBOX", "maxResults": "25"])
        return try await withThrowingTaskGroup(of: Item?.self) { group in
            var items: [Item] = []
            for (index, entry) in response["threads"].items.enumerated() {
                if index >= 4, let next = try await group.next(), let item = next { items.append(item) }
                let id = try entry.required("id")
                guard id.matches(#"^[a-zA-Z0-9_-]+$"#) else { continue }
                group.addTask {
                    let thread = try await request(Self.google + "/threads/" + id)
                    return Self.parseThread(thread, id: id)
                }
            }
            for try await item in group { if let item { items.append(item) } }
            return items
        }
    }

    static func parseThread(_ thread: JSON, id: String) -> Item? {
        var posts = [Post]()
        var subject = ""
        var recipient = ""
        var sender = ""
        var messageID = ""
        for message in thread["messages"].items {
            let labels = message["labelIds"].items.map(\.text)
            guard !labels.contains("DRAFT") else { continue }
            let payload = message["payload"]
            func header(_ field: String) -> String {
                payload["headers"].items.first { $0["name"].text.lowercased() == field }?["value"].text.trimmed ?? ""
            }
            let from = header("from")
            let mine = labels.contains("SENT")
            let name = from.components(separatedBy: "<").first?.replacingOccurrences(of: "\"", with: "").trimmed ?? ""
            if !mine {
                sender = name.fallback(from)
                let address = header("reply-to").fallback(from)
                recipient = address.components(separatedBy: "<").last?.components(separatedBy: ">").first?.trimmed ?? ""
            }
            subject = header("subject")
            messageID = header("message-id")
            let text = plainText(payload) ?? message["snippet"].text
            posts.append(
                Post(
                    mine ? "You" : name.fallback(from), text,
                    at: Date(timeIntervalSince1970: (Double(message["internalDate"].text) ?? 0) / 1000),
                    mine: mine, id: message["id"].text))
        }
        guard !posts.isEmpty, !recipient.isEmpty else { return nil }
        return Item(
            id: "gmail:\(id)", source: .gmail, sender: sender, title: subject.fallback("(No subject)"),
            posts: Array(posts.suffix(15)),
            destination: .gmail(thread: id, to: recipient, messageID: messageID, subject: subject),
            link: URL(string: "https://mail.google.com/mail/u/0/#inbox/\(id)"), revision: posts.last?.id ?? id)
    }

    private static func plainText(_ p: JSON) -> String? {
        if p["mimeType"].text == "text/plain" && p["filename"].text.isEmpty {
            var encoded = p["body"]["data"].text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(
                of: "_", with: "/")
            encoded += String(repeating: "=", count: (4 - encoded.count % 4) % 4)
            if !encoded.isEmpty, let bytes = Data(base64Encoded: encoded) {
                return String(data: bytes, encoding: .utf8)?.trimmed
            }
        }
        for part in p["parts"].items {
            if let text = plainText(part) { return text }
        }
        return nil
    }

    static func mail(to: String, id: String, subject: String, text: String) throws -> String {
        guard to.matches(#"^[^\s<>,;:@"]+@[a-zA-Z0-9.-]+$"#), !to.contains(where: \.isNewline),
            id.matches(#"^<[^<>\s]+>$"#), !id.contains(where: \.isNewline)
        else {
            throw Problem("Can’t verify the reply address or Message-ID. Reply in Gmail instead.")
        }
        let title = subject.lowercased().hasPrefix("re:") ? subject : "Re: " + subject
        var chunks = [String]()
        var chunk = ""
        for scalar in title.unicodeScalars {
            if chunk.utf8.count + scalar.utf8.count > 42 {
                chunks.append(chunk)
                chunk = ""
            }
            chunk.unicodeScalars.append(scalar)
        }
        chunks.append(chunk)
        let encoded = chunks.map { "=?UTF-8?B?\(Data($0.utf8).base64EncodedString())?=" }.joined(separator: "\r\n ")
        let body = Data(text.utf8).base64EncodedString(options: [
            .lineLength76Characters, .endLineWithCarriageReturn, .endLineWithLineFeed,
        ])
        let raw = [
            "To: \(to)", "Subject: \(encoded)", "In-Reply-To: \(id)", "References: \(id)", "MIME-Version: 1.0",
            "Content-Type: text/plain; charset=UTF-8", "Content-Transfer-Encoding: base64", "", body,
        ].joined(separator: "\r\n")
        return Data(raw.utf8).base64URL
    }
}
