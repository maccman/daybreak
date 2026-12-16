import Foundation

package struct DocumentTab: Sendable {
    package let title: String
    package let text: String

    // Paragraphs can contain several runs. Preserve paragraph boundaries and flatten tables as TSV.
    private static func read(_ body: JSON) -> String {
        var text = ""
        for block in body["content"].items {
            for element in block["paragraph"]["elements"].items {
                text += element["textRun"]["content"].text
            }
            for row in block["table"]["tableRows"].items {
                text += row["tableCells"].items.map { read($0).trimmed }.joined(separator: "\t") + "\n"
            }
            if block["tableOfContents"].value != nil { text += read(block["tableOfContents"]) }
        }
        return text
    }

    static func tabs(_ tabs: [JSON]) -> [DocumentTab] {
        tabs.flatMap { tab in
            let body = read(tab["documentTab"]["body"])
            return [DocumentTab(title: tab["title"].text.fallback("Document"), text: body)]
                + Self.tabs(tab["childTabs"].items)
        }
    }
}

package struct SheetTab: Sendable, Equatable {
    package let title: String
    package let range: String

    package static func parseTSV(_ content: String) throws -> [[String]] {
        guard content.utf8.count <= 500_000 else { throw Problem("Paste up to 500 KB of content.") }
        let lines = content.split(maxSplits: 1000, omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        guard lines.count <= 1000 else { throw Problem("Paste up to 1,000 rows.") }
        return try lines.map { line in
            let values = line.split(separator: "\t", maxSplits: 26, omittingEmptySubsequences: false)
            guard values.count <= 26 else { throw Problem("Paste up to 26 columns.") }
            return values.map(String.init)
        }
    }

    init?(_ sheet: JSON) {
        let properties = sheet["properties"]
        let name = properties["title"].text
        let grid = properties["gridProperties"]
        let rows = min(100, grid["rowCount"].int)
        let columns = min(26, grid["columnCount"].int)
        guard !name.isEmpty, properties["sheetType"].text == "GRID", !properties["hidden"].bool,
            rows > 0, columns > 0
        else { return nil }
        title = name
        let last = UnicodeScalar(64 + columns)!
        range = "'\(name.replacingOccurrences(of: "'", with: "''"))'!A1:\(last)\(rows)"
    }
}

package struct CreatedFile: Sendable {
    package let file: DriveFile
    package var warning: String?
}

extension Service {
    private static let docs = "https://docs.googleapis.com/v1/documents"
    private static let sheets = "https://sheets.googleapis.com/v4/spreadsheets"

    package func documentTabs(_ id: String) async throws -> [DocumentTab] {
        guard DriveFile.valid(id) else { throw Problem("Invalid document ID.") }
        let response = try await request(
            Self.docs + "/" + id,
            parameters: [
                "includeTabsContent": "true", "fields": "documentId,tabs(title,documentTab(body),childTabs)",
            ])
        guard response["documentId"].text == id else { throw Problem("Google returned a different document.") }
        let tabs = DocumentTab.tabs(response["tabs"].items)
        guard !tabs.isEmpty else { throw Problem("No document tabs to preview.") }
        return tabs
    }

    package func sheetTabs(_ id: String) async throws -> [SheetTab] {
        guard DriveFile.valid(id) else { throw Problem("Invalid spreadsheet ID.") }
        let response = try await request(
            Self.sheets + "/" + id,
            parameters: [
                "fields":
                    "spreadsheetId,sheets(properties(title,sheetType,hidden,gridProperties(rowCount,columnCount)))"
            ])
        guard response["spreadsheetId"].text == id else { throw Problem("Google returned a different spreadsheet.") }
        let tabs = response["sheets"].items.compactMap(SheetTab.init)
        guard !tabs.isEmpty else { throw Problem("No visible grid sheets to preview.") }
        return tabs
    }

    package func sheetRows(_ id: String, tab: SheetTab) async throws -> [[String]] {
        guard DriveFile.valid(id) else { throw Problem("Invalid spreadsheet ID.") }
        let response = try await request(
            Self.sheets + "/" + id + "/values:batchGet",
            parameters: [
                "ranges": tab.range, "majorDimension": "ROWS", "valueRenderOption": "FORMATTED_VALUE",
            ])
        guard response["spreadsheetId"].text == id, let range = response["valueRanges"].items.first else {
            throw Problem("Google couldn’t return the requested sheet.")
        }
        return range["values"].items.prefix(100).map { $0.items.prefix(26).map(\.text) }
    }

    package func createFile(kind: DriveFile.Kind, title: String, content: String) async throws -> CreatedFile {
        guard !title.trimmed.isEmpty, title.utf8.count <= 500, content.utf8.count <= 500_000 else {
            throw Problem("Use a short file name and up to 500 KB of content.")
        }
        let name = title.trimmed
        switch kind {
        case .doc:
            let response = try await request(Self.docs, parameters: ["fields": "documentId"], body: ["title": name])
            let file = try DriveFile(id: response.required("documentId"), name: name, kind: .doc)
            if !content.isEmpty {
                do {
                    let insert: [String: Any] = ["text": content, "location": ["index": 1]]
                    _ = try await request(
                        Self.docs + "/\(file.id):batchUpdate",
                        body: ["requests": [["insertText": insert]]])
                } catch {
                    // The file already exists. Don't turn a failed insert into a second creation.
                    return CreatedFile(
                        file: file,
                        warning:
                            "Document created. Check its contents in Google Docs. Daybreak couldn’t confirm the text was added."
                    )
                }
            }
            return CreatedFile(file: file)
        case .sheet:
            var body: [String: Any] = ["properties": ["title": name]]
            if !content.isEmpty {
                let rows = try SheetTab.parseTSV(content).map { values in
                    // Literal strings only, including cells that begin with '='.
                    ["values": values.map { ["userEnteredValue": ["stringValue": $0]] }]
                }
                body["sheets"] = [["data": [["rowData": rows]]]]
            }
            let response = try await request(Self.sheets, parameters: ["fields": "spreadsheetId"], body: body)
            let file = try DriveFile(id: response.required("spreadsheetId"), name: name, kind: .sheet)
            return CreatedFile(file: file)
        default:
            throw Problem("Choose Google Docs or Google Sheets.")
        }
    }
}

extension TrackedEntry {
    /// Export the addressed request, never the message, outcome, or a private reminder.
    package static func spreadsheet(_ entries: [TrackedEntry]) -> String? {
        let rows = entries.filter { !$0.request.privateOnly }.map { entry in
            let ask = entry.request.ask
            return [ask.title, ask.owner, ask.due ?? "", entry.request.status.rawValue]
                .map(\.singleLine).joined(separator: "\t")
        }
        guard !rows.isEmpty else { return nil }
        return (["Request\tOwner\tDue\tStatus"] + rows).joined(separator: "\n")
    }
}
