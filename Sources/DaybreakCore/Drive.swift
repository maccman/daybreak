import Foundation

package enum DriveError: LocalizedError {
    case unavailable
    case changed

    package var errorDescription: String? {
        switch self {
        case .unavailable:
            "Google couldn’t open this file. Check access for the connected account and enable the required Google API."
        case .changed:
            "This comment changed or was resolved. Sync and review it before replying."
        }
    }
}

package struct DriveAccount: Codable, Equatable, Sendable {
    package let email: String
    package let permissionID: String
    package let canCreate: Bool
    package let allFiles: Bool

    package func canReply(to item: Item) -> Bool {
        guard case .drive(let file, _, false) = item.destination else { return false }
        return file.canComment && (allFiles || (canCreate && file.appAuthorized))
    }
}

package struct DriveFile: Identifiable, Codable, Equatable, Sendable {
    package enum Kind: String, Codable, Sendable {
        case doc = "Google Docs"
        case sheet = "Google Sheets"
        case folder = "Folder"
        case other = "Google Drive"

        var mime: String {
            switch self {
            case .doc: "application/vnd.google-apps.document"
            case .sheet: "application/vnd.google-apps.spreadsheet"
            case .folder: "application/vnd.google-apps.folder"
            case .other: ""
            }
        }
    }

    package let id: String
    package let name: String
    package let kind: Kind
    package var modified: Date?
    package var owner: String?
    package var starred = false
    package var canComment = false
    var appAuthorized = false
    private var resourceKey: String?

    static func valid(_ id: String) -> Bool {
        id.utf8.count <= 512 && id.wholeMatch(of: /[a-zA-Z0-9_-]+/) != nil
    }

    init(id: String, name: String, kind: Kind) throws {
        guard Self.valid(id), !name.trimmed.isEmpty else { throw Problem("Invalid Google Drive file.") }
        self.id = id
        self.name = name
        self.kind = kind
    }

    static let fields =
        "id,name,mimeType,modifiedTime,owners(displayName),starred,capabilities(canComment),isAppAuthorized,resourceKey"

    init(_ file: JSON) throws {
        let mime = try file.required("mimeType")
        let kind = [Kind.doc, .sheet, .folder].first { $0.mime == mime } ?? .other
        try self.init(id: file.required("id"), name: file.required("name"), kind: kind)
        if !file["modifiedTime"].text.isEmpty { modified = file["modifiedTime"].date }
        owner = file["owners"].items.first?["displayName"].text
        starred = file["starred"].bool
        canComment = file["capabilities"]["canComment"].bool
        appAuthorized = file["isAppAuthorized"].bool
        if Self.valid(file["resourceKey"].text) { resourceKey = file["resourceKey"].text }
    }

    // Build destinations from validated provider IDs. Never use a sender's link for an API request.
    package func url(comment: String? = nil) -> URL? {
        guard Self.valid(id) else { return nil }
        let path =
            switch kind {
            case .doc: "docs.google.com/document/d/\(id)/edit"
            case .sheet: "docs.google.com/spreadsheets/d/\(id)/edit"
            case .folder: "drive.google.com/drive/folders/\(id)"
            case .other: "drive.google.com/open?id=\(id)"
            }
        var address = URLComponents(string: "https://" + path)
        var query = address?.queryItems ?? []
        if let resourceKey { query.append(URLQueryItem(name: "resourcekey", value: resourceKey)) }
        if let comment, Self.valid(comment) { query.append(URLQueryItem(name: "disco", value: comment)) }
        if !query.isEmpty { address?.queryItems = query }
        return address?.url
    }

    package static func linkedID(_ url: URL) -> String? {
        guard url.scheme == "https", url.user == nil, url.password == nil, url.port == nil else { return nil }
        let path = url.path()
        let id: String?
        switch url.host()?.lowercased() {
        case "docs.google.com":
            id = path.firstMatch(of: /^\/(?:document|spreadsheets)\/(?:u\/\d+\/)?d\/([\w-]+)(?:\/|$)/).map {
                String($0.1)
            }
        case "drive.google.com":
            if path == "/open" {
                id =
                    URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "id" }?
                    .value
            } else {
                id = path.firstMatch(of: /^\/(?:file\/d|drive\/(?:u\/\d+\/)?folders)\/([\w-]+)(?:\/|$)/).map {
                    String($0.1)
                }
            }
        default: return nil
        }
        guard let id, valid(id) else { return nil }
        return id
    }
}

