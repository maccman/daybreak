import AppKit
import DaybreakCore
import SwiftUI

struct MessageBody: View {
    let post: Post
    var speaker: String?
    @State private var expanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let full = post.messageText
        let compact = post.readableText
        let visible = expanded ? full : compact
        VStack(alignment: .leading, spacing: 4) {
            Text(visible).font(.system(size: 15)).lineSpacing(speaker == nil ? 2 : 1)
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(speaker.map { "\($0), \(visible)" } ?? visible)
            if full != compact {
                let title = expanded ? "Hide signature and quoted text" : "Show signature and quoted text"
                Button {
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) { expanded.toggle() }
                } label: {
                    Image(systemName: expanded ? "chevron.up" : "ellipsis")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 30, height: 17).background(.primary.opacity(0.08), in: Capsule())
                        .contentShape(.rect)
                }
                .buttonStyle(.plain).help(title).accessibilityLabel(title)
            }
        }
        .contextMenu {
            if post.mail != nil {
                Button("Copy Full Message", systemImage: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(post.text, forType: .string)
                }
            }
        }
    }
}
