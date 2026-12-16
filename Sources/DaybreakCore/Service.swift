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
        case 403...404 where Service.driveHosts.contains(response.url?.host ?? ""): throw DriveError.unavailable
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
    fileprivate static let driveHosts = ["www.googleapis.com", "docs.googleapis.com", "sheets.googleapis.com"]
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
            Self.driveHosts.contains(host)
                || ["gmail.googleapis.com", "people.googleapis.com", "api.github.com", "slack.com", "api.linear.app"]
                    .contains(host),
            host != "www.googleapis.com" || url.path.hasPrefix("/drive/v3/"),
            !token.isEmpty, !token.contains(where: \.isNewline)
        else { throw Problem("Invalid service or credential.") }
        if !parameters.isEmpty || !additionalQuery.isEmpty {
            url.queryItems = parameters.map { URLQueryItem(name: $0.key, value: $0.value) } + additionalQuery
            url.percentEncodedQuery = url.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        guard let address = url.url else { throw Problem("Invalid service address.") }
        var req = URLRequest(url: address, timeoutInterval: 30)
        req.setValue(host == "api.linear.app" ? token : "Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("Daybreak-macOS", forHTTPHeaderField: "User-Agent")
        if let body {
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let result = try JSON(data: await transport.fetch(req))
        if host == "slack.com" && !result["ok"].bool {
            throw Problem("Slack declined the request (\(result["error"].text)). Check your user token and scopes.")
        }
        if host == "api.linear.app" && !result["errors"].items.isEmpty {
            throw Problem("Linear couldn’t complete this request. Check the API key and team access.")
        }
        return result
    }

    package func sync(_ source: Source, slackQuery: String = "to:me") async throws -> [Item] {
        switch source {
        case .gmail: return try await syncMail(previous: nil, known: []).items
        case .drive: return try await driveThreads(account: driveUser())
        case .github: return try await github()
        case .slack: return try await slack(slackQuery)
        case .linear: return try await linear()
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
            _ = try await deliver(draft.prepared(people: [], account: sender.email), senderName: sender.name)
        case (.drive, .drive(let file, let comment, false)):
            try await replyToDrive(file: file, comment: comment, revision: item.revision, text: text)
        case (.github, .github(let repo, let number)):
            guard Self.validRepo(repo), number > 0 else { throw Problem("Invalid issue.") }
            let result = try await request(
                "https://api.github.com/repos/\(repo)/issues/\(number)/comments", body: ["body": text])
            guard result["id"].int > 0 else { throw Problem("No comment ID returned. Check GitHub before retrying.") }
        case (.slack, .slack(let channel, let parent)):
            _ = try await request(
                "https://slack.com/api/chat.postMessage",
                body: [
                    "channel": channel, "thread_ts": parent, "text": text, "unfurl_links": false, "unfurl_media": false,
                ])
        case (.linear, .linear(let issue)):
            let query =
                "mutation Post($id: String!, $body: String!) { commentCreate(input: { issueId: $id, body: $body }) { success } }"
            let result = try await request(
                "https://api.linear.app/graphql", body: ["query": query, "variables": ["id": issue, "body": text]])
            guard result["data"]["commentCreate"]["success"].bool else { throw Problem("Couldn’t add comment.") }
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

    private func slack(_ query: String) async throws -> [Item] {
        let data = try await request(
            "https://slack.com/api/search.messages",
            parameters: [
                "query": query.trimmed.fallback("to:me"), "sort": "timestamp", "sort_dir": "desc", "count": "40",
            ])
        var grouped = [String: Item]()
        for m in data["messages"]["matches"].items.reversed() {
            let channel = try m["channel"].required("id")
            let ts = try m.required("ts")
            let link = URL(string: m["permalink"].text)
            let thread = URLComponents(string: m["permalink"].text)?.queryItems?.first { $0.name == "thread_ts" }?.value
            let parent = m["thread_ts"].text.fallback(thread ?? ts)
            let id = "slack:\(channel):\(parent)"
            let name = m["username"].text.fallback(m["user"].text).fallback("Slack")
            let text = m["text"].text.replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(
                of: "&gt;", with: ">"
            ).replacingOccurrences(of: "&amp;", with: "&")
            let channelName = m["channel"]["name"].text
            let context = channel.hasPrefix("D") ? "DM · \(name)" : "#\(channelName.fallback(channel))"
            let post = Post(name, text, at: Date(timeIntervalSince1970: Double(ts) ?? 0), id: ts)
            let title =
                grouped[id]?.title
                ?? String((text.components(separatedBy: "\n").first ?? "").prefix(65)).fallback(context)
            grouped[id] = Item(
                id: id, source: .slack, sender: name, title: title, context: context,
                posts: (grouped[id]?.posts ?? []) + [post], destination: .slack(channel: channel, timestamp: parent),
                link: link, revision: ts)
        }
        return Array(grouped.values)
    }

    private func linear() async throws -> [Item] {
        let query = """
            query Inbox {
              viewer { id assignedIssues(first: 40, orderBy: updatedAt) {
                nodes { id identifier title url description priority updatedAt createdAt
                  creator { name } state { type }
                  comments(last: 8) { nodes { id body createdAt user { id name } } }
                }
              } }
            }
            """
        let data = try await request("https://api.linear.app/graphql", body: ["query": query])
        let viewer = data["data"]["viewer"]
        let me = try viewer.required("id")
        return try viewer["assignedIssues"]["nodes"].items.compactMap { issue in
            guard !["completed", "canceled"].contains(issue["state"]["type"].text) else { return nil }
            let id = try issue.required("id")
            let title = try issue.required("title")
            let sender = issue["creator"]["name"].text.fallback("Linear")
            var posts = [Post(sender, issue["description"].text.fallback(title), at: issue["createdAt"].date)]
            for c in issue["comments"]["nodes"].items.sorted(by: { $0["createdAt"].date < $1["createdAt"].date }) {
                let mine = c["user"]["id"].text == me
                posts.append(
                    Post(
                        mine ? "You" : c["user"]["name"].text.fallback(sender), c["body"].text,
                        at: c["createdAt"].date, mine: mine, id: c["id"].text))
            }
            var item = Item(
                id: "linear:\(id)", source: .linear, sender: sender, title: title, context: issue["identifier"].text,
                posts: posts, destination: .linear(issue: id), link: URL(string: issue["url"].text),
                revision: issue["updatedAt"].text)
            if issue["priority"].int == 1 { item.priority = 4 }
            return item
        }
    }
}
