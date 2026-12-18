import Foundation

package struct Problem: LocalizedError, Sendable {
    package let errorDescription: String?
    package init(_ description: String) { errorDescription = description }
}

package enum SyncFailure: LocalizedError, Sendable {
    case signIn
    case gmailAPIDisabled(project: UInt64?)
    case throttle(TimeInterval)

    package var errorDescription: String? {
        switch self {
        case .signIn: "Access expired or was denied. Reconnect in Settings → Connections."
        case .gmailAPIDisabled(let project?):
            "Enable the Gmail API in Google Cloud project \(project), then wait a few minutes and try again."
        case .gmailAPIDisabled(nil):
            "Enable the Gmail API in the OAuth client’s Google Cloud project, then wait a few minutes and try again."
        case .throttle: "Rate limit reached. Daybreak will wait before retrying."
        }
    }

    package var gmailSetupURL: URL? {
        guard case .gmailAPIDisabled(let project) = self else { return nil }
        let base = "https://console.cloud.google.com/apis/library/gmail.googleapis.com"
        return URL(string: base + (project.map { "?project=\($0)" } ?? ""))
    }
}

package struct SyncRetry: Sendable {
    package var attempts = 0
    package var retryAt: Date?
    package var blockedUntil: Date?
    package var offline = false
    package init() {}
    package mutating func failed(_ error: Error, now: Date, jitter: Double = .random(in: 0...5)) {
        attempts += 1
        blockedUntil = nil
        offline = (error as? URLError)?.code == .notConnectedToInternet
        var delay = min(900, 30 * pow(2.0, Double(min(attempts - 1, 5))))
        if let problem = error as? SyncFailure {
            switch problem {
            case .signIn, .gmailAPIDisabled:
                retryAt = nil
                return
            case .throttle(let seconds):
                delay = max(delay, seconds)
                blockedUntil = now.addingTimeInterval(seconds)
            }
        }
        retryAt = now.addingTimeInterval(delay + jitter)
    }
}

private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

package struct Transport: Sendable {
    package var fetch: @Sendable (URLRequest) async throws -> Data
    package init(fetch: @escaping @Sendable (URLRequest) async throws -> Data) { self.fetch = fetch }
    private static let session = URLSession(configuration: .ephemeral, delegate: NoRedirects(), delegateQueue: nil)
    package static let live = Transport { request in
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw Problem("Invalid response.") }
        return try checked(data, response: response)
    }

    static func checked(_ data: Data, response: HTTPURLResponse) throws -> Data {
        switch response.statusCode {
        case 200..<300: return data
        case 400 where response.url?.host == "oauth2.googleapis.com": throw SyncFailure.signIn
        case 403 where String(decoding: data, as: UTF8.self).lowercased().contains("ratelimitexceeded"):
            throw SyncFailure.throttle(60)
        case 403 where response.url?.host == "gmail.googleapis.com":
            throw GoogleAccess.gmailForbidden(data)
        case 401, 403: throw SyncFailure.signIn
        case 404 where response.url?.host == "gmail.googleapis.com": throw MailError.missing
        case 429:
            throw SyncFailure.throttle(TimeInterval(response.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 60)
        default: throw Problem("The service returned HTTP \(response.statusCode). Check your connection settings.")
        }
    }

    static let decisions = Transport { request in
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw DecisionError.invalid }
        guard (200..<300).contains(response.statusCode) else { throw DecisionError.http(response.statusCode) }
        return data
    }
}

struct JSON {
    let value: Any?
    init(_ value: Any?) { self.value = value }
    init(data: Data) throws { value = try JSONSerialization.jsonObject(with: data) }
    subscript(key: String) -> JSON { JSON((value as? [String: Any])?[key]) }
    var items: [JSON] { (value as? [Any] ?? []).map(JSON.init) }
    var text: String { value as? String ?? "" }
    var bool: Bool { value as? Bool ?? false }
    var int: Int { value as? Int ?? 0 }
    var date: Date {
        let parser = ISO8601DateFormatter()
        parser.formatOptions.insert(.withFractionalSeconds)
        return parser.date(from: text) ?? ISO8601DateFormatter().date(from: text) ?? .distantPast
    }
    func required(_ field: String) throws -> String {
        let s = self[field].text
        guard !s.isEmpty else { throw Problem("Missing \(field) in response.") }
        return s
    }
}

extension String {
    package var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    func fallback(_ other: String) -> String { isEmpty ? other : self }
    func matches(_ pattern: String) -> Bool { range(of: pattern, options: .regularExpression) != nil }
}

