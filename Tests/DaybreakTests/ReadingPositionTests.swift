import AppKit
import SwiftUI
import Testing

@testable import Daybreak
@testable import DaybreakCore

private struct SampleReader: View {
    let model: Model

    var body: some View {
        if let item = model.item {
            ConversationView(m: model, item: item).id(item.id).environment(model.photos)
        }
    }
}

@MainActor private func timeline(in view: NSView) -> NSScrollView? {
    if let scroll = view as? NSScrollView, scroll.frame.height > 200 { return scroll }
    for child in view.subviews {
        if let scroll = timeline(in: child) { return scroll }
    }
    return nil
}

@Test(arguments: [true, false]) @MainActor
func openAtBottomAndKeepTheReadersPlaceUntilTheySend(unread: Bool) async throws {
    _ = NSApplication.shared
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let model = Model(folder: folder, summaries: SummaryQueue(available: { false }))
    defer {
        model.stop()
        try? FileManager.default.removeItem(at: folder)
    }
    var item = Samples.support()
    item.unread = unread
    item.lastReadPostID = item.posts[0].id
    item.posts[4].text = String(repeating: "A reply after the last unread message.\n", count: 32)
    item.write("Checking now", for: .team)
    model.db.items = [item]
    model.open(item.id)

    let frame = NSRect(x: -5000, y: -5000, width: 720, height: 510)
    let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let host = NSHostingView(rootView: SampleReader(model: model))
    window.contentView = host
    window.orderBack(nil)
    defer { window.close() }

    func layout() async throws {
        try await Task.sleep(for: .milliseconds(100))
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
    }
    try await layout()
    let scroll = try #require(timeline(in: host))
    let document = try #require(scroll.documentView)
    var gap: CGFloat { document.frame.height + scroll.contentInsets.bottom - scroll.documentVisibleRect.maxY }
    #expect(scroll.contentInsets.bottom > 0)
    #expect(scroll.documentVisibleRect.minY > 0 && abs(gap) <= 1)

    NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
    scroll.contentView.scroll(to: NSPoint(x: 0, y: 60))
    scroll.reflectScrolledClipView(scroll.contentView)
    NotificationCenter.default.post(name: NSScrollView.didLiveScrollNotification, object: scroll)
    NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
    try await layout()
    let previousHeight = document.frame.height
    model.edit(item.id) { $0.posts.append(Post("Blake", "One more question")) }
    try await layout()
    #expect(document.frame.height > previousHeight && abs(scroll.documentVisibleRect.minY - 60) <= 1)

    let draft = try model.db.conversation(for: #require(model.item)).draft(for: .team)
    try model.queueSend(draft, delay: .seconds(60))
    for _ in 0..<20 {
        try await layout()
        if abs(gap) <= 1 { break }
    }
    #expect(abs(gap) <= 1)
    #expect(scroll.contentInsets.bottom > 0)
}
