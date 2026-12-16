import Foundation
import Testing

@testable import DaybreakCore

@Test func driveDocReadsRunsTablesAndChildTabs() async throws {
    let service = Service(
        token: "token",
        transport: Transport { request in
            #expect(request.url?.host == "docs.googleapis.com")
            #expect(request.url?.path == "/v1/documents/doc-1")
            #expect(request.url?.query?.contains("includeTabsContent=true") == true)
            return Data(
                #"""
                {"documentId":"doc-1","tabs":[{"title":"One","documentTab":{"body":{"content":[
                {"paragraph":{"elements":[{"textRun":{"content":"Hel"}},{"textRun":{"content":"lo\n"}}]}},
                {"table":{"tableRows":[{"tableCells":[
                {"content":[{"paragraph":{"elements":[{"textRun":{"content":"A\n"}}]}}]},
                {"content":[{"paragraph":{"elements":[{"textRun":{"content":"B\n"}}]}}]}]}]}}
                ]}},"childTabs":[{"title":"Child","documentTab":{"body":{"content":[]}}}]},{"title":"Two"}]}
                """#.utf8)
        })
    let tabs = try await service.documentTabs("doc-1")
    #expect(tabs.map(\.title) == ["One", "Child", "Two"])
    #expect(tabs.first?.text == "Hello\nA\tB\n")
    await #expect(throws: Problem.self) { try await service.documentTabs("foo/../escape") }
}

@Test func driveSheetUsesBoundedQuotedRangeAndFormattedValues() async throws {
    let service = Service(
        token: "token",
        transport: Transport { request in
            #expect(request.url?.host == "sheets.googleapis.com")
            if request.url?.path == "/v4/spreadsheets/s_1" {
                return Data(
                    """
                    {"spreadsheetId":"s_1","sheets":[
                    {"properties":{"title":"Secret","sheetType":"GRID","hidden":true,"gridProperties":{"rowCount":1,"columnCount":1}}},
                    {"properties":{"title":"Sam's + team","sheetType":"GRID","gridProperties":{"rowCount":10000,"columnCount":80}}},
                    {"properties":{"title":"Short","sheetType":"GRID","gridProperties":{"rowCount":5,"columnCount":2}}}]}
                    """.utf8)
            }
            #expect(request.url?.path == "/v4/spreadsheets/s_1/values:batchGet")
            let params = URLComponents(url: try #require(request.url), resolvingAgainstBaseURL: false)?.queryItems ?? []
            #expect(params.contains(URLQueryItem(name: "ranges", value: "'Sam''s + team'!A1:Z100")))
            #expect(params.contains(URLQueryItem(name: "valueRenderOption", value: "FORMATTED_VALUE")))
            return Data(#"{"spreadsheetId":"s_1","valueRanges":[{"values":[["Total","$10.00"],[],["Jan"]]}]}"#.utf8)
        })
    let tabs = try await service.sheetTabs("s_1")
    try #require(tabs.count == 2)
    #expect(tabs[1].range == "'Short'!A1:B5")
    let values = try await service.sheetRows("s_1", tab: tabs[0])
    #expect(values == [["Total", "$10.00"], [], ["Jan"]])
}

@Test func driveCreateDocKeepsTheFileOnInsertFailure() async throws {
    for fail in [false, true] {
        let service = Service(
            token: "t",
            transport: Transport { request in
                #expect(request.httpMethod == "POST")
                #expect(request.url?.host == "docs.googleapis.com")
                let json = try JSON(data: #require(request.httpBody))
                if request.url?.path == "/v1/documents" {
                    #expect(json["title"].text == "Project")
                    return Data(#"{"documentId":"newDoc"}"#.utf8)
                }
                #expect(request.url?.path == "/v1/documents/newDoc:batchUpdate")
                let insert = try #require(json["requests"].items.first)["insertText"]
                #expect(insert["location"]["index"].int == 1)
                #expect(insert["text"].text == "Plan\n🚲")
                if fail { throw URLError(.timedOut) }
                return Data("{}".utf8)
            })
        let result = try await service.createFile(kind: .doc, title: " Project ", content: "Plan\n🚲")
        #expect(result.file.id == "newDoc" && result.file.kind == .doc)
        #expect((result.warning != nil) == fail)
    }
}

@Test func driveCreateSheetUsesLiteralCells() async throws {
    let service = Service(
        token: "t",
        transport: Transport { request in
            #expect(request.httpMethod == "POST")
            #expect(request.url?.host == "sheets.googleapis.com")
            #expect(request.url?.path == "/v4/spreadsheets")
            let json = try JSON(data: #require(request.httpBody))
            #expect(json["properties"]["title"].text == "Budget")
            let sheet = try #require(json["sheets"].items.first)
            let grid = try #require(sheet["data"].items.first)
            let rows = grid["rowData"].items.map { row in
                row["values"].items.map { $0["userEnteredValue"]["stringValue"].text }
            }
            #expect(rows == [["Item", "", "Total"], ["001", "", "=1+2"]])
            return Data(#"{"spreadsheetId":"newSheet"}"#.utf8)
        })
    let result = try await service.createFile(kind: .sheet, title: "Budget", content: "Item\t\tTotal\r\n001\t\t=1+2")
    #expect(result.file.url()?.absoluteString == "https://docs.google.com/spreadsheets/d/newSheet/edit")
    await #expect(throws: Problem.self) {
        try await service.createFile(kind: .sheet, title: "Budget", content: String(repeating: "\t", count: 30))
    }
}

@Test func driveRequestExportOmitsPrivateRemindersAndMessages() throws {
    let entry = try #require(Samples.make().flatMap(\.trackedEntries).first)
    var reminder = entry.request
    reminder.privateOnly = true
    let privateRow = TrackedEntry(
        itemID: entry.itemID, section: .waiting, request: reminder,
        title: "Secret", detail: "Private", person: entry.person, date: .now)
    #expect(TrackedEntry.spreadsheet([privateRow]) == nil)
    let exposed = TrackedEntry(
        itemID: entry.itemID, section: .waiting, request: entry.request,
        title: entry.title, detail: "Confidential response", person: entry.person, date: .now)
    let tsv = try #require(TrackedEntry.spreadsheet([privateRow, exposed]))
    #expect(tsv.split(separator: "\n").count == 2)
    #expect(tsv.contains(entry.request.ask.owner) && tsv.contains(entry.request.ask.title))
    #expect(!tsv.contains("Confidential response") && !tsv.contains("Private"))
}

@Test func sheetPreviewMatchesTheLiteralCellsSentToGoogle() throws {
    #expect(try SheetTab.parseTSV("Item\t\tTotal\r\n001\t\t=1+2") == [["Item", "", "Total"], ["001", "", "=1+2"]])
    #expect(try SheetTab.parseTSV("A\tB\n\nC\t") == [["A", "B"], [""], ["C", ""]])
    #expect(throws: Problem.self) { try SheetTab.parseTSV(String(repeating: "a\n", count: 1000)) }
    #expect(throws: Problem.self) { try SheetTab.parseTSV(String(repeating: "\t", count: 26)) }
    #expect(throws: Problem.self) { try SheetTab.parseTSV(String(repeating: "a", count: 500_001)) }
}
