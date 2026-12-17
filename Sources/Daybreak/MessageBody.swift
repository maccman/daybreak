import AppKit
import DaybreakCore
import SwiftUI

struct MessageBody: View, Equatable {
    enum Content: Equatable {
        case compact
        case includingForward
        case forwardSection(String)
    }

    let post: Post
    var speaker: String?
    var mentions: Set<String> = []
    var content: Content = .compact
    @State private var original = false
    @Environment(\.messageSearch) private var phrase

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.post == rhs.post && lhs.speaker == rhs.speaker && lhs.mentions == rhs.mentions
            && lhs.content == rhs.content
    }

    private var readingCopy: (text: String, showOriginal: Bool) {
        switch content {
        case .forwardSection(let text):
            return (text, false)
        case .compact, .includingForward:
            let text = post.readableText(includingForward: content == .includingForward)
            return (text, post.messageText != text)
        }
    }

    var body: some View {
        let (compact, showOriginal) = readingCopy
        let styled = speaker == nil && post.mail != nil
        let text = displayText(compact, styled: styled)
        let rich = styled && MailTypography.needsTextKit(text)
        VStack(alignment: .leading, spacing: 6) {
            Group {
                if rich {
                    MailText(content: text, showOriginal: { original = true }, copyFull: copy)
                } else {
                    Text(text)
                        .font(.system(size: styled ? 16 : 15)).lineSpacing(styled ? 5 : 1)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel(speaker.map { "\($0), \(compact)" } ?? compact, isEnabled: speaker != nil)
                }
            }
            .frame(maxWidth: styled ? 600 : nil, alignment: .leading)
            if showOriginal {
                let title = "Show original with signature and quoted text"
                Button {
                    original = true
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 28, height: 16).background(.primary.opacity(0.07), in: Capsule())
                        .contentShape(.rect)
                }
                .buttonStyle(.plain).help(title).accessibilityLabel(title)
            }
        }
        .contextMenu {
            if post.mail != nil && !rich {
                Button("Show Original", systemImage: "doc.plaintext") { original = true }
                Button("Copy Full Message", systemImage: "doc.on.doc") { copy() }
            }
        }
        .sheet(isPresented: $original) {
            VStack(spacing: 0) {
                HStack {
                    Text("Original message").font(.headline)
                    Spacer()
                    Button("Copy Full Message") { copy() }
                    Button("Done") { original = false }.keyboardShortcut(.defaultAction)
                }.padding()
                Divider()
                ScrollView {
                    Text(verbatim: post.text).textSelection(.enabled).lineSpacing(3)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(20)
                }
            }.frame(minWidth: 420, idealWidth: 620, minHeight: 260, idealHeight: 450)
        }
    }

    private func displayText(_ compact: String, styled: Bool) -> AttributedString {
        let displayed = MailTypography.message(compact, mentions: mentions, bubble: !styled, search: phrase)
        guard let phrase else { return displayed }
        let text = String(displayed.characters)
        // The local index includes folded quotes and signatures. Reveal them only
        // when needed, without exposing Daybreak's transport record as message text.
        if phrase.range(in: text, from: text.startIndex) == nil {
            let full = post.messageText
            if phrase.range(in: full, from: full.startIndex) != nil {
                return phrase.highlighted(AttributedString(full))
            }
        }
        return phrase.highlighted(displayed)
    }

    private func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(post.text, forType: .string)
    }
}