package struct DriveQuery: Equatable, Sendable {
    package enum Scope: String, CaseIterable, Sendable {
        case recent = "Recent"
        case shared = "Shared with me"
        case starred = "Starred"
    }
    package var scope = Scope.recent
    package var text = ""
    package var kind: DriveFile.Kind?
    package var parent: String?
    package var page: String?
    package init() {}

    func filter(sync: Bool) throws -> String {
        var parts = ["trashed = false"]
        if sync {
            parts.append("mimeType != '\(DriveFile.Kind.folder.mime)'")
            parts.append("mimeType != 'application/vnd.google-apps.shortcut'")
        } else if let parent {
            guard DriveFile.valid(parent) else { throw Problem("Invalid Drive folder.") }
            parts.append("'\(parent)' in parents")
        } else {
            switch scope {
            case .recent: break
            case .shared: parts.append("sharedWithMe")
            case .starred: parts.append("starred = true")
            }
        }
        if let kind { parts.append("mimeType = '\(kind.mime)'") }
        if !text.trimmed.isEmpty {
            let literal = text.trimmed.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(
                of: "'", with: "\\'")
            parts.append("name contains '\(literal)'")
        }
        return parts.joined(separator: " and ")
    }
}

package struct DrivePage: Sendable {
    package let files: [DriveFile]
    package let next: String?
}

extension Service {
    private static let drive = "https://www.googleapis.com/drive/v3"

    package func driveUser(previous: DriveAccount? = nil, scopes: Set<String> = []) async throws -> DriveAccount {
        let response = try await request(
            Self.drive + "/about", parameters: ["fields": "user(emailAddress,permissionId)"])
        let user = response["user"]
        let id = try user.required("permissionId")
        guard previous == nil || previous?.permissionID == id else {
            throw Problem("Choose the same Google Drive account or disconnect the previous one first.")
        }
        let allFiles = scopes.contains(GoogleAccess.drive)
        return DriveAccount(
            email: try Address.email(user.required("emailAddress")), permissionID: id,
            canCreate: allFiles || scopes.contains(GoogleAccess.driveFile), allFiles: allFiles)
    }

    package func driveFiles(_ query: DriveQuery, sync: Bool = false) async throws -> DrivePage {
        var parameters = [
            "q": try query.filter(sync: sync), "spaces": "drive", "orderBy": "modifiedTime desc",
            "pageSize": sync ? "20" : "50", "includeItemsFromAllDrives": "true", "supportsAllDrives": "true",
            "fields": "nextPageToken,files(\(DriveFile.fields))",
        ]
        parameters["pageToken"] = query.page
        let result = try await request(Self.drive + "/files", parameters: parameters)
        let files = try result["files"].items.map(DriveFile.init)
        let next = result["nextPageToken"].text
        return DrivePage(files: files, next: next.isEmpty || next == query.page ? nil : next)
    }

    package func driveFile(_ id: String) async throws -> DriveFile {
        guard DriveFile.valid(id) else { throw Problem("Invalid file ID.") }
        let result = try await request(
            Self.drive + "/files/" + id,
            parameters: [
                "fields": DriveFile.fields, "supportsAllDrives": "true",
            ])
        let file = try DriveFile(result)
        guard file.id == id else { throw Problem("Google returned a different file.") }
        return file
    }

    private static let messageFields =
        "id,content,deleted,createdTime,modifiedTime,author(displayName,me),mentionedEmailAddresses"
    private static let commentFields =
        "\(messageFields),resolved,quotedFileContent(value),replies(\(messageFields),action)"

    package func driveThread(_ item: Item, account: DriveAccount) async throws -> Item {
        guard case .drive(let file, let comment, _) = item.destination, DriveFile.valid(comment) else {
            throw Problem("Invalid Drive comment.")
        }
        let current = try await driveFile(file.id)
        let response = try await request(
            Self.drive + "/files/\(file.id)/comments/\(comment)",
            parameters: ["fields": Self.commentFields])
        guard let updated = current.thread(response, email: account.email), updated.id == item.id else {
            throw DriveError.unavailable
        }
        return updated
    }