package struct Service: Sendable {
    let token: String
    let transport: Transport
    package init(token: String, transport: Transport = .live) {
        self.token = token
        self.transport = transport
    }

    func request(
        _ endpoint: String, parameters: [String: String] = [:], additionalQuery: [URLQueryItem] = [],
        body: [String: Any]? = nil
    ) async throws
        -> JSON
    {
        guard var url = URLComponents(string: endpoint), url.scheme == "https", let host = url.host,
            ["gmail.googleapis.com", "people.googleapis.com", "api.github.com"].contains(host),
            !token.isEmpty, !token.contains(where: \.isNewline)
        else { throw Problem("Invalid service or credential.") }
        if !parameters.isEmpty || !additionalQuery.isEmpty {
            url.queryItems = parameters.map { URLQueryItem(name: $0.key, value: $0.value) } + additionalQuery
            // Google decodes a literal plus as a space, including in addresses and page tokens.
            if host == "gmail.googleapis.com", let query = url.percentEncodedQuery {
                url.percentEncodedQuery = query.replacingOccurrences(of: "+", with: "%2B")
            }
        }
        guard let address = url.url else { throw Problem("Invalid service address.") }
        var req = URLRequest(url: address, timeoutInterval: 30)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("Daybreak-macOS", forHTTPHeaderField: "User-Agent")
        if let body {
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        return try JSON(data: await transport.fetch(req))
    }

    package func sync(_ source: Source) async throws -> [Item] {
        switch source {
        case .gmail: return try await syncMail(previous: nil, known: []).items
        case .github: return try await github()
        default: throw Problem("Agents use the local CLI.")
        }
    }

    package func reply(to item: Item, text: String) async throws {
        guard !text.trimmed.isEmpty else { throw Problem("The draft is empty.") }
        switch (item.source, item.destination) {
        case (.gmail, .gmail(let thread, let to, let id, let subject)):
            var draft = try Self.mail(to: to, id: id, subject: subject, text: text)
            draft.thread = thread
            let sender = try await mailSender(account: item.mailAccount)
            let names = item.authenticatedName(for: draft.to).map { [draft.to: $0] } ?? [:]
            _ = try await deliver(
                draft.prepared(people: [], account: sender.email), senderName: sender.name, toNames: names)
        case (.github, .github(let repo, let number)):
            guard Self.validRepo(repo), number > 0 else { throw Problem("Invalid issue.") }
            let result = try await request(
                "https://api.github.com/repos/\(repo)/issues/\(number)/comments", body: ["body": text])
            guard result["id"].int > 0 else { throw Problem("No comment ID returned. Check GitHub before retrying.") }
        default: throw Problem("This item has no valid reply destination.")
        }
    }

    private static func validRepo(_ name: String) -> Bool {
        name.matches(#"^[a-zA-Z0-9_-]+/[a-zA-Z0-9_][a-zA-Z0-9_.-]*$"#)
    }

    private func github() async throws -> [Item] {
        let result = try await request("https://api.github.com/notifications", parameters: ["per_page": "25"])
        var items: [Item] = []
        for note in result.items {
            try Task.checkCancellation()
            let subject = note["subject"]
            let repo = note["repository"]["full_name"].text
            guard ["PullRequest", "Issue"].contains(subject["type"].text), Self.validRepo(repo),
                let number = Int(URL(string: subject["url"].text)?.lastPathComponent ?? ""), number > 0
            else { continue }
            let reason = note["reason"].text
            let title = subject["title"].text
            let context = "\(repo) #\(number)"
            var author = String(repo.split(separator: "/")[0])
            var posts = [
                Post(
                    author, reason.replacingOccurrences(of: "_", with: " ").capitalized + " · " + title,
                    at: note["updated_at"].date)
            ]
            let base = "https://api.github.com/repos/\(repo)/issues/\(number)"
            if let issue = try? await request(base) {
                author = issue["user"]["login"].text.fallback(author)
                posts = [Post(author, issue["body"].text.fallback(title), at: issue["created_at"].date)]
                if issue["comments"].int > 0 {
                    let page = (issue["comments"].int + 29) / 30
                    if let comments = try? await request(base + "/comments", parameters: ["page": String(page)]) {
                        for c in comments.items.suffix(8) {
                            author = c["user"]["login"].text.fallback(author)
                            posts.append(Post(author, c["body"].text, at: c["created_at"].date))
                        }
                    }
                }
            }
            let kind = subject["type"].text == "Issue" ? "issues" : "pull"
            var item = Item(
                id: "github:\(context)", source: .github, sender: author, title: title, context: context,
                posts: posts, destination: .github(repo: repo, number: number),
                link: URL(string: "https://github.com/\(repo)/\(kind)/\(number)"), revision: note["updated_at"].text)
            if ["review_requested", "mention", "assign", "team_mention"].contains(reason) { item.priority = 4 }
            items.append(item)
        }
        return items
    }
}
