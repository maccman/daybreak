import SwiftUI
import Testing

@testable import Daybreak
@testable import DaybreakCore

@Test @MainActor func openingAndSteppingThroughInvoiceMatchesKeepsThreadNavigationSeparate() async throws {
    try await withInbox { model in
        let item = try #require(model.lookup("sample-support"))
        model.startSearch()
        model.route.query = "legal name"
        await model.runSearch()
        #expect(model.rows.map(\.id) == [item.id])
        let legal = try #require(model.matches(in: item).first)
        #expect(legal.author == "Anna Park" && legal.id == .post(item.posts[0].id))
        #expect(legal.excerpt.contains("full legal name") && !legal.excerpt.contains("Maya"))
        model.route.query = "Invoice Number"
        await model.runSearch()
        let hits = model.matches(in: item)
        #expect(hits.map(\.author) == ["Finance", "Anna Park", "Daybreak"])
        #expect(hits.map(\.context) == ["Team only", "Customer email", "Only you"])
        #expect(hits.allSatisfy { $0.excerpt.contains("invoice number") })
        model.open(item.id)
        let search = try #require(model.readerSearch)
        #expect(search.index == 0 && search.current.id == .post(item.posts[2].id))
        model.selectedMatch = search.adjacent(1)
        #expect(model.readerSearch?.current.id == .post(item.posts[3].id))
        model.open(item.id, match: hits.last?.id)
        let note = try #require(model.readerSearch)
        #expect(note.index == 2 && note.current.id == .note(item.notes[0].id))
        #expect(note.adjacent(1) == search.current.id && search.adjacent(-1) == note.current.id)
        #expect(model.item?.conversationDrafts == item.conversationDrafts)
        model.edit(item.id) { $0.notes = [] }
        #expect(model.readerSearch?.matches.count == 2 && model.readerSearch?.index == 0)
        model.closeSearch()
        #expect(model.readerSearch == nil && model.selectedMatch == nil && model.searchPhrase == nil)

        model.startSearch()
        model.route.query = "invoice"
        await model.runSearch()
        #expect(model.rows.count == 2)
        model.open(item.id, match: hits[1].id)
        model.step(1)
        #expect(model.item?.sender == "Figma" && model.readerSearch?.index == 0)
        model.step(-1)
        #expect(model.item?.id == item.id && model.readerSearch?.index == 0)
        model.route.filters.source = .claude
        await model.runSearch()
        #expect(model.rows.isEmpty)
    }
}

@Test @MainActor func searchFallbackDoesNotPreviewUnrelatedMessagesOrPrivateDrafts() async throws {
    try await withInbox { model in
        var item = Samples.support()
        item.draft = "Personal reminder"
        item.posts[0].text = ""
        model.db.items = [item]
        model.startSearch()
        for query in ["Personal reminder", "Anna Park", "November invoice", "anna@pine.example"] {
            model.route.query = query
            await model.runSearch()
            let result = try #require(model.rows.first)
            let hits = model.matches(in: result)
            let row = ConversationRow(
                avatarsOnly: false, m: model, item: result, last: result.posts.last,
                layout: .sender, showPreviews: true)
            #expect(hits.isEmpty && row.subtitle == (query.contains("@") ? query : result.title))
            model.open(result.id)
            #expect(model.readerSearch == nil)
            model.back()
        }
        model.route.query = "invoice number"
        let note = try #require(model.matches(in: item).last)
        let hidden = ConversationRow(
            avatarsOnly: false, m: model, item: item, last: note.post, layout: .sender,
            showPreviews: false, hit: note)
        #expect(hidden.subtitle.isEmpty)
    }
}

@Test func highlightsUseDisplayIndicesAndKeepLinksAndCase() throws {
    let phrase = try #require(SearchPhrase("  café  +  "))
    let raw = "💡 CAFE\u{301}\n+ and café +. https://example.org"
    let styled = MailTypography.message(raw, mentions: [])
    let marked = phrase.highlighted(styled)
    #expect(String(marked.characters) == String(styled.characters))
    #expect(marked.runs.compactMap(\.link) == styled.runs.compactMap(\.link))
    let spans = marked.runs.filter { $0.backgroundColor != nil }.map { String(marked[$0.range].characters) }
    #expect(spans == ["CAFE\u{301}\n+", "café +"])
}