    package func driveThreads(account: DriveAccount, now: Date = .now) async throws -> [Item] {
        let page = try await driveFiles(DriveQuery(), sync: true)
        let since = ISO8601DateFormatter().string(from: now.addingTimeInterval(-30 * 86400))
        var items: [Item] = []
        var skipped = 0
        for file in page.files {
            try Task.checkCancellation()
            do {
                let result = try await request(
                    Self.drive + "/files/\(file.id)/comments",
                    parameters: [
                        "fields": "comments(\(Self.commentFields))",
                        "pageSize": "50", "startModifiedTime": since,
                    ])
                for comment in result["comments"].items {
                    if let thread = file.thread(comment, email: account.email) { items.append(thread) }
                }
            } catch DriveError.unavailable {
                // Losing access to one file between listing and fetching shouldn't block the other files.
                skipped += 1
            }
        }
        if skipped > 0, skipped == page.files.count { throw DriveError.unavailable }
        return items
    }

    func replyToDrive(file: DriveFile, comment: String, revision: String, text: String) async throws {
        guard DriveFile.valid(file.id), DriveFile.valid(comment), file.canComment, !revision.isEmpty else {
            throw Problem("Invalid Drive comment or insufficient permission.")
        }
        let endpoint = Self.drive + "/files/\(file.id)/comments/\(comment)"
        let current = try await request(endpoint, parameters: ["fields": "id,deleted,resolved,modifiedTime"])
        guard current["id"].text == comment, !current["deleted"].bool, !current["resolved"].bool,
            current["modifiedTime"].text == revision
        else { throw DriveError.changed }
        try Task.checkCancellation()
        let result = try await request(endpoint + "/replies", parameters: ["fields": "id"], body: ["content": text])
        guard DriveFile.valid(result["id"].text) else { throw Problem("Check Drive before retrying this reply.") }
    }
}

extension DriveFile {
    fileprivate func thread(_ comment: JSON, email: String) -> Item? {
        let commentID = comment["id"].text
        let modified = comment["modifiedTime"].date
        guard Self.valid(commentID), !comment["deleted"].bool, modified != .distantPast else { return nil }
        var posts: [Post] = []
        var mentioned = false
        for message in [comment] + comment["replies"].items where !message["deleted"].bool {
            let messageID = message["id"].text
            guard Self.valid(messageID) else { continue }
            let author = message["author"]
            let mine = author["me"].bool
            var text = message["content"].text
            if text.isEmpty {
                switch message["action"].text {
                case "resolve": text = "Resolved this comment"
                case "reopen": text = "Reopened this comment"
                default: continue
                }
            }
            if messageID == commentID {
                let quote = comment["quotedFileContent"]["value"].text
                if !quote.isEmpty { text = "“\(String(quote.prefix(500)))”\n\n" + text }
            }
            if !mine && message["mentionedEmailAddresses"].items.contains(where: { $0.text.lowercased() == email }) {
                mentioned = true
            }
            posts.append(
                Post(
                    mine ? "You" : author["displayName"].text.fallback("Anonymous"), text,
                    at: message["createdTime"].date, mine: mine, id: messageID))
        }
        guard let last = posts.last, posts.first?.id == commentID else { return nil }
        posts[posts.count - 1].date = modified
        var item = Item(
            id: "drive:\(id):\(commentID)", source: .drive, sender: last.author, title: name,
            context: kind.rawValue + (mentioned ? " · Mentioned you" : " · Comment"), posts: posts,
            destination: .drive(file: self, comment: commentID, resolved: comment["resolved"].bool),
            link: url(comment: commentID), revision: comment["modifiedTime"].text)
        item.unread = !last.mine
        if mentioned && !last.mine { item.priority = 4 }
        return item
    }
}

extension Item {
    package var driveResolved: Bool {
        if case .drive(_, _, true) = destination { return true }
        return false
    }
}
